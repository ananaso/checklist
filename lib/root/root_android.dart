import 'package:checklist_core/checklist_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app.dart';
import '../perf/perf.dart';
import '../perf/uploader.dart';
import '../server/log_out.dart';
import '../server/login_screen.dart';
import '../server/server_address.dart';
import '../server/session.dart';
import '../server/setup_screen.dart';

/// Asks for a server, then runs the app against it.
class ChecklistRoot extends StatefulWidget {
  const ChecklistRoot({super.key});

  @override
  State<ChecklistRoot> createState() => _ChecklistRootState();
}

class _ChecklistRootState extends State<ChecklistRoot> {
  bool _loading = true;

  /// The server last used, to prefill the setup screen.
  Uri? _lastUrl;
  Session? _session;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    final url = await loadServerAddress();
    Session? session;
    if (url != null) {
      session = Session(url);
      await session.load();
    }
    if (!mounted) return;
    setState(() {
      _lastUrl = url;
      _session = session;
      _loading = false;
    });
  }

  Future<void> _connect(Uri url) async {
    await saveServerAddress(url);
    final session = Session(url);
    await session.load();
    if (!mounted) return;
    setState(() {
      _lastUrl = url;
      _session = session;
    });
  }

  Future<void> _disconnect() async {
    await _session?.clear();
    await saveServerAddress(null);
    if (mounted) setState(() => _session = null);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const SizedBox.shrink();
    final session = _session;
    if (session == null) {
      perf.spoilStartup();
      return ChecklistApp(
        home: SetupScreen(initialUrl: _lastUrl, onConnect: _connect),
      );
    }
    // Keyed by the session, so another server starts from scratch.
    return _Connected(
      key: ObjectKey(session),
      session: session,
      onDisconnect: _disconnect,
    );
  }
}

class _Connected extends StatefulWidget {
  const _Connected({
    super.key,
    required this.session,
    required this.onDisconnect,
  });

  final Session session;
  final Future<void> Function() onDisconnect;

  @override
  State<_Connected> createState() => _ConnectedState();
}

class _ConnectedState extends State<_Connected> {
  final _navigator = GlobalKey<NavigatorState>();
  late final RemoteChecklistStore _store = widget.session.open(
    onUnauthorized: _logIn,
    perf: perf,
  );
  bool _loggingIn = false;

  /// Set while the server's major version differs from the app's: null means
  /// the server is too old to report one.
  ({String? server})? _mismatch;

  @override
  void initState() {
    super.initState();
    _checkVersion();
  }

  Future<void> _checkVersion() async {
    final String? version;
    try {
      version = await _store.serverVersion();
    } on RemoteStoreException {
      return; // The screens show what's wrong.
    }
    if (!mounted) return;
    setState(() {
      _mismatch = isCompatibleServer(version) ? null : (server: version);
    });
  }

  /// Forgets the login, keeping the server.
  Future<void> _logOut() async {
    await widget.session.clear();
    if (!mounted) return;
    _navigator.currentState?.popUntil((route) => route.isFirst);
    await _logIn();
  }

  /// Shows the login page, once however many calls were refused.
  Future<void> _logIn() async {
    if (_loggingIn) return;
    _loggingIn = true;
    perf.spoilStartup();
    // The first refusal can arrive before the navigator is built.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    await _navigator.currentState?.push(
      MaterialPageRoute<void>(
        builder: (context) => LoginScreen(
          session: widget.session,
          onChangeServer: widget.onDisconnect,
        ),
      ),
    );
    if (!mounted) return;
    _loggingIn = false;
    _store.refresh();
    await _checkVersion();
  }

  @override
  void dispose() {
    _store.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mismatch = _mismatch;
    return MultiProvider(
      providers: [
        Provider<ChecklistStore>.value(value: _store),
        Provider<LogOut>.value(value: LogOut(_logOut)),
      ],
      child: PerfUpload(
        child: RefreshOnResume(
          onResume: _checkVersion,
          child: ChecklistApp(
            navigatorKey: _navigator,
            builder: (context, child) => mismatch == null
                ? child!
                : _VersionMismatch(
                    server: mismatch.server,
                    onRetry: _checkVersion,
                    onChangeServer: widget.onDisconnect,
                  ),
          ),
        ),
      ),
    );
  }
}

class _VersionMismatch extends StatelessWidget {
  const _VersionMismatch({
    required this.server,
    required this.onRetry,
    required this.onChangeServer,
  });

  final String? server;
  final VoidCallback onRetry;
  final VoidCallback onChangeServer;

  @override
  Widget build(BuildContext context) {
    final serverMajor = server == null ? null : majorVersion(server!);
    final appIsOlder =
        serverMajor != null && serverMajor > majorVersion(appVersion)!;
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 16,
            children: [
              Text(
                '${appIsOlder ? 'Update this app' : 'The server needs updating'}'
                '\n\nApp $appVersion, server ${server ?? 'older than 2.0.0'}',
                textAlign: TextAlign.center,
              ),
              FilledButton(onPressed: onRetry, child: const Text('Retry')),
              TextButton(
                onPressed: onChangeServer,
                child: const Text('Change server'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
