import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/mock/mock_seed.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/report/recce_pdf_card.dart';
import 'package:signage_recce/features/report/report_service.dart';
import 'package:signage_recce/features/report/shop_level_issues.dart';
import 'package:signage_recce/state/app_controller.dart';
import 'package:signage_recce/state/live_link.dart';

import 'helpers.dart';
import 'support/evidence_fixture.dart';

/// The combined Recce PDF and the Submit screen use ONE shop-level rule. A shop read from the server (live) never needs the shop
/// contact number (the server does not ask for it, the field app cannot save it) and needs a shop GPS only when no photo has a fix.
/// An offline (device only) shop keeps the old rule.

const _shop = 's_lakshmi';

class _Link implements LiveShopLink, LiveLinkPhotoRefresh {
  int refreshed = 0;
  @override
  void localChanged() {}
  @override
  List<String> photoAngles(String boardId) => const [];
  @override
  GeoFix? get shopMapLocation => null;
  @override
  Future<String?> saveDraft() async => null;
  @override
  Future<LiveSubmitResult> submit(String remarks) async => const LiveSubmitResult();
  @override
  Future<void> refreshPhotoLinks() async => refreshed++;
}

Future<(AppController, Shop)> _readyShop() async {
  final c = AppController(store: MemoryLocalStore());
  await c.init();
  c.loginWithPin(DemoAccounts.vendorPin);
  final s = c.shop(_shop)!..boards.clear();
  final b = c.addMediaGroups(_shop, [
    MediaGroupPlan(SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'GSB_SINGLE'), 1),
  ]).single
    ..width = 3
    ..height = 2
    ..installationCode = 'wall_mount';
  completeAnswers(b);
  addValidEvidence(c, _shop, b);
  s
    ..phone = ''
    ..address = 'Main road'
    ..geo = null;
  return (c, s);
}

/// The shop shown as a server shop (registered with a live link).
_Link _goLive(AppController c, Shop s) {
  final link = _Link();
  c.attachLiveShop(
    user: AppUser(id: 'lu', code: 'lu', pin: '0000', name: 'Vendor', role: UserRole.vendor, mobile: ''),
    project: c.project(s.projectId)!,
    task: c.task(s.taskId)!,
    shop: s,
    link: link,
  );
  return link;
}

Future<void> _pumpCard(WidgetTester t, AppController c) async {
  t.view.physicalSize = const Size(1080, 2400);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ChangeNotifierProvider<AppController>.value(
      value: c,
      child: MaterialApp(
        theme: AppTheme.light(),
        home: Scaffold(body: SingleChildScrollView(child: RecceReportCard(shopId: _shop))),
      ),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  test('the message text of an incomplete recce is unchanged', () {
    expect(kRecceIncompleteMessage, 'Complete all required recce details to download the report.');
  });

  test('offline shop: blank phone and GPS still block the combined PDF and Submit (old behaviour)', () async {
    final (c, s) = await _readyShop();
    expect(c.isLiveShop(s.id), isFalse);
    expect(recceComplete(c, s), isFalse);
    expect(shopLevelBlockers(s), contains('Shop contact number is missing'));
    expect(c.shopIssues(s), contains('Shop contact number is missing'));
  });

  test('live shop: blank phone + every board ready -> combined PDF allowed, Submit list agrees', () async {
    final (c, s) = await _readyShop();
    // a photo of the shop carries a fix (every live photo does at submit); the shop's own GPS field is empty
    s.boards.first.photos.first.geo = gpsAt(10.86, 78.68);
    _goLive(c, s);
    expect(c.isLiveShop(s.id), isTrue);
    expect(recceComplete(c, s), isTrue);
    expect(recceReportBlockers(c, s), isEmpty);
    expect(c.shopIssues(s), isEmpty, reason: 'the Submit screen and the PDF never disagree');
  });

  test('live shop: GPS is only missing when NO photo has a fix', () async {
    final (c, s) = await _readyShop();
    for (final p in s.boards.expand((b) => b.photos)) {
      p.geo = null;
    }
    _goLive(c, s);
    expect(recceReportBlockers(c, s), contains('Capture the shop GPS location'));
    expect(c.shopIssues(s), contains('Capture the shop GPS location'));
    s.boards.first.photos.first.geo = gpsAt(10.86, 78.68);
    expect(recceComplete(c, s), isTrue);
  });

  test('the shared helper: name and address stay required for a live shop', () {
    final s = Shop(id: 'x', projectId: 'p', taskId: 't', name: ' ', ownerName: '', phone: '', address: '', boards: [], createdAt: DateTime(2026));
    expect(shopLevelIssues(s, live: true), ['Shop name is missing', 'Shop address is missing', 'Capture the shop GPS location']);
    expect(shopLevelIssues(s), contains('Shop contact number is missing'));
  });

  test('refreshLivePhotoLinks reaches the live link, and is a no-op for an offline shop', () async {
    final (c, s) = await _readyShop();
    await c.refreshLivePhotoLinks(s.id); // offline: nothing to refresh, no error
    final link = _goLive(c, s);
    await c.refreshLivePhotoLinks(s.id);
    expect(link.refreshed, 1);
  });

  testWidgets('Recce Report card: a live shop with a blank phone offers the combined PDF', (t) async {
    final (c, s) = await _readyShop();
    s.boards.first.photos.first.geo = gpsAt(10.86, 78.68);
    _goLive(c, s);
    await _pumpCard(t, c);
    expect(find.textContaining('Vendor recce complete'), findsOneWidget);
  });

  testWidgets('Recce Report card: every board ready but the combined PDF blocked names the real reason', (t) async {
    final (c, _) = await _readyShop(); // offline: the blank phone blocks the combined PDF only
    await _pumpCard(t, c);
    final text = t.widget<Text>(find.byKey(const Key('recce_report_reason'))).data!;
    expect(text, contains('The combined PDF is blocked:'));
    expect(text, contains('Shop contact number is missing'));
  });
}
