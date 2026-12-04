import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/live_recce/bridge/live_shop_bridge.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/features/shop/add_media_sheet.dart';
import 'package:signage_recce/state/app_controller.dart';

/// A shop of the server shown with the local Shop / Board screens: the media types added on the phone ("+ Add media type", "+ Other")
/// must survive the save to the server and the read of the shop that follows, and NLB single / double side must be recognised so the
/// Add Media sheet blocks NLB. Fake API only (no backend, no MongoDB).

const _site = 's1';

Map<String, dynamic> _detail(List<Map<String, dynamic>> items, {String status = 'IN_PROGRESS'}) => {
      'siteId': _site,
      'siteCode': 'SM-1',
      'project': {'id': 'p1', 'code': 'ADN-1', 'name': 'South', 'closed': false},
      'status': status,
      'editable': true,
      'version': 0,
      'mediaItems': items,
      'photos': <Map<String, dynamic>>[],
      'progress': {'percent': 0, 'required': 0, 'done': 0, 'missing': []},
      'reworks': [],
    };

/// A fresh shop: the server's one blank placeholder board.
Map<String, dynamic> get _seed => {'key': 'b1', 'name': 'GSB', 'quantity': 1, 'unit': 'FT', 'required': <String>[]};

Map<String, dynamic> _nlb({String sided = 'SINGLE', int quantity = 2}) => {
      'key': 'b1',
      'name': 'NLB Board (Non-Lit Board)',
      'mediaType': 'NLB',
      'seq': 1,
      'mediaCode': 'NLB',
      'installationType': 'shop_fascia',
      'quantity': quantity,
      'sided': sided,
      'width': 6,
      'height': 4,
      'unit': 'FT',
      'required': <String>[],
    };

class _FakeApi extends RecceApi {
  _FakeApi(this.onServer) : super(Dio());

  List<Map<String, dynamic>> onServer;
  List<Map<String, dynamic>>? sent;
  String status = 'IN_PROGRESS';

  @override
  Future<ShopDetail> detail(String siteId) async => ShopDetail.fromJson(_detail(onServer, status: status));

  @override
  Future<ShopDetail> saveDraft(String siteId, {List<BoardItem>? mediaItems, Installation? installation, String? notes}) async {
    sent = [for (final b in mediaItems!) {...b.toJson(), 'required': <String>[]}];
    onServer = sent!;
    return ShopDetail.fromJson(_detail(onServer, status: status));
  }

  @override
  Future<List<RecceVersion>> versions(String siteId) async => const [];
}

class _Rig {
  _Rig(this.api, this.app, this.queue, this.ctrl, this.bridge);
  final _FakeApi api;
  final AppController app;
  final UploadQueue queue;
  final ShopDetailController ctrl;
  final LiveShopBridge bridge;

  Shop get shop => app.shop(_site)!;

  void close() {
    bridge.dispose();
    ctrl.dispose();
    queue.dispose();
  }
}

/// Opens the shop of [api] the way the live screen does (a new controller and bridge every time).
Future<_Rig> _open(_FakeApi api, {AppController? app}) async {
  final a = app ?? AppController(store: MemoryLocalStore());
  if (app == null) await a.init();
  final queue = UploadQueue(api, autoRetry: false);
  final ctrl = ShopDetailController(api, queue, _site);
  final bridge = LiveShopBridge(app: a, ctrl: ctrl, userId: 'live-user', userName: 'Vendor');
  await ctrl.load();
  bridge.hydrate();
  return _Rig(api, a, queue, ctrl, bridge);
}

VoiceNote _voice() => VoiceNote(id: 'vn1', path: '/tmp/x.m4a', durationMs: 2500, createdAt: DateTime(2026));

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('NLB from the server is recognised', () {
    test('NLB single side x2 (the phone case): subtype and quantity kept; only Single Side blocked, Double Side open', () async {
      final r = await _open(_FakeApi([_nlb()]));
      final b = r.shop.boards.single;
      expect(b.mediaCode, 'NLB');
      expect(b.quantity, 2);
      expect(b.nlbSubtype, 'NLB_SINGLE_FRAME');
      expect(b.isNlbSingleFrame, isTrue);
      final keys = existingMediaKeys(r.shop);
      expect(keys, {'NLB_SINGLE_FRAME'});
      final single = SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'NLB_SINGLE_FRAME');
      final box = SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'NLB_BOX_FRAME');
      expect(mediaOptionBlock(single, keys, const []), isNotNull);
      expect(mediaOptionBlock(box, keys, const []), isNull);
      // The same side cannot be added again; the other side can.
      expect(() => r.app.addMediaGroups(_site, [MediaGroupPlan(single, 1)]), throwsArgumentError);
      expect(r.app.addMediaGroups(_site, [MediaGroupPlan(box, 1)]).single.nlbSubtype, 'NLB_BOX_FRAME');
      r.close();
    });

    test('NLB double side from the server is the box frame', () async {
      final r = await _open(_FakeApi([_nlb(sided: 'DOUBLE', quantity: 1)]));
      expect(r.shop.boards.single.nlbSubtype, 'NLB_BOX_FRAME');
      expect(existingMediaKeys(r.shop), {'NLB_BOX_FRAME'});
      expect(mediaOptionBlock(SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'NLB_SINGLE_FRAME'), existingMediaKeys(r.shop), const []), isNull);
      r.close();
    });

    test('NLB added on the phone keeps its side through save and re-read', () async {
      final api = _FakeApi([_seed]);
      final r = await _open(api);
      expect(r.shop.boards, isEmpty, reason: 'the blank placeholder is not shown');
      final option = SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'NLB_BOX_FRAME');
      r.app.addMediaGroups(_site, [MediaGroupPlan(option, 1)]);
      expect(await r.bridge.saveDraft(), isNull);
      expect(api.sent!.single['mediaCode'], 'NLB');
      expect(api.sent!.single['sided'], 'DOUBLE');
      final b = r.shop.boards.single;
      expect(b.nlbSubtype, 'NLB_BOX_FRAME');
      expect(existingMediaKeys(r.shop), {'NLB_BOX_FRAME'});
      r.close();
    });

    test('GSB double and a plain media are recognised as before', () async {
      final r = await _open(
        _FakeApi([
          {..._nlb(), 'key': 'b1', 'mediaType': 'GSB', 'mediaCode': 'GSB', 'sided': 'DOUBLE', 'quantity': 1},
          {..._nlb(), 'key': 'b2', 'seq': 1, 'mediaType': 'Foam Vinyl', 'mediaCode': 'FOAM_VINYL', 'sided': 'SINGLE', 'quantity': 1},
        ]),
      );
      expect(existingMediaKeys(r.shop), {'GSB_DOUBLE', 'FOAM_VINYL'});
      r.close();
    });
  });

  group('A media type changed on an existing board is saved', () {
    test('GSB Single -> Foam Vinyl: server item, board number and stale sidedness follow; reopening keeps Foam Vinyl', () async {
      final api = _FakeApi([_seed]);
      final r = await _open(api);
      final gsb = SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'GSB_DOUBLE');
      final b = r.app.addMediaGroups(_site, [MediaGroupPlan(gsb, 1)]).single;
      expect(await r.bridge.saveDraft(), isNull);
      expect(api.sent!.single['mediaCode'], 'GSB');
      expect(api.sent!.single['sided'], 'DOUBLE');
      final key = b.id;

      // The editor's media change: new code, sidedness cleared (Foam Vinyl has none).
      final board = r.shop.boards.single;
      board.mediaCode = 'FOAM_VINYL';
      board.doubleSided = null;
      board.nlbSubtype = null;
      r.app.autoNameBoard(_site, board);
      r.app.touchBoard(_site, board);
      expect(await r.bridge.saveDraft(), isNull);

      final line = api.sent!.single;
      expect(line['key'], key, reason: 'same stable group');
      expect(line['mediaCode'], 'FOAM_VINYL');
      expect(line['mediaType'], 'Foam Vinyl');
      expect(line['sided'], 'SINGLE');
      expect(api.sent!, hasLength(1), reason: 'no second group');
      expect(r.shop.boards.single.mediaCode, 'FOAM_VINYL');
      expect(r.shop.boards.single.name, 'Foam Vinyl-01');
      r.close();

      final again = await _open(api);
      expect(again.shop.boards.single.mediaCode, 'FOAM_VINYL');
      expect(again.shop.boards.single.id, key);
      again.close();
    });
  });

  group('"+ Other" survives the server', () {
    test('a custom media group is saved without a media code and is still there after the shop is read again', () async {
      final api = _FakeApi([_seed]);
      final r = await _open(api);
      final made = r.app.addOtherMedia(_site, CustomSpec(text: 'Hanging neon sign'));
      expect(r.shop.boards, [made]);
      expect(await r.bridge.saveDraft(), isNull);

      // What the server received: an ordinary line, never the media code OTHER (the server's catalog does not know it).
      final line = api.sent!.single;
      expect(line.containsKey('mediaCode'), isFalse);
      expect(line['mediaType'], 'Other');
      expect(line['seq'], 1);
      expect((line['answers'] as Map)[otherMediaAnswerKey], 'Hanging neon sign');
      expect(line['key'], 'b1', reason: 'numbered b1, b2 ... like the server does');

      // The screens' copy was rebuilt from the server's answer: the group is still there, still Other, with its description.
      final b = r.shop.boards.single;
      expect(b.id, made.id);
      expect(b.mediaCode, SignageCatalog.otherMedia);
      expect(b.customMedia!.text, 'Hanging neon sign');
      expect(b.answers.containsKey(otherMediaAnswerKey), isFalse, reason: 'the marker is not a site answer');
      r.close();

      // Opened again later (new controller, new local copy).
      final again = await _open(api);
      final back = again.shop.boards.single;
      expect(back.mediaCode, SignageCatalog.otherMedia);
      expect(back.customMedia!.text, 'Hanging neon sign');
      expect(back.name, 'Other-01');
      again.close();
    });

    test('Other next to other media: all stay, numbers do not clash, a second Other is Other-02', () async {
      final api = _FakeApi([_seed]);
      final r = await _open(api);
      final foam = SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'FOAM_VINYL');
      r.app.addMediaGroups(_site, [MediaGroupPlan(foam, 1)]);
      r.app.addOtherMedia(_site, CustomSpec(text: 'First'));
      expect(await r.bridge.saveDraft(), isNull);
      r.app.addOtherMedia(_site, CustomSpec(text: 'Second'));
      expect(await r.bridge.saveDraft(), isNull);
      expect(api.sent!.map((l) => l['mediaType']), ['Foam Vinyl', 'Other', 'Other']);
      expect(api.sent!.map((l) => l['seq']), [1, 1, 2]);
      expect(r.shop.boards.map((b) => b.mediaCode), ['FOAM_VINYL', 'OTHER', 'OTHER']);
      expect(r.shop.boards.map((b) => b.customMedia?.text), [null, 'First', 'Second']);
      r.close();
    });

    test('an edited description is saved (setCustomMedia)', () async {
      final api = _FakeApi([_seed]);
      final r = await _open(api);
      final made = r.app.addOtherMedia(_site, CustomSpec(text: 'Old'));
      await r.bridge.saveDraft();
      final b = r.shop.boards.firstWhere((x) => x.id == made.id);
      expect(r.app.setCustomMedia(_site, b, CustomSpec(text: 'New text')), isTrue);
      await r.bridge.saveDraft();
      expect((api.sent!.single['answers'] as Map)[otherMediaAnswerKey], 'New text');
      expect(r.shop.boards.single.customMedia!.text, 'New text');
      r.close();
    });

    test('a voice-only description: the board stays, the recording stays on this phone', () async {
      final api = _FakeApi([_seed]);
      final r = await _open(api);
      r.app.addOtherMedia(_site, CustomSpec(voice: _voice()));
      expect(await r.bridge.saveDraft(), isNull);
      expect((api.sent!.single['answers'] as Map)[otherMediaAnswerKey], otherMediaVoiceMarker);
      final b = r.shop.boards.single;
      expect(b.mediaCode, SignageCatalog.otherMedia);
      expect(b.customMedia!.hasVoice, isTrue, reason: 'the recording is kept for this session');
      expect(b.customMedia!.text, isEmpty, reason: 'the marker is not shown as a description');
      r.close();

      // On another phone / after a restart only the marker is there: the group is still listed and readable.
      final other = await _open(api);
      final back = other.shop.boards.single;
      expect(back.mediaCode, SignageCatalog.otherMedia);
      expect(back.customMedia!.isValid, isTrue);
      other.close();
    });

    test('text and voice together: the typed text is what the server keeps', () async {
      final api = _FakeApi([_seed]);
      final r = await _open(api);
      r.app.addOtherMedia(_site, CustomSpec(text: 'Neon', voice: _voice()));
      await r.bridge.saveDraft();
      expect((api.sent!.single['answers'] as Map)[otherMediaAnswerKey], 'Neon');
      final spec = r.shop.boards.single.customMedia!;
      expect(spec.text, 'Neon');
      expect(spec.hasVoice, isTrue);
      r.close();
    });

    test('a description of the longest allowed length is sent whole; nothing longer is ever sent', () async {
      final api = _FakeApi([_seed]);
      final r = await _open(api);
      r.app.addOtherMedia(_site, CustomSpec(text: 'x' * CustomSpec.maxTextLength));
      await r.bridge.saveDraft();
      expect(((api.sent!.single['answers'] as Map)[otherMediaAnswerKey] as String).length, CustomSpec.maxTextLength);
      r.app.addOtherMedia(_site, CustomSpec(text: 'y' * (CustomSpec.maxTextLength + 50)));
      await r.bridge.saveDraft();
      for (final l in api.sent!) {
        expect(((l['answers'] as Map)[otherMediaAnswerKey] as String).length, lessThanOrEqualTo(CustomSpec.maxTextLength));
      }
      r.close();
    });

    test('the "Other" installation is not sent (the server has none) and stays on the phone', () async {
      final api = _FakeApi([_seed]);
      final r = await _open(api);
      final made = r.app.addOtherMedia(_site, CustomSpec(text: 'Neon'));
      made.installationCode = SignageCatalog.otherInstallation;
      r.app.touchBoard(_site, made);
      expect(await r.bridge.saveDraft(), isNull);
      expect(api.sent!.single.containsKey('installationType'), isFalse);
      expect(r.shop.boards.single.installationCode, SignageCatalog.otherInstallation);
      r.close();
    });

    test('a blank placeholder with no media and no answer is still hidden; an Other line is not a placeholder', () async {
      final r = await _open(_FakeApi([_seed]));
      expect(r.shop.boards, isEmpty);
      r.close();
      final withOther = await _open(
        _FakeApi([
          _seed,
          {'key': 'b2', 'name': 'Other Media Type', 'mediaType': 'Other', 'seq': 1, 'quantity': 1, 'unit': 'FT', 'answers': {otherMediaAnswerKey: 'Totem'}, 'required': <String>[]},
        ]),
      );
      expect(withOther.shop.boards.map((b) => b.id), ['b2']);
      withOther.close();
    });
  });
}
