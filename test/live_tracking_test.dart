import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/data/models/models.dart' show GeoFix;
import 'package:signage_recce/data/services/location_service.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_controller.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_models.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/tracking_controller.dart';
import 'package:signage_recce/features/live_recce/data/tracking_store.dart';

class _Source implements PositionSource {
  void Function(GeoFix)? onFix;
  void Function(String)? onFault;
  var starts = 0, stops = 0;
  @override
  void start({required Duration interval, required void Function(GeoFix fix) onFix, required void Function(String reason) onFault}) {
    starts++;
    this.onFix = onFix;
    this.onFault = onFault;
  }

  @override
  Future<void> stop() async => stops++;
}

class _Api extends RecceApi {
  _Api() : super(Dio());
  final bodies = <Map<String, dynamic>>[];
  Object? fail;
  List<Map<String, dynamic>> sessions = [];
  Map<String, dynamic>? endGps, endUnavailable;

  @override
  Future<Map<String, dynamic>> postTrackingFixes(Map<String, dynamic> body) async {
    bodies.add(body);
    if (fail != null) throw fail!;
    return {'accepted': <String>[], 'duplicate': <String>[], 'rejected': <Object>[], 'sessions': sessions};
  }

  @override
  Future<ProjectLifecycle> endProject(String projectId, {required String idempotencyKey, Map<String, dynamic>? gps, Map<String, dynamic>? locationUnavailable, String? deviceId, Map<String, dynamic>? offline, String? endSource}) async {
    endGps = gps;
    endUnavailable = locationUnavailable;
    return ProjectLifecycle.fromJson({'projectId': projectId, 'sessionState': 'ENDED'});
  }

  @override
  Future<List<ProjectLifecycle>> projectLifecycles() async => [
        ProjectLifecycle.fromJson({'projectId': 'p1', 'sessionState': 'IN_PROGRESS', 'activeSession': {'id': 's1', 'projectCode': 'PRJ-1', 'tracking': {}}}),
      ];
}

class _Gps implements LocationService {
  _Gps(this.error);
  final LocationException? error;
  @override
  Future<GeoFix> currentFix({Duration timeout = const Duration(seconds: 20)}) async {
    if (error != null) throw error!;
    return GeoFix(latitude: 9.9, longitude: 78.1, accuracyM: 8, capturedAt: DateTime.now());
  }

  @override
  Future<bool> openSettings({bool appSettings = false}) async => true;
}

/// Waits until [ok] holds (real file writes and the upload run asynchronously; a fixed sleep is flaky when the whole suite runs).
Future<void> _until(bool Function() ok, {Duration max = const Duration(seconds: 10)}) async {
  final end = DateTime.now().add(max);
  while (!ok()) {
    if (DateTime.now().isAfter(end)) return; // the assertion after it reports what is wrong
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

GeoFix _fix([DateTime? at]) => GeoFix(latitude: 9.9, longitude: 78.1, accuracyM: 10, capturedAt: at ?? DateTime.now());

void main() {
  late Directory dir;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    dir = Directory.systemTemp.createTempSync('trk');
  });
  tearDown(() async {
    // A queue write of the test may still be finishing on Windows; temp-folder cleanup is not part of what is tested.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // left for the OS temp cleanup
    }
  });
  TrackingStore store() => TrackingStore(directory: () async => dir);

  test('store keeps entries across a restart; another login neither reads nor deletes them', () async {
    final a = store();
    await a.bind('u1');
    await a.add({'eventId': 'e1', 'sessionIds': ['s1']});
    await a.add({'eventId': 'e1', 'sessionIds': ['s1']}); // same event id is kept once
    expect(a.length, 1);
    final b = store();
    await b.bind('u1');
    expect(b.length, 1);
    final c = store();
    await c.bind('u2');
    expect(c.length, 0); // u2 sees nothing of u1
    expect(dir.listSync().whereType<File>().where((f) => f.path.endsWith('tracking_u1.jsonl')).length, 1); // and u1's file is kept
    final d = store();
    await d.bind('u1');
    expect(d.head(10).single['eventId'], 'e1'); // event id and sessions preserved
    expect(d.head(10).single['sessionIds'], ['s1']);
  });

  test('unreadable lines are kept aside (not lost), good lines still load; a crash between temp and rename is recovered', () async {
    File('${dir.path}/tracking_u1.jsonl').writeAsStringSync('{"eventId":"ok1","sessionIds":["s1"]}\n{"eventId":"half","sess\n');
    final a = store();
    await a.bind('u1');
    expect(a.length, 1);
    expect((await a.heldLines()).single, contains('UNREADABLE'));
    // Only the temp copy exists (killed after writing it, before the rename).
    File('${dir.path}/tracking_u3.jsonl.tmp').writeAsStringSync('{"eventId":"t1","sessionIds":["s9"]}\n');
    final b = store();
    await b.bind('u3');
    expect(b.length, 1);
  });

  test('many quick writes do not lose entries', () async {
    final a = store();
    await a.bind('u1');
    final all = [for (var i = 0; i < 60; i++) a.add({'eventId': 'q$i', 'sessionIds': ['s1']})];
    unawaited(a.remove({'q3'}));
    await Future.wait(all);
    await a.remove({'q4'});
    final b = store();
    await b.bind('u1');
    expect(b.length, 58);
  });

  test('account switch: u1 points wait, u2 never uploads them, u1 sends them after signing in again', () async {
    final api = _Api()..fail = const ApiException(code: 'NETWORK_ERROR', message: 'offline');
    final src = _Source();
    final t = TrackingController(api, source: src, store: store());
    await t.bind('u1');
    await t.sync({'s1': 'p1'});
    src.onFix!(_fix());
    await _until(() => t.pending == 1 && api.bodies.isNotEmpty);
    expect(t.pending, 1);
    await t.bind('u2'); // u1 signs out, u2 signs in
    expect(t.pending, 0);
    api.fail = null;
    api.bodies.clear();
    await t.flush();
    expect(api.bodies, isEmpty); // nothing of u1 went out with u2's token
    await t.bind('u1');
    await _until(() => api.bodies.isNotEmpty && t.pending == 0);
    expect(api.bodies.length, 1);
    expect(((api.bodies.single['fixes'] as List).single as Map)['sessionIds'], ['s1']);
    expect(t.pending, 0);
    t.dispose();
  });

  test('a batch the server cannot read (422) is held aside, not deleted', () async {
    final api = _Api()..fail = const ApiException(code: 'VALIDATION_ERROR', message: 'bad', statusCode: 422);
    final src = _Source();
    final st = store();
    final t = TrackingController(api, source: src, store: st);
    await t.bind('u1');
    await t.sync({'s1': 'p1'});
    src.onFix!(_fix());
    await _until(() => t.pending == 0 && api.bodies.isNotEmpty);
    expect(t.pending, 0);
    expect((await st.heldLines()).single, contains('REFUSED_422'));
    t.dispose();
  });

  test('shop open / close are queued with the project session; nothing without an active session', () async {
    final api = _Api();
    final src = _Source();
    final t = TrackingController(api, source: src, store: store());
    await t.bind('u1');
    t.shopOpened('site1', 'p1'); // no session yet
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(api.bodies, isEmpty);
    await t.sync({'s1': 'p1', 's2': 'p2'});
    t.shopOpened('site1', 'p1');
    t.shopClosed('site1', background: true);
    await _until(() => api.bodies.expand((b) => (b['shopEvents'] as List)).length >= 2);
    final events = api.bodies.expand((b) => (b['shopEvents'] as List)).cast<Map>().toList();
    expect(events.map((e) => '${e['kind']}:${e['reason']}').toList(), ['OPEN:OPENED', 'CLOSE:BACKGROUND']);
    expect(events.first['sessionIds'], ['s1']); // only project p1's session
    // The project ends while a shop is open: the interaction closes with the ended session.
    t.shopOpened('site1', 'p1');
    await t.sync({'s2': 'p2'});
    await _until(() => api.bodies.expand((b) => (b['shopEvents'] as List)).length >= 4);
    final last = api.bodies.expand((b) => (b['shopEvents'] as List)).cast<Map>().last;
    expect('${last['kind']}:${last['reason']}', 'CLOSE:SESSION_ENDED');
    expect(last['sessionIds'], ['s1']);
    t.dispose();
  });

  test('cause: offline is reported as offline, not as GPS off', () async {
    final api = _Api()..fail = const ApiException(code: 'NETWORK_ERROR', message: 'offline');
    final src = _Source();
    final t = TrackingController(api, source: src, store: store());
    await t.bind('u1');
    await t.sync({'s1': 'p1'});
    src.onFix!(_fix());
    await _until(() => t.cause == TrackingCause.offline);
    expect(t.cause, TrackingCause.offline);
    src.onFault!('GPS_DISABLED');
    expect(t.cause, TrackingCause.gpsDisabled);
    t.dispose();
  });

  test('first session starts ONE service, more sessions share it, the last End stops it', () async {
    final src = _Source();
    final t = TrackingController(_Api(), source: src, store: store());
    await t.bind('u1');
    await t.sync({'s1': 'p1'});
    await t.sync({'s1': 'p1', 's2': 'p2'});
    expect(src.starts, 1);
    await t.sync({'s2': 'p2'});
    expect(src.stops, 0);
    await t.sync({});
    expect(src.stops, 1);
    expect(t.tracking, false);
  });

  test('a point is saved with every active session as a candidate and sent; success empties the queue', () async {
    final api = _Api();
    final t = TrackingController(api, source: _Source(), store: store());
    final src = _Source();
    final t2 = TrackingController(api, source: src, store: store());
    await t2.bind('u1');
    await t2.sync({'s1': 'p1', 's2': 'p2'});
    src.onFix!(_fix());
    await _until(() => api.bodies.isNotEmpty && t2.pending == 0);
    expect(api.bodies.length, 1);
    final f = (api.bodies.first['fixes'] as List).first as Map;
    expect(f['sessionIds'], ['s1', 's2']);
    expect(f['source'], 'PERIODIC');
    expect(t2.pending, 0);
    t.dispose();
  });

  test('offline keeps the points (nothing lost), later flush sends them once', () async {
    final api = _Api()..fail = const ApiException(code: 'NETWORK_ERROR', message: 'offline');
    final src = _Source();
    final t = TrackingController(api, source: src, store: store());
    await t.bind('u1');
    await t.sync({'s1': 'p1'});
    src.onFix!(_fix());
    src.onFix!(_fix(DateTime.now().add(const Duration(seconds: 1))));
    await _until(() => t.pending == 2 && api.bodies.isNotEmpty);
    expect(t.pending, 2);
    api.fail = null;
    await t.flush();
    expect(t.pending, 0);
    t.dispose();
  });

  test('a session the server says is no longer active is reported and its waiting points are dropped', () async {
    final api = _Api()..sessions = [{'id': 's1', 'active': false}];
    final src = _Source();
    final t = TrackingController(api, source: src, store: store());
    Set<String>? ended;
    t.onSessionsEnded = (s) => ended = s;
    await t.bind('u1');
    await t.sync({'s1': 'p1'});
    src.onFix!(_fix());
    await _until(() => ended != null);
    expect(ended, {'s1'});
    t.dispose();
  });

  test('a GPS fault is queued with its reason and shows Interrupted', () async {
    final api = _Api();
    final src = _Source();
    final t = TrackingController(api, source: src, store: store());
    await t.bind('u1');
    await t.sync({'s1': 'p1'});
    src.onFault!('GPS_DISABLED');
    await _until(() => api.bodies.isNotEmpty);
    expect(t.interrupted, true);
    expect(((api.bodies.first['faults']) as List).first['reason'], 'GPS_DISABLED');
    t.dispose();
  });

  test('stopAll (sign out / other account) stops the service; the queue leaves memory but stays saved for that person', () async {
    final api = _Api()..fail = const ApiException(code: 'NETWORK_ERROR', message: 'x');
    final src = _Source();
    final t = TrackingController(api, source: src, store: store());
    await t.bind('u1');
    await t.sync({'s1': 'p1'});
    src.onFix!(_fix());
    await _until(() => t.pending == 1 && api.bodies.isNotEmpty);
    expect(t.pending, 1);
    await t.stopAll();
    expect(t.pending, 0);
    expect(src.stops, 1);
    final again = store();
    await again.bind('u1');
    expect(again.length, 1);
    t.dispose();
  });

  test('End sends a fresh gps; when GPS is off it still ends and sends the reason, never the start location', () async {
    final api = _Api();
    final lc = ProjectLifecycleController(api);
    expect(await lc.end('p1', location: _Gps(null)), true);
    expect(api.endGps!['lat'], 9.9);
    expect(api.endUnavailable, isNull);
    expect(await lc.end('p1', location: _Gps(const LocationException(LocationIssue.serviceDisabled, 'off'))), true);
    expect(api.endGps, isNull);
    expect(api.endUnavailable!['reason'], 'GPS_DISABLED');
    expect(await lc.end('p1', location: _Gps(const LocationException(LocationIssue.permissionDenied, 'no'))), true);
    expect(api.endUnavailable!['reason'], 'PERMISSION_DENIED');
  });

  test('lifecycle knows the active sessions and feeds the tracker; ending stops it', () async {
    final api = _Api();
    final src = _Source();
    final t = TrackingController(api, source: src, store: store());
    await t.bind('u1');
    final lc = ProjectLifecycleController(api, tracking: t);
    await lc.loadAll();
    await _until(() => src.starts == 1);
    expect(lc.hasActive, true);
    expect(lc.activeProjects.single.projectCode, 'PRJ-1');
    expect(src.starts, 1);
    expect(await lc.end('p1'), true);
    await _until(() => src.stops == 1);
    expect(src.stops, 1);
    t.dispose();
  });
}
