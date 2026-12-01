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

/// NLB Single Side and Double Side may both be in one shop: an NLB board of
/// one side never fixes (or blocks) the side of another NLB board. Offline
/// (local) data only; no backend.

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
  group('AppController.setNlbSubtype', () {
    test('every NLB board switches subtype freely, other NLB boards are untouched', () async {
      final c = await _vendor();
      final a = _nlbBoard(c, _single);
      final b = _nlbBoard(c, _single);
      expect(c.setNlbSubtype(_shop, b, _box), isNull);
      expect(b.nlbSubtype, _box);
      expect(b.doubleSided, isTrue);
      expect(a.nlbSubtype, _single);
      expect(a.doubleSided, isFalse);
      expect(c.setNlbSubtype(_shop, b, _single), isNull);
      expect(b.nlbSubtype, _single);
      expect(b.doubleSided, isFalse);
    });

    test('an unknown subtype is ignored', () async {
      final c = await _vendor();
      final b = _nlbBoard(c, _single);
      expect(c.setNlbSubtype(_shop, b, 'BOGUS'), isNull);
      expect(b.nlbSubtype, _single);
    });

    test('the Add Media sheet only blocks the side that is already there', () async {
      final c = await _vendor();
      _nlbBoard(c, _single);
      final keys = existingMediaKeys(c.shop(_shop)!);
      expect(keys, contains(_single));
      final box = SignageCatalog.mediaOptions.firstWhere((o) => o.key == _box);
      expect(mediaOptionBlock(box, keys, const []), isNull);
    });
  });

  group('Board editor Media Type step', () {
    testWidgets('a new board tapped as NLB asks for the frame type even when the shop has NLB Single', (
      tester,
    ) async {
      final c = await _vendor();
      _nlbBoard(c, _single);
      _nlbBoard(c, _single);
      final b = c.addBoard(_shop);
      await _openMediaStep(tester, c, b);

      tester.widget<InkWell>(find.byKey(const Key('media_NLB'))).onTap!();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('nlb_type_title')), findsOneWidget);

      await tester.tap(find.byKey(const Key('nlb_type_box')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('nlb_type_continue')));
      await tester.pumpAndSettle();
      expect(b.mediaCode, SignageCatalog.nlb);
      expect(b.nlbSubtype, _box);
      expect(b.doubleSided, isTrue);
      // The other NLB boards keep their own side.
      expect(
        {
          for (final x in c.shop(_shop)!.boards.where(
            (x) => x.mediaCode == SignageCatalog.nlb,
          ))
            SignageCatalog.nlbKeyOf(x),
        },
        {_single, _box},
      );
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
