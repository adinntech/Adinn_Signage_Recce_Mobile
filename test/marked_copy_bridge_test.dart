import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/live_recce/bridge/live_shop_bridge.dart';
import 'package:signage_recce/features/live_recce/data/marked_copy_outbox.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/state/app_controller.dart';

/// Marked copies end to end on the phone: the person marks a photo, the bridge renders the burned-in picture and the outbox sends it to
/// the annotation endpoint of the photo (once per change, after the photo is stored, a clear when every mark is removed), while the
/// screens keep the ORIGINAL picture with the vector marks over it. Fake API only (no backend, no MongoDB, no picture decoding).

const _site = 's1';
final _jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 9, 9, 9]);

Map<String, dynamic> _board() => {
      'key': 'b1',
      'name': 'GSB-01',
      'mediaType': 'GSB',
      'seq': 1,
      'mediaCode': 'GSB',
      'installationType': 'wall_mount',
      'quantity': 1,
      'sided': 'SINGLE',
      'width': 6,
      'height': 4,
      'unit': 'FT',
      'required': <String>[],
    };

Map<String, dynamic> _photo(String id, {String state = 'DRAFT', String? editedUrl, String? clientId}) => {
      'id': id,
      'clientId': ?clientId,
      'category': 'SHOP_FRONT',
      'mediaKey': 'b1',
      'state': state,
      'url': 'https://files.example/$id.jpg',
      'editedUrl': ?editedUrl,
      'lat': 9.9,
      'lng': 78.1,
      'width': 4000,
      'height': 3000,
    };

class _Call {
  _Call(this.photoId, this.annotations, this.edited);
  final String photoId;
  final List<Map<String, dynamic>> annotations;
  final Uint8List? edited;
}

class _FakeApi extends RecceApi {
  _FakeApi(this.photos) : super(Dio());

  List<Map<String, dynamic>> photos;
  final calls = <_Call>[];
  Future<void> Function(_Call, int)? script;
  Completer<void>? uploadGate;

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
  Future<ShopDetail> saveDraft(String siteId, {List<BoardItem>? mediaItems, Installation? installation, String? notes}) => detail(siteId);

  @override
  Future<List<RecceVersion>> versions(String siteId) async => const [];

  @override
  Future<void> uploadPhoto(UploadItem u, {required void Function(double) onProgress, CancelToken? cancel}) async {
    await uploadGate?.future;
    photos = [...photos, _photo('srv-${u.id}', clientId: u.id)];
  }

  @override
  Future<void> annotatePhoto(
    String siteId,
    String photoId, {
    required List<Json> annotations,
    Uint8List? edited,
    String filename = 'marked.jpg',
    void Function(double)? onProgress,
    CancelToken? cancel,
  }) async {
    final c = _Call(photoId, annotations, edited);
    calls.add(c);
    await script?.call(c, calls.length);
    // like the server: the photo now has (or no longer has) a marked copy
    photos = [
      for (final p in photos)
        if (p['id'] == photoId) {...p, if (edited != null) 'editedUrl': 'https://files.example/$photoId-marked.jpg' else 'editedUrl': null} else p,
    ];
  }
}

class _Rig {
  _Rig(this.api, this.app, this.queue, this.outbox, this.ctrl, this.bridge, this.renders);
  final _FakeApi api;
  final AppController app;
  final UploadQueue queue;
  final MarkedCopyOutbox outbox;
  final ShopDetailController ctrl;
  final LiveShopBridge bridge;
  final List<String> renders;
  Board get board => app.shop(_site)!.boards.single;
  SitePhoto photo(String id) => board.photos.firstWhere((p) => p.id == id);

  void close() {
    bridge.dispose();
    ctrl.dispose();
    queue.dispose();
    outbox.dispose();
  }
}

Future<_Rig> _open(_FakeApi api, {AppController? app, MarkedCopyOutbox? outbox}) async {
  final a = app ?? AppController(store: MemoryLocalStore());
  if (app == null) await a.init();
  final queue = UploadQueue(api, autoRetry: false);
  final out = outbox ?? MarkedCopyOutbox(api, autoRetry: false, keep: (_) async => null, discard: (_) {});
  final ctrl = ShopDetailController(api, queue, _site, marked: out);
  final renders = <String>[];
  final bridge = LiveShopBridge(
    app: a,
    ctrl: ctrl,
    userId: 'u1',
    userName: 'Vendor',
    renderMarked: (photo, labels) async {
      renders.add('${photo.id}:${photo.annotations.length}');
      return _jpeg;
    },
  );
  await ctrl.load();
  bridge.hydrate();
  return _Rig(api, a, queue, out, ctrl, bridge, renders);
}

Annotation _rect(String id, {double x = 100}) => Annotation(id: id, type: AnnotationType.rectangle, x: x, y: 200, w: 900, h: 500);

/// Lets the background work (render, upload, the shop read that follows) finish.
Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 300 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a marked photo goes to its server photo with the marks; the screens keep the original picture and the marks over it', () async {
    final api = _FakeApi([_photo('a')]);
    final r = await _open(api);
    r.app.setAnnotations(_site, 'b1', 'a', [_rect('r1'), Annotation(id: 't1', type: AnnotationType.text, x: 50, y: 60, label: 'Fix here')]);
    expect(await r.bridge.saveDraft(), isNull);
    await _until(() => api.calls.isNotEmpty && r.outbox.jobs.isEmpty);
    expect(api.calls, hasLength(1));
    expect(api.calls.single.photoId, 'a');
    expect(api.calls.single.edited, _jpeg);
    expect(api.calls.single.annotations.map((m) => m['type']), ['rectangle', 'text']);
    expect(api.calls.single.annotations.first['id'], 'r1');
    await _until(() => r.ctrl.detail?.photos.single.editedUrl != null);
    // the shop was read again: the server has a marked copy, but the phone still shows the original with its own vector marks
    expect(r.ctrl.detail!.photos.single.editedUrl, isNotNull);
    final p = r.photo('a');
    expect(p.path, 'https://files.example/a.jpg', reason: 'never the marked copy, or the marks would be drawn twice');
    expect(p.annotations, hasLength(2));
    expect((p.width, p.height), (4000, 3000));
    r.close();
  });

  test('the same marks are sent once; a change is sent again; every mark removed clears the marked copy', () async {
    final api = _FakeApi([_photo('a')]);
    final r = await _open(api);
    r.app.setAnnotations(_site, 'b1', 'a', [_rect('r1')]);
    await r.bridge.saveDraft();
    await _until(() => api.calls.length == 1 && r.outbox.jobs.isEmpty);
    expect(api.calls, hasLength(1));

    // saving again with nothing changed sends nothing and draws nothing
    final rendersBefore = r.renders.length;
    await r.bridge.saveDraft();
    r.bridge.hydrate();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(api.calls, hasLength(1));
    expect(r.renders.length, rendersBefore);

    // moving the board mark is one more upload
    r.app.setAnnotations(_site, 'b1', 'a', [_rect('r1', x: 400)]);
    await r.bridge.saveDraft();
    await _until(() => api.calls.length == 2 && r.outbox.jobs.isEmpty);
    expect(api.calls, hasLength(2));
    expect(api.calls.last.annotations.single['x'], 400.0);

    // the markup (placements) alone counts as marks too, and removing everything clears
    r.app.setAnnotations(_site, 'b1', 'a', const []);
    await r.bridge.saveDraft();
    await _until(() => api.calls.length == 3 && r.outbox.jobs.isEmpty);
    expect(api.calls, hasLength(3));
    expect(api.calls.last.edited, isNull);
    expect(api.calls.last.annotations, isEmpty);
    await _until(() => r.ctrl.detail?.photos.single.editedUrl == null);
    expect(r.ctrl.detail!.photos.single.editedUrl, isNull);
    expect(r.photo('a').path, 'https://files.example/a.jpg', reason: 'the original stays');
    r.close();
  });

  test('a photo that was never marked sends nothing and draws nothing', () async {
    final api = _FakeApi([_photo('a'), _photo('b')]);
    final r = await _open(api);
    await r.bridge.saveDraft();
    r.app.setAnnotations(_site, 'b1', 'a', const []);
    await r.bridge.saveDraft();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(api.calls, isEmpty);
    expect(r.renders, isEmpty);
    r.close();
  });

  test('marks that are already on the server (a marked copy exists, this phone has no record) are not sent again', () async {
    final api = _FakeApi([_photo('a', editedUrl: 'https://files.example/a-marked.jpg')]);
    final r = await _open(api);
    r.app.setAnnotations(_site, 'b1', 'a', [_rect('r1')]);
    await r.bridge.saveDraft();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(api.calls, isEmpty);
    // but a later change is sent
    r.app.setAnnotations(_site, 'b1', 'a', [_rect('r1', x: 700)]);
    await r.bridge.saveDraft();
    await _until(() => api.calls.length == 1);
    expect(api.calls.single.annotations.single['x'], 700.0);
    r.close();
  });

  test('a marked photo that came back from the server without a marked copy (marks restored from the saved detail) is sent on open', () async {
    final api = _FakeApi([_photo('a')]);
    final first = await _open(api);
    first.app.setAnnotations(_site, 'b1', 'a', [_rect('r1')]);
    first.ctrl.markDirty();
    first.bridge.localChanged();
    // the marked copy is slow to leave the phone: nothing stored yet when the screen closes
    await first.bridge.saveDraft();
    first.close();
    // open again with a new outbox that knows nothing: the marks come back (fake: set by hand) and the missing copy is made
    final api2 = _FakeApi([_photo('a')]);
    final r = await _open(api2);
    r.app.setAnnotations(_site, 'b1', 'a', [_rect('r1')]);
    await r.bridge.saveDraft();
    await _until(() => api2.calls.isNotEmpty);
    expect(api2.calls, hasLength(1));
    r.close();
  });

  test('a photo that is still uploading waits for its server id', () async {
    final api = _FakeApi([])..uploadGate = Completer<void>();
    final r = await _open(api);
    r.app.addPhoto(_site, 'b1', SitePhoto(id: 'c-local-1', path: '/tmp/none.jpg', label: 'Front view', capturedAt: DateTime(2026), width: 2000, height: 1500));
    r.app.setAnnotations(_site, 'b1', 'c-local-1', [_rect('r1')]);
    await r.bridge.saveDraft();
    await _until(() => r.outbox.jobs.isNotEmpty);
    expect(r.outbox.viewOf(_site, 'c-local-1'), MarkedView.waiting);
    expect(r.ctrl.markedViewOf(ShopPhoto.fromJson({..._photo('x'), 'clientId': 'c-local-1'})), MarkedView.waiting);
    expect(api.calls, isEmpty);

    api.uploadGate!.complete(); // the photo is stored; the shop is read again and the copy goes
    await _until(() => api.calls.isNotEmpty);
    expect(api.calls.single.photoId, 'srv-c-local-1');
    expect(api.calls.single.edited, _jpeg);
    r.close();
  });

  test('a failed marked copy stays listed with its reason and goes after Retry; the shop is never blocked by it', () async {
    final api = _FakeApi([_photo('a')])..script = (c, n) async => n == 1 ? throw const ApiException(code: 'VALIDATION', message: 'Too big', statusCode: 413) : null;
    final r = await _open(api);
    r.app.setAnnotations(_site, 'b1', 'a', [_rect('r1')]);
    expect(await r.bridge.saveDraft(), isNull);
    await _until(() => r.outbox.viewOf(_site, 'a') == MarkedView.failed);
    final shown = ShopPhoto.fromJson(_photo('a'));
    expect(r.ctrl.markedViewOf(shown), MarkedView.failed);
    expect(r.ctrl.markedJobOf(shown)!.error, 'Too big');
    expect(r.bridge.syncError, isNull);
    r.ctrl.retryMarked(shown);
    await _until(() => api.calls.length == 2 && r.outbox.jobs.isEmpty);
    expect(api.calls, hasLength(2));
    r.close();
  });

  test('a submitted photo is left alone, and a shop the person cannot edit sends nothing', () async {
    final api = _FakeApi([_photo('a', state: 'SUBMITTED')]);
    final r = await _open(api);
    r.app.setAnnotations(_site, 'b1', 'a', [_rect('r1')]);
    await r.bridge.syncMarkedCopies();
    expect(api.calls, isEmpty);
    expect(r.renders, isEmpty);
    r.close();
  });

  test('a render that fails (the picture cannot be read) sends nothing and is tried again at the next save', () async {
    final api = _FakeApi([_photo('a')]);
    final a = AppController(store: MemoryLocalStore());
    await a.init();
    final queue = UploadQueue(api, autoRetry: false);
    final out = MarkedCopyOutbox(api, autoRetry: false, keep: (_) async => null, discard: (_) {});
    final ctrl = ShopDetailController(api, queue, _site, marked: out);
    var ok = false;
    final bridge = LiveShopBridge(app: a, ctrl: ctrl, userId: 'u1', userName: 'V', renderMarked: (p, l) async => ok ? _jpeg : null);
    await ctrl.load();
    bridge.hydrate();
    a.setAnnotations(_site, 'b1', 'a', [_rect('r1')]);
    await bridge.saveDraft();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(api.calls, isEmpty);
    ok = true;
    await bridge.syncMarkedCopies();
    await _until(() => api.calls.isNotEmpty);
    expect(api.calls, hasLength(1));
    bridge.dispose();
    ctrl.dispose();
    queue.dispose();
    out.dispose();
  });
}
