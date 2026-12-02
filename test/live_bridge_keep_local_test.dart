import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/live_recce/bridge/live_shop_bridge.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/state/app_controller.dart';

/// What a fresh read of a live shop must not wipe from the phone, which photos the screens show and how big they are, and that a
/// screen closing late never removes the shop of the screen that replaced it. Fake API only (no backend, no MongoDB).

const _site = 's1';

Map<String, dynamic> _board({int quantity = 2}) => {
      'key': 'b1',
      'name': 'NLB Board (Non-Lit Board)',
      'mediaType': 'NLB',
      'seq': 1,
      'mediaCode': 'NLB',
      'installationType': 'shop_fascia',
      'quantity': quantity,
      'sided': 'SINGLE',
      'width': 6,
      'height': 4,
      'unit': 'FT',
      'position': 'Above the door',
      'required': <String>[],
    };

Map<String, dynamic> _photo(String id, {String category = 'FRONT_VIEW', int? w, int? h}) => {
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
  _FakeApi(this.photos) : super(Dio());
  List<Map<String, dynamic>> photos;

  @override
  Future<ShopDetail> detail(String siteId) async => ShopDetail.fromJson({
        'siteId': _site,
        'siteCode': 'SM-1',
        'project': {'id': 'p1', 'code': 'ADN-1', 'name': 'South', 'closed': false},
        'status': 'IN_PROGRESS',
        'editable': true,
        'version': 0,
        'mediaItems': [_board()],
        'photos': photos,
        'progress': {'percent': 0, 'required': 0, 'done': 0, 'missing': []},
        'reworks': [],
      });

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

  void close() {
    bridge.dispose();
    ctrl.dispose();
    queue.dispose();
  }
}

Future<_Rig> _open(_FakeApi api, {AppController? app}) async {
  final a = app ?? AppController(store: MemoryLocalStore());
  if (app == null) await a.init();
  final queue = UploadQueue(api, autoRetry: false);
  final ctrl = ShopDetailController(api, queue, _site);
  final bridge = LiveShopBridge(app: a, ctrl: ctrl, userId: 'live-user', userName: 'Vendor');
  await ctrl.load();
  bridge.hydrate();
  return _Rig(a, queue, ctrl, bridge);
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('photos the screens show', () {
    test('the generated 2D / 3D pictures are not site photos of the board', () async {
      final r = await _open(_FakeApi([
        _photo('a'),
        _photo('d', category: 'DRAWING_2D'),
        _photo('v', category: 'VIEW_3D'),
      ]));
      expect([for (final p in r.shop.boards.single.photos) p.id], ['a']);
      r.close();
    });

    test('the real width and height of a server photo are used (1200x900 only when the server does not know them)', () async {
      final r = await _open(_FakeApi([_photo('a', w: 3000, h: 4000), _photo('b', category: 'LEFT_ANGLE')]));
      final photos = {for (final p in r.shop.boards.single.photos) p.id: p};
      expect((photos['a']!.width, photos['a']!.height), (3000, 4000));
      expect((photos['b']!.width, photos['b']!.height), (1200, 900));
      r.close();
    });
  });

  group('a fresh read keeps what lives on the phone only', () {
    test('placement of units 2..n, voice notes, previews, drawing, GSB extras, archive and the photo view survive', () async {
      final r = await _open(_FakeApi([_photo('a')]));
      final b = r.shop.boards.single;
      expect(b.units.length, 2);
      b.units[0].placement = 'typed on the phone'; // unit 1 is the server's value ('Above the door')
      b.units[1].placement = 'Left wall';
      b.voiceNotes = [VoiceNote(id: 'vn1', path: '/x.m4a', durationMs: 1000, createdAt: DateTime(2026))];
      b.drawingPath = '/d.png';
      b.gsbLedSide = 'rear';
      b.answersArchive = {'k': 'v'};
      b.photos.single.gsbView = 'front';

      r.bridge.hydrate(); // what every successful save does

      final again = r.shop.boards.single;
      expect(again.units[0].placement, 'Above the door');
      expect(again.units[1].placement, 'Left wall');
      expect(again.voiceNotes.single.id, 'vn1');
      expect(again.drawingPath, '/d.png');
      expect(again.gsbLedSide, 'rear');
      expect(again.answersArchive, {'k': 'v'});
      expect(again.photos.single.gsbView, 'front');
      r.close();
    });
  });

  group('leaving a shop', () {
    test('detach removes the shop only while the registered link is the closing bridge', () async {
      final api = _FakeApi([]);
      final first = await _open(api);
      final second = await _open(api, app: first.app); // the person came back before the first screen finished closing
      expect(first.app.liveLink(_site), same(second.bridge));
      first.bridge.dispose(); // the late dispose of the OLD screen
      expect(first.app.isLiveShop(_site), isTrue);
      expect(first.app.shop(_site), isNotNull);
      second.bridge.dispose();
      expect(first.app.isLiveShop(_site), isFalse);
      expect(first.app.shop(_site), isNull);
      first.ctrl.dispose();
      first.queue.dispose();
      second.ctrl.dispose();
      second.queue.dispose();
    });

    test('a plain dispose then a fresh open still works (the usual leave and re-enter)', () async {
      final api = _FakeApi([]);
      final first = await _open(api);
      first.close();
      expect(first.app.shop(_site), isNull);
      final again = await _open(api, app: first.app);
      expect(again.shop.boards, isNotEmpty);
      again.close();
    });
  });
}
