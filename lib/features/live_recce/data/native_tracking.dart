import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

/// How the Android service captures. [interval] (default) = one window every capture interval (10 min), unchanged. [motion] =
/// continuous monitoring (30 s moving / 60 s low-power stationary) with a point only every >= 50 m; not enabled by default.
enum TrackingCaptureMode {
  interval('INTERVAL'),
  motion('MOTION');

  const TrackingCaptureMode(this.wire);
  final String wire;

  /// Unknown / missing values are [interval] (older service builds report nothing).
  static TrackingCaptureMode parse(Object? v) => values.firstWhere((m) => m.wire == v, orElse: () => interval);
}

/// The Android foreground location service (Kotlin `TrackingService`). It keeps taking points while the app is minimised, the screen is
/// locked or the app was removed from recents, and hands them over through a per-person file that Flutter drains. Flutter stays the
/// only owner of the upload queue.
abstract class NativeTracking {
  /// Starts (or updates the session ids of) the one device service. False when it cannot run (not Android, no plugin).
  /// With [grant] (a scoped tracking-upload permission from the server, never a login token) the service uploads by itself.
  /// [captureMode] is additive: the default keeps the existing 10-minute behaviour.
  Future<bool> start({required String userId, required String deviceId, required Duration interval, required List<String> sessionIds, String baseUrl = '', String grant = '', TrackingCaptureMode captureMode = TrackingCaptureMode.interval, int configVersion = 1});

  /// What the service reports for [userId]: active, uploading, needsGrant, lastFixAt, lastSyncAt (epoch ms, 0 = none), uploadError,
  /// fault, pending. Empty map when unknown.
  Future<Map<String, dynamic>> status(String userId);
  Future<void> stop();

  /// Entries the service saved for [userId] since the last [ack] (fix and fault maps). Empty when none.
  Future<List<Map<String, dynamic>>> drain(String userId);

  /// The drained entries are safe in the Flutter queue; the native copy may go.
  Future<void> ack(String userId);

  /// Route of a notification that brought the app forward ("tracking_status"), read once.
  Future<String?> takeLaunchRoute();

  /// Pushes of a notification tapped while the app is already running.
  void onRoute(void Function(String route) listener);
}

/// Config v4: sends stop evidence (checkpoints, summaries, raw readings) that was still on the phone when tracking ended.
abstract class EvidenceUpload {
  /// False when the service still runs (it sends its own evidence) or nothing could be started.
  Future<bool> flushEvidence({required String userId, required String deviceId, required String baseUrl, required String grant});
}

class MethodChannelNativeTracking implements NativeTracking, EvidenceUpload {
  static const _ch = MethodChannel('adinn/tracking');

  /// The exact 'start' arguments (existing keys unchanged; 'captureMode' added).
  static Map<String, Object> startArguments({required String userId, required String deviceId, required Duration interval, required List<String> sessionIds, String baseUrl = '', String grant = '', TrackingCaptureMode captureMode = TrackingCaptureMode.interval, int configVersion = 1}) =>
      {'userId': userId, 'deviceId': deviceId, 'intervalMs': interval.inMilliseconds, 'sessionIds': sessionIds, 'baseUrl': baseUrl, 'grant': grant, 'captureMode': captureMode.wire, 'configVersion': configVersion};
  void Function(String route)? _listener;

  static bool get supported => !kIsWeb && Platform.isAndroid;

  MethodChannelNativeTracking() {
    if (supported) {
      _ch.setMethodCallHandler((call) async {
        if (call.method == 'route' && call.arguments is String) _listener?.call(call.arguments as String);
      });
    }
  }

  @override
  Future<bool> start({required String userId, required String deviceId, required Duration interval, required List<String> sessionIds, String baseUrl = '', String grant = '', TrackingCaptureMode captureMode = TrackingCaptureMode.interval, int configVersion = 1}) async {
    if (!supported) return false;
    try {
      return (await _ch.invokeMethod<bool>('start', startArguments(userId: userId, deviceId: deviceId, interval: interval, sessionIds: sessionIds, baseUrl: baseUrl, grant: grant, captureMode: captureMode, configVersion: configVersion))) ?? false;
    } catch (_) {
      return false; // plugin missing / service refused: the caller falls back to the in-app source
    }
  }

  @override
  Future<Map<String, dynamic>> status(String userId) async {
    if (!supported) return const {};
    try {
      final m = await _ch.invokeMethod<Map<dynamic, dynamic>>('status', {'userId': userId});
      return m == null ? const {} : Map<String, dynamic>.from(m);
    } catch (_) {
      return const {};
    }
  }

  @override
  Future<void> stop() async {
    if (!supported) return;
    try {
      await _ch.invokeMethod<bool>('stop');
    } catch (_) {}
  }

  @override
  Future<List<Map<String, dynamic>>> drain(String userId) async {
    if (!supported) return const [];
    try {
      final raw = await _ch.invokeMethod<List<dynamic>>('drain', {'userId': userId});
      final out = <Map<String, dynamic>>[];
      for (final line in raw ?? const []) {
        try {
          final m = jsonDecode(line.toString());
          if (m is Map && m['eventId'] != null) out.add(Map<String, dynamic>.from(m));
        } catch (_) {/* a half-written line: skipped, the rest is still taken */}
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<void> ack(String userId) async {
    if (!supported) return;
    try {
      await _ch.invokeMethod<bool>('ack', {'userId': userId});
    } catch (_) {}
  }

  @override
  Future<bool> flushEvidence({required String userId, required String deviceId, required String baseUrl, required String grant}) async {
    if (!supported) return false;
    try {
      return await _ch.invokeMethod<bool>('flushEvidence', {'userId': userId, 'deviceId': deviceId, 'baseUrl': baseUrl, 'grant': grant}) ?? false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<String?> takeLaunchRoute() async {
    if (!supported) return null;
    try {
      return await _ch.invokeMethod<String>('takeLaunchRoute');
    } catch (_) {
      return null;
    }
  }

  @override
  void onRoute(void Function(String route) listener) => _listener = listener;
}
