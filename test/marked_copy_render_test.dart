import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/features/live_recce/data/photo_shrink.dart';
import 'package:signage_recce/features/survey/photo_render.dart';

/// The marked copy that goes to the server is a burned-in picture at the photo's real pixel proportions, a JPEG the server accepts
/// (a picture, under its 3 MB limit once shrunk). Drawn from the built-in demo photo (no file needed).

SitePhoto _photo({List<Annotation> marks = const [], int w = 800, int h = 600}) =>
    SitePhoto(id: 'p', path: '${SitePhoto.demoPrefix}3', label: 'Front view', capturedAt: DateTime(2026), width: w, height: h, annotations: [...marks]);

img.Image _decode(Uint8List b) => img.decodeJpg(b)!;

void main() {
  testWidgets('the marked picture keeps the photo size, is a JPEG and differs from the plain one where the mark is drawn', (tester) async {
    await tester.runAsync(() async {
      final plain = await renderMarkedPhotoJpeg(_photo());
      final marked = await renderMarkedPhotoJpeg(_photo(marks: [Annotation(id: 'r', type: AnnotationType.rectangle, x: 100, y: 100, w: 400, h: 300, thickness: 6)]));
      expect(plain, isNotNull);
      expect(marked, isNotNull);
      expect(photoExtension(marked!), 'jpg');
      final a = _decode(plain!);
      final b = _decode(marked);
      expect((a.width, a.height), (800, 600));
      expect((b.width, b.height), (800, 600));
      // the rectangle's left edge (x = 100, y between 100 and 400) is red in the marked copy, not in the plain one
      final p = b.getPixel(100, 250);
      final q = a.getPixel(100, 250);
      expect(p.r.toInt() > 150 && p.g.toInt() < 110 && p.b.toInt() < 110, isTrue, reason: 'marked pixel r=${p.r} g=${p.g} b=${p.b}');
      expect(q.r.toInt() > 150 && q.g.toInt() < 110 && q.b.toInt() < 110, isFalse);
    });
  });

  testWidgets('text and freehand marks are burned in too, and a portrait photo keeps its proportions', (tester) async {
    await tester.runAsync(() async {
      final plain = _decode((await renderMarkedPhotoJpeg(_photo(w: 600, h: 900)))!);
      final marked = _decode((await renderMarkedPhotoJpeg(_photo(w: 600, h: 900, marks: [
        Annotation(id: 'f', type: AnnotationType.freehand, thickness: 8, points: [50, 50, 200, 80, 400, 300, 500, 700]),
        Annotation(id: 't', type: AnnotationType.text, x: 100, y: 800, label: 'Fix here'),
        Annotation(id: 'a', type: AnnotationType.arrow, x: 100, y: 500, x2: 400, y2: 500, thickness: 6),
      ])))!);
      expect((marked.width, marked.height), (600, 900));
      var changed = 0;
      for (var y = 0; y < 900; y += 3) {
        for (var x = 0; x < 600; x += 3) {
          final p = plain.getPixel(x, y), m = marked.getPixel(x, y);
          if ((p.r - m.r).abs() + (p.g - m.g).abs() + (p.b - m.b).abs() > 60) changed++;
        }
      }
      expect(changed, greaterThan(100), reason: 'the marks are drawn into the picture');
    });
  });

  testWidgets('a large marked picture is shrunk under the server limit', (tester) async {
    await tester.runAsync(() async {
      final noisy = img.Image(width: 2400, height: 1800);
      var seed = 123456789; // plain noise does not compress: the PNG is far over the limit
      int next() {
        seed ^= (seed << 13) & 0xffffffff;
        seed ^= seed >> 17;
        seed ^= (seed << 5) & 0xffffffff;
        return seed & 255;
      }
      for (var y = 0; y < 1800; y++) {
        for (var x = 0; x < 2400; x++) {
          noisy.setPixelRgb(x, y, next(), next(), next());
        }
      }
      final big = Uint8List.fromList(img.encodePng(noisy));
      expect(big.length, greaterThan(serverPhotoLimitBytes));
      final small = await shrinkPhoto(big);
      expect(small.length, lessThanOrEqualTo(serverPhotoLimitBytes));
      expect(photoExtension(small), 'jpg');
    });
  });
}
