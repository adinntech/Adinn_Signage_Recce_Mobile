import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/live_recce/bridge/board_details_codec.dart';
import 'package:signage_recce/features/live_recce/bridge/live_shop_bridge.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/state/app_controller.dart';

/// "Choose the installation type" shown at Review & Submit although every board had its installation (2026-12-07). The board editor
/// keeps "Different installations" on each physical board and "Other" on the phone only, while the submit check read only the line's
/// code. Driven through the real editor actions (AppController) and the real bridge; fake API only (no backend, no MongoDB).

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

/// An NLB Single Side line of [qty] boards with no installation chosen yet.
Map<String, dynamic> _nlb(int qty) => {
      'key': 'b1',
      'name': 'NLB Board (Non-Lit Board)',
      'mediaType': 'NLB',
      'seq': 1,
      'mediaCode': 'NLB',
      'quantity': qty,
      'sided': 'SINGLE',
      'width': 6,
      'height': 4,
      'unit': 'FT',
      'required': <String>[],
    };

class _FakeApi extends RecceApi {
  _FakeApi(this.onServer, {this.dropUnits = false}) : super(Dio());
  List<Map<String, dynamic>> onServer;
  List<Map<String, dynamic>>? sent;

  /// An older server: its shop answer carries no `units` (the real cause of the reported error: the phone re-read the shop after a save
  /// and lost each board's own installation).
  final bool dropUnits;

  @override
  Future<ShopDetail> detail(String siteId) async => ShopDetail.fromJson(_detail(onServer));

  @override
  Future<ShopDetail> saveDraft(String siteId, {List<BoardItem>? mediaItems, Installation? installation, String? notes}) async {
    sent = [for (final b in mediaItems!) {...b.toJson(), 'required': <String>[]}];
    onServer = dropUnits ? [for (final b in sent!) {...b}..remove('units')] : sent!;
    return ShopDetail.fromJson(_detail(onServer));
  }

  @override
  Future<List<RecceVersion>> versions(String siteId) async => const [];
}

typedef _Rig = ({_FakeApi api, AppController app, UploadQueue queue, ShopDetailController ctrl, LiveShopBridge bridge, Board board});

Future<_Rig> _rig(int qty, {bool dropUnits = false}) async {
  final api = _FakeApi([_nlb(qty)], dropUnits: dropUnits);
  final app = AppController(store: MemoryLocalStore());
  await app.init();
  final queue = UploadQueue(api, autoRetry: false);
  final ctrl = ShopDetailController(api, queue, _site);
  final bridge = LiveShopBridge(app: app, ctrl: ctrl, userId: 'live-user', userName: 'Vendor');
  await ctrl.load();
  bridge.hydrate();
  return (api: api, app: app, queue: queue, ctrl: ctrl, bridge: bridge, board: app.shop(_site)!.boards.single);
}

void _close(_Rig r) {
  r.bridge.dispose();
  r.ctrl.dispose();
  r.queue.dispose();
}

/// The installation lines of the submit check (the reported message and its board-specific form).
List<String> _installLines(ShopDetailController c) => c.problems().where((p) => p.contains('installation type')).toList();

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('scenario A: quantity 1 with Wall Mount passes the installation check', () async {
    final r = await _rig(1);
    expect(r.app.setSameInstallation(_site, r.board, 'wall_mount'), isTrue);
    await r.bridge.saveDraft();
    expect(_installLines(r.ctrl), isEmpty);
    _close(r);
  });

  test('scenario A (negative): quantity 1 with nothing chosen is still blocked', () async {
    final r = await _rig(1);
    await r.bridge.saveDraft();
    expect(_installLines(r.ctrl), ['choose the installation type']);
    _close(r);
  });

  test('scenarios B / C: same installation, same or different sizes: both boards resolve the shared code', () async {
    for (final different in [false, true]) {
      final r = await _rig(2);
      if (different) {
        r.board.sizeMode = SizeMode.different;
        r.board.units[0]
          ..width = 6
          ..height = 4;
        r.board.units[1]
          ..width = 3
          ..height = 2;
      }
      expect(r.app.setSameInstallation(_site, r.board, 'wall_mount'), isTrue);
      await r.bridge.saveDraft();
      expect(_installLines(r.ctrl), isEmpty, reason: 'different sizes: $different');
      expect((r.api.sent!.single['units'] as List).map((u) => (u as Map)['installationType']), ['wall_mount', 'wall_mount']);
      _close(r);
    }
  });

  test('scenarios D / E: different installations (the line holds none) pass; this is the reported false error', () async {
    for (final different in [false, true]) {
      final r = await _rig(2);
      if (different) {
        r.board.sizeMode = SizeMode.different;
        r.board.units[1]
          ..width = 3
          ..height = 2;
      }
      expect(r.app.setUnitInstallation(_site, r.board, r.board.units[0], 'wall_mount'), isTrue);
      expect(r.app.setUnitInstallation(_site, r.board, r.board.units[1], 'shop_fascia'), isTrue);
      expect(r.board.installationCode, isNull); // the editor keeps them per board only
      await r.bridge.saveDraft();
      expect(r.api.sent!.single.containsKey('installationType'), isFalse);
      expect((r.api.sent!.single['units'] as List).map((u) => (u as Map)['installationType']), ['wall_mount', 'shop_fascia']);
      expect(_installLines(r.ctrl), isEmpty, reason: 'different sizes: $different');
      _close(r);
    }
  });

  test('EXACT REPORT: 2 boards, 6x4 Shop Fascia + 5x4 Wall Mount, different sizes / installations, server answer without units', () async {
    final r = await _rig(2, dropUnits: true);
    r.board.sizeMode = SizeMode.different;
    r.board.units[0]
      ..width = 6
      ..height = 4;
    r.board.units[1]
      ..width = 5
      ..height = 4;
    expect(r.app.setUnitInstallation(_site, r.board, r.board.units[0], 'shop_fascia'), isTrue);
    expect(r.app.setUnitInstallation(_site, r.board, r.board.units[1], 'wall_mount'), isTrue);
    await r.bridge.saveDraft(); // the shop is re-read from the (unit-less) answer
    expect(r.ctrl.boards.first.units, isEmpty); // proves the server copy lost the units
    expect(_installLines(r.ctrl), isEmpty);
    final now = r.app.shop(_site)!.boards.single;
    expect([now.installationOf(now.units[0]), now.installationOf(now.units[1])], ['shop_fascia', 'wall_mount']);
    expect(now.areaSqFt, 44);
    // Board 02 genuinely without a code: still blocked (the phone's own copy decides)
    now.units[1].installationCode = null;
    expect(_installLines(r.ctrl), ['choose the installation type']);
    _close(r);
  });

  test('scenario F: board 02 not selected stays incomplete, named; board 01\'s code is never copied to it', () async {
    final r = await _rig(2);
    expect(r.app.setUnitInstallation(_site, r.board, r.board.units[0], 'wall_mount'), isTrue);
    await r.bridge.saveDraft();
    expect(_installLines(r.ctrl), ['choose the installation type for NLB Board (Non-Lit Board) 02']);
    expect(r.board.units[1].installationCode, isNull);
    expect((r.api.sent!.single['units'] as List)[1] as Map, isNot(contains('installationType')));
    _close(r);
  });

  test('switching Different -> Same resolves the shared code for both; Same -> Different needs each board again', () async {
    final r = await _rig(2);
    expect(r.app.setUnitInstallation(_site, r.board, r.board.units[0], 'wall_mount'), isTrue);
    expect(r.app.setSameInstallation(_site, r.board, 'shop_fascia'), isTrue); // clears the overrides
    await r.bridge.saveDraft();
    expect(_installLines(r.ctrl), isEmpty);
    expect(r.board.units.every((u) => u.installationCode == null), isTrue);
    _close(r);
  });

  test('Other installation with a description (same for all, or on one board) counts; without one it does not', () async {
    final all = await _rig(2);
    expect(all.app.setCustomInstallationForAll(_site, all.board, CustomSpec(text: 'Hook on the ceiling beam')), isTrue);
    await all.bridge.saveDraft();
    expect(all.api.sent!.single.containsKey('installationType'), isFalse); // the server has no "Other" code
    expect(_installLines(all.ctrl), isEmpty);
    _close(all);

    final mixed = await _rig(2);
    expect(mixed.app.setUnitInstallation(_site, mixed.board, mixed.board.units[0], 'wall_mount'), isTrue);
    expect(mixed.app.setCustomInstallationForUnit(_site, mixed.board, mixed.board.units[1], CustomSpec(text: 'Clamp on the railing')), isTrue);
    await mixed.bridge.saveDraft();
    expect(_installLines(mixed.ctrl), isEmpty);
    // An Other code without any description is not a chosen installation (the editor never saves one; a damaged copy must not pass).
    final now = mixed.app.shop(_site)!.boards.single; // the board as the bridge shows it after the save
    expect(SignageCatalog.isOtherInstallation(now.installationOf(now.units[1])), isTrue);
    now.units[1].customInstallation = null;
    expect(_installLines(mixed.ctrl), ['choose the installation type for NLB Board (Non-Lit Board) 02']);
    _close(mixed);
  });

  test('"Same installation: Other" survives a fresh read of the saved detail (app restart)', () {
    final b = Board(id: 'b1', name: 'NLB-01', mediaCode: SignageCatalog.nlb, width: 6, height: 4, quantity: 2, installationCode: SignageCatalog.otherInstallation);
    for (final u in b.units) {
      u.customInstallation = CustomSpec(text: 'Hook on the ceiling beam');
    }
    final saved = encodeBoardDetails(b);
    final fresh = Board(id: 'b1', name: 'NLB-01', mediaCode: SignageCatalog.nlb, width: 6, height: 4, quantity: 2);
    applyBoardDetails(fresh, saved);
    expect(fresh.installationCode, SignageCatalog.otherInstallation);
    expect(fresh.units.every((u) => u.customInstallation?.isValid ?? false), isTrue);
    // A server code chosen since (eg by another device) is never replaced by the stored Other.
    final changed = Board(id: 'b1', name: 'NLB-01', mediaCode: SignageCatalog.nlb, width: 6, height: 4, quantity: 2, installationCode: 'wall_mount');
    applyBoardDetails(changed, saved);
    expect(changed.installationCode, 'wall_mount');
    // A standard installation leaves no flag behind.
    final std = encodeBoardDetails(Board(id: 'b2', name: 'NLB-02', mediaCode: SignageCatalog.nlb, quantity: 1, installationCode: 'wall_mount'));
    expect(((std['data'] as Map)['extras'] as Map).containsKey('otherInstallation'), isFalse);
  });
}
