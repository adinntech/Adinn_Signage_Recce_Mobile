import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_bill_models.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/shop_contact_controller.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/features/live_recce/presentation/live_widgets.dart';
import 'package:signage_recce/features/live_recce/presentation/shop_contact_section.dart';
import 'package:signage_recce/l10n/app_localizations.dart';

Map<String, dynamic> _contact(String status, {bool required = true, int attempts = 0, String? reason}) => {
      'status': status,
      'required': required,
      'locked': required && status != 'CONTACT_CONFIRMED',
      'canRetry': required && status == 'ON_HOLD',
      'attemptCount': attempts,
      'lastAttemptAt': attempts > 0 ? '2026-12-08T04:00:00.000Z' : null,
      'heldAt': status == 'ON_HOLD' ? '2026-12-08T04:00:00.000Z' : null,
      'latestHoldReason': reason == null ? null : {'code': reason, 'label': 'Shop owner did not attend the call'},
      'confirmedAt': null,
    };

Map<String, dynamic> _attempt(int n, {bool attended = false, String prev = 'CONTACT_PENDING', String next = 'ON_HOLD', bool voice = false}) => {
      'id': 'a$n',
      'attemptNo': n,
      'attended': attended,
      'reasonCode': attended ? null : 'NO_ANSWER',
      'reasonLabel': attended ? null : 'Shop owner did not attend the call',
      'remarks': attended ? '' : 'Rang twice',
      'voice': voice ? [{'id': 'v$n', 'name': 'note.m4a', 'size': 10, 'mimeType': 'audio/mp4'}] : <Object>[],
      'previousStatus': prev,
      'newStatus': next,
      'userType': 'IN_HOUSE',
      'by': 'Ravi',
      'createdAt': '2026-12-08T04:00:00.000Z',
    };

Map<String, dynamic> _view(Map<String, dynamic> contact, [List<Map<String, dynamic>> history = const []]) => {
      'contact': contact,
      'reasons': [
        {'code': 'NO_ANSWER', 'label': 'Shop owner did not attend the call'},
        {'code': 'OTHER', 'label': 'Other'},
      ],
      'history': history,
    };

Map<String, dynamic> _detail(Map<String, dynamic>? contact) => {
      'siteId': 's1',
      'siteCode': 'SC-01',
      'shopName': 'Iruvar Paintings',
      'contactPerson': 'Kumar',
      'mobile': '9876543210',
      'address': 'Main Road, Madurai',
      'project': {'id': 'p1', 'code': 'P-01', 'name': 'Diwali boards', 'closed': false},
      'status': 'NOT_STARTED',
      'editable': true,
      'installation': null,
      'contact': ?contact,
    };

class _Api extends RecceApi {
  _Api() : super(Dio());

  Map<String, dynamic> view = _view(_contact('CONTACT_PENDING'));
  Map<String, dynamic> detailJson = _detail(_contact('CONTACT_PENDING'));
  Object? submitError;
  final sent = <Map<String, Object?>>[];
  int starts = 0;
  int loads = 0;

  @override
  Future<ShopContactView> shopContact(String siteId) async {
    loads++;
    return ShopContactView.fromJson(view);
  }

  @override
  Future<ShopContactView> submitContactAttempt(
    String siteId, {
    required String idempotencyKey,
    required bool attended,
    required int expectedAttemptCount,
    String? reasonCode,
    String remarks = '',
    List<LocalBillFile> voice = const [],
    String? callSessionId,
    void Function(double)? onProgress,
  }) async {
    sent.add({'key': idempotencyKey, 'attended': attended, 'expected': expectedAttemptCount, 'reason': reasonCode, 'remarks': remarks, 'voice': voice.length});
    if (submitError != null) throw submitError!;
    final n = expectedAttemptCount + 1;
    final history = [...(view['history'] as List).cast<Map<String, dynamic>>(), _attempt(n, attended: attended, prev: (view['contact'] as Map)['status'] as String, next: attended ? 'CONTACT_CONFIRMED' : 'ON_HOLD')];
    view = _view(_contact(attended ? 'CONTACT_CONFIRMED' : 'ON_HOLD', attempts: n, reason: attended ? null : reasonCode), history);
    return ShopContactView.fromJson(view);
  }

  @override
  Future<ShopDetail> detail(String siteId) async => ShopDetail.fromJson(detailJson);

  @override
  Future<void> start(String siteId) async => starts++;
}

Widget _wrap(Widget home, {Locale? locale}) => MaterialApp(
      theme: AppTheme.light(),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: home,
    );

ChoiceChip _chip(WidgetTester t, String key) => t.widget<ChoiceChip>(find.byKey(ValueKey(key)));

void main() {
  group('models', () {
    test('contact block parses; an older server (no block) never locks a shop', () {
      final d = ShopDetail.fromJson(_detail(_contact('ON_HOLD', attempts: 2, reason: 'NO_ANSWER')));
      expect(d.contactLocked, isTrue);
      expect(d.contact!.onHold, isTrue);
      expect(d.contact!.attemptCount, 2);
      expect(d.contact!.holdReasonCode, 'NO_ANSWER');
      expect(d.contact!.heldAt, isNotNull);
      expect(ShopDetail.fromJson(_detail(null)).contactLocked, isFalse);
      expect(ShopDetail.fromJson(_detail(_contact('CONTACT_CONFIRMED'))).contactLocked, isFalse);
      // A started shop: not required, never locked, whatever the status says.
      expect(ShopDetail.fromJson(_detail(_contact('CONTACT_PENDING', required: false))).contactLocked, isFalse);
      final row = ShopSummary.fromJson({'siteId': 's1', 'siteCode': 'SC', 'status': 'NOT_STARTED', 'contact': _contact('ON_HOLD', attempts: 1, reason: 'NO_ANSWER')});
      expect(row.onHold, isTrue);
      expect(ShopSummary.fromJson({'siteId': 's1', 'siteCode': 'SC', 'status': 'NOT_STARTED'}).contact, isNull);
      final v = ShopContactView.fromJson(_view(_contact('ON_HOLD'), [_attempt(2, prev: 'ON_HOLD'), _attempt(1)]));
      expect(v.history.map((a) => a.attemptNo), [1, 2]);
      expect(ShopContactView.fromJson({'contact': null}).reasons, defaultHoldReasons);
    });
  });

  group('shop detail controller', () {
    test('a locked shop is never started and nothing is editable', () async {
      final api = _Api();
      final c = ShopDetailController(api, UploadQueue(api, autoRetry: false), 's1');
      await c.load();
      expect(api.starts, 0);
      expect(c.canEdit, isFalse);
      api.detailJson = _detail(_contact('CONTACT_CONFIRMED', attempts: 1));
      await c.load();
      expect(api.starts, 1, reason: 'after the confirmation the shop starts as before');
      expect(c.canEdit, isTrue);
      c.dispose();
    });
  });

  group('contact controller', () {
    test('retired reasons are never offered (older server list too); a draft holding one is refused with a message', () async {
      final api = _Api();
      final c = ShopContactController(api, 's1');
      c.view = ShopContactView.fromJson({
        ..._view(_contact('CONTACT_PENDING')),
        'reasons': [
          {'code': 'NO_ANSWER', 'label': 'Shop owner did not attend the call'},
          {'code': 'BOARD_NOT_NEEDED', 'label': 'Shop owner does not need the board'},
          {'code': 'LATER_VISIT', 'label': 'Shop owner requested a later visit'},
          {'code': 'OTHER', 'label': 'Other'},
        ],
      });
      expect(c.reasons.map((r) => r.code), ['NO_ANSWER', 'OTHER']);
      expect(defaultHoldReasons.map((r) => r.code), ['NO_ANSWER', 'OWNER_NOT_AVAILABLE', 'SHOP_CLOSED', 'UNREACHABLE', 'WRONG_NUMBER', 'OTHER']);
      c.setAttended(false);
      c.setReason('LATER_VISIT');
      expect(c.activeReasonCode, isNull);
      expect(c.validate(), 'This reason is no longer available. Choose another reason');
      c.setReason('NO_ANSWER');
      expect(c.validate(), isNull);
    });

    test('answer rules: Yes/No first, reason for No, text or voice for Other', () async {
      final api = _Api();
      final c = ShopContactController(api, 's1');
      await c.load();
      expect(c.showQuestion, isTrue);
      expect(c.attended, isNull, reason: 'nothing preselected');
      expect(c.validate(), 'Choose Yes or No');
      c.setAttended(false);
      expect(c.validate(), 'Choose the reason');
      c.setReason('OTHER');
      expect(c.validate(), contains('Other'));
      c.addVoice(const LocalBillFile(path: '/tmp/v.m4a', name: 'v.m4a'));
      expect(c.validate(), isNull);
      c.removeVoice(c.voice.first);
      c.setRemarks('Owner travelling');
      expect(c.validate(), isNull);
      expect(await c.submit(), isTrue);
      expect(api.sent.single, containsPair('reason', 'OTHER'));
      expect(c.contact!.onHold, isTrue);
      expect(c.showQuestion, isFalse, reason: 'a held shop asks again only after Retry');
      c.openRetry();
      expect(c.showQuestion, isTrue);
      expect(c.attended, isNull);
      c.dispose();
    });

    test('a failed send keeps the answer and reuses the same request key; success clears it', () async {
      final api = _Api()..submitError = const ApiException(code: 'NETWORK_ERROR', message: 'No connection');
      var n = 0;
      final c = ShopContactController(api, 's1', newKey: () => 'key-${++n}');
      await c.load();
      c
        ..setAttended(false)
        ..setReason('NO_ANSWER')
        ..setRemarks('Rang twice')
        ..addVoice(const LocalBillFile(path: '/tmp/v.m4a', name: 'v.m4a'));
      expect(await c.submit(), isFalse);
      expect(await c.submit(), isFalse);
      expect(api.sent.map((s) => s['key']), ['key-1', 'key-1']);
      expect(c.reasonCode, 'NO_ANSWER');
      expect(c.remarks, 'Rang twice');
      expect(c.voice, hasLength(1));
      expect(c.contact!.status, ContactStatus.pending, reason: 'nothing changes on the phone before the server answers');
      api.submitError = null;
      expect(await c.submit(), isTrue);
      expect(api.sent.last['key'], 'key-1');
      expect(api.sent.last['voice'], 1);
      expect(c.voice, isEmpty);
      expect(c.attended, isNull);
      // A different answer later gets a new key.
      c.openRetry();
      c.setAttended(true);
      expect(await c.submit(), isTrue);
      expect(api.sent.last, containsPair('key', 'key-2'));
      expect(api.sent.last, containsPair('expected', 1));
      expect(api.sent.last['reason'], isNull);
      expect(c.contact!.confirmed, isTrue);
      c.dispose();
    });

    test('a conflict (stale screen) reloads the server state and keeps the typed answer', () async {
      final api = _Api()..submitError = const ApiException(code: 'STALE_CONTACT_STATE', message: 'Reload', statusCode: 409);
      final c = ShopContactController(api, 's1');
      await c.load();
      c
        ..setAttended(false)
        ..setReason('NO_ANSWER');
      expect(await c.submit(), isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(api.loads, 2);
      expect(c.reasonCode, 'NO_ANSWER');
      c.dispose();
    });
  });

  group('screens', () {
    testWidgets('gate: nothing preselected; No shows reason, remarks and voice; Submit & Hold puts the shop on hold; Retry asks again', (t) async {
      t.view.physicalSize = const Size(1080, 2600);
      t.view.devicePixelRatio = 2.5;
      addTearDown(t.view.reset);
      final api = _Api();
      final c = ShopContactController(api, 's1');
      await c.load();
      var confirmed = 0;
      var held = 0;
      await t.pumpWidget(_wrap(ShopContactGateScreen(detail: ShopDetail.fromJson(api.detailJson), contact: c, onConfirmed: () async => confirmed++, onHeld: () => held++)));
      await t.pumpAndSettle();
      expect(find.text('Contact verification required'), findsOneWidget);
      expect(find.byKey(const ValueKey('contact-call')), findsOneWidget);
      expect(_chip(t, 'contact-yes').selected, isFalse);
      expect(_chip(t, 'contact-no').selected, isFalse);
      expect(t.widget<ButtonStyleButton>(find.byKey(const ValueKey('contact-submit'))).onPressed, isNull);
      expect(find.byKey(const ValueKey('contact-reason')), findsNothing);
      // No recce panel at all on this screen.
      expect(find.byKey(const Key('add_board')), findsNothing);

      await t.tap(find.byKey(const ValueKey('contact-no')));
      await t.pump();
      expect(find.byKey(const ValueKey('contact-reason')), findsOneWidget);
      expect(find.byKey(const ValueKey('contact-remarks')), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-record')), findsOneWidget);
      expect(find.text('Submit & Hold Shop'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('contact-reason')));
      await t.pumpAndSettle();
      await t.tap(find.text('Shop owner did not attend the call').last);
      await t.pumpAndSettle();
      await t.enterText(find.byKey(const ValueKey('contact-remarks')), 'Rang twice');
      await t.tap(find.byKey(const ValueKey('contact-submit')));
      await t.pumpAndSettle();
      expect(api.sent.single, containsPair('attended', false));
      expect(held, 1);
      expect(confirmed, 0);
      expect(find.text('On Hold'), findsOneWidget);
      expect(find.byKey(const ValueKey('contact-retry')), findsOneWidget);
      expect(find.byKey(const ValueKey('contact-yes')), findsNothing);
      expect(find.byKey(const ValueKey('contact-attempt-1')), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('contact-retry')));
      await t.pump();
      expect(_chip(t, 'contact-yes').selected, isFalse);
      expect(_chip(t, 'contact-no').selected, isFalse);
      await t.tap(find.byKey(const ValueKey('contact-yes')));
      await t.pump();
      await t.tap(find.byKey(const ValueKey('contact-submit')));
      await t.pumpAndSettle();
      expect(confirmed, 1);
      expect(api.sent.last, containsPair('attended', true));
      expect(api.sent.last, containsPair('expected', 1));
      expect(find.byKey(const ValueKey('contact-attempt-2')), findsOneWidget);
      c.dispose();
    });

    testWidgets('loading and error states; Retry reloads', (t) async {
      final api = _Api();
      final c = ShopContactController(api, 's1');
      await t.pumpWidget(_wrap(Scaffold(body: ShopContactVerificationCard(phone: '9', contact: c, onConfirmed: () async {}))));
      expect(find.byKey(const ValueKey('contact-loading')), findsOneWidget);
      c.loadError = 'Network down';
      c.loading = false;
      c.notifyListeners();
      await t.pump();
      expect(find.byKey(const ValueKey('contact-error')), findsOneWidget);
      await t.tap(find.text('Retry'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('contact-yes')), findsOneWidget);
      c.dispose();
    });

    testWidgets('history shows every attempt in order with result, reason, remarks, person and voice', (t) async {
      final api = _Api()
        ..view = _view(_contact('CONTACT_CONFIRMED', required: false, attempts: 3), [
          _attempt(1, voice: true),
          _attempt(2, prev: 'ON_HOLD'),
          _attempt(3, attended: true, prev: 'ON_HOLD', next: 'CONTACT_CONFIRMED'),
        ]);
      final c = ShopContactController(api, 's1');
      await c.load();
      await t.pumpWidget(_wrap(Scaffold(body: SingleChildScrollView(child: ContactHistoryCard(contact: c)))));
      for (final n in [1, 2, 3]) {
        expect(find.byKey(ValueKey('contact-attempt-$n')), findsOneWidget);
      }
      expect(t.getTopLeft(find.byKey(const ValueKey('contact-attempt-1'))).dy < t.getTopLeft(find.byKey(const ValueKey('contact-attempt-3'))).dy, isTrue);
      expect(find.text('Reason: Shop owner did not attend the call'), findsNWidgets(2));
      expect(find.text('Remarks: Rang twice'), findsNWidgets(2));
      expect(find.text('Recce activities unlocked'), findsOneWidget);
      expect(find.text('note.m4a'), findsOneWidget);
      expect(find.text('Status: Contact Pending → On Hold'), findsOneWidget);
      expect(find.text('Status: On Hold → Contact Confirmed'), findsOneWidget);
      c.dispose();
    });

    testWidgets('shop list card shows On Hold with the reason; a started shop shows nothing', (t) async {
      final held = ShopSummary.fromJson({'siteId': 's1', 'siteCode': 'SC-1', 'shopName': 'Shop 1', 'status': 'NOT_STARTED', 'contact': _contact('ON_HOLD', attempts: 1, reason: 'NO_ANSWER')});
      final started = ShopSummary.fromJson({'siteId': 's2', 'siteCode': 'SC-2', 'shopName': 'Shop 2', 'status': 'IN_PROGRESS', 'contact': _contact('CONTACT_PENDING', required: false)});
      await t.pumpWidget(_wrap(Scaffold(body: ListView(children: [ShopCard(shop: held, onTap: () {}), ShopCard(shop: started, onTap: () {})]))));
      expect(find.text('On Hold — Shop owner did not attend the call'), findsOneWidget);
      expect(find.byKey(const ValueKey('shop-contact-s2')), findsNothing);
    });

    for (final loc in [const Locale('en'), const Locale('ta')]) {
      testWidgets('gate fits at 320 dp without overflow (${loc.languageCode})', (t) async {
        t.view.physicalSize = const Size(960, 2400);
        t.view.devicePixelRatio = 3;
        addTearDown(t.view.reset);
        final api = _Api()..view = _view(_contact('ON_HOLD', attempts: 1, reason: 'NO_ANSWER'), [_attempt(1, voice: true)]);
        final c = ShopContactController(api, 's1');
        await c.load();
        c.openRetry();
        c.setAttended(false);
        await t.pumpWidget(_wrap(ShopContactGateScreen(detail: ShopDetail.fromJson(api.detailJson), contact: c, onConfirmed: () async {}), locale: loc));
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        if (loc.languageCode == 'ta') expect(find.text('கடை தொடர்பு சரிபார்ப்பு'), findsOneWidget);
        c.dispose();
      });
    }
  });
}
