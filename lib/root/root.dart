/// The app's root widget, which connects to the checklist server: on the web
/// the one the page came from, on Android the one the user names.
library;

export 'root_android.dart' if (dart.library.js_interop) 'root_web.dart';
