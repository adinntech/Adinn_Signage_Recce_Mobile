// Phase 2 (GPS tracking): native metadata kept through the Flutter queue, notification-permission gate, the running service kept
// across an expired login, and a silent sign-in after an MPIN change while a project runs. Mocked API / native service only.
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/core/network/token_manager.dart';
import 'package:signage_recce/core/storage/session_store.dart';
import 'package:signage_recce/data/models/models.dart' show GeoFix;
import 'package:signage_recce/features/live_auth/data/auth_repository.dart';
import 'package:signage_recce/features/live_auth/domain/auth_models.dart';
import 'package:signage_recce/features/live_auth/presentation/live_auth_controller.dart';
import 'package:signage_recce/features/live_recce/data/native_tracking.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_controller.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_models.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/tracking_controller.dart';
import 'package:signage_recce/features/live_recce/data/tracking_health.dart';
import 'package:signage_recce/features/live_recce/data/tracking_store.dart';
import 'package:signage_recce/features/live_recce/data/travel_controller.dart';
import 'package:signage_recce/features/live_recce/data/travel_models.dart';

class _Source implements PositionSource {
  var starts = 0;
  @override
  void start({required Duration interval, required void Function(GeoFix fix) onFix, required void Function(String reason) onFault}) => starts++;
  @override
  Future<void> stop() async {}
}

class _Native implements NativeTracking {
  final starts = <List<String>>[];
  var stops = 0;
  var active = false;
  /// Saved configuration says tracking runs, but the service is gone (Force Stop / phone restart): status running=false.
  var dead = false;
  final inbox = <String, List<Map<String, dynamic>>>{};
  @override
  Future<bool> start({required String userId, required String deviceId, required Duration interval, required List<String> sessionIds, String baseUrl = '', String grant = '', TrackingCaptureMode captureMode = TrackingCaptureMode.interval, int configVersion = 1}) async {
    starts.add(sessionIds);
    active = true;
    dead = false;
    return true;
  }

  @override
  Future<Map<String, dynamic>> status(String userId) async => dead ? {'active': true, 'running': false} : {'active': active, 'running': active};
  @override
  Future<void> stop() async {
    stops++;
    active = false;
  }

  @override
  Future<List<Map<String, dynamic>>> drain(String userId) async => List.of(inbox[userId] ?? const []);
  @override
  Future<void> ack(String userId) async => inbox.remove(userId);
  @override
  Future<String?> takeLaunchRoute() async => null;
  @override
  void onRoute(void Function(String route) listener) {}
}

class _Api extends RecceApi {
  _Api() : super(Dio());
  Map<String, dynamic> answer = {'accepted': <String>[], 'duplicate': <String>[], 'rejected': <Object>[], 'sessions': <Object>[]};
  final bodies = <Map<String, dynamic>>[];
  @override
  Future<String?> trackingGrant(String deviceId) async => throw Exception('no grant: Flutter uploads');
  @override
  Future<Map<String, dynamic>> postTrackingFixes(Map<String, dynamic> body) async {
    bodies.add(body);
    return answer;
  }
}

class _LcApi extends _Api {
  var online = false;
  final ends = <Map<String, dynamic>>[];
  var started = true;
  @override
  Future<List<ProjectLifecycle>> projectLifecycles() async => [
        ProjectLifecycle.fromJson(started
            ? {'projectId': 'p1', 'sessionState': 'IN_PROGRESS', 'activeSession': {'id': 's1', 'projectCode': 'PRJ-1', 'tracking': {}}}
            : {'projectId': 'p1', 'sessionState': 'ENDED'}),
      ];
  @override
  Future<ProjectLifecycle> endProject(String projectId, {required String idempotencyKey, Map<String, dynamic>? gps, Map<String, dynamic>? locationUnavailable, String? deviceId, Map<String, dynamic>? offline, String? endSource}) async {
    ends.add({'key': idempotencyKey, 'offline': offline});
    if (!online) throw const ApiException(code: ApiException.networkCode, message: 'offline');
    started = false;
    return ProjectLifecycle.fromJson({'projectId': projectId, 'sessionState': 'ENDED'});
  }

  final travelEnds = <Map<String, dynamic>>[];
  @override
  Future<TravelResult> travelEnd(String projectId, {required String idempotencyKey, required bool complete, Map<String, dynamic>? gps, Map<String, dynamic>? locationUnavailable, String? deviceId, OdometerEvidence? odometer, bool? returnTravelPending, Map<String, dynamic>? offline}) async {
    travelEnds.add({'key': idempotencyKey, 'offline': offline, 'odometer': odometer, 'complete': complete});
    if (!online) throw const ApiException(code: ApiException.networkCode, message: 'offline');
    started = false;
    return TravelResult(ProjectLifecycle.fromJson({'projectId': projectId, 'sessionState': 'ENDED'}), TravelState.fromJson(const {}, projectId: projectId));
  }
}

Future<void> _until(bool Function() ok) async {
  final end = DateTime.now().add(const Duration(seconds: 10));
  while (!ok() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Map<String, dynamic> _fix(String id, {Map<String, dynamic> meta = const {}}) =>
    {'eventId': id, 'capturedAt': DateTime.now().toUtc().toIso8601String(), 'lat': 9.9, 'lng': 78.1, 'accuracy': 10.0, 'source': 'PERIODIC', 'sessionIds': ['s1'], ...meta};

class _Memory implements SessionStore {
  @override
  Future<String?> readRefreshToken() async => null;
  @override
  Future<String?> readUserJson() async => null;
  @override
  Future<void> save({required String refreshToken, required String userJson}) async {}
  @override
  Future<void> clear() async {}
}

class _Repo extends AuthRepository {
  _Repo({this.loginFails = false}) : super(plainDio: Dio(), tokens: TokenManager(refreshDio: Dio(), store: _Memory()), store: _Memory());
  final bool loginFails;
  final logins = <String>[];
  var changes = 0, logouts = 0;
  @override
  Future<void> changeOwnMpin(String currentMpin, String newMpin) async => changes++;
  @override
  Future<LiveUser> login(String identifier, AuthCredential credential, {String? loginRole}) async {
    logins.add('$identifier:${(credential as MpinCredential).mpin}');
    if (loginFails) throw const AuthFailure('NETWORK', 'offline');
    return const LiveUser(id: 'u1', name: 'Exec', email: 'exec@example.test', role: LiveRole.recceExecutive);
  }

  @override
  Future<void> logout() async => logouts++;
}

void main() {
  _lineGroup();
  late Directory dir;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    dir = Directory.systemTemp.createTempSync('trk2');
  });
  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {/* left for OS cleanup */}
  });

  TrackingController make(_Api api, _Native n, {Future<bool> Function()? notify}) =>
      TrackingController(api, source: _Source(), native: n, store: TrackingStore(directory: () async => dir), notificationAllowed: notify);

  group('native metadata', () {
    test('provider, speed, bearing, mock, fix age and reason survive the hand-over queue and reach the server', () async {
      final api = _Api(), n = _Native();
      n.inbox['u1'] = [
        _fix('d-n-1', meta: {'provider': 'gps', 'speed': 4.2, 'bearing': 181.5, 'mock': false, 'fixAgeMs': 900, 'captureReason': 'REFINED', 'motionState': 'MOVING', 'captureMode': 'MOTION'}),
      ];
      final c = make(api, n);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => api.bodies.isNotEmpty);
      final f = (api.bodies.first['fixes'] as List).cast<Map<String, dynamic>>().single;
      expect(f['provider'], 'gps');
      expect(f['speed'], 4.2);
      expect(f['bearing'], 181.5);
      expect(f['mock'], false);
      expect(f['fixAgeMs'], 900);
      expect(f['captureReason'], 'REFINED');
      // the server has not shown it knows the motion fields yet: not sent (an older server refuses unknown values)
      expect(f.containsKey('motionState'), isFalse);
      expect(f.containsKey('captureMode'), isFalse);
      c.dispose();
    });

    test('motion fields and newer reasons are sent only after the server announced its capabilities; bad values are dropped', () {
      final e = {'provider': 'x' * 40, 'speed': -1, 'bearing': 400, 'mock': 'no', 'fixAgeMs': 12.5, 'captureReason': 'STAY_UPDATE', 'motionState': 'STATIONARY', 'captureMode': 'MOTION'};
      final before = fixMetaForUpload(e, false);
      expect(before, {'provider': 'x' * 30});
      final after = fixMetaForUpload(e, true);
      expect(after['captureReason'], 'STAY_UPDATE');
      expect(after['motionState'], 'STATIONARY');
      expect(after['captureMode'], 'MOTION');
      expect(after.containsKey('speed'), isFalse);
      expect(after.containsKey('bearing'), isFalse);
      expect(after.containsKey('mock'), isFalse);
      expect(after.containsKey('fixAgeMs'), isFalse);
      expect(fixMetaForUpload({'captureReason': 'ANYTHING'}, true), isEmpty);
    });

    test('after a capability answer the next upload carries the motion state', () async {
      final api = _Api(), n = _Native();
      api.answer = {...api.answer, 'heartbeatGps': true, 'offlineEnd': true};
      n.inbox['u1'] = [_fix('d-n-1', meta: {'motionState': 'MOVING'})];
      final c = make(api, n);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => api.bodies.isNotEmpty);
      n.inbox['u1'] = [_fix('d-n-2', meta: {'motionState': 'STATIONARY', 'captureReason': 'STAY_UPDATE'})];
      await c.drainNative(force: true);
      await c.flush();
      await _until(() => api.bodies.length > 1);
      final f = (api.bodies.last['fixes'] as List).cast<Map<String, dynamic>>().last;
      expect(f['eventId'], 'd-n-2');
      expect(f['motionState'], 'STATIONARY');
      expect(f['captureReason'], 'STAY_UPDATE');
      c.dispose();
    });
  });

  group('notification permission', () {
    test('refused: no collector starts, the cause is shown; allowed later: Try again starts the service', () async {
      var allowed = false;
      final api = _Api(), n = _Native();
      final c = make(api, n, notify: () async => allowed);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => c.fault != null);
      expect(n.starts, isEmpty);
      expect(c.fault, kNotificationDenied);
      expect(c.cause, TrackingCause.notificationDenied);
      expect(c.interrupted, isTrue); // never shown as working
      allowed = true;
      await c.restart();
      await _until(() => n.starts.isNotEmpty);
      expect(n.starts.single, ['s1']);
      expect(c.cause, isNot(TrackingCause.notificationDenied));
      c.dispose();
    });

    test('an injected fake source without a gate keeps the old behaviour (no permission check)', () async {
      final api = _Api(), n = _Native();
      final c = make(api, n);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      expect(c.fault, isNull);
      c.dispose();
    });
  });

  group('expired login', () {
    test('detach keeps the running service; the same person signing in takes it over without a stop', () async {
      final api = _Api(), n = _Native();
      final c = make(api, n);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      await c.detach();
      expect(n.stops, 0);
      expect(n.active, isTrue);
      expect(c.detachedFor, 'u1');
      expect(c.tracking, isFalse);
      await c.bind('u1');
      expect(n.stops, 0);
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.length > 1);
      expect(n.stops, 0);
      expect(c.tracking, isTrue);
      c.dispose();
    });

    test('another person signing in stops the service left running', () async {
      final api = _Api(), n = _Native();
      final c = make(api, n);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      await c.detach();
      await c.bind('u2');
      expect(n.stops, 1);
      expect(c.detachedFor, isNull);
      c.dispose();
    });

    test('the session ended on the server meanwhile: the service is stopped on the first answer after sign-in', () async {
      final api = _Api(), n = _Native();
      final c = make(api, n);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      await c.detach();
      await c.bind('u1');
      await c.sync({});
      expect(n.stops, 1);
      c.dispose();
    });

    test('without a running service detach is a normal stop', () async {
      final api = _Api(), n = _Native();
      final c = make(api, n);
      await c.bind('u1');
      await c.detach();
      expect(c.detachedFor, isNull);
      c.dispose();
    });
  });

  group('MPIN change', () {
    const me = LiveUser(id: 'u1', name: 'Exec', email: 'exec@example.test', role: LiveRole.recceExecutive);

    Future<LiveAuthController> signedIn(_Repo repo) async {
      final a = LiveAuthController(repo);
      await a.login(me.email, const MpinCredential('1111'), loginRole: 'RECCE');
      return a;
    }

    test('with a running project the person is signed in again with the new MPIN (no sign out)', () async {
      final repo = _Repo();
      final a = await signedIn(repo);
      a.hasActiveSessions = () => true;
      await a.changeMpin('1111', '2468');
      expect(repo.changes, 1);
      expect(repo.logins.last, 'exec@example.test:2468');
      expect(repo.logouts, 0);
      expect(a.user?.id, 'u1');
    });

    test('without a running project the old behaviour stays: signed out', () async {
      final repo = _Repo();
      final a = await signedIn(repo);
      a.hasActiveSessions = () => false;
      await a.changeMpin('1111', '2468');
      expect(repo.logouts, 1);
      expect(a.user, isNull);
    });

    test('the new sign-in fails: signed out (the tracking service is kept by LiveServices, not by this controller)', () async {
      final repo = _Repo(loginFails: true);
      final a = LiveAuthController(repo);
      a.hasActiveSessions = () => true;
      await a.changeMpin('1111', '2468'); // nobody signed in: nothing to sign in again
      expect(repo.logins, isEmpty);
      expect(repo.logouts, 1);
    });
  });

  group('recovery (Force Stop / phone restart)', () {
    test('a started project whose service is gone is NOT restarted silently: the person resumes it', () async {
      final api = _Api(), n = _Native()..dead = true;
      final c = make(api, n);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => c.recoveryRequired);
      expect(n.starts, isEmpty);
      expect(c.cause, TrackingCause.recoveryRequired);
      await c.restart(); // "Try again" / screen resume never bypasses the prompt
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(n.starts, isEmpty);
      await c.resumeRecovery();
      await _until(() => n.starts.isNotEmpty);
      expect(c.recoveryRequired, isFalse);
      c.dispose();
    });

    test('a service Android restarted on its own withdraws the prompt and is taken over with the SAME sessions', () async {
      final api = _Api(), n = _Native()..dead = true;
      final c = make(api, n);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => c.recoveryRequired);
      await c.recheckRecovery(); // still gone: prompt stays, nothing started
      expect(c.recoveryRequired, isTrue);
      expect(n.starts, isEmpty);
      n
        ..dead = false
        ..active = true; // START_STICKY brought it back
      await c.recheckRecovery();
      expect(c.recoveryRequired, isFalse);
      expect(n.starts.single, ['s1']);
      c.dispose();
    });

    test('Resume pressed twice starts the service once', () async {
      final api = _Api(), n = _Native()..dead = true;
      final c = make(api, n);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => c.recoveryRequired);
      await Future.wait([c.resumeRecovery(), c.resumeRecovery()]);
      await _until(() => n.starts.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(n.starts.length, 1);
      expect(n.starts.single, ['s1']);
      c.dispose();
    });

    test("the person's own Start never shows the recovery prompt", () async {
      final api = _Api(), n = _Native()..dead = true;
      final c = make(api, n);
      await c.bind('u1');
      c.noteUserStart();
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      expect(c.recoveryRequired, isFalse);
      c.dispose();
    });

    test('recovery faults go only to a server that announced it understands them', () async {
      final api = _Api(), n = _Native()..dead = true;
      final c = make(api, n);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => api.bodies.isNotEmpty);
      expect((api.bodies.first['faults'] as List), isEmpty); // capabilities not known yet: not sent (an old server would refuse the batch)
      c.dispose();
    });
  });

  group('offline End', () {
    test('End without a server answer stops tracking at once and is sent later with the same key and the press time', () async {
      final api = _LcApi(), n = _Native();
      final t = make(api, n);
      await t.bind('u1');
      final lc = ProjectLifecycleController(api, tracking: t);
      await lc.loadAll();
      await _until(() => n.starts.isNotEmpty);
      final ok = await lc.end('p1');
      expect(ok, isTrue);
      expect(lc.pendingEnd('p1'), isTrue);
      expect(lc.activeProjects, isEmpty);
      await _until(() => n.stops > 0);
      expect(n.stops, 1); // GPS stopped on the phone without waiting for the server
      // reload while still offline: the session the server still shows as running is NOT restarted
      await lc.loadAll();
      expect(n.starts.length, 1);
      api.online = true;
      await lc.sendPendingEnds();
      expect(lc.pendingEnd('p1'), isFalse);
      expect(api.ends.length, greaterThanOrEqualTo(2));
      expect(api.ends.map((e) => e['key']).toSet().length, 1); // one key: the server applies the End once
      final last = api.ends.last['offline'] as Map;
      expect(last['sessionId'], 's1');
      expect(DateTime.parse(last['endedAt'] as String).isBefore(DateTime.now().toUtc().add(const Duration(seconds: 1))), isTrue);
      expect(lc.of('p1')?.started, isFalse);
      lc.dispose();
      t.dispose();
    });
  });

  test('travel End with odometer pressed offline: GPS stops now, sent later once through the travel route with the same key and photo', () async {
    final api = _LcApi(), n = _Native();
    final t = make(api, n);
    await t.bind('u1');
    final lc = ProjectLifecycleController(api, tracking: t);
    final travel = TravelController(api, lc);
    await lc.loadAll();
    await _until(() => n.starts.isNotEmpty);
    final ev = OdometerEvidence(path: '/media/odo.jpg', km: 52.5, capturedAt: DateTime.utc(2026, 12, 28, 9), lat: 9.9, lng: 78.1, accuracy: 8, fixAt: DateTime.utc(2026, 12, 28, 9));
    expect(await travel.end('p1', null, evidence: ev), isTrue);
    expect(lc.pendingEnd('p1'), isTrue);
    await _until(() => n.stops > 0);
    expect(n.stops, 1);
    api.online = true;
    await lc.sendPendingEnds();
    expect(lc.pendingEnd('p1'), isFalse);
    expect(api.ends, isEmpty, reason: 'never sent through the plain route (it refuses an open bike journey)');
    expect(api.travelEnds.map((e) => e['key']).toSet().length, 1);
    final last = api.travelEnds.last;
    expect((last['offline'] as Map)['sessionId'], 's1');
    expect((last['odometer'] as OdometerEvidence).path, '/media/odo.jpg');
    expect((last['odometer'] as OdometerEvidence).km, 52.5);
    lc.dispose();
    t.dispose();
  });

  test('fallback queue is sealed at rest; old plain lines are read; a line this install cannot open is held, never deleted', () async {
    final dir = await Directory.systemTemp.createTemp('trkstore');
    final legacy = File('${dir.path}${Platform.pathSeparator}tracking_u1.jsonl');
    legacy.writeAsStringSync('{"eventId":"old-1","kind":"fix"}\n${TrackingLineCodec.sealedPrefix}x|OTHERKEY\n');
    final codec = _RevCodec();
    final store = TrackingStore(directory: () async => dir, codec: codec);
    await store.bind('u1');
    expect(store.head(10).map((e) => e['eventId']), ['old-1']);
    expect((await codec.open(await store.heldLines())).single, contains('OTHERKEY')); // held file is sealed too
    await store.add({'eventId': 'new-1', 'lat': 12.34});
    await store.unbind();
    final text = legacy.readAsStringSync();
    expect(text, isNot(contains('12.34')), reason: 'no coordinate in plain text');
    expect(text.split('\n').where((l) => l.isNotEmpty).every((l) => l.startsWith(TrackingLineCodec.sealedPrefix)), isTrue);
    final again = TrackingStore(directory: () async => dir, codec: codec);
    await again.bind('u1');
    expect(again.head(10).map((e) => e['eventId']), ['old-1', 'new-1']);
    await dir.delete(recursive: true);
  });
}

/// Reversible stand-in for the Keystore cipher (NOT encryption): proves the sealed form and the read-back path only.
class _RevCodec implements TrackingLineCodec {
  @override
  Future<List<String>> seal(List<String> lines) async => [for (final l in lines) '${TrackingLineCodec.sealedPrefix}id|${String.fromCharCodes(l.codeUnits.reversed)}'];
  @override
  Future<List<String?>> open(List<String> lines) async => [
        for (final l in lines)
          !l.startsWith(TrackingLineCodec.sealedPrefix) ? l : (l.endsWith('OTHERKEY') ? null : String.fromCharCodes(l.substring('${TrackingLineCodec.sealedPrefix}id|'.length).codeUnits.reversed)),
      ];

}

void _lineGroup() {
  group('tracking line', () {
    final now = DateTime(2026, 12, 28, 13, 10);
    TrackingDiagnostics d(TrackingDecision dec, {Duration ago = const Duration(minutes: 1)}) => TrackingDiagnostics(lastMonitorAt: now.subtract(ago), lastDecision: dec, lastAccuracyM: 100);
    TrackingLineState of({bool rec = false, bool intr = false, String? fault, int pending = 0, bool offline = false, DateTime? sync, TrackingDiagnostics? diag}) =>
        trackingLineOf(recoveryRequired: rec, interrupted: intr, fault: fault, pending: pending, offline: offline, lastSyncAt: sync, now: now, diag: diag);
    test('Resume state only for a real recovery', () {
      expect(of(rec: true), TrackingLineState.recoveryRequired);
      expect(of(), TrackingLineState.active);
      expect(of(intr: true), TrackingLineState.interrupted);
    });
    test('weak GPS while the service monitors is GPS Weak, never Resume', () {
      expect(of(intr: true, diag: d(TrackingDecision.lowAccuracy)), TrackingLineState.gpsWeak);
      expect(of(intr: true, diag: d(TrackingDecision.lowAccuracy, ago: const Duration(minutes: 20))), TrackingLineState.interrupted); // monitor stale
    });
    test('offline with waiting points is Pending Sync; blocked location wins', () {
      expect(of(pending: 3, offline: true, sync: now), TrackingLineState.pendingSync);
      expect(of(pending: 3, sync: now), TrackingLineState.active); // just captured, upload in time
      expect(of(fault: 'GPS_DISABLED', pending: 3, offline: true), TrackingLineState.locationBlocked);
    });
  });
}
