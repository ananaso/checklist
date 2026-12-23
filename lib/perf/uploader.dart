/// Sends what the app has measured to the server, without anyone asking.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:checklist_core/checklist_core.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'perf.dart';
import 'platform.dart';

/// The Android release's build number; 0 elsewhere.
const _buildNumber = int.fromEnvironment('BUILD_NUMBER');

const _deviceIdKey = 'perf.deviceId';

String _randomId() {
  final random = Random.secure();
  return [
    for (var i = 0; i < 16; i++) random.nextInt(16).toRadixString(16),
  ].join();
}

/// Says nothing about the device, but stays the same, so the server can
/// compare a phone with itself over time.
Future<String> _deviceId() async {
  final preferences = SharedPreferencesAsync();
  var id = await preferences.getString(_deviceIdKey);
  if (id == null) {
    id = _randomId();
    await preferences.setString(_deviceIdKey, id);
  }
  return id;
}

/// Takes batches from [recorder] and sends them, keeping the ones that don't
/// get through for the next try.
class PerfUploader {
  PerfUploader({
    required this.recorder,
    required this.send,
    this.beacon,
    Future<String> Function()? deviceId,
  }) : _loadDeviceId = deviceId ?? _deviceId;

  static const _maxUnsent = 5;

  final PerfRecorder recorder;

  /// Sends a batch and returns the HTTP status.
  final Future<int> Function(String json) send;

  /// Hands a batch to the browser to send even if the page closes; false if
  /// it can't.
  final bool Function(String json)? beacon;

  final Future<String> Function() _loadDeviceId;
  String? _id;

  final _unsent = <String>[];
  var _sending = false;

  /// Set once the server says it keeps no timings.
  var _stopped = false;

  /// Reads what [flush] needs, so that it needn't wait when the page closes.
  Future<void> prepare() async => _id ??= await _loadDeviceId();

  void _collect() {
    final id = _id;
    if (id == null) return;
    final batch = recorder.summary.take();
    if (batch == null) return;
    _unsent.add(
      jsonEncode({
        'batchId': _randomId(),
        'deviceId': id,
        'platform': kIsWeb ? 'web' : 'android',
        'version': appVersion,
        if (_buildNumber != 0) 'build': _buildNumber,
        'refreshRate': recorder.refreshRate.round(),
        ...batch,
      }),
    );
    if (_unsent.length > _maxUnsent) _unsent.removeAt(0);
  }

  /// Sends everything waiting. With [leaving], the app is going out of sight
  /// and may not come back.
  Future<void> flush({bool leaving = false}) async {
    if (_stopped) return;
    _collect();
    if (leaving && beacon != null) {
      // A batch also being sent by an earlier flush arrives twice; the server
      // keeps one, by its id.
      _unsent.removeWhere(beacon!);
    }
    if (_sending) return;
    _sending = true;
    try {
      while (_unsent.isNotEmpty) {
        final batch = _unsent.first;
        final status = await send(batch);
        if (status == 404) {
          _stopped = true;
          _unsent.clear();
        } else if (status == 204 || status == 400 || status == 413) {
          // Delivered, or never going to be.
          _unsent.remove(batch);
        } else {
          break;
        }
      }
    } catch (_) {
      // Offline, most likely: try again later.
    } finally {
      _sending = false;
    }
  }
}

/// Uploads timings while [child] is shown: every few minutes, and as the app
/// goes out of sight.
class PerfUpload extends StatefulWidget {
  const PerfUpload({super.key, required this.child});

  final Widget child;

  @override
  State<PerfUpload> createState() => _PerfUploadState();
}

class _PerfUploadState extends State<PerfUpload> {
  static const _every = Duration(minutes: 5);

  Timer? _timer;
  AppLifecycleListener? _lifecycle;

  @override
  void initState() {
    super.initState();
    final store = context.read<ChecklistStore>();
    if (store is! RemoteChecklistStore) return;
    final uploader = PerfUploader(
      recorder: perf,
      send: store.sendPerfBatch,
      beacon: kIsWeb ? (json) => sendBeacon(store.perfUri, json) : null,
    );
    unawaited(uploader.prepare());
    _timer = Timer.periodic(_every, (_) async {
      await uploader.prepare();
      await uploader.flush();
    });
    _lifecycle = AppLifecycleListener(
      onHide: () => unawaited(uploader.flush(leaving: true)),
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    _lifecycle?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
