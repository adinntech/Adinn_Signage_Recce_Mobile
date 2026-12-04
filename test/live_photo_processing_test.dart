import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';

/// "Photo not found" right after an upload: the phone's copy was deleted the moment the upload ended, while the shop read that lists
/// the stored photo had not arrived yet. The copy is now kept ("processing") until the shop read carries the photo. Fake data only.

class _Api extends RecceApi {
  _Api() : super(Dio());

  /// What the next shop read lists: empty until the test says the server "has" the photo.
  final List<Map<String, Object?>> photos = [];

  @override
  Future<ShopDetail> detail(String siteId) async => ShopDetail.fromJson({
        'siteId': 's1',
        'siteCode': 'SM-1',
        'project': {'id': 'p1', 'code': 'ADN-1', 'name': 'South', 'closed': false},
        'status': 'IN_PROGRESS',
        'editable': true,
        'version': 0,
        'mediaItems': [
          {'key': 'b1', 'name': 'GSB', 'mediaType': 'GSB', 'seq': 1, 'quantity': 1, 'width': 6, 'height': 4, 'unit': 'FT', 'required': <String>[]},
        ],
        'photos': photos,
        'progress': {'percent': 0, 'required': 0, 'done': 0, 'missing': []},
        'reworks': [],
      });

  @override
  Future<void> uploadPhoto(UploadItem u, {required void Function(double) onProgress, CancelToken? cancel}) async {
    onProgress(1);
  }

  @override
  Future<List<RecceVersion>> versions(String siteId) async => const [];
}

UploadItem _item(String id, String path, {String category = 'SHOP_FRONT'}) => UploadItem(
      id: id,
      siteId: 's1',
      path: path,
      category: category,
      mediaKey: 'b1',
      capturedAt: DateTime.utc(2026, 12, 3),
      lat: 13.0,
      lng: 80.0,
      accuracy: 8,
    );

void main() {
  late Directory dir;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    dir = await Directory.systemTemp.createTemp('processing');
  });
  tearDown(() => dir.delete(recursive: true));

  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 50));

  test('after the upload the phone copy stays until the shop read lists the photo', () async {
    final api = _Api();
    final queue = UploadQueue(api, autoRetry: false);
    final ctrl = ShopDetailController(api, queue, 's1');
    addTearDown(ctrl.dispose);
    await ctrl.load();
    final file = File('${dir.path}/a.jpg')..writeAsBytesSync([1, 2, 3]);

    queue.add(_item('client-aaaa-1111', file.path));
    await settle();

    expect(ctrl.pending, isEmpty, reason: 'uploaded');
    expect(ctrl.syncing.map((u) => u.id), ['client-aaaa-1111'], reason: 'processing: stored, not listed yet');
    expect(file.existsSync(), isTrue, reason: 'the picture can still be opened');

    // The shop read now lists the photo with its picture link (by its client id).
    api.photos.add({'id': 'srv1', 'clientId': 'client-aaaa-1111', 'category': 'SHOP_FRONT', 'state': 'DRAFT', 'mediaKey': 'b1', 'lat': 13.0, 'lng': 80.0, 'url': 'http://host/a.jpg'});
    await ctrl.refresh();

    expect(ctrl.syncing, isEmpty);
    expect(file.existsSync(), isFalse, reason: 'the remote picture takes over; our copy is released');
  });

  test('a shop read that does not list the photo yet keeps the copy', () async {
    final api = _Api();
    final queue = UploadQueue(api, autoRetry: false);
    final ctrl = ShopDetailController(api, queue, 's1');
    addTearDown(ctrl.dispose);
    await ctrl.load();
    final file = File('${dir.path}/b.jpg')..writeAsBytesSync([1, 2, 3]);
    queue.add(_item('client-bbbb-2222', file.path));
    await settle();

    await ctrl.refresh(); // the server list is still empty
    expect(ctrl.syncing, hasLength(1));
    expect(file.existsSync(), isTrue);
  });

  test('two photos of the same angle are two uploads with their own ids (nothing replaces anything)', () async {
    final api = _Api();
    final queue = UploadQueue(api, autoRetry: false);
    final ctrl = ShopDetailController(api, queue, 's1');
    addTearDown(ctrl.dispose);
    await ctrl.load();
    final f1 = File('${dir.path}/c1.jpg')..writeAsBytesSync([1]);
    final f2 = File('${dir.path}/c2.jpg')..writeAsBytesSync([2]);
    queue.add(_item('client-cccc-0001', f1.path));
    queue.add(_item('client-cccc-0002', f2.path));
    await settle();
    expect(ctrl.syncing.map((u) => u.category).toSet(), {'SHOP_FRONT'});
    expect(ctrl.syncing.map((u) => u.id).toSet(), {'client-cccc-0001', 'client-cccc-0002'});
  });

  test('signing out deletes every kept copy', () async {
    final api = _Api();
    final queue = UploadQueue(api, autoRetry: false);
    final file = File('${dir.path}/d.jpg')..writeAsBytesSync([1]);
    queue.add(_item('client-dddd-3333', file.path));
    await settle();
    expect(file.existsSync(), isTrue);
    await queue.clearAll();
    expect(file.existsSync(), isFalse);
    expect(queue.syncingForShop('s1'), isEmpty);
  });
}
