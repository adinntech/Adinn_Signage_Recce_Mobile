import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/mock/mock_seed.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/models/rework_flags.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/shop/add_media_sheet.dart';
import 'package:signage_recce/features/shop/rework_ui.dart';
import 'package:signage_recce/features/shop/shop_detail_screen.dart';
import 'package:signage_recce/l10n/l10n.dart';
import 'package:signage_recce/state/app_controller.dart';

/// Reviewer rework overlay: only the affected media group / photo is flagged, the shop card offers "View rework", the resolver
/// opens the exact photo's feedback, and nothing is resolved by looking. Local data + flags (the live bridge fills the same flags
/// from the server's persisted rework requests).

const _shop = 's_lakshmi';

MediaGroupPlan _p(String key, [int qty = 1]) =>
    MediaGroupPlan(SignageCatalog.mediaOptions.firstWhere((o) => o.key == key), qty);

SitePhoto _photo(String id, String label) => SitePhoto(
  id: id,
  path: '${SitePhoto.demoPrefix}$id',
  label: label,
  capturedAt: DateTime(2026, 12, 1),
  width: 1200,
  height: 900,
);

Future<(AppController, Board, Board)> _rig() async {
  final c = AppController(store: MemoryLocalStore());
  await c.init();
  c.loginWithPin(DemoAccounts.vendorPin);
  c.shop(_shop)!.boards.clear();
  final made = c.addMediaGroups(_shop, [_p('NLB_SINGLE_FRAME', 2), _p('FOAM_VINYL')]);
  final nlb = made.first;
  final foam = made.last;
  nlb.photos.addAll([_photo('ph_a', 'Front view'), _photo('ph_b', 'Front view')]); // same angle label twice
  foam.photos.add(_photo('ph_c', 'Close-up'));
  return (c, nlb, foam);
}

ReworkFlags _flagsFor(Board nlb, {bool two = false}) => ReworkFlags(
  shopOpen: true,
  photos: [
    ReworkPhotoFlag(
      photoIds: {'ph_b'}, // the SECOND "Front view": identity, not the label
      boardId: nlb.id,
      boardLabel: 'NLB-01',
      angle: 'Front view',
      comments: const [ReworkComment(text: 'Correct signage marking', role: 'Recce Operations')],
    ),
    if (two)
      ReworkPhotoFlag(
        photoIds: {'ph_a'},
        boardId: nlb.id,
        boardLabel: 'NLB-01',
        angle: 'Front view',
        comments: const [ReworkComment(text: 'Capture a clearer photograph', role: 'Client Servicing')],
      ),
  ],
);

Widget _host(AppController c, Widget child) => ChangeNotifierProvider<AppController>.value(
  value: c,
  child: MaterialApp(
    theme: AppTheme.light(),
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    home: child,
  ),
);

void _phone(WidgetTester t) {
  t.view.physicalSize = const Size(360 * 3, 2400 * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
}

void main() {
  test('flags: one photo flagged by id; media group, count and lookups stay exact', () async {
    final (_, nlb, foam) = await _rig();
    final f = _flagsFor(nlb);
    expect(f.photo('ph_b'), isNotNull);
    expect(f.photo('ph_a'), isNull, reason: 'same angle label, different photo');
    expect(f.boardFlagged(nlb.id), isTrue);
    expect(f.boardFlagged(foam.id), isFalse);
    expect(f.openForBoard(nlb.id), 1);
    expect(f.openCount, 1);
    const answered = ReworkFlags(shopOpen: true);
    expect(answered.isEmpty, isFalse);
    expect(ReworkFlags.empty.isEmpty, isTrue);
  });

  testWidgets('Shop Details: only the affected media card shows Rework required; the summary offers View rework', (tester) async {
    _phone(tester);
    final (c, nlb, foam) = await _rig();
    c.setReworkFlags(_shop, _flagsFor(nlb));
    await tester.pumpWidget(_host(c, const ShopDetailScreen(shopId: _shop)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rework_summary_card')), findsOneWidget);
    expect(find.byKey(Key('board_rework_${nlb.id}')), findsOneWidget);
    expect(find.byKey(Key('board_rework_${foam.id}')), findsNothing);
    expect(find.text('Rework required'), findsWidgets);
  });

  testWidgets('no flags: no rework UI anywhere on Shop Details', (tester) async {
    _phone(tester);
    final (c, nlb, foam) = await _rig();
    await tester.pumpWidget(_host(c, const ShopDetailScreen(shopId: _shop)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rework_summary_card')), findsNothing);
    expect(find.byKey(Key('board_rework_${nlb.id}')), findsNothing);
    expect(find.byKey(Key('board_rework_${foam.id}')), findsNothing);
  });

  testWidgets('View rework with ONE target opens the editor on that photo and shows the reviewer feedback', (tester) async {
    _phone(tester);
    final (c, nlb, _) = await _rig();
    c.setReworkFlags(_shop, _flagsFor(nlb));
    await tester.pumpWidget(_host(c, const ShopDetailScreen(shopId: _shop)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('rework_view')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rework_feedback_sheet')), findsOneWidget);
    expect(find.textContaining('Correct signage marking'), findsWidgets);
    expect(find.textContaining('Recce Operations'), findsWidgets);
    // Reading the feedback resolved nothing.
    expect(c.reworkFlagsOf(_shop).openCount, 1);
  });

  testWidgets('View rework with SEVERAL targets lists them with the reviewer comments and the chosen one opens', (tester) async {
    _phone(tester);
    final (c, nlb, _) = await _rig();
    c.setReworkFlags(_shop, _flagsFor(nlb, two: true));
    await tester.pumpWidget(_host(c, const ShopDetailScreen(shopId: _shop)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('rework_view')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rework_picker')), findsOneWidget);
    expect(find.textContaining('Correct signage marking'), findsOneWidget);
    expect(find.textContaining('Capture a clearer photograph'), findsOneWidget);
    await tester.tap(find.byKey(const Key('rework_pick_ph_a')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rework_feedback_sheet')), findsOneWidget);
    expect(find.textContaining('Capture a clearer photograph'), findsWidgets);
    expect(find.textContaining('Correct signage marking'), findsNothing, reason: 'the other photo\'s comment is not mixed in');
  });

  testWidgets('a flagged photo that is gone shows the reviewer feedback and the reason, never another photo', (tester) async {
    _phone(tester);
    final (c, nlb, _) = await _rig();
    nlb.photos.removeWhere((p) => p.id == 'ph_b');
    c.setReworkFlags(_shop, _flagsFor(nlb));
    await tester.pumpWidget(_host(c, const ShopDetailScreen(shopId: _shop)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('rework_view')));
    await tester.pumpAndSettle();
    expect(find.textContaining('no longer on the shop'), findsOneWidget);
    expect(find.textContaining('Correct signage marking'), findsOneWidget);
  });
}
