import 'package:checklist_core/checklist_core.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter/webview_flutter.dart';

import 'session.dart';

/// The server's login page. Pops once the server lets us in.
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
  late final WebViewController _controller;
  late final RemoteChecklistStore _probe = widget.session.open();
  bool _loggedIn = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onPageStarted: (_) {
            if (mounted) setState(() => _error = null);
          },
          onPageFinished: (_) => _checkLogin(),
          onUrlChange: (_) => _checkLogin(),
          onWebResourceError: (error) {
            if (error.isForMainFrame == false || !mounted) return;
            setState(() => _error = error.description);
          },
        ),
      )
      ..loadRequest(widget.session.url);
  }

  Future<void> _checkLogin() async {
    if (_loggedIn || !mounted) return;
    try {
      await widget.session.load();
      await _probe.serverVersion();
    } on RemoteStoreException {
      return; // Not logged in yet.
    }
    if (_loggedIn || !mounted) return;
    _loggedIn = true;
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _probe.close();
    super.dispose();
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
          automaticallyImplyLeading: false,
          title: const Text('Log in'),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'Reload',
              onPressed: () => _controller.loadRequest(widget.session.url),
            ),
            TextButton(
              onPressed: widget.onChangeServer,
              child: const Text('Change server'),
            ),
          ],
        ),
        body: Column(
          children: [
            if (error != null)
              Container(
                width: double.infinity,
                color: Theme.of(context).colorScheme.errorContainer,
                padding: const EdgeInsets.all(16),
                child: Text(
                  "Can't load the page: $error",
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.onErrorContainer,
                  ),
                ),
              ),
            Expanded(child: WebViewWidget(controller: _controller)),
          ],
        ),
      ),
    );
  }
}
