import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/mock/mock_seed.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/board/board_editor_screen.dart';
import 'package:signage_recce/features/shop/add_media_sheet.dart';
import 'package:signage_recce/state/app_controller.dart';

/// The one-NLB-subtype-per-shop rule on the board editor's own Media Type
/// step and on the controller (every route, not only the Add Media sheet).
/// Offline (local) data only; no backend.

const _shop = 's_lakshmi';
const _single = 'NLB_SINGLE_FRAME';
const _box = 'NLB_BOX_FRAME';

Future<AppController> _vendor() async {
  final c = AppController(store: MemoryLocalStore());
  await c.init();
  c.loginWithPin(DemoAccounts.vendorPin);
  c.shop(_shop)!.boards.clear();
  return c;
}

Board _nlbBoard(AppController c, String? subtype, {bool? doubleSided}) {
  final b = c.addBoard(_shop);
  b.mediaCode = SignageCatalog.nlb;
  b.nlbSubtype = subtype;
  b.doubleSided = subtype == null ? doubleSided : subtype == _box;
  return b;
}

Board _other(AppController c, String code) {
  final b = c.addBoard(_shop);
  b.mediaCode = code;
  return b;
}

Widget _host(AppController c, Widget child) =>
    ChangeNotifierProvider<AppController>.value(
      value: c,
      child: MaterialApp(theme: AppTheme.light(), home: child),
    );

/// Opens the editor of [b] on its Media Type grid.
Future<void> _openMediaStep(WidgetTester tester, AppController c, Board b) async {
  tester.view.physicalSize = const Size(1080, 2400);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    _host(c, BoardEditorScreen(shopId: _shop, boardId: b.id)),
  );
  await tester.pumpAndSettle();
  if (find.byKey(const Key('media_NLB')).evaluate().isEmpty) {
    await tester.scrollUntilVisible(
      find.byKey(const Key('step_next_0')),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.byKey(const Key('step_next_0')));
    await tester.pumpAndSettle();
  }
}

void main() {
  group('SignageCatalog.nlbSubtypeHeldByOthers', () {
    test('null when the board is the only NLB or nothing else is NLB', () async {
      final c = await _vendor();
      final b = _nlbBoard(c, _single);
      _other(c, SignageCatalog.foamVinyl);
      final boards = c.shop(_shop)!.boards;
      expect(SignageCatalog.nlbSubtypeHeldByOthers(boards, b), isNull);
      expect(SignageCatalog.nlbSubtypeHeldByOthers(const [], b), isNull);
    });

    test('returns the subtype the other NLB boards use (never the own)', () async {
      final c = await _vendor();
      final a = _nlbBoard(c, _box);
      final b = _nlbBoard(c, _box);
      final foam = _other(c, SignageCatalog.foamVinyl);
      final boards = c.shop(_shop)!.boards;
      expect(SignageCatalog.nlbSubtypeHeldByOthers(boards, a), _box);
      expect(SignageCatalog.nlbSubtypeHeldByOthers(boards, b), _box);
      expect(SignageCatalog.nlbSubtypeHeldByOthers(boards, foam), _box);
    });

    test('older NLB boards without a subtype count by their sidedness', () async {
      final c = await _vendor();
      _nlbBoard(c, null, doubleSided: true);
      final foam = _other(c, SignageCatalog.foamVinyl);
      expect(
        SignageCatalog.nlbSubtypeHeldByOthers(c.shop(_shop)!.boards, foam),
        _box,
      );
      c.shop(_shop)!.boards.first.doubleSided = null;
      expect(
        SignageCatalog.nlbSubtypeHeldByOthers(c.shop(_shop)!.boards, foam),
        _single,
      );
    });
  });

  group('AppController.setNlbSubtype', () {
    test('the shop\'s only NLB board may switch subtype freely', () async {
      final c = await _vendor();
      final b = _nlbBoard(c, _single);
      _other(c, SignageCatalog.foamVinyl);
      expect(c.setNlbSubtype(_shop, b, _box), isNull);
      expect(b.nlbSubtype, _box);
      expect(b.doubleSided, isTrue);
      expect(c.setNlbSubtype(_shop, b, _single), isNull);
      expect(b.nlbSubtype, _single);
      expect(b.doubleSided, isFalse);
    });

    test('is refused when another NLB board holds the other subtype', () async {
      final c = await _vendor();
      final a = _nlbBoard(c, _single);
      final b = _nlbBoard(c, _single);
      expect(c.setNlbSubtype(_shop, b, _box), _single);
      expect(b.nlbSubtype, _single);
      expect(b.doubleSided, isFalse);
      expect(a.nlbSubtype, _single);
    });

    test('setting the held subtype again is fine', () async {
      final c = await _vendor();
      _nlbBoard(c, _box);
      final b = _nlbBoard(c, null);
      expect(c.setNlbSubtype(_shop, b, _box), isNull);
      expect(b.nlbSubtype, _box);
      expect(b.doubleSided, isTrue);
    });

    test('an unknown subtype is ignored', () async {
      final c = await _vendor();
      final b = _nlbBoard(c, _single);
      expect(c.setNlbSubtype(_shop, b, 'BOGUS'), isNull);
      expect(b.nlbSubtype, _single);
    });

    test('a legacy flange mapped to NLB joins the shop\'s NLB subtype', () async {
      final c = await _vendor();
      _nlbBoard(c, _box);
      final legacy = c.addBoard(_shop)..mediaCode = SignageCatalog.flange;
      c.mapLegacyMedia(_shop, legacy, SignageCatalog.nlb);
      expect(legacy.mediaCode, SignageCatalog.nlb);
      expect(legacy.nlbSubtype, _box);
      expect(legacy.doubleSided, isTrue);
      expect(
        {
          for (final x in c.shop(_shop)!.boards.where(
            (x) => x.mediaCode == SignageCatalog.nlb,
          ))
            SignageCatalog.nlbKeyOf(x),
        },
        {_box},
      );
    });

    test('the Add Media sheet and the editor path agree on the held subtype', () async {
      final c = await _vendor();
      _nlbBoard(c, _single);
      expect(existingMediaKeys(c.shop(_shop)!), contains(_single));
      final foam = _other(c, SignageCatalog.foamVinyl);
      expect(SignageCatalog.nlbSubtypeHeldByOthers(
        c.shop(_shop)!.boards,
        foam,
      ), _single);
    });
  });

  group('Board editor Media Type step', () {
    testWidgets('a new board tapped as NLB joins an NLB Single shop without asking', (
      tester,
    ) async {
      final c = await _vendor();
      _nlbBoard(c, _single);
      _nlbBoard(c, _single);
      final b = c.addBoard(_shop);
      await _openMediaStep(tester, c, b);

      tester.widget<InkWell>(find.byKey(const Key('media_NLB'))).onTap!();
      await tester.pumpAndSettle();

      // No frame-type sheet: the subtype is fixed by the shop.
      expect(find.byKey(const Key('nlb_type_title')), findsNothing);
      expect(b.mediaCode, SignageCatalog.nlb);
      expect(b.nlbSubtype, _single);
      expect(b.doubleSided, isFalse);
      expect(
        find.textContaining('NLB is already added as NLB Single Side'),
        findsOneWidget,
      );
      // The shop still holds exactly one NLB subtype.
      expect(
        {
          for (final x in c.shop(_shop)!.boards.where(
            (x) => x.mediaCode == SignageCatalog.nlb,
          ))
            SignageCatalog.nlbKeyOf(x),
        },
        {_single},
      );
    });

    testWidgets('a Foam Vinyl board turned into NLB takes the shop\'s Double Side', (
      tester,
    ) async {
      final c = await _vendor();
      _nlbBoard(c, _box);
      final foam = _other(c, SignageCatalog.foamVinyl);
      await _openMediaStep(tester, c, foam);

      tester.widget<InkWell>(find.byKey(const Key('media_NLB'))).onTap!();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('nlb_type_title')), findsNothing);
      expect(foam.mediaCode, SignageCatalog.nlb);
      expect(foam.nlbSubtype, _box);
      expect(foam.doubleSided, isTrue);
      expect(
        find.textContaining('NLB is already added as NLB Double Side'),
        findsOneWidget,
      );
    });

    testWidgets('re-tapping NLB on a board that is NLB keeps the shop\'s subtype', (
      tester,
    ) async {
      final c = await _vendor();
      _nlbBoard(c, _single);
      final b = _nlbBoard(c, _single);
      await _openMediaStep(tester, c, b);

      tester.widget<InkWell>(find.byKey(const Key('media_NLB'))).onTap!();
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('nlb_type_title')), findsNothing);
      expect(b.nlbSubtype, _single);
      expect(b.doubleSided, isFalse);
    });

    testWidgets('a legacy NLB board with the other subtype is aligned, not duplicated', (
      tester,
    ) async {
      final c = await _vendor();
      _nlbBoard(c, _single);
      final b = _nlbBoard(c, _box);
      await _openMediaStep(tester, c, b);

      tester.widget<InkWell>(find.byKey(const Key('media_NLB'))).onTap!();
      await tester.pumpAndSettle();

      expect(b.nlbSubtype, _single);
      expect(b.doubleSided, isFalse);
    });

    testWidgets('the shop\'s only NLB board still gets the frame-type sheet', (
      tester,
    ) async {
      final c = await _vendor();
      _other(c, SignageCatalog.foamVinyl);
      final b = _nlbBoard(c, _single);
      await _openMediaStep(tester, c, b);

      tester.widget<InkWell>(find.byKey(const Key('media_NLB'))).onTap!();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('nlb_type_title')), findsOneWidget);

      await tester.tap(find.byKey(const Key('nlb_type_box')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('nlb_type_continue')));
      await tester.pumpAndSettle();
      expect(b.nlbSubtype, _box);
      expect(b.doubleSided, isTrue);
    });

    testWidgets('no NLB in the shop yet: a new board asks for the frame type', (
      tester,
    ) async {
      final c = await _vendor();
      _other(c, SignageCatalog.foamVinyl);
      final b = c.addBoard(_shop);
      await _openMediaStep(tester, c, b);

      tester.widget<InkWell>(find.byKey(const Key('media_NLB'))).onTap!();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('nlb_type_title')), findsOneWidget);

      await tester.tap(find.byKey(const Key('nlb_type_single')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('nlb_type_continue')));
      await tester.pumpAndSettle();
      expect(b.mediaCode, SignageCatalog.nlb);
      expect(b.nlbSubtype, _single);
    });
  });
}
