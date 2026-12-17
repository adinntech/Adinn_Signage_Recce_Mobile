import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/models/photo_requirement.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/features/board/board_editor_screen.dart';
import 'package:signage_recce/features/board/media_type_grid.dart';
import 'package:signage_recce/features/live_recce/data/catalog_data.dart';
import 'package:signage_recce/features/live_recce/presentation/live_widgets.dart';
import 'package:signage_recce/features/live_recce/bridge/live_shop_bridge.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/features/live_recce/presentation/versions_section.dart';
import 'package:signage_recce/features/shop/rework_ui.dart';
import 'package:signage_recce/l10n/app_localizations.dart';
import 'package:signage_recce/l10n/ta_ui.dart';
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
    var j = _detail(correction: correction);
    if (withDraft) {
      (j['photos'] as List).add({
        ..._photo('p-new'),
        'state': 'DRAFT',
        'replaces': 'p-ss01',
        'unitKey': 'b1-u1',
        if (draftMarked) 'annotations': [{'id': 'r1', 'type': 'rectangle', 'x': 10, 'y': 10, 'w': 50, 'h': 30, 'color': 4294901760, 'itemId': 'b1-u1'}],
        if (draftMarked) 'editedUrl': 'http://host/p-new-marked.jpg',
      });
    }
    if (oldMarked) ((j['photos'] as List).first as Map)['annotations'] = [{'id': 'o1', 'type': 'rectangle', 'x': 1, 'y': 1, 'w': 5, 'h': 5, 'itemId': 'b1-u1'}];
    if (measure && correction) {
      final t = ((j['correction'] as Map)['targets'] as List).first as Map;
      t['fields'] = [{'field': measureField, 'reason': 'Width wrong'}];
      t['measurement'] = {'width': 6, 'height': 4, 'unit': 'FT'};
      if (measureOnly) t['photos'] = <Object>[];
      if (draftMeasure != null) t['draftMeasurement'] = draftMeasure;
    }
    // The real phone's unit keys look like b1_u1 (the board editor's own unit ids).
    if (realUnits) j = jsonDecode(jsonEncode(j).replaceAll('b1-u1', 'b1_u1').replaceAll('b1-u2', 'b1_u2')) as Map<String, dynamic>;
    return ShopDetail.fromJson(j);
  }

  bool draftMarked = false, oldMarked = false, measureOnly = false, realUnits = false;
  String measureField = 'width';
  Map<String, dynamic>? draftMeasure;
  @override
  Future<List<RecceVersion>> versions(String siteId) async => const [];
  String? lastUnitKey;
  bool measure = false;
  bool withDraft = false;
  ({double? w, double? h})? saved;
  @override
  Future<ShopDetail> saveCorrectionMeasurement(String siteId, String unitKey, {double? width, double? height, String? unit}) async {
    if (failSave) throw const ApiException(code: 'NETWORK_ERROR', message: 'Cannot reach the server.');
    saved = (w: width, h: height);
    savedUnitKey = unitKey;
    draftMeasure = {'width': width ?? 6, 'height': height ?? 4, 'unit': 'FT'};
    return detail(siteId);
  }

  String? savedUnitKey;
  bool failSave = false, failSubmit = false;
  @override
  Future<ShopDetail> submitCorrection(String siteId, {String? unitKey}) async {
    if (failSubmit) throw const ApiException(code: 'NETWORK_ERROR', message: 'Cannot reach the server.');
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

Future<void> pumpBar(WidgetTester t, _Rig r, String unitKey, {CorrectionPlace place = CorrectionPlace.sitePhotos}) => t.pumpWidget(ChangeNotifierProvider<AppController>.value(
      value: r.app,
      child: MaterialApp(theme: AppTheme.light(), home: Scaffold(body: SingleChildScrollView(child: BoardCorrectionBar(shopId: 's1', unitKey: unitKey, place: place, boardTitle: 'GSB 01')))),
    ));

Future<void> reload(_Rig r) async {
  await r.ctrl.load();
  r.bridge.hydrate();
}

void main() {
  group('unit versions', unitVersionTests);
  group('board-wise rework UX (2026-12-08)', boardReworkUxTests);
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

  testWidgets('board-wise Submit Rework: photo-only board shows no measurement fields, sends only this board after confirmation', (t) async {
    final r = await _rig();
    await pumpBar(t, r, 'b1-u1');
    expect(find.byKey(const Key('corr_width')), findsNothing);
    // 2026-12-08: enabled only when the rejected photo has its uploaded replacement (the server would refuse it anyway).
    expect(t.widget<FilledButton>(find.byKey(const Key('board_submit_rework'))).onPressed, isNull);
    expect(find.text('• Replace 1 rejected photo(s) in Site Photos'), findsOneWidget);
    r.api.withDraft = true;
    await reload(r);
    await t.pumpAndSettle();
    expect(find.text('Rework Required — 1 of 1 rejected photo(s) replaced'), findsOneWidget);
    await t.tap(find.byKey(const Key('board_submit_rework')));
    await t.pumpAndSettle();
    expect(r.api.sent, 0);
    await t.tap(find.text('Submit Rework').last);
    await t.pumpAndSettle();
    expect(r.api.sent, 1);
    expect(r.api.lastUnitKey, 'b1-u1');
    _close(r);
  });

  testWidgets('a board without correction (SS-02) shows no bar at all, in either place', (t) async {
    final r = await _rig();
    await pumpBar(t, r, 'b1-u2');
    expect(find.byKey(const Key('board_submit_rework')), findsNothing);
    await pumpBar(t, r, 'b1-u2', place: CorrectionPlace.boardDetails);
    expect(find.byKey(const Key('corr_save_measure')), findsNothing);
    expect(find.byKey(const Key('board_submit_rework')), findsNothing);
    _close(r);
  });

  testWidgets('measurement rework on width only: only the width field is open, saving sends width and nothing else', (t) async {
    final r = await _rig();
    r.api.measure = true;
    await r.ctrl.load();
    r.bridge.hydrate();
    await pumpBar(t, r, 'b1-u1', place: CorrectionPlace.boardDetails);
    await t.pump();
    expect(find.byKey(const Key('corr_width')), findsOneWidget);
    expect(find.byKey(const Key('corr_height')), findsNothing); // height is shown read only, never editable
    expect(find.text('Measurement Fix Only'), findsOneWidget);
    expect(find.text('GSB 01 · SS-01'), findsOneWidget); // the board's identity
    await t.enterText(find.byKey(const Key('corr_width')), '7.5');
    await t.tap(find.byKey(const Key('corr_save_measure')));
    await t.pumpAndSettle();
    expect(r.api.saved, (w: 7.5, h: null));
    // Case B (this target also has a rejected photo, not replaced yet): saved, but no Submit Rework; Rework Required stays.
    expect(find.byKey(const Key('board_submit_rework')), findsNothing);
    expect(find.byKey(const Key('corr_saved_note')), findsOneWidget);
    expect(find.text('• Replace 1 rejected photo(s) in Site Photos'), findsOneWidget);
    expect(r.app.correctionBoardIdsOf('s1'), {'b1'});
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

void boardReworkUxTests() {
  testWidgets('Case A measurement only: Save Correction, then Submit Rework for that board only; an edit after saving needs a new save', (t) async {
    final r = await _rig();
    r.api
      ..measure = true
      ..measureOnly = true;
    await reload(r);
    await pumpBar(t, r, 'b1-u1', place: CorrectionPlace.boardDetails);
    await t.pump();
    expect(find.byKey(const Key('board_submit_rework')), findsNothing);
    await t.enterText(find.byKey(const Key('corr_width')), '0');
    await t.tap(find.byKey(const Key('corr_save_measure')));
    await t.pumpAndSettle();
    expect(r.api.saved, isNull); // refused on the phone: never sent
    await t.enterText(find.byKey(const Key('corr_width')), '20000');
    await t.tap(find.byKey(const Key('corr_save_measure')));
    await t.pumpAndSettle();
    expect(r.api.saved, isNull);
    await t.enterText(find.byKey(const Key('corr_width')), '7.5');
    await t.tap(find.byKey(const Key('corr_save_measure')));
    await t.pumpAndSettle();
    expect(r.api.saved, (w: 7.5, h: null));
    expect(r.api.savedUnitKey, 'b1-u1');
    expect(r.app.correctionTargetsOf('s1'), isNotEmpty); // a saved draft never clears Rework Required
    expect(find.byKey(const Key('board_submit_rework')), findsOneWidget);
    expect(find.byKey(const Key('corr_save_measure')), findsNothing); // never two buttons
    await t.enterText(find.byKey(const Key('corr_width')), '8');
    await t.pump();
    expect(find.byKey(const Key('board_submit_rework')), findsNothing);
    await t.enterText(find.byKey(const Key('corr_width')), '7.5');
    await t.pump();
    await t.tap(find.byKey(const Key('board_submit_rework')));
    await t.pumpAndSettle();
    await t.tap(find.text('Submit Rework').last);
    await t.pumpAndSettle();
    expect(r.api.sent, 1);
    expect(r.api.lastUnitKey, 'b1-u1');
    expect(r.app.correctionTargetsOf('s1'), isEmpty); // only the submit returns the board to review
    _close(r);
  });

  testWidgets('Case A height only: only height is editable; width is read only', (t) async {
    final r = await _rig();
    r.api
      ..measure = true
      ..measureOnly = true
      ..measureField = 'height';
    await reload(r);
    await pumpBar(t, r, 'b1-u1', place: CorrectionPlace.boardDetails);
    await t.pump();
    expect(find.byKey(const Key('corr_height')), findsOneWidget);
    expect(find.byKey(const Key('corr_width')), findsNothing);
    expect(find.text('6 ft'), findsOneWidget); // the saved width, locked
    _close(r);
  });

  testWidgets('Case B photo + measurement: Board Details only saves (Next), Submit Rework is at the photos once both are done', (t) async {
    final r = await _rig();
    r.api.measure = true;
    await reload(r);
    // Photos step: the one Submit Rework, disabled while the measurement and the photo are open.
    await pumpBar(t, r, 'b1-u1');
    expect(t.widget<FilledButton>(find.byKey(const Key('board_submit_rework'))).onPressed, isNull);
    expect(find.byKey(const Key('corr_submit_in_details')), findsNothing);
    // Board Details: save only, never a Submit Rework.
    await pumpBar(t, r, 'b1-u1', place: CorrectionPlace.boardDetails);
    await t.pump();
    await t.enterText(find.byKey(const Key('corr_width')), '7');
    await t.tap(find.byKey(const Key('corr_save_measure')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('board_submit_rework')), findsNothing);
    r.api.withDraft = true;
    await reload(r);
    await t.pumpAndSettle();
    expect(find.byKey(const Key('board_submit_rework')), findsNothing); // still not in Board Details
    await pumpBar(t, r, 'b1-u1');
    await t.pumpAndSettle();
    expect(t.widget<FilledButton>(find.byKey(const Key('board_submit_rework'))).onPressed, isNotNull);
    _close(r);
  });

  testWidgets('a marked rejected photo needs a marked replacement before Submit Rework', (t) async {
    final r = await _rig();
    r.api
      ..oldMarked = true
      ..withDraft = true;
    await reload(r);
    expect(r.ctrl.correctionProgress('b1-u1').unmarked, 1);
    await pumpBar(t, r, 'b1-u1');
    expect(t.widget<FilledButton>(find.byKey(const Key('board_submit_rework'))).onPressed, isNull);
    expect(find.text('• Mark the signage again on 1 replacement photo(s)'), findsOneWidget);
    r.api.draftMarked = true;
    await reload(r);
    await t.pumpAndSettle();
    expect(r.ctrl.correctionProgress('b1-u1').complete, isTrue);
    expect(t.widget<FilledButton>(find.byKey(const Key('board_submit_rework'))).onPressed, isNotNull);
    _close(r);
  });

  test('the uploaded replacement counts for its own board and keeps its marks after a restart; the old photo is not listed twice', () async {
    final r = await _rig();
    r.api
      ..realUnits = true
      ..withDraft = true
      ..draftMarked = true;
    await reload(r);
    final b = r.app.shop('s1')!.boards.firstWhere((x) => x.id == 'b1');
    final u1 = b.activeUnits.firstWhere((u) => u.id == 'b1_u1');
    expect([for (final p in b.photos) p.id], ['p-new', 'p-ss02']); // p-ss01 is replaced in place, not duplicated
    final rep = b.photos.firstWhere((p) => p.id == 'p-new');
    expect(rep.unitIds, ['b1_u1']);
    expect(rep.replacesId, 'p-ss01');
    expect(rep.annotations, hasLength(1)); // restored from the server (a fresh phone has no local copy)
    final req = b.photoRequirementOf(u1);
    expect(req.photoCount, 1);
    expect(req.markedCount, 1);
    // The editor may open it although the shop is locked; another photo stays view only.
    expect(r.app.isCorrectionReplacement('s1', 'p-new'), isTrue);
    expect(r.app.isCorrectionReplacement('s1', 'p-ss02'), isFalse);
    expect(r.app.isCorrectionReplacement('s1', 'p-ss01'), isFalse);
    _close(r);
  });

  test('multi-board: only the board the reviewer named is flagged, by its unit key', () async {
    final r = await _rig();
    r.api.realUnits = true;
    await reload(r);
    expect(r.app.correctionUnitIdsOf('s1'), {'b1_u1'});
    expect(r.app.correctionOf('s1', 'b1_u2'), isEmpty);
    expect(r.app.correctionProgressOf('s1', 'b1_u2').any, isFalse);
    expect(r.app.correctionProgressOf('s1', 'b1_u1').photos, 1);
    _close(r);
  });

  test('a revoked correction (the server no longer names it) clears every indicator; no id is guessed', () async {
    final r = await _rig();
    expect(r.app.correctionTargetsOf('s1'), isNotEmpty);
    r.api.correction = false;
    await reload(r);
    expect(r.app.correctionTargetsOf('s1'), isEmpty);
    expect(r.app.correctionBoardIdsOf('s1'), isEmpty);
    expect(r.app.isCorrectionReplacement('s1', 'p-new'), isFalse);
    _close(r);
  });

  Future<void> openEditor(WidgetTester t, _Rig r, int? step) async {
    t.view.physicalSize = const Size(1080, 4200);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    await t.pumpWidget(ChangeNotifierProvider<AppController>.value(
      value: r.app,
      child: MaterialApp(theme: AppTheme.light(), home: BoardEditorScreen(shopId: 's1', boardId: 'b1', initialStep: step)),
    ));
    await t.pumpAndSettle();
  }

  Finder inStepper(Finder f) => find.descendant(of: find.byType(Stepper), matching: f);

  testWidgets('editor: Measurement Fix Only sits INSIDE Board Details (notice, details, fix), nothing floats above the steps', (t) async {
    final r = await _rig();
    r.api
      ..realUnits = true
      ..measure = true
      ..measureOnly = true;
    await reload(r);
    await openEditor(t, r, BoardEditorScreen.boardDetailsStep);
    final notice = inStepper(find.byKey(const Key('rework_notice_measure_b1_u1')));
    final panel = inStepper(find.byKey(const Key('board_correction_b1_u1')));
    expect(notice, findsOneWidget);
    expect(panel, findsOneWidget);
    expect(t.getTopLeft(notice).dy < t.getTopLeft(panel).dy, isTrue); // Rework Required + feedback first, the fix after the details
    expect(find.text('Client Servicing: Width wrong'), findsOneWidget); // the reviewer's own words
    expect(find.text('Measurement Fix Only'), findsOneWidget);
    expect(find.byKey(const Key('corr_save_measure')), findsOneWidget);
    expect(find.byKey(const Key('board_submit_rework')), findsNothing); // one action at a time
    expect(find.text('Measurement fix only'), findsOneWidget); // header chip
    expect(find.byKey(const Key('details_rework_subtitle')), findsOneWidget);
    // The other physical board of the group carries no flag; the media tab says Rework Required.
    expect(find.byKey(const Key('unit_bar_rework_b1_u1')), findsOneWidget);
    expect(find.byKey(const Key('unit_bar_rework_b1_u2')), findsNothing);
    expect(find.byKey(const Key('media_tab_rework_label_b1')), findsOneWidget);
    _close(r);
  });

  testWidgets('editor: measurement-only rework opens at Board Details with Submit Rework only (no Next / Back)', (t) async {
    final r = await _rig();
    r.api
      ..realUnits = true
      ..measure = true
      ..measureOnly = true
      ..withDraft = true;
    await reload(r);
    await openEditor(t, r, null);
    expect(inStepper(find.byKey(const Key('board_correction_b1_u1'))), findsOneWidget);
    expect(find.byKey(const Key('rework_next')), findsNothing);
    for (var i = 0; i < BoardEditorScreen.stepCount; i++) {
      expect(find.byKey(Key('step_next_$i')), findsNothing);
      expect(find.byKey(Key('step_back_$i')), findsNothing);
    }
    _close(r);
  });

  testWidgets('editor: photo-only rework opens at the replacement photo with Submit Rework only (no Next / Back)', (t) async {
    final r = await _rig();
    r.api
      ..realUnits = true
      ..withDraft = true;
    await reload(r);
    await openEditor(t, r, null); // the media card tap: the server decides the section
    expect(inStepper(find.byKey(const Key('board_correction_photos_b1_u1'))), findsOneWidget);
    expect(find.byKey(const Key('board_submit_rework')), findsOneWidget);
    expect(find.byKey(const Key('rework_next')), findsNothing);
    expect(find.byKey(const Key('step_next_${BoardEditorScreen.photosStep}')), findsNothing);
    expect(find.byKey(const Key('step_back_${BoardEditorScreen.photosStep}')), findsNothing);
    _close(r);
  });

  testWidgets('editor: measurement + photo rework opens at Board Details (Next only, after the save), then photos with Submit Rework only', (t) async {
    final r = await _rig();
    r.api
      ..realUnits = true
      ..measure = true;
    await reload(r);
    await openEditor(t, r, null);
    expect(inStepper(find.byKey(const Key('board_correction_b1_u1'))), findsOneWidget); // Board Details opened by itself
    expect(find.byKey(const Key('board_submit_rework')), findsNothing);
    expect(find.byKey(const Key('step_back_${BoardEditorScreen.boardDetailsStep}')), findsNothing);
    expect(find.byKey(const Key('step_next_${BoardEditorScreen.boardDetailsStep}')), findsNothing);
    expect(t.widget<FilledButton>(find.byKey(const Key('rework_next'))).onPressed, isNull); // measurement not saved yet
    await t.ensureVisible(find.byKey(const Key('corr_width')));
    await t.enterText(find.byKey(const Key('corr_width')), '7');
    await t.ensureVisible(find.byKey(const Key('corr_save_measure')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('corr_save_measure')));
    await t.pumpAndSettle();
    expect(r.api.saved, isNotNull);
    r.api.withDraft = true;
    await reload(r);
    await t.pumpAndSettle();
    await t.ensureVisible(find.byKey(const Key('rework_next')));
    expect(t.widget<FilledButton>(find.byKey(const Key('rework_next'))).onPressed, isNotNull);
    await t.tap(find.byKey(const Key('rework_next')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('rework_next')), findsNothing);
    expect(find.byKey(const Key('step_back_${BoardEditorScreen.photosStep}')), findsNothing);
    expect(find.byKey(const Key('step_next_${BoardEditorScreen.photosStep}')), findsNothing);
    expect(find.byKey(const Key('board_submit_rework')), findsOneWidget);
    _close(r);
  });

  testWidgets('editor: photo-only rework puts Submit Rework in Site Photos; the uploaded replacement offers Edit Marking', (t) async {
    final r = await _rig();
    r.api
      ..realUnits = true
      ..withDraft = true;
    await reload(r);
    await openEditor(t, r, BoardEditorScreen.photosStep);
    expect(inStepper(find.byKey(const Key('board_correction_photos_b1_u1'))), findsOneWidget);
    expect(find.byKey(const Key('board_correction_b1_u1')), findsNothing);
    expect(find.text('Photo fix only'), findsOneWidget);
    expect(find.byKey(const Key('board_submit_rework')), findsOneWidget);
    expect(find.byKey(const Key('photo_edit_marking_p-new')), findsOneWidget);
    expect(find.byKey(const Key('photo_edit_marking_p-ss02')), findsNothing);
    expect(find.byKey(const Key('capture_gallery')), findsNothing);
    expect(t.takeException(), isNull);
    _close(r);
  });

  testWidgets('shop card: an open correction reads "Rework required" (server status unchanged), others keep theirs', (t) async {
    await t.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(body: ListView(children: [ShopCard(shop: _shop('a', 'UNDER_REVIEW', boards: 1, items: 2), onTap: () {}), ShopCard(shop: _shop('b', 'UNDER_REVIEW'), onTap: () {})])),
    ));
    await t.pumpAndSettle();
    expect(find.text('Rework required'), findsOneWidget);
    expect(find.text('Rework Required — 2 item(s)'), findsOneWidget); // pill and line now agree
    expect(find.text(statusLabel('UNDER_REVIEW')), findsOneWidget);
    expect(_shop('a', 'UNDER_REVIEW', boards: 1, items: 2).status, 'UNDER_REVIEW');
  });

  testWidgets('media catalog: double side offers only the approved families; read only shows just the saved media, as stored', (t) async {
    Future<void> grid(String? selected, {bool doubleSided = false, bool enabled = true}) async {
      await t.pumpWidget(MaterialApp(theme: AppTheme.light(), home: Scaffold(body: SingleChildScrollView(child: BoardMediaGrid(selected: selected, doubleSided: doubleSided, enabled: enabled, onSelect: (_) {})))));
      await t.pumpAndSettle();
    }

    await grid(null, doubleSided: true);
    for (final gone in ['ACP2D', 'ACP2D_DS', 'ACP3D_DS', 'MDF_GSB', 'MDF_GSB_DS', 'SANDWICH', 'ACP']) {
      expect(find.byKey(Key('media_$gone')), findsNothing, reason: gone);
    }
    for (final ok in ['GSB', 'NLB', 'FOAM_VINYL', 'ACRYLIC', 'OWV', 'PLAIN_VINYL', 'MDF', 'OTHER']) {
      expect(find.byKey(Key('media_$ok')), findsOneWidget, reason: ok);
    }
    await grid('GSB', enabled: false);
    expect(find.byKey(const Key('media_GSB')), findsOneWidget);
    expect(find.byKey(const Key('media_NLB')), findsNothing);
    expect(find.byKey(const Key('media_OTHER')), findsNothing);
    await grid('ACP2D_DS', doubleSided: true, enabled: false); // a retired value already saved: shown as stored, never replaced
    expect(find.byKey(const Key('media_ACP2D_DS')), findsOneWidget);
    expect(find.byKey(const Key('media_GSB')), findsNothing);
    expect(SignageCatalog.selectableMediaFor(doubleSided: true).map((m) => m.code), SignageCatalog.selectableCodes);
    expect(CatalogMedia.fromJson({'code': 'ACP2D_DS', 'active': true, 'legacy': false}).offered, isFalse);
    expect(CatalogMedia.fromJson({'code': 'FOAM_VINYL', 'active': true, 'legacy': false}).offered, isTrue);
  });

  test('Tamil wording exists for every new rework / catalog string', () {
    for (final k in ['Edit Marking', 'Rework Required', 'Rework Required — measurement', 'Reviewer feedback', 'Measurement Fix Only', 'Save Correction', 'Submit Rework',
        'Corrected width', 'Corrected height', 'Replace {0} rejected photo(s) in Site Photos', 'Mark the signage again on {0} replacement photo(s)',
        'Save the corrected measurement', 'Rework Required — {0} of {1} rejected photo(s) replaced', 'Submit Rework from Board Details when every item of this board is done.',
        'Correction saved on the server. Rework is still required until you submit.', 'Enter a valid measurement (more than 0, up to 10000)',
        'Rework required — photo and measurement', 'Rework required — correct the measurement', 'Photo & measurement fix', 'Measurement fix only', 'No media type selected']) {
      expect(TaUi.tr(k), isNotNull, reason: k);
    }
  });

  testWidgets('Tamil, 320 dp, text scale 1.3: the measurement fix panel renders without overflow', (t) async {
    t.view.physicalSize = const Size(320 * 3, 1800 * 3);
    t.view.devicePixelRatio = 3;
    addTearDown(t.view.reset);
    final r = await _rig();
    r.api
      ..measure = true
      ..measureField = 'both';
    await reload(r);
    await t.pumpWidget(ChangeNotifierProvider<AppController>.value(
      value: r.app,
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('ta'),
        supportedLocales: const [Locale('en'), Locale('ta')],
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        builder: (ctx, child) => MediaQuery(data: MediaQuery.of(ctx).copyWith(textScaler: const TextScaler.linear(1.3)), child: child!),
        home: Scaffold(body: SingleChildScrollView(child: Column(children: [
          BoardReworkNotice(shopId: 's1', unitKey: 'b1-u1', measurement: true),
          BoardCorrectionBar(shopId: 's1', unitKey: 'b1-u1', place: CorrectionPlace.boardDetails, boardTitle: 'GSB ஒற்றைப் பக்கம் 01'),
          BoardCorrectionBar(shopId: 's1', unitKey: 'b1-u1', place: CorrectionPlace.sitePhotos, boardTitle: 'GSB ஒற்றைப் பக்கம் 01'),
        ]))),
      ),
    ));
    await t.pumpAndSettle();
    expect(find.text(TaUi.tr('Measurement Fix Only')!), findsOneWidget);
    expect(find.byKey(const Key('corr_width')), findsOneWidget);
    expect(find.byKey(const Key('corr_height')), findsOneWidget); // 'both' opens both fields
    expect(t.takeException(), isNull);
    _close(r);
  });

  testWidgets('a failed save keeps the typed value and Rework Required; Retry (save again) stores it', (t) async {
    final r = await _rig();
    r.api
      ..measure = true
      ..measureOnly = true
      ..failSave = true;
    await reload(r);
    await pumpBar(t, r, 'b1-u1', place: CorrectionPlace.boardDetails);
    await t.pump();
    await t.enterText(find.byKey(const Key('corr_width')), '7.5');
    await t.tap(find.byKey(const Key('corr_save_measure')));
    await t.pumpAndSettle();
    expect(r.api.saved, isNull);
    expect(t.widget<TextField>(find.byKey(const Key('corr_width'))).controller!.text, '7.5');
    expect(find.byKey(const Key('corr_save_measure')), findsOneWidget);
    expect(r.app.correctionTargetsOf('s1'), isNotEmpty);
    r.api.failSave = false;
    await t.tap(find.byKey(const Key('corr_save_measure')));
    await t.pumpAndSettle();
    expect(r.api.saved, (w: 7.5, h: null));
    _close(r);
  });

  test('a failed submit keeps Rework Required; a later rejection of the resubmitted board brings it back', () async {
    final r = await _rig();
    r.api
      ..withDraft = true
      ..failSubmit = true;
    await reload(r);
    final out = await r.app.submitCorrection('s1', unitKey: 'b1-u1');
    expect(out!.problems, isNotEmpty);
    expect(r.app.correctionTargetsOf('s1'), isNotEmpty);
    expect(r.api.sent, 0);
    r.api.failSubmit = false;
    expect((await r.app.submitCorrection('s1', unitKey: 'b1-u1'))!.problems, isEmpty);
    expect(r.app.correctionTargetsOf('s1'), isEmpty);
    r.api.correction = true; // the reviewer rejects the board again
    await reload(r);
    expect(r.app.correctionBoardIdsOf('s1'), {'b1'});
    _close(r);
  });

  test('deleting the last marking of the replacement recalculates readiness', () async {
    final r = await _rig();
    r.api
      ..realUnits = true
      ..withDraft = true
      ..draftMarked = true;
    await reload(r);
    final b = r.app.shop('s1')!.boards.firstWhere((x) => x.id == 'b1');
    final u1 = b.activeUnits.firstWhere((u) => u.id == 'b1_u1');
    expect(b.photoRequirementOf(u1).markedCount, 1);
    b.photos.firstWhere((p) => p.id == 'p-new').annotations.clear();
    expect(b.photoRequirementOf(u1).markedCount, 0);
    expect(b.photoRequirementOf(u1).photoCount, 1); // still that board's photo
    _close(r);
  });
}
