import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/models/enums.dart';
import 'package:signage_recce/data/models/installation_poles.dart';

InstallationPoles dbl(double w, [double h = 3]) => InstallationPoles(
  installationCode: SignageCatalog.doublePole,
  widthFt: w,
  heightFt: h,
);

void main() {
  group('Double Pole width thresholds', () {
    final expected = <double, int>{
      6: 2,
      8: 2,
      8.49: 2,
      8.5: 2,
      8.51: 3,
      9: 3,
      10: 3,
      11.99: 3,
      12: 3,
      12.01: 4,
      13: 4,
      14.99: 4,
      15: 5,
      16: 5,
      19.99: 5,
      20: 6,
      20.01: 6,
      25: 6,
      30: 6,
    };
    expected.forEach((w, n) {
      test('$w ft -> $n poles, equal spacing, offsets', () {
        final p = dbl(w);
        expect(p.totalPoles, n);
        expect(p.mainPoles, 2);
        expect(p.additionalPoles, n - 2);
        expect(p.supportPolesRequired, n > 2);
        expect(p.positionsFt.first, closeTo(0.5, 1e-9));
        expect(p.positionsFt.last, closeTo(w - 0.5, 1e-9));
        final sp = (w - 1) / (n - 1);
        expect(p.spacingFt, closeTo(sp, 1e-9));
        for (var i = 1; i < n; i++) {
          expect(p.positionsFt[i] - p.positionsFt[i - 1], closeTo(sp, 1e-9));
        }
        expect(p.centredPositionsFt.first, closeTo(-(w / 2 - 0.5), 1e-9));
        expect(p.aboveGroundFt, 7.5);
        expect(p.embedmentFt, 2.5);
        expect(p.totalLengthFt, 10);
      });
    });
  });

  test('approved coordinate table', () {
    final table = <double, List<double>>{
      8.5: [0.5, 8],
      10: [0.5, 5, 9.5],
      12: [0.5, 6, 11.5],
      13: [0.5, 4.5, 8.5, 12.5],
      15: [0.5, 4, 7.5, 11, 14.5],
      20: [0.5, 4.3, 8.1, 11.9, 15.7, 19.5],
    };
    table.forEach((w, xs) {
      final p = dbl(w);
      expect(p.positionsFt.length, xs.length);
      for (var i = 0; i < xs.length; i++) {
        expect(p.positionsFt[i], closeTo(xs[i], 1e-9), reason: '$w[$i]');
      }
    });
  });

  test('unit conversion preserves exact thresholds', () {
    InstallationPoles u(double v, MeasureUnit unit) =>
        InstallationPoles.forUnit(SignageCatalog.doublePole, v, 36, unit);
    expect(u(102, MeasureUnit.inch).totalPoles, 2); // 8.5 ft
    expect(u(144, MeasureUnit.inch).totalPoles, 3); // 12 ft
    expect(u(180, MeasureUnit.inch).totalPoles, 5); // 15 ft
    expect(u(240, MeasureUnit.inch).totalPoles, 6); // 20 ft
    expect(u(8.5 * 304.8, MeasureUnit.mm).totalPoles, 2);
    expect(u(12 * 304.8, MeasureUnit.mm).totalPoles, 3);
  });

  test('Single Pole: one centred pole, no intermediates, 6x3 clearance', () {
    final p = InstallationPoles(
      installationCode: SignageCatalog.singlePole,
      widthFt: 6,
      heightFt: 3,
    );
    expect(p.totalPoles, 1);
    expect(p.additionalPoles, 0);
    expect(p.positionsFt, [3.0]);
    expect(p.centredPositionsFt, [0.0]);
    expect(p.boardTopFt, 7.5);
    expect(p.boardBottomClearanceFt, 4.5);
    expect(p.valid, isTrue);
    final wide = InstallationPoles(
      installationCode: SignageCatalog.singlePole,
      widthFt: 20,
      heightFt: 3,
    );
    expect(wide.totalPoles, 1);
  });

  test('custom saved dimensions are preserved, not overwritten', () {
    final p = InstallationPoles(
      installationCode: SignageCatalog.doublePole,
      widthFt: 10,
      heightFt: 3,
      totalLengthFt: 12,
      embedmentFt: 3,
    );
    expect(p.totalLengthFt, 12);
    expect(p.embedmentFt, 3);
    expect(p.aboveGroundFt, 9);
    expect(p.boardBottomClearanceFt, 6);
    expect(p.valid, isTrue);
  });

  test('invalid geometry is flagged, never silently clamped', () {
    expect(dbl(10, 8).valid, isFalse); // clearance <= 0
    expect(dbl(0.8).valid, isFalse); // cannot hold 0.5 ft offsets
    expect(dbl(double.nan).valid, isFalse);
    expect(dbl(10, -1).valid, isFalse);
    final bad = InstallationPoles(
      installationCode: SignageCatalog.doublePole,
      widthFt: 10,
      heightFt: 3,
      embedmentFt: 10,
    );
    expect(bad.valid, isFalse);
    expect(bad.embedmentFt, 10);
  });

  test('other installations have no ground poles', () {
    final p = InstallationPoles(
      installationCode: SignageCatalog.wallMount,
      widthFt: 6,
      heightFt: 3,
    );
    expect(p.applicable, isFalse);
    expect(p.totalPoles, 0);
  });
}
