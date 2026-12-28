import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/network/api_exception.dart';
import '../../../data/services/location_service.dart';
import 'project_lifecycle_controller.dart';
import 'recce_api.dart';
import 'travel_models.dart';

/// In-house bike travel of the signed-in person. Same rules as [ProjectLifecycleController]: every answer comes from the server,
/// no optimistic state, a repeated tap while a call runs is ignored, and a retry of the SAME attempt (same photo + reading) re-sends
/// the same idempotency key. The evidence of an attempt (photo file, typed reading, GPS) is kept in memory until it succeeds, so a
/// failed call can be retried without taking the photo again (it is lost when the app is closed).
class TravelController extends ChangeNotifier {
  TravelController(this._api, this._lifecycle) {
    _lifecycle.onTravelEndSent = (projectId, travel) => _store(projectId, travel); // an offline travel End that reached the server later
  }

  final RecceApi _api;
  final ProjectLifecycleController _lifecycle;
  final _byProject = <String, TravelState>{};
  final _busy = <String>{};
  final _errors = <String, String>{};
  final _keys = <String, String>{};
  final _keyEvidence = <String, OdometerEvidence?>{};
  final _drafts = <String, TravelDraft>{};
  var _pending = <TravelPendingItem>[];
  var _generation = 0;
  var _n = 0;

  List<TravelPendingItem> get pending => List.unmodifiable(_pending);
  TravelState? of(String? projectId) => projectId == null ? null : _byProject[projectId];
  bool busy(String projectId) => _busy.contains(projectId);
  String? error(String projectId) => _errors[projectId];

  /// See [ProjectLifecycleController.lostAnswer].
  bool lostAnswer(String projectId) => _lost.contains(projectId);
  final _lost = <String>{};

  void reset() {
    _generation++;
    _byProject.clear();
    _busy.clear();
    _errors.clear();
    _lost.clear();
    _keys.clear();
    _keyEvidence.clear();
    _drafts.clear();
    _pending = [];
    notifyListeners();
  }

  /* ---- evidence drafts (kept between retries) ---- */
  TravelDraft draft(String slot) => _drafts[slot] ?? const TravelDraft();
  void saveDraft(String slot, TravelDraft d) {
    _drafts[slot] = d;
  }

  void discardDraft(String slot) => _drafts.remove(slot);

  /// An odometer photo of the own travel record (null when it cannot be read).
  Future<Uint8List?> photoBytes(String projectId, String fileId) async {
    try {
      return await _api.travelFile(projectId, fileId);
    } on ApiException {
      return null;
    }
  }

  Future<void> load(String projectId) async {
    final gen = _generation;
    try {
      final s = await _api.travelState(projectId);
      if (gen != _generation) return;
      _byProject[projectId] = s;
      notifyListeners();
    } on ApiException {
      // offline / older server: the last answer stays; the project screen works as before
    }
  }

  /// Completed projects whose return bike travel is still open, and any with a correction request (login, project list, resume).
  Future<void> loadPending() async {
    final gen = _generation;
    try {
      final items = await _api.travelPending();
      if (gen != _generation) return;
      _pending = items;
      for (final i in items) {
        _byProject[i.projectId] = i.state;
      }
      notifyListeners();
    } on ApiException {
      // keep what was shown
    }
  }

  String _key(String slot, [OdometerEvidence? evidence]) {
    // A different photo or reading is a different attempt: it never reuses the earlier key.
    if (_keys.containsKey(slot)) {
      final prev = _keyEvidence[slot];
      if (!(evidence == null ? prev == null : evidence.sameAs(prev))) _keys.remove(slot);
    }
    _keyEvidence[slot] = evidence;
    return _keys.putIfAbsent(slot, () => '${slot.replaceAll(':', '-')}-${DateTime.now().microsecondsSinceEpoch}-${_n++}');
  }

  void _clearAttempt(String slot) {
    _keys.remove(slot);
    _keyEvidence.remove(slot);
    _drafts.remove(slot);
  }

  Future<bool> _act(String projectId, String slot, Future<void> Function() call) async {
    if (_busy.contains(projectId)) return false; // duplicate tap
    final gen = _generation;
    _busy.add(projectId);
    _errors.remove(projectId);
    _lost.remove(projectId);
    notifyListeners();
    var ok = false;
    try {
      await call();
      if (gen != _generation) return false;
      _clearAttempt(slot);
      ok = true;
    } on LocationException catch (e) {
      _errors[projectId] = e.message; // nothing was sent
    } on ApiException catch (e) {
      // A server answer (4xx) ends this attempt (the evidence stays for a corrected retry); only a lost answer keeps the key.
      if (e.statusCode != null && e.statusCode! < 500) _keys.remove(slot);
      if (isLostAnswer(e)) _lost.add(projectId);
      _errors[projectId] = travelErrorText(e);
      if (e.statusCode == 409) {
        unawaited(load(projectId));
        unawaited(_lifecycle.load(projectId));
      }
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

  void _store(String projectId, TravelState s) {
    _byProject[projectId] = s;
    _pending = [for (final i in _pending) if (i.projectId != projectId) i];
    final r = s.record;
    if (r != null && (r.returnPending || s.can.correct)) {
      _pending = [..._pending, TravelPendingItem(projectId: projectId, code: _codeOf(projectId), state: s)];
    }
  }

  String _codeOf(String projectId) => _lifecycle.of(projectId)?.projectCode ?? '';

  static String slotOf(String projectId, String action) => '$projectId:$action';

  /// Project Start with a travel mode. The device location is read FIRST (nothing is sent without a fix). With Bike (and the older
  /// Bike) always carries the odometer evidence; Both carries it only when the person starts on the bike; Public Transport (and the
  /// older Without Bike) carries none.
  Future<bool> start(String projectId, String mode, LocationService location, {OdometerEvidence? evidence}) {
    final slot = slotOf(projectId, 'start');
    return _act(projectId, slot, () async {
      if (TravelMode.odometerRequiredAtStart(mode) && evidence == null) throw const ApiException(code: 'ODOMETER_REQUIRED', message: 'Odometer photo and reading are required.');
      final fix = await startFixOf(location);
      final r = await _api.travelStart(projectId,
          idempotencyKey: _key(slot, evidence), mode: mode, lat: fix.latitude, lng: fix.longitude, accuracy: fix.accuracyM, deviceTime: fix.capturedAt, deviceId: _lifecycle.deviceId, odometer: TravelMode.noOdometerAtStart(mode) ? null : evidence);
      _store(projectId, r.travel);
      if (r.lifecycle != null) _lifecycle.adopt(r.lifecycle!, started: true);
    });
  }

  /// End (or Complete & End) through the travel record. [evidence] is required exactly when a bike journey is open.
  Future<bool> end(String projectId, LocationService? location, {OdometerEvidence? evidence, bool complete = false, bool? returnTravelPending}) async {
    final slot = slotOf(projectId, complete ? 'complete-end' : 'end');
    final sid = _lifecycle.of(projectId)?.activeSessionId;
    final pressedAt = DateTime.now().toUtc();
    ({Map<String, dynamic>? gps, Map<String, dynamic>? unavailable}) l = (gps: null, unavailable: null);
    String? key;
    final ok = await _act(projectId, slot, () async {
      l = await _lifecycle.endLocationFor(location, projectId: projectId);
      key = _key(slot, evidence);
      final r = await _api.travelEnd(projectId,
          idempotencyKey: key!, complete: complete, gps: l.gps, locationUnavailable: l.unavailable, deviceId: _lifecycle.deviceId, odometer: evidence, returnTravelPending: returnTravelPending);
      _store(projectId, r.travel);
      if (r.lifecycle != null) _lifecycle.adopt(r.lifecycle!);
    });
    if (ok || sid == null || key == null || !_lost.contains(projectId)) return ok;
    // No answer (offline): the person pressed End, so GPS stops now; the same key and the same odometer evidence go later, once.
    _lost.remove(projectId);
    _errors.remove(projectId);
    await _lifecycle.keepOfflineTravelEnd(projectId, sessionId: sid, complete: complete, key: key!, pressedAt: pressedAt, gps: l.gps, unavailable: l.unavailable, odometer: evidence, returnTravelPending: returnTravelPending);
    notifyListeners();
    return true;
  }

  Future<bool> startJourney(String projectId, String kind, OdometerEvidence evidence) {
    final slot = slotOf(projectId, 'journey-start-$kind');
    return _act(projectId, slot, () async => _store(projectId, await _api.travelJourneyStart(projectId, idempotencyKey: _key(slot, evidence), kind: kind, odometer: evidence)));
  }

  Future<bool> endJourney(String projectId, String journeyId, OdometerEvidence evidence) {
    final slot = slotOf(projectId, 'journey-end-$journeyId');
    return _act(projectId, slot, () async => _store(projectId, await _api.travelJourneyEnd(projectId, journeyId, idempotencyKey: _key(slot, evidence), odometer: evidence)));
  }

  Future<bool> correct(String projectId, TravelCorrection c, int expectedRev, OdometerEvidence evidence) {
    final slot = slotOf(projectId, 'correct-${c.journeyId}-${c.side}');
    return _act(projectId, slot, () async => _store(projectId, await _api.travelCorrection(projectId, c.journeyId, idempotencyKey: _key(slot, evidence), expectedRev: expectedRev, side: c.side, odometer: evidence)));
  }

  Future<bool> declareReturn(String projectId) => _act(projectId, slotOf(projectId, 'declare'), () async => _store(projectId, await _api.travelDeclareReturn(projectId)));

  Future<bool> finish(String projectId, {required bool noFurther}) => _act(projectId, slotOf(projectId, 'finish'), () async {
        _store(projectId, await _api.travelFinish(projectId, noFurtherReturnTravel: noFurther));
        unawaited(loadPending());
      });
}
