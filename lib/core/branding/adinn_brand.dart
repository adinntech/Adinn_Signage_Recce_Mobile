import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../l10n/l10n.dart';

/// Single source of truth for the supplied, unmodified Adinn logos.
///
/// English mode uses the English logo, Tamil mode the Tamil logo. Each keeps
/// its own aspect ratio (never stretched, never recoloured).
class AdinnBrand {
  AdinnBrand._();

  static const enAsset = 'assets/branding/adinn_logo_en.png';
  static const taAsset = 'assets/branding/adinn_logo_ta.png';

  /// Native pixel size of the bundled assets (width / height ratio source).
  static const enSize = Size(2922, 1182);
  static const taSize = Size(1050, 629);

  static String asset({required bool tamil}) => tamil ? taAsset : enAsset;
  static Size size({required bool tamil}) => tamil ? taSize : enSize;
  static double aspect({required bool tamil}) {
    final s = size(tamil: tamil);
    return s.width / s.height;
  }

  static final _bytes = <bool, Future<Uint8List>>{};
  static final _images = <bool, Future<ui.Image>>{};

  /// Encoded PNG bytes (for the PDF library).
  static Future<Uint8List> bytes({required bool tamil}) =>
      _bytes[tamil] ??= rootBundle
          .load(asset(tamil: tamil))
          .then((d) => d.buffer.asUint8List());

  /// Decoded image (for CustomPainter / PNG export). Cached per language.
  static Future<ui.Image> image({required bool tamil}) =>
      _images[tamil] ??= bytes(tamil: tamil).then((b) async {
        final codec = await ui.instantiateImageCodec(b);
        return (await codec.getNextFrame()).image;
      });
}

/// The Adinn logo in the current language, fitted into [height] with its
/// original aspect ratio, on a compact white plate so it stays legible on the
/// red dashboard header.
class AdinnLogoImage extends StatelessWidget {
  const AdinnLogoImage({
    super.key,
    this.height = 40,
    this.plate = false,
    this.tamil,
  });

  final double height;

  /// White rounded container behind the logo (for coloured backgrounds).
  final bool plate;

  /// Overrides the locale-derived language (tests / explicit callers).
  final bool? tamil;

  @override
  Widget build(BuildContext context) {
    final ta = tamil ?? context.isTamil;
    final image = Image.asset(
      AdinnBrand.asset(tamil: ta),
      height: height,
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
      semanticLabel: 'Adinn',
    );
    if (!plate) return image;
    return Container(
      padding: EdgeInsets.symmetric(horizontal: height * 0.18, vertical: height * 0.1),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(height * 0.22),
      ),
      child: image,
    );
  }
}
