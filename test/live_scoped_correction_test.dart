import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/board/board_editor_screen.dart';
import 'package:signage_recce/features/live_recce/bridge/live_shop_bridge.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/features/live_recce/presentation/versions_section.dart';
import 'package:signage_recce/features/shop/rework_ui.dart';
import 'package:signage_recce/state/app_controller.dart';

/// Scoped correction (2026-12-07): the shop is under review (locked), a reviewer rejected one photo; the server names exactly that photo in
/// `correction` and the phone may replace only it. Fake API only (no backend): the lock itself is proven by the backend tests.

Map<String, dynamic> _photo(String id, {bool flagged = false}) => {
      'id': id,
      'category': 'SHOP_FRONT',
      'state': 'SUBMITTED',
      'mediaKey': 'b1',
      'unitKey': id == 'p-ss01' ? 'b1-u1' : 'b1-u2',
      'version': 1,
      'lat': 9.9,
      'lng': 78.1,
      'gpsAccuracy': 8.0,
      'gpsVerified': true,
      'url': 'http://host/$id.jpg',
      'review': {
        'status': flagged ? 'REWORK_REQUIRED' : 'PENDING',
        'openRework': flagged ? {'reworkId': 'rw1', 'itemId': 'it1', 'note': 'Wrong angle', 'stage': 'CS', 'stageLabel': 'Client Servicing', 'requestedBy': 'Vignesh', 'rejected': true} : null,
      },
    };

Map<String, dynamic> _detail({required bool correction}) => {
      'siteId': 's1',
      'siteCode': 'S-1',
      'shopName': 'Iruvar Paintings & Hardware',
      'project': {'id': 'p1', 'code': 'ADN-1', 'name': 'South', 'closed': false},
      'status': 'SUBMITTED',
      'rawStatus': 'UNDER_REVIEW',
      'editable': false,
      'version': 1,
      'mediaItems': [
        {'key': 'b1', 'name': 'GSB', 'mediaType': 'GSB', 'seq': 1, 'quantity': 2, 'width': 6, 'height': 4, 'unit': 'FT'},
      ],
      'photos': [_photo('p-ss01', flagged: correction), _photo('p-ss02')],
      'progress': {'percent': 100, 'required': 0, 'done': 0, 'missing': []},
      'correction': correction
          ? {
              'targets': [
                {
                  'reworkId': 'rw1',
                  'mediaKey': 'b1',
                  'unitKey': 'b1-u1',
                  'unitId': 'SS-01',
                  'stage': 'CS',
                  'version': 1,
                  'photos': [
                    {'photoId': 'p-ss01', 'category': 'SHOP_FRONT', 'reason': 'Wrong angle'},
                  ],
                },
              ],
            }
          : null,
      'reworks': correction
          ? [
              {
                'id': 'rw1',
                'versionNo': 1,
                'stage': 'CS',
                'stageLabel': 'Client Servicing',
                'kind': 'REWORK',
                'status': 'OPEN',
                'instructions': 'SS-01: Wrong angle',
                'requestedBy': 'Vignesh',
                'items': [
                  {'id': 'it1', 'type': 'REPLACE_PHOTO', 'category': 'SHOP_FRONT', 'mediaKey': 'b1', 'photo': 'p-ss01', 'note': 'Wrong angle', 'rejected': true, 'resolved': false},
                ],
              },
            ]
          : [],
    };

class _Api extends RecceApi {
  _Api() : super(Dio());
  bool correction = true;
  int sent = 0;
  @override
  Future<ShopDetail> detail(String siteId) async {
    final j = _detail(correction: correction);
    if (withDraft) (j['photos'] as List).add({..._photo('p-new'), 'state': 'DRAFT', 'replaces': 'p-ss01', 'unitKey': 'b1-u1'});
    if (measure && correction) {
      (((j['correction'] as Map)['targets'] as List).first as Map)['fields'] = [{'field': 'width', 'reason': 'Width wrong'}];
      (((j['correction'] as Map)['targets'] as List).first as Map)['measurement'] = {'width': 6, 'height': 4, 'unit': 'FT'};
    }
    return ShopDetail.fromJson(j);
  }
  @override
  Future<List<RecceVersion>> versions(String siteId) async => const [];
  String? lastUnitKey;
  bool measure = false;
  bool withDraft = false;
  ({double? w, double? h})? saved;
  @override
  Future<ShopDetail> saveCorrectionMeasurement(String siteId, String unitKey, {double? width, double? height, String? unit}) async {
    saved = (w: width, h: height);
    return detail(siteId);
  }
  @override
  Future<ShopDetail> submitCorrection(String siteId, {String? unitKey}) async {
    lastUnitKey = unitKey;
    sent++;
    correction = false;
    return ShopDetail.fromJson(_detail(correction: false));
  }
}

typedef _Rig = ({_Api api, AppController app, LiveShopBridge bridge, ShopDetailController ctrl, UploadQueue queue});

Future<_Rig> _rig() async {
  final api = _Api();
  final app = AppController(store: MemoryLocalStore());
  await app.init();
  final queue = UploadQueue(api, autoRetry: false);
  final ctrl = ShopDetailController(api, queue, 's1');
  final bridge = LiveShopBridge(app: app, ctrl: ctrl, userId: 'live-user', userName: 'Vendor');
  await ctrl.load();
  bridge.hydrate();
  return (api: api, app: app, bridge: bridge, ctrl: ctrl, queue: queue);
}

void _close(_Rig r) {
  r.bridge.dispose();
  r.ctrl.dispose();
  r.queue.dispose();
}

ShopSummary _shop(String id, String status, {int boards = 0, int items = 0}) =>
    ShopSummary.fromJson({'siteId': id, 'projectId': 'p1', 'projectCode': 'P', 'projectName': 'N', 'siteCode': id, 'status': status, 'correction': {'boards': boards, 'items': items}});

void main() {
  group('unit versions', unitVersionTests);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the server names the rejected photo: only it may be replaced, the shop stays locked, other photos are not touched', () async {
    final r = await _rig();
    expect(r.ctrl.detail!.editable, isFalse);
    expect(r.ctrl.canEdit, isFalse); // nothing was unlocked
    expect(r.ctrl.inCorrection, isTrue);
    final photos = r.ctrl.detail!.photos;
    expect(r.ctrl.canCorrectPhoto(photos.firstWhere((p) => p.id == 'p-ss01')), isTrue);
    expect(r.ctrl.canCorrectPhoto(photos.firstWhere((p) => p.id == 'p-ss02')), isFalse);
    expect(r.app.inCorrection('s1'), isTrue);
    expect(r.app.correctionIdsOf('s1'), {'p-ss01'});
    _close(r);
  });

  test('no correction in the answer: nothing is editable and no id is exposed', () async {
    final r = await _rig();
    r.api.correction = false;
    await r.ctrl.load();
    r.bridge.hydrate();
    expect(r.ctrl.inCorrection, isFalse);
    expect(r.app.inCorrection('s1'), isFalse);
    expect(r.app.correctionIdsOf('s1'), isEmpty);
    _close(r);
  });

  test('send correction goes to the server once; the refreshed shop has no open correction', () async {
    final r = await _rig();
    final out = await r.app.submitCorrection('s1');
    expect(out!.problems, isEmpty);
    expect(r.api.sent, 1);
    expect(r.ctrl.inCorrection, isFalse);
    expect(r.app.inCorrection('s1'), isFalse);
    // a repeat finds nothing to send (the server would refuse it too)
    final again = await r.app.submitCorrection('s1');
    expect(again!.problems, isNotEmpty);
    expect(r.api.sent, 1);
    _close(r);
  });

  test('counts stay apart and the Rework filter includes a shop still under review', () {
    final a = _shop('a', 'UNDER_REVIEW', boards: 2, items: 3);
    final b = _shop('b', 'SUBMITTED');
    final c = _shop('c', 'UNDER_REVIEW', boards: 1, items: 1);
    final g = ProjectGroup(projectId: 'p1', code: 'P', name: 'N', shops: [a, b]);
    expect([g.correctionShops, g.correctionBoards, g.correctionItems], [1, 2, 3]); // one shop, two boards, three photos
    expect(ProjectGroup(projectId: 'p1', code: 'P', name: 'N', shops: [a, c]).correctionShops, 2);
    expect(ShopFilter.rework.matchesShop(a), isTrue);
    expect(ShopFilter.rework.matchesShop(b), isFalse);
    expect(ShopFilter.submitted.matchesShop(a), isTrue); // still counted where it was
    expect(ShopFilter.all.matchesShop(b), isTrue);
  });

  Future<void> pumpBar(WidgetTester t, _Rig r, String unitKey) => t.pumpWidget(ChangeNotifierProvider<AppController>.value(
        value: r.app,
        child: MaterialApp(theme: AppTheme.light(), home: Scaffold(body: SingleChildScrollView(child: BoardCorrectionBar(shopId: 's1', unitKey: unitKey)))),
      ));

  testWidgets('board-wise Submit Rework: photo-only board shows no measurement fields, sends only this board after confirmation', (t) async {
    final r = await _rig();
    await pumpBar(t, r, 'b1-u1');
    expect(find.byKey(const Key('corr_width')), findsNothing);
    await t.tap(find.byKey(const Key('board_submit_rework')));
    await t.pumpAndSettle();
    expect(r.api.sent, 0);
    await t.tap(find.text('Submit Rework').last);
    await t.pumpAndSettle();
    expect(r.api.sent, 1);
    expect(r.api.lastUnitKey, 'b1-u1');
    _close(r);
  });

  testWidgets('a board without correction (SS-02) shows no bar at all', (t) async {
    final r = await _rig();
    await pumpBar(t, r, 'b1-u2');
    expect(find.byKey(const Key('board_submit_rework')), findsNothing);
    _close(r);
  });

  testWidgets('measurement rework on width only: only the width field is open, saving sends width and nothing else', (t) async {
    final r = await _rig();
    r.api.measure = true;
    await r.ctrl.load();
    r.bridge.hydrate();
    await pumpBar(t, r, 'b1-u1');
    await t.pump();
    expect(find.byKey(const Key('corr_width')), findsOneWidget);
    expect(find.byKey(const Key('corr_height')), findsNothing);
    await t.enterText(find.byKey(const Key('corr_width')), '7.5');
    await t.tap(find.byKey(const Key('corr_save_measure')));
    await t.pumpAndSettle();
    expect(r.api.saved, (w: 7.5, h: null));
    _close(r);
  });

  test('a rejected photo with a saved replacement is not shown twice: the replacement takes its place, the count stays the same', () async {
    final r = await _rig();
    List<String> ids() => [for (final p in r.app.shop('s1')!.boards.firstWhere((b) => b.id == 'b1').photos) p.id];
    expect(ids(), ['p-ss01', 'p-ss02']);
    r.api.withDraft = true;
    await r.ctrl.load();
    r.bridge.hydrate();
    expect(ids(), ['p-new', 'p-ss02']); // same slot, no extra photo, the old one stays on the server (history)
    expect(r.ctrl.detail!.photos.map((p) => p.id), contains('p-ss01'));
    _close(r);
  });

  test('Site Photos popup and Chat sheet share one retake target: the exact flagged server photo, only when the server allows it', () async {
    final r = await _rig();
    final t = r.app.retakeTarget('s1', 'p-ss01');
    expect(t, isNotNull);
    expect(t!.$2.id, 'p-ss01');
    expect(identical(t.$1, r.ctrl), isTrue); // the same controller the Chat rework sheet replaces through
    expect(r.app.retakeTarget('s1', 'p-ss02'), isNull); // not flagged
    expect(r.app.retakeTarget('s1', 'nope'), isNull); // forged id
    r.api.correction = false;
    await r.ctrl.load();
    expect(r.app.retakeTarget('s1', 'p-ss01'), isNull); // rework resolved: no retake
    _close(r);
  });

  testWidgets('the shop shows the correction card; Send correction asks first and sends only after the confirmation', (t) async {
    final r = await _rig();
    await t.pumpWidget(ChangeNotifierProvider<AppController>.value(
      value: r.app,
      child: MaterialApp(theme: AppTheme.light(), home: const Scaffold(body: SingleChildScrollView(child: CorrectionCard(shopId: 's1')))),
    ));
    expect(find.textContaining('Rework Required — 1 item'), findsOneWidget);
    await t.tap(find.byKey(const Key('correction_send')));
    await t.pumpAndSettle();
    expect(find.text('Send correction?'), findsOneWidget);
    expect(r.api.sent, 0); // nothing before the confirmation
    await t.tap(find.byKey(const Key('correction_confirm')));
    await t.pumpAndSettle();
    expect(r.api.sent, 1);
    _close(r);
  });
}

/// Unit versions are independent of the shop version: SS-01 is V2 after a scoped correction, the others stay V1, the shop stays V1.
Map<String, dynamic> _uvUnit(String id, int current, {List<Map<String, dynamic>>? versions}) => {
      'mediaKey': 'b1', 'boardName': 'GSB Single', 'unitId': id, 'status': 'SUBMITTED', 'currentVersion': current,
      'versions': versions ?? [
        {'version': 1, 'current': current == 1, 'shopVersion': 1, 'submittedAt': '2026-12-07T08:00:00Z', 'measurement': {'width': 4, 'height': 5, 'unit': 'FT'}, 'photos': [{'id': 'old-$id', 'category': 'SHOP_FRONT', 'angleNo': 1, 'state': 'SUPERSEDED', 'url': 'http://h/o.jpg', 'editedUrl': 'http://h/e.jpg'}], 'reviews': [{'stageLabel': 'Client Servicing', 'decision': 'REWORK', 'reviewer': 'Vignesh', 'comment': 'Wrong angle'}]},
        if (current == 2) {'version': 2, 'current': true, 'shopVersion': 1, 'submittedAt': '2026-12-07T10:00:00Z', 'photos': [{'id': 'new-$id', 'category': 'SHOP_FRONT', 'angleNo': 1, 'state': 'SUBMITTED', 'url': 'http://h/n.jpg', 'replaces': 'old-$id'}], 'reviews': []},
      ],
    };

class _UvApi extends RecceApi {
  _UvApi() : super(Dio());
  int calls = 0;
  int ss01 = 2;
  bool fail = false;
  @override
  Future<List<UnitHistory>> unitVersions(String siteId) async {
    calls++;
    if (fail) throw Exception('offline');
    return UnitHistory.listFrom({'units': [_uvUnit('SS-01', ss01), _uvUnit('SS-02', 1), _uvUnit('NB-01', 1), _uvUnit('NB-02', 1)]});
  }
}

void unitVersionTests() {
  test('parsing: independent unit versions, replacement lineage, legacy rows without versions stay compatible', () {
    final l = UnitHistory.listFrom({'units': [_uvUnit('SS-01', 2), _uvUnit('SS-02', 1), {'unitId': 'OLD', 'currentVersion': 0}]});
    expect(l.map((u) => u.currentVersion), [2, 1, 0]);
    expect(l[0].versions.map((v) => v.version), [1, 2]);
    expect(l[0].versions[1].photos.single.replaces, 'old-SS-01');
    expect(l[0].versions[0].photos.single.state, 'SUPERSEDED');
    expect(l[0].versions[0].reviews.single.comment, 'Wrong angle');
    expect(l[2].versions, isEmpty);
    expect(UnitHistory.listFrom(null), isEmpty);
  });

  testWidgets('Unit versions section: SS-01 shows V2, the others V1, V1 keeps its own feedback, shop version stays V1; a refresh keeps them', (tester) async {
    final api = _UvApi();
    final ctrl = ShopDetailController(api, UploadQueue(api, autoRetry: false), 's1')
      ..detail = ShopDetail.fromJson({'siteId': 's1', 'shopName': 'S', 'status': 'UNDER_REVIEW', 'version': 1, 'project': {'id': 'p', 'code': 'P'}, 'mediaItems': [], 'photos': []});
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: SingleChildScrollView(child: ListenableBuilder(listenable: ctrl, builder: (_, _) => UnitVersionsSection(ctrl: ctrl))))));
    await tester.pumpAndSettle();
    expect(find.text('Version V2'), findsOneWidget);
    expect(find.text('Version V1'), findsNWidgets(3));
    expect(find.textContaining('Shop version V1'), findsOneWidget);
    expect(ctrl.detail!.version, 1);
    await tester.tap(find.textContaining('SS-01').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Version 2 — Current'), findsOneWidget);
    expect(find.textContaining('Version 1'), findsWidgets);
    await tester.tap(find.textContaining('Version 1 ·').first);
    await tester.pumpAndSettle();
    expect(find.textContaining('Wrong angle'), findsOneWidget);
    expect(find.textContaining('(Replaced)'), findsOneWidget);
    // reopening / refreshing does not change anything and a failed refresh keeps the last read
    api.fail = true;
    await ctrl.loadUnitHistory(force: true);
    expect(ctrl.unitHistory.first.currentVersion, 2);
  });

  testWidgets('a shop that was never submitted shows no unit history and reads nothing', (tester) async {
    final api = _UvApi();
    final ctrl = ShopDetailController(api, UploadQueue(api, autoRetry: false), 's1')
      ..detail = ShopDetail.fromJson({'siteId': 's1', 'shopName': 'S', 'status': 'IN_PROGRESS', 'version': 0, 'project': {'id': 'p', 'code': 'P'}, 'mediaItems': [], 'photos': []});
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: UnitVersionsSection(ctrl: ctrl))));
    await tester.pumpAndSettle();
    expect(api.calls, 0);
    expect(find.text('Unit versions'), findsNothing);
  });
}
