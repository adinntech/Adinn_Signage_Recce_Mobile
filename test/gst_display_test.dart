import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/core/utils/gst.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/features/drawing/drawing_2d_painter.dart';
import 'package:signage_recce/features/drawing/drawing_labels.dart';
import 'package:signage_recce/features/drawing/signage_geometry.dart';
import 'package:signage_recce/features/live_recce/data/board_render_export.dart';

/// Optional shop GST number: one display rule for the 2D drawing and every PDF.
Future<void> _loadFonts() async {
  final tamil = FontLoader('NotoSansTamil');
  for (final f in ['Regular', 'Bold']) {
    tamil.addFont(Future.value(ByteData.sublistView(File('assets/fonts/NotoSansTamil-$f.ttf').readAsBytesSync())));
  }
  await tamil.load();
  final root = Platform.environment['FLUTTER_ROOT'];
  final rob = File('${root ?? ''}/bin/cache/artifacts/material_fonts/roboto-regular.ttf');
  if (root != null && rob.existsSync()) {
    final l = FontLoader('Roboto')..addFont(Future.value(ByteData.sublistView(rob.readAsBytesSync())));
    await l.load();
  }
}

DrawingInfo _info(String gst) => DrawingInfo(
      projectName: 'South Zone',
      shopName: 'Iruvar paintings',
      shopAddress: 'T. Nagar, Chennai',
      boardName: 'GSB-01',
      drawnBy: 'Test person',
      date: '05 Dec 2026',
      gstNo: gst,
    );

void main() {
  group('Gst display helpers', () {
    test('saved value is shown; null, empty and whitespace-only become "-"', () {
      expect(Gst.display('33ABCDE1234F1Z0'), '33ABCDE1234F1Z0');
      expect(Gst.display('  33ABCDE1234F1Z0 '), '33ABCDE1234F1Z0');
      expect(Gst.display(null), '-');
      expect(Gst.display(''), '-');
      expect(Gst.display('   \t'), '-');
      expect(Gst.display('null'), 'null', reason: 'only real emptiness is replaced; the value is never altered');
    });

    test('English and Tamil captions; the number itself is never translated', () {
      expect(Gst.line('33ABCDE1234F1Z0'), 'GST No : 33ABCDE1234F1Z0');
      expect(Gst.line(''), 'GST No : -');
      expect(Gst.line('33ABCDE1234F1Z0', tamil: true), 'GST எண் : 33ABCDE1234F1Z0');
      expect(Gst.line(null, tamil: true), 'GST எண் : -');
      expect(DrawingLabels.english.gst('33ABCDE1234F1Z0'), 'GST No : 33ABCDE1234F1Z0');
      expect(DrawingLabels.tamilLabels.gst(''), 'GST எண் : -');
    });
  });

  group('2D drawing, GST line below the Site Details Summary', () {
    SignageGeometry geo() {
      final b = Board(id: 'b1', name: 'GSB-01', mediaCode: SignageCatalog.gsb, width: 8, height: 3);
      return SignageGeometry.fromBoard(b);
    }

    testWidgets('renders with a GST number, without one, and in Tamil (PNGs kept for visual inspection)', (t) async {
      await t.runAsync(() async {
        await _loadFonts();
        Future<Uint8List> render(String gst, {bool tamil = false}) {
          const sheet = Drawing2DPainter.sheet;
          return paintToPng(
            Drawing2DPainter(geo: geo(), info: _info(gst), brand: 'South Zone', labels: DrawingLabels(tamil: tamil)),
            sheet,
            pixelRatio: 1,
          );
        }

        final withGst = await render('33ABCDE1234F1Z0');
        final without = await render('');
        final blank = await render('   ');
        final ta = await render('33ABCDE1234F1Z0', tamil: true);
        for (final p in [withGst, without, ta]) {
          expect(p.sublist(1, 4), [0x50, 0x4E, 0x47]);
        }
        // The GST line is part of the sheet: a number and "-" draw differently; whitespace-only equals empty.
        expect(withGst, isNot(equals(without)));
        expect(blank, equals(without));
        for (final e in {'en_gst': withGst, 'en_nogst': without, 'ta_gst': ta}.entries) {
          File('build/export/gst_drawing_${e.key}.png')
            ..createSync(recursive: true)
            ..writeAsBytesSync(e.value);
        }
      });
    });
  });
}
