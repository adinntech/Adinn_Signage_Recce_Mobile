import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/network/api_exception.dart';
import 'call_session_models.dart';
import 'native_recording_finder.dart';
import 'native_recording_matcher.dart';
import 'recce_api.dart';
import 'recce_models.dart' show Json;

/// Call sessions of the Call button and what the person answered after the call. One per login session ([LiveServices.calls]).
///
/// - The session is created on the server BEFORE the dialer opens and saved on the phone (survives a restart) until the post-call answer exists.
/// - The post-call answer and the optional voice summary are saved on the phone first and sent later (retry, restart, offline). The local
///   audio file is deleted only after the server confirmed it. Nothing here records anything: the voice summary file is made by the person
///   in the post-call screen, after the call.
/// - A saved answer belongs to the login that made the call; another login never sends it.
/// - Native call-recording detection is NOT part of this controller (feature switched off on the server until a real-device test).
class CallSessionController extends ChangeNotifier {
  CallSessionController(this._api, {Future<SharedPreferences> Function()? prefs, String? Function()? userId, bool autoRetry = true, String Function()? newKey, DateTime Function()? now, Future<String?> Function(String path)? checksum, NativeRecordingSource? native, List<Duration>? detectDelays})
      : _prefs = prefs ?? SharedPreferences.getInstance,
        _userId = userId ?? (() => null),
        _newKey = newKey ?? _randomKey,
        _now = now ?? DateTime.now,
        _sha = checksum ?? _fileSha256,
        _native = native ?? ChannelNativeRecordingSource(),
        _detectDelays = detectDelays ?? const [Duration.zero, Duration(seconds: 10), Duration(seconds: 30), Duration(seconds: 60)] {
    _autoRetry = autoRetry;
  }

  late final bool _autoRetry;

  /// Re-sends failed answers every 30 s, but only while something is waiting (no timer at all otherwise, so idle screens / tests have none).
  void _syncTimer() {
    if (_autoRetry && _pending.isNotEmpty && !_disposed) {
      _timer ??= Timer.periodic(const Duration(seconds: 30), (_) => unawaited(retryAll()));
    } else {
      _timer?.cancel();
      _timer = null;
    }
  }

  static const _activeKey = 'call_active_sessions_v1';
  static const _pendingKey = 'call_pending_answers_v1';
  static const createTimeout = Duration(seconds: 8);

  final RecceApi _api;
  final Future<SharedPreferences> Function() _prefs;
  final String? Function() _userId;
  final String Function() _newKey;
  final DateTime Function() _now;
  final Future<String?> Function(String path) _sha;
  final NativeRecordingSource _native;
  final List<Duration> _detectDelays;
  Timer? _timer;
  var _disposed = false;
  Future<void>? _running;

  /// The call whose answer was saved last (what native detection looks for) and when the call ended.
  (CallSessionInfo, DateTime)? lastAnswer;

  CallConfig config = CallConfig.fallback;
  bool _configLoaded = false;

  /// Calls started on this phone whose post-call answer is not saved yet (by shop id) + the login that started them.
  final Map<String, (CallSessionInfo, String)> _active = {};
  final List<PendingCall> _pending = [];

  String? get _me => _userId();

  /// The unfinished call of this shop (made by the signed-in login), or null.
  CallSessionInfo? activeFor(String siteId) {
    final a = _active[siteId];
    return a != null && a.$2 == _me ? a.$1 : null;
  }

  List<PendingCall> pendingFor(String siteId) => [for (final p in _pending) if (p.session.siteId == siteId && p.userId == _me) p];
  int get pendingCount => _pending.where((p) => p.userId == _me).length;

  Future<void> load() async {
    try {
      final p = await _prefs();
      final a = p.getString(_activeKey);
      if (a != null) {
        for (final e in (jsonDecode(a) as Map).entries) {
          final v = Map<String, dynamic>.from(e.value as Map);
          _active['${e.key}'] = (CallSessionInfo.fromJson(Map<String, dynamic>.from(v['s'] as Map)), '${v['u']}');
        }
      }
      final q = p.getString(_pendingKey);
      if (q != null) {
        for (final e in jsonDecode(q) as List) {
          final x = PendingCall.fromJson(Map<String, dynamic>.from(e as Map));
          if (x != null) _pending.add(x);
        }
      }
    } catch (_) {
      // A damaged saved state is ignored: the server still has every session.
    }
    _changed();
    unawaited(flush());
  }

  Future<void> loadConfig() async {
    if (_configLoaded) return;
    try {
      config = await _api.callConfig();
      _configLoaded = true;
      _changed();
    } catch (_) {
      // Offline or the feature is off: the built-in notice wording is used.
    }
  }

  /// Step 1-3 of the call flow: creates the session on the server. Returns null when it could not be created (no network, feature off):
  /// the call is then made as before, without a session (the Recce workflow is never blocked).
  Future<CallSessionInfo?> beginCall(String siteId) async {
    final me = _me;
    if (me == null) return null;
    final open = activeFor(siteId);
    if (open != null) return open; // an unfinished call of this shop: no second session
    try {
      final s = await _api.createCallSession(siteId, idempotencyKey: _newKey(), consentVersion: config.consentVersion).timeout(createTimeout);
      _active[siteId] = (s, me);
      await _saveActive();
      _changed();
      return s;
    } catch (_) {
      return null;
    }
  }

  /// Saves the post-call answer (and the voice summary file, when there is one) on the phone and starts sending it.
  Future<PendingCall?> saveAnswer(CallSessionInfo session, CallOutcomeInput outcome, {String? voicePath, int? voiceSeconds}) async {
    final me = _me;
    if (me == null) return null;
    String? sha;
    if (voicePath != null) {
      sha = await _sha(voicePath);
      if (sha == null) throw const ApiException(code: 'LOCAL_FILE', message: 'The voice summary file is empty or missing. Record it again.');
    }
    final p = PendingCall(session: session, outcome: outcome, userId: me, voicePath: voicePath, voiceSeconds: voiceSeconds, voiceSha256: sha, voiceKey: _newKey());
    _pending.removeWhere((x) => x.session.id == session.id && x.userId == me && x.voicePath == null && !x.outcomeSent); // a newer answer replaces an unsent plain one
    _pending.add(p);
    lastAnswer = (session, outcome.callEndedAt ?? _now());
    _active.remove(session.siteId);
    await _saveActive();
    await _savePending();
    _changed();
    unawaited(flush());
    return p;
  }

  /// Sends what is waiting for the signed-in login. Safe to call any time (a second call while one runs does nothing).
  Future<void> flush() {
    if (_me == null || _disposed) return Future.value();
    // A second call while one is running waits for it, then runs again (answers saved meanwhile are not missed).
    final prev = _running;
    final next = (prev ?? Future<void>.value()).then((_) => _flushOnce());
    _running = next;
    return next.whenComplete(() {
      if (identical(_running, next)) _running = null;
    });
  }

  Future<void> _flushOnce() async {
    final me = _me;
    if (me == null || _disposed) return;
    for (final p in List.of(_pending)) {
      if (p.userId != me || p.status == CallSyncStatus.sending) continue;
      if (p.status == CallSyncStatus.failed && !p.retryable) continue;
      if (p.status == CallSyncStatus.failed) continue; // a failed one is retried by the timer / Retry button (flush marks it queued first)
      await _send(p);
    }
  }

  /// Puts every retryable failed answer of this login back in the queue and sends (the 30 s timer, resume, reconnect).
  Future<void> retryAll() async {
    for (final p in _pending.where((x) => x.userId == _me && x.status == CallSyncStatus.failed && x.retryable)) {
      p.status = CallSyncStatus.queued;
    }
    await flush();
  }

  /// Manual retry of a failed answer.
  Future<void> retry(String sessionId) async {
    for (final p in _pending.where((x) => x.session.id == sessionId && x.userId == _me)) {
      p.status = CallSyncStatus.queued;
      p.retryable = true;
      p.error = null;
    }
    _changed();
    await flush();
  }

  Future<void> _send(PendingCall p) async {
    p.status = CallSyncStatus.sending;
    p.error = null;
    _changed();
    try {
      if (!p.outcomeSent) {
        await _api.saveCallOutcome(p.session.id, p.outcome.toJson());
        p.outcomeSent = true;
        await _savePending();
      }
      final path = p.voicePath;
      if (path != null) {
        final f = File(path);
        if (!f.existsSync() || f.lengthSync() == 0) {
          throw const ApiException(code: 'LOCAL_FILE', message: 'The voice summary file is missing. Record it again.', statusCode: 0);
        }
        await _api.uploadCallVoiceSummary(p.session.id, path: path, name: path.split(Platform.pathSeparator).last, idempotencyKey: p.voiceKey, seconds: max(1, p.voiceSeconds ?? 1), sha256: p.voiceSha256 ?? '');
        try {
          f.deleteSync(); // only now: the server confirmed it
        } catch (_) {}
      }
      _pending.remove(p);
      await _savePending();
    } on ApiException catch (e) {
      p.status = CallSyncStatus.failed;
      p.error = e.message;
      p.retryable = e.statusCode == null || e.statusCode! >= 500 || e.statusCode == 408 || e.statusCode == 401 || e.statusCode == 429;
    } catch (_) {
      p.status = CallSyncStatus.failed;
      p.error = 'Could not send. Will retry.';
      p.retryable = true;
    }
    _changed();
  }

  /// Native detection runs only when the SERVER switch is on (`nativeDetectionEnabled`); until a real-device test passes it is off.
  bool get nativeEnabled => config.nativeDetectionEnabled;

  Future<bool> hasNativeFolder() => _native.hasFolder().catchError((_) => false);
  Future<bool> hasNativeAuto() => _native.autoGranted().catchError((_) => false);
  Future<bool> requestNativeAuto() => _native.requestAuto().catchError((_) => false);
  Future<bool> pickNativeFolder() => _native.pickFolder().catchError((_) => false);

  /// Looks for the phone's own recording of this call in the folder the person chose (the recorder may write the file a little after
  /// the call, so it asks again after a few seconds). A file is uploaded only when it matches the call with enough signals; anything
  /// else (personal audio, two equal candidates, an unsupported format) is left alone. Never throws.
  Future<NativeDetectResult> detectNative(CallSessionInfo session, DateTime endedAt, {String? phoneDigits}) async {
    if (!nativeEnabled) return NativeDetectResult.off;
    try {
      final auto = await _native.autoGranted();
      if (!auto && !await _native.hasFolder()) return NativeDetectResult.needsFolder;
      final tail = (phoneDigits ?? '').replaceAll(RegExp(r'\D'), '');
      final phoneTail = tail.length >= 6 ? tail.substring(tail.length - 6) : '';
      final callSeconds = endedAt.difference(session.startedAt).inSeconds;
      var sawFile = false;
      for (final d in _detectDelays) {
        if (d > Duration.zero) await Future<void>.delayed(d);
        final from = session.startedAt.subtract(const Duration(minutes: 1));
        final to = endedAt.add(const Duration(minutes: 6));
        // Automatic search first (permission held); the folder the person chose is the fallback.
        var all = auto ? await _native.autoCandidates(from, to, phoneTail) : const <NativeCandidate>[];
        if (all.isEmpty && await _native.hasFolder()) all = await _native.candidates(from, to);
        final list = [for (final c in all) if (nativeAcceptedExt.contains(c.name.split('.').last.toLowerCase())) c];
        if (all.isNotEmpty) sawFile = true;
        if (list.isEmpty) continue;
        final copies = <String, String>{};
        final secs = <String, int>{};
        for (final c in list) {
          final cp = await _native.copyToCache(c);
          if (cp == null) continue;
          copies[c.uri] = cp;
          final s = c.durationSeconds ?? await _native.durationSeconds(cp);
          if (s != null && s > 0) secs[c.uri] = s;
        }
        final m = pickNativeMatch(list, sessionStart: session.startedAt, sessionEnd: endedAt, durationSeconds: callSeconds, fileSeconds: secs, phoneDigits: phoneDigits);
        for (final e in copies.entries) {
          if (m == null || e.key != m.$1.uri) {
            try {
              File(e.value).deleteSync(); // a copy of audio that is not ours is never kept
            } catch (_) {}
          }
        }
        if (m == null) continue;
        final path = copies[m.$1.uri];
        if (path == null) return NativeDetectResult.inaccessible;
        final sha = await _sha(path);
        if (sha == null) return NativeDetectResult.inaccessible;
        await _api.uploadCallNativeRecording(session.id, path: path, name: m.$1.name, idempotencyKey: 'native-${session.id}-${sha.substring(0, 16)}', seconds: max(1, secs[m.$1.uri] ?? callSeconds), sha256: sha, signals: [for (final x in m.$2) _signalName(x)]);
        try {
          File(path).deleteSync();
        } catch (_) {}
        return NativeDetectResult.uploaded;
      }
      return sawFile ? NativeDetectResult.noMatch : NativeDetectResult.notFound;
    } on ApiException catch (e) {
      return e.isNetwork ? NativeDetectResult.failedRetryLater : NativeDetectResult.failed;
    } catch (_) {
      return NativeDetectResult.inaccessible;
    }
  }

  /// A different person signed in / signed out: drop their unfinished calls from memory (their saved answers stay on the phone for them).
  void forgetActive() {
    _active.clear();
    _changed();
  }

  Future<void> _saveActive() async {
    try {
      final p = await _prefs();
      await p.setString(_activeKey, jsonEncode({for (final e in _active.entries) e.key: {'s': e.value.$1.toJson(), 'u': e.value.$2}}));
    } catch (_) {}
  }

  Future<void> _savePending() async {
    try {
      final p = await _prefs();
      await p.setString(_pendingKey, jsonEncode([for (final x in _pending) x.toJson()]));
    } catch (_) {}
  }

  void _changed() {
    _syncTimer();
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }

  DateTime get now => _now();
}

String _randomKey() {
  final r = Random.secure();
  return 'call-${DateTime.now().microsecondsSinceEpoch}-${List.generate(8, (_) => r.nextInt(16).toRadixString(16)).join()}';
}

Future<String?> _fileSha256(String path) async {
  try {
    final f = File(path);
    if (!f.existsSync() || f.lengthSync() < 512) return null;
    return (await sha256.bind(f.openRead()).first).toString();
  } catch (_) {
    return null;
  }
}

/// Test helper to read the Json a pending answer would save.
@visibleForTesting
Json pendingJson(PendingCall p) => p.toJson();

enum NativeDetectResult { off, needsFolder, uploaded, notFound, noMatch, inaccessible, failed, failedRetryLater }

String _signalName(MatchSignal s) => switch (s) {
      MatchSignal.sessionWindow => 'SESSION_WINDOW',
      MatchSignal.createdInCallRange => 'CREATED_IN_CALL_RANGE',
      MatchSignal.durationMatch => 'DURATION_MATCH',
      MatchSignal.phoneInName => 'PHONE_IN_NAME',
    };
