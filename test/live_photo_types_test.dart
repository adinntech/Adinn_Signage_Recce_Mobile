import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/gsb/gsb_view.dart';
import 'package:signage_recce/features/live_recce/bridge/live_shop_bridge.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/submit_validator.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/l10n/ta_ui.dart';
import 'package:signage_recce/state/app_controller.dart';

/// The seven photo types of a board (product owner, 2026-12-02): Front view, Left angle, Right angle, Back view, Close-up, Long
/// shot, Surroundings. Covers the category list and its labels, the angle picker, the place a taken photo goes to, how the photo
/// cards read and are ordered, the submit check, and the rule that keeps a board already submitted under the previous seven on those.
/// Fake data and fake API only (no backend, no MongoDB).

const _site = 's1';

const _sevenNames = ['Front view', 'Left angle', 'Right angle', 'Back view', 'Close-up', 'Long shot', 'Surroundings'];
const _sevenKeys = ['SHOP_FRONT', 'LEFT_SIDE', 'RIGHT_SIDE', 'BACK_VIEW', 'CLOSE_UP', 'LONG_SHOT', 'SURROUNDINGS'];
const _legacyKeys = ['SHOP_FRONT', 'LEFT_SIDE', 'RIGHT_SIDE', 'LONG_SHOT', 'ANNOTATED_VIEW', 'LOCATION_VIEW', 'ACCESS_PATH'];

/// What an OLDER server sends as its category names (the new server says the seven names itself).
const _oldServerNames = [
  {'key': 'SHOP_FRONT', 'label': 'Full Shop Front View'},
  {'key': 'LEFT_SIDE', 'label': 'Left Side View'},
  {'key': 'RIGHT_SIDE', 'label': 'Right Side View'},
  {'key': 'LONG_SHOT', 'label': 'Long Shot'},
  {'key': 'NAME_BOARD', 'label': 'Shop Name Board'},
  {'key': 'SIDE_VIEW', 'label': 'Side View'},
  {'key': 'ANNOTATED_VIEW', 'label': 'Annotated View'},
];

Map<String, dynamic> _board(String key, {int seq = 1, List<String> required = const []}) => {
      'key': key,
      'name': 'GSB Board (Glow Sign Board)',
      'mediaType': 'GSB',
      'seq': seq,
      'mediaCode': 'GSB',
      'quantity': 1,
      'width': 6,
      'height': 4,
      'unit': 'FT',
      'required': required,
    };

Map<String, dynamic> _photo(String id, String category, {String mediaKey = 'b1', String state = 'DRAFT', bool gps = true, String? clientId}) => {
      'id': id,
      'clientId': clientId,
      'category': category,
      'state': state,
      'mediaKey': mediaKey,
      'lat': gps ? 13.04 : null,
      'lng': gps ? 80.23 : null,
      'gpsAccuracy': 8.0,
      'gpsVerified': true,
      'url': 'http://host/$id.jpg',
    };

Map<String, dynamic> _detail(
  List<Map<String, dynamic>> boards, {
  List<Map<String, dynamic>> photos = const [],
  String status = 'IN_PROGRESS',
  int version = 0,
  List<Map<String, dynamic>> categories = const [],
  List<Map<String, dynamic>> missing = const [],
}) =>
    {
      'siteId': _site,
      'siteCode': 'SM-1',
      'project': {'id': 'p1', 'code': 'ADN-1', 'name': 'South', 'closed': false},
      'status': status,
      'editable': true,
      'version': version,
      'mediaItems': boards,
      'categories': categories,
      'photos': photos,
      'progress': {'percent': 0, 'required': 0, 'done': 0, 'missing': missing},
      'reworks': [],
    };

Map<String, dynamic> _missing(String category, {String label = '', String mediaKey = 'b1'}) =>
    {'mediaKey': mediaKey, 'mediaName': 'GSB', 'category': category, 'label': label};

/// One submitted shop in rework: [photos] are the stored photos.
ShopDetail _rework(List<Map<String, dynamic>> boards, List<Map<String, dynamic>> photos, {List<Map<String, dynamic>> missing = const []}) =>
    ShopDetail.fromJson(_detail(boards, photos: photos, status: 'REWORK_REQUIRED', version: 1, missing: missing));

List<Map<String, dynamic>> _submitted(List<String> categories, {String mediaKey = 'b1'}) =>
    [for (final c in categories) _photo('s-$mediaKey-$c', c, mediaKey: mediaKey, state: 'SUBMITTED')];

Installation _answered() => Installation(ladderRequired: triYes, scaffoldingRequired: triNo, craneRequired: triNo, hydraRequired: triNo, manualInstallationPossible: triYes);

/// The photo lines of a submit check.
List<String> _photoLines(List<String> problems) => [for (final p in problems) if (p.contains('photo')) p];

class _FakeApi extends RecceApi {
  _FakeApi(this.boards) : super(Dio());

  List<Map<String, dynamic>> boards;
  List<Map<String, dynamic>> photos = [];
  List<Map<String, dynamic>> categories = [];
  final uploads = <UploadItem>[];

  @override
  Future<ShopDetail> detail(String siteId) async => ShopDetail.fromJson(_detail(boards, photos: photos, categories: categories));

  @override
  Future<ShopDetail> saveDraft(String siteId, {List<BoardItem>? mediaItems, Installation? installation, String? notes}) async {
    boards = [for (final b in mediaItems!) {...b.toJson(), 'required': b.requiredPhotos}];
    return detail(siteId);
  }

  @override
  Future<void> uploadPhoto(UploadItem u, {required void Function(double) onProgress, CancelToken? cancel}) {
    uploads.add(u);
    return Completer<void>().future; // never finishes: the photo stays "uploading" while the test looks at it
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
  Board get board => shop.boards.first;

  void close() {
    bridge.dispose();
    ctrl.dispose();
    queue.dispose();
  }
}

Future<_Rig> _open(_FakeApi api) async {
  final app = AppController(store: MemoryLocalStore());
  await app.init();
  final queue = UploadQueue(api, autoRetry: false);
  final ctrl = ShopDetailController(api, queue, _site);
  final bridge = LiveShopBridge(app: app, ctrl: ctrl, userId: 'live-user', userName: 'Vendor');
  await ctrl.load();
  bridge.hydrate();
  return _Rig(api, app, queue, ctrl, bridge);
}

/// A photo taken on this phone, labelled with the angle the person picked.
SitePhoto _taken(String id, String label) => SitePhoto(
      id: id,
      path: '/tmp/$id.jpg',
      label: label,
      capturedAt: DateTime(2026, 12, 2),
      width: 1200,
      height: 900,
      geo: GeoFix(latitude: 13.04, longitude: 80.23, accuracyM: 8, capturedAt: DateTime(2026, 12, 2)),
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('the seven photo types and their names', () {
    test('a board is asked for Front view, Left angle, Right angle, Back view, Close-up, Long shot, Surroundings in that order', () {
      expect(boardPhotoCategories.map((c) => c.key), _sevenKeys);
      expect(boardPhotoCategories.map((c) => c.label), _sevenNames);
      expect(boardPhotoCategories.map((c) => c.icon).toSet(), hasLength(7), reason: 'every tile has its own icon');
    });

    test('the previous seven stay listed (first four with the new wording) and nothing is shared by accident', () {
      expect(legacyBoardPhotoCategories.map((c) => c.key), _legacyKeys);
      expect(legacyBoardPhotoCategories.map((c) => c.label), ['Front view', 'Left angle', 'Right angle', 'Long shot', 'Annotated View', 'Location View', 'Access Path']);
    });

    test('photoCategoryLabel names the new seven, the previous seven and the old six, and still writes other keys in words', () {
      for (var i = 0; i < 7; i++) {
        expect(photoCategoryLabel(_sevenKeys[i]), _sevenNames[i]);
      }
      expect(photoCategoryLabel('ANNOTATED_VIEW'), 'Annotated View');
      expect(photoCategoryLabel('LOCATION_VIEW'), 'Location View');
      expect(photoCategoryLabel('ACCESS_PATH'), 'Access Path');
      expect(photoCategoryLabel('SIDE_VIEW'), 'Side View');
      expect(photoCategoryLabel('NAME_BOARD'), 'Name board');
      expect(photoCategoryLabel(''), 'Photo');
    });

    test('the same words are the catalog angle names, the Tamil keys and what the GSB preview reads', () {
      expect(boardPhotoCategories.map((c) => c.label), SignageCatalog.photoLabels);
      for (final n in _sevenNames) {
        expect(TaUi.tr(n), isNotNull, reason: '$n needs a Tamil entry');
      }
      // The empty-photo hint of the photo section names the seven angles and has its Tamil text.
      expect(TaUi.tr('No photos yet. Capture front view, left angle, right angle, back view, close-up, long shot and surroundings.'), isNotNull);
      expect(TaUi.tr('No photos yet. Capture front, left and right angles.'), isNull, reason: 'the old three-angle hint is gone');
      expect(viewForAngleLabel('Front view'), GsbPhotoView.front);
      expect(viewForAngleLabel('Left angle'), GsbPhotoView.left);
      expect(viewForAngleLabel('Right angle'), GsbPhotoView.right);
      expect(viewForAngleLabel('Back view'), GsbPhotoView.back);
      expect(viewForAngleLabel('Close-up'), isNull);
      expect(viewForAngleLabel('Surroundings'), isNull);
    });

    test('the phone name wins over the server name for every key it knows; the server name is used for the others', () {
      final d = ShopDetail.fromJson(_detail([_board('b1')], categories: _oldServerNames));
      expect(d.categoryLabel('SHOP_FRONT'), 'Front view', reason: 'an older server says Full Shop Front View');
      expect(d.categoryLabel('LEFT_SIDE'), 'Left angle');
      expect(d.categoryLabel('BACK_VIEW'), 'Back view', reason: 'an older server does not know it at all');
      expect(d.categoryLabel('NAME_BOARD'), 'Shop Name Board');
      expect(d.categoryLabel('MEASUREMENT'), 'Measurement');
      expect(d.categoryLabel('MEASUREMENT', fallback: 'Measurement View'), 'Measurement View');
    });
  });

  group('the angle picker offers the places of the board, named like the photo cards', () {
    test('an empty board offers exactly the seven names in order, even when an older server still says "Full Shop Front View"', () async {
      final api = _FakeApi([_board('b1')])..categories = [..._oldServerNames];
      final r = await _open(api);
      expect(r.bridge.photoAngles('b1'), _sevenNames);
      expect(r.bridge.photoAngles('not-saved-yet'), _sevenNames, reason: 'a board the server does not hold yet is a new board');
      r.close();
    });

    test('a category the server requires on top gets its own angle with the server name, after the seven', () async {
      final api = _FakeApi([
        _board('b1', required: ['SHOP_FRONT', 'NAME_BOARD']),
      ])
        ..categories = [..._oldServerNames];
      final r = await _open(api);
      expect(r.bridge.photoAngles('b1'), [..._sevenNames, 'Shop Name Board']);
      r.close();
    });

    test('a board already submitted under the previous seven offers those, with the new wording for the first four', () async {
      final api = _FakeApi([_board('b1')])
        ..photos = _submitted(_legacyKeys)
        ..categories = [..._oldServerNames];
      final r = await _open(api);
      expect(r.bridge.photoAngles('b1'), ['Front view', 'Left angle', 'Right angle', 'Long shot', 'Annotated View', 'Location View', 'Access Path']);
      r.close();
    });
  });

  group('a taken photo goes to the place of its angle', () {
    test('Surroundings, Back view, Close-up and Left angle are queued under their own category, never the first free place', () async {
      final api = _FakeApi([_board('b1')])..categories = [..._oldServerNames];
      final r = await _open(api);
      // Taken in an order that differs from the place order: the first free place (Front view) must not be used.
      r.app.addPhoto(_site, 'b1', _taken('c-sur', 'Surroundings'));
      r.app.addPhoto(_site, 'b1', _taken('c-back', 'Back view'));
      r.app.addPhoto(_site, 'b1', _taken('c-close', 'Close-up'));
      r.app.addPhoto(_site, 'b1', _taken('c-left', 'Left angle'));
      expect(await r.bridge.saveDraft(), isNull);

      final byId = {for (final u in r.queue.items) u.id: u};
      expect(byId['c-sur']!.category, 'SURROUNDINGS');
      expect(byId['c-back']!.category, 'BACK_VIEW');
      expect(byId['c-close']!.category, 'CLOSE_UP');
      expect(byId['c-left']!.category, 'LEFT_SIDE');
      expect(byId.values.every((u) => u.mediaKey == 'b1'), isTrue);
      expect(byId['c-back']!.caption, 'Back view', reason: 'the caption is the angle that was picked');
      r.close();
    });

    test('a name an older build wrote ("Right Side View") still finds its place through the server name', () async {
      final api = _FakeApi([_board('b1')])..categories = [..._oldServerNames];
      final r = await _open(api);
      r.app.addPhoto(_site, 'b1', _taken('c-old', 'Right Side View'));
      expect(await r.bridge.saveDraft(), isNull);
      expect(r.queue.items.single.category, 'RIGHT_SIDE');
      r.close();
    });

    test('a label no place carries is not lost: it takes the first free place, as before', () async {
      final r = await _open(_FakeApi([_board('b1')]));
      r.app.addPhoto(_site, 'b1', _taken('c-odd', 'Roof corner'));
      expect(await r.bridge.saveDraft(), isNull);
      expect(r.queue.items.single.category, 'SHOP_FRONT');
      r.close();
    });

    test('several photos of one angle are allowed: a repeated label goes to the SAME angle, never to another one', () async {
      final api = _FakeApi([_board('b1')])..photos = [_photo('p-back', 'BACK_VIEW')];
      final r = await _open(api);
      r.app.addPhoto(_site, 'b1', _taken('c-again', 'Back view'));
      expect(await r.bridge.saveDraft(), isNull);
      expect(r.queue.items.single.category, 'BACK_VIEW', reason: 'a second Back view photo is stored as Back view');
      r.close();
    });
  });

  group('the photo cards', () {
    test('the card of a picked angle reads the same after the server holds the photo, and an older server name does not leak', () async {
      final api = _FakeApi([_board('b1')])..categories = [..._oldServerNames];
      final r = await _open(api);
      r.app.addPhoto(_site, 'b1', _taken('c-back', 'Back view'));
      r.app.addPhoto(_site, 'b1', _taken('c-front', 'Front view'));
      expect(await r.bridge.saveDraft(), isNull);
      // Still on its way up: the card carries the angle that was picked.
      expect({for (final p in r.board.photos) p.id: p.label}, {'c-back': 'Back view', 'c-front': 'Front view'});

      // The server stored them (clientId = what the phone sent) and answers with its older names.
      r.queue.cancel('c-back');
      r.queue.cancel('c-front');
      api.photos = [
        _photo('srv-front', 'SHOP_FRONT', clientId: 'c-front'),
        _photo('srv-back', 'BACK_VIEW', clientId: 'c-back'),
      ];
      await r.bridge.reload();
      expect({for (final p in r.board.photos) p.id: p.label}, {'c-front': 'Front view', 'c-back': 'Back view'});
      r.close();
    });

    test('photos are listed Front view, Left angle, Right angle, Back view, Close-up, Long shot, Surroundings, then the rest, then the ones still uploading', () async {
      final api = _FakeApi([
        _board('b1', required: ['SHOP_FRONT', 'NAME_BOARD']),
        _board('b2', seq: 2),
      ])
        ..categories = [..._oldServerNames]
        ..photos = [
          _photo('p-sur', 'SURROUNDINGS'),
          _photo('p-name', 'NAME_BOARD'),
          _photo('p-back', 'BACK_VIEW'),
          _photo('p-other-board', 'SHOP_FRONT', mediaKey: 'b2'),
          _photo('p-front', 'SHOP_FRONT'),
          _photo('p-long1', 'LONG_SHOT'),
          _photo('p-close', 'CLOSE_UP'),
          _photo('p-long2', 'LONG_SHOT'),
          _photo('p-ann', 'ANNOTATED_VIEW'),
          {..._photo('p-gone', 'LEFT_SIDE'), 'removedAt': '2026-12-01T10:00:00.000Z'},
          {..._photo('p-old', 'RIGHT_SIDE'), 'supersededBy': 'p-new'},
        ];
      final r = await _open(api);
      // A photo taken now and still uploading comes last.
      r.queue.add(UploadItem(id: 'c-up', siteId: _site, path: '/tmp/up.jpg', category: 'LEFT_SIDE', mediaKey: 'b1'));
      await r.bridge.reload();

      final b1 = r.shop.boards.firstWhere((b) => b.id == 'b1');
      expect(b1.photos.map((p) => p.id), ['p-front', 'p-back', 'p-close', 'p-long1', 'p-long2', 'p-sur', 'p-name', 'p-ann', 'c-up']);
      expect(b1.photos.map((p) => p.label), ['Front view', 'Back view', 'Close-up', 'Long shot', 'Long shot', 'Surroundings', 'Shop Name Board', 'Annotated View', 'Left angle']);
      expect(r.shop.boards.firstWhere((b) => b.id == 'b2').photos.map((p) => p.id), ['p-other-board']);
      r.close();
    });

    test('the generated 2D drawing and 3D preview are not turned into board photos', () async {
      final api = _FakeApi([_board('b1')])
        ..photos = [
          _photo('p-front', 'SHOP_FRONT'),
          _photo('p-2d', 'DRAWING_2D'),
          _photo('p-3d', 'VIEW_3D'),
        ];
      final r = await _open(api);
      expect(r.board.photos.map((p) => p.id), ['p-front']);
      r.close();
    });
  });

  group('submit check: every board needs its seven, each with GPS', () {
    final one = [BoardItem(key: 'b1', mediaType: 'GSB', seq: 1, width: 6, height: 4)];

    test('nothing taken: one line saying two angles are needed', () {
      final lines = _photoLines(validateForSubmit(photos: const [], boards: one, installation: _answered()));
      expect(lines, ['Take at least 2 angle photos (any of the 7). 2 more needed']);
    });

    test('one angle is not enough, any two angles pass', () {
      ShopPhoto p(String k) => ShopPhoto.fromJson(_photo('p-$k', k));
      expect(
        _photoLines(validateForSubmit(photos: [p('SHOP_FRONT')], boards: one, installation: _answered())),
        ['Take at least 2 angle photos (any of the 7). 1 more needed'],
      );
      expect(_photoLines(validateForSubmit(photos: [p('BACK_VIEW'), p('SURROUNDINGS')], boards: one, installation: _answered())), isEmpty);
    });

    test('the old Annotated View, Location View and Access Path photos do not count, the angles among them do', () {
      final photos = [for (final k in _legacyKeys) ShopPhoto.fromJson(_photo('p-$k', k))];
      final lines = _photoLines(validateForSubmit(photos: photos, boards: one, installation: _answered()));
      expect(lines, isEmpty);
      final onlyOld = [for (final k in ['ANNOTATED_VIEW', 'LOCATION_VIEW', 'ACCESS_PATH']) ShopPhoto.fromJson(_photo('p-$k', k))];
      expect(_photoLines(validateForSubmit(photos: onlyOld, boards: one, installation: _answered())), ['Take at least 2 angle photos (any of the 7). 2 more needed']);
    });

    test('a photo without GPS is named by its angle; with several boards the line names the board', () {
      final photos = [
        for (final k in _sevenKeys) ShopPhoto.fromJson(_photo('p-$k', k, gps: k != 'BACK_VIEW' && k != 'SURROUNDINGS')),
      ];
      final lines = _photoLines(validateForSubmit(photos: photos, boards: one, installation: _answered()));
      expect(lines, hasLength(2));
      expect(lines[0], startsWith('Back view photo has no GPS location'));
      expect(lines[1], startsWith('Surroundings photo has no GPS location'));

      final two = [...one, BoardItem(key: 'b2', mediaType: 'GSB', seq: 2, width: 6, height: 4)];
      final named = _photoLines(validateForSubmit(photos: photos, boards: two, installation: _answered()));
      expect(named.where((l) => l.startsWith('GSB-01: ')), hasLength(2));
      expect(named, contains('GSB-02: Take at least 2 angle photos (any of the 7). 2 more needed'));
    });

    test('all seven with GPS pass', () {
      final photos = [for (final k in _sevenKeys) ShopPhoto.fromJson(_photo('p-$k', k))];
      expect(_photoLines(validateForSubmit(photos: photos, boards: one, installation: _answered())), isEmpty);
    });
  });

  group('a board already submitted under the previous seven keeps them (rework resubmit)', () {
    final b1 = BoardItem(key: 'b1', mediaType: 'GSB', seq: 1, width: 6, height: 4);
    final b2 = BoardItem(key: 'b2', mediaType: 'GSB', seq: 2, width: 6, height: 4);

    List<String> check(ShopDetail d, List<BoardItem> boards, {bool grandfather = true}) => _photoLines(
          validateForSubmit(
            photos: d.photos,
            boards: boards,
            installation: _answered(),
            photoCategoriesFor: grandfather ? d.photoCategoriesFor : null,
          ),
        );

    test('submitted Annotated / Location / Access photos: validated against the previous seven, so nothing new is demanded', () {
      final d = _rework([_board('b1')], _submitted(_legacyKeys));
      expect(d.photoCategoriesFor(b1).map((c) => c.key), _legacyKeys);
      expect(check(d, [b1]), isEmpty);
      // Any two angles are enough now, so the legacy photos pass either way.
      expect(check(d, [b1], grandfather: false), isEmpty);
    });

    test('a reviewer who asked for one retake: the replaced photo is still counted, the other legacy photos stay valid', () {
      final d = _rework([_board('b1')], [..._submitted(_legacyKeys.where((k) => k != 'ACCESS_PATH').toList()), _photo('p-new', 'ACCESS_PATH')]);
      expect(check(d, [b1]), isEmpty);
    });

    test('a DRAFT Back view photo never flips the board to the new seven', () {
      final d = _rework([_board('b1')], [..._submitted(_legacyKeys), _photo('d-back', 'BACK_VIEW')]);
      expect(d.photoCategoriesFor(b1).map((c) => c.key), _legacyKeys);
      expect(check(d, [b1]), isEmpty);
    });

    test('a SUBMITTED Back view photo means the board is on the new seven: Close-up and Surroundings are asked for, the old three are not', () {
      final d = _rework([_board('b1')], [..._submitted(['SHOP_FRONT', 'LEFT_SIDE', 'RIGHT_SIDE', 'LONG_SHOT', 'BACK_VIEW'])]);
      expect(d.photoCategoriesFor(b1).map((c) => c.key), _sevenKeys);
      expect(check(d, [b1]), isEmpty);
    });

    test('a board added in rework has no stored photos: it needs the new seven, next to a board that keeps the previous seven', () {
      final d = _rework([_board('b1'), _board('b2', seq: 2)], _submitted(_legacyKeys));
      expect(d.photoCategoriesFor(b1).map((c) => c.key), _legacyKeys);
      expect(d.photoCategoriesFor(b2).map((c) => c.key), _sevenKeys);
      final lines = check(d, [b1, b2]);
      expect(lines, ['GSB-02: Take at least 2 angle photos (any of the 7). 2 more needed']);
    });

    test('a shop that was never submitted (version 0, drafts only) needs the new seven', () {
      final d = ShopDetail.fromJson(_detail([_board('b1')], photos: [for (final k in _legacyKeys) _photo('d-$k', k)]));
      expect(d.photoCategoriesFor(b1).map((c) => c.key), _sevenKeys);
      expect(check(d, [b1]), isEmpty);
    });

    test('a stored 2D / 3D picture is not a site photo: it does not put a board on the previous seven', () {
      final d = _rework([_board('b1')], _submitted(['DRAWING_2D', 'VIEW_3D']));
      expect(d.photoCategoriesFor(b1).map((c) => c.key), _sevenKeys);
    });

    test('the controller applies the rule to the capture places and to its own check', () async {
      final api = _ReworkApi([_board('b1')])..photos = _submitted(_legacyKeys);
      final queue = UploadQueue(api, autoRetry: false);
      final c = ShopDetailController(api, queue, _site);
      await c.load();
      expect(c.photoSlotsOf(c.boards.single).map((s) => s.category), _legacyKeys);
      expect(_photoLines(c.problems()), isEmpty, reason: 'the resubmit is not blocked by Back view, Close-up and Surroundings');
      c.dispose();
      queue.dispose();
    });
  });

  group('what the server requires on top of the seven', () {
    final b1 = BoardItem(key: 'b1', mediaType: 'GSB', seq: 1, width: 6, height: 4);

    test('NAME_BOARD (the real config: Front view + Name board) is still ONE extra tile and ONE check; Front view is not repeated', () {
      final d = ShopDetail.fromJson(_detail(
        [_board('b1', required: ['SHOP_FRONT', 'NAME_BOARD'])],
        categories: _oldServerNames,
        missing: [_missing('SHOP_FRONT'), _missing('NAME_BOARD', label: 'Shop Name Board'), {'mediaKey': 'b1', 'category': 'DIMENSIONS'}],
      ));
      expect(d.extraTilesFor(d.mediaItems.single).map((c) => c.key), ['NAME_BOARD']);
      expect(d.extraTilesFor(d.mediaItems.single).single.label, 'Shop Name Board');
      expect([...d.photoCategoriesFor(b1), ...d.extraTilesFor(d.mediaItems.single)].map((c) => c.key), [..._sevenKeys, 'NAME_BOARD']);
      expect(d.extraPhotoSlots.map((s) => s.category), ['NAME_BOARD']);

      final lines = _photoLines(validateForSubmit(photos: const [], boards: [b1], installation: _answered(), serverMissing: d.missing, photoCategoriesFor: d.photoCategoriesFor));
      expect(lines.where((l) => l == 'Shop Name Board photo is missing'), hasLength(1));
      expect(lines.where((l) => l.startsWith('Take at least 2 angle photos')), hasLength(1));
      expect(lines, hasLength(2));
    });

    test('a server-required SIDE_VIEW (the documented older config) now gets a tile and a check', () {
      final d = ShopDetail.fromJson(_detail(
        [_board('b1', required: ['SHOP_FRONT', 'SIDE_VIEW'])],
        categories: _oldServerNames,
        missing: [_missing('SIDE_VIEW', label: 'Side View')],
      ));
      expect(d.extraTilesFor(d.mediaItems.single).map((c) => c.key), ['SIDE_VIEW']);
      expect(d.extraTilesFor(d.mediaItems.single).single.label, 'Side View');
      expect(d.extraPhotoSlots.map((s) => s.category), ['SIDE_VIEW']);
      final lines = _photoLines(validateForSubmit(photos: const [], boards: [b1], installation: _answered(), serverMissing: d.missing, photoCategoriesFor: d.photoCategoriesFor));
      expect(lines, contains('Side View photo is missing'));
      expect(lines.where((l) => l.startsWith('Side View')), hasLength(1));

      // Once a SIDE_VIEW photo exists (even a draft) the line is gone.
      final taken = [ShopPhoto.fromJson(_photo('p-side', 'SIDE_VIEW'))];
      final again = _photoLines(validateForSubmit(photos: taken, boards: [b1], installation: _answered(), serverMissing: d.missing, photoCategoriesFor: d.photoCategoriesFor));
      expect(again.any((l) => l.startsWith('Side View')), isFalse);
    });

    test('the capture places of a saved board are its seven plus the extras', () async {
      final api = _FakeApi([
        _board('b1', required: ['SHOP_FRONT', 'NAME_BOARD']),
        _board('b2', seq: 2),
      ]);
      final queue = UploadQueue(api, autoRetry: false);
      final c = ShopDetailController(api, queue, _site);
      await c.load();
      expect(c.photoSlotsOf(c.boards[0]).map((s) => s.category), [..._sevenKeys, 'NAME_BOARD']);
      expect(c.photoSlotsOf(c.boards[1]).map((s) => s.category), _sevenKeys, reason: 'only the board that needs the extra gets it');
      expect(c.photoSlotsOf(c.boards[0]).every((s) => s.mediaKey == 'b1'), isTrue);
      c.dispose();
      queue.dispose();
    });

    test('a board on the previous seven already has Annotated View as its own place: the server asking for it adds no tile; asking for Back view does', () {
      final d = _rework(
        [_board('b1', required: ['SHOP_FRONT', 'ANNOTATED_VIEW', 'BACK_VIEW'])],
        _submitted(_legacyKeys),
        missing: [_missing('BACK_VIEW', label: 'Back view')],
      );
      expect(d.extraTilesFor(d.mediaItems.single).map((c) => c.key), ['BACK_VIEW']);
      final lines = _photoLines(validateForSubmit(photos: d.photos, boards: [b1], installation: _answered(), serverMissing: d.missing, photoCategoriesFor: d.photoCategoriesFor));
      expect(lines, ['Back view photo is missing']);
    });
  });
}

/// The same fake, read as a shop in rework (version 1) holding submitted photos.
class _ReworkApi extends _FakeApi {
  _ReworkApi(super.boards);

  @override
  Future<ShopDetail> detail(String siteId) async => ShopDetail.fromJson(_detail(boards, photos: photos, status: 'REWORK_REQUIRED', version: 1));
}
