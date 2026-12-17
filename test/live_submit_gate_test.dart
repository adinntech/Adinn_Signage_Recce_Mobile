import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/mock/mock_seed.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/shop/shop_detail_screen.dart';
import 'package:signage_recce/l10n/app_localizations.dart';
import 'package:signage_recce/state/app_controller.dart';
import 'helpers.dart';
import 'support/evidence_fixture.dart';

/// Reported 2026-12-09: REVIEW & SUBMIT was enabled as soon as the shop was open (call questions answered), before any board was done.
/// It is now enabled only when the shop has boards and every board passes the existing board validation.
const _shopId = 's_lakshmi';

Future<AppController> _vendor() async {
  final c = AppController(store: MemoryLocalStore());
  await c.init();
  c.loginWithPin(DemoAccounts.vendorPin);
  c.shop(_shopId)!.boards.clear();
  return c;
}

Future<void> _show(WidgetTester t, AppController c) async {
  t.view.physicalSize = const Size(1080, 3200);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(ChangeNotifierProvider<AppController>.value(
    value: c,
    child: MaterialApp(
      theme: AppTheme.light(),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: const ShopDetailScreen(shopId: _shopId),
    ),
  ));
  await t.pumpAndSettle();
}

bool _enabled(WidgetTester t) {
  final b = find.byKey(const Key('open_submit'));
  expect(b, findsOneWidget);
  return t.widget<ElevatedButton>(b).onPressed != null;
}

void _complete(AppController c, Board b) {
  b
    ..width = 6
    ..height = 3
    ..installationCode = SignageCatalog.wallMount;
  for (final u in b.units) {
    u.installationCode = null;
  }
  completeAnswers(b);
  addValidEvidence(c, _shopId, b);
}

void main() {
  testWidgets('no board yet: hidden; an incomplete board: disabled; every board complete: enabled', (t) async {
    final c = await _vendor();
    await _show(t, c);
    // Zero active media types: Review & Submit is not offered at all (the live shop shows Shop Refused instead).
    expect(find.byKey(const Key('open_submit')), findsNothing);

    final b1 = c.addBoard(_shopId)..mediaCode = SignageCatalog.gsb;
    c.touchBoard(_shopId, b1);
    await t.pumpAndSettle();
    expect(_enabled(t), isFalse); // partial board details

    _complete(c, b1);
    c.touchBoard(_shopId, b1);
    await t.pumpAndSettle();
    expect(_enabled(t), isTrue);

    // a second board that is not done yet keeps it disabled (multi-board rule), completing it enables it again
    final b2 = c.addBoard(_shopId)..mediaCode = SignageCatalog.gsb;
    c.touchBoard(_shopId, b2);
    await t.pumpAndSettle();
    expect(_enabled(t), isFalse);
    _complete(c, b2);
    c.touchBoard(_shopId, b2);
    await t.pumpAndSettle();
    expect(_enabled(t), isTrue);

    // a completed board that becomes incomplete again disables it again
    b1.installationCode = null;
    c.touchBoard(_shopId, b1);
    await t.pumpAndSettle();
    expect(_enabled(t), isFalse);
  });

  test('a fully approved shop reads Completed; other statuses keep their wording', () {
    expect(statusLabel('APPROVED'), 'Completed');
    expect(statusLabel('UNDER_REVIEW'), 'Under review');
    expect(statusLabel('REWORK_REQUIRED'), 'Rework required');
    expect(statusLabel('SUBMITTED'), 'Submitted');
  });
}
