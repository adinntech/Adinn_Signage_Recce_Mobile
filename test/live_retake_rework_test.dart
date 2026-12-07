import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/submit_validator.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';

/// Reported 2026-12-07: a rework resubmit showed "Replace the Front view the reviewer marked" four times and
/// "Installation not answered: Ladder, ..." for a board-wise shop that never had the shop-level list.
Map<String, dynamic> _photo(String id, String mk, String uk, {int no = 1, String state = 'SUBMITTED', String? replaces}) =>
    {'id': id, 'category': 'SHOP_FRONT', 'state': state, 'mediaKey': mk, 'unitKey': uk, 'angleNo': no, 'replaces': ?replaces, 'review': {'status': 'PENDING'}};
Map<String, dynamic> _rw(String id, List<String> photoIds) => {
      'id': id, 'versionNo': 1, 'stage': 'CS', 'kind': 'REWORK', 'status': 'OPEN',
      'items': [for (final p in photoIds) {'id': 'i-$p', 'type': 'REPLACE_PHOTO', 'category': 'SHOP_FRONT', 'photo': p, 'mediaKey': 'b1', 'resolved': false}],
    };

class _Api extends RecceApi {
  _Api(this.json) : super(Dio());
  final Map<String, dynamic> json;
  @override
  Future<ShopDetail> detail(String siteId) async => ShopDetail.fromJson(json);
  @override
  Future<List<RecceVersion>> versions(String siteId) async => const [];
}

void main() {
  test('one rejected photo named by two requests (CS + OPS) is ONE requirement; two distinct photos are two, each board-specific', () {
    final photos = [ShopPhoto.fromJson(_photo('p1', 'b1', 'b1-u1', no: 2)), ShopPhoto.fromJson(_photo('p2', 'b1', 'b1-u2'))];
    final reworks = [ReworkEntry.fromJson(_rw('r1', ['p1'])), ReworkEntry.fromJson(_rw('r2', ['p1', 'p2']))];
    final out = unansweredRework(reworks, photos, boardLabels: {'b1': 'GSB-01'});
    expect(out, hasLength(2));
    expect(out.first, startsWith('GSB-01 — Front view'));
    expect(out.first, isNot(contains('b1-u1'))); // internal unit keys are not shown
    expect(out.first, contains('#2'));
    expect(out.toSet(), hasLength(2));
  });

  test('a replacement draft that names the rejected photo answers it; an unrelated extra photo of the same angle does not', () {
    final extra = ShopPhoto.fromJson(_photo('x', 'b1', 'b1-u1', state: 'DRAFT'));
    final rep = ShopPhoto.fromJson(_photo('n', 'b1', 'b1-u1', state: 'DRAFT', replaces: 'p1'));
    final old = ShopPhoto.fromJson(_photo('p1', 'b1', 'b1-u1'));
    final reworks = [ReworkEntry.fromJson(_rw('r1', ['p1']))];
    expect(unansweredRework(reworks, [old, extra]), hasLength(1));
    expect(unansweredRework(reworks, [old, extra, rep]), isEmpty);
  });

  test('the Retake link (replacesId) survives a restart of the phone draft', () {
    final p = SitePhoto(id: 'l1', path: '/x.jpg', label: 'Front view', capturedAt: DateTime(2026), width: 1, height: 1, replacesId: 'p1');
    expect(SitePhoto.fromJson(p.toJson()).replacesId, 'p1');
    expect(SitePhoto.fromJson(SitePhoto(id: 'l2', path: '/y.jpg', label: 'F', capturedAt: DateTime(2026), width: 1, height: 1).toJson()).replacesId, isNull);
  });

  test('after V1, a board-wise installation shop is not asked the old shop-level Ladder / Crane list again', () async {
    final json = {
      'siteId': 's1', 'shopName': 'S', 'status': 'REWORK_REQUIRED', 'editable': true, 'version': 1, 'project': {'id': 'p', 'code': 'P'},
      'mediaItems': [{'key': 'b1', 'name': 'GSB', 'mediaType': 'GSB', 'mediaCode': 'GSB', 'seq': 1, 'quantity': 1, 'width': 4, 'height': 5, 'unit': 'FT'}],
      'installation': null, 'photos': [], 'reworks': [],
    };
    final api = _Api(json);
    final ctrl = ShopDetailController(api, UploadQueue(api, autoRetry: false), 's1');
    await ctrl.load();
    expect(ctrl.installationsOf(ctrl.boards.first), isNotEmpty); // the board carries its own installation requirement
    expect(ctrl.problems().where((p) => p.startsWith('Installation not answered')), isEmpty);
    ctrl.dispose();
  });
}
