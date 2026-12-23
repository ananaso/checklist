import 'dart:io';

import 'package:args/args.dart';
import 'package:checklist_core/checklist_core.dart';
import 'package:checklist_server/checklist_server.dart';
import 'package:checklist_server/healthcheck.dart';
import 'package:checklist_server/perf_store.dart';
import 'package:drift/native.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;

Future<void> main(List<String> arguments) async {
  final healthcheckParser = ArgParser()
    ..addOption(
      'url',
      help: 'Health endpoint to check.',
      defaultsTo: '$defaultHealthUrl',
    )
    ..addFlag('help', abbr: 'h', negatable: false);
  final parser = ArgParser()
    ..addOption(
      'listen',
      help: 'Address and port to listen on.',
      defaultsTo: '127.0.0.1:8090',
    )
    ..addOption(
      'database',
      help: 'Path of the SQLite database file (created if missing). Required.',
    )
    ..addOption('web-root', help: 'Also serve the web app from this directory.')
    ..addOption(
      'perf-database',
      help:
          'Keep the timings the apps send in this SQLite file (created if '
          'missing). Without it, none are kept.',
    )
    ..addFlag(
      'no-auth',
      negatable: false,
      help:
          'Accept requests without the Remote-User header the login proxy '
          'adds. Development only; requires a loopback --listen address.',
    )
    ..addFlag('help', abbr: 'h', negatable: false)
    ..addCommand('healthcheck', healthcheckParser);

  final usage =
      'Usage: server --database <file> [options]\n'
      '       server healthcheck [--url <url>]\n'
      '\n'
      '${parser.usage}\n'
      '\n'
      'healthcheck: exit 0 if the running server and its database answer, '
      'else 1.\n'
      '${healthcheckParser.usage}';

  final ArgResults options;
  try {
    options = parser.parse(arguments);
    if (options.flag('help') || (options.command?.flag('help') ?? false)) {
      print(usage);
      return;
    }
    if (options.command == null && options.rest.isNotEmpty) {
      throw ArgParserException(
        'Unexpected arguments: ${options.rest.join(' ')}',
      );
    }
    if (options.command case final command? when command.rest.isNotEmpty) {
      throw ArgParserException(
        'Unexpected arguments: ${command.rest.join(' ')}',
      );
    }
    if (options.command == null && options.option('database') == null) {
      throw ArgParserException('Option database is mandatory.');
    }
  } on ArgParserException catch (e) {
    stderr
      ..writeln(e.message)
      ..writeln(usage);
    exit(64);
  }

  if (options.command case final command?) {
    final url = Uri.tryParse(command.option('url')!);
    if (url == null || !url.isScheme('http')) {
      stderr.writeln('--url must be an http:// URL');
      exit(64);
    }
    exit(await runHealthcheck(url));
  }

  final listen = options.option('listen')!;
  final separator = listen.lastIndexOf(':');
  final host = separator < 0 ? null : listen.substring(0, separator);
  final port = separator < 0
      ? null
      : int.tryParse(listen.substring(separator + 1));
  if (host == null || port == null) {
    stderr.writeln('--listen must look like 127.0.0.1:8090');
    exit(64);
  }
  final address = InternetAddress.tryParse(host);
  final noAuth = options.flag('no-auth');
  if (noAuth && !(address?.isLoopback ?? host == 'localhost')) {
    stderr.writeln(
      '--no-auth is only allowed with a loopback --listen address',
    );
    exit(64);
  }

  final file = File(options.option('database')!);
  final database = AppDatabase(
    NativeDatabase.createInBackground(
      file,
      setup: (db) {
        // Readers don't block the writer, and a crash can't corrupt the file.
        db.execute('PRAGMA journal_mode = WAL');
        db.execute('PRAGMA busy_timeout = 5000');
      },
    ),
  );
  // Open (and migrate) now, so a broken database fails at startup.
  await database.customSelect('SELECT 1').get();

  final perfFile = options.option('perf-database');
  final perf = perfFile == null
      ? null
      : await PerfStore.openFile(
          perfFile,
          serverBuild: Platform.environment['CHECKLIST_BUILD'] ?? 'dev',
        );

  final server = ChecklistServer(
    database,
    perf: perf,
    requireUser: !noAuth,
    webRoot: options.option('web-root'),
  );
  final logged = const Pipeline()
      .addMiddleware(logRequests())
      .addHandler(server.handler);
  final http = await shelf_io.serve(
    // Health checks run every few seconds; only their failures are logged.
    (request) => request.url.path == 'healthz'
        ? server.handler(request)
        : logged(request),
    address ?? host,
    port,
  );
  print(
    'Checklist server listening on ${http.address.host}:${http.port}, '
    'database ${file.absolute.path}'
    '${noAuth ? ' (no auth: development only)' : ''}',
  );

  Future<void> shutDown(ProcessSignal signal) async {
    print('Shutting down ($signal)');
    await http.close();
    await server.close();
    await perf?.close();
    await database.close();
    exit(0);
  }

  ProcessSignal.sigint.watch().first.then(shutDown);
  ProcessSignal.sigterm.watch().first.then(shutDown);
}
