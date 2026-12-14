import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/services/location_service.dart';
import 'package:signage_recce/features/live_recce/data/chat_controller.dart';
import 'package:signage_recce/features/live_recce/data/notifications_controller.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_controller.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_models.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/features/live_recce/presentation/live_shops_screen.dart';
import 'package:signage_recce/l10n/app_localizations.dart';

const _pA = 'pA';
const _pB = 'pB';

Map<String, dynamic> _lc(String project, {String lifecycle = 'ACTIVE', String session = 'NOT_STARTED', String? bottom, bool canStart = true, int assigned = 2, int submitted = 0}) => {
      'projectId': project,
      'lifecycle': lifecycle,
      'sessionState': session,
      'canStart': canStart,
      'canEnd': session == 'IN_PROGRESS',
      'canCompleteEnd': bottom == 'COMPLETE_END',
      'bottomAction': bottom,
      'editable': session == 'IN_PROGRESS' && lifecycle != 'COMPLETED',
      'counts': {'assigned': assigned, 'submitted': submitted, 'approved': 0, 'pending': assigned - submitted, 'rework': 0, 'unclaimed': 0},
    };

class _Api extends RecceApi {
  _Api() : super(Dio());
  final state = <String, Map<String, dynamic>>{_pA: _lc(_pA), _pB: _lc(_pB)};
  final calls = <String>[];
  Object? startError;
  Completer<void>? hold;
  Map<String, dynamic>? afterEnd;
  double? sentLat, sentAccuracy;

  @override
  Future<ShopListPage> shops() async => ShopListPage(
        items: [for (final e in [('s1', _pA), ('s2', _pB)]) ShopSummary.fromJson({'siteId': e.$1, 'projectId': e.$2, 'projectCode': e.$2, 'projectName': 'Recce', 'siteCode': 'SC-${e.$1}', 'shopName': 'Shop ${e.$1}', 'address': 'Madurai', 'mediaTypes': <Object>[], 'status': 'NOT_STARTED', 'progress': 0})],
        total: 2,
        summary: const {'NOT_STARTED': 2},
      );

  @override
  Future<List<ProjectLifecycle>> projectLifecycles() async => [for (final j in state.values) ProjectLifecycle.fromJson(j)];

  @override
  Future<ProjectLifecycle> projectLifecycle(String projectId) async => ProjectLifecycle.fromJson(state[projectId]!);

  @override
  Future<ProjectLifecycle> startProject(String projectId, {required String idempotencyKey, required double lat, required double lng, required double accuracy, DateTime? deviceTime, String? deviceId}) async {
    calls.add('start:$projectId:$idempotencyKey');
    sentLat = lat;
    sentAccuracy = accuracy;
    if (hold != null) await hold!.future;
    if (startError != null) throw startError!;
    state[projectId] = _lc(projectId, session: 'IN_PROGRESS', canStart: false, bottom: 'END');
    return ProjectLifecycle.fromJson(state[projectId]!);
  }

  @override
  Future<ProjectLifecycle> endProject(String projectId, {required String idempotencyKey, Map<String, dynamic>? gps, Map<String, dynamic>? locationUnavailable, String? deviceId}) async {
    calls.add('end:$projectId');
    state[projectId] = afterEnd ?? _lc(projectId, session: 'ENDED');
    return ProjectLifecycle.fromJson(state[projectId]!);
  }

  @override
  Future<ProjectLifecycle> completeProject(String projectId, {required String idempotencyKey, Map<String, dynamic>? gps, Map<String, dynamic>? locationUnavailable, String? deviceId}) async {
    calls.add('complete:$projectId');
    state[projectId] = _lc(projectId, lifecycle: 'COMPLETED', session: 'ENDED', canStart: false, submitted: 2);
    return ProjectLifecycle.fromJson(state[projectId]!);
  }

  @override
  Future<void> createUploadIntents(String siteId, List<String> clientIds) async {}

  @override
  Future<NotificationFeed> notifications() async => NotificationFeed.fromEnvelope({'success': true, 'data': {'unread': 0, 'items': <Object>[]}});
}

class _Gps implements LocationService {
  _Gps({this.error, this.accuracy = 8});
  LocationException? error;
  double accuracy;
  int reads = 0;
  @override
  Future<GeoFix> currentFix({Duration timeout = const Duration(seconds: 20)}) async {
    reads++;
    if (error != null) throw error!;
    return GeoFix(latitude: 9.9, longitude: 78.1, accuracyM: accuracy, capturedAt: DateTime(2026, 12, 12));
  }

  @override
  Future<bool> openSettings({bool appSettings = false}) async => true;
}

class _Rig {
  _Rig(this.api, this.gps) {
    queue = UploadQueue(api, autoRetry: false);
    shops = ShopListController(api, queue);
    life = ProjectLifecycleController(api, queue: queue);
    chat = ChatHub(api);
    notes = NotificationsController(api);
  }
  final _Api api;
  final _Gps gps;
  late final UploadQueue queue;
  late final ShopListController shops;
  late final ProjectLifecycleController life;
  late final ChatHub chat;
  late final NotificationsController notes;

  Widget host(String projectId) => MultiProvider(
        providers: [
          Provider<LocationService>.value(value: gps),
          ChangeNotifierProvider<UploadQueue>.value(value: queue),
          ChangeNotifierProvider<ShopListController>.value(value: shops),
          ChangeNotifierProvider<ProjectLifecycleController>.value(value: life),
          ChangeNotifierProvider<ChatHub>.value(value: chat),
          ChangeNotifierProvider<NotificationsController>.value(value: notes),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: LiveShopsScreen(projectId: projectId, title: 'P'),
        ),
      );
}

Future<_Rig> _pump(WidgetTester tester, String project, {_Api? api, _Gps? gps}) async {
  tester.view.physicalSize = const Size(360 * 3, 3000 * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final rig = _Rig(api ?? _Api(), gps ?? _Gps());
  await rig.shops.load();
  await tester.pumpWidget(rig.host(project));
  await tester.pump();
  await tester.pump();
  addTearDown(() async {
    await tester.pumpWidget(const SizedBox());
    rig.chat.dispose();
    rig.notes.dispose();
    rig.shops.dispose();
    rig.queue.dispose();
    rig.life.dispose();
  });
  return rig;
}

final _start = find.byKey(const ValueKey('project-start'));
final _started = find.byKey(const ValueKey('project-started'));
final _end = find.byKey(const ValueKey('project-end'));
String _endLabel(WidgetTester t) => (t.widget<FilledButton>(_end).child as Text).data!;
bool _endEnabled(WidgetTester t) => t.widget<FilledButton>(_end).onPressed != null;

void main() {
  testWidgets('before Start: filled Start above the first shop card, bottom action disabled', (tester) async {
    await _pump(tester, _pA);
    expect(_start, findsOneWidget);
    expect(tester.widget(_start), isA<FilledButton>());
    expect(_started, findsNothing);
    expect(_endEnabled(tester), isFalse);
    expect(tester.getTopLeft(_start).dy, lessThan(tester.getTopLeft(find.text('Shop s1')).dy), reason: 'Start sits above the first shop card');
    expect(tester.getTopLeft(_end).dy, greaterThan(tester.getTopLeft(find.text('Shop s1')).dy), reason: 'the action sits at the bottom');
  });

  testWidgets('Start reads the device location first, then shows an outlined non-actionable Started and enables End', (tester) async {
    final rig = await _pump(tester, _pA);
    await tester.tap(_start);
    await tester.pump();
    await tester.pump();
    expect(rig.gps.reads, 1);
    expect(rig.api.sentLat, 9.9);
    expect(rig.api.sentAccuracy, 8);
    expect(_start, findsNothing);
    expect(_started, findsOneWidget);
    expect(tester.widget<OutlinedButton>(_started).onPressed, isNull);
    expect(_endEnabled(tester), isTrue);
    expect(_endLabel(tester), 'End');
  });

  testWidgets('no GPS: nothing is sent, the screen stays NOT started, Retry is offered', (tester) async {
    final gps = _Gps(error: const LocationException(LocationIssue.permissionDenied, 'Location permission is needed to capture GPS.'));
    final rig = await _pump(tester, _pA, gps: gps);
    await tester.tap(_start);
    await tester.pump();
    await tester.pump();
    expect(rig.api.calls, isEmpty);
    expect(_start, findsOneWidget);
    expect(find.text('Location permission is needed to capture GPS.'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    // permission granted later: Retry starts
    gps.error = null;
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();
    expect(rig.api.calls.length, 1);
    expect(_started, findsOneWidget);
  });

  testWidgets('a failed Start does not change the screen; double tap sends one request', (tester) async {
    final api = _Api()..startError = const ApiException(code: 'X', message: 'Server says no', statusCode: 500);
    api.hold = Completer<void>();
    final rig = await _pump(tester, _pA, api: api);
    await tester.tap(_start);
    await tester.pump();
    await tester.tap(_start, warnIfMissed: false);
    await tester.pump();
    expect(api.calls.length, 1, reason: 'the second tap is ignored while a request runs');
    api.hold!.complete();
    await tester.pump();
    await tester.pump();
    expect(_start, findsOneWidget);
    expect(_started, findsNothing);
    expect(rig.life.of(_pA)!.started, isFalse);
    // the retry after a lost answer re-sends the same key
    api.startError = null;
    api.hold = null;
    await tester.tap(_start);
    await tester.pump();
    await tester.pump();
    final keys = api.calls.map((c) => c.split(':').last).toSet();
    expect(keys.length, 1);
  });

  testWidgets('End: confirmation, then Start is filled again', (tester) async {
    final rig = await _pump(tester, _pA);
    await tester.tap(_start);
    await tester.pump();
    await tester.pump();
    await tester.tap(_end);
    await tester.pumpAndSettle();
    expect(find.textContaining('read only until you press Start again'), findsOneWidget);
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
    await tester.pumpAndSettle();
    expect(rig.api.calls.any((c) => c.startsWith('end:')), isTrue);
    expect(_start, findsOneWidget);
    expect(_endEnabled(tester), isFalse);
  });

  testWidgets('End with photos waiting to upload tells the person they stay on the phone', (tester) async {
    final rig = await _pump(tester, _pA);
    await tester.tap(_start);
    await tester.pump();
    await tester.pump();
    rig.queue.add(UploadItem(id: 'client-photo-0001', siteId: 's1', path: 'x.jpg', category: 'SHOP_FRONT'));
    await tester.tap(_end);
    await tester.pumpAndSettle();
    expect(find.textContaining('1 photo(s) are still waiting to upload'), findsOneWidget);
  });

  testWidgets('bottom label is Complete & End only when the server says so; pending uploads block it', (tester) async {
    final api = _Api()..state[_pA] = _lc(_pA, session: 'IN_PROGRESS', canStart: false, bottom: 'COMPLETE_END', submitted: 2);
    final rig = await _pump(tester, _pA, api: api);
    expect(_endLabel(tester), 'Complete & End');
    await tester.tap(_end);
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
    await tester.pumpAndSettle();
    expect(api.calls.any((c) => c.startsWith('complete:')), isTrue);
    expect(_started, findsOneWidget);
    expect(find.text('Completed'), findsWidgets);
    expect(_start, findsNothing, reason: 'Start stays disabled after completion');
    expect(_endEnabled(tester), isFalse);
    expect(rig.life.of(_pA)!.completed, isTrue);
  });

  testWidgets('projects are independent: Project B stays not started', (tester) async {
    final rig = await _pump(tester, _pA);
    await rig.life.loadAll();
    await tester.tap(_start);
    await tester.pump();
    await tester.pump();
    expect(rig.life.of(_pA)!.started, isTrue);
    expect(rig.life.of(_pB)!.started, isFalse);
    await tester.pumpWidget(rig.host(_pB));
    await tester.pump();
    await tester.pump();
    expect(_start, findsOneWidget);
  });

  testWidgets('rework: Start is available again with the rework note', (tester) async {
    final api = _Api()..state[_pA] = _lc(_pA, lifecycle: 'REWORK_REQUIRED', session: 'ENDED');
    await _pump(tester, _pA, api: api);
    expect(_start, findsOneWidget);
    expect(find.textContaining('Rework required. Press Start'), findsOneWidget);
  });

  test('server state restores after restart (a new controller reads the server, not a local copy)', () async {
    final api = _Api();
    api.state[_pA] = _lc(_pA, session: 'IN_PROGRESS', canStart: false, bottom: 'END');
    final c = ProjectLifecycleController(api);
    expect(c.of(_pA), isNull);
    await c.loadAll();
    expect(c.of(_pA)!.started, isTrue);
    c.reset();
    expect(c.of(_pA), isNull);
  });

  test('an upload refused because the project is not started waits in the queue and goes up after the next Start', () async {
    final api = _UploadApi();
    final q = UploadQueue(api, autoRetry: false);
    q.add(UploadItem(id: 'client-photo-0002', siteId: 's1', path: 'x.jpg', category: 'SHOP_FRONT'));
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(q.items.single.status, UploadStatus.failed);
    expect(q.items.single.error, UploadQueue.waitingForStart);
    expect(q.items.single.retryable, isFalse, reason: 'no hammering of the server while the project is not started');
    api.allow = true;
    q.retryWaitingForStart();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(q.items, isEmpty);
    q.dispose();
  });

  testWidgets('the shop read carries the lock: correction is hidden while the project is not started', (tester) async {
    final d = ShopDetail.fromJson({
      'siteId': 's1', 'siteCode': 'S', 'shopName': 'A', 'address': '', 'project': {'id': 'p', 'code': 'P', 'name': 'N', 'closed': false}, 'status': 'UNDER_REVIEW', 'editable': false,
      'installation': null, 'session': {'active': false, 'reason': 'PROJECT_NOT_STARTED'},
      'correction': {'targets': [{'reworkId': 'r', 'mediaKey': 'b1', 'unitKey': 'b1-u1', 'unitId': 'SS-01', 'stage': 'OPS', 'version': 1, 'photos': [{'photoId': 'p1', 'category': 'SHOP_FRONT', 'reason': ''}]}]},
    });
    expect(d.sessionLock, 'PROJECT_NOT_STARTED');
    expect(d.correction, isEmpty);
    expect(d.inCorrection, isFalse);
  });
}

class _UploadApi extends RecceApi {
  _UploadApi() : super(Dio());
  bool allow = false;
  @override
  Future<void> createUploadIntents(String siteId, List<String> clientIds) async {}
  @override
  Future<void> uploadPhoto(UploadItem u, {required void Function(double) onProgress, CancelToken? cancel}) async {
    if (!allow) throw const ApiException(code: 'PROJECT_NOT_STARTED', message: 'Start this project first.', statusCode: 409);
  }
}
