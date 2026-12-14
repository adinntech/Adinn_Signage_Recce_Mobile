import 'package:flutter/foundation.dart';

import 'recce_api.dart';
import 'recce_controllers.dart' show errorText;
import 'recce_models.dart';

/// The field dashboard (`GET /recce/dashboard`). A failed read leaves [data] null and sets [error]: the screen then shows the shop
/// counts it already has, with the message and a Retry, never a spinner that does not end.
class FieldDashboardController extends ChangeNotifier {
  FieldDashboardController(this._api, {bool Function()? canSeeSuspense}) : _canSeeSuspense = canSeeSuspense ?? _never;

  final RecceApi _api;

  static bool _never() => false;

  /// True only for an in-house (RECCE_EXECUTIVE) login. Money sent to anyone else is dropped before it is kept or shown.
  final bool Function() _canSeeSuspense;
  bool get canSeeSuspense => _canSeeSuspense();

  /* ---- project suspense (`GET /recce/inhouse/projects/:id/suspense`), in memory only, per project, dropped on sign out ---- */
  final _projectData = <String, ProjectSuspense>{};
  final _projectError = <String, String>{};
  final _projectLoading = <String>{};
  final _projectGen = <String, int>{};

  /// Moves on every sign out, so an answer for the previous login is never kept.
  var _session = 0;

  ProjectSuspense? projectSuspense(String projectId) => canSeeSuspense ? _projectData[projectId] : null;
  String? projectSuspenseError(String projectId) => _projectError[projectId];
  bool projectSuspenseLoading(String projectId) => _projectLoading.contains(projectId);

  /// Reads one project's suspense. A second call while one is running for the same project is skipped (no duplicate request); an
  /// answer that arrives after a sign out or a newer read of the same project is thrown away, and an answer naming another
  /// project is refused. Earlier figures of THIS project stay on screen while it refreshes; other projects are never shown.
  Future<void> loadProject(String projectId) async {
    if (_disposed || projectId.isEmpty || !canSeeSuspense || _projectLoading.contains(projectId)) return;
    final session = _session;
    final gen = (_projectGen[projectId] ?? 0) + 1;
    _projectGen[projectId] = gen;
    _projectLoading.add(projectId);
    _projectError.remove(projectId);
    _notify();
    try {
      final p = await _api.projectSuspense(projectId);
      if (session != _session || _projectGen[projectId] != gen || _disposed) return;
      if (p.projectId != projectId) {
        _projectData.remove(projectId);
        _projectError[projectId] = 'The server answered for another project.';
      } else if (canSeeSuspense) {
        _projectData[projectId] = p;
      }
    } catch (e) {
      if (session == _session && _projectGen[projectId] == gen) _projectError[projectId] = errorText(e);
    } finally {
      if (session == _session && _projectGen[projectId] == gen) {
        _projectLoading.remove(projectId);
        _notify();
      }
    }
  }

  FieldDashboard? data;
  bool loading = false;
  bool loaded = false;
  String? error;

  var _gen = 0;
  var _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  /// A silent read (after a shop change) keeps the numbers on screen when it fails.
  Future<void> load({bool silent = false}) async {
    if (loading || _disposed) return;
    final gen = ++_gen;
    loading = true;
    if (!silent) {
      error = null;
      _notify();
    }
    try {
      final d = await _api.dashboard();
      if (gen != _gen || _disposed) return; // a sign out happened while the answer was on its way
      data = d.suspense != null && !canSeeSuspense ? d.withoutSuspense() : d;
      error = null;
      loaded = true;
    } catch (e) {
      if (gen == _gen && (!silent || data == null)) error = errorText(e);
    } finally {
      if (gen == _gen) {
        loading = false;
        _notify();
      }
    }
  }

  /// Sign out: the numbers of this login are dropped.
  void reset() {
    _gen++;
    data = null;
    loading = false;
    loaded = false;
    error = null;
    _session++;
    _projectData.clear();
    _projectError.clear();
    _projectLoading.clear();
    _projectGen.clear();
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
