import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_controller.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_models.dart';
import 'package:signage_recce/features/live_recce/presentation/tracking_status_screen.dart';
import 'package:signage_recce/l10n/app_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/data/models/models.dart' show GeoFix;
import 'package:signage_recce/features/live_recce/data/native_tracking.dart';
import 'package:signage_recce/features/live_recce/data/push_registrar.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/tracking_controller.dart';
import 'package:signage_recce/features/live_recce/data/tracking_health.dart';
import 'package:signage_recce/features/live_recce/presentation/tracking_details_section.dart';
import 'package:signage_recce/features/live_recce/data/tracking_store.dart';

class _Source implements PositionSource {
  var starts = 0;
  @override
  void start({required Duration interval, required void Function(GeoFix fix) onFix, required void Function(String reason) onFault}) => starts++;
  @override
  Future<void> stop() async {}
}

class _Native implements NativeTracking {
  _Native({this.canStart = true});
  final bool canStart;
  final starts = <List<String>>[];
  final grants = <String>[];
  final modes = <TrackingCaptureMode>[];
  var stops = 0;
  Map<String, dynamic> st = {};
  final inbox = <String, List<Map<String, dynamic>>>{}; // per user
  final acked = <String>[];
  final versions = <int>[];
  String? route;
  @override
  Future<bool> start({required String userId, required String deviceId, required Duration interval, required List<String> sessionIds, String baseUrl = '', String grant = '', TrackingCaptureMode captureMode = TrackingCaptureMode.interval, int configVersion = 1}) async {
    if (!canStart) return false;
    modes.add(captureMode);
    versions.add(configVersion);
    starts.add(sessionIds);
    grants.add(grant);
    return true;
  }

  @override
  Future<Map<String, dynamic>> status(String userId) async => st;

  @override
  Future<void> stop() async => stops++;
  @override
  Future<List<Map<String, dynamic>>> drain(String userId) async {
    final l = List<Map<String, dynamic>>.of(inbox[userId] ?? const []);
    return l;
  }

  @override
  Future<void> ack(String userId) async {
    acked.add(userId);
    inbox.remove(userId);
  }

  @override
  Future<String?> takeLaunchRoute() async {
    final r = route;
    route = null;
    return r;
  }

  @override
  void onRoute(void Function(String route) listener) {}
}

/// A phone app that can send stop evidence after End (config v4).
class _EvidenceNative extends _Native implements EvidenceUpload {
  final flushed = <String>[];
  @override
  Future<bool> flushEvidence({required String userId, required String deviceId, required String baseUrl, required String grant}) async {
    flushed.add(grant);
    return true;
  }
}

class _Api extends RecceApi {
  _Api({this.grant}) : super(Dio());
  String? grant;
  var grantCalls = 0;
  @override
  Future<String?> trackingGrant(String deviceId) async {
    grantCalls++;
    if (grant == null) throw Exception('server has no grant endpoint');
    return grant;
  }

  final bodies = <Map<String, dynamic>>[];
  final registered = <String>[];
  final removed = <String>[];
  @override
  Future<Map<String, dynamic>> postTrackingFixes(Map<String, dynamic> body) async {
    bodies.add(body);
    return {'accepted': <String>[], 'duplicate': <String>[], 'rejected': <Object>[], 'sessions': <Object>[]};
  }

  @override
  Future<void> registerDeviceToken(String token, {required String deviceId, String appVersion = ''}) async => registered.add(token);
  @override
  Future<void> removeDeviceToken(String token) async => removed.add(token);
}

class _LcApi extends _Api {
  @override
  Future<List<ProjectLifecycle>> projectLifecycles() async => [
        ProjectLifecycle.fromJson({'projectId': 'p1', 'sessionState': 'IN_PROGRESS', 'activeSession': {'id': 's1', 'projectCode': 'PRJ-4', 'tracking': {}}}),
      ];
}

class _Probe implements LocationProbe {
  var openedApp = 0;
  @override
  Future<bool> serviceEnabled() async => true;
  @override
  Future<LocationPermission> permission() async => LocationPermission.whileInUse;
  @override
  Future<LocationPermission> requestPermission() async => LocationPermission.whileInUse;
  @override
  Future<bool> openLocationSettings() async => true;
  @override
  Future<bool> openAppSettings() async {
    openedApp++;
    return true;
  }
}

Future<void> _until(bool Function() ok) async {
  final end = DateTime.now().add(const Duration(seconds: 10));
  while (!ok() && DateTime.now().isBefore(end)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Map<String, dynamic> _fix(String id, List<String> sessions) => {'eventId': id, 'capturedAt': DateTime.now().toUtc().toIso8601String(), 'lat': 9.9, 'lng': 78.1, 'accuracy': 10.0, 'source': 'PERIODIC', 'sessionIds': sessions};

void main() {
  late Directory dir;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    dir = Directory.systemTemp.createTempSync('ntrk');
  });
  tearDown(() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {/* left for OS cleanup */}
  });

  TrackingController make(_Api api, _Native n, _Source s) => TrackingController(api, source: s, native: n, store: TrackingStore(directory: () async => dir));

  test('the native service is the only collector: one start for two projects, in-app source never used', () async {
    final api = _Api(), n = _Native(), s = _Source();
    final c = make(api, n, s);
    await c.bind('u1');
    await c.sync({'s1': 'p1'});
    await _until(() => n.starts.isNotEmpty);
    await c.sync({'s1': 'p1', 's2': 'p2'}); // second project: same service, new session set
    expect(n.starts.first, ['s1']);
    expect(n.starts.last.toSet(), {'s1', 's2'});
    expect(s.starts, 0);
    await c.sync({'s2': 'p2'}); // ending one project does not stop the service
    expect(n.stops, 0);
    await c.sync({});
    expect(n.stops, 1); // stops only when no session is left
    c.dispose();
  });

  test('stop evidence left on the phone after End is sent with a fresh permission: no service start, one try, nothing while a session runs', () async {
    final api = _Api(grant: 'trk_${'a' * 40}'), n = _EvidenceNative(), s = _Source();
    n.st = {'evidencePending': 3};
    final c = make(api, n, s);
    await c.bind('u1');
    await c.sync({});
    await _until(() => n.flushed.isNotEmpty);
    expect(n.flushed, [api.grant]);
    await c.sendWaitingEvidence(); // within 2 minutes: not again
    expect(n.flushed, hasLength(1));
    expect(n.starts, isEmpty);
    expect(s.starts, 0);
    c.dispose();

    final n2 = _EvidenceNative()..st = {'evidencePending': 3, 'running': true};
    final c2 = make(_Api(grant: 'trk_${'b' * 40}'), n2, _Source());
    await c2.bind('u1');
    await c2.sendWaitingEvidence(); // the running service sends its own
    n2.st = {'evidencePending': 0};
    await c2.sendWaitingEvidence();
    expect(n2.flushed, isEmpty);
    c2.dispose();
  });

  test('points saved by the service while the app was closed keep their eventId and capture-time sessions, then upload once', () async {
    final api = _Api(), n = _Native(), s = _Source();
    n.inbox['u1'] = [_fix('d-n-1', ['s1']), _fix('d-n-2', ['s1', 's2'])];
    final c = make(api, n, s);
    await c.bind('u1');
    await c.sync({'s1': 'p1', 's2': 'p2'});
    await _until(() => api.bodies.isNotEmpty);
    final fixes = (api.bodies.first['fixes'] as List).cast<Map<String, dynamic>>();
    expect(fixes.map((f) => f['eventId']), ['d-n-1', 'd-n-2']);
    expect(fixes.first['sessionIds'], ['s1']); // not rewritten with the current set
    expect(fixes.last['sessionIds'], ['s1', 's2']);
    expect(n.acked, contains('u1')); // acknowledged only after saving in the queue
    c.dispose();
  });

  test('a manual (Current Location) reading handed over from the service keeps its source and request id, and is never sent as PERIODIC', () async {
    final api = _Api(), n = _Native(), s = _Source();
    n.inbox['u1'] = [
      _fix('d-n-1', ['s1']),
      {..._fix('ondemand:6b2527b580c64bfb07209548', ['s1']), 'source': 'ON_DEMAND', 'captureRequestId': '6b2527b580c64bfb07209548'},
    ];
    final c = make(api, n, s);
    await c.bind('u1');
    await c.sync({'s1': 'p1'});
    await _until(() => api.bodies.isNotEmpty);
    final fixes = (api.bodies.first['fixes'] as List).cast<Map<String, dynamic>>();
    expect(fixes.map((f) => f['source']), ['PERIODIC', 'ON_DEMAND']);
    expect(fixes.last['eventId'], 'ondemand:6b2527b580c64bfb07209548');
    expect(fixes.last['captureRequestId'], '6b2527b580c64bfb07209548');
    expect(fixes.first.containsKey('captureRequestId'), isFalse);
    c.dispose();
  });

  test('points taken under the old session set are drained before a new set is handed over', () async {
    final api = _Api(), n = _Native(), s = _Source();
    final c = make(api, n, s);
    await c.bind('u1');
    await c.sync({'s1': 'p1'});
    await _until(() => n.starts.isNotEmpty);
    n.inbox['u1'] = [_fix('d-n-9', ['s1'])];
    await c.sync({'s1': 'p1', 's2': 'p2'});
    await _until(() => api.bodies.isNotEmpty);
    expect(((api.bodies.first['fixes'] as List).single as Map)['sessionIds'], ['s1']);
    c.dispose();
  });

  test("another person's native entries are never read: only the signed-in user's inbox is drained", () async {
    final api = _Api(), n = _Native(), s = _Source();
    n.inbox['u2'] = [_fix('other-1', ['sX'])];
    final c = make(api, n, s);
    await c.bind('u1');
    await c.sync({'s1': 'p1'});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(api.bodies, isEmpty);
    expect(n.inbox['u2'], isNotNull); // untouched, waits for u2
    c.dispose();
  });

  test('a GPS fault written by the service becomes the tracking cause; a newer point clears it', () async {
    final api = _Api(), n = _Native(), s = _Source();
    n.st = {'active': true}; // the service is running and wrote the fault (not a leftover of an earlier run)
    n.inbox['u1'] = [{'kind': 'fault', 'eventId': 'f1', 'at': DateTime.now().toUtc().toIso8601String(), 'reason': 'GPS_DISABLED', 'sessionIds': ['s1']}];
    final c = make(api, n, s);
    await c.bind('u1');
    await c.sync({'s1': 'p1'});
    await _until(() => c.cause == TrackingCause.gpsDisabled);
    expect(c.cause, TrackingCause.gpsDisabled);
    n.inbox['u1'] = [_fix('d-n-3', ['s1'])];
    await c.drainNative();
    expect(c.fault, isNull);
    c.dispose();
  });

  test('when the native service cannot start, the in-app source is the one collector (no duplicates)', () async {
    final api = _Api(), n = _Native(canStart: false), s = _Source();
    final c = make(api, n, s);
    await c.bind('u1');
    await c.sync({'s1': 'p1'});
    await _until(() => s.starts > 0);
    expect(s.starts, 1);
    c.dispose();
  });

  test('launch route of a tapped notification is read once', () async {
    final n = _Native()..route = 'tracking_status';
    final c = make(_Api(), n, _Source());
    expect(await c.takeLaunchRoute(), 'tracking_status');
    expect(await c.takeLaunchRoute(), isNull);
    c.dispose();
  });

  group('service interruption diagnostics (Android 10 Deva case)', () {
    final from = DateTime(2026, 12, 17, 19, 17), to = DateTime(2026, 12, 18, 10, 32);
    Map<String, dynamic> diag() => {
          'active': true,
          'interruptedFrom': from.millisecondsSinceEpoch,
          'interruptedTo': to.millisecondsSinceEpoch,
          'batteryRestricted': true,
          'sdk': 29,
        };

    test('hand-over mode (no grant): the interruption window and battery state still reach the screen', () async {
      final api = _Api(), n = _Native(), s = _Source();
      final c = make(api, n, s);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      n.st = diag();
      await c.pollNative();
      expect(c.interruptedFrom, from);
      expect(c.interruptedTo, to);
      expect(c.batteryRestricted, isTrue);
      expect(c.serviceStartError, isNull);
      c.dispose();
    });

    test('upload mode: same diagnostics; a refused foreground start is shown as an interruption, never hidden', () async {
      final api = _Api(grant: 'trk_${'b' * 40}'), n = _Native(), s = _Source();
      final c = make(api, n, s);
      await c.bind('u1');
      n.st = {'active': true, 'uploading': true, 'needsGrant': false};
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      n.st = {...n.st, ...diag(), 'fgError': 'ForegroundServiceStartNotAllowedException'};
      await c.pollNative();
      expect(c.interruptedFrom, from);
      expect(c.batteryRestricted, isTrue);
      expect(c.serviceStartError, 'ForegroundServiceStartNotAllowedException');
      n.st = {'active': true, 'uploading': true, 'needsGrant': false, 'batteryRestricted': false};
      await c.pollNative();
      expect(c.interruptedFrom, isNull); // the service no longer reports one
      expect(c.batteryRestricted, isFalse);
      c.dispose();
    });
  });

  testWidgets('status screen: tells the stop window and the battery restriction, and opens app settings only on tap', (tester) async {
    final api = _LcApi(), n = _Native(), s = _Source(), probe = _Probe();
    late TrackingController c;
    late ProjectLifecycleController lc;
    await tester.runAsync(() async {
      c = make(api, n, s);
      await c.bind('u1');
      lc = ProjectLifecycleController(api, tracking: c);
      await lc.loadAll();
      await _until(() => n.starts.isNotEmpty);
      n.st = {'active': true, 'interruptedFrom': DateTime(2026, 12, 17, 19, 17).millisecondsSinceEpoch, 'interruptedTo': DateTime(2026, 12, 18, 10, 32).millisecondsSinceEpoch, 'batteryRestricted': true};
      await c.pollNative();
    });
    await tester.pumpWidget(MultiProvider(
      providers: [
        ChangeNotifierProvider<TrackingController>.value(value: c),
        ChangeNotifierProvider<ProjectLifecycleController>.value(value: lc),
      ],
      child: MaterialApp(
        theme: AppTheme.light(),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: TrackingStatusScreen(probe: probe),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('tracking-interrupted')), findsOneWidget);
    expect(find.textContaining('17/12 7:17 PM'), findsOneWidget);
    expect(find.textContaining('18/12 10:32 AM'), findsOneWidget);
    expect(find.byKey(const ValueKey('tracking-battery-tip')), findsOneWidget);
    expect(probe.openedApp, 0); // never opened by itself
    await tester.ensureVisible(find.byKey(const ValueKey('tracking-battery-settings')));
    await tester.tap(find.byKey(const ValueKey('tracking-battery-settings')));
    await tester.pump();
    expect(probe.openedApp, 1);
    c.dispose();
  });

  group('background upload by the service (no app screen needed)', () {
    test('with a grant the service uploads itself; Flutter never drains its queue; screen state comes from the service', () async {
      final api = _Api(grant: 'trk_${'a' * 40}'), n = _Native(), s = _Source();
      final c = make(api, n, s);
      await c.bind('u1');
      n.st = {'active': true, 'uploading': true, 'needsGrant': false, 'lastFixAt': DateTime.now().millisecondsSinceEpoch, 'lastSyncAt': DateTime.now().millisecondsSinceEpoch, 'uploadError': null, 'fault': null, 'pending': 2};
      n.inbox['u1'] = [_fix('d-n-50', ['s1'])]; // owned by the service now
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      await c.pollNative();
      expect(n.grants.last, 'trk_${'a' * 40}');
      expect(c.backgroundUpload, isTrue);
      expect(api.bodies, isEmpty); // nothing sent twice from Flutter
      expect(n.acked, isEmpty);
      expect(c.pending, 2);
      n.st = {...n.st, 'uploadError': 'NETWORK'};
      await c.pollNative();
      expect(c.cause, TrackingCause.offline); // internet, not GPS
      n.st = {...n.st, 'uploadError': null, 'fault': 'GPS_DISABLED'};
      await c.pollNative();
      expect(c.cause, TrackingCause.gpsDisabled);
      c.dispose();
    });

    test('expired permission: a new one is requested; if refused, Flutter takes the queue over (one owner, nothing lost)', () async {
      final api = _Api(grant: 'trk_${'b' * 40}'), n = _Native(), s = _Source();
      final c = make(api, n, s);
      await c.bind('u1');
      n.st = {'active': true, 'uploading': true, 'needsGrant': false, 'pending': 0};
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      n.st = {'active': true, 'uploading': false, 'needsGrant': true, 'pending': 1};
      await c.pollNative();
      expect(n.grants.length, 2); // handed a fresh permission
      api.grant = null; // the server refuses now (signed out elsewhere, older server)
      n.inbox['u1'] = [_fix('d-n-60', ['s1'])];
      await c.pollNative();
      await _until(() => api.bodies.isNotEmpty);
      expect(c.backgroundUpload, isFalse);
      expect(((api.bodies.single['fixes'] as List).single as Map)['eventId'], 'd-n-60');
      c.dispose();
    });

    test('End of the last project: the service stops first, then its unsent points move to the app queue', () async {
      final api = _Api(grant: 'trk_${'c' * 40}'), n = _Native(), s = _Source();
      final c = make(api, n, s);
      await c.bind('u1');
      n.st = {'active': true, 'uploading': true, 'pending': 1};
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      n.inbox['u1'] = [_fix('d-n-70', ['s1'])];
      await c.sync({});
      expect(n.stops, 1);
      await _until(() => api.bodies.isNotEmpty);
      expect(((api.bodies.single['fixes'] as List).single as Map)['eventId'], 'd-n-70');
      c.dispose();
    });

    test('sign in again: points left by a stopped service are taken over for that person only', () async {
      final api = _Api(), n = _Native(), s = _Source();
      n.st = {'active': false};
      n.inbox['u1'] = [_fix('d-n-80', ['s1'])];
      n.inbox['u2'] = [_fix('d-n-81', ['s9'])];
      final c = make(api, n, s);
      await c.bind('u1');
      await _until(() => api.bodies.isNotEmpty);
      expect(((api.bodies.single['fixes'] as List).single as Map)['eventId'], 'd-n-80');
      expect(n.inbox['u2'], isNotNull);
      c.dispose();
    });
  });

  group('capture mode (Phase 3b)', () {
    int ago(Duration d) => DateTime.now().subtract(d).millisecondsSinceEpoch;
    Map<String, dynamic> svc(Map<String, dynamic> extra) => {'active': true, 'uploading': true, 'needsGrant': false, 'uploadError': null, 'fault': null, 'pending': 0, ...extra};

    test('INTERVAL is the default: every start asks the service for INTERVAL', () async {
      final api = _Api(), n = _Native(), s = _Source();
      final c = make(api, n, s);
      expect(c.captureMode, TrackingCaptureMode.interval);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      await c.sync({'s1': 'p1', 's2': 'p2'});
      expect(n.modes, isNotEmpty);
      expect(n.modes.every((m) => m == TrackingCaptureMode.interval), isTrue);
      c.dispose();
    });

    test('MOTION is passed through on the first start, a session change and a renewed grant', () async {
      final api = _Api(grant: 'trk_${'b' * 40}'), n = _Native(), s = _Source();
      final c = TrackingController(api, source: s, native: n, store: TrackingStore(directory: () async => dir), captureMode: TrackingCaptureMode.motion);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      await c.sync({'s1': 'p1', 's2': 'p2'});
      n.st = svc({'needsGrant': true});
      await c.pollNative(); // asks for a new grant and restarts the service with it
      expect(n.modes.length, greaterThanOrEqualTo(3));
      expect(n.modes.every((m) => m == TrackingCaptureMode.motion), isTrue);
      expect(s.starts, 0);
      c.dispose();
    });

    test('start arguments keep every existing key and add captureMode (INTERVAL by default)', () {
      final def = MethodChannelNativeTracking.startArguments(userId: 'u1', deviceId: 'd1', interval: const Duration(minutes: 10), sessionIds: ['s1'], baseUrl: 'http://x/api/v1', grant: 'g');
      expect(def, {'userId': 'u1', 'deviceId': 'd1', 'intervalMs': 600000, 'sessionIds': ['s1'], 'baseUrl': 'http://x/api/v1', 'grant': 'g', 'captureMode': 'INTERVAL', 'configVersion': 1});
      final mo = MethodChannelNativeTracking.startArguments(userId: 'u1', deviceId: 'd1', interval: const Duration(minutes: 10), sessionIds: ['s1'], captureMode: TrackingCaptureMode.motion);
      expect(mo['captureMode'], 'MOTION');
      expect(mo['intervalMs'], 600000);
      expect(TrackingCaptureMode.parse(null), TrackingCaptureMode.interval);
      expect(TrackingCaptureMode.parse('FAST'), TrackingCaptureMode.interval);
      expect(TrackingCaptureMode.parse('MOTION'), TrackingCaptureMode.motion);
    });

    test('INTERVAL watchdog is unchanged: a recent reading or heartbeat never hides an old last point', () async {
      final api = _Api(grant: 'trk_${'c' * 40}'), n = _Native(), s = _Source();
      final c = make(api, n, s);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      n.st = svc({'lastFixAt': ago(const Duration(minutes: 20)), 'lastObservedAt': ago(const Duration(minutes: 1)), 'lastHeartbeatAt': ago(const Duration(minutes: 1))});
      await c.pollNative();
      expect(c.serviceMode, isNull); // an older service reports no mode: INTERVAL rules
      expect(c.interrupted, isTrue);
      n.st = {...n.st, 'captureMode': 'INTERVAL'};
      await c.pollNative();
      expect(c.serviceMode, TrackingCaptureMode.interval);
      expect(c.interrupted, isTrue);
      n.st = {...n.st, 'lastFixAt': ago(const Duration(minutes: 5))};
      await c.pollNative();
      expect(c.interrupted, isFalse);
      c.dispose();
    });

    test('MOTION interruption is measured from the newest point or valid reading; a heartbeat never hides a GPS stall', () async {
      final api = _Api(grant: 'trk_${'d' * 40}'), n = _Native(), s = _Source();
      final c = TrackingController(api, source: s, native: n, store: TrackingStore(directory: () async => dir), captureMode: TrackingCaptureMode.motion);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      // Stopped for an hour (no point stored), but GPS readings keep arriving: not interrupted.
      n.st = svc({'captureMode': 'MOTION', 'lastFixAt': ago(const Duration(minutes: 60)), 'lastObservedAt': ago(const Duration(minutes: 1))});
      await c.pollNative();
      expect(c.serviceMode, TrackingCaptureMode.motion);
      expect(c.interrupted, isFalse);
      expect(c.lastFixAt!.isBefore(DateTime.now().subtract(const Duration(minutes: 59))), isTrue); // the point time is not moved
      c.dispose();

      final n2 = _Native();
      final c2 = TrackingController(_Api(grant: 'trk_${'e' * 40}'), source: _Source(), native: n2, store: TrackingStore(directory: () async => dir), captureMode: TrackingCaptureMode.motion);
      await c2.bind('u2');
      await c2.sync({'s1': 'p1'});
      await _until(() => n2.starts.isNotEmpty);
      n2.st = svc({'captureMode': 'MOTION', 'lastFixAt': ago(const Duration(minutes: 60)), 'lastObservedAt': ago(const Duration(minutes: 20)), 'lastHeartbeatAt': ago(const Duration(minutes: 3))});
      await c2.pollNative();
      // The service is alive (recent heartbeat) but GPS gave nothing usable for 20 minutes: a GPS monitoring stall, still reported.
      expect(c2.interrupted, isTrue);
      expect(c2.health, TrackingHealthState.monitoringInterrupted);
      n2.st = {...n2.st, 'lastObservedAt': ago(const Duration(minutes: 2))};
      await c2.pollNative();
      expect(c2.interrupted, isFalse); // a usable reading again
      c2.dispose();
    });

    test('the server decides: MOTION only with a grant that says MOTION; no grant or an older server keeps INTERVAL', () async {
      final api = _Api(grant: 'trk_${'f' * 40}')..lastGrantCaptureMode = 'MOTION';
      final n = _Native(), s = _Source();
      final c = make(api, n, s);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      expect(n.modes.last, TrackingCaptureMode.motion);
      expect(c.effectiveCaptureMode, TrackingCaptureMode.motion);
      c.dispose();

      final old = _Api(grant: 'trk_${'g' * 40}'); // older server: no captureMode in the grant answer
      final n2 = _Native();
      final c2 = make(old, n2, _Source());
      await c2.bind('u2');
      await c2.sync({'s1': 'p1'});
      await _until(() => n2.starts.isNotEmpty);
      expect(n2.modes.single, TrackingCaptureMode.interval);
      c2.dispose();

      final none = _Api()..lastGrantCaptureMode = 'MOTION'; // grant endpoint fails: no grant, so never MOTION
      final n3 = _Native();
      final c3 = make(none, n3, _Source());
      await c3.bind('u3');
      await c3.sync({'s1': 'p1'});
      await _until(() => n3.starts.isNotEmpty);
      expect(n3.modes.single, TrackingCaptureMode.interval);
      c3.dispose();
    });

    test('tracking config v2 (25 m / 20 s stationary) reaches the service only with a MOTION grant that says version 2', () async {
      final api = _Api(grant: 'trk_${'v' * 40}')
        ..lastGrantCaptureMode = 'MOTION'
        ..lastGrantConfigVersion = 2;
      final n = _Native();
      final c = make(api, n, _Source());
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      expect(n.versions.last, 2);
      expect(c.effectiveConfigVersion, 2);
      c.dispose();

      final interval = _Api(grant: 'trk_${'w' * 40}')..lastGrantConfigVersion = 2; // INTERVAL grant: never v2
      final n2 = _Native();
      final c2 = make(interval, n2, _Source());
      await c2.bind('u2');
      await c2.sync({'s1': 'p1'});
      await _until(() => n2.starts.isNotEmpty);
      expect(n2.versions.single, 1);
      c2.dispose();

      expect(MethodChannelNativeTracking.startArguments(userId: 'u', deviceId: 'd', interval: const Duration(minutes: 10), sessionIds: const ['s'])['configVersion'], 1);
    });

    test('a MOTION service whose grant is refused later is moved back to INTERVAL, and Flutter takes the queue over', () async {
      final api = _Api(grant: 'trk_${'h' * 40}')..lastGrantCaptureMode = 'MOTION';
      final n = _Native(), s = _Source();
      final c = make(api, n, s);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      expect(n.modes.last, TrackingCaptureMode.motion);
      api.grant = null; // the server now refuses a new grant
      n.st = svc({'needsGrant': true, 'captureMode': 'MOTION'});
      await c.pollNative();
      expect(n.modes.last, TrackingCaptureMode.interval);
      expect(n.grants.last, '');
      expect(c.backgroundUpload, isFalse);
      c.dispose();
    });

    test('a heartbeat is status only: no GPS point is queued, uploaded or used as the last point', () async {
      final api = _Api(), n = _Native(), s = _Source(); // no grant: hand-over mode drains the GPS inbox
      final c = TrackingController(api, source: s, native: n, store: TrackingStore(directory: () async => dir), captureMode: TrackingCaptureMode.motion);
      await c.bind('u1');
      await c.sync({'s1': 'p1'});
      await _until(() => n.starts.isNotEmpty);
      n.st = svc({'uploading': false, 'captureMode': 'MOTION', 'lastHeartbeatAt': ago(const Duration(seconds: 10))});
      await c.pollNative();
      expect(c.lastHeartbeatAt, isNotNull);
      expect(c.lastFixAt, isNull);
      expect(c.pending, 0);
      expect(n.acked, isEmpty); // nothing drained
      await c.flush();
      expect(api.bodies, isEmpty);
      c.dispose();
    });
  });

  group('push registration', () {
    test('registers the token for the signed-in person and removes it on sign out; failures never throw', () async {
      final api = _Api();
      final src = _Src('T' * 30);
      final p = PushRegistrar(api, source: src);
      await p.register('dev-1');
      expect(api.registered, ['T' * 30]);
      await p.unregister();
      expect(api.removed, ['T' * 30]);
      final none = PushRegistrar(api, source: _Src(null)); // Firebase not configured
      await none.register('dev-1');
      expect(api.registered.length, 1);
      await none.unregister();
      expect(api.removed.length, 1);
    });
  });
  group('Phase 3e diagnostics and health', () {
    int ago(Duration d) => DateTime.now().subtract(d).millisecondsSinceEpoch;
    Map<String, dynamic> svc(Map<String, dynamic> extra) => {'active': true, 'uploading': true, 'needsGrant': false, 'uploadError': null, 'fault': null, 'pending': 0, 'permission': true, 'gpsOn': true, ...extra};

    test('an older service (no diagnostic keys) reads as not reported, never as zero activity', () {
      final d = TrackingDiagnostics.fromStatus({'active': true});
      expect(d.lastMonitorAt, isNull);
      expect(d.lastDecision, isNull);
      expect(d.lastDistanceM, isNull);
      expect(d.acceptedCount, 0);
      expect(d.gpsRecovering, isFalse);
      expect(d.lastRecoveryAt, isNull);
      expect(d.degradedSource, isNull);
      expect(TrackingDecision.parse('SOMETHING'), isNull);
    });

    test('GPS recovery and source diagnostics are read from the service, and a running recheck shows in the health', () {
      final d = TrackingDiagnostics.fromStatus({'gpsRecovering': true, 'lastRecoveryAt': ago(const Duration(seconds: 30)), 'recoveryCount': 2, 'monitoringDegraded': 'PASSIVE_ONLY', 'pendingHeartbeats': 3});
      expect(d.gpsRecovering, isTrue);
      expect(d.recoveryCount, 2);
      expect(d.degradedSource, 'PASSIVE_ONLY');
      expect(d.pendingHeartbeats, 3);
      expect(d, TrackingDiagnostics.fromStatus({'gpsRecovering': true, 'lastRecoveryAt': d.lastRecoveryAt!.millisecondsSinceEpoch, 'recoveryCount': 2, 'monitoringDegraded': 'PASSIVE_ONLY', 'pendingHeartbeats': 3}));
      TrackingHealthState? h({bool interrupted = false}) =>
          trackingHealthOf(tracking: true, interrupted: interrupted, fault: null, pending: 0, motionState: 'STATIONARY', lastFixAt: null, lastSyncAt: null, diag: d);
      expect(h(), TrackingHealthState.gpsRecovering);
      expect(h(interrupted: true), TrackingHealthState.monitoringInterrupted); // a real interruption is never hidden by a recheck
    });

    test('health order: permission > location > interrupted > validation > upload > stationary > synced > active', () {
      final now = DateTime.now();
      TrackingHealthState? h({bool tracking = true, bool interrupted = false, String? fault, int pending = 0, String? motion, DateTime? fix, DateTime? sync, TrackingDiagnostics? diag}) =>
          trackingHealthOf(tracking: tracking, interrupted: interrupted, fault: fault, pending: pending, motionState: motion, lastFixAt: fix, lastSyncAt: sync, diag: diag);
      expect(h(tracking: false), isNull);
      expect(h(diag: const TrackingDiagnostics(permission: false), interrupted: true, pending: 3), TrackingHealthState.locationPermissionRequired);
      expect(h(fault: 'GPS_DISABLED', interrupted: true), TrackingHealthState.locationUnavailable);
      expect(h(interrupted: true, pending: 2), TrackingHealthState.monitoringInterrupted);
      expect(h(diag: const TrackingDiagnostics(lastDecision: TrackingDecision.validationPending), pending: 1), TrackingHealthState.gpsValidationPending);
      expect(h(pending: 1, motion: 'STATIONARY'), TrackingHealthState.uploadPending); // a queued point is not synced
      expect(h(motion: 'STATIONARY', fix: now, sync: now), TrackingHealthState.stationary);
      expect(h(fix: now.subtract(const Duration(seconds: 5)), sync: now), TrackingHealthState.serverSynced);
      expect(h(fix: now, sync: now.subtract(const Duration(minutes: 1))), TrackingHealthState.monitoringActive); // newer point not yet confirmed
      expect(h(), TrackingHealthState.monitoringActive);
    });

    testWidgets('MOTION details: real counters and decision from the service; heartbeat and monitoring kept apart from the point time', (tester) async {
      late TrackingController c;
      late _Native n;
      await tester.runAsync(() async {
        final api = _Api(grant: 'trk_${'h' * 40}');
        n = _Native();
        c = TrackingController(api, source: _Source(), native: n, store: TrackingStore(directory: () async => dir), captureMode: TrackingCaptureMode.motion);
        await c.bind('u1');
        await c.sync({'s1': 'p1'});
        await _until(() => n.starts.isNotEmpty);
        n.st = svc({'captureMode': 'MOTION', 'motionState': 'MOVING', 'lastFixAt': ago(const Duration(minutes: 3)), 'lastSyncAt': ago(const Duration(minutes: 2)),
          'lastMonitorAt': ago(const Duration(seconds: 20)), 'lastDecision': 'BELOW_50M', 'acceptedCount': 4, 'rejectedCount': 1, 'skippedCount': 6, 'lastDistanceM': 31, 'lastAccuracyM': 8,
          'lastHeartbeatAt': 0, 'serviceStartedAt': ago(const Duration(minutes: 30))});
        await c.pollNative();
      });
      expect(c.diagnostics!.lastDecision, TrackingDecision.below50m);
      expect(c.diagnostics!.acceptedCount, 4);
      expect(c.motionState, 'MOVING');
      expect(c.health, TrackingHealthState.serverSynced);
      expect(c.lastFixAt!.isBefore(c.diagnostics!.lastMonitorAt!), isTrue); // a monitoring cycle is not a new point
      await tester.pumpWidget(ChangeNotifierProvider<TrackingController>.value(
        value: c,
        child: MaterialApp(theme: AppTheme.light(), supportedLocales: AppLocalizations.supportedLocales, localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(body: SingleChildScrollView(child: TrackingDetailsSection(t: c)))),
      ));
      await tester.pumpAndSettle();
      expect(find.textContaining('Movement-based'), findsOneWidget);
      expect(find.text('Below 50 m (not stored)'), findsOneWidget);
      expect(find.text('4 / 1 / 6'), findsOneWidget);
      expect(find.text('31 m · ±8 m'), findsOneWidget);
      expect(find.byKey(const ValueKey('tracking-detail-heartbeat')), findsOneWidget);
      expect(tester.widget<Text>(find.byKey(const ValueKey('tracking-detail-heartbeat'))).data, '—'); // no heartbeat: never invented
      await tester.runAsync(() async => c.dispose());
    });

    testWidgets('INTERVAL details hide the MOTION-only rows and say so honestly', (tester) async {
      late TrackingController c;
      await tester.runAsync(() async {
        final n = _Native();
        c = make(_Api(grant: 'trk_${'i' * 40}'), n, _Source());
        await c.bind('u1');
        await c.sync({'s1': 'p1'});
        await _until(() => n.starts.isNotEmpty);
        n.st = svc({'captureMode': 'INTERVAL', 'lastFixAt': ago(const Duration(minutes: 4)), 'lastMonitorAt': ago(const Duration(minutes: 4)), 'pending': 2});
        await c.pollNative();
      });
      expect(c.health, TrackingHealthState.uploadPending);
      await tester.pumpWidget(ChangeNotifierProvider<TrackingController>.value(
        value: c,
        child: MaterialApp(theme: AppTheme.light(), supportedLocales: AppLocalizations.supportedLocales, localizationsDelegates: AppLocalizations.localizationsDelegates,
            home: Scaffold(body: SingleChildScrollView(child: TrackingDetailsSection(t: c)))),
      ));
      await tester.pumpAndSettle();
      expect(find.text('Interval (about every 10 min)'), findsOneWidget);
      expect(find.byKey(const ValueKey('tracking-detail-decision')), findsNothing);
      expect(find.text('2 point(s) waiting'), findsOneWidget);
      await tester.runAsync(() async => c.dispose());
    });
  });
}

class _Src implements PushTokenSource {
  _Src(this._t);
  final String? _t;
  @override
  Future<String?> token() async => _t;
  @override
  Stream<String> get refreshes => const Stream.empty();
  @override
  Future<void> deleteToken() async {}
  @override
  Stream<String> get taps => const Stream<String>.empty();
  @override
  Future<String?> launchTap() async => null;
}
