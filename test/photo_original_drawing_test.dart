import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/mock/mock_seed.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/models/photo_requirement.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/photos/photo_section.dart';
import 'package:signage_recce/features/photos/site_photo_view.dart';
import 'package:signage_recce/l10n/app_localizations.dart';
import 'package:signage_recce/l10n/ta_report.dart';
import 'package:signage_recce/state/app_controller.dart';

/// Original Photo next to its Drawing Photo, and "Front view #2" numbering (display side; the server allocates the numbers).
SitePhoto _photo(String id, String label, {int? no, bool marked = false}) => SitePhoto(
      id: id,
      path: 'demo://${id.codeUnits.last % 10}',
      label: label,
      angleNo: no,
      capturedAt: DateTime(2026, 12, 5),
      width: 1200,
      height: 900,
      annotations: marked ? [Annotation(id: 'a$id', type: AnnotationType.rectangle, w: 100, h: 50)] : null,
    );

void main() {
  group('numbers on the models', () {
    test('ShopPhoto reads the server number; missing, zero or junk means none', () {
      ShopPhoto p(Object? v) => ShopPhoto.fromJson({'id': 'x', 'category': 'SHOP_FRONT', if (v != null) 'angleNo': v});
      expect(p(2).angleNo, 2);
      expect(p(null).angleNo, isNull);
      expect(p(0).angleNo, isNull);
      expect(p(-3).angleNo, isNull);
      expect(p('7').angleNo, isNull);
    });

    test('SitePhoto name: label + stable number; a draft still without a number shows the plain angle; JSON keeps it', () {
      expect(_photo('a', 'Front view', no: 2).displayName, 'Front view #2');
      expect(_photo('a', 'Front view').displayName, 'Front view');
      final back = SitePhoto.fromJson(_photo('a', 'Left angle', no: 3).toJson());
      expect(back.angleNo, 3);
      expect(back.displayName, 'Left angle #3');
      expect(SitePhoto.fromJson(_photo('a', 'Left angle').toJson()).angleNo, isNull);
    });

    test('hasDrawing only when saved drawings exist', () {
      expect(_photo('a', 'Front view').hasDrawing, isFalse);
      expect(_photo('b', 'Front view', marked: true).hasDrawing, isTrue);
    });
  });

  testWidgets('a photo with drawings shows Original Photo and Drawing Photo side by side; one without shows only the original', (tester) async {
    tester.view.physicalSize = const Size(1080, 3200);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final c = AppController(store: MemoryLocalStore());
    await c.init();
    c.loginWithPin(DemoAccounts.vendorPin);
    final s = c.shop('s_lakshmi')!..boards.clear();
    final b = c.addMediaGroups('s_lakshmi', [MediaGroupPlan(SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'GSB_SINGLE'), 1)]).single;
    b.photos
      ..add(_photo('p1', 'Front view', no: 1, marked: true))
      ..add(_photo('p2', 'Front view', no: 2))
      ..add(_photo('p3', 'Left angle', no: 1));
    await tester.pumpWidget(ChangeNotifierProvider<AppController>.value(
      value: c,
      child: MaterialApp(
        theme: AppTheme.light(),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: SingleChildScrollView(child: PhotoSection(shopId: s.id, board: b, editable: true))),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('photo_original_p1')), findsOneWidget);
    expect(find.byKey(const Key('photo_drawing_p1')), findsOneWidget);
    expect(find.text('Front view #1 — Original Photo'), findsOneWidget);
    expect(find.text('Front view #1 — Drawing Photo'), findsOneWidget);
    // same parent name on both; the drawing photo has no number of its own
    expect(find.textContaining('Front view #3'), findsNothing);
    expect(find.byKey(const Key('photo_original_p2')), findsOneWidget);
    expect(find.byKey(const Key('photo_drawing_p2')), findsNothing, reason: 'no drawings: no fake Drawing Photo');
    expect(find.text('Front view #2 — Original Photo'), findsOneWidget);
    expect(find.text('Left angle #1 — Original Photo'), findsOneWidget);
    // pairing keeps the original and the drawing on one row
    final o = tester.getTopLeft(find.byKey(const Key('photo_original_p1')));
    final d = tester.getTopLeft(find.byKey(const Key('photo_drawing_p1')));
    expect(d.dy, o.dy);
    expect(d.dx, greaterThan(o.dx));
    // the photo itself and the evidence count are untouched (one original capture, not two images)
    expect(b.photos, hasLength(3));
    expect(b.groupPhotos.length, 3);
  });

  group('PDF captions', () {
    test('English words and Tamil: angle translated, number and unit kept', () {
      expect(TamilReport.tr('Front view #2 — Original Photo (Unit 01)'), 'முன்புறத் தோற்றம் #2 — அசல் புகைப்படம் (Unit 01)');
      expect(TamilReport.tr('Front view #2 — Drawing Photo: 2 marking(s)'), startsWith('முன்புறத் தோற்றம் #2 — வரைபடம் சேர்க்கப்பட்ட புகைப்படம்'));
      expect(TamilReport.tr('Original site photo – Front view (Unit 01)'), isNotNull, reason: 'older caption still translates');
    });
  });
}
