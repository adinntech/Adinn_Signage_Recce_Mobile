import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../data/models/models.dart' show GeoFix;
import '../../../data/services/location_service.dart';
import 'live_services.dart' show ActiveSessionsBlock;
import 'project_lifecycle_controller.dart';

enum EndAllPhase { idle, loadingSessions, capturingLocation, locationFailed, ending, endFailed, signingOut, done }
enum EndItemState { waiting, ending, ended, failed }

class EndAllItem {
  EndAllItem(this.projectId, this.label);
  final String projectId;
  final String label;
  EndItemState state = EndItemState.waiting;
  String? error;
}

/// "End all projects & sign out". Order is fixed and strict:
///  1. read the sessions from the server, 2. ONE fresh GPS fix (never a stored position; nothing else happens without it),
///  3. the existing End of each session with that fix (one by one, each result kept), 4. confirm from the server that none is left,
///  5. only then the existing sign out. Any failure keeps the person signed in; a retry repeats only what is not finished.
class EndAllSignOut extends ChangeNotifier {
  EndAllSignOut({
    required this.lifecycle,
    required this.location,
    required this.signOut,
    this.signOutTimeout = const Duration(seconds: 30),
    this.maxFixAge = const Duration(seconds: 60),
    this.fixTimeout = const Duration(seconds: 15),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  final ProjectLifecycleController lifecycle;
  final LocationService location;
  final Future<void> Function() signOut;
  final Duration signOutTimeout;

  /// The route / server "weak" limit: a fix worse than this is never accepted for the End (50 m is only flagged by the server).
  final Duration maxFixAge, fixTimeout;
  final DateTime Function() _now;

  EndAllPhase _phase = EndAllPhase.idle;
  LocationIssue? _issue;
  String? _message;
  GeoFix? _fix;
  final items = <EndAllItem>[];
  var _running = false;
  var _disposed = false;

  EndAllPhase get phase => _phase;
  LocationIssue? get issue => _issue;
  String? get message => _message;
  GeoFix? get fix => _fix;
  bool get busy => _running;
  bool get locationProblemIsAccuracy => _phase == EndAllPhase.locationFailed && _issue == LocationIssue.unavailable && (_message ?? '').contains('accuracy');

  void _set(EndAllPhase p, {String? message, LocationIssue? issue}) {
    _phase = p;
    _message = message;
    _issue = issue;
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// One run; a second call while it runs does nothing (duplicate taps).
  Future<void> run() async {
    if (_running) return;
    _running = true;
    try {
      await _run();
    } finally {
      _running = false;
      if (!_disposed) notifyListeners();
    }
  }

  /// The server confirmed the sign out (credentials cleared, login screen showing): the dialog may close now; the bounded local
  /// cleanup that follows does not keep it open.
  void serverLoggedOut() {
    _mark('server-logout');
    if (_phase == EndAllPhase.signingOut) _set(EndAllPhase.done);
  }

  final _sw = Stopwatch();
  /// Debug builds only: time since Confirm for each stage (no ids, tokens or coordinates).
  void _mark(String what) {
    assert(() {
      debugPrint('[end-all] $what ${_sw.elapsedMilliseconds} ms');
      return true;
    }());
  }

  Future<void> _run() async {
    _sw
      ..reset()
      ..start();
    _set(EndAllPhase.loadingSessions);
    // Ends kept from an earlier offline press go first; then the server's own list of running sessions.
    if (lifecycle.pendingEndCount > 0) await lifecycle.sendPendingEnds();
    await lifecycle.loadAll(silent: true);
    _mark('sessions');
    final running = lifecycle.activeProjects;
    for (final p in running) {
      if (items.every((i) => i.projectId != p.projectId)) items.add(EndAllItem(p.projectId, p.projectCode.isEmpty ? p.projectId : p.projectCode));
    }
    final todo = items.where((i) => i.state != EndItemState.ended && running.any((p) => p.projectId == i.projectId)).toList();
    for (final i in items) {
      if (i.state != EndItemState.ended && running.every((p) => p.projectId != i.projectId)) i.state = EndItemState.ended; // already ended elsewhere
    }
    if (todo.isNotEmpty) {
      final gps = await _capture();
      _mark('gps');
      if (gps == null) return; // locationFailed: nothing was sent, nobody was signed out
      _set(EndAllPhase.ending);
      for (final i in todo) {
        i.state = EndItemState.ending;
        i.error = null;
        notifyListeners();
        final ok = await lifecycle.endForSignOut(i.projectId, gps);
        i.state = ok ? EndItemState.ended : EndItemState.failed;
        i.error = ok ? null : (lifecycle.error(i.projectId) ?? 'Could not end this project.');
        notifyListeners();
      }
      _mark('ends');
      // No second list read here: the server's logout refuses while ANY session is still active (409 ACTIVE_SESSIONS, handled below),
      // so it is the authoritative zero-active check and costs no extra round trip.
      if (items.any((i) => i.state == EndItemState.failed)) return _set(EndAllPhase.endFailed);
    }
    _set(EndAllPhase.signingOut);
    try {
      await signOut().timeout(signOutTimeout);
      _mark('signout+cleanup');
      if (_phase != EndAllPhase.done) _set(EndAllPhase.done);
    } on ActiveSessionsBlock catch (e) {
      // A session the server still has (another phone, a lost answer): still signed in; the list is re-read on the next try.
      for (final c in e.codes) {
        if (items.every((i) => i.label != c)) items.add(EndAllItem(c, c)..state = EndItemState.failed..error = 'Still running on the server.');
      }
      _set(EndAllPhase.endFailed, message: 'A project is still running on the server.');
    } on TimeoutException {
      _set(EndAllPhase.endFailed, message: 'Sign out is taking too long. Check your connection and press Retry.');
    } catch (_) {
      _set(EndAllPhase.endFailed, message: 'Could not sign out. You are still signed in.');
    }
  }

  /// One fresh fix for the whole operation; the first valid reading. Returns the End body or null (phase set).
  Future<Map<String, dynamic>?> _capture() async {
    _set(EndAllPhase.capturingLocation);
    GeoFix? best;
    try {
      // The first fresh, valid reading is accepted. Accuracy above 50 m is not rejected here: the server flags it (GPS_UNVERIFIED / WEAK).
      final f = await freshFixOf(location, timeout: fixTimeout);
      if (!f.latitude.isFinite || !f.longitude.isFinite || (f.latitude == 0 && f.longitude == 0)) throw const LocationException(LocationIssue.unavailable, 'No valid location was read.');
      if (_now().difference(f.capturedAt) > maxFixAge) throw const LocationException(LocationIssue.unavailable, 'The location read was not fresh.');
      best = f;
    } on LocationException catch (e) {
      _set(EndAllPhase.locationFailed, issue: e.issue, message: e.message);
      return null;
    } catch (_) {
      _set(EndAllPhase.locationFailed, issue: LocationIssue.unavailable, message: 'The location could not be read.');
      return null;
    }
    _fix = best;
    return {'lat': best.latitude, 'lng': best.longitude, 'accuracy': best.accuracyM, 'deviceTime': best.capturedAt.toUtc().toIso8601String()};
  }

  /// Enable GPS: acts on the exact failure. Returns true when something was opened / asked (the caller then waits for the app to
  /// resume); it never starts the End by itself: the person presses Retry (a fresh fix is always read again).
  Future<bool> enableGps() async {
    switch (_issue) {
      case LocationIssue.serviceDisabled:
        return location.openSettings();
      case LocationIssue.permissionDeniedForever:
        return location.openSettings(appSettings: true);
      case LocationIssue.permissionDenied:
        // Shows the system permission dialog; the reading itself is thrown away. Nothing is ended: the person presses Retry Location.
        try {
          await freshFixOf(location, timeout: fixTimeout);
          _set(EndAllPhase.locationFailed, message: 'Location is available now. Press Retry Location.');
        } on LocationException catch (e) {
          _set(EndAllPhase.locationFailed, issue: e.issue, message: e.message);
        } catch (_) {}
        return true;
      default:
        return false; // weak signal / low accuracy: settings cannot fix it, the person retries
    }
  }
}
