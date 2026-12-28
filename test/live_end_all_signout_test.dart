import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/features/live_recce/presentation/end_all_signout_dialog.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/data/models/models.dart' show GeoFix;
import 'package:signage_recce/data/services/location_service.dart';
import 'package:signage_recce/features/live_recce/data/end_all_signout.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_controller.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_models.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';

class _Loc implements LocationService, StrictLocationService {
  _Loc();
  final script = <Object>[]; // GeoFix or LocationException, consumed in order
  var reads = 0;
  final opened = <bool>[];
  @override
  Future<GeoFix> currentFix({Duration timeout = const Duration(seconds: 20)}) => freshFix(timeout: timeout);
  @override
  Future<GeoFix> freshFix({Duration timeout = const Duration(seconds: 15)}) async {
    reads++;
    final n = script.isEmpty ? GeoFix(latitude: 9.9, longitude: 78.1, accuracyM: 10, capturedAt: DateTime.now()) : script.removeAt(0);
    if (n is LocationException) throw n;
    return n as GeoFix;
  }

  @override
  Future<bool> openSettings({bool appSettings = false}) async {
    opened.add(appSettings);
    return true;
  }
}

class _Api extends RecceApi {
  _Api() : super(Dio());
  final running = <String>{'p1', 'p2'};
  final failEnd = <String>{};
  final lostEnd = <String>{};
  final ends = <Map<String, dynamic>>[];
  final endGate = <String, Completer<void>>{};
  @override
  Future<List<ProjectLifecycle>> projectLifecycles() async => [
        for (final id in {'p1', 'p2'})
          ProjectLifecycle.fromJson(running.contains(id)
              ? {'projectId': id, 'sessionState': 'IN_PROGRESS', 'activeSession': {'id': 's-$id', 'projectCode': 'PRJ-$id', 'tracking': {}}}
              : {'projectId': id, 'sessionState': 'ENDED'}),
      ];
  @override
  Future<ProjectLifecycle> endProject(String projectId, {required String idempotencyKey, Map<String, dynamic>? gps, Map<String, dynamic>? locationUnavailable, String? deviceId, Map<String, dynamic>? offline, String? endSource}) async {
    ends.add({'id': projectId, 'gps': gps, 'unavailable': locationUnavailable, 'key': idempotencyKey});
    if (endGate[projectId] != null) await endGate[projectId]!.future;
    if (lostEnd.contains(projectId)) throw const ApiException(code: ApiException.networkCode, message: 'offline');
    if (failEnd.contains(projectId)) throw const ApiException(code: 'COMPLETE_END_REQUIRED', message: 'Complete & End this project', statusCode: 409);
    running.remove(projectId);
    return ProjectLifecycle.fromJson({'projectId': projectId, 'sessionState': 'ENDED'});
  }
}

Future<({EndAllSignOut f, _Api api, _Loc loc, List<String> log})> _rig() async {
  final api = _Api(), loc = _Loc(), log = <String>[];
  final lc = ProjectLifecycleController(api);
  await lc.loadAll();
  final f = EndAllSignOut(lifecycle: lc, location: loc, signOut: () async => log.add('signout'));
  return (f: f, api: api, loc: loc, log: log);
}

void main() {
  test('one fresh fix is shared by every End; each End sends it; sign out only after all ended', () async {
    final r = await _rig();
    await r.f.run();
    expect(r.f.phase, EndAllPhase.done);
    expect(r.loc.reads, 1);
    expect(r.api.ends.map((e) => e['id']), ['p1', 'p2']);
    expect(r.api.ends.every((e) => e['gps'] != null && e['unavailable'] == null), isTrue);
    expect(r.api.ends[0]['gps'], r.api.ends[1]['gps']);
    expect(r.log, ['signout']);
  });

  test('no active project: nothing is ended or read, sign out goes on', () async {
    final r = await _rig();
    r.api.running.clear();
    await r.f.lifecycle.loadAll();
    await r.f.run();
    expect(r.api.ends, isEmpty);
    expect(r.loc.reads, 0);
    expect(r.log, ['signout']);
  });

  for (final c in [
    (LocationIssue.serviceDisabled, 'GPS off'),
    (LocationIssue.permissionDenied, 'permission denied'),
    (LocationIssue.permissionDeniedForever, 'permission denied for ever'),
    (LocationIssue.timeout, 'no signal'),
  ]) {
    test('location failure (${c.$2}): no End request, still signed in, nothing changed', () async {
      final r = await _rig();
      r.loc.script.addAll([for (var i = 0; i < 3; i++) LocationException(c.$1, 'x')]);
      await r.f.run();
      expect(r.f.phase, EndAllPhase.locationFailed);
      expect(r.f.issue, c.$1);
      expect(r.api.ends, isEmpty);
      expect(r.log, isEmpty);
      expect(r.f.lifecycle.activeProjects.length, 2);
    });
  }

  test('the first fresh valid reading is used; accuracy above 50 m is not rejected (the server flags it)', () async {
    final r = await _rig();
    r.loc.script.add(GeoFix(latitude: 9.9, longitude: 78.1, accuracyM: 450, capturedAt: DateTime.now()));
    await r.f.run();
    expect(r.f.phase, EndAllPhase.done);
    expect(r.api.ends.length, 2);
    expect(r.f.fix!.accuracyM, 450);
  });

  test('a stale reading is refused (never an old position)', () async {
    final r = await _rig();
    r.loc.script.addAll([for (var i = 0; i < 3; i++) GeoFix(latitude: 9.9, longitude: 78.1, accuracyM: 8, capturedAt: DateTime.now().subtract(const Duration(minutes: 10)))]);
    await r.f.run();
    expect(r.f.phase, EndAllPhase.locationFailed);
    expect(r.api.ends, isEmpty);
  });

  test('0,0 is not a location', () async {
    final r = await _rig();
    r.loc.script.addAll([for (var i = 0; i < 3; i++) GeoFix(latitude: 0, longitude: 0, accuracyM: 8, capturedAt: DateTime.now())]);
    await r.f.run();
    expect(r.f.phase, EndAllPhase.locationFailed);
    expect(r.api.ends, isEmpty);
  });

  test('partial failure: signed in, successful End kept, retry sends only the failed one (with a new fix)', () async {
    final r = await _rig();
    r.api.failEnd.add('p2');
    await r.f.run();
    expect(r.f.phase, EndAllPhase.endFailed);
    expect(r.log, isEmpty);
    expect(r.f.items.firstWhere((i) => i.projectId == 'p1').state, EndItemState.ended);
    expect(r.f.items.firstWhere((i) => i.projectId == 'p2').state, EndItemState.failed);
    r.api.failEnd.clear();
    r.api.ends.clear();
    await r.f.run();
    expect(r.f.phase, EndAllPhase.done);
    expect(r.api.ends.map((e) => e['id']), ['p2'], reason: 'p1 is not ended again');
    expect(r.loc.reads, 2);
    expect(r.log, ['signout']);
  });

  test('no answer from the server (offline): not kept for later, not signed out', () async {
    final r = await _rig();
    r.api.lostEnd.addAll(['p1', 'p2']);
    await r.f.run();
    expect(r.f.phase, EndAllPhase.endFailed);
    expect(r.log, isEmpty);
    expect(r.f.lifecycle.pendingEndCount, 0);
    expect(r.f.lifecycle.activeProjects.length, 2);
  });

  test('duplicate taps run one operation', () async {
    final r = await _rig();
    await Future.wait([r.f.run(), r.f.run(), r.f.run()]);
    expect(r.api.ends.length, 2);
    expect(r.log, ['signout']);
  });

  test('Enable GPS acts on the exact failure and never ends anything', () async {
    final r = await _rig();
    r.loc.script.addAll([for (var i = 0; i < 3; i++) const LocationException(LocationIssue.serviceDisabled, 'off')]);
    await r.f.run();
    await r.f.enableGps();
    expect(r.loc.opened, [false]); // location settings
    r.loc.script.clear();
    r.loc.script.addAll([for (var i = 0; i < 3; i++) const LocationException(LocationIssue.permissionDeniedForever, 'no')]);
    await r.f.run();
    await r.f.enableGps();
    expect(r.loc.opened, [false, true]); // app settings
    r.loc.script.clear();
    r.loc.script.addAll([for (var i = 0; i < 3; i++) const LocationException(LocationIssue.timeout, 'no signal')]);
    await r.f.run();
    expect(await r.f.enableGps(), isFalse, reason: 'settings cannot fix a weak signal');
    expect(r.api.ends, isEmpty);
    expect(r.log, isEmpty);
  });

  testWidgets('the real dialog closes by itself after a confirmed sign out (PopScope does not block it)', (t) async {
    final r = await _rig();
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => TextButton(onPressed: () => showEndAllFlowDialog(c, r.f), child: const Text('open')))));
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('endall-go')), findsOneWidget);
    await t.tap(find.byKey(const Key('endall-go')));
    await t.pumpAndSettle();
    expect(r.log, ['signout']);
    expect(find.byKey(const Key('endall-go')), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  test('a sign out that never answers ends in a retryable state, not an endless "Signing out"', () async {
    final api = _Api(), lc = ProjectLifecycleController(api);
    await lc.loadAll();
    api.running.clear();
    await lc.loadAll();
    final f = EndAllSignOut(lifecycle: lc, location: _Loc(), signOut: () => Future<void>.delayed(const Duration(minutes: 5)), signOutTimeout: const Duration(milliseconds: 50));
    await f.run();
    expect(f.phase, EndAllPhase.endFailed);
    expect(f.message, contains('too long'));
  });

  Future<void> openDialog(WidgetTester t, EndAllSignOut f) async {
    t.view.physicalSize = const Size(360 * 3, 900 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.resetPhysicalSize);
    addTearDown(t.view.resetDevicePixelRatio);
    await t.pumpWidget(MaterialApp(home: Builder(builder: (c) => TextButton(onPressed: () => showEndAllFlowDialog(c, f), child: const Text('open')))));
    await t.tap(find.text('open'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
  }

  testWidgets('stage 1: one card with the active project count and every project id', (t) async {
    final r = await _rig();
    await openDialog(t, r.f);
    expect(find.text('End All Projects & Sign Out'), findsWidgets);
    expect(find.byKey(const Key('endall-count')), findsOneWidget);
    expect((t.widget<Text>(find.byKey(const Key('endall-count')))).data, '2');
    expect((t.widget<Text>(find.byKey(const Key('endall-ids')))).data, 'PRJ-p1, PRJ-p2');
    expect(find.byKey(const Key('endall-close')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('stage 3: per-project states and real progress while Ends run; no close or buttons while busy', (t) async {
    final r = await _rig();
    final gate = Completer<void>();
    r.api.endGate['p2'] = gate;
    await openDialog(t, r.f);
    await t.tap(find.byKey(const Key('endall-go')));
    await t.pump();
    await t.pump();
    await t.pump();
    expect(find.text('Ending Active Projects'), findsOneWidget);
    expect((t.widget<Text>(find.byKey(const Key('endall-state-p1')))).data, 'Ended');
    expect((t.widget<Text>(find.byKey(const Key('endall-state-p2')))).data, 'Ending...');
    expect((t.widget<Text>(find.byKey(const Key('endall-progress-text')))).data, '1 of 2 ended');
    expect(find.byKey(const Key('endall-close')), findsNothing);
    expect(find.byKey(const Key('endall-go')), findsNothing);
    gate.complete();
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(r.log, ['signout']);
  });

  testWidgets('failure: the failed project and its reason are shown, Retry is offered, nobody is signed out', (t) async {
    final r = await _rig();
    r.api.failEnd.add('p2');
    await openDialog(t, r.f);
    await t.tap(find.byKey(const Key('endall-go')));
    await t.pump();
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Sign Out Not Completed'), findsOneWidget);
    expect((t.widget<Text>(find.byKey(const Key('endall-state-p1')))).data, 'Ended');
    expect((t.widget<Text>(find.byKey(const Key('endall-state-p2')))).data, 'Failed');
    expect(find.text('Complete & End this project'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(r.log, isEmpty);
  });

  testWidgets('closes as soon as the server confirmed the sign out, without waiting for the local cleanup', (t) async {
    final api = _Api(), loc = _Loc();
    final lc = ProjectLifecycleController(api);
    await lc.loadAll();
    final cleanup = Completer<void>();
    late final EndAllSignOut f;
    f = EndAllSignOut(lifecycle: lc, location: loc, signOut: () async {
      f.serverLoggedOut(); // server answered
      await cleanup.future; // local cleanup still running
    });
    await openDialog(t, f);
    await t.tap(find.byKey(const Key('endall-go')));
    await t.pump();
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('endall-title')), findsNothing); // dialog gone, nothing counted down
    expect(find.text('open'), findsOneWidget);
    cleanup.complete();
    await t.pump();
  });
}
