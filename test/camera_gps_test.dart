import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/services/location_service.dart';
import 'package:signage_recce/features/live_recce/data/recce_bill_models.dart';
import 'package:signage_recce/features/live_recce/presentation/recce_bills_screen.dart';
import 'package:signage_recce/features/live_recce/presentation/recce_returns_screen.dart';
import 'package:signage_recce/features/photos/camera_gps.dart';
import 'package:signage_recce/features/photos/gps_camera.dart';
import 'package:signage_recce/features/photos/photo_confirm.dart';
import 'package:signage_recce/l10n/app_localizations.dart';

/// Every camera capture has its OWN fresh GPS (2026-12-15). Scripted phone location: each call answers the next entry
/// (a [GeoFix] or an exception), so "fresh fix per capture", "retake = new fix" and the failure dialogs are provable.
class _Loc implements LocationService {
  _Loc(this.script);
  final List<Object> script;
  int calls = 0;
  int settings = 0;

  @override
  Future<GeoFix> currentFix({Duration timeout = const Duration(seconds: 20)}) async {
    final next = script[calls < script.length ? calls : script.length - 1];
    calls++;
    if (next is GeoFix) return next;
    throw next;
  }

  @override
  Future<bool> openSettings({bool appSettings = false}) async {
    settings++;
    return true;
  }
}

GeoFix _fix(double lat, {double acc = 8, DateTime? at, bool mocked = false}) => GeoFix(latitude: lat, longitude: 80.2, accuracyM: acc, capturedAt: at ?? DateTime.now(), isMocked: mocked);

Widget _app(Widget home, {LocationService? loc, Locale locale = const Locale('en')}) => Provider<LocationService>.value(
      value: loc ?? _Loc([_fix(13.0)]),
      child: MaterialApp(locale: locale, supportedLocales: const [Locale('en'), Locale('ta')], localizationsDelegates: AppLocalizations.localizationsDelegates, home: home),
    );

XFile _file(String n) => XFile('/none/$n.jpg', name: '$n.jpg');

/// A button that runs [body] with the real BuildContext and stores the result.
class _Runner extends StatelessWidget {
  const _Runner(this.body);
  final Future<void> Function(BuildContext) body;
  @override
  Widget build(BuildContext context) => Scaffold(body: Center(child: ElevatedButton(key: const Key('go'), onPressed: () => body(context), child: const Text('go'))));
}

void main() {
  group('ShutterGps (shared helper)', () {
    test('one request per capture: begin twice sends ONE request (no duplicate in flight)', () async {
      final loc = _Loc([_fix(13.0)]);
      final g = ShutterGps(loc)..begin()..begin();
      final r = await g.read();
      expect(r, isNotNull);
      expect(loc.calls, 1);
      expect(g.requests, 1);
    });

    test('retake = a NEW fix; the discarded photo\'s fix is never reused', () async {
      final loc = _Loc([_fix(13.1), _fix(13.2)]);
      final g = ShutterGps(loc);
      final first = await g.read();
      g.reset(); // Retake
      final second = await g.read();
      expect(first!.lat, 13.1);
      expect(second!.lat, 13.2);
      expect(loc.calls, 2);
    });

    test('a late answer of a discarded capture never lands on the next one', () async {
      final loc = _Loc([_fix(13.1), _fix(13.2)]);
      final g = ShutterGps(loc)..begin();
      g.reset(); // retake before the first answer arrived
      final r = await g.read();
      expect(r!.lat, 13.2);
    });

    test('flags: >50 m unverified, >200 m weak, older than the shutter stale, mock reported', () async {
      final now = DateTime.now();
      Future<CaptureGps?> run(GeoFix f) => (ShutterGps(_Loc([f]), clock: () => now)..begin()).read();
      expect((await run(_fix(13, acc: 20, at: now)))!.flags, isEmpty);
      expect((await run(_fix(13, acc: 60, at: now)))!.flags, ['GPS_UNVERIFIED']);
      expect((await run(_fix(13, acc: 250, at: now)))!.flags, ['GPS_UNVERIFIED', 'GPS_WEAK']);
      expect((await run(_fix(13, at: now.subtract(const Duration(seconds: 90)))))!.flags, ['GPS_STALE']);
      expect((await run(_fix(13, at: now, mocked: true)))!.flags, ['GPS_MOCKED']);
    });

    test('impossible or empty coordinates are never accepted (no fake position)', () async {
      for (final bad in [GeoFix(latitude: 0, longitude: 0, accuracyM: 5, capturedAt: DateTime.now()), GeoFix(latitude: 95, longitude: 10, accuracyM: 5, capturedAt: DateTime.now()), GeoFix(latitude: double.nan, longitude: 10, accuracyM: 5, capturedAt: DateTime.now())]) {
        final g = ShutterGps(_Loc([bad]));
        expect(await g.read(), isNull);
        expect(g.error, isA<LocationException>());
      }
      expect(validCoordinates(13, 80), isTrue);
    });
  });

  group('resolve dialog', () {
    testWidgets('denied / off / timeout: clear message, Retry reads a NEW fix, the picture waits', (t) async {
      for (final (issue, msg) in [
        (LocationIssue.permissionDenied, 'Location permission is needed to capture GPS.'),
        (LocationIssue.serviceDisabled, 'Location (GPS) is turned off. Turn it on to capture the shop location.'),
        (LocationIssue.timeout, 'Could not get a fresh GPS fix. Move to an open area and try again.'),
      ]) {
        final loc = _Loc([LocationException(issue, msg), _fix(13.5)]);
        CaptureGps? got;
        await t.pumpWidget(_app(_Runner((ctx) async => got = await ShutterGps(loc).resolve(ctx)), loc: loc));
        await t.tap(find.byKey(const Key('go')));
        await t.pumpAndSettle();
        expect(find.text('Location is needed'), findsOneWidget);
        expect(find.textContaining(msg), findsOneWidget);
        expect(find.byKey(const Key('gps-retry')), findsOneWidget);
        await t.tap(find.byKey(const Key('gps-retry')));
        await t.pumpAndSettle();
        expect(got?.lat, 13.5);
        expect(loc.calls, 2);
      }
    });

    testWidgets('permission/off offer Open settings; Cancel gives no location', (t) async {
      final loc = _Loc([const LocationException(LocationIssue.permissionDeniedForever, 'Location permission is blocked. Enable it in app settings.')]);
      CaptureGps? got = CaptureGps(lat: 1, lng: 1, accuracy: 1, fixAt: DateTime.now(), shutterAt: DateTime.now());
      var done = false;
      await t.pumpWidget(_app(_Runner((ctx) async {
        got = await ShutterGps(loc).resolve(ctx);
        done = true;
      }), loc: loc));
      await t.tap(find.byKey(const Key('go')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('gps-settings')));
      await t.pumpAndSettle();
      expect(loc.settings, 1);
      expect(find.text('Location is needed'), findsOneWidget); // still off after settings: asked again, never a fake fix
      await t.tap(find.byKey(const Key('gps-cancel')));
      await t.pumpAndSettle();
      expect(done, isTrue);
      expect(got, isNull);
    });

    testWidgets('the message is shown in Tamil', (t) async {
      final loc = _Loc([const LocationException(LocationIssue.serviceDisabled, 'Location (GPS) is turned off.')]);
      await t.pumpWidget(_app(_Runner((ctx) async => ShutterGps(loc).resolve(ctx)), loc: loc, locale: const Locale('ta')));
      await t.tap(find.byKey(const Key('go')));
      await t.pumpAndSettle();
      expect(find.text('இருப்பிடம் தேவை'), findsOneWidget);
      expect(find.textContaining('இருப்பிடம் (GPS) அணைக்கப்பட்டுள்ளது.'), findsOneWidget);
      expect(find.text('Location is needed'), findsNothing);
    });
  });

  group('captureCameraWithGps', () {
    testWidgets('accepted only with its own fix, read for THIS capture', (t) async {
      final loc = _Loc([_fix(13.7)]);
      GpsPhoto? got;
      await t.pumpWidget(_app(_Runner((ctx) async => got = await captureCameraWithGps(ctx, shooter: (c, g) async {
            g.begin(); // the shutter
            return _file('a');
          })), loc: loc));
      await t.tap(find.byKey(const Key('go')));
      await t.pumpAndSettle();
      expect(got!.gps.lat, 13.7);
      expect(loc.calls, 1);
    });

    testWidgets('a cancelled capture is not evidence and asks for no location', (t) async {
      final loc = _Loc([_fix(13.7)]);
      GpsPhoto? got = GpsPhoto(file: _file('x'), gps: CaptureGps(lat: 1, lng: 1, accuracy: 1, fixAt: DateTime.now(), shutterAt: DateTime.now()));
      await t.pumpWidget(_app(_Runner((ctx) async => got = await captureCameraWithGps(ctx, shooter: (c, g) async => null)), loc: loc));
      await t.tap(find.byKey(const Key('go')));
      await t.pumpAndSettle();
      expect(got, isNull);
      expect(loc.calls, 0);
    });

    testWidgets('no location (Cancel on the dialog) = the picture is refused, with a message', (t) async {
      final loc = _Loc([const LocationException(LocationIssue.timeout, 'Could not get a fresh GPS fix. Move to an open area and try again.')]);
      GpsPhoto? got;
      var asked = false;
      await t.pumpWidget(_app(_Runner((ctx) async => got = await captureCameraWithGps(ctx, shooter: (c, g) async {
            asked = true;
            return _file('b');
          })), loc: loc));
      await t.tap(find.byKey(const Key('go')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('gps-cancel')));
      await t.pumpAndSettle();
      expect(asked, isTrue);
      expect(got, isNull);
      expect(find.textContaining('Photo not added: GPS location is not available'), findsOneWidget);
    });
  });

  group('capture flows', () {
    testWidgets('Submit Bills camera: own fix kept on the file; no location = no file; gallery/PDF paths untouched', (t) async {
      final loc = _Loc([_fix(13.4), const LocationException(LocationIssue.permissionDenied, 'Location permission is needed to capture GPS.')]);
      List<LocalBillFile> got = const [];
      await t.pumpWidget(_app(_Runner((ctx) async => got = await pickBillFiles(ctx, service: loc, shooter: (c, g) async {
            g.begin();
            return _file('bill');
          })), loc: loc));
      await t.tap(find.byKey(const Key('go')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('bill-pick-camera')));
      await t.pumpAndSettle();
      expect(got, hasLength(1));
      expect(got.single.gps!.lat, 13.4);
      // second capture: permission denied -> Cancel -> no file
      await t.tap(find.byKey(const Key('go')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('bill-pick-camera')));
      await t.pumpAndSettle();
      expect(find.text('Location is needed'), findsOneWidget);
      await t.tap(find.byKey(const Key('gps-cancel')));
      await t.pumpAndSettle();
      expect(got, isEmpty);
    });

    testWidgets('Return proof camera needs a fix too', (t) async {
      final loc = _Loc([_fix(13.9)]);
      List<LocalBillFile> got = const [];
      await t.pumpWidget(_app(_Runner((ctx) async => got = await pickReturnScreenshots(ctx, service: loc, shooter: (c, g) async => _file('ret'))), loc: loc));
      await t.tap(find.byKey(const Key('go')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const ValueKey('return-pick-camera')));
      await t.pumpAndSettle();
      expect(got.single.gps!.lat, 13.9);
      expect(got.single.gps!.shutterAt, isNotNull);
    });

    testWidgets('site photo preview Retake resets the fix; a cancelled preview keeps nothing', (t) async {
      // captureConfirmedSitePhoto resets the capture\'s location request before EVERY shot (first take and each Retake).
      final loc = _Loc([_fix(13.1), _fix(13.2)]);
      final g = ShutterGps(loc);
      final seen = <double>[];
      var shots = 0;
      await t.pumpWidget(_app(_Runner((ctx) async {
        final x = await captureConfirmedSitePhoto(ctx, gps: g, shooter: (c) async {
          shots++;
          g.begin();
          return _file('s$shots');
        });
        if (x != null) seen.add((await g.read())!.lat);
      }), loc: loc));
      await t.tap(find.byKey(const Key('go')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('photo-confirm-retake')));
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('photo-confirm-ok')));
      await t.pumpAndSettle();
      expect(shots, 2);
      expect(seen, [13.2]); // the second capture's own fix, not the first (discarded) one
      expect(loc.calls, 2);
    });
  });

  test('discardCameraFile removes only the rejected capture', () {
    final f = File('${Directory.systemTemp.path}/gps_cam_${DateTime.now().microsecondsSinceEpoch}.jpg')..writeAsBytesSync([1, 2, 3]);
    discardCameraFile(f.path);
    expect(f.existsSync(), isFalse);
  });
}
