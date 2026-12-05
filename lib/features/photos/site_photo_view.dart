import 'dart:typed_data';
import '../../l10n/l10n.dart';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show consolidateHttpClientResponseBytes;
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_file_row.dart' show appNetworkImage;
import '../../data/storage/web_media.dart';
import '../../data/models/models.dart';
import '../annotation/annotation_painter.dart';

/// Shows a captured site photo (file on device) or a built-in demo photo,
/// stretched to fill its parent. Parents keep the photo's aspect ratio.
class SitePhotoImage extends StatelessWidget {
  const SitePhotoImage(this.photo, {super.key, this.cacheWidth});

  final SitePhoto photo;
  final int? cacheWidth;

  @override
  Widget build(BuildContext context) {
    if (photo.isDemo) {
      return CustomPaint(
        painter: DemoShopfrontPainter(photo.demoSeed),
        child: const SizedBox.expand(),
      );
    }
    if (photo.path.startsWith('http')) {
      // appNetworkImage: in Chrome a plain <img> (no CORS check on the storage host).
      return _RemoteSitePhoto(url: photo.path, cacheWidth: cacheWidth);
    }
    final mem = isMemPath(photo.path) ? getMem(photo.path) : null;
    final ImageProvider provider = mem != null ? MemoryImage(mem) : FileImage(File(photo.path));
    return Image(
      image: cacheWidth == null ? provider : ResizeImage(provider, width: cacheWidth),
      fit: BoxFit.fill,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => Container(
        color: AdinnColors.line,
        alignment: Alignment.center,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.broken_image_outlined, color: AdinnColors.muted),
            SizedBox(height: 4),
            Text(context.ui('Photo not found on device'),
              style: TextStyle(fontSize: 11, color: AdinnColors.muted),
            ),
          ],
        ),
      ),
    );
  }
}

/// A stored photo. When the picture cannot be loaded it says so ("Image unavailable") and offers Retry (an expired signed link or a
/// picture still being processed); it never claims the file is missing.
class _RemoteSitePhoto extends StatefulWidget {
  const _RemoteSitePhoto({required this.url, this.cacheWidth});
  final String url;
  final int? cacheWidth;

  @override
  State<_RemoteSitePhoto> createState() => _RemoteSitePhotoState();
}

class _RemoteSitePhotoState extends State<_RemoteSitePhoto> {
  var _attempt = 0;

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: ValueKey('remote-photo-$_attempt'),
      child: appNetworkImage(
        widget.url,
        fit: BoxFit.fill,
        cacheWidth: widget.cacheWidth,
        loadingBuilder: (_, child, progress) => progress == null
            ? child
            : Container(color: AdinnColors.line, alignment: Alignment.center, child: const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2))),
        errorBuilder: (_, _, _) => Container(
          color: AdinnColors.line,
          alignment: Alignment.center,
          child: InkWell(
            key: const Key('photo-retry'),
            onTap: () {
              // Drop the cached failure, then build the picture again.
              PaintingBinding.instance.imageCache.evict(widget.url);
              setState(() => _attempt++);
            },
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              const Icon(Icons.broken_image_outlined, color: AdinnColors.muted),
              const SizedBox(height: 4),
              Text(context.ui('Image unavailable'), style: const TextStyle(fontSize: 11, color: AdinnColors.muted)),
              Text(context.ui('Tap to retry'), style: const TextStyle(fontSize: 11, color: AdinnColors.info, fontWeight: FontWeight.w700)),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Photo with its saved annotations drawn on top (read-only).
class AnnotatedPhotoView extends StatelessWidget {
  const AnnotatedPhotoView(
    this.photo, {
    super.key,
    this.borderRadius = 10,
    this.cacheWidth,
  });

  final SitePhoto photo;
  final double borderRadius;
  final int? cacheWidth;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(borderRadius),
      child: AspectRatio(
        aspectRatio: photo.aspectRatio,
        child: Stack(
          fit: StackFit.expand,
          children: [
            SitePhotoImage(photo, cacheWidth: cacheWidth),
            CustomPaint(
              painter: AnnotationPainter(
                annotations: photo.annotations,
                imageSize: Size(
                  photo.width.toDouble(),
                  photo.height.toDouble(),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Paints a stylised shop front so the full photo → annotation → drawing
/// journey can be demoed on emulators without a real camera scene.
/// Designed for a 1200×900 canvas and scaled to any size.
class DemoShopfrontPainter extends CustomPainter {
  DemoShopfrontPainter(this.seed);

  final int seed;

  static const _walls = [
    Color(0xFFF2E3C6),
    Color(0xFFDDE7EE),
    Color(0xFFF5D6C6),
    Color(0xFFE3EBD3),
    Color(0xFFE9E1F2),
    Color(0xFFF4EBD0),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 1200, size.height / 900);
    final rnd = math.Random(seed);
    final wall = _walls[seed.abs() % _walls.length];

    // Sky
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 1200, 900),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF9CC9F0), Color(0xFFE4F1FB)],
        ).createShader(const Rect.fromLTWH(0, 0, 1200, 500)),
    );

    // Neighbour buildings
    final grey = Paint()..color = const Color(0xFFC9CCD1);
    canvas.drawRect(const Rect.fromLTWH(0, 120, 150, 600), grey);
    canvas.drawRect(const Rect.fromLTWH(1050, 160, 150, 560), grey);

    // Main building
    canvas.drawRect(
      const Rect.fromLTWH(150, 90, 900, 630),
      Paint()..color = wall,
    );
    // Parapet
    canvas.drawRect(
      const Rect.fromLTWH(140, 70, 920, 30),
      Paint()..color = wall.withValues(alpha: 1).withRed(200),
    );

    // Upper windows
    final glass = Paint()..color = const Color(0xFF7FA7C4);
    final frame = Paint()
      ..color = const Color(0xFF5B4A3A)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6;
    for (var i = 0; i < 3; i++) {
      final r = Rect.fromLTWH(230.0 + i * 290, 120, 160, 70);
      canvas.drawRect(r, glass);
      canvas.drawRect(r, frame);
    }

    // Fascia band (where signage normally goes)
    canvas.drawRect(
      const Rect.fromLTWH(170, 200, 860, 200),
      Paint()..color = wall.withValues(alpha: 1),
    );
    canvas.drawRect(
      const Rect.fromLTWH(170, 200, 860, 200),
      Paint()
        ..color = const Color(0x22000000)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4,
    );
    // Faded old board
    if (seed.isOdd) {
      canvas.drawRect(
        const Rect.fromLTWH(320, 240, 560, 120),
        Paint()..color = const Color(0x55FFFFFF),
      );
    }

    // Sunshade
    canvas.drawRect(
      const Rect.fromLTWH(160, 400, 880, 22),
      Paint()..color = const Color(0xFF8E8E8E),
    );

    // Rolling shutters
    final shutter = Paint()..color = const Color(0xFFB9BEC4);
    final line = Paint()
      ..color = const Color(0xFF8D939A)
      ..strokeWidth = 3;
    for (final x in [190.0, 620.0]) {
      final r = Rect.fromLTWH(x, 430, 390, 290);
      canvas.drawRect(r, shutter);
      for (var y = r.top + 12; y < r.bottom; y += 16) {
        canvas.drawLine(Offset(r.left, y), Offset(r.right, y), line);
      }
    }

    // Steps & footpath
    canvas.drawRect(
      const Rect.fromLTWH(150, 720, 900, 30),
      Paint()..color = const Color(0xFF9E9E9E),
    );
    canvas.drawRect(
      const Rect.fromLTWH(0, 750, 1200, 150),
      Paint()..color = const Color(0xFF5F6368),
    );
    final dash = Paint()
      ..color = Colors.white
      ..strokeWidth = 6;
    for (var x = 20.0; x < 1200; x += 120) {
      canvas.drawLine(Offset(x, 840), Offset(x + 60, 840), dash);
    }

    // Electric pole + wires for realism
    final pole = Paint()..color = const Color(0xFF6D6D6D);
    final px = 80.0 + rnd.nextInt(40);
    canvas.drawRect(Rect.fromLTWH(px, 60, 14, 700), pole);
    canvas.drawLine(
      Offset(px, 80),
      const Offset(1200, 110),
      Paint()
        ..color = const Color(0xFF333333)
        ..strokeWidth = 2,
    );

    // "DEMO PHOTO" watermark
    final tp = TextPainter(
      text: const TextSpan(
        text: 'SAMPLE SITE PHOTO',
        style: TextStyle(
          color: Color(0x66FFFFFF),
          fontSize: 34,
          fontWeight: FontWeight.w900,
          letterSpacing: 4,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    tp.paint(canvas, Offset(600 - tp.width / 2, 860 - tp.height / 2));
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant DemoShopfrontPainter oldDelegate) =>
      oldDelegate.seed != seed;
}

/// How long a photo of the server may take to arrive before it is given up (the report then shows it as not available).
const kPhotoFetchTimeout = Duration(seconds: 30);

/// The bytes of a photo: a file on the device, or (a photo of the server) the picture behind its link. Null when it cannot be read
/// (missing, refused, expired link) or does not arrive within [timeout]; never throws and never waits forever.
Future<Uint8List?> readPhotoBytes(String path, {Duration timeout = kPhotoFetchTimeout}) async {
  try {
    if (path.startsWith('http')) {
      final client = HttpClient()..connectionTimeout = timeout;
      try {
        return await () async {
          final res = await (await client.getUrl(Uri.parse(path))).close();
          if (res.statusCode != 200) return null;
          return await consolidateHttpClientResponseBytes(res);
        }().timeout(timeout);
      } finally {
        client.close(force: true);
      }
    }
    if (isMemPath(path)) return getMem(path);
    final file = File(path);
    if (!await file.exists()) return null;
    return await file.readAsBytes();
  } catch (_) {
    return null;
  }
}

extension SitePhotoName on SitePhoto {
  /// "Front view #2" (angle label, translated, and the server's stable number once the photo is uploaded). Display only.
  String shownName(BuildContext c) => angleNo == null ? c.ui(label) : '${c.ui(label)} #$angleNo';

  /// True when the photo has saved drawings: it then has a Drawing Photo next to its Original Photo.
  bool get hasDrawing => annotations.isNotEmpty || !markup.isEmpty;
}
