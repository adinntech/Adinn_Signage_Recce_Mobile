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
  var stops = 0;
  Map<String, dynamic> st = {};
  final inbox = <String, List<Map<String, dynamic>>>{}; // per user
  final acked = <String>[];
  String? route;
  @override
  Future<bool> start({required String userId, required String deviceId, required Duration interval, required List<String> sessionIds, String baseUrl = '', String grant = ''}) async {
    if (!canStart) return false;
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
