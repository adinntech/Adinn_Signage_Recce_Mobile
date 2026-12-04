import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/live_recce/bridge/live_shop_bridge.dart';
import 'package:signage_recce/features/live_recce/data/live_draft_cache.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/state/app_controller.dart';

/// "Everything filled in and marked is still there when the shop is opened again": a board is filled in (answers of every unit,
/// checklist, electrical, measurements, markings), saved, the screen and the whole in-memory shop are thrown away, and a NEW bridge
/// on a NEW app controller reads the same server data. Fake API only (no backend, no MongoDB). The fake keeps `details` the way the
/// real server does: an absent `details` keeps what is stored, a given one replaces it, and it stamps its own `updatedAt`.

const _site = 's1';

Map<String, dynamic> _board({int quantity = 2, double width = 6}) => {
      'key': 'b1',
      'name': 'GSB-01',
      'mediaType': 'GSB',
      'seq': 1,
      'mediaCode': 'GSB',
      'installationType': 'wall_mount',
      'quantity': quantity,
      'sided': 'SINGLE',
      'width': width,
      'height': 4,
      'unit': 'FT',
      'required': <String>[],
    };

Map<String, dynamic> _photo(String id, String category, {int? w = 4000, int? h = 3000}) => {
      'id': id,
      'category': category,
      'mediaKey': 'b1',
      'state': 'DRAFT',
      'url': 'https://files.example/$id.jpg',
      'lat': 9.9,
      'lng': 78.1,
      'width': w,
      'height': h,
    };

class _FakeApi extends RecceApi {
  _FakeApi({this.keepDetails = true, int quantity = 2}) : super(Dio()) {
    items = [_board(quantity: quantity)];
  }

  late List<Map<String, dynamic>> items;
  List<Map<String, dynamic>> photos = [_photo('a', 'FRONT_VIEW'), _photo('b', 'LEFT_ANGLE'), _photo('c', 'RIGHT_SIDE'), _photo('d', 'BACK_VIEW')];

  /// An old backend ignores `details`.
  final bool keepDetails;
  bool offline = false;
  var saves = 0;
  List<Map<String, dynamic>>? sent;
  var _clock = 0;

  @override
  Future<ShopDetail> detail(String siteId) async => ShopDetail.fromJson({
        'siteId': _site,
        'siteCode': 'SM-1',
        'project': {'id': 'p1', 'code': 'ADN-1', 'name': 'South', 'closed': false},
        'status': 'IN_PROGRESS',
        'editable': true,
        'version': 0,
        'mediaItems': items,
        'photos': photos,
        'progress': {'percent': 0, 'required': 0, 'done': 0, 'missing': []},
        'reworks': [],
      });

  @override
  Future<ShopDetail> saveDraft(String siteId, {List<BoardItem>? mediaItems, Installation? installation, String? notes}) async {
    if (offline) throw DioException(requestOptions: RequestOptions(path: '/draft'), type: DioExceptionType.connectionError);
    saves++;
    sent = [for (final b in mediaItems!) b.toJson(forServer: true)];
    final before = {for (final i in items) i['key'] as String: i['details']};
    items = [
      for (final s in sent!)
        {
          ...{for (final e in s.entries) if (e.key != 'details') e.key: e.value},
          'required': <String>[],
          if (keepDetails && s['details'] != null)
            'details': {...(s['details'] as Map), 'updatedAt': DateTime.utc(2026, 12, 2, 10, 0, ++_clock).toIso8601String()}
          else if (keepDetails && before[s['key']] != null)
            'details': before[s['key']],
        },
    ];
    return detail(siteId);
  }

  @override
  Future<List<RecceVersion>> versions(String siteId) async => const [];
}

class _Rig {
  _Rig(this.app, this.queue, this.ctrl, this.bridge);
  final AppController app;
  final UploadQueue queue;
  final ShopDetailController ctrl;
  final LiveShopBridge bridge;
  Shop get shop => app.shop(_site)!;
  Board get board => shop.boards.single;

  void close() {
    bridge.dispose();
    ctrl.dispose();
    queue.dispose();
  }
}

/// Opens the shop like the live screen does: a NEW controller, bridge and (when [app] is null) AppController every time.
Future<_Rig> _open(_FakeApi api, {AppController? app, LiveDraftCache? cache, bool restore = false}) async {
  final a = app ?? AppController(store: MemoryLocalStore());
  if (app == null) await a.init();
  final queue = UploadQueue(api, autoRetry: false);
  final ctrl = ShopDetailController(api, queue, _site);
  final bridge = LiveShopBridge(app: a, ctrl: ctrl, userId: 'u1', userName: 'Vendor', cache: cache);
  await ctrl.load();
  bridge.hydrate();
  if (restore) await bridge.restoreJournal();
  return _Rig(a, queue, ctrl, bridge);
}

/// Answers every open site question and installation measurement of every unit.
void _answerAll(AppController app, Board b) {
  for (final u in b.activeUnits) {
    for (var round = 0; round < 6; round++) {
      final open = [...SignageCatalog.missingAnswersFor(b, u), ...SignageCatalog.missingMeasurementsFor(b, u)];
      if (open.isEmpty) break;
      for (final q in open) {
        final v = switch (q.type) {
          QuestionType.yesNo => q.options.isNotEmpty ? q.options.first : 'Yes',
          QuestionType.choice => q.options.first,
          QuestionType.number => 5.0,
          QuestionType.text => 'noted',
        };
        app.setUnitAnswer(_site, b, u, q.id, v);
      }
    }
  }
}

Annotation _rect(String id, String unitId, double x, double y) =>
    Annotation(id: id, type: AnnotationType.rectangle, x: x, y: y, w: 900, h: 500, itemId: unitId);

/// Fills the board of [r] completely: answers, checklist, electrical, measurements, notes, placement and a marking of each unit on
/// its own photo, then saves. Returns the server-side error (null on success).
Future<String?> _fillAndSave(_Rig r) async {
  final b = r.board;
  _answerAll(r.app, b);
  final u2 = b.units[1];
  u2.placement = 'Left wall';
  u2.notes = 'Check the pole';
  u2.checklist = {'cl_x': ChecklistResponse(questionId: 'cl_x', value: 'yes', remarks: 'checked')};
  u2.electrical = ElectricalSurvey(pointLocation: 'by the door', remarks: 'two sockets');
  r.app.touchUnit(_site, b, u2);
  r.app.setAnnotations(_site, 'b1', 'a', [_rect('r1', b.units[0].id, 3000, 2000)]);
  r.app.setAnnotations(_site, 'b1', 'b', [_rect('r2', b.units[1].id, 1200, 900)]);
  // Every board owns its own two photos (the marked one is one of them): a, c belong to board 01, b, d to board 02.
  for (final e in {'a': 0, 'c': 0, 'b': 1, 'd': 1}.entries) {
    b.photos.firstWhere((p) => p.id == e.key).unitIds = [b.units[e.value].id];
  }
  r.app.touchBoard(_site, b);
  return r.bridge.saveDraft();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('leave the shop and open it again', () {
    test('answers, unit 2 data, markings and completeness all come back', () async {
      final api = _FakeApi();
      final r1 = await _open(api);
      expect(r1.app.boardIssues(r1.board), isNotEmpty, reason: 'a fresh board is not complete');
      final err = await _fillAndSave(r1);
      expect(err, isNull);
      expect(r1.app.boardIssues(r1.board), isEmpty, reason: 'the filled board is complete before leaving: ${r1.app.boardIssues(r1.board)}');
      final u2Id = r1.board.units[1].id;
      expect(api.sent!.single['details'], isNotNull, reason: 'the detail went to the server');
      r1.close();

      // A brand new app controller: nothing of the first shop is in memory.
      final r2 = await _open(api);
      final b = r2.board;
      expect(r2.app.boardIssues(b), isEmpty, reason: 'still complete: ${r2.app.boardIssues(b)}');
      expect(b.units.length, 2);
      expect(b.units[1].id, u2Id);
      expect(b.units[1].placement, 'Left wall');
      expect(b.units[1].notes, 'Check the pole');
      expect(b.units[1].checklist['cl_x']!.value, 'yes');
      expect(b.units[1].electrical.pointLocation, 'by the door');
      expect(b.units[1].siteAnswers, isNotEmpty);
      final a = b.photos.firstWhere((p) => p.id == 'a');
      expect((a.width, a.height), (4000, 3000));
      expect((a.annotations.single.x, a.annotations.single.y, a.annotations.single.w), (3000.0, 2000.0, 900.0));
      expect(a.annotations.single.itemId, b.units[0].id);
      expect(b.photos.firstWhere((p) => p.id == 'b').annotations.single.itemId, u2Id);
      r2.close();
    });

    test('a photo the server gave no size is shown at the size it was marked at', () async {
      final api = _FakeApi();
      final r1 = await _open(api);
      await _fillAndSave(r1);
      r1.close();
      api.photos = [_photo('a', 'FRONT_VIEW', w: null, h: null), _photo('b', 'LEFT_ANGLE', w: null, h: null)];
      final r2 = await _open(api);
      final a = r2.board.photos.firstWhere((p) => p.id == 'a');
      expect((a.width, a.height), (4000, 3000));
      r2.close();
    });

    test('the same session: a save and the read that follows keep everything too', () async {
      final api = _FakeApi();
      final r = await _open(api);
      await _fillAndSave(r);
      await r.bridge.saveDraft();
      expect(r.app.boardIssues(r.board), isEmpty);
      r.close();
    });

    test('a marking changed later is saved again (it flips the draft to dirty); an untouched detail is not re-sent', () async {
      final api = _FakeApi();
      final r = await _open(api);
      await _fillAndSave(r);
      final first = api.saves;

      // Only a marking moves: nothing else about the board changes.
      r.app.setAnnotations(_site, 'b1', 'a', [_rect('r1', r.board.units[0].id, 3100, 2100)]);
      await r.bridge.saveDraft();
      expect(api.saves, first + 1);
      expect(api.sent!.single['details'], isNotNull);
      final reread = await _open(api);
      expect(reread.board.photos.firstWhere((p) => p.id == 'a').annotations.single.x, 3100.0);
      reread.close();

      // An edit of a plain field: the unchanged detail is left out of the body (the server keeps its copy).
      r.board.textNote = 'new note';
      r.app.touchBoard(_site, r.board);
      await r.bridge.saveDraft();
      expect(api.sent!.single.containsKey('details'), isFalse);
      expect(api.items.single['details'], isNotNull, reason: 'and the server still holds it');
      expect((await _open(api)).board.photos.firstWhere((p) => p.id == 'a').annotations.single.x, 3100.0);
      r.close();
    });

    test('stale: the server quantity and size changed on the web: per-unit sizes dropped, answers and markings kept', () async {
      final api = _FakeApi();
      final r1 = await _open(api);
      await _fillAndSave(r1);
      r1.board.sizeMode = SizeMode.different;
      r1.board.units[0].width = 6;
      r1.board.units[0].height = 4;
      r1.board.units[1].width = 5;
      r1.board.units[1].height = 3;
      r1.app.touchBoard(_site, r1.board);
      await r1.bridge.saveDraft();
      expect((await _open(api)).board.sizeMode, SizeMode.different, reason: 'untouched server size: the per-unit sizes come back');
      r1.close();

      api.items = [
        {..._board(quantity: 3, width: 8), 'details': api.items.single['details']},
      ];
      final r2 = await _open(api);
      final b = r2.board;
      expect(b.quantity, 3);
      expect(b.sizeMode, SizeMode.same);
      expect(b.units.every((u) => u.width == null), isTrue);
      expect(b.units[1].placement, 'Left wall');
      expect(b.units[1].siteAnswers, isNotEmpty);
      expect(b.photos.firstWhere((p) => p.id == 'a').annotations, isNotEmpty);
      expect(b.units.length, 3);
      r2.close();
    });

    test('old backend (it returns no details): behaves exactly as before, nothing breaks', () async {
      final api = _FakeApi(keepDetails: false);
      final r1 = await _open(api);
      expect(await _fillAndSave(r1), isNull);
      r1.close();
      final r2 = await _open(api);
      expect(r2.board.units.length, 2);
      expect(r2.board.photos.every((p) => p.annotations.isEmpty), isTrue);
      expect(r2.app.boardIssues(r2.board).any((i) => i.contains('requires at least one marked photo')), isTrue);
      r2.close();
    });

    test('a corrupt detail on the server is ignored', () async {
      final api = _FakeApi();
      api.items = [
        {..._board(), 'details': {'v': 1, 'data': {'units': 'x', 'photos': [1, 2], 'extras': 3}}},
      ];
      final r = await _open(api);
      expect(r.board.units.length, 2);
      expect(r.board.photos.length, 4);
      r.close();
      api.items = [
        {..._board(), 'details': {'v': 'x', 'data': 'garbage'}},
      ];
      final r2 = await _open(api);
      expect(r2.board.units.length, 2);
      r2.close();
    });

    test('the Other installation and the voice notes stay off the server', () async {
      final api = _FakeApi();
      final r = await _open(api);
      r.board.voiceNotes = [VoiceNote(id: 'vn', path: '/x.m4a', durationMs: 1000, createdAt: DateTime(2026))];
      r.board.installationCode = SignageCatalog.otherInstallation;
      r.app.touchBoard(_site, r.board);
      await r.bridge.saveDraft();
      final sent = api.sent!.single;
      expect(sent.containsKey('installationType'), isFalse);
      expect(sent.toString().contains('vn'), isFalse);
      expect(sent.toString().contains('x.m4a'), isFalse);
      r.close();
    });
  });

  group('limits', () {
    test('too much detail on a board is not sent, the rest is saved, and the person is told which board', () async {
      final api = _FakeApi();
      final r = await _open(api);
      r.app.setAnnotations(_site, 'b1', 'a', [for (var i = 0; i < 300; i++) Annotation(id: 'x$i', type: AnnotationType.text, label: 'L' * 200)]);
      r.board.textNote = 'kept';
      r.app.touchBoard(_site, r.board);
      final err = await r.bridge.saveDraft();
      expect(err, contains('Too much detail on'));
      expect(err, contains('GSB-01'));
      expect(r.bridge.syncError, err);
      expect(api.sent!.single.containsKey('details'), isFalse);
      expect(api.sent!.single['notes'], 'kept');
      r.close();
    });

    test('a note or placement from before the length rule is cut to the server limit, never refused', () async {
      final api = _FakeApi();
      final r = await _open(api);
      r.board.textNote = 'n' * 600;
      r.board.units[0].placement = 'p' * 200;
      r.app.touchBoard(_site, r.board);
      await r.bridge.saveDraft();
      expect((api.sent!.single['notes'] as String).length, 500);
      expect((api.sent!.single['position'] as String).length, 120);
      r.close();
    });
  });

  group('the on-device journal', () {
    test('a save that never reached the server is kept, applied on the next open, sent again, then deleted', () async {
      final api = _FakeApi();
      final cache = LiveDraftCache();
      final r1 = await _open(api, cache: cache);
      api.offline = true;
      r1.app.setAnnotations(_site, 'b1', 'a', [_rect('r1', r1.board.units[0].id, 3000, 2000)]);
      r1.board.textNote = 'typed offline';
      r1.app.touchBoard(_site, r1.board);
      final err = await r1.bridge.saveDraft();
      expect(err, isNotNull);
      expect(await cache.load('u1', _site), isNotNull);
      r1.close(); // the app is killed / the screen closed

      api.offline = false;
      final r2 = await _open(api, cache: cache, restore: true);
      expect(r2.board.textNote, 'typed offline');
      expect(r2.board.photos.firstWhere((p) => p.id == 'a').annotations.single.x, 3000.0);
      expect(r2.bridge.hasPending, isTrue);
      await r2.bridge.saveDraft();
      expect(api.items.single['notes'], 'typed offline');
      expect(await cache.load('u1', _site), isNull, reason: 'acknowledged: the journal is gone');
      r2.close();
    });

    test('a server copy newer than the journal wins, and the journal is deleted', () async {
      final api = _FakeApi();
      final cache = LiveDraftCache();
      final r1 = await _open(api, cache: cache);
      api.offline = true;
      r1.board.textNote = 'old offline edit';
      r1.app.touchBoard(_site, r1.board);
      await r1.bridge.saveDraft();
      r1.close();

      api.offline = false;
      api.items = [
        {..._board(), 'notes': 'web edit', 'details': {'v': 1, 'data': {'units': []}, 'updatedAt': DateTime.utc(2030).toIso8601String()}},
      ];
      final r2 = await _open(api, cache: cache, restore: true);
      expect(r2.board.textNote, 'web edit');
      expect(r2.bridge.hasPending, isFalse);
      expect(await cache.load('u1', _site), isNull);
      r2.close();
    });

    test('sign out clears every journal; a damaged one is dropped', () async {
      final cache = LiveDraftCache();
      await cache.save('u1', 's1', [BoardItem(key: 'b1')], baseAt: null);
      await cache.save('u2', 's9', [BoardItem(key: 'b1')], baseAt: null);
      expect(await cache.load('u1', 's1'), isNotNull);
      await cache.clearAll();
      expect(await cache.load('u1', 's1'), isNull);
      expect(await cache.load('u2', 's9'), isNull);
      SharedPreferences.setMockInitialValues({LiveDraftCache.keyOf('u1', 's1'): '{not json'});
      expect(await LiveDraftCache(prefs: SharedPreferences.getInstance).load('u1', 's1'), isNull);
    });
  });
}
