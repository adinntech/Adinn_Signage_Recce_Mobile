import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/network/api_exception.dart';
import '../../../data/services/location_service.dart';
import 'project_lifecycle_models.dart';
import 'recce_api.dart';
import 'tracking_controller.dart';
import 'travel_models.dart';
import 'upload_queue.dart';

/// Start / End / Complete & End of the signed-in person's projects. Every answer comes from the server; a failed call never changes
/// what the screen shows (no optimistic state), a repeated tap while a call runs is ignored, and a retry of the SAME action after a
/// lost answer re-sends the same key so the server answers with the first result.
/// No status, or a server error (5xx): the request may have been applied, the answer is just unknown.
bool isLostAnswer(ApiException e) => e.statusCode == null || e.statusCode! >= 500;

class ProjectLifecycleController extends ChangeNotifier {
  ProjectLifecycleController(this._api, {UploadQueue? queue, TrackingController? tracking}) : _queue = queue, _tracking = tracking {
    _tracking?.onSessionsEnded = (_) => unawaited(loadAll()); // Operations ended it (or another phone did): the server answer is the truth
    _tracking?.onResumed = resumed;
    unawaited(_restorePending()); // read the Ends kept on this phone once, in the background (loadAll never waits for it)
  }

  DateTime? _lastResumeLoad;

  /// App back in front: the server's session state is read again (at most once per 30 s), so a session the server already ended
  /// (automatic End at 21:30, Force End, End on another phone) stops showing as running and the tracking service is stopped through
  /// the normal sync. Nothing is started, ended or invented here.
  void resumed() {
    final now = DateTime.now();
    if (_lastResumeLoad != null && now.difference(_lastResumeLoad!) < const Duration(seconds: 30)) return;
    _lastResumeLoad = now;
    unawaited(loadAll(silent: true));
  }

  final RecceApi _api;
  final TrackingController? _tracking;
  final UploadQueue? _queue;
  final _byProject = <String, ProjectLifecycle>{};
  final _busy = <String>{};
  final _errors = <String, String>{};
  final _keys = <String, String>{};
  var _loaded = false;
  var _generation = 0; // bumped on sign out: an answer for the previous person is dropped
  var _n = 0;
  /// Request order: a read takes its number when it is SENT, a write (Start / End answer) when it is stored. An answer older than
  /// the one already shown for that project is dropped, so a slow list read can never put back a button the person already changed.
  var _seq = 0;
  final _applied = <String, int>{};
  final _inFlight = <String, Future<void>>{};

  bool _put(ProjectLifecycle p, int seq) {
    if (seq < (_applied[p.projectId] ?? -1)) return false;
    _applied[p.projectId] = seq;
    _byProject[p.projectId] = p;
    return true;
  }

  bool get loaded => _loaded;
  /// A read of [projectId] is on its way (the screen shows placeholders while nothing is known yet).
  bool loading(String projectId) => _inFlight.containsKey(projectId);
  ProjectLifecycle? of(String? projectId) => projectId == null ? null : _byProject[projectId];
  bool busy(String projectId) => _busy.contains(projectId);
  String? error(String projectId) => _errors[projectId];

  /// The last action of [projectId] failed WITHOUT a clear server answer (timeout, lost connection, 5xx): the server may have done
  /// it anyway, so the screen must read the project state before it offers a retry.
  bool lostAnswer(String projectId) => _lost.contains(projectId);
  final _lost = <String>{};

  /// What this phone sent as the final location of its last End of [projectId]: 'SENT' (a fresh reading) or the reason none was
  /// sent (GPS_DISABLED, PERMISSION_DENIED, TIMEOUT, UNKNOWN). Null = not known on this phone. Never a coordinate.
  String? endLocationOutcome(String projectId) => _endGps[projectId];
  final _endGps = <String, String>{};
  void _noteEnd(String? projectId, ({Map<String, dynamic>? gps, Map<String, dynamic>? unavailable}) l) {
    if (projectId == null) return;
    _endGps[projectId] = l.gps != null ? 'SENT' : (l.unavailable?['reason']?.toString() ?? 'UNKNOWN');
  }

  /// The projects this login has started right now (session id + code): used for the tracking service and the sign out block.
  /// A session whose End is waiting to reach the server (Phase 5) no longer counts as running on this phone: its GPS stopped.
  List<ProjectLifecycle> get activeProjects => _byProject.values.where((p) => p.started && !_pendingEnds.containsKey(p.activeSessionId)).toList();
  bool get hasActive => activeProjects.isNotEmpty;

  /* ------------------------------ Phase 5: End pressed while offline ------------------------------ */

  /// Ends that did not get a server answer (offline / lost answer), by session id. GPS stopped on the phone at once; the End is sent
  /// again (same idempotency key, with the time it was pressed) until the server answers, so it is never applied twice. Saved on the phone.
  final _pendingEnds = <String, Map<String, dynamic>>{};
  static const _pendingPrefsKey = 'pending_offline_ends';
  Future<void>? _restoring;
  Timer? _pendingTimer;

  /// True when this project's End was pressed on this phone and still waits to reach the server.
  bool pendingEnd(String projectId) => _pendingEnds.values.any((e) => e['projectId'] == projectId);
  int get pendingEndCount => _pendingEnds.length;

  Future<void> _restorePending() => _restoring ??= _readPending();

  Future<void> _readPending() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_pendingPrefsKey);
      final m = raw == null ? null : jsonDecode(raw);
      if (m is Map) {
        for (final e in m.entries) {
          if (e.value is Map) _pendingEnds.putIfAbsent(e.key.toString(), () => Map<String, dynamic>.from(e.value as Map));
        }
      }
    } catch (_) {/* unreadable: nothing to resend */}
    if (_pendingEnds.isEmpty) return;
    // Restored after a restart: the session is not shown as running and its GPS stays off; the End goes as soon as the server answers.
    notifyListeners();
    if (_loaded) _syncTracking(); // before the first server read there is nothing to compare with: loadAll syncs
    unawaited(sendPendingEnds());
  }

  Future<void> _savePending() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (_pendingEnds.isEmpty) {
        await prefs.remove(_pendingPrefsKey);
      } else {
        await prefs.setString(_pendingPrefsKey, jsonEncode(_pendingEnds));
      }
    } catch (_) {}
  }

  void _schedulePending() {
    _pendingTimer?.cancel();
    if (_pendingEnds.isEmpty) return;
    _pendingTimer = Timer(const Duration(seconds: 60), () => unawaited(sendPendingEnds()));
  }

  /// Sends every waiting End once (sign in, list reload, app resume and every 60 s while some wait). Never ends anything new.
  Future<void> sendPendingEnds() async {
    // One run at a time; a call during a run waits for it and then runs once more (an answer may have arrived meanwhile).
    while (_pendingRun != null) {
      await _pendingRun;
    }
    final run = _sendPendingOnce();
    _pendingRun = run;
    try {
      await run;
    } finally {
      _pendingRun = null;
    }
  }

  Future<void>? _pendingRun;

  Future<void> _sendPendingOnce() async {
    await _restorePending();
    if (_pendingEnds.isEmpty) return;
    try {
      for (final sid in _pendingEnds.keys.toList()) {
        final e = _pendingEnds[sid]!;
        final projectId = e['projectId'].toString();
        final offline = e['noOffline'] == true ? null : {'endedAt': e['endedAt'], 'sessionId': sid};
        try {
          final gps = e['gps'] is Map ? Map<String, dynamic>.from(e['gps'] as Map) : null;
          final un = e['unavailable'] is Map ? Map<String, dynamic>.from(e['unavailable'] as Map) : null;
          final key = e['key'].toString();
          final travel = e['travel'];
          final ProjectLifecycle? p;
          if (travel is Map) {
            // End pressed on the travel screen (in-house): same route, same key, the odometer photo kept on the phone.
            final r = await _api.travelEnd(projectId, idempotencyKey: key, complete: e['kind'] == 'complete-end', gps: gps, locationUnavailable: un, deviceId: _tracking?.deviceId,
                odometer: OdometerEvidence.fromStored(travel['odometer']), returnTravelPending: travel['returnTravelPending'] as bool?, offline: offline);
            p = r.lifecycle;
            onTravelEndSent?.call(projectId, r.travel);
          } else {
            p = e['kind'] == 'complete-end'
                ? await _api.completeProject(projectId, idempotencyKey: key, gps: gps, locationUnavailable: un, deviceId: _tracking?.deviceId, offline: offline)
                : await _api.endProject(projectId, idempotencyKey: key, gps: gps, locationUnavailable: un, deviceId: _tracking?.deviceId, offline: offline);
          }
          _pendingEnds.remove(sid);
          _keys.remove('$projectId:${e['kind']}');
          if (p != null) {
            _put(p, ++_seq);
          } else {
            unawaited(load(projectId));
          }
          _errors.remove(projectId);
        } on ApiException catch (x) {
          if (isLostAnswer(x) || x.statusCode == 401 || x.statusCode == 429) continue; // still offline / token renewing: later
          if (x.statusCode == 422 && offline != null && !'${x.code} ${x.message}'.contains('OFFLINE_END_TIME_INVALID')) {
            // An older server that does not know the offline field: sent once more as a plain End (time = when it arrives).
            e['noOffline'] = true;
            continue;
          }
          // Any other server answer is final (session already ended elsewhere, not this person's, time invalid): the truth is re-read.
          _pendingEnds.remove(sid);
          _keys.remove('$projectId:${e['kind']}');
          unawaited(load(projectId));
        }
      }
    } finally {
      await _savePending();
      notifyListeners();
      _syncTracking();
      _schedulePending();
    }
  }

  /// End / Complete & End: the server answer as before; without an answer the End is kept on the phone (GPS stops now) and sent later.
  Future<bool> _endAction(String projectId, String action, LocationService? location, {Map<String, dynamic>? presetGps, bool keepOffline = true, String? endSource}) async {
    final sid = of(projectId)?.activeSessionId;
    final pressedAt = DateTime.now().toUtc();
    ({Map<String, dynamic>? gps, Map<String, dynamic>? unavailable}) l = (gps: null, unavailable: null);
    final ok = await _act(projectId, action, () async {
      l = presetGps != null ? (gps: presetGps, unavailable: null) : await _endLocation(location);
      _noteEnd(projectId, l);
      final key = _key(projectId, action);
      return action == 'complete-end'
          ? _api.completeProject(projectId, idempotencyKey: key, gps: l.gps, locationUnavailable: l.unavailable, deviceId: _tracking?.deviceId)
          : _api.endProject(projectId, idempotencyKey: key, gps: l.gps, locationUnavailable: l.unavailable, deviceId: _tracking?.deviceId, endSource: endSource);
    });
    if (ok || sid == null || !keepOffline || !_lost.contains(projectId)) return ok;
    // No answer: the person pressed End, so collection stops at once. The same key goes again later (never a second End).
    _pendingEnds[sid] = {'projectId': projectId, 'kind': action, 'key': _key(projectId, action), 'endedAt': pressedAt.toIso8601String(), 'gps': ?l.gps, 'unavailable': ?l.unavailable};
    _lost.remove(projectId);
    _errors[projectId] = 'Ended on this phone. It will be sent to the server when the connection is back.';
    await _savePending();
    notifyListeners();
    _syncTracking();
    _schedulePending();
    return true;
  }

  /// Travel screen hook: the travel End reached no server, so it is kept exactly like a plain offline End (GPS stops now, same key later).
  void Function(String projectId, TravelState travel)? onTravelEndSent;

  Future<bool> keepOfflineTravelEnd(String projectId, {required String sessionId, required bool complete, required String key, required DateTime pressedAt, Map<String, dynamic>? gps, Map<String, dynamic>? unavailable, OdometerEvidence? odometer, bool? returnTravelPending}) async {
    await _restorePending();
    if (_pendingEnds.containsKey(sessionId)) return true;
    _pendingEnds[sessionId] = {
      'projectId': projectId, 'kind': complete ? 'complete-end' : 'end', 'key': key, 'endedAt': pressedAt.toUtc().toIso8601String(), 'gps': ?gps, 'unavailable': ?unavailable,
      'travel': {'odometer': ?odometer?.toStored(), 'returnTravelPending': ?returnTravelPending},
    };
    _errors[projectId] = 'Ended on this phone. It will be sent to the server when the connection is back.';
    await _savePending();
    notifyListeners();
    _syncTracking();
    _schedulePending();
    return true;
  }

  void _syncTracking() {
    final t = _tracking;
    if (t == null) return;
    unawaited(t.sync({for (final p in activeProjects) if (p.activeSessionId != null) p.activeSessionId!: p.projectId}));
  }

  void reset() {
    _generation++;
    _byProject.clear();
    _applied.clear();
    _inFlight.clear();
    _busy.clear();
    _errors.clear();
    _lost.clear();
    _endGps.clear();
    _keys.clear();
    _loaded = false;
    notifyListeners();
  }

  /// Every project of this login (project list, pull-to-refresh, resume, sign in).
  Future<void> loadAll({bool silent = false}) async {
    final gen = _generation;
    final seq = ++_seq;
    try {
      final all = await _api.projectLifecycles();
      if (gen != _generation) return;
      for (final p in all) {
        _put(p, seq);
      }
      _loaded = true;
      notifyListeners();
      _syncTracking();
      if (_pendingEnds.isNotEmpty) unawaited(sendPendingEnds()); // the connection works again: Ends pressed offline go now
    } on ApiException {
      // offline / server trouble: the last answer stays (read only until the server says Started)
    }
  }

  /// One read per project at a time: a second call while one runs waits for that same read (rapid pulls, screen open + resume).
  Future<void> load(String projectId) {
    final running = _inFlight[projectId];
    if (running != null) return running;
    final gen = _generation;
    late final Future<void> f;
    f = _load(projectId).whenComplete(() {
      if (!identical(_inFlight[projectId], f)) return; // a sign out cleared it meanwhile
      _inFlight.remove(projectId);
      if (gen == _generation) notifyListeners();
    });
    _inFlight[projectId] = f;
    return f;
  }

  Future<void> _load(String projectId) async {
    final gen = _generation;
    final seq = ++_seq;
    scheduleMicrotask(() {
      if (gen == _generation) notifyListeners(); // loading(projectId) is now true (never while a widget is building)
    });
    try {
      final p = await _api.projectLifecycle(projectId);
      if (gen != _generation) return;
      _put(p, seq);
      _errors.remove(projectId);
      _syncTracking();
    } on ApiException catch (e) {
      if (gen == _generation) _errors[projectId] = e.message;
    }
  }

  String _key(String projectId, String action) => _keys.putIfAbsent('$projectId:$action', () => '$action-$projectId-${DateTime.now().microsecondsSinceEpoch}-${_n++}');

  /// Start: the device location is read FIRST; without a fix nothing is sent.
  Future<bool> start(String projectId, LocationService location) => _act(projectId, 'start', () async {
        final fix = await startFixOf(location);
        _tracking?.noteUserStart(); // the service start that follows is the person's own Start, never a recovery prompt
        return _api.startProject(projectId, idempotencyKey: _key(projectId, 'start'), lat: fix.latitude, lng: fix.longitude, accuracy: fix.accuracyM, deviceTime: fix.capturedAt, deviceId: _tracking?.deviceId);
      }, afterOk: () => _queue?.retryWaitingForStart());

  /// A fresh GPS reading for End, or why there is none. Never the Start location; End is allowed either way.
  Future<({Map<String, dynamic>? gps, Map<String, dynamic>? unavailable})> _endLocation(LocationService? location) async {
    if (location == null) return (gps: null, unavailable: null);
    final attempted = DateTime.now();
    try {
      final f = await freshFixOf(location, timeout: const Duration(seconds: 10));
      return (gps: {'lat': f.latitude, 'lng': f.longitude, 'accuracy': f.accuracyM, 'deviceTime': f.capturedAt.toUtc().toIso8601String()}, unavailable: null);
    } on LocationException catch (e) {
      final reason = switch (e.issue) {
        LocationIssue.serviceDisabled => 'GPS_DISABLED',
        LocationIssue.permissionDenied || LocationIssue.permissionDeniedForever => 'PERMISSION_DENIED',
        LocationIssue.timeout => 'TIMEOUT',
        LocationIssue.unavailable => 'UNKNOWN',
      };
      return (gps: null, unavailable: {'reason': reason, 'attemptedAt': attempted.toUtc().toIso8601String()});
    } catch (_) {
      return (gps: null, unavailable: {'reason': 'UNKNOWN', 'attemptedAt': attempted.toUtc().toIso8601String()});
    }
  }

  /// The lifecycle answer of a travel start / end (the travel endpoints return it too): stored exactly like a lifecycle answer.
  void adopt(ProjectLifecycle p, {bool started = false}) {
    if (started) _tracking?.noteUserStart();
    _put(p, ++_seq);
    _errors.remove(p.projectId);
    notifyListeners();
    _syncTracking();
    if (started) _queue?.retryWaitingForStart();
  }

  /// A fresh GPS reading for an End done through the travel endpoints (same rules as [end]).
  Future<({Map<String, dynamic>? gps, Map<String, dynamic>? unavailable})> endLocationFor(LocationService? location, {String? projectId}) async {
    final l = await _endLocation(location);
    _noteEnd(projectId, l);
    return l;
  }

  String? get deviceId => _tracking?.deviceId;

  Future<bool> end(String projectId, {LocationService? location}) => _endAction(projectId, 'end', location);

  /// End for the "End all projects & sign out" flow: the SAME End, with the one fresh reading taken for the sign out (never a stored
  /// position). Without a server answer it is NOT kept for later (the sign out must see a confirmed End), so the person stays signed in.
  Future<bool> endForSignOut(String projectId, Map<String, dynamic> gps) => _endAction(projectId, 'end', null, presetGps: gps, keepOffline: false, endSource: 'END_LOGOUT');

  Future<bool> completeAndEnd(String projectId, {LocationService? location}) => _endAction(projectId, 'complete-end', location);

  Future<bool> _act(String projectId, String action, Future<ProjectLifecycle> Function() call, {VoidCallback? afterOk}) async {
    if (_busy.contains(projectId)) return false; // duplicate tap
    final gen = _generation;
    _busy.add(projectId);
    _errors.remove(projectId);
    _lost.remove(projectId);
    notifyListeners();
    var ok = false;
    try {
      final p = await call();
      if (gen != _generation) return false;
      _put(p, ++_seq);
      _keys.remove('$projectId:$action');
      ok = true;
      _syncTracking();
      afterOk?.call();
    } on LocationException catch (e) {
      _errors[projectId] = e.message; // nothing was sent
    } on ApiException catch (e) {
      // A server answer (4xx) ends this attempt; only a lost answer (no status) keeps the key for the retry.
      if (e.statusCode != null && e.statusCode! < 500) _keys.remove('$projectId:$action');
      if (isLostAnswer(e)) _lost.add(projectId);
      _errors[projectId] = e.message;
      if (e.statusCode == 409) unawaited(load(projectId)); // the project changed on the server: show the truth
    } catch (_) {
      _errors[projectId] = 'Something went wrong. Please try again.';
    } finally {
      if (gen == _generation) {
        _busy.remove(projectId);
        notifyListeners();
      }
    }
    return ok;
  }
}
