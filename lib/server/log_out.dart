/// Forgets the login and shows the login page again. Provided only by the
/// Android app.
class LogOut {
  const LogOut(this.call);

  final Future<void> Function() call;
}
