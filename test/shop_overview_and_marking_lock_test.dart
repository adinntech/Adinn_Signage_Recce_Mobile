import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/board/board_editor_screen.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/submit_validator.dart';
import 'package:signage_recce/features/photos/photo_section.dart';
import 'package:signage_recce/state/app_controller.dart';
import 'package:signage_recce/state/live_link.dart';

/// Shop overview photo (shop-level, one per shop), Board Details after "+ Add Media Type". The marking lock was removed (user, 2026-12-31). 2026-12-31. Mocked data only: no server, no device.
ShopPhoto _photo(String id, {String media = 'm1', String category = 'SHOP_FRONT', String state = 'DRAFT', DateTime? removed}) => ShopPhoto.fromJson({
      'id': id,
      'category': category,
      'mediaKey': media,
      'state': state,
      'lat': 9.9,
      'lng': 78.1,
      if (removed != null) 'removedAt': removed.toIso8601String(),
    });

BoardItem _board(String key) => BoardItem(key: key, name: 'GSB', mediaType: 'GSB', seq: 1, quantity: 1, width: 6, height: 4);

class _FakeOverview implements LiveLinkShopOverview {
  _FakeOverview(this.shopOverviewRequired, this.shopOverviewItems);
  @override
  final bool shopOverviewRequired;
  @override
  final List<ShopOverviewItem> shopOverviewItems;
  @override
  Listenable get shopOverviewChanges => ChangeNotifier();
  @override
  bool addShopOverview(SitePhoto photo) => false;
  @override
  void retryShopOverview(String id) {}
  @override
  Future<String?> removeShopOverview(String id) async => null;
}

SitePhoto _ov({double lat = 9.92502, double lng = 78.09588, double acc = 12, Duration gap = Duration.zero}) {
  final at = DateTime(2026, 12, 31, 14, 15);
  return SitePhoto(id: 'ov', path: 'x', label: 'Shop overview', capturedAt: at, width: 10, height: 10, geo: GeoFix(latitude: lat, longitude: lng, accuracyM: acc, capturedAt: at.add(gap)));
}

void main() {
  group('shop overview GPS evidence', () {
    test('valid: real fix, accuracy <= 50 m, read with the shutter', () => expect(shopOverviewGpsProblem(_ov()), isNull));
    test('50 m exactly is accepted, 80 m is inaccurate', () {
      expect(shopOverviewGpsProblem(_ov(acc: 50)), isNull);
      expect(shopOverviewGpsProblem(_ov(acc: 80)), ShopOverviewGpsProblem.inaccurate);
    });
    test('no fix or 0,0 is missing', () {
      expect(shopOverviewGpsProblem(SitePhoto(id: 'x', path: 'x', label: 'Shop overview', capturedAt: DateTime(2026), width: 1, height: 1)), ShopOverviewGpsProblem.missing);
      expect(shopOverviewGpsProblem(_ov(lat: 0, lng: 0)), ShopOverviewGpsProblem.missing);
    });
    test('a fix read minutes away from the shutter (e.g. an old tracking point) is stale', () {
      expect(shopOverviewGpsProblem(_ov(gap: const Duration(minutes: -10))), ShopOverviewGpsProblem.stale);
      expect(shopOverviewGpsProblem(_ov(gap: const Duration(seconds: 40))), isNull);
    });
    test('board readiness: only an UPLOADED overview satisfies a shop that needs one', () {
      expect(shopOverviewPending(_FakeOverview(true, const [])), isTrue);
      expect(shopOverviewPending(_FakeOverview(true, const [ShopOverviewItem(id: 'q', path: 'p', uploading: true)])), isTrue);
      expect(shopOverviewPending(_FakeOverview(true, const [ShopOverviewItem(id: 'q', path: 'p', uploading: true, failed: true)])), isTrue);
      expect(shopOverviewPending(_FakeOverview(true, const [ShopOverviewItem(id: 's', path: 'http://x')])), isFalse);
      expect(shopOverviewPending(_FakeOverview(false, const [])), isFalse); // older / resubmitted shop
      expect(shopOverviewPending(null), isFalse); // offline demo shop
    });
  });

  group('shop overview (submit check)', () {
    final five = [for (var i = 1; i <= 5; i++) _board('m$i')];
    final angles = [for (final b in five) _photo('p-${b.key}', media: b.key)];
    bool missing(List<String> lines) => lines.contains(shopOverviewMissingMessage);

    test('required on a first submit: missing until one shop-level overview exists', () {
      expect(missing(validateForSubmit(photos: angles, boards: five, installation: Installation(), shopOverviewRequired: true)), isTrue);
      final withOverview = [...angles, _photo('ov', media: '', category: 'SHOP_OVERVIEW')];
      expect(missing(validateForSubmit(photos: withOverview, boards: five, installation: Installation(), shopOverviewRequired: true)), isFalse);
    });

    test('one overview is enough for five media types (never one per board)', () {
      final lines = validateForSubmit(photos: [...angles, _photo('ov', media: '', category: 'SHOP_OVERVIEW')], boards: five, installation: Installation(), shopOverviewRequired: true);
      expect(lines.where((l) => l.contains('overview')), isEmpty);
    });

    test('a removed overview resets the requirement', () {
      final removed = _photo('ov', media: '', category: 'SHOP_OVERVIEW', removed: DateTime(2026, 12, 31));
      expect(missing(validateForSubmit(photos: [...angles, removed], boards: five, installation: Installation(), shopOverviewRequired: true)), isTrue);
    });

    test('an overview tagged with a board does not count as the shop overview', () {
      expect(isShopOverview(_photo('ov', media: 'm1', category: 'SHOP_OVERVIEW')), isFalse);
    });

    test('not required (rework / resubmit, or older shop): never a problem', () {
      expect(missing(validateForSubmit(photos: angles, boards: five, installation: Installation())), isFalse);
    });

    test("the overview is not a board's own photo: a board without its own photo still needs one", () {
      final one = [BoardItem(key: 'm1', name: 'GSB', mediaType: 'GSB', seq: 1, quantity: 1, units: [BoardUnitItem(key: 'm1-u1', unitNo: 1, width: 6, height: 4, installationType: 'wall_mount')])];
      final lines = boardEvidenceProblems(one, [_photo('ov', media: '', category: 'SHOP_OVERVIEW')]);
      expect(lines, contains(startsWith('Capture at least one site photo')));
    });

    test('label is "Shop overview"', () => expect(localPhotoLabel('SHOP_OVERVIEW'), 'Shop overview'));
  });

  group('Board Details after "+ Add Media Type"', () {
    test('opens Board Details and forgets a step remembered for an earlier board with the same id', () async {
      final c = AppController(store: MemoryLocalStore());
      await c.init();
      c.loginWithPin('5678');
      final b = c.addBoard('s_lakshmi')..mediaCode = SignageCatalog.foamVinyl;
      c.editorStep[b.id] = BoardEditorScreen.photosStep; // stale step of an earlier board with this id
      expect(BoardEditorScreen.afterAddMediaStep(c, [b]), BoardEditorScreen.boardDetailsStep);
      expect(c.editorStep.containsKey(b.id), isFalse);
    });

    test('a group without a media type opens at Media Type', () async {
      final c = AppController(store: MemoryLocalStore());
      await c.init();
      c.loginWithPin('5678');
      final b = c.addBoard('s_lakshmi');
      expect(BoardEditorScreen.afterAddMediaStep(c, [b]), BoardEditorScreen.mediaTypeStep);
    });
  });

  group('photo section (no marking lock)', () {
    Future<Board> boot(WidgetTester tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final c = AppController(store: MemoryLocalStore());
      await c.init();
      c.loginWithPin('5678');
      final created = c.addBoard('s_lakshmi')..mediaCode = SignageCatalog.gsb;
      c.touchBoard('s_lakshmi', created);
      c.addPhoto('s_lakshmi', created.id, SitePhoto(id: 'lock_p', path: 'demo://lock', label: 'Front view', capturedAt: DateTime(2026, 12, 31), width: 100, height: 80, unitIds: [for (final u in created.activeUnits) u.id]));
      final b = c.shop('s_lakshmi')!.boards.firstWhere((x) => x.id == created.id);
      await tester.pumpWidget(ChangeNotifierProvider<AppController>.value(
        value: c,
        child: MaterialApp(
          theme: AppTheme.light(),
          home: Scaffold(body: SingleChildScrollView(child: PhotoSection(shopId: 's_lakshmi', board: b, editable: true))),
        ),
      ));
      await tester.pumpAndSettle();
      return b;
    }

    testWidgets('no lock card, no overview banner; camera available', (tester) async {
      await boot(tester);
      expect(find.byKey(const Key('marking_lock_card')), findsNothing);
      expect(find.textContaining('Shop overview needed'), findsNothing);
      expect(find.byKey(const Key('capture_camera')), findsOneWidget);
    });
    testWidgets('a device-only (offline demo) shop offers no Shop overview option', (tester) async {
      await boot(tester);
      expect(find.byKey(const Key('shop_overview_card')), findsNothing);
    });
  });
}
