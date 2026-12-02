import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/core/utils/formatters.dart';
import 'package:signage_recce/data/mock/mock_seed.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/photos/photo_meta.dart';
import 'package:signage_recce/features/photos/site_photo_view.dart';
import 'package:signage_recce/features/report/report_service.dart';
import 'package:signage_recce/l10n/ta_report.dart';

import 'report_test.dart' show FakeImages, Rig, latin1Text;

/// Every photo in the PDF tells when and where it was taken. The wording is one shared formatter (also used by the phone's viewer).

SitePhoto _photo({GeoFix? geo}) => SitePhoto(
      id: 'p1',
      path: '/x.jpg',
      label: 'Front view',
      capturedAt: DateTime(2026, 12, 2, 9, 50),
      width: 400,
      height: 300,
      geo: geo,
    );

void main() {
  final fix = GeoFix(latitude: 9.925031, longitude: 78.095862, accuracyM: 19.6, capturedAt: DateTime(2026, 12, 2, 9, 50));
  final when = fmtDateTime(DateTime(2026, 12, 2, 9, 50));

  group('photo meta wording', () {
    test('with a GPS fix: time, latitude, longitude and accuracy', () {
      expect(photoMetaLine(_photo(geo: fix)), 'Captured $when | Lat 9.92503, Long 78.09586 (±20 m)');
    });

    test('without a fix: GPS not available', () {
      expect(photoMetaLine(_photo()), 'Captured $when | GPS: not available');
    });

    test('the viewer wording is the same shared formatter', () {
      expect(photoGpsText(_photo()), 'No GPS tag');
      expect(photoGpsText(_photo(geo: fix)), 'GPS 9.92503, 78.09586 (±20 m)');
      expect(photoCapturedText(_photo()), 'Captured $when');
    });

    test('Tamil report translates the fixed words only', () {
      final ta = TamilReport.tr(photoMetaLine(_photo(geo: fix)))!;
      expect(ta, contains('9.92503'));
      expect(ta, contains('78.09586'));
      expect(ta, isNot(contains('Captured')));
      expect(TamilReport.tr(photoMetaLine(_photo()))!, contains('GPS'));
    });
  });

  group('report data and PDF', () {
    test('every picture entry carries a meta line, also without a fix', () async {
      final r = await Rig.create();
      r.login(DemoAccounts.vendorPin);
      final shop = r.c.shop('s_meenakshi')!;
      shop.boards.expand((b) => b.photos).first.geo = null;
      final report = await r.service.generate(r.c, shop.id);
      final pictures = [
        for (final g in report.snapshot['groups'] as List) ...((g as Map)['pictures'] as List),
      ];
      expect(pictures, isNotEmpty);
      for (final pic in pictures) {
        expect('${(pic as Map)['meta']}', startsWith('Captured '));
      }
      expect(pictures.any((e) => '${(e as Map)['meta']}'.contains('GPS: not available')), isTrue);
      expect(latin1Text(r.files[report.path]!), contains('GPS: not available'));
    });

    test('the placeholder frame also shows the meta line, and the missing photos are counted', () async {
      final r = await Rig.create(images: FakeImages(missing: true));
      r.login(DemoAccounts.vendorPin);
      final report = await r.service.generate(r.c, 's_meenakshi');
      final text = latin1Text(r.files[report.path]!);
      expect(text, contains('Image not available on this device'));
      expect(text, contains('Captured '));
      expect(r.service.lastMissingPhotos, greaterThan(0));
    });
  });

  group('picture loading', () {
    test('readPhotoBytes gives up after the timeout and returns null (never throws)', () async {
      HttpOverrides.global = null; // flutter_test blocks real sockets by default
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final hold = Completer<void>();
      server.listen((req) async {
        await hold.future; // never answers within the test
        await req.response.close();
      });
      final sw = Stopwatch()..start();
      final bytes = await readPhotoBytes('http://127.0.0.1:${server.port}/p.jpg', timeout: const Duration(milliseconds: 300));
      expect(bytes, isNull);
      expect(sw.elapsedMilliseconds, lessThan(5000));
      hold.complete();
      await server.close(force: true);
    });

    test('a refused link (not 200) and a missing file are null', () async {
      HttpOverrides.global = null;
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) async {
        req.response.statusCode = 403;
        await req.response.close();
      });
      expect(await readPhotoBytes('http://127.0.0.1:${server.port}/p.jpg'), isNull);
      expect(await readPhotoBytes('/no/such/file.jpg'), isNull);
      await server.close(force: true);
    });

    test('a marked photo is downloaded once (original, then annotated); a failed download is tried again', () async {
      var calls = 0;
      final loader = DeviceReportImageLoader(
        fetch: (path) async {
          calls++;
          return path.endsWith('bad') ? null : Uint8List.fromList([1, 2, 3]);
        },
      );
      SitePhoto at(String url) => SitePhoto(id: url, path: url, label: 'L', capturedAt: DateTime(2026), width: 10, height: 10);
      final p = at('https://x/a.jpg'); // the fake bytes do not decode: the picture is null, the fetch still counts once
      await loader.photo(p, annotated: false);
      await loader.photo(p, annotated: true);
      expect(calls, 1);
      loader.clearCache();
      await loader.photo(p, annotated: false);
      expect(calls, 2);
      final bad = at('https://x/bad');
      await loader.photo(bad, annotated: false);
      await Future<void>.delayed(Duration.zero);
      await loader.photo(bad, annotated: false);
      expect(calls, 4, reason: 'a failed download is not remembered');
    });
  });

  group('ShopPhoto size', () {
    Map<String, dynamic> json({Object? w, Object? h}) => {'id': 'x', 'category': 'FRONT_VIEW', 'width': w, 'height': h};

    test('width and height are read when the server sends them', () {
      final p = ShopPhoto.fromJson(json(w: 3000, h: 4000));
      expect(p.width, 3000);
      expect(p.height, 4000);
    });

    test('missing, zero or wrong values are null (the bridge then falls back to 1200x900)', () {
      expect(ShopPhoto.fromJson(json()).width, isNull);
      expect(ShopPhoto.fromJson(json(w: 0, h: -5)).width, isNull);
      expect(ShopPhoto.fromJson(json(w: 'abc', h: '720')).width, isNull);
      expect(ShopPhoto.fromJson(json(w: 'abc', h: '720')).height, 720);
    });
  });
}
