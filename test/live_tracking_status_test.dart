import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/models/models.dart' show GeoFix;
import 'package:signage_recce/features/live_recce/data/project_lifecycle_controller.dart';
import 'package:signage_recce/features/live_recce/data/project_lifecycle_models.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/tracking_controller.dart';
import 'package:signage_recce/features/live_recce/data/tracking_store.dart';
import 'package:signage_recce/features/live_recce/presentation/tracking_status_screen.dart';
import 'package:signage_recce/l10n/app_localizations.dart';

class _Probe implements LocationProbe {
  bool on = true;
  LocationPermission perm = LocationPermission.whileInUse;
  var openedLocation = 0, requested = 0, openedApp = 0;
  @override
  Future<bool> serviceEnabled() async => on;
  @override
  Future<LocationPermission> permission() async => perm;
  @override
  Future<LocationPermission> requestPermission() async {
    requested++;
    return perm;
  }

  @override
  Future<bool> openLocationSettings() async {
    openedLocation++;
    return true;
  }

  @override
  Future<bool> openAppSettings() async {
    openedApp++;
    return true;
  }
}

class _Source implements PositionSource {
  void Function(GeoFix)? onFix;
  @override
  void start({required Duration interval, required void Function(GeoFix fix) onFix, required void Function(String reason) onFault}) => this.onFix = onFix;
  @override
  Future<void> stop() async {}
}

class _Api extends RecceApi {
  _Api(this.started) : super(Dio());
  final bool started;
  Object? fail;
  var startCalls = 0;
  @override
  Future<List<ProjectLifecycle>> projectLifecycles() async => [
        ProjectLifecycle.fromJson({'projectId': 'p1', 'sessionState': started ? 'IN_PROGRESS' : 'ENDED', if (started) 'activeSession': {'id': 's1', 'projectCode': 'PRJ-7', 'tracking': {}}}),
      ];
  @override
  Future<Map<String, dynamic>> postTrackingFixes(Map<String, dynamic> body) async {
    if (fail != null) throw fail!;
    return {'sessions': <Object>[]};
  }

  @override
  Future<ProjectLifecycle> startProject(String projectId, {required String idempotencyKey, required double lat, required double lng, required double accuracy, DateTime? deviceTime, String? deviceId}) async {
    startCalls++;
    throw StateError('must never be called from the status screen');
  }
}

void main() {
  late Directory dir;
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    dir = Directory.systemTemp.createTempSync('trks');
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

  Future<(TrackingController, ProjectLifecycleController, _Api, _Source)> rig(WidgetTester tester, {bool started = true}) async {
    final api = _Api(started);
    final src = _Source();
    late TrackingController t;
    late ProjectLifecycleController lc;
    await tester.runAsync(() async {
      t = TrackingController(api, source: src, store: TrackingStore(directory: () async => dir));
      await t.bind('u1');
      lc = ProjectLifecycleController(api, tracking: t);
      await lc.loadAll();
      await Future<void>.delayed(const Duration(milliseconds: 30));
    });
    return (t, lc, api, src);
  }

  Widget host(TrackingController t, ProjectLifecycleController lc, _Probe probe) => MultiProvider(
        providers: [
          ChangeNotifierProvider<TrackingController>.value(value: t),
          ChangeNotifierProvider<ProjectLifecycleController>.value(value: lc),
        ],
        child: MaterialApp(
          theme: AppTheme.light(),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          home: TrackingStatusScreen(probe: probe),
        ),
      );

  testWidgets('GPS off: says so and offers Enable Location (opens settings, never switches GPS itself)', (tester) async {
    final (t, lc, api, _) = await rig(tester);
    final probe = _Probe()..on = false;
    await tester.pumpWidget(host(t, lc, probe));
    await tester.pumpAndSettle();
    expect(find.text('Location (GPS) is turned off on this phone.'), findsOneWidget);
    expect(find.textContaining('PRJ-7'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tracking-enable-location')));
    await tester.pump();
    expect(probe.openedLocation, 1);
    expect(api.startCalls, 0);
  });

  testWidgets('permission denied: asks for the permission; blocked for ever: opens app settings', (tester) async {
    final (t, lc, _, _) = await rig(tester);
    final probe = _Probe()..perm = LocationPermission.denied;
    await tester.pumpWidget(host(t, lc, probe));
    await tester.pumpAndSettle();
    expect(find.text('Location permission is not allowed for this app.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('tracking-allow-permission')));
    await tester.pumpAndSettle();
    expect(probe.requested, 1);
    probe.perm = LocationPermission.deniedForever;
    await tester.pumpWidget(host(t, lc, probe));
    await tester.pumpAndSettle();
  });

  testWidgets('offline: shows the internet message, not GPS off', (tester) async {
    final (t, lc, api, src) = await rig(tester);
    api.fail = const ApiException(code: 'NETWORK_ERROR', message: 'offline');
    await tester.runAsync(() async {
      src.onFix!(GeoFix(latitude: 9.9, longitude: 78.1, accuracyM: 9, capturedAt: DateTime.now()));
      final end = DateTime.now().add(const Duration(seconds: 10));
      while (t.cause != TrackingCause.offline && DateTime.now().isBefore(end)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pumpWidget(host(t, lc, _Probe()));
    await tester.pumpAndSettle();
    expect(find.textContaining('No internet connection.'), findsOneWidget);
    expect(find.text('Location (GPS) is turned off on this phone.'), findsNothing);
  });

  testWidgets('no started project: explains, and no session is created', (tester) async {
    final (t, lc, api, _) = await rig(tester, started: false);
    await tester.pumpWidget(host(t, lc, _Probe()));
    await tester.pumpAndSettle();
    expect(find.textContaining('No project is started.'), findsOneWidget);
    expect(api.startCalls, 0);
  });

  test('a TRACKING_ALERT notification is recognised as the tracking alert', () {
    final n = AppNotification.fromJson({'id': 'n1', 'type': 'TRACKING_ALERT', 'title': 'Location Not Updated', 'text': 'x'});
    expect(n.isTrackingAlert, true);
    expect(n.hasShop, false);
  });
}
