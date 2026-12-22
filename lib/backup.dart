import 'dart:convert';

import 'package:file_picker/file_picker.dart';

/// Asks where to save the backup [json]. Returns false if the user cancelled.
Future<bool> saveBackup(String json) async {
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final saved = await FilePicker.saveFile(
    fileName: 'checklists-${now.year}-${two(now.month)}-${two(now.day)}.json',
    bytes: utf8.encode(json),
    mimeType: 'application/json',
    dialogTitle: 'Export checklists',
  );
  return saved != null;
}
