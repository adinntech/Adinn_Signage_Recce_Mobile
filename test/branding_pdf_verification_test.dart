import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:signage_recce/core/branding/adinn_brand.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/mock/mock_seed.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/drawing/drawing_labels.dart';
import 'package:signage_recce/features/survey/site_markup_painter.dart';
import 'package:signage_recce/features/report/model_image_renderer.dart';
import 'package:signage_recce/features/report/report_pdf.dart';
import 'package:signage_recce/features/report/report_service.dart';
import 'package:signage_recce/features/model3d/signage_spec.dart';
import 'package:signage_recce/features/model3d/technical_drawing.dart';
import 'package:signage_recce/state/app_controller.dart';

import 'helpers.dart';
import 'support/evidence_fixture.dart';

/// Real photo-like JPEG (not a black placeholder) so the rendered pages can
/// be inspected.
class _GradientImages implements ReportImageLoader {
  ReportImage _img() {
    final im = img.Image(width: 800, height: 600);
    for (final p in im) {
      p
        ..r = (p.x * 255 / 800).round()
        ..g = (p.y * 255 / 600).round()
        ..b = 140;
    }
    return ReportImage(img.encodeJpg(im, quality: 80), 800, 600);
  }

  @override
  Future<ReportImage?> photo(
    SitePhoto photo, {
    required bool annotated,
    MarkupLabels? labels,
  }) async => _img();

  @override
  Future<ReportImage?> file(String path) async => _img();
}

Future<void> _loadFonts() async {
  final loader = FontLoader('NotoSansTamil');
  for (final f in ['Regular', 'Bold']) {
    final bytes = File('assets/fonts/NotoSansTamil-$f.ttf').readAsBytesSync();
    loader.addFont(Future.value(ByteData.sublistView(bytes)));
  }
  await loader.load();
  final root = Platform.environment['FLUTTER_ROOT'];
  final rob = File(
    '${root ?? ''}/bin/cache/artifacts/material_fonts/roboto-regular.ttf',
  );
  if (root != null && rob.existsSync()) {
    final l = FontLoader('Roboto')
      ..addFont(Future.value(ByteData.sublistView(rob.readAsBytesSync())));
    await l.load();
  }
}

const _shop = 's_lakshmi';

SignageModelSpec _specForBoard(Board b) => SignageModelSpec.of(b, b.units.first);

SignageModelSpec _specFor() => _specForBoard(
  Board(
    id: 'b',
    name: 'B',
    mediaCode: SignageCatalog.gsb,
    installationCode: 'single_pole',
    width: 8,
    height: 3,
  ),
);

/// Same zone key the report pipeline uses for the report language.
Future<T> _withTamil<T>(bool ta, Future<T> Function() f) =>
    runZoned(f, zoneValues: {#reportTamil: ta});

Future<AppController> _fixture({int boards = 1}) async {
  final c = AppController(store: MemoryLocalStore());
  await c.init();
  c.loginWithPin(DemoAccounts.vendorPin);
  final s = c.shop(_shop)!..boards.clear();
  c.setShopLocation(s, gpsAt(10.8627, 78.6897));
  final b =
      c.addMediaGroups(_shop, [
          MediaGroupPlan(
            SignageCatalog.mediaOptions.firstWhere(
              (o) => o.key == 'GSB_SINGLE',
            ),
            1,
          ),
        ]).single
        ..width = 3
        ..height = 2
        ..installationCode = 'wall_mount';
  if (boards > 1) c.increaseQuantity(_shop, b, boards);
  completeAnswers(b);
  addValidEvidence(c, _shop, b);
  if (boards > 1) ensureEvidenceForAllUnits(b);
  return c;
}

void main() {
  test('logo assets keep their original aspect ratios', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    for (final ta in [false, true]) {
      final bytes = File(AdinnBrand.asset(tamil: ta)).readAsBytesSync();
      final im = img.decodePng(bytes)!;
      final declared = AdinnBrand.size(tamil: ta);
      expect(im.width, declared.width.toInt(), reason: 'ta=$ta width');
      expect(im.height, declared.height.toInt(), reason: 'ta=$ta height');
      expect(AdinnBrand.aspect(tamil: ta), closeTo(im.width / im.height, 1e-9));
    }
    // Different assets, different ratios (never one stretched to the other).
    expect(
      AdinnBrand.aspect(tamil: false),
      isNot(closeTo(AdinnBrand.aspect(tamil: true), 0.1)),
    );
  });

  testWidgets('AdinnLogoImage shows the locale logo, contain-fitted', (
    tester,
  ) async {
    for (final ta in [false, true]) {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(child: AdinnLogoImage(height: 40, plate: true, tamil: ta)),
        ),
      );
      final image = tester.widget<Image>(find.byType(Image));
      expect(image.fit, BoxFit.contain);
      expect((image.image as AssetImage).assetName, AdinnBrand.asset(tamil: ta));
    }
  });

  test('drawing wording differs per language and is all predefined', () {
    const en = DrawingLabels(), ta = DrawingLabels(tamil: true);
    final pairs = <(String, String)>[
      (en.front, ta.front),
      (en.side, ta.side),
      (en.project, ta.project),
      (en.shop, ta.shop),
      (en.address, ta.address),
      (en.board, ta.board),
      (en.media, ta.media),
      (en.installation, ta.installation),
      (en.size, ta.size),
      (en.area, ta.area),
      (en.bottomFromGl, ta.bottomFromGl),
      (en.depth, ta.depth),
      (en.date, ta.date),
      (en.drawnBy, ta.drawnBy),
      (en.clearance, ta.clearance),
      (en.overall, ta.overall),
      (en.poleSpacing, ta.poleSpacing),
      (en.foundation, ta.foundation),
      (en.ground, ta.ground),
      (en.title('X'), ta.title('X')),
      (en.noAnswers, ta.noAnswers),
    ];
    for (final (e, t) in pairs) {
      expect(t, isNot(e));
      expect(RegExp('[஀-௿]').hasMatch(t), isTrue, reason: t);
    }
    // User text passes through untouched.
    expect(ta.title('SAKTHI MASALA'), contains('SAKTHI MASALA'));
    expect(en == const DrawingLabels(), isTrue);
    expect(en == ta, isFalse);
  });

  test('technical drawing repaints when the language changes', () {
    final spec = _specFor();
    final a = TechnicalDrawingPainter(spec: spec, view: DrawingView.front);
    final b = TechnicalDrawingPainter(
      spec: spec,
      view: DrawingView.front,
      tamil: true,
    );
    expect(b.shouldRepaint(a), isTrue);
  });

  testWidgets(
    'English and Tamil PDFs (single + multi board): no blank pages, logo, '
    'written for visual inspection',
    (tester) async {
      await tester.runAsync(() async {
        await _loadFonts();
        for (final boards in [1, 2]) {
          final c = await _fixture(boards: boards);
          final files = <String, Uint8List>{};
          ReportService svc(String tag) => ReportService(
            images: _GradientImages(),
            models: const OffscreenModelImageRenderer(),
            writer: (b) async {
              files[tag] = b;
              return '/$tag.pdf';
            },
            reader: (p) async => files[p.substring(1, p.length - 4)],
            useIsolate: false,
          );
          final reports = await Future.wait([
            svc('en').generate(c, _shop, requireComplete: true),
            svc('ta').generate(c, _shop, requireComplete: true, tamil: true),
          ]);
          for (final n in ['en', 'ta']) {
            expect(String.fromCharCodes(files[n]!.sublist(0, 5)), '%PDF-');
            File('build/export/verify_${boards}b_$n.pdf')
              ..createSync(recursive: true)
              ..writeAsBytesSync(files[n]!);
          }
          // One landscape sheet per board is required; the portrait part is
          // not padded with an empty page.
          for (final r in reports) {
            expect(r.pageCount, greaterThanOrEqualTo(1 + boards));
          }
          // Toggling language does not create report records.
          final before = c.reportsForShop(_shop).length;
          final bytes = await svc(
            'x',
          ).renderBytes(c, _shop, requireComplete: true, tamil: true);
          expect(bytes.length, greaterThan(1000));
          expect(c.reportsForShop(_shop).length, before);
        }
        for (final ta in [false, true]) {
          final logo = await ReportService.reportLogo(tamil: ta);
          expect(logo, isNotNull);
          expect(
            logo!.width / logo.height,
            closeTo(AdinnBrand.aspect(tamil: ta), 0.01),
          );
          expect(img.decodePng(logo.bytes)!.numChannels, 3, reason: 'opaque');
        }
      });
    },
  );

  testWidgets('2D drawing sheet renders in both languages (PNG for review)', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await _loadFonts();
      final c = await _fixture();
      final b = c.shop(_shop)!.boards.single;
      for (final ta in [false, true]) {
        final logo = await AdinnBrand.image(tamil: ta);
        final img0 = logo;
        expect(img0.width / img0.height, closeTo(AdinnBrand.aspect(tamil: ta), 1e-6));
        final spec = _specForBoard(b);
        final r = const OffscreenModelImageRenderer();
        final out = await _withTamil(ta, () => r.drawing(spec, DrawingView.front));
        File('build/export/drawing_${ta ? 'ta' : 'en'}.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync(out!.bytes);
      }
      ui.PlatformDispatcher.instance; // keep dart:ui import used
    });
  });
}
