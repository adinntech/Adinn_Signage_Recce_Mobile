import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'recce_api.dart';

/// Where the phone's push token comes from. The real one is Firebase Cloud Messaging; tests give a fake.
abstract class PushTokenSource {
  /// The current token, or null when push cannot work on this build (no Firebase config, no Play services, permission refused).
  Future<String?> token();
  Stream<String> get refreshes;
  Future<void> deleteToken();

  /// Routes of push notifications the person TAPPED (app in background) or that launched the app from closed. Only the route name; no content.
  Stream<String> get taps => const Stream<String>.empty();
  Future<String?> launchTap() async => null;
}

/// Firebase, guarded: a build without Firebase configuration (no google-services.json) never throws; push is simply unavailable
/// and the in-app notification list + the native tracking alert keep working.
class FirebasePushTokenSource implements PushTokenSource {
  bool? _ready;

  Future<bool> _init() async {
    if (_ready != null) return _ready!;
    try {
      if (Firebase.apps.isEmpty) await Firebase.initializeApp();
      _ready = true;
    } catch (e) {
      debugPrint('Push unavailable: Firebase is not configured in this build.');
      _ready = false;
    }
    return _ready!;
  }

  @override
  Future<String?> token() async {
    if (!await _init()) return null;
    try {
      // Android 13+: the person may refuse; the in-app list still works. Asked once after sign in, not at launch.
      await FirebaseMessaging.instance.requestPermission();
      return await FirebaseMessaging.instance.getToken();
    } catch (_) {
      return null;
    }
  }

  @override
  Stream<String> get refreshes {
    final c = StreamController<String>.broadcast();
    _init().then((ok) {
      if (ok) c.addStream(FirebaseMessaging.instance.onTokenRefresh);
    });
    return c.stream;
  }

  @override
  Stream<String> get taps {
    final c = StreamController<String>.broadcast();
    _init().then((ok) {
      if (ok) c.addStream(FirebaseMessaging.onMessageOpenedApp.map((m) => (m.data['route'] ?? '').toString()));
    });
    return c.stream;
  }

  @override
  Future<String?> launchTap() async {
    if (!await _init()) return null;
    try {
      final m = await FirebaseMessaging.instance.getInitialMessage();
      return m == null ? null : (m.data['route'] ?? '').toString();
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> deleteToken() async {
    if (!await _init()) return;
    try {
      await FirebaseMessaging.instance.deleteToken();
    } catch (_) {}
  }
}

/// Registers this phone's push token for the signed-in person only, and removes it on sign out. Never logs the token.
class PushRegistrar {
  PushRegistrar(this._api, {PushTokenSource? source, this.appVersion = ''}) : _source = source ?? FirebasePushTokenSource();

  final RecceApi _api;
  final PushTokenSource _source;
  final String appVersion;
  String? _token;
  StreamSubscription<String>? _sub;
  var _gen = 0;

  /// After sign in. Safe to call again; a failure only means no push until the next start.
  Future<void> register(String deviceId) async {
    final gen = ++_gen;
    try {
      final t = await _source.token();
      if (gen != _gen || t == null || t.length < 20) return;
      _token = t;
      await _api.registerDeviceToken(t, deviceId: deviceId, appVersion: appVersion);
      await _sub?.cancel();
      _sub = _source.refreshes.listen((n) async {
        if (gen != _gen || n.length < 20) return;
        _token = n;
        try {
          await _api.registerDeviceToken(n, deviceId: deviceId, appVersion: appVersion);
        } catch (_) {}
      });
    } catch (_) {/* offline / refused: tried again at the next sign in */}
  }

  /// Routes of tapped push notifications (see [PushTokenSource.taps]).
  Stream<String> get taps => _source.taps;
  Future<String?> launchTap() => _source.launchTap();

  /// Sign out: this phone stops receiving this person's pushes (the server only removes the caller's own token).
  Future<void> unregister() async {
    _gen++;
    await _sub?.cancel();
    _sub = null;
    final t = _token;
    _token = null;
    if (t == null) return;
    try {
      await _api.removeDeviceToken(t);
    } catch (_) {}
  }
}
