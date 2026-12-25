import 'package:material_ui/material_ui.dart';

import 'oauth.dart';
import 'session.dart';

/// Logs in with a browser tab. Pops once that has worked.
class LoginScreen extends StatefulWidget {
  const LoginScreen({
    super.key,
    required this.session,
    required this.onChangeServer,
  });

  final Session session;
  final VoidCallback onChangeServer;

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  /// Counts the taps on "Log in": only the latest one's failure is news.
  var _attempt = 0;
  bool _busy = false;
  bool _done = false;
  String? _error;

  Future<void> _logIn() async {
    final attempt = ++_attempt;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.session.logIn();
    } on LoginException catch (e) {
      if (!mounted || attempt != _attempt) return;
      setState(() {
        _busy = false;
        _error = e.message;
      });
      return;
    }
    if (!mounted || _done) return;
    _done = true;
    Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final error = _error;
    // Nothing behind this screen works until it's done, so back doesn't close
    // it.
    return PopScope(
      canPop: false,
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: Theme.of(context).colorScheme.inversePrimary,
          automaticallyImplyLeading: false,
          title: const Text('Log in'),
          actions: [
            TextButton(
              onPressed: widget.onChangeServer,
              child: const Text('Change server'),
            ),
          ],
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 16,
              children: [
                Text('${widget.session.url}', textAlign: TextAlign.center),
                // Not disabled while busy: closing the tab doesn't always
                // report back, and tapping again starts over.
                FilledButton(onPressed: _logIn, child: const Text('Log in')),
                if (_busy) const CircularProgressIndicator(),
                if (error != null) Text(error, textAlign: TextAlign.center),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
