import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/live_recce/bridge/live_shop_bridge.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/report_marks.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/state/app_controller.dart';

/// The final report PDF goes to the server after a submit: once per version, failure told and retried, nothing sent for newer data.
/// Fake API only (no backend, no network); the server's own storage / retrieval is covered by the backend test.

const _site = 's1';

Map<String, dynamic> _detail({int version = 1, bool editable = false}) => {
      'siteId': _site,
      'siteCode': 'SM-1',
      'project': {'id': 'p1', 'code': 'ADN-1', 'name': 'South', 'closed': false},
      'status': editable ? 'IN_PROGRESS' : 'SUBMITTED',
      'editable': editable,
      'version': version,
      'mediaItems': <Map<String, dynamic>>[],
      'photos': <Map<String, dynamic>>[],
      'progress': {'percent': 0, 'required': 0, 'done': 0, 'missing': []},
      'reworks': [],
    };

class _Api extends RecceApi {
  _Api({this.version = 1, this.editable = false}) : super(Dio());
  int version;
  bool editable;
  final stored = <Map<String, dynamic>>[];
  final uploads = <({int version, Uint8List bytes})>[];
  Object? failUpload;
  bool loseAnswer = false; // the server stored it, the phone never heard

  @override
  Future<ShopDetail> detail(String siteId) async => ShopDetail.fromJson(_detail(version: version, editable: editable));

  @override
  Future<List<Map<String, dynamic>>> reports(String siteId) async => List.of(stored);

  @override
  Future<Map<String, dynamic>> uploadReport(String siteId, Uint8List pdf, {required int versionNo, String scope = 'SHOP', String lang = 'en'}) async {
    if (failUpload != null) throw failUpload!;
    uploads.add((version: versionNo, bytes: pdf));
    final row = {'id': 'r${stored.length + 1}', 'versionNo': versionNo, 'scope': scope, 'lang': lang};
    stored.add(row);
    if (loseAnswer) {
      loseAnswer = false;
      throw StateError('connection reset');
    }
    return row;
  }

  @override
  Future<List<RecceVersion>> versions(String siteId) async => const [];
}

class _Marks implements ReportMarks {
  final m = <String, int>{};
  @override
  Future<int?> get(String siteId) async => m[siteId];
  @override
  Future<void> set(String siteId, int version) async => m[siteId] = version;
  @override
  Future<void> clear(String siteId) async => m.remove(siteId);
}

Uint8List _pdf() => Uint8List.fromList('%PDF-1.4\n${'x' * 100}\n%%EOF\n'.codeUnits);

Future<({_Api api, _Marks marks, LiveShopBridge bridge, ShopDetailController ctrl, UploadQueue queue, List<int> renders})> _rig({
  int version = 1,
  bool editable = false,
  Uint8List? Function()? pdf,
}) async {
  final api = _Api(version: version, editable: editable);
  final app = AppController(store: MemoryLocalStore());
  await app.init();
  final queue = UploadQueue(api, autoRetry: false);
  final ctrl = ShopDetailController(api, queue, _site);
  final marks = _Marks();
  final renders = <int>[];
  final bridge = LiveShopBridge(
    app: app,
    ctrl: ctrl,
    userId: 'u',
    userName: 'Vendor',
    reportMarks: marks,
    renderReport: (siteId) async {
      renders.add(1);
      return (pdf ?? _pdf)()!;
    },
  );
  await ctrl.load();
  bridge.hydrate();
  return (api: api, marks: marks, bridge: bridge, ctrl: ctrl, queue: queue, renders: renders);
}

void _close(dynamic r) {
  r.bridge.dispose();
  r.ctrl.dispose();
  r.queue.dispose();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a submitted version is generated and uploaded once, with its version number; the pending marker is cleared', () async {
    final r = await _rig();
    expect(await r.bridge.syncReport(1), isNull);
    expect(r.api.uploads.single.version, 1);
    expect(String.fromCharCodes(r.api.uploads.single.bytes.sublist(0, 5)), '%PDF-');
    expect(r.marks.m, isEmpty);
    expect(r.bridge.reportStage, isNull);
    _close(r);
  });

  test('when the server already holds that version nothing is generated or uploaded again (retry, reopen, lost answer)', () async {
    final r = await _rig();
    await r.bridge.syncReport(1);
    expect(await r.bridge.syncReport(1), isNull);
    expect(r.renders, hasLength(1));
    expect(r.api.uploads, hasLength(1));

    final lost = await _rig();
    lost.api.loseAnswer = true; // stored, answer lost
    expect(await lost.bridge.syncReport(1), contains('could not be sent'));
    expect(lost.marks.m[_site], 1);
    expect(await lost.bridge.syncReport(1), isNull); // reconciled with what the server holds: no second upload
    expect(lost.api.uploads, hasLength(1));
    expect(lost.api.stored, hasLength(1));
    _close(r);
    _close(lost);
  });

  test('an upload failure is told, the marker stays, and a later try sends it', () async {
    final r = await _rig();
    r.api.failUpload = DioException(requestOptions: RequestOptions(path: '/x'), type: DioExceptionType.connectionError);
    final note = await r.bridge.syncReport(1);
    expect(note, startsWith('Submitted. The report PDF could not be sent'));
    expect(r.marks.m[_site], 1);
    expect(r.api.stored, isEmpty);
    r.api.failUpload = null;
    expect(await r.bridge.syncReport(1), isNull);
    expect(r.api.uploads.single.version, 1);
    expect(r.marks.m, isEmpty);
    _close(r);
  });

  test('bytes that are not a PDF are never uploaded', () async {
    final r = await _rig(pdf: () => Uint8List.fromList(List.filled(200, 0x41)));
    expect(await r.bridge.syncReport(1), contains('invalid'));
    expect(r.api.uploads, isEmpty);
    final empty = await _rig(pdf: () => Uint8List(0));
    expect(await empty.bridge.syncReport(1), contains('invalid'));
    expect(empty.api.uploads, isEmpty);
    _close(r);
    _close(empty);
  });

  test('a report is already being sent: a second call does not start another', () async {
    final r = await _rig();
    final first = r.bridge.syncReport(1);
    expect(await r.bridge.syncReport(1), contains('already being sent'));
    expect(await first, isNull);
    expect(r.api.uploads, hasLength(1));
    _close(r);
  });

  test('reopening: the pending version is sent only while the shop still is that submitted version and has no newer edits', () async {
    final ok = await _rig();
    await ok.marks.set(_site, 1);
    expect(await ok.bridge.retryPendingReport(), isNull);
    expect(ok.api.uploads.single.version, 1);
    expect(ok.marks.m, isEmpty);

    final newer = await _rig(version: 2); // V2 was submitted since: V1's data is gone from the phone
    await newer.marks.set(_site, 1);
    expect(await newer.bridge.retryPendingReport(), isNull);
    expect(newer.api.uploads, isEmpty);

    final editing = await _rig(editable: true); // rework: the vendor may already be changing the draft
    await editing.marks.set(_site, 1);
    await editing.bridge.retryPendingReport();
    expect(editing.api.uploads, isEmpty);

    final none = await _rig(); // nothing pending: never an upload on a plain open
    await none.bridge.retryPendingReport();
    expect(none.api.uploads, isEmpty);
    for (final x in [ok, newer, editing, none]) {
      _close(x);
    }
  });

  test('a bridge without a report renderer (reports off) sends nothing', () async {
    final api = _Api();
    final app = AppController(store: MemoryLocalStore());
    await app.init();
    final queue = UploadQueue(api, autoRetry: false);
    final ctrl = ShopDetailController(api, queue, _site);
    final bridge = LiveShopBridge(app: app, ctrl: ctrl, userId: 'u', userName: 'V');
    await ctrl.load();
    expect(await bridge.syncReport(1), isNull);
    expect(await bridge.retryPendingReport(), isNull);
    expect(api.uploads, isEmpty);
    bridge.dispose();
    ctrl.dispose();
    queue.dispose();
  });
}
