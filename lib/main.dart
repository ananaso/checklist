import 'dart:ui';

import 'package:checklist_core/checklist_core.dart';
import 'package:material_ui/material_ui.dart';

import 'app.dart';
import 'perf/perf.dart';
import 'root/root.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  startPerfRecording();
  // Changes that fail to reach the server end up here: the screens don't
  // catch them one by one.
  PlatformDispatcher.instance.onError = (error, stackTrace) {
    if (error is! RemoteStoreException) return false;
    messengerKey.currentState
      ?..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(error.message)));
    return true;
  };
  runApp(const ChecklistRoot());
}
