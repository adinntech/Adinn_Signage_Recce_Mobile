import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/core/network/token_manager.dart';
import 'package:signage_recce/core/storage/session_store.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/services/location_service.dart';
import 'package:signage_recce/features/live_auth/data/auth_repository.dart';
import 'package:signage_recce/features/live_auth/domain/auth_models.dart';
import 'package:signage_recce/features/live_auth/presentation/live_auth_controller.dart';
import 'package:signage_recce/features/live_recce/data/chat_controller.dart';
import 'package:signage_recce/features/live_recce/data/dashboard_controller.dart';
import 'package:signage_recce/features/live_recce/data/live_services.dart';
import 'package:signage_recce/features/live_recce/data/notifications_controller.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_controller.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_models.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/travel_controller.dart';
import 'package:signage_recce/features/live_recce/data/travel_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/features/live_recce/presentation/capture_flow.dart';
import 'package:signage_recce/features/live_recce/presentation/live_projects_screen.dart';
import 'package:signage_recce/features/live_recce/presentation/live_shops_screen.dart';
import 'package:signage_recce/features/live_recce/presentation/travel_screens.dart';
import 'package:signage_recce/l10n/app_localizations.dart';
import 'package:signage_recce/l10n/ta_ui.dart';

const _p = 'pA';

Map<String, dynamic> _lc({String lifecycle = 'ACTIVE', String session = 'NOT_STARTED', String? bottom, bool canStart = true}) => {
      'projectId': _p,
      'lifecycle': lifecycle,
      'sessionState': session,
      'canStart': canStart,
      'canEnd': session == 'IN_PROGRESS',
      'canCompleteEnd': bottom == 'COMPLETE_END',
      'bottomAction': bottom,
      'editable': session == 'IN_PROGRESS',
      'counts': {'assigned': 2, 'submitted': 0, 'approved': 0, 'pending': 2, 'rework': 0, 'unclaimed': 0},
    };

Map<String, dynamic> _journey(String id, {int seq = 1, String kind = 'PROJECT', double start = 25, double? end, double? distance, double? amount}) => {
      'id': id,
      'seq': seq,
      'kind': kind,
      'status': end == null ? 'OPEN' : 'CLOSED',
      'start': {'photo': {'id': 'ph-$id'}, 'km': start, 'capturedAt': '2026-12-15T05:00:00.000Z'},
      'end': end == null ? null : {'photo': {'id': 'pe-$id'}, 'km': end, 'capturedAt': '2026-12-15T06:00:00.000Z'},
      'distanceKm': distance,
      'ratePerKm': 3.5,
      'amount': amount,
    };

Map<String, dynamic> _travel({
  String mode = 'BOTH',
  String state = 'TRAVEL_IN_PROGRESS',
  List<Map<String, dynamic>> journeys = const [],
  Map<String, dynamic>? active,
  Map<String, bool> can = const {},
  Map<String, dynamic>? correction,
  bool returnDeclared = false,
}) =>
    {
      'projectId': _p,
      'ratePerKm': 3.5,
      'record': {
        'id': 'tr1',
        'mode': mode,
        'state': state,
        'status': 'OPEN',
        'rev': 4,
        'totals': {'distanceKm': 27, 'amount': 94.5, 'closedJourneys': journeys.where((j) => j['end'] != null).length},
        'returnTravel': {'declared': returnDeclared || state == 'RETURN_TRAVEL_PENDING', 'closed': false, 'noFurther': false},
        'review': {'status': correction == null ? 'NONE' : 'CORRECTION', 'correction': correction},
        'journeys': journeys,
      },
      'activeJourney': active,
      'can': can,
      'blockedByOtherProject': false,
    };

class _Api extends RecceApi {
  _Api() : super(Dio());
  var lifecycle = _lc();
  Map<String, dynamic>? travel;
  final calls = <String>[];
  final keys = <String>[];
  OdometerEvidence? lastEvidence;
  String? lastMode;
  Object? failNext;
  List<TravelPendingItem> pendingItems = [];
  bool? lastNoFurther;
  bool? lastReturnPending;
  String? lastSide;
  int? lastExpectedRev;
  String? lastKind;
  var plainStarts = 0;

  @override
  Future<ShopListPage> shops() async => ShopListPage(
        items: [ShopSummary.fromJson({'siteId': 's1', 'projectId': _p, 'projectCode': 'PRJ-1', 'projectName': 'Recce', 'siteCode': 'SC-1', 'shopName': 'Shop 1', 'address': 'Madurai', 'mediaTypes': <Object>[], 'status': 'NOT_STARTED', 'progress': 0})],
        total: 1,
        summary: const {'NOT_STARTED': 1},
      );

  @override
  Future<List<ProjectLifecycle>> projectLifecycles() async => [ProjectLifecycle.fromJson(lifecycle)];
  @override
  Future<ProjectLifecycle> projectLifecycle(String projectId) async => ProjectLifecycle.fromJson(lifecycle);
  @override
  Future<ProjectLifecycle> startProject(String projectId, {required String idempotencyKey, required double lat, required double lng, required double accuracy, DateTime? deviceTime, String? deviceId}) async {
    plainStarts++;
    lifecycle = _lc(session: 'IN_PROGRESS', canStart: false, bottom: 'END');
    return ProjectLifecycle.fromJson(lifecycle);
  }

  @override
  Future<ProjectSuspense> projectSuspense(String projectId) async => throw const ApiException(code: 'X', message: 'n/a', statusCode: 404);
  @override
  Future<NotificationFeed> notifications() async => NotificationFeed.fromEnvelope({'success': true, 'data': {'unread': 0, 'items': <Object>[]}});
  @override
  Future<void> createUploadIntents(String siteId, List<String> clientIds) async {}

  @override
  Future<TravelState> travelState(String projectId) async => TravelState.fromJson(travel ?? {'projectId': projectId, 'ratePerKm': 3.5, 'record': null, 'can': <String, dynamic>{}}, projectId: projectId);
  @override
  Future<List<TravelPendingItem>> travelPending() async => pendingItems;

  void _maybeFail() {
    if (failNext != null) {
      final e = failNext!;
      failNext = null;
      throw e;
    }
  }

  @override
  Future<TravelResult> travelStart(String projectId, {required String idempotencyKey, required String mode, required double lat, required double lng, required double accuracy, DateTime? deviceTime, String? deviceId, OdometerEvidence? odometer}) async {
    calls.add('start:$mode:${odometer == null ? 'no-odometer' : 'odometer'}');
    keys.add(idempotencyKey);
    lastEvidence = odometer;
    lastMode = mode;
    _maybeFail();
    lifecycle = _lc(session: 'IN_PROGRESS', canStart: false, bottom: 'END');
    travel = _travel(mode: mode, active: odometer == null ? null : _journey('j1', start: odometer.km), can: {'endProjectJourney': odometer != null});
    return TravelResult(ProjectLifecycle.fromJson(lifecycle), TravelState.fromJson(travel!, projectId: projectId));
  }

  @override
  Future<TravelResult> travelEnd(String projectId, {required String idempotencyKey, required bool complete, Map<String, dynamic>? gps, Map<String, dynamic>? locationUnavailable, String? deviceId, OdometerEvidence? odometer, bool? returnTravelPending}) async {
    calls.add('${complete ? 'complete-end' : 'end'}:${odometer == null ? 'no-odometer' : 'odometer'}');
    keys.add(idempotencyKey);
    lastEvidence = odometer;
    lastReturnPending = returnTravelPending;
    _maybeFail();
    lifecycle = complete ? _lc(lifecycle: 'COMPLETED', session: 'ENDED', canStart: false) : _lc(session: 'ENDED');
    travel = _travel(mode: 'BOTH', state: returnTravelPending == true ? 'RETURN_TRAVEL_PENDING' : 'TRAVEL_COMPLETED', journeys: [_journey('j1', end: odometer?.km, distance: 27, amount: 94.5)]);
    return TravelResult(ProjectLifecycle.fromJson(lifecycle), TravelState.fromJson(travel!, projectId: projectId));
  }

  @override
  Future<TravelState> travelJourneyStart(String projectId, {required String idempotencyKey, required String kind, required OdometerEvidence odometer}) async {
    calls.add('journey-start:$kind');
    lastKind = kind;
    lastEvidence = odometer;
    _maybeFail();
    travel = _travel(active: _journey('j2', start: odometer.km, kind: kind), can: {'endProjectJourney': true});
    return TravelState.fromJson(travel!, projectId: projectId);
  }

  @override
  Future<TravelState> travelCorrection(String projectId, String journeyId, {required String idempotencyKey, required int expectedRev, required String side, required OdometerEvidence odometer}) async {
    calls.add('correction:$side');
    lastSide = side;
    lastExpectedRev = expectedRev;
    lastEvidence = odometer;
    travel = _travel(journeys: [_journey('j1', end: 52, distance: 27, amount: 94.5)]);
    return TravelState.fromJson(travel!, projectId: projectId);
  }

  @override
  Future<TravelState> travelFinish(String projectId, {required bool noFurtherReturnTravel}) async {
    calls.add('finish');
    lastNoFurther = noFurtherReturnTravel;
    travel = _travel(state: 'TRAVEL_COMPLETED');
    return TravelState.fromJson(travel!, projectId: projectId);
  }

}

class _Gps implements LocationService {
  int reads = 0;
  @override
  Future<GeoFix> currentFix({Duration timeout = const Duration(seconds: 20)}) async {
    reads++;
    return GeoFix(latitude: 9.9, longitude: 78.1, accuracyM: 8, capturedAt: DateTime.now());
  }

  @override
  Future<bool> openSettings({bool appSettings = false}) async => true;
}

class _MemoryStore implements SessionStore {
  @override
  Future<String?> readRefreshToken() async => null;
  @override
  Future<String?> readUserJson() async => null;
  @override
  Future<void> save({required String refreshToken, required String userJson}) async {}
  @override
  Future<void> clear() async {}
}

class _AuthRepo extends AuthRepository {
  _AuthRepo(this.user) : super(plainDio: Dio(), tokens: TokenManager(refreshDio: Dio(), store: _MemoryStore()), store: _MemoryStore());
  LiveUser user;
  @override
  Future<LiveUser> login(String identifier, AuthCredential credential, {String? loginRole}) async => user;
  @override
  Future<void> logout() async {}
}

const _inHouseUser = LiveUser(id: 'u1', name: 'Siva', email: 's@x.com', role: LiveRole.recceExecutive);
const _vendorUser = LiveUser(id: 'v1', name: 'Vendor', email: 'v@x.com', role: LiveRole.vendor);

CapturedPhoto _photo({Duration gpsAge = Duration.zero}) {
  final now = DateTime.now().toUtc();
  return CapturedPhoto(path: 'C:/none/odo.jpg', lat: 9.9, lng: 78.1, accuracy: 8, capturedAt: now, gpsAt: now.subtract(gpsAge));
}

class _Rig {
  _Rig(LiveUser user, [_Api? fake])
      : api = fake ?? _Api(),
        repo = _AuthRepo(user) {
    auth = LiveAuthController(repo);
    queue = UploadQueue(api, autoRetry: false);
    shops = ShopListController(api, queue);
    services = LiveServices.withParts(auth: auth, api: api, queue: queue, shops: shops);
  }
  final _Api api;
  final _AuthRepo repo;
  final gps = _Gps();
  late final LiveAuthController auth;
  late final UploadQueue queue;
  late final ShopListController shops;
  late final LiveServices services;

  TravelController get travel => services.travel;
  ProjectLifecycleController get life => services.lifecycle;

  Future<void> signIn() => auth.login('x', const PasswordCredential('secret1'), loginRole: 'RECCE');

  Widget host(Widget home, {Locale? locale}) => MultiProvider(
        providers: [
          Provider<LiveServices>.value(value: services),
          Provider<LocationService>.value(value: gps),
          ChangeNotifierProvider<LiveAuthController>.value(value: auth),
          ChangeNotifierProvider<UploadQueue>.value(value: queue),
          ChangeNotifierProvider<ShopListController>.value(value: shops),
          ChangeNotifierProvider<ProjectLifecycleController>.value(value: services.lifecycle),
          ChangeNotifierProvider<TravelController>.value(value: services.travel),
          ChangeNotifierProvider<ChatHub>.value(value: services.chat),
          ChangeNotifierProvider<FieldDashboardController>.value(value: services.dashboard),
          ChangeNotifierProvider<NotificationsController>.value(value: services.notifications),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: home,
        ),
      );
}

Future<_Rig> _open(WidgetTester t, {LiveUser user = _inHouseUser, _Api? api, Size size = const Size(400, 900)}) async {
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final rig = _Rig(user, api);
  await rig.signIn();
  await t.pumpWidget(rig.host(const LiveShopsScreen(projectId: _p, title: 'P')));
  await t.pumpAndSettle();
  return rig;
}

Future<void> _capture(WidgetTester t, {Duration gpsAge = Duration.zero}) async {
  odometerCaptureOverride = (c, {required label}) async => _photo(gpsAge: gpsAge);
  await t.tap(find.byKey(const ValueKey('odometer-capture')));
  await t.pumpAndSettle();
}

Future<void> _type(WidgetTester t, String text) async {
  await t.enterText(find.byKey(const ValueKey('odometer-km')), text);
  await t.pumpAndSettle();
}

bool _submitEnabled(WidgetTester t) => t.widget<FilledButton>(find.byKey(const ValueKey('travel-submit'))).onPressed != null;

void main() {
  tearDown(() => odometerCaptureOverride = null);

  group('reading input and preview', () {
    test('only plain non-negative numbers with at most 2 decimals are readings', () {
      expect(parseOdometerKm('25'), 25);
      expect(parseOdometerKm('52.5'), 52.5);
      expect(parseOdometerKm('0'), 0);
      expect(parseOdometerKm(''), isNull);
      expect(parseOdometerKm('-5'), isNull);
      expect(parseOdometerKm('12.345'), isNull);
      expect(parseOdometerKm('12a'), isNull);
      expect(parseOdometerKm('1.2.3'), isNull);
      expect(parseOdometerKm('.5'), isNull);
    });

    test('the formatter refuses letters, a minus sign, a second dot and a third decimal', () {
      const f = OdometerKmFormatter();
      TextEditingValue v(String s) => TextEditingValue(text: s);
      expect(f.formatEditUpdate(v('12'), v('12a')).text, '12');
      expect(f.formatEditUpdate(v(''), v('-5')).text, '');
      expect(f.formatEditUpdate(v('1.2'), v('1.2.')).text, '1.2');
      expect(f.formatEditUpdate(v('1.23'), v('1.234')).text, '1.23');
      expect(f.formatEditUpdate(v('1'), v('1.5')).text, '1.5');
    });

    test('25 -> 52 km at 3.50 is 27 km and Rs 94.50; a lower end reading is blocked; equal is 0', () {
      const p = TravelPreview(startKm: 25, endKm: 52, ratePerKm: 3.5);
      expect(p.distanceKm, 27);
      expect(p.amountPaise, 9450);
      expect(formatInr(p.amountPaise), '₹94.50');
      expect(const TravelPreview(startKm: 25, endKm: 20, ratePerKm: 3.5).blocked, isTrue);
      const same = TravelPreview(startKm: 25, endKm: 25, ratePerKm: 3.5);
      expect(same.blocked, isFalse);
      expect(same.distanceKm, 0);
      expect(same.amountPaise, 0);
    });

    test('the draft is complete only with photo, a valid reading and a fresh GPS fix', () {
      final now = DateTime.now().toUtc();
      final base = TravelDraft(path: 'a.jpg', lat: 1, lng: 2, accuracy: 5, capturedAt: now, gpsAt: now, kmText: '25');
      expect(base.evidence(), isNotNull);
      expect(base.withKm('').evidence(), isNull);
      expect(base.withKm('2x').evidence(), isNull);
      expect(const TravelDraft(kmText: '25').evidence(), isNull);
      final stale = TravelDraft(path: 'a.jpg', lat: 1, lng: 2, accuracy: 5, capturedAt: now, gpsAt: now.subtract(const Duration(minutes: 6)), kmText: '25');
      expect(stale.evidence(), isNull);
    });
  });

  group('project start', () {
    testWidgets('in-house Start asks the travel mode; Cancel starts nothing and reads no GPS', (t) async {
      final rig = await _open(t);
      await t.tap(find.byKey(const ValueKey('project-start')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('travel-mode-BIKE')), findsOneWidget);
      expect(find.byKey(const ValueKey('travel-mode-PUBLIC_TRANSPORT')), findsOneWidget);
      expect(find.byKey(const ValueKey('travel-mode-BOTH')), findsOneWidget);
      expect(find.byIcon(Icons.two_wheeler), findsWidgets);
      expect(find.byIcon(Icons.directions_bus), findsWidgets);
      await t.tap(find.byKey(const ValueKey('travel-mode-cancel')));
      await t.pumpAndSettle();
      expect(rig.api.calls, isEmpty);
      expect(rig.api.plainStarts, 0);
      expect(rig.gps.reads, 0);
      expect(find.byKey(const ValueKey('project-start')), findsOneWidget);
    });

    testWidgets('Public Transport sends the mode only (no odometer) and starts the project', (t) async {
      final rig = await _open(t);
      await t.tap(find.byKey(const ValueKey('project-start')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('travel-mode-PUBLIC_TRANSPORT')));
      await t.pumpAndSettle();
      expect(rig.api.calls, ['start:PUBLIC_TRANSPORT:no-odometer']);
      expect(rig.api.lastEvidence, isNull);
      expect(find.byKey(const ValueKey('odometer-capture')), findsNothing);
      expect(find.byKey(const ValueKey('project-started')), findsOneWidget);
      expect(find.byKey(const ValueKey('travel-card')), findsNothing); // no Bike Travel card for Public Transport
    });

    testWidgets('Bike: Start Project stays disabled until photo + valid reading + fresh GPS, then sends the evidence', (t) async {
      final rig = await _open(t);
      await t.tap(find.byKey(const ValueKey('project-start')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('travel-mode-BIKE')));
      await t.pumpAndSettle();
      expect(find.text('Start Bike Travel'), findsOneWidget);
      expect(_submitEnabled(t), isFalse);

      await _type(t, '25'); // reading but no photo
      expect(_submitEnabled(t), isFalse);

      await _capture(t, gpsAge: const Duration(minutes: 10)); // stale GPS
      expect(_submitEnabled(t), isFalse);
      expect(find.text('The GPS reading is too old. Take the photo again.'), findsOneWidget);

      await _capture(t); // fresh
      expect(_submitEnabled(t), isTrue);
      expect(find.byKey(const ValueKey('odometer-preview')), findsOneWidget);
      expect(find.byKey(const ValueKey('odometer-time')), findsOneWidget);

      await _type(t, '');
      expect(_submitEnabled(t), isFalse); // empty reading rejected
      await _type(t, '25');
      await t.tap(find.byKey(const ValueKey('travel-submit')));
      await t.pumpAndSettle();
      expect(rig.api.calls, ['start:BIKE:odometer']);
      expect(rig.api.lastEvidence!.km, 25);
      expect(rig.api.lastEvidence!.path, 'C:/none/odo.jpg');
      expect(rig.api.plainStarts, 0);
      expect(find.byKey(const ValueKey('project-started')), findsOneWidget);
    });

    testWidgets('letters, a minus sign and a third decimal never reach the field', (t) async {
      await _open(t);
      await t.tap(find.byKey(const ValueKey('project-start')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('travel-mode-BIKE')));
      await t.pumpAndSettle();
      await _type(t, 'abc');
      expect(t.widget<TextField>(find.byKey(const ValueKey('odometer-km'))).controller!.text, '');
      await _type(t, '-5');
      expect(t.widget<TextField>(find.byKey(const ValueKey('odometer-km'))).controller!.text, '');
      await _type(t, '12.34');
      await t.enterText(find.byKey(const ValueKey('odometer-km')), '12.345');
      expect(t.widget<TextField>(find.byKey(const ValueKey('odometer-km'))).controller!.text, '12.34');
    });

    testWidgets('a failed start keeps the photo + reading and retries with the SAME idempotency key', (t) async {
      final api = _Api()..failNext = const ApiException(code: 'NETWORK_ERROR', message: 'Cannot reach the server. Check your connection.');
      final rig = await _open(t, api: api);
      await t.tap(find.byKey(const ValueKey('project-start')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('travel-mode-BIKE')));
      await t.pumpAndSettle();
      await _capture(t);
      await _type(t, '25');
      await t.tap(find.byKey(const ValueKey('travel-submit')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('travel-error')), findsOneWidget);
      expect(find.byKey(const ValueKey('odometer-preview')), findsOneWidget); // evidence kept
      expect(_submitEnabled(t), isTrue);
      expect(find.byKey(const ValueKey('project-started')), findsNothing);
      await t.tap(find.byKey(const ValueKey('travel-submit')));
      await t.pumpAndSettle();
      expect(rig.api.keys.length, 2);
      expect(rig.api.keys[0], rig.api.keys[1]);
      expect(rig.api.keys[0].length, greaterThanOrEqualTo(8));
    });

    testWidgets('server error codes are explained in plain words', (t) async {
      final api = _Api()..failNext = const ApiException(code: 'GPS_STALE', message: 'raw', statusCode: 422);
      await _open(t, api: api);
      await t.tap(find.byKey(const ValueKey('project-start')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('travel-mode-BIKE')));
      await t.pumpAndSettle();
      await _capture(t);
      await _type(t, '25');
      await t.tap(find.byKey(const ValueKey('travel-submit')));
      await t.pumpAndSettle();
      expect(find.text('The GPS reading is too old. Take the photo again.'), findsWidgets);
    });

    testWidgets('a vendor never sees the mode dialog: the old Start is used', (t) async {
      final rig = await _open(t, user: _vendorUser);
      await t.tap(find.byKey(const ValueKey('project-start')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('travel-mode-BIKE')), findsNothing);
      expect(rig.api.plainStarts, 1);
      expect(rig.api.calls, isEmpty);
      expect(find.byKey(const ValueKey('travel-card')), findsNothing);
    });
  });

  group('end bike travel', () {
    Future<_Rig> started(WidgetTester t, {String mode = 'BIKE', Map<String, dynamic>? active, String? bottom = 'END', Size size = const Size(400, 900)}) async {
      final api = _Api()
        ..lifecycle = _lc(session: 'IN_PROGRESS', canStart: false, bottom: bottom)
        ..travel = _travel(mode: mode, active: active ?? _journey('j1'), can: {'endProjectJourney': true});
      return _open(t, api: api, size: size);
    }

    testWidgets('shows the start reading, blocks a lower reading, previews 27 km = Rs 94.50 and sends the end evidence', (t) async {
      final rig = await started(t);
      await t.tap(find.byKey(const ValueKey('project-end')));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
      await t.pumpAndSettle();
      expect(find.text('End Bike Travel'), findsOneWidget);
      expect(find.byKey(const ValueKey('travel-comparison')), findsOneWidget);
      expect(find.text('25 km'), findsOneWidget);
      await _capture(t);
      await _type(t, '20');
      expect(find.text('The end reading cannot be lower than the start reading.'), findsOneWidget);
      expect(_submitEnabled(t), isFalse);
      await _type(t, '25'); // equal is allowed (0 km)
      expect(_submitEnabled(t), isTrue);
      expect(t.widget<Text>(find.byKey(const ValueKey('cmp-distance'))).data, '0 km');
      await _type(t, '52');
      expect(t.widget<Text>(find.byKey(const ValueKey('cmp-distance'))).data, '27 km');
      expect(t.widget<Text>(find.byKey(const ValueKey('cmp-amount'))).data, '₹94.50');
      await t.tap(find.byKey(const ValueKey('travel-submit')));
      await t.pumpAndSettle();
      expect(rig.api.calls, ['end:odometer']);
      expect(rig.api.lastEvidence!.km, 52);
      expect(find.byKey(const ValueKey('project-started')), findsNothing);
    });

    testWidgets('Cancel on the End Bike Travel screen never ends the project', (t) async {
      final rig = await started(t);
      await t.tap(find.byKey(const ValueKey('project-end')));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
      await t.pumpAndSettle();
      await t.pageBack();
      await t.pumpAndSettle();
      expect(rig.api.calls, isEmpty);
      expect(rig.life.of(_p)!.started, isTrue);
    });

    testWidgets('a failed end keeps the evidence, keeps the session open and retries with the same key', (t) async {
      final rig = await started(t);
      rig.api.failNext = const ApiException(code: 'NETWORK_ERROR', message: 'Cannot reach the server. Check your connection.');
      await t.tap(find.byKey(const ValueKey('project-end')));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
      await t.pumpAndSettle();
      await _capture(t);
      await _type(t, '52');
      await t.tap(find.byKey(const ValueKey('travel-submit')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('travel-error')), findsOneWidget);
      expect(rig.life.of(_p)!.started, isTrue);
      await t.tap(find.byKey(const ValueKey('travel-submit')));
      await t.pumpAndSettle();
      expect(rig.api.keys[0], rig.api.keys[1]);
      expect(rig.api.lastEvidence!.km, 52);
    });

    testWidgets('End without an open journey (Public Transport) uses the travel endpoint with no odometer', (t) async {
      final rig = await started(t, mode: 'PUBLIC_TRANSPORT', active: null);
      rig.api.travel = _travel(mode: 'PUBLIC_TRANSPORT');
      await rig.travel.load(_p);
      await t.tap(find.byKey(const ValueKey('project-end')));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('odometer-capture')), findsNothing);
      expect(rig.api.calls, ['end:no-odometer']);
    });

    testWidgets('a legacy session with no travel record uses the old lifecycle endpoint', (t) async {
      final api = _Api()..lifecycle = _lc(session: 'IN_PROGRESS', canStart: false, bottom: 'END');
      final rig = await _open(t, api: api);
      await t.tap(find.byKey(const ValueKey('project-end')));
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(FilledButton)));
      await t.pumpAndSettle();
      expect(rig.api.calls, isEmpty); // no travel call; the old (unmocked) endProject path ran
    });

    testWidgets('Complete & End on a bike record asks whether return bike travel is pending and sends the answer', (t) async {
      final rig = await started(t, bottom: 'COMPLETE_END', mode: 'BOTH', active: null);
      rig.api.travel = _travel(mode: 'BOTH', journeys: [_journey('j1', end: 52, distance: 27, amount: 94.5)]);
      await rig.travel.load(_p);
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('project-end')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('return-pending-check')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('return-pending-check')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('complete-end-confirm')));
      await t.pumpAndSettle();
      expect(rig.api.calls, ['complete-end:no-odometer']);
      expect(rig.api.lastReturnPending, isTrue);
    });
  });

  group('Both mode card', () {
    testWidgets('shows mode, status, completed journeys + totals and starts a journey with evidence', (t) async {
      final api = _Api()
        ..lifecycle = _lc(session: 'IN_PROGRESS', canStart: false, bottom: 'END')
        ..travel = _travel(journeys: [_journey('j1', end: 52, distance: 27, amount: 94.5)], can: {'startProjectJourney': true});
      final rig = await _open(t, api: api, size: const Size(320, 800));
      expect(find.byKey(const ValueKey('travel-card')), findsOneWidget);
      expect(find.text('Mode: Bike + Public Transport'), findsOneWidget);
      expect(find.byKey(const ValueKey('travel-journey-status')), findsOneWidget);
      expect(find.byKey(const ValueKey('journey-j1')), findsOneWidget);
      expect(t.widget<Text>(find.byKey(const ValueKey('travel-totals'))).data, contains('₹94.50'));
      expect(t.widget<OutlinedButton>(find.byKey(const ValueKey('travel-journey-end'))).onPressed, isNull); // no open journey
      await t.tap(find.byKey(const ValueKey('travel-journey-start')));
      await t.pumpAndSettle();
      await _capture(t);
      await _type(t, '60');
      await t.tap(find.byKey(const ValueKey('travel-submit')));
      await t.pumpAndSettle();
      expect(rig.api.calls, ['journey-start:PROJECT']);
      expect(rig.api.lastEvidence!.km, 60);
      expect(t.takeException(), isNull);
    });

    testWidgets('hidden for Public Transport, Bike-only and vendors', (t) async {
      for (final mode in ['PUBLIC_TRANSPORT', 'BIKE']) {
        final api = _Api()
          ..lifecycle = _lc(session: 'IN_PROGRESS', canStart: false, bottom: 'END')
          ..travel = _travel(mode: mode);
        await _open(t, api: api);
        expect(find.byKey(const ValueKey('travel-card')), findsNothing, reason: mode);
      }
      final vendorApi = _Api()
        ..lifecycle = _lc(session: 'IN_PROGRESS', canStart: false, bottom: 'END')
        ..travel = _travel();
      await _open(t, user: _vendorUser, api: vendorApi);
      expect(find.byKey(const ValueKey('travel-card')), findsNothing);
    });
  });

  group('after Complete & End', () {
    _Api completed({bool withReturnJourney = false, Map<String, bool>? can}) => _Api()
      ..lifecycle = _lc(lifecycle: 'COMPLETED', session: 'ENDED', canStart: false)
      ..travel = _travel(
        state: 'RETURN_TRAVEL_PENDING',
        journeys: [_journey('j1', end: 52, distance: 27, amount: 94.5), if (withReturnJourney) _journey('j2', seq: 2, kind: 'RETURN', start: 52, end: 60, distance: 8, amount: 28)],
        can: can ?? {'startReturnJourney': true, 'finishTravel': true},
      );

    testWidgets('Recce Completed / Return Travel Pending card keeps the project locked', (t) async {
      final rig = await _open(t, api: completed());
      expect(find.text('Recce Completed'), findsOneWidget);
      expect(find.byKey(const ValueKey('travel-return-status')), findsOneWidget);
      expect(find.byKey(const ValueKey('travel-return-start')), findsOneWidget);
      expect(find.byKey(const ValueKey('travel-return-end')), findsOneWidget);
      expect(find.byKey(const ValueKey('travel-finish')), findsOneWidget);
      // Project Start is not offered again; the project stays Completed.
      expect(find.byKey(const ValueKey('project-start')), findsNothing);
      expect(find.byKey(const ValueKey('project-started')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('travel-return-start')));
      await t.pumpAndSettle();
      await _capture(t);
      await _type(t, '52.5');
      await t.tap(find.byKey(const ValueKey('travel-submit')));
      await t.pumpAndSettle();
      expect(rig.api.calls, ['journey-start:RETURN']);
      expect(rig.life.of(_p)!.completed, isTrue);
      expect(rig.life.of(_p)!.started, isFalse);
      expect(rig.api.plainStarts, 0);
      expect(rig.gps.reads, 0); // no GPS tracking / start fix for a return journey
    });

    testWidgets('Finish Travel asks to confirm and needs "No further return bike travel" when no return journey exists', (t) async {
      final rig = await _open(t, api: completed());
      await t.tap(find.byKey(const ValueKey('travel-finish')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('no-further-check')), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('finish-confirm'))).onPressed, isNull);
      await t.tap(find.byKey(const ValueKey('no-further-check')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('finish-confirm')));
      await t.pumpAndSettle();
      expect(rig.api.calls, ['finish']);
      expect(rig.api.lastNoFurther, isTrue);
    });

    testWidgets('Finish Travel with a recorded return journey is a plain confirmation', (t) async {
      final rig = await _open(t, api: completed(withReturnJourney: true));
      await t.tap(find.byKey(const ValueKey('travel-finish')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('no-further-check')), findsNothing);
      await t.tap(find.byKey(const ValueKey('finish-confirm')));
      await t.pumpAndSettle();
      expect(rig.api.lastNoFurther, isFalse);
    });

    testWidgets('a correction request shows a banner and re-captures the named side', (t) async {
      final api = _Api()
        ..lifecycle = _lc(lifecycle: 'COMPLETED', session: 'ENDED', canStart: false)
        ..travel = _travel(state: 'TRAVEL_COMPLETED', journeys: [_journey('j1', end: 52, distance: 27, amount: 94.5)], can: {'correct': true}, correction: {'journeyId': 'j1', 'side': 'END', 'reason': 'Photo is blurred'});
      final rig = await _open(t, api: api);
      expect(find.byKey(const ValueKey('travel-correction')), findsOneWidget);
      expect(find.text('Photo is blurred'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('travel-correct')));
      await t.pumpAndSettle();
      expect(find.text('Correct End Reading'), findsOneWidget);
      await _capture(t);
      await _type(t, '53');
      await t.tap(find.byKey(const ValueKey('travel-submit')));
      await t.pumpAndSettle();
      expect(rig.api.calls, ['correction:END']);
      expect(rig.api.lastSide, 'END');
      expect(rig.api.lastExpectedRev, 4);
    });

    testWidgets('pending travel is restored after sign in: banner on the project list', (t) async {
      t.view.physicalSize = const Size(360, 800);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final api = completed();
      api.pendingItems = [TravelPendingItem.fromJson({'project': {'id': _p, 'code': 'PRJ-1', 'name': 'Recce'}, ...api.travel!})];
      final rig = _Rig(_inHouseUser, api);
      await rig.signIn();
      await rig.shops.load();
      await t.pumpWidget(rig.host(const LiveProjectsScreen()));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('pending-travel-pA')), findsOneWidget);
      expect(find.text('Return Travel Pending'), findsOneWidget);
    });

    testWidgets('vendors never see the pending travel banner', (t) async {
      final api = completed();
      api.pendingItems = [TravelPendingItem.fromJson({'project': {'id': _p, 'code': 'PRJ-1', 'name': 'Recce'}, ...api.travel!})];
      final rig = _Rig(_vendorUser, api);
      await rig.signIn();
      await rig.shops.load();
      await t.pumpWidget(rig.host(const LiveProjectsScreen()));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('pending-travel')), findsNothing);
    });
  });

  group('Tamil', () {
    test('every new fixed string has a Tamil text', () {
      const keys = [
        'How are you travelling?',
        'Bike',
        'Public Transport',
        'Bike + Public Transport',
        'Return bike travel pending?',
        'Start Bike Travel',
        'End Bike Travel',
        'Take Odometer Photo',
        'Odometer reading (KM)',
        'Start KM',
        'End KM',
        'Distance',
        'Rate per KM',
        'Allowance (estimate)',
        'Start Bike Journey',
        'End Bike Journey',
        'Start Return Bike Journey',
        'End Return Bike Journey',
        'Finish Travel',
        'No further return bike travel',
        'Recce Completed',
        'Return Travel Pending',
        'Correction requested',
        'The end reading cannot be lower than the start reading.',
        'Another bike journey is still open. End it first.',
        'GPS location captured (accuracy {0} m)',
        'Journey in progress. Start reading {0} km',
      ];
      for (final k in keys) {
        expect(TaUi.tr(k), isNotNull, reason: k);
      }
    });

    testWidgets('the mode dialog renders in Tamil without overflow at 320 dp', (t) async {
      t.view.physicalSize = const Size(320, 640);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final rig = _Rig(_inHouseUser);
      await rig.signIn();
      await t.pumpWidget(rig.host(const LiveShopsScreen(projectId: _p, title: 'P'), locale: const Locale('ta')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('project-start')));
      await t.pumpAndSettle();
      expect(find.text('பொதுப் போக்குவரத்து'), findsOneWidget);
      expect(t.takeException(), isNull);
    });
  });
}
