import 'package:material_ui/material_ui.dart';

import '../app.dart';
import '../backup.dart';
import 'local_data.dart';
import 'server_address.dart';

/// Asks which server to use.
class SetupScreen extends StatefulWidget {
  const SetupScreen({super.key, this.initialUrl, required this.onConnect});

  final Uri? initialUrl;
  final ValueChanged<Uri> onConnect;

  @override
  State<SetupScreen> createState() => _SetupScreenState();
}

class _SetupScreenState extends State<SetupScreen> {
  late final _controller = TextEditingController(
    text: widget.initialUrl?.toString(),
  );
  late final Future<String?> _localData = exportLocalData();
  String? _error;

  void _connect() {
    final url = parseServerAddress(_controller.text);
    if (url == null) {
      setState(() => _error = 'Enter an https:// address');
      return;
    }
    widget.onConnect(url);
  }

  Future<void> _export(String json) async {
    String message;
    try {
      if (!await saveBackup(json)) return;
      message = 'Exported checklists';
    } catch (error) {
      message = 'Export failed: $error';
    }
    messengerKey.currentState
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        backgroundColor: Theme.of(context).colorScheme.inversePrimary,
        title: const Text('Connect to your server'),
      ),
      body: ListView(
        padding: const EdgeInsets.all(32),
        children: [
          TextField(
            controller: _controller,
            keyboardType: TextInputType.url,
            autocorrect: false,
            onSubmitted: (_) => _connect(),
            decoration: InputDecoration(
              labelText: 'Server address',
              hintText: 'checklist.example.com',
              errorText: _error,
            ),
          ),
          const SizedBox(height: 16),
          FilledButton(onPressed: _connect, child: const Text('Connect')),
          FutureBuilder(
            future: _localData,
            builder: (context, snapshot) {
              final error = snapshot.error;
              if (error != null) {
                return Padding(
                  padding: const EdgeInsets.only(top: 48),
                  child: Text(
                    "Couldn't read the lists stored on this phone: $error",
                  ),
                );
              }
              final json = snapshot.data;
              if (json == null) return const SizedBox.shrink();
              return Padding(
                padding: const EdgeInsets.only(top: 48),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 16,
                  children: [
                    const Text(
                      'This phone has checklists from before the app used a '
                      'server. To move them, export them here, then use '
                      'Import once connected. Import replaces everything on '
                      'the server.',
                    ),
                    OutlinedButton(
                      onPressed: () => _export(json),
                      child: const Text('Export checklists on this phone'),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
