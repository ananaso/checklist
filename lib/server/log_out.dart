/// Forgets the login and the server. Provided only where the user picks the
/// server, which the web app doesn't.
class LogOut {
  const LogOut(this.call);

  final Future<void> Function() call;
}
