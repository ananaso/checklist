import 'package:material_ui/material_ui.dart';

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
  String? _error;

  void _connect() {
    final url = parseServerAddress(_controller.text);
    if (url == null) {
      setState(() => _error = 'Enter an https:// address');
      return;
    }
    widget.onConnect(url);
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
        ],
      ),
    );
  }
}
