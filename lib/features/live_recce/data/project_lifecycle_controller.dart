import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/network/api_exception.dart';
import '../../../data/services/location_service.dart';
import 'project_lifecycle_models.dart';
import 'recce_api.dart';
import 'tracking_controller.dart';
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

  bool get loaded => _loaded;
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
  List<ProjectLifecycle> get activeProjects => _byProject.values.where((p) => p.started).toList();
  bool get hasActive => _byProject.values.any((p) => p.started);

  void _syncTracking() {
    final t = _tracking;
    if (t == null) return;
    unawaited(t.sync({for (final p in activeProjects) if (p.activeSessionId != null) p.activeSessionId!: p.projectId}));
  }

  void reset() {
    _generation++;
    _byProject.clear();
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
    try {
      final all = await _api.projectLifecycles();
      if (gen != _generation) return;
      for (final p in all) {
        _byProject[p.projectId] = p;
      }
      _loaded = true;
      notifyListeners();
      _syncTracking();
    } on ApiException {
      // offline / server trouble: the last answer stays (read only until the server says Started)
    }
  }

  Future<void> load(String projectId) async {
    final gen = _generation;
    try {
      final p = await _api.projectLifecycle(projectId);
      if (gen != _generation) return;
      _byProject[projectId] = p;
      _errors.remove(projectId);
      notifyListeners();
      _syncTracking();
    } on ApiException catch (e) {
      if (gen == _generation) {
        _errors[projectId] = e.message;
        notifyListeners();
      }
    }
  }

  String _key(String projectId, String action) => _keys.putIfAbsent('$projectId:$action', () => '$action-$projectId-${DateTime.now().microsecondsSinceEpoch}-${_n++}');

  /// Start: the device location is read FIRST; without a fix nothing is sent.
  Future<bool> start(String projectId, LocationService location) => _act(projectId, 'start', () async {
        final fix = await startFixOf(location);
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
    _byProject[p.projectId] = p;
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

  Future<bool> end(String projectId, {LocationService? location}) => _act(projectId, 'end', () async {
        final l = await _endLocation(location);
        _noteEnd(projectId, l);
        return _api.endProject(projectId, idempotencyKey: _key(projectId, 'end'), gps: l.gps, locationUnavailable: l.unavailable, deviceId: _tracking?.deviceId);
      });

  Future<bool> completeAndEnd(String projectId, {LocationService? location}) => _act(projectId, 'complete-end', () async {
        final l = await _endLocation(location);
        _noteEnd(projectId, l);
        return _api.completeProject(projectId, idempotencyKey: _key(projectId, 'complete-end'), gps: l.gps, locationUnavailable: l.unavailable, deviceId: _tracking?.deviceId);
      });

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
      _byProject[projectId] = p;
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
