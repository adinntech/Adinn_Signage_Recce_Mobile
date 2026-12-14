import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

/// The Android foreground location service (Kotlin `TrackingService`). It keeps taking points while the app is minimised, the screen is
/// locked or the app was removed from recents, and hands them over through a per-person file that Flutter drains. Flutter stays the
/// only owner of the upload queue.
abstract class NativeTracking {
  /// Starts (or updates the session ids of) the one device service. False when it cannot run (not Android, no plugin).
  /// With [grant] (a scoped tracking-upload permission from the server, never a login token) the service uploads by itself.
  Future<bool> start({required String userId, required String deviceId, required Duration interval, required List<String> sessionIds, String baseUrl = '', String grant = ''});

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

class MethodChannelNativeTracking implements NativeTracking {
  static const _ch = MethodChannel('adinn/tracking');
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
  Future<bool> start({required String userId, required String deviceId, required Duration interval, required List<String> sessionIds, String baseUrl = '', String grant = ''}) async {
    if (!supported) return false;
    try {
      return (await _ch.invokeMethod<bool>('start', {'userId': userId, 'deviceId': deviceId, 'intervalMs': interval.inMilliseconds, 'sessionIds': sessionIds, 'baseUrl': baseUrl, 'grant': grant})) ?? false;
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
