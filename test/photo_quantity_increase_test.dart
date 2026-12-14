import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/mock/mock_seed.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/photos/photo_section.dart';
import 'package:signage_recce/l10n/app_localizations.dart';
import 'package:signage_recce/state/app_controller.dart';

/// Reported 2026-12-09: Acrylic with quantity 1 (photos taken, no board tag), quantity raised to 2 -> the first board's photo also showed
/// under Acrylic 02. A group created with quantity 2 from the start was fine (its photos carry the board tag).
SitePhoto _photo(String id, String label, {List<String>? units, String? markedFor}) => SitePhoto(
      id: id,
      path: 'demo://${id.codeUnits.last % 10}',
      label: label,
      angleNo: 1,
      capturedAt: DateTime(2026, 12, 9),
      width: 1200,
      height: 900,
      unitIds: units,
      annotations: markedFor == null ? null : [Annotation(id: 'a$id', type: AnnotationType.rectangle, w: 100, h: 50, itemId: markedFor)],
    );

void main() {
  test('quantity 1 -> 2: the existing photos are tagged to the first board, the new board owns nothing', () {
    final b = Board(id: 'g1', name: 'Acrylic', mediaCode: 'ACRYLIC', quantity: 1)..syncUnits();
    b.photos.add(_photo('a1', 'Left angle'));
    expect(b.photos.single.unitIds, isEmpty); // a single board needs no tag
    b.quantity = 2;
    b.syncUnits();
    final u1 = b.units[0], u2 = b.units[1];
    expect(b.photos.single.unitIds, [u1.id]);
    expect(b.photosOf(u1), hasLength(1));
    expect(b.photosOf(u2), isEmpty);
    // quantity 2 -> 3 changes nothing for the existing photo
    b.quantity = 3;
    b.syncUnits();
    expect(b.photos.single.unitIds, [u1.id]);
    expect(b.units.map((u) => u.id).toSet(), hasLength(3)); // unique stable ids
  });

  test('a group created with quantity 2 from the start is unchanged (no photo yet to tag)', () {
    final b = Board(id: 'g2', name: 'Plain Vinyl', mediaCode: 'PLAIN_VINYL', quantity: 2)..syncUnits();
    expect(b.units, hasLength(2));
    expect(b.photos, isEmpty);
  });

  testWidgets('Site Photos: each board shows only its own photos; an untagged old photo is not inherited by the added board', (tester) async {
    tester.view.physicalSize = const Size(1080, 3200);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final c = AppController(store: MemoryLocalStore());
    await c.init();
    c.loginWithPin(DemoAccounts.vendorPin);
    final s = c.shop('s_lakshmi')!..boards.clear();
    final b = c.addMediaGroups('s_lakshmi', [MediaGroupPlan(SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'GSB_SINGLE'), 2)]).single;
    final u1 = b.units[0], u2 = b.units[1];
    b.photos
      ..add(_photo('own1', 'Left angle', units: [u1.id]))
      ..add(_photo('own2', 'Front view', units: [u2.id]))
      ..add(_photo('old', 'Close up')) // untagged (older data): the first board's
      ..add(_photo('shared', 'Long shot', markedFor: u2.id)); // untagged but explicitly marked for board 2

    Future<void> show(String unitId) async {
      await tester.pumpWidget(ChangeNotifierProvider<AppController>.value(
        value: c,
        child: MaterialApp(
          theme: AppTheme.light(),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: SingleChildScrollView(child: PhotoSection(shopId: s.id, board: b, editable: true, unitId: unitId))),
        ),
      ));
      await tester.pumpAndSettle();
    }

    Finder tile(String id) => find.byKey(Key('photo_tile_$id'));

    await show(u1.id);
    expect(tile('own1'), findsOneWidget);
    expect(tile('old'), findsOneWidget);
    expect(tile('own2'), findsNothing); // board 2's photo
    await show(u2.id);
    expect(tile('own2'), findsOneWidget);
    expect(tile('shared'), findsOneWidget); // explicit marking for this board keeps the shared photo
    expect(tile('own1'), findsNothing); // board 1's photo is not inherited
    expect(tile('old'), findsNothing);
  });
}
