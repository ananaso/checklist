/// The checklists this phone stored itself, before the app used a server.
/// They are only read, so the user can move them to the server.
library;

import 'dart:io';

import 'package:checklist_core/checklist_core.dart';
import 'package:drift_flutter/drift_flutter.dart';
import 'package:path_provider/path_provider.dart';

const _name = 'app_database';

/// A backup of the lists stored on this phone, or null if there are none.
Future<String?> exportLocalData() async {
  final directory = await getApplicationSupportDirectory();
  // Opening a missing database would create it.
  if (!File('${directory.path}/$_name.sqlite').existsSync()) return null;
  final database = AppDatabase(
    driftDatabase(
      name: _name,
      native: const DriftNativeOptions(
        databaseDirectory: getApplicationSupportDirectory,
      ),
    ),
  );
  try {
    final lists = await database.watchChecklists().first;
    final groups = await database.watchGroups().first;
    if (lists.isEmpty && groups.isEmpty) return null;
    return await database.exportBackup();
  } finally {
    await database.close();
  }
}
