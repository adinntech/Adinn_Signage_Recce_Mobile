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

/// One unit per quantity (2026-12-05): a board of quantity 2 is sent with two units, each with its OWN size, installation and answers;
/// a photo and a 2D / 3D picture carry the unit they belong to. Fake API only (no backend, no MongoDB).

const _site = 's1';

Map<String, dynamic> _detail(List<Map<String, dynamic>> items) => {
      'siteId': _site,
      'siteCode': 'SM-1',
      'project': {'id': 'p1', 'code': 'ADN-1', 'name': 'South', 'closed': false},
      'status': 'IN_PROGRESS',
      'editable': true,
      'version': 0,
      'mediaItems': items,
      'photos': <Map<String, dynamic>>[],
      'progress': {'percent': 0, 'required': 0, 'done': 0, 'missing': []},
      'reworks': [],
    };

Map<String, dynamic> get _nlb => {
      'key': 'b1',
      'name': 'NLB Board (Non-Lit Board)',
      'mediaType': 'NLB',
      'seq': 1,
      'mediaCode': 'NLB',
      'installationType': 'shop_fascia',
      'quantity': 2,
      'sided': 'SINGLE',
      'width': 6,
      'height': 4,
      'unit': 'FT',
      'required': <String>[],
    };

class _FakeApi extends RecceApi {
  _FakeApi(this.onServer) : super(Dio());
  List<Map<String, dynamic>> onServer;
  List<Map<String, dynamic>>? sent;

  @override
  Future<ShopDetail> detail(String siteId) async => ShopDetail.fromJson(_detail(onServer));

  @override
  Future<ShopDetail> saveDraft(String siteId, {List<BoardItem>? mediaItems, Installation? installation, String? notes}) async {
    sent = [for (final b in mediaItems!) {...b.toJson(), 'required': <String>[]}];
    onServer = sent!;
    return ShopDetail.fromJson(_detail(onServer));
  }

  @override
  Future<List<RecceVersion>> versions(String siteId) async => const [];
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a board of quantity 2 is saved with two units, each with its own size and installation', () async {
    final api = _FakeApi([_nlb]);
    final app = AppController(store: MemoryLocalStore());
    await app.init();
    final queue = UploadQueue(api, autoRetry: false);
    final ctrl = ShopDetailController(api, queue, _site);
    final bridge = LiveShopBridge(app: app, ctrl: ctrl, userId: 'live-user', userName: 'Vendor');
    await ctrl.load();
    bridge.hydrate();

    final b = app.shop(_site)!.boards.single;
    expect(b.units, hasLength(2));
    b.sizeMode = SizeMode.different;
    b.units[0]
      ..width = 6
      ..height = 4;
    b.units[1]
      ..width = 8
      ..height = 3
      ..installationCode = 'wall_mount';
    await bridge.saveDraft();

    final units = (api.sent!.single['units'] as List).cast<Map<String, dynamic>>();
    expect(units, hasLength(2));
    expect(units.map((u) => u['key']), [b.units[0].id, b.units[1].id]);
    expect(units.map((u) => u['unitNo']), [1, 2]);
    expect([units[0]['width'], units[0]['height']], [6, 4]);
    expect([units[1]['width'], units[1]['height']], [8, 3]);
    expect(units[1]['installationType'], 'wall_mount');
    expect(units[0]['installationType'], 'shop_fascia'); // the board's own installation, as the unit has no override

    bridge.dispose();
    ctrl.dispose();
    queue.dispose();
  });

  test('a unit survives the copy of a board and its JSON', () {
    final b = BoardItem(key: 'b1', quantity: 2, units: [
      BoardUnitItem(key: 'b1_u1', unitNo: 1, width: 6, height: 4, installationType: 'wall_mount', answers: [
        {'key': 'power_available', 'question': 'Power within 5 ft?', 'answer': 'Yes'}
      ]),
      BoardUnitItem(key: 'b1_u2', unitNo: 2, width: 8, height: 3),
    ]);
    final c = b.copy();
    expect(c.units, hasLength(2));
    expect(c.units[0].answers.single['answer'], 'Yes');
    expect(c.units[1].width, 8);
    expect(BoardItem(key: 'b9').toJson().containsKey('units'), isFalse); // an older line sends no units
  });

  test('an upload carries its unit key, and none when the photo has no unit', () {
    final withUnit = UploadItem(id: 'cid-1', siteId: _site, path: '/x.jpg', category: 'SHOP_FRONT', mediaKey: 'b1', unitKey: 'b1_u2');
    expect(withUnit.meta()['unitKey'], 'b1_u2');
    expect(UploadItem.fromJson(withUnit.toJson()).unitKey, 'b1_u2');
    expect(withUnit.copyAs(id: 'cid-2', path: '/y.jpg', category: 'LEFT_SIDE', mediaKey: 'b1').unitKey, 'b1_u2');
    final plain = UploadItem(id: 'cid-3', siteId: _site, path: '/x.jpg', category: 'SHOP_FRONT', mediaKey: 'b1');
    expect(plain.meta().containsKey('unitKey'), isFalse);
    expect(UploadItem.fromJson(plain.toJson()).unitKey, isNull);
  });

  test('the server photo tells its unit', () {
    final p = ShopPhoto.fromJson({'id': 'p1', 'category': 'SHOP_FRONT', 'mediaKey': 'b1', 'unitKey': 'b1_u2'});
    expect(p.unitKey, 'b1_u2');
    expect(ShopPhoto.fromJson({'id': 'p2', 'category': 'SHOP_FRONT', 'mediaKey': 'b1'}).unitKey, isNull);
  });
}
