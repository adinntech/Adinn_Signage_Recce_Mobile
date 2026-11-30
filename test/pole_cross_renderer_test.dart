import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/models/installation_poles.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/features/drawing/signage_geometry.dart';
import 'package:signage_recce/features/model3d/parametric_builder.dart';
import 'package:signage_recce/features/model3d/signage_spec.dart';

const _ft = 304.8;

/// Centre X (ft) of every vertical ground-standing pole shaft in the model.
List<double> _shaftCentres(ParametricModel m) {
  final out = <double>[];
  for (final s in m.solidsOf('poles')) {
    final pts = [for (final f in s.faces) ...f.points];
    final ys = pts.map((p) => p.y);
    final minY = ys.reduce((a, b) => a < b ? a : b);
    final maxY = ys.reduce((a, b) => a > b ? a : b);
    if (minY.abs() < 1e-9 && maxY > 1) {
      final xs = pts.map((p) => p.x);
      out.add(
        (xs.reduce((a, b) => a < b ? a : b) +
                xs.reduce((a, b) => a > b ? a : b)) /
            2,
      );
    }
  }
  out.sort();
  return out;
}

Board _board(double w, double h, String inst) => Board(
  id: 'b',
  name: 'B',
  mediaCode: SignageCatalog.gsb,
  installationCode: inst,
  width: w,
  height: h,
);

void main() {
  const sizes = <(double, double)>[
    (8, 3),
    (8.5, 3),
    (10, 5),
    (12, 4),
    (13, 6),
    (15, 4),
    (16, 6),
    (20, 6),
    (30, 6),
  ];

  for (final (w, h) in sizes) {
    test('Double Pole $w x $h: engine == 2D geometry == 3D coordinates', () {
      final b = _board(w, h, SignageCatalog.doublePole);
      final u = b.units.first;
      final engine = InstallationPoles(
        installationCode: SignageCatalog.doublePole,
        widthFt: w,
        heightFt: h,
      );

      // 2D / geometry adapter uses the same calculation.
      final g = SignageGeometry.fromBoard(b, unit: u);
      expect(g.effectivePoles.totalPoles, engine.totalPoles);
      expect(g.effectivePoles.positionsFt, engine.positionsFt);
      expect(g.poleGapFt, closeTo(engine.spacingFt, 1e-9));

      // Spec (feeds 3D, Live Preview, AR builder input and PDF sheet).
      final spec = SignageModelSpec.of(b, u);
      expect(spec[SpecField.poleCount], engine.totalPoles.toDouble());
      expect(spec.widthMm, closeTo(w * _ft, 1e-6));
      expect(
        spec[SpecField.poleSpacing],
        closeTo(engine.spacingFt * _ft, 1e-6),
      );
      expect(
        spec[SpecField.poleEmbedment],
        closeTo(engine.embedmentFt * _ft, 1e-6),
      );

      // Actual 3D mesh coordinates (centred on the board).
      final xs = _shaftCentres(ParametricModelBuilder.build(spec));
      expect(xs.length, engine.totalPoles);
      for (var i = 0; i < xs.length; i++) {
        expect(
          xs[i],
          closeTo(engine.centredPositionsFt[i], 1e-6),
          reason: '$w x $h pole $i',
        );
      }
    });
  }

  test('Single Pole 6 x 3: one centred shaft, 4.5 ft clearance', () {
    final b = _board(6, 3, SignageCatalog.singlePole);
    final spec = SignageModelSpec.of(b, b.units.first);
    expect(spec[SpecField.poleCount], 1);
    expect(spec[SpecField.mountingHeight], closeTo(4.5 * _ft, 1e-6));
    final xs = _shaftCentres(ParametricModelBuilder.build(spec));
    expect(xs, hasLength(1));
    expect(xs.single, closeTo(0, 1e-6));
  });

  test('each physical board recalculates from its own width', () {
    final b = Board(
      id: 'b',
      name: 'B',
      mediaCode: SignageCatalog.gsb,
      installationCode: SignageCatalog.doublePole,
      width: 8,
      height: 3,
      quantity: 2,
      sizeMode: SizeMode.different,
      units: [
        SignageUnit(id: 'u1'),
        SignageUnit(id: 'u2'),
      ],
    );
    b.units[0]
      ..width = 8
      ..height = 3;
    b.units[1]
      ..width = 13
      ..height = 6;
    final s1 = SignageModelSpec.of(b, b.units[0]);
    final s2 = SignageModelSpec.of(b, b.units[1]);
    expect(s1[SpecField.poleCount], 2);
    expect(s2[SpecField.poleCount], 4);
    // Width change 13 -> 15 updates automatically, no reselection.
    b.units[0]
      ..width = 8
      ..height = 3;
    b.units[1].width = 15;
    expect(SignageModelSpec.of(b, b.units[1])[SpecField.poleCount], 5);
  });
}
