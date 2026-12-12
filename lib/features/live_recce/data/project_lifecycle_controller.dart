import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/network/api_exception.dart';
import '../../../data/services/location_service.dart';
import 'project_lifecycle_models.dart';
import 'recce_api.dart';
import 'upload_queue.dart';

/// Start / End / Complete & End of the signed-in person's projects. Every answer comes from the server; a failed call never changes
/// what the screen shows (no optimistic state), a repeated tap while a call runs is ignored, and a retry of the SAME action after a
/// lost answer re-sends the same key so the server answers with the first result.
class ProjectLifecycleController extends ChangeNotifier {
  ProjectLifecycleController(this._api, {UploadQueue? queue}) : _queue = queue;

  final RecceApi _api;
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

  void reset() {
    _generation++;
    _byProject.clear();
    _busy.clear();
    _errors.clear();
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
        final fix = await freshFixOf(location);
        return _api.startProject(projectId, idempotencyKey: _key(projectId, 'start'), lat: fix.latitude, lng: fix.longitude, accuracy: fix.accuracyM, deviceTime: fix.capturedAt);
      }, afterOk: () => _queue?.retryWaitingForStart());

  Future<bool> end(String projectId) => _act(projectId, 'end', () => _api.endProject(projectId, idempotencyKey: _key(projectId, 'end')));

  Future<bool> completeAndEnd(String projectId) => _act(projectId, 'complete-end', () => _api.completeProject(projectId, idempotencyKey: _key(projectId, 'complete-end')));

  Future<bool> _act(String projectId, String action, Future<ProjectLifecycle> Function() call, {VoidCallback? afterOk}) async {
    if (_busy.contains(projectId)) return false; // duplicate tap
    final gen = _generation;
    _busy.add(projectId);
    _errors.remove(projectId);
    notifyListeners();
    var ok = false;
    try {
      final p = await call();
      if (gen != _generation) return false;
      _byProject[projectId] = p;
      _keys.remove('$projectId:$action');
      ok = true;
      afterOk?.call();
    } on LocationException catch (e) {
      _errors[projectId] = e.message; // nothing was sent
    } on ApiException catch (e) {
      // A server answer (4xx) ends this attempt; only a lost answer (no status) keeps the key for the retry.
      if (e.statusCode != null && e.statusCode! < 500) _keys.remove('$projectId:$action');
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
