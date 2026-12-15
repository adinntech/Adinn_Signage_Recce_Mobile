import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_bill_models.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/shop_refusal_controller.dart';
import 'package:signage_recce/features/live_recce/presentation/live_widgets.dart';
import 'package:signage_recce/features/live_recce/presentation/shop_contact_section.dart';
import 'package:signage_recce/features/live_recce/presentation/shop_refusal_section.dart';
import 'package:signage_recce/l10n/app_localizations.dart';

const _reasons = [
  {'code': 'BOARD_NOT_NEEDED', 'label': 'Shop owner does not need the board'},
  {'code': 'INSTALLATION_NOT_ALLOWED', 'label': 'Shop owner does not allow the board installation'},
  {'code': 'LANDLORD_NOT_ALLOWED', 'label': 'Building owner / landlord does not allow the board'},
  {'code': 'OTHER', 'label': 'Other'},
];

Map<String, dynamic> _block({String? status, bool canRefuse = true, String? blocked, String? rejection, String? revertReason}) => {
      'status': status,
      'active': status == 'PENDING_REVIEW' || status == 'APPROVED',
      'canRefuse': canRefuse,
      'blockedReason': blocked,
      'current': status == null
          ? null
          : {'id': 'r1', 'status': status, 'reasonCode': 'BOARD_NOT_NEEDED', 'reasonLabel': 'Shop owner does not need the board', 'remarks': '', 'submittedAt': '2026-12-12T05:00:00.000Z', 'rejectionReason': rejection},
      'reopened': status == 'REVERTED' ? {'at': '2026-12-12T06:00:00.000Z', 'reason': revertReason, 'role': 'OPERATIONS'} : null,
      'reasons': _reasons,
    };

class _Api extends RecceApi {
  _Api() : super(Dio());

  Map<String, dynamic> view = {'refusal': _block(), 'history': <Object>[]};
  Object? submitError;
  final sent = <Map<String, Object?>>[];

  @override
  Future<ShopRefusalView> shopRefusal(String siteId) async => ShopRefusalView.fromJson(view);

  @override
  Future<ShopRefusalView> submitRefusal(
    String siteId, {
    required String idempotencyKey,
    required String reasonCode,
    String remarks = '',
    required String photoPath,
    required double lat,
    required double lng,
    required double accuracy,
    required DateTime gpsAt,
    required DateTime capturedAt,
    List<LocalBillFile> voice = const [],
    void Function(double)? onProgress,
  }) async {
    sent.add({'key': idempotencyKey, 'reason': reasonCode, 'remarks': remarks, 'lat': lat, 'lng': lng, 'gpsAt': gpsAt, 'capturedAt': capturedAt, 'voice': voice.length, 'photo': photoPath});
    if (submitError != null) throw submitError!;
    view = {'refusal': _block(status: 'PENDING_REVIEW', canRefuse: false, blocked: 'REFUSAL_ACTIVE'), 'history': <Object>[]};
    return ShopRefusalView.fromJson(view);
  }
}

final _photo = RefusalPhoto(path: 'shot.jpg', lat: 9.92, lng: 78.12, accuracy: 12, capturedAt: DateTime.utc(2026, 12, 12, 5), gpsAt: DateTime.utc(2026, 12, 12, 4, 59, 50));

Widget _wrap(Widget home) => MaterialApp(
      theme: AppTheme.light(),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: home,
    );

void main() {
  group('models', () {
    test('refusal block, list row and reopened contact parse; an older server sends none', () {
      final d = ShopDetail.fromJson({
        'siteId': 's1',
        'siteCode': 'SC-01',
        'project': {'id': 'p1', 'code': 'P-01', 'name': 'X', 'closed': false},
        'status': 'NOT_STARTED',
        'refusal': _block(status: 'APPROVED', canRefuse: false, blocked: 'REFUSAL_ACTIVE'),
      });
      expect(d.refusalActive, isTrue);
      expect(d.canRefuse, isFalse);
      expect(d.refusal!.reasons.map((r) => r.code), ['BOARD_NOT_NEEDED', 'INSTALLATION_NOT_ALLOWED', 'LANDLORD_NOT_ALLOWED', 'OTHER']);
      final old = ShopDetail.fromJson({'siteId': 's1', 'siteCode': 'SC', 'project': {'id': 'p1', 'code': 'P', 'name': 'X'}, 'status': 'NOT_STARTED'});
      expect(old.refusal, isNull);
      expect(old.canRefuse, isFalse);

      final row = ShopSummary.fromJson({'siteId': 's1', 'siteCode': 'SC', 'status': 'NOT_STARTED', 'refusal': {'id': 'r1', 'status': 'PENDING_REVIEW', 'reasonLabel': 'x'}});
      expect(row.refusal!.active, isTrue);
      expect(ShopSummary.fromJson({'siteId': 's1', 'siteCode': 'SC', 'status': 'NOT_STARTED'}).refusal, isNull);

      final reverted = ShopRefusalState.fromJson(_block(status: 'REVERTED', revertReason: 'Owner agreed later'))!;
      expect(reverted.active, isFalse);
      expect(reverted.reverted, isTrue);
      expect(reverted.reopenReason, 'Owner agreed later');

      final contact = ShopContactState.fromJson({'status': 'CONTACT_PENDING', 'required': true, 'locked': true, 'reopened': true, 'reopenReason': 'Owner agreed later', 'reopenedAt': '2026-12-12T06:00:00.000Z'})!;
      expect(contact.reopened, isTrue);
      expect(contact.locked, isTrue);
      expect(contact.reopenReason, 'Owner agreed later');
    });
  });

  group('controller', () {
    test('needs a camera photo and a reason; Other needs remarks or a voice note', () async {
      final c = ShopRefusalController(_Api(), 's1');
      await c.load();
      expect(c.validate(), 'Take the shop photo with the camera');
      c.setPhoto(_photo);
      expect(c.validate(), 'Choose the reason');
      c.setReason('OTHER');
      expect(c.validate(), contains('Other'));
      c.setRemarks('Owner moving out');
      expect(c.validate(), isNull);
      c.setRemarks('');
      c.addVoice(const LocalBillFile(path: 'v.m4a', name: 'v.m4a'));
      expect(c.validate(), isNull);
      c.setReason('NOT_A_REASON');
      expect(c.validate(), 'This reason is no longer available. Choose another reason');
    });

    test('sends the photo own GPS and times; a failed send keeps the proof and the same request key', () async {
      final api = _Api()..submitError = const ApiException(code: 'NETWORK_ERROR', message: 'No connection');
      var n = 0;
      final c = ShopRefusalController(api, 's1', newKey: () => 'key-${++n}');
      await c.load();
      c
        ..setPhoto(_photo)
        ..setReason('BOARD_NOT_NEEDED');
      expect(await c.submit(), isFalse);
      expect(c.photo, isNotNull);
      expect(c.submitError, isNotNull);
      api.submitError = null;
      expect(await c.submit(), isTrue);
      expect(api.sent.map((s) => s['key']), ['key-1', 'key-1']);
      expect(api.sent.last['lat'], 9.92);
      expect(api.sent.last['gpsAt'], DateTime.utc(2026, 12, 12, 4, 59, 50));
      expect(api.sent.last['capturedAt'], DateTime.utc(2026, 12, 12, 5));
      expect(c.photo, isNull);
      expect(c.refusal!.pending, isTrue);
      expect(c.refusal!.canRefuse, isFalse);
    });

    test('a changed proof gets a new key; a 409 reloads the server state', () async {
      final api = _Api()..submitError = const ApiException(code: 'REFUSAL_ALREADY_ACTIVE', message: 'Already', statusCode: 409);
      var n = 0;
      final c = ShopRefusalController(api, 's1', newKey: () => 'key-${++n}');
      await c.load();
      c
        ..setPhoto(_photo)
        ..setReason('BOARD_NOT_NEEDED');
      await c.submit();
      api.view = {'refusal': _block(status: 'PENDING_REVIEW', canRefuse: false, blocked: 'REFUSAL_ACTIVE'), 'history': <Object>[]};
      c.setReason('LANDLORD_NOT_ALLOWED');
      await c.submit();
      expect(api.sent.map((s) => s['key']), ['key-1', 'key-2']);
      await Future<void>.delayed(Duration.zero);
      expect(c.refusal!.pending, isTrue);
    });
  });

  group('widgets', () {
    testWidgets('form: submit disabled until photo + reason; no gallery action exists', (t) async {
      t.view.physicalSize = const Size(1080, 3200);
      t.view.devicePixelRatio = 2;
      addTearDown(t.view.reset);
      final c = ShopRefusalController(_Api(), 's1');
      await c.load();
      final detail = ShopDetail.fromJson({'siteId': 's1', 'siteCode': 'SC-01', 'shopName': 'Iruvar', 'project': {'id': 'p1', 'code': 'P-01', 'name': 'X'}, 'status': 'NOT_STARTED', 'refusal': _block()});
      await t.pumpWidget(_wrap(ShopRefusalScreen(detail: detail, controller: c)));
      await t.pump();
      FilledButton submit() => t.widget<FilledButton>(find.byKey(const ValueKey('refusal-submit')));
      expect(submit().onPressed, isNull);
      expect(find.byKey(const ValueKey('refusal-camera')), findsOneWidget);
      expect(find.textContaining('Gallery'), findsNothing);
      c
        ..setPhoto(_photo)
        ..setReason('BOARD_NOT_NEEDED');
      await t.pump();
      expect(submit().onPressed, isNotNull);
    });

    testWidgets('status card: pending, rejected with reason, reverted with revert reason', (t) async {
      await t.pumpWidget(_wrap(Scaffold(
        body: ListView(children: [
          RefusalStatusCard(state: ShopRefusalState.fromJson(_block(status: 'PENDING_REVIEW'))),
          RefusalStatusCard(state: ShopRefusalState.fromJson(_block(status: 'REJECTED', rejection: 'Photo is of another shop'))),
          RefusalStatusCard(state: ShopRefusalState.fromJson(_block(status: 'REVERTED', revertReason: 'Owner agreed later'))),
          RefusalStatusCard(state: ShopRefusalState.fromJson(_block())),
        ]),
      )));
      expect(find.text('Refusal Pending Review'), findsOneWidget);
      expect(find.text('Reviewer reason: Photo is of another shop'), findsOneWidget);
      expect(find.text('Reopened for Recce'), findsOneWidget);
      expect(find.text('Revert reason: Owner agreed later'), findsOneWidget);
      expect(find.byKey(const ValueKey('refusal-status')), findsNWidgets(3)); // never refused: nothing
    });

    testWidgets('reopened contact banner and shop card lines', (t) async {
      final reopened = ShopContactState.fromJson({'status': 'CONTACT_PENDING', 'required': true, 'locked': true, 'reopened': true, 'reopenReason': 'Owner agreed later'});
      final pending = ShopSummary.fromJson({'siteId': 's1', 'siteCode': 'SC-1', 'shopName': 'Shop 1', 'status': 'NOT_STARTED', 'refusal': {'id': 'r1', 'status': 'PENDING_REVIEW', 'reasonLabel': 'x'}});
      final back = ShopSummary.fromJson({
        'siteId': 's2',
        'siteCode': 'SC-2',
        'shopName': 'Shop 2',
        'status': 'NOT_STARTED',
        'contact': {'status': 'CONTACT_PENDING', 'required': true, 'locked': true, 'reopened': true},
        'refusal': {'id': 'r2', 'status': 'REVERTED', 'reasonLabel': 'x'},
      });
      await t.pumpWidget(_wrap(Scaffold(
        body: ListView(children: [
          ContactStatusBanner(state: reopened),
          ShopCard(shop: pending, onTap: () {}),
          ShopCard(shop: back, onTap: () {}),
        ]),
      )));
      expect(find.text('Reopened — Contact Verification Required'), findsWidgets);
      expect(find.textContaining('Revert reason: Owner agreed later'), findsOneWidget);
      expect(find.text('Refusal Pending Review'), findsOneWidget);
      expect(find.byKey(const ValueKey('shop-refusal-s2')), findsNothing);
    });

    ShopSummary row(String id, String status, String? refusal) => ShopSummary.fromJson({
          'siteId': id,
          'siteCode': 'SC-$id',
          'shopName': 'Shop $id',
          'status': status,
          if (refusal != null) 'refusal': {'id': 'r-$id', 'status': refusal, 'reasonLabel': 'x'},
        });

    test('approved refusal = Shop Refused; pending / rejected / reverted keep the recce status', () {
      final approved = row('a', 'IN_PROGRESS', 'APPROVED');
      final pending = row('p', 'IN_PROGRESS', 'PENDING_REVIEW');
      final rejected = row('r', 'IN_PROGRESS', 'REJECTED');
      final reverted = row('v', 'NOT_STARTED', 'REVERTED');
      expect(approved.displayStatus, 'SHOP_REFUSED');
      expect(statusLabel(approved.displayStatus), 'Shop Refused');
      expect([pending, rejected].map((s) => s.displayStatus), ['IN_PROGRESS', 'IN_PROGRESS']);
      expect(reverted.displayStatus, 'NOT_STARTED');
      final all = [approved, pending, rejected, reverted];
      expect(all.where(ShopFilter.inProgress.matchesShop).map((s) => s.siteId), ['p', 'r']);
      expect(all.where(ShopFilter.notStarted.matchesShop).map((s) => s.siteId), ['v']);
      expect(all.where(ShopFilter.refused.matchesShop).map((s) => s.siteId), ['a']);
      expect(all.where(ShopFilter.all.matchesShop).length, 4);
    });

    testWidgets('shop card: approved refusal shows only Shop Refused (no In progress, no duplicate line)', (t) async {
      await t.pumpWidget(_wrap(Scaffold(body: ListView(children: [ShopCard(shop: row('a', 'IN_PROGRESS', 'APPROVED'), onTap: () {})]))));
      expect(find.text('Shop Refused'), findsOneWidget);
      expect(find.text('In progress'), findsNothing);
      expect(find.text('Refusal Approved'), findsNothing);
    });
  });
}
