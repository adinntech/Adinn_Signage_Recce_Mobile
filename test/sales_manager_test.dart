import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/core/network/token_manager.dart';
import 'package:signage_recce/core/storage/session_store.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/models/models.dart' show GeoFix;
import 'package:signage_recce/data/services/location_service.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/board/board_editor_screen.dart';
import 'package:signage_recce/features/board/sales_manager_section.dart';
import 'package:signage_recce/features/live_auth/data/auth_repository.dart';
import 'package:signage_recce/features/live_auth/presentation/live_auth_controller.dart';
import 'package:signage_recce/features/live_recce/data/live_services.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/sales_manager_controller.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/l10n/app_localizations.dart';
import 'package:signage_recce/l10n/ta_ui.dart';
import 'package:signage_recce/state/app_controller.dart';

/// Optional sales manager details of a shop (2026-12-07): the phone's controller and section against a fake server that behaves like the
/// real one (one record per shop, omitted field kept, empty string clears). No backend, no network.

class _CardLoc implements LocationService {
  _CardLoc(List<Object> script) : script = [...script];
  final List<Object> script;
  int calls = 0;
  @override
  Future<GeoFix> currentFix({Duration timeout = const Duration(seconds: 20)}) async {
    calls++;
    final n = script.first;
    if (n is GeoFix) return n;
    throw n;
  }

  @override
  Future<bool> openSettings({bool appSettings = false}) async => true;
}

class _Rec {
  String name = '', email = '', phone = '';
  Uint8List? card;
  SalesManager view() => SalesManager(name: name, email: email, phone: phone, cardName: card == null ? null : 'card.jpg', cardSize: card?.length ?? 0);
}

class _FakeApi extends RecceApi {
  _FakeApi() : super(Dio());
  final Map<String, _Rec> server = {};
  int saves = 0, uploads = 0, removes = 0, reads = 0;
  final List<Map<String, String?>> sent = [];
  bool failSave = false, failUpload = false;
  Completer<void>? gateSave;

  _Rec _r(String s) => server.putIfAbsent(s, _Rec.new);

  @override
  Future<SalesManager> salesManager(String siteId) async {
    reads++;
    return _r(siteId).view();
  }

  @override
  Future<SalesManager> saveSalesManager(String siteId, {String? name, String? email, String? phone}) async {
    saves++;
    sent.add({'name': name, 'email': email, 'phone': phone});
    final gate = gateSave;
    if (gate != null) {
      gateSave = null;
      await gate.future;
    }
    if (failSave) throw ApiException(code: ApiException.networkCode, message: 'offline');
    final r = _r(siteId);
    if (name != null) r.name = name;
    if (email != null) r.email = email;
    if (phone != null) r.phone = phone;
    return r.view();
  }

  @override
  Future<SalesManager> uploadSalesCard(String siteId, Uint8List bytes, {String filename = 'card.jpg'}) async {
    uploads++;
    if (failUpload) throw ApiException(code: ApiException.unknownCode, message: 'upload failed');
    _r(siteId).card = bytes;
    return _r(siteId).view();
  }

  @override
  Future<SalesManager> removeSalesCard(String siteId) async {
    removes++;
    _r(siteId).card = null;
    return _r(siteId).view();
  }

  @override
  Future<Uint8List> salesCardBytes(String siteId) async => _r(siteId).card ?? Uint8List(0);
}

class _Store implements SessionStore {
  @override
  Future<String?> readRefreshToken() async => null;
  @override
  Future<String?> readUserJson() async => null;
  @override
  Future<void> save({required String refreshToken, required String userJson}) async {}
  @override
  Future<void> clear() async {}
}

class _AuthRepo extends AuthRepository {
  _AuthRepo() : super(plainDio: Dio(), tokens: TokenManager(refreshDio: Dio(), store: _Store()), store: _Store());
}

/// A real 1x1 PNG (so Image.memory can decode it).
final Uint8List _png = Uint8List.fromList(const [
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4, 0x89, //
  0x00, 0x00, 0x00, 0x0d, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9c, 0x63, 0xf8, 0xcf, 0xc0, 0xf0, 0x1f, 0x00, 0x05, 0x00, 0x01, 0xff, 0x89, 0x99, 0x3d, 0x1d, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae, 0x42, 0x60, 0x82,
]);

typedef _Rig = ({_FakeApi api, LiveServices services});

_Rig _rig() {
  final api = _FakeApi();
  final auth = LiveAuthController(_AuthRepo());
  final queue = UploadQueue(api, autoRetry: false);
  final services = LiveServices.withParts(auth: auth, api: api, queue: queue, shops: ShopListController(api, queue));
  return (api: api, services: services);
}

Widget _host(LiveServices s, Widget child) => Provider<LiveServices>.value(value: s, child: MaterialApp(theme: AppTheme.light(), home: Scaffold(body: SingleChildScrollView(child: Padding(padding: const EdgeInsets.all(12), child: child)))));

Future<void> _settle(WidgetTester t) async {
  await t.pump(const Duration(seconds: 1));
  await t.pumpAndSettle();
}

void main() {
  group('controller: one record per shop, optional, partial', () {
    test('an untouched shop is empty and optional; the same shop always resolves the same controller (every media line and board)', () async {
      final r = _rig();
      final hub = r.services.salesManagers;
      expect(identical(hub.of('s1'), hub.of('s1')), isTrue);
      expect(identical(hub.of('s1'), hub.of('s2')), isFalse);
      final c = hub.of('s1');
      await c.load();
      expect(c.saved.isEmpty, isTrue);
      expect(c.hasAny, isFalse);
      expect(salesManagerSummary(c), 'Optional · No details entered');
    });

    test('all 16 combinations of name / email / phone / card save and read back; the rest stay empty', () async {
      for (var mask = 0; mask < 16; mask++) {
        final r = _rig();
        final c = r.services.salesManagers.of('s$mask');
        await c.load();
        if (mask & 1 != 0) c.edit('name', 'Arun K');
        if (mask & 2 != 0) c.edit('email', 'Arun@Example.com');
        if (mask & 4 != 0) c.edit('phone', '0987654321');
        await c.flush();
        if (mask & 8 != 0) await c.setCard(_png);
        final fresh = SalesManagerController(r.api, 's$mask');
        await fresh.load();
        expect(fresh.saved.name, mask & 1 != 0 ? 'Arun K' : '', reason: 'mask $mask');
        expect(fresh.saved.email, mask & 2 != 0 ? 'arun@example.com' : '', reason: 'mask $mask');
        expect(fresh.saved.phone, mask & 4 != 0 ? '0987654321' : '', reason: 'mask $mask');
        expect(fresh.saved.hasCard, mask & 8 != 0, reason: 'mask $mask');
        expect(salesManagerSummary(fresh), mask == 0 ? 'Optional · No details entered' : 'Sales Manager Details saved');
        c.dispose();
        fresh.dispose();
      }
    });

    test('changing only the phone sends only the phone; the name, email and card stay', () async {
      final r = _rig();
      final c = r.services.salesManagers.of('s1');
      await c.load();
      c.edit('name', 'Arun');
      c.edit('email', 'arun@example.com');
      await c.flush();
      await c.setCard(_png);
      r.api.sent.clear();
      c.edit('phone', '9123456780');
      await c.flush();
      expect(r.api.sent, [
        {'name': null, 'email': null, 'phone': '9123456780'},
      ]);
      expect(c.saved.name, 'Arun');
      expect(c.saved.email, 'arun@example.com');
      expect(c.saved.hasCard, isTrue);
      c.edit('email', ''); // explicit clear
      await c.flush();
      expect(c.saved.email, '');
      expect(c.saved.phone, '9123456780');
      await c.removeCard();
      expect(c.saved.hasCard, isFalse);
      expect(c.saved.name, 'Arun'); // removing the card keeps the text
    });

    test('rapid typing is sent once, as the last value', () async {
      final r = _rig();
      final c = SalesManagerController(r.api, 's1', debounce: const Duration(milliseconds: 30));
      for (final v in ['A', 'Ar', 'Aru', 'Arun']) {
        c.edit('name', v);
      }
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await c.flush();
      expect(r.api.saves, 1);
      expect(r.api.server['s1']!.name, 'Arun');
      c.dispose();
    });

    test('an older answer never replaces a newer edit (slow response)', () async {
      final r = _rig();
      final c = r.services.salesManagers.of('s1');
      await c.load();
      final gate = Completer<void>();
      r.api.gateSave = gate;
      c.edit('name', 'Arun');
      final first = c.flush(); // in flight, held by the gate
      await Future<void>.delayed(Duration.zero);
      c.edit('name', 'Arun Kumar'); // typed while the first save is still in flight
      gate.complete();
      await first;
      expect(c.valueOf('name'), 'Arun Kumar'); // not rolled back to the first answer
      await c.flush();
      expect(r.api.server['s1']!.name, 'Arun Kumar');
      expect(c.hasPending, isFalse);
    });

    test('a failed save keeps what was typed, says so, and a retry sends it; no second record is made', () async {
      final r = _rig();
      final c = r.services.salesManagers.of('s1');
      await c.load();
      r.api.failSave = true;
      c.edit('phone', '9876543210');
      await c.flush();
      expect(c.saveError, isNotNull);
      expect(c.valueOf('phone'), '9876543210');
      expect(r.api.server['s1']!.phone, '');
      r.api.failSave = false;
      await c.flush();
      expect(c.saveError, isNull);
      expect(r.api.server['s1']!.phone, '9876543210');
      expect(r.api.server.length, 1);
    });

    test('shops are isolated: another shop never shows or receives these details', () async {
      final r = _rig();
      final a = r.services.salesManagers.of('shopA');
      final b = r.services.salesManagers.of('shopB');
      await Future.wait([a.load(), b.load()]);
      a.edit('name', 'Arun');
      b.edit('name', 'Kumar');
      await Future.wait([a.flush(), b.flush()]);
      expect(a.saved.name, 'Arun');
      expect(b.saved.name, 'Kumar');
      expect(r.api.server['shopA']!.name, 'Arun');
      expect(r.api.server['shopB']!.name, 'Kumar');
      r.services.clearLive(); // sign out: nothing of the earlier person stays
      expect(r.services.salesManagers.of('shopA').saved.isEmpty, isTrue);
    });

    test('a failed card replacement keeps the earlier card; a retry can finish it', () async {
      final r = _rig();
      final c = r.services.salesManagers.of('s1');
      await c.load();
      final first = Uint8List.fromList([..._png, 1]);
      await c.setCard(first);
      r.api.failUpload = true;
      await c.setCard(Uint8List.fromList([..._png, 2]));
      expect(c.cardError, isNotNull);
      expect(c.cardBytes, first);
      expect(r.api.server['s1']!.card, first);
      r.api.failUpload = false;
      await c.retryCard();
      expect(c.cardError, isNull);
      expect(r.api.server['s1']!.card, [..._png, 2]);
    });

    test('validation: empty is fine; bad email is named; phone = exactly ten ASCII digits, nothing rewritten (2026-12-08)', () {
      expect(SalesManagerController.emailError(''), isNull);
      expect(SalesManagerController.emailError('a@b.co'), isNull);
      expect(SalesManagerController.emailError('a@b'), isNotNull);
      expect(SalesManagerController.emailError('a b@c.com'), isNotNull);
      expect(SalesManagerController.phoneError(''), isNull);
      expect(SalesManagerController.phoneError('9876543210'), isNull);
      expect(SalesManagerController.phoneError('0012345678'), isNull); // leading zeros are valid and kept
      expect(SalesManagerController.phoneError('5876543210'), isNull); // any first digit
      for (final bad in ['+91 98765 43210', '919876543210', '09876543210', '098765-43210', '98765 43210', '12345', '98765abcde', ' 9876543210', '٩٨٧٦٥٤٣٢١٠', '９８７６５４３２１０']) {
        expect(SalesManagerController.phoneError(bad), 'Phone number must be exactly 10 digits', reason: bad);
      }
    });

    test('the phone formatter refuses anything but ASCII digits (typing, paste, autofill) and never cuts a value; deleting works', () {
      var refused = 0;
      final f = SalesPhoneFormatter(onRefused: () => refused++);
      TextEditingValue v(String s) => TextEditingValue(text: s, selection: TextSelection.collapsed(offset: s.length));
      expect(f.formatEditUpdate(v('98765'), v('987654')).text, '987654');
      expect(f.formatEditUpdate(v(''), v('0012345678')).text, '0012345678');
      for (final bad in ['+91 98765 43210', '9876543210 ', '98765-43210', '98765a', '٩٨٧', '９８７', '98765432101']) {
        expect(f.formatEditUpdate(v('98'), v(bad)).text, '98', reason: bad); // refused as a whole: old value kept, nothing truncated
      }
      expect(refused, 7);
      expect(f.formatEditUpdate(v('+91 98765'), v('+91 9876')).text, '+91 9876'); // an older stored value can be deleted
      expect(f.formatEditUpdate(v('+91 98765'), v('91 98765')).text, '91 98765');
      expect(f.formatEditUpdate(v('+91 98765'), v('+91 9876x')).text, '+91 98765');
    });
  });

  group('section widget', () {
    testWidgets('typing a valid phone is saved; an invalid email shows its message and is not sent', (t) async {
      final r = _rig();
      await t.pumpWidget(_host(r.services, const SalesManagerSection(shopId: 's1', enabled: true)));
      await _settle(t);
      expect(t.widget<TextField>(find.byKey(const Key('sm_phone'))).keyboardType, TextInputType.phone);
      await t.enterText(find.byKey(const Key('sm_phone')), '9876543210');
      await t.enterText(find.byKey(const Key('sm_email')), 'not-an-email');
      await _settle(t);
      expect(r.api.server['s1']!.phone, '9876543210');
      expect(r.api.server['s1']!.email, '');
      expect(find.text('Enter a valid email address'), findsOneWidget);
      await t.enterText(find.byKey(const Key('sm_email')), '');
      await _settle(t);
      expect(find.text('Enter a valid email address'), findsNothing);
      expect(r.api.server['s1']!.phone, '9876543210'); // the cleared email never touched the phone
    });

    testWidgets('phone: a paste with +91 / spaces is refused with a message; a partial number is shown as an error and never saved; '
        'leading zeros are kept; clearing saves an empty value', (t) async {
      final r = _rig();
      r.api.server['s1'] = _Rec()..phone = '9123456780';
      await t.pumpWidget(_host(r.services, const SalesManagerSection(shopId: 's1', enabled: true)));
      await _settle(t);
      final phone = find.byKey(const Key('sm_phone'));
      await t.enterText(phone, '+91 98765 43210');
      await _settle(t);
      expect(t.widget<TextField>(phone).controller!.text, '9123456780'); // refused as a whole
      expect(find.text('Only digits 0-9 are allowed (no +91, spaces or symbols)'), findsOneWidget);
      await t.enterText(phone, '98765');
      await _settle(t);
      expect(find.text('Phone number must be exactly 10 digits'), findsOneWidget);
      expect(r.api.server['s1']!.phone, '9123456780'); // the saved value is untouched
      await t.enterText(phone, '0012345678');
      await _settle(t);
      expect(find.text('Phone number must be exactly 10 digits'), findsNothing);
      expect(r.api.server['s1']!.phone, '0012345678');
      expect(r.api.sent.last['phone'], '0012345678');
      await t.enterText(phone, '');
      await _settle(t);
      expect(r.api.server['s1']!.phone, '');
    });

    testWidgets('an older stored phone is shown unchanged and is not re-sent when another field is edited', (t) async {
      final r = _rig();
      r.api.server['s1'] = _Rec()..phone = '+91 98765 43210';
      await t.pumpWidget(_host(r.services, const SalesManagerSection(shopId: 's1', enabled: true)));
      await _settle(t);
      expect(find.widgetWithText(TextField, '+91 98765 43210'), findsOneWidget);
      await t.enterText(find.byKey(const Key('sm_name')), 'Arun');
      await _settle(t);
      expect(r.api.server['s1']!.phone, '+91 98765 43210');
      expect(r.api.sent.every((m) => m['phone'] == null), isTrue);
    });

    testWidgets('a saved shop shows its details again after the screen is rebuilt (restart / refresh); another shop shows its own', (t) async {
      final r = _rig();
      r.api.server['s1'] = _Rec()..name = 'Arun'..email = 'arun@example.com';
      r.api.server['s2'] = _Rec()..name = 'Kumar';
      await t.pumpWidget(_host(r.services, const SalesManagerSection(shopId: 's1', enabled: true)));
      await _settle(t);
      expect(find.widgetWithText(TextField, 'Arun'), findsOneWidget);
      await t.pumpWidget(_host(r.services, const SalesManagerSection(shopId: 's2', enabled: true)));
      await _settle(t);
      expect(find.widgetWithText(TextField, 'Kumar'), findsOneWidget);
      expect(find.widgetWithText(TextField, 'Arun'), findsNothing);
      expect(find.text('arun@example.com'), findsNothing);
    });

    testWidgets('visiting card: camera only (no gallery), preview, replace, remove (other fields stay); cancel changes nothing', (t) async {
      final r = _rig();
      r.api.server['s1'] = _Rec()..name = 'Arun';
      var cancel = false;
      var big = false;
      final picked = <ImageSource>[];
      Future<XFile?> picker(ImageSource s) async {
        picked.add(s);
        if (cancel) return null;
        return XFile.fromData(big ? Uint8List(salesCardMaxBytes + 1) : _png, name: 'c.png');
      }

      await t.pumpWidget(_host(r.services, SalesManagerSection(shopId: 's1', enabled: true, picker: picker)));
      await _settle(t);
      cancel = true;
      await t.tap(find.byKey(const Key('sm_card_add')));
      await _settle(t);
      expect(find.byKey(const Key('sm_card_gallery')), findsNothing); // no source sheet: the camera opens at once
      expect(find.text('Gallery'), findsNothing);
      expect(picked, [ImageSource.camera]);
      expect(r.api.uploads, 0); // cancelled: nothing saved
      cancel = false;
      await t.tap(find.byKey(const Key('sm_card_add')));
      await _settle(t);
      expect(r.api.uploads, 1);
      expect(r.api.server['s1']!.card, _png);
      expect(find.text('Replace Photo'), findsOneWidget);
      await t.tap(find.byKey(const Key('sm_card_thumb')));
      await _settle(t);
      expect(find.byKey(const Key('sm_card_full')), findsOneWidget);
      await t.tap(find.byIcon(Icons.close));
      await _settle(t);
      expect(find.byKey(const Key('sm_card_full')), findsNothing); // the preview closed
      big = true; // larger than the server's limit: refused before upload
      await t.tap(find.byKey(const Key('sm_card_add')));
      await _settle(t);
      expect(r.api.uploads, 1);
      expect(picked.every((s) => s == ImageSource.camera), isTrue);
      expect(find.byKey(const Key('sm_pick_error')), findsOneWidget);
      await t.tap(find.byKey(const Key('sm_card_remove')));
      await _settle(t);
      await t.tap(find.byKey(const Key('sm_card_remove_ok')));
      await _settle(t);
      expect(r.api.server['s1']!.card, isNull);
      expect(r.api.server['s1']!.name, 'Arun');
      expect(find.text('Add Visiting Card Photo'), findsOneWidget);
    });

    testWidgets('visiting card is a camera capture: it needs its own fresh GPS fix; no location = no card (2026-12-15)', (t) async {
      final r = _rig();
      r.api.server['s1'] = _Rec()..name = 'Arun';
      final loc = _CardLoc([const LocationException(LocationIssue.permissionDenied, 'Location permission is needed to capture GPS.')]);
      Future<XFile?> picker(ImageSource s) async => XFile.fromData(_png, name: 'c.png');
      await t.pumpWidget(_host(r.services, SalesManagerSection(shopId: 's1', enabled: true, picker: picker, locationService: loc)));
      await _settle(t);
      await t.tap(find.byKey(const Key('sm_card_add')));
      await _settle(t);
      expect(find.text('Location is needed'), findsOneWidget);
      await t.tap(find.byKey(const Key('gps-cancel')));
      await _settle(t);
      expect(r.api.uploads, 0); // refused: nothing stored
      expect(r.api.server['s1']!.card, isNull);
      loc.script
        ..clear()
        ..add(GeoFix(latitude: 13.04, longitude: 80.23, accuracyM: 9, capturedAt: DateTime.now()));
      await t.tap(find.byKey(const Key('sm_card_add')));
      await _settle(t);
      expect(r.api.uploads, 1); // a fresh fix was read for this capture
      expect(loc.calls, 2);
      expect(r.api.server['s1']!.card, _png);
    });

    testWidgets('visiting card: refused permission, a missing camera and a failed upload keep the saved card; Retry stores the new one', (t) async {
      final r = _rig();
      r.api.server['s1'] = _Rec()..card = _png;
      Object? fail = PlatformException(code: 'camera_access_denied');
      Future<XFile?> picker(ImageSource s) async {
        expect(s, ImageSource.camera);
        if (fail != null) throw fail;
        return XFile.fromData(Uint8List.fromList([..._png, 9]), name: 'c.jpg');
      }

      await t.pumpWidget(_host(r.services, SalesManagerSection(shopId: 's1', enabled: true, picker: picker)));
      await _settle(t);
      await t.tap(find.byKey(const Key('sm_card_add')));
      await _settle(t);
      expect(find.text('Camera permission is needed. Allow it in Settings and try again.'), findsOneWidget);
      fail = PlatformException(code: 'no_available_camera');
      await t.tap(find.byKey(const Key('sm_card_add')));
      await _settle(t);
      expect(find.text('The camera could not be opened. Try again.'), findsOneWidget);
      expect(r.api.uploads, 0);
      expect(r.api.server['s1']!.card, _png);
      fail = null;
      r.api.failUpload = true;
      await t.tap(find.byKey(const Key('sm_card_add')));
      await _settle(t);
      expect(find.byKey(const Key('sm_card_error')), findsOneWidget);
      expect(r.api.server['s1']!.card, _png); // the earlier card is unchanged
      r.api.failUpload = false;
      await t.tap(find.text('Retry').first);
      await _settle(t);
      expect(r.api.server['s1']!.card, [..._png, 9]);
    });

    for (final width in [320.0, 360.0, 400.0]) {
      for (final ta in [false, true]) {
        testWidgets('the Sales Person Name label is not clipped inside the editor stepper at $width dp (${ta ? 'Tamil' : 'English'}, text scale 1.3)', (t) async {
          t.view.physicalSize = Size(width * 3, 2400 * 3);
          t.view.devicePixelRatio = 3;
          addTearDown(t.view.reset);
          final r = _rig();
          r.api.server['s1'] = _Rec()..name = 'Arunachalam Venkatasubramanian Krishnamoorthy'..phone = '9876543210';
          await t.pumpWidget(Provider<LiveServices>.value(
            value: r.services,
            child: MaterialApp(
              theme: AppTheme.light(),
              locale: Locale(ta ? 'ta' : 'en'),
              supportedLocales: const [Locale('en'), Locale('ta')],
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              builder: (ctx, child) => MediaQuery(data: MediaQuery.of(ctx).copyWith(textScaler: const TextScaler.linear(1.3)), child: child!),
              home: Scaffold(
                // The board editor's own stepper settings (contentPadding, no default Continue / Cancel row).
                body: Stepper(clipBehavior: Clip.hardEdge, contentPadding: const EdgeInsets.fromLTRB(56, 4, 16, 16), controlsBuilder: (_, _) => const SizedBox.shrink(), steps: [
                  Step(title: const Text('Sales Manager Details'), isActive: true, content: SalesManagerSection(key: const Key('sms'), shopId: 's1', enabled: true)),
                ]),
              ),
            ),
          ));
          await _settle(t);
          final label = find.text(ta ? TaUi.tr('Sales Person Name')! : 'Sales Person Name');
          expect(label, findsOneWidget);
          final top = t.getRect(find.byKey(const Key('sms'))).top;
          expect(t.getRect(label).top, greaterThanOrEqualTo(top), reason: 'the floating label must sit inside the clipped step content');
          expect(t.takeException(), isNull);
        });
      }
    }

    testWidgets('without a live sign-in (offline demo) the section shows its note and no field accepts input', (t) async {
      await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: const Scaffold(body: SalesManagerSection(shopId: 's1', enabled: true))));
      await t.pumpAndSettle();
      expect(_Probe(t).enabled('sm_name'), isFalse);
      expect(find.text('Sales manager details are saved for live shops after sign-in.'), findsOneWidget);
    });
  });

  group('editor: section order, optional by design, Tamil', () {
    test('the step indexes follow the required order; Site Photos moved one place, nothing else', () {
      expect(BoardEditorScreen.mediaTypeStep, 0);
      expect(BoardEditorScreen.boardDetailsStep, 1);
      expect(BoardEditorScreen.installationStep, 2);
      expect(BoardEditorScreen.siteQuestionsStep, 3);
      expect(BoardEditorScreen.salesManagerStep, 4);
      expect(BoardEditorScreen.photosStep, 5);
      expect(BoardEditorScreen.notesStep, 6);
      expect(BoardEditorScreen.drawingStep, 7);
      expect(BoardEditorScreen.stepCount, 8);
    });

    testWidgets('the editor lists the sections in the required order with a neutral optional summary; it adds nothing to the pending issues', (t) async {
      t.view.physicalSize = const Size(1200, 6000);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      final c = AppController(store: MemoryLocalStore());
      await c.init();
      c.loginWithPin('5678');
      final b = c.addBoard('s_lakshmi')..mediaCode = SignageCatalog.clearAcrylic;
      final issuesBefore = c.boardIssues(b).length;
      await t.pumpWidget(ChangeNotifierProvider<AppController>.value(value: c, child: MaterialApp(theme: AppTheme.light(), home: BoardEditorScreen(shopId: 's_lakshmi', boardId: b.id, initialStep: BoardEditorScreen.boardDetailsStep))));
      await t.pumpAndSettle();
      double y(String text) => t.getTopLeft(find.text(text).first).dy;
      final order = ['Media Type', 'Board Details', 'Installation Type', 'Site Questions', 'Sales Manager Details', 'Site Photos & Annotation', 'Voice & Text Notes'];
      for (var i = 1; i < order.length; i++) {
        expect(y(order[i]) > y(order[i - 1]), isTrue, reason: '${order[i]} must come after ${order[i - 1]}');
      }
      expect(find.text('Optional · No details entered'), findsOneWidget);
      expect(c.boardIssues(b).length, issuesBefore);
    });

    test('Tamil wording exists for every label of the section', () {
      for (final k in ['Sales Manager Details', 'Sales Person Name', 'Email', 'Phone Number', 'Visiting Card Photo', 'Optional', 'Add Visiting Card Photo', 'Replace Photo', 'Remove Photo', 'Optional · No details entered', 'Sales Manager Details saved']) {
        expect(TaUi.tr(k), isNotNull, reason: k);
      }
      expect(TaUi.tr('Sales Manager Details'), 'விற்பனை மேலாளர் விவரங்கள்');
      for (final k in ['Phone number must be exactly 10 digits', 'Only digits 0-9 are allowed (no +91, spaces or symbols)', 'Camera permission is needed. Allow it in Settings and try again.', 'The camera could not be opened. Try again.', 'The picture is larger than 3 MB. Take it again.']) {
        expect(TaUi.tr(k), isNotNull, reason: k);
      }
      expect(TaUi.tr('Visiting Card Photo'), 'விசிட்டிங் கார்டு புகைப்படம்');
    });
  });
}

/// Tiny helper: is the TextField with this key accepting input.
class _Probe {
  _Probe(this.t);
  final WidgetTester t;
  bool enabled(String key) => t.widget<TextField>(find.byKey(Key(key))).enabled ?? true;
}
