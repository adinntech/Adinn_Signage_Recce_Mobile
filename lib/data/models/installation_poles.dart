import '../catalog/signage_catalog.dart';
import 'enums.dart';

/// Authoritative INSTALLATION POLE calculation for one physical board.
///
/// This is about ground-mounted installation poles ONLY. It is completely
/// separate from the internal fabrication frame pipes of GSB/NLB boards.
///
/// Reference convention: ground level = 0 ft. Default pole bottom = -2.5 ft,
/// pole top = +7.5 ft, total pole length = 10 ft. The board top is aligned
/// with the pole top; board bottom clearance = above-ground height - height.
class InstallationPoles {
  const InstallationPoles._({
    required this.applicable,
    required this.installationCode,
    required this.widthFt,
    required this.heightFt,
    required this.totalPoles,
    required this.mainPoles,
    required this.additionalPoles,
    required this.positionsFt,
    required this.edgeOffsetFt,
    required this.spacingFt,
    required this.totalLengthFt,
    required this.embedmentFt,
    required this.aboveGroundFt,
    required this.boardTopFt,
    required this.boardBottomClearanceFt,
    required this.valid,
  });

  static const double edgeOffset = 0.5;
  static const double defaultTotalLengthFt = 10.0;
  static const double defaultEmbedmentFt = 2.5;
  static const double defaultAboveGroundFt = 7.5;

  final bool applicable;
  final String installationCode;
  final double widthFt;
  final double heightFt;
  final int totalPoles;
  final int mainPoles;
  final int additionalPoles;
  final List<double> positionsFt;
  final double edgeOffsetFt;
  final double spacingFt;
  final double totalLengthFt;
  final double embedmentFt;
  final double aboveGroundFt;
  final double boardTopFt;
  final double boardBottomClearanceFt;
  final bool valid;

  bool get supportPolesRequired => additionalPoles > 0;

  /// Total ground-mounted poles from board width in FEET.
  static int totalForWidthFt(double widthFt) {
    if (widthFt <= 8.5) return 2;
    if (widthFt <= 12) return 3;
    if (widthFt < 15) return 4;
    if (widthFt < 20) return 5;
    return 6;
  }

  static const noneValue = InstallationPoles._(
    applicable: false,
    installationCode: '',
    widthFt: 0,
    heightFt: 0,
    totalPoles: 0,
    mainPoles: 0,
    additionalPoles: 0,
    positionsFt: const [],
    edgeOffsetFt: 0,
    spacingFt: 0,
    totalLengthFt: defaultTotalLengthFt,
    embedmentFt: defaultEmbedmentFt,
    aboveGroundFt: defaultAboveGroundFt,
    boardTopFt: 0,
    boardBottomClearanceFt: 0,
    valid: false,
  );

  factory InstallationPoles.none() => noneValue;

  factory InstallationPoles({
    required String? installationCode,
    required double widthFt,
    required double heightFt,
    double? embedmentFt,
    double? totalLengthFt,
  }) {
    final single = installationCode == SignageCatalog.singlePole;
    final doublePole = installationCode == SignageCatalog.doublePole;
    final applicable = single || doublePole;

    final finite = widthFt.isFinite && heightFt.isFinite;
    final w = finite && widthFt > 0 ? widthFt : 0.0;
    final h = finite && heightFt > 0 ? heightFt : 0.0;

    // Explicit saved dimensions are preserved (never silently clamped);
    // an impossible combination is flagged through `valid` instead.
    final totalLen = totalLengthFt != null && totalLengthFt.isFinite
        ? totalLengthFt
        : defaultTotalLengthFt;
    final embed = embedmentFt ?? defaultEmbedmentFt;
    final validEmbed =
        embed.isFinite && embed > 0 && totalLen > 0 && embed < totalLen;
    final effEmbed = embed.isFinite ? embed : defaultEmbedmentFt;
    final above = totalLen - effEmbed;

    // Board top aligns with the pole top (7.5 ft default).
    final top = applicable ? above : 0.0;
    final bottomClearance = applicable ? above - h : 0.0;

    if (!applicable) {
      return InstallationPoles._(
        applicable: false,
        installationCode: installationCode ?? '',
        widthFt: w,
        heightFt: h,
        totalPoles: 0,
        mainPoles: 0,
        additionalPoles: 0,
        positionsFt: const [],
        edgeOffsetFt: 0,
        spacingFt: 0,
        totalLengthFt: totalLen,
        embedmentFt: effEmbed,
        aboveGroundFt: above,
        boardTopFt: top,
        boardBottomClearanceFt: bottomClearance,
        valid: false,
      );
    }

    if (single) {
      return InstallationPoles._(
        applicable: true,
        installationCode: installationCode!,
        widthFt: w,
        heightFt: h,
        totalPoles: 1,
        mainPoles: 1,
        additionalPoles: 0,
        positionsFt: [w / 2],
        edgeOffsetFt: 0,
        spacingFt: 0,
        totalLengthFt: totalLen,
        embedmentFt: effEmbed,
        aboveGroundFt: above,
        boardTopFt: top,
        boardBottomClearanceFt: bottomClearance,
        valid: finite && w > 0 && h > 0 && bottomClearance > 0 && validEmbed,
      );
    }

    final n = totalForWidthFt(w);
    // Board must accommodate the two 0.5 ft outer-centre offsets.
    final enough = w > 2 * edgeOffset;
    final span = w - 2 * edgeOffset;
    final spacing = n > 1 && enough ? span / (n - 1) : 0.0;
    final positions = <double>[
      for (var i = 0; i < n; i++)
        if (enough) edgeOffset + i * spacing,
    ];
    return InstallationPoles._(
      applicable: true,
      installationCode: installationCode!,
      widthFt: w,
      heightFt: h,
      totalPoles: n,
      mainPoles: 2,
      additionalPoles: n - 2,
      positionsFt: positions,
      edgeOffsetFt: edgeOffset,
      spacingFt: spacing,
      totalLengthFt: totalLen,
      embedmentFt: effEmbed,
      aboveGroundFt: above,
      boardTopFt: top,
      boardBottomClearanceFt: bottomClearance,
      valid:
          finite &&
          w > 2 * edgeOffset &&
          h > 0 &&
          bottomClearance > 0 &&
          validEmbed,
    );
  }

  /// Build from a physical board (uses its own width/height/unit).
  factory InstallationPoles.forUnit(
    String? installationCode,
    double? width,
    double? height,
    MeasureUnit unit, {
    double? embedmentFt,
    double? totalLengthFt,
  }) {
    final w = width == null ? 0.0 : unit.toFeet(width);
    final h = height == null ? 0.0 : unit.toFeet(height);
    return InstallationPoles(
      installationCode: installationCode,
      widthFt: w,
      heightFt: h,
      embedmentFt: embedmentFt,
      totalLengthFt: totalLengthFt,
    );
  }

  /// Centred coordinates for 3D/AR models (board centre = 0).
  List<double> get centredPositionsFt => [
    for (final x in positionsFt) x - widthFt / 2,
  ];
}
