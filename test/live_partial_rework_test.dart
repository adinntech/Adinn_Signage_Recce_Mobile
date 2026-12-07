import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/live_recce/bridge/live_shop_bridge.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/features/shop/shop_detail_screen.dart';
import 'package:signage_recce/state/app_controller.dart';

/// Reported 2026-12-07: a reviewer sent one board of a four-board shop back while the others were still being reviewed. The server now
/// returns that request (read only) next to the unchanged "waiting for review" status; the phone must show it, flag only the exact photo,
/// keep the shop locked, and keep the plain waiting banner for a shop without any request. Fake API only (no backend).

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
        'openRework': flagged
            ? {'reworkId': 'rw1', 'itemId': 'it1', 'note': 'Wrong angle: this new wrong', 'stage': 'CS', 'stageLabel': 'Client Servicing', 'instructions': 'SS-01: Wrong angle', 'requestedBy': 'Vignesh', 'requestedAt': '2026-12-07T08:44:00.000Z', 'rejected': true}
            : null,
      },
    };

Map<String, dynamic> _detail({required bool withRework}) => {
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
      'photos': [_photo('p-ss01', flagged: withRework), _photo('p-ss02')],
      'progress': {'percent': 100, 'required': 0, 'done': 0, 'missing': []},
      'reworks': withRework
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
                  {'id': 'it1', 'type': 'REPLACE_PHOTO', 'category': 'SHOP_FRONT', 'mediaKey': 'b1', 'photo': 'p-ss01', 'note': 'Wrong angle: this new wrong', 'rejected': true, 'resolved': false},
                ],
              },
            ]
          : [],
    };

class _Api extends RecceApi {
  _Api(this.withRework) : super(Dio());
  bool withRework;
  @override
  Future<ShopDetail> detail(String siteId) async => ShopDetail.fromJson(_detail(withRework: withRework));
  @override
  Future<List<RecceVersion>> versions(String siteId) async => const [];
}

Future<({_Api api, AppController app, LiveShopBridge bridge, ShopDetailController ctrl, UploadQueue queue})> _rig(bool withRework) async {
  final api = _Api(withRework);
  final app = AppController(store: MemoryLocalStore());
  await app.init();
  final queue = UploadQueue(api, autoRetry: false);
  final ctrl = ShopDetailController(api, queue, 's1');
  final bridge = LiveShopBridge(app: app, ctrl: ctrl, userId: 'live-user', userName: 'Vendor');
  await ctrl.load();
  bridge.hydrate();
  return (api: api, app: app, bridge: bridge, ctrl: ctrl, queue: queue);
}

Widget _banner(AppController app) => ChangeNotifierProvider<AppController>.value(
      value: app,
      child: MaterialApp(theme: AppTheme.light(), home: Scaffold(body: StatusBanner(shop: app.shop('s1')!))),
    );

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('a rejected board while others wait: the banner names the rework, only the exact photo is flagged, the shop stays locked', (t) async {
    final r = await _rig(true);
    final flags = r.app.reworkFlagsOf('s1');
    expect(flags.isEmpty, isFalse);
    expect(flags.openCount, 1);
    expect(flags.photo('p-ss01'), isNotNull);
    expect(flags.photo('p-ss02'), isNull); // the other board's photo is never flagged
    expect(flags.photo('p-ss01')!.comments.single.text, contains('Wrong angle'));
    expect(flags.photo('p-ss01')!.comments.single.by, 'Vignesh');
    expect(r.ctrl.detail!.editable, isFalse); // nothing was unlocked
    await t.pumpWidget(_banner(r.app));
    expect(find.textContaining('rework requested on 1 item'), findsOneWidget);
    expect(find.textContaining('waiting for Business Team approval'), findsNothing);
    r.bridge.dispose();
    r.ctrl.dispose();
    r.queue.dispose();
  });

  testWidgets('a shop with no rework request keeps the plain waiting-for-approval banner', (t) async {
    final r = await _rig(false);
    expect(r.app.reworkFlagsOf('s1').isEmpty, isTrue);
    await t.pumpWidget(_banner(r.app));
    expect(find.textContaining('waiting for Business Team approval'), findsOneWidget);
    expect(find.textContaining('rework requested'), findsNothing);
    r.bridge.dispose();
    r.ctrl.dispose();
    r.queue.dispose();
  });

  testWidgets('a refresh brings the request in without another rejection (the earlier V1 request becomes visible)', (t) async {
    final r = await _rig(false);
    expect(r.app.reworkFlagsOf('s1').isEmpty, isTrue);
    r.api.withRework = true;
    await r.ctrl.load();
    r.bridge.hydrate();
    expect(r.app.reworkFlagsOf('s1').openCount, 1);
    r.bridge.dispose();
    r.ctrl.dispose();
    r.queue.dispose();
  });
}
