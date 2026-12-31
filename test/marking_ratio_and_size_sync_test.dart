import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/mock/mock_seed.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/annotation/annotation_editor_screen.dart';
import 'package:signage_recce/features/annotation/annotation_geometry.dart';
import 'package:signage_recce/features/photos/annotation_apply.dart';
import 'package:signage_recce/state/app_controller.dart';

/// Signage marking keeps the board's W:H, and a size saved in the Photo Editor becomes that board's Board Details size.
/// 2026-12-31. Pure geometry + local controller only (no device, no server).
Annotation _rect({double x = 500, double y = 400, double w = 200, double h = 200, double? mw, double? mh, double rot = 0}) =>
    Annotation(id: 'r', type: AnnotationType.rectangle, x: x, y: y, w: w, h: h, measureW: mw, measureH: mh, rotation: rot);

void main() {
  const image = Size(1000, 800);

  group('aspect ratio lock', () {
    test('4 × 2 ft -> 2:1, 2 × 4 ft -> 1:2, 4 × 4 -> square, no measurement -> free', () {
      expect(AnnotationGeometry.lockedRatio(_rect(mw: 4, mh: 2)), 2);
      expect(AnnotationGeometry.lockedRatio(_rect(mw: 2, mh: 4)), 0.5);
      expect(AnnotationGeometry.lockedRatio(_rect(mw: 4, mh: 4)), 1);
      expect(AnnotationGeometry.lockedRatio(_rect()), isNull);
      expect(AnnotationGeometry.lockedRatio(_rect(mw: 0, mh: 2)), isNull);
    });

    for (final (mw, mh) in [(4.0, 2.0), (2.0, 4.0), (4.0, 4.0)]) {
      test('corner drag keeps $mw:$mh whatever direction the finger goes', () {
        final ratio = mw / mh;
        for (final p in const [Offset(900, 420), Offset(620, 780), Offset(560, 450), Offset(700, 700)]) {
          final a = _rect(mw: mw, mh: mh);
          AnnotationGeometry.fitToRatio(a, ratio, image: image);
          AnnotationGeometry.resizeFromCornerLocked(a, AnnotationHandle.bottomRight, p, ratio, image: image);
          expect(a.w / a.h, closeTo(ratio, 1e-9));
          expect(a.w, greaterThan(0));
        }
      });
    }

    test('stays inside the photo (shrinks, never distorts) and the opposite corner stays put', () {
      final a = _rect(mw: 4, mh: 2, w: 200, h: 100);
      final tl = Offset(a.x - a.w / 2, a.y - a.h / 2);
      AnnotationGeometry.resizeFromCornerLocked(a, AnnotationHandle.bottomRight, const Offset(5000, 5000), 2, image: image);
      expect(a.x + a.w / 2, lessThanOrEqualTo(image.width + 1e-9));
      expect(a.y + a.h / 2, lessThanOrEqualTo(image.height + 1e-9));
      expect(a.w / a.h, closeTo(2, 1e-9));
      expect(Offset(a.x - a.w / 2, a.y - a.h / 2).dx, closeTo(tl.dx, 1e-9));
      expect(Offset(a.x - a.w / 2, a.y - a.h / 2).dy, closeTo(tl.dy, 1e-9));
    });

    test('dragging past the opposite corner never gives a zero / negative box', () {
      final a = _rect(mw: 4, mh: 2, w: 200, h: 100);
      AnnotationGeometry.resizeFromCornerLocked(a, AnnotationHandle.bottomRight, const Offset(0, 0), 2, minSize: 8, image: image);
      expect(a.w, greaterThanOrEqualTo(16));
      expect(a.h, greaterThanOrEqualTo(8));
    });

    test('rotated marking still keeps the ratio', () {
      final a = _rect(mw: 4, mh: 2, w: 200, h: 100, rot: 0.6);
      AnnotationGeometry.resizeFromCornerLocked(a, AnnotationHandle.topLeft, const Offset(300, 250), 2, image: image);
      expect(a.w / a.h, closeTo(2, 1e-9));
    });

    test('fitToRatio keeps the centre and pulls a too-large box back inside a portrait / landscape photo', () {
      final a = _rect(x: 500, y: 400, w: 300, h: 300);
      AnnotationGeometry.fitToRatio(a, 2, image: image);
      expect(a.w / a.h, closeTo(2, 1e-9));
      expect((a.x, a.y), (500.0, 400.0));
      final big = _rect(x: 100, y: 100, w: 900, h: 900);
      AnnotationGeometry.fitToRatio(big, 0.5, image: const Size(600, 1000));
      expect(big.w / big.h, closeTo(0.5, 1e-9));
      expect(big.x - big.w / 2, greaterThanOrEqualTo(-1e-9));
      expect(big.y - big.h / 2, greaterThanOrEqualTo(-1e-9));
      expect(big.y + big.h / 2, lessThanOrEqualTo(1000 + 1e-9));
    });

    test('an older marking without measurement keeps its saved geometry (fit is not applied)', () {
      final a = _rect(w: 300, h: 120);
      final r = AnnotationGeometry.lockedRatio(a);
      if (r != null) AnnotationGeometry.fitToRatio(a, r, image: image);
      expect((a.w, a.h), (300.0, 120.0));
    });
  });

  group('Photo Editor size -> Board Details', () {
    Future<(AppController, Board)> group(SizeMode mode) async {
      final ctrl = AppController(store: MemoryLocalStore());
      await ctrl.init();
      ctrl.loginWithPin(DemoAccounts.vendorPin);
      final created = ctrl.addBoard('s_lakshmi')
        ..mediaCode = SignageCatalog.gsb
        ..sizeMode = mode
        ..width = 3
        ..height = 2;
      ctrl.increaseQuantity('s_lakshmi', created, 2);
      ctrl.touchBoard('s_lakshmi', created);
      final b = ctrl.shop('s_lakshmi')!.boards.firstWhere((x) => x.id == created.id);
      if (mode == SizeMode.different) {
        b.units[0]..width = 3..height = 2;
        b.units[1]..width = 6..height = 2;
        ctrl.touchBoard('s_lakshmi', b);
      }
      return (ctrl, ctrl.shop('s_lakshmi')!.boards.firstWhere((x) => x.id == b.id));
    }

    test('3 × 2 changed to 4 × 2 ft updates only that board', () async {
      final (ctrl, b) = await group(SizeMode.different);
      final u1 = b.units[0], u2 = b.units[1];
      expect(applyAnnotationResult(ctrl, 's_lakshmi', b, 'p1',
          AnnotationEditorResult(annotations: const [], applyWidth: 4, applyHeight: 2, applyUnit: MeasureUnit.ft, applyUnitId: u1.id)), isTrue);
      expect((b.widthOf(u1), b.heightOf(u1)), (4.0, 2.0));
      expect((b.widthOf(u2), b.heightOf(u2)), (6.0, 2.0));
    });

    test('a size typed in inches is converted to the board unit (48 × 24 in = 4 × 2 ft)', () async {
      final (ctrl, b) = await group(SizeMode.different);
      final u1 = b.units[0];
      applyAnnotationResult(ctrl, 's_lakshmi', b, 'p1',
          AnnotationEditorResult(annotations: const [], applyWidth: 48, applyHeight: 24, applyUnit: MeasureUnit.inch, applyUnitId: u1.id));
      expect(b.unit, MeasureUnit.ft);
      expect((b.widthOf(u1), b.heightOf(u1)), (4.0, 2.0));
    });

    test('a board id that is not in this group changes nothing', () async {
      final (ctrl, b) = await group(SizeMode.different);
      expect(applyAnnotationResult(ctrl, 's_lakshmi', b, 'p1',
          AnnotationEditorResult(annotations: const [], applyWidth: 9, applyHeight: 9, applyUnit: MeasureUnit.ft, applyUnitId: 'other-shop-unit')), isFalse);
      expect((b.widthOf(b.units[0]), b.widthOf(b.units[1])), (3.0, 6.0));
    });

    test('no size (Skip) changes nothing', () async {
      final (ctrl, b) = await group(SizeMode.same);
      expect(applyAnnotationResult(ctrl, 's_lakshmi', b, 'p1', AnnotationEditorResult(annotations: const [])), isFalse);
      expect((b.width, b.height), (3.0, 2.0));
    });
  });
}
