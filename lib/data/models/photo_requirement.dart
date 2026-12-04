import 'evidence_policy.dart';
import 'models.dart';

/// Site Photos & Annotation completion of ONE MEDIA GROUP, checked PER PHYSICAL BOARD:
///   * every active physical board owns at least [minPhotos] distinct valid
///     original site photos (its marked photo counts as one of them). A photo
///     belongs to the board it was taken for (`unitIds`); a group of one board
///     owns every photo of the group. An untagged photo of a multi-board group
///     belongs to the board whose signage marking it carries;
///   * a valid saved signage marking for EACH active physical board of that
///     group, every board on a photo of its OWN (two boards of a quantity-2
///     group need two different photos).
///
/// Board 01 photos never count for Board 02; the total over all boards is never what is checked.
class PhotoRequirement {
  const PhotoRequirement({
    required this.photoCount,
    required this.markedCount,
    required this.totalUnits,
    required this.missingUnitIds,
    this.shortUnitIds = const [],
  });

  static const minPhotos = 2;

  final int photoCount;
  final int markedCount;
  final int totalUnits;
  final List<String> missingUnitIds;

  /// Boards that own fewer than [minPhotos] photos.
  final List<String> shortUnitIds;

  bool get needsPhotos => shortUnitIds.isNotEmpty || (totalUnits == 0 && photoCount < minPhotos);
  bool get needsMarkings => missingUnitIds.isNotEmpty;

  /// Backward-compatible aliases used by existing evidence tests/callers.
  bool get needsMarking => needsMarkings;
  int get markingCount => markedCount;
  bool get isComplete => totalUnits > 0 && !needsPhotos && !needsMarkings;

  /// Canonical (English) messages. UI-localize fixed wording with context.ui.
  List<String> get messages => [
    if (needsPhotos)
      (photoCount == 0
          ? 'Capture at least two site photos'
          : '1 more valid site photo required'),
    if (needsMarkings) 'Signage marking is missing',
  ];

  String get photoMessage => photoCount == 0
      ? 'Capture at least two site photos'
      : '1 more valid site photo required';
}

extension BoardPhotoRequirement on Board {
  /// True for a SIGNAGE placement of [u] on [p]: a Signage rectangle linked
  /// to that board or an advanced perspective placement. Arrows, text,
  /// freehand, markers and unlinked shapes never count.
  static bool hasSignageMarking(
    SitePhoto p,
    SignageUnit u, {
    bool sole = false,
  }) =>
      p.annotations.any(
        (a) =>
            a.type == AnnotationType.rectangle &&
            (a.itemId == u.id || (sole && a.itemId == null)) &&
            a.w.isFinite &&
            a.h.isFinite &&
            a.w > 0 &&
            a.h > 0,
      ) ||
      p.markup.perspectives.any(
        (e) => e.unitId == u.id && e.photoId == p.id && _validQuad(e.corners),
      );

  /// Four finite corners with a real (non-degenerate) area.
  static bool _validQuad(List<SurveyPoint> c) {
    if (c.length != 4) return false;
    for (final p in c) {
      if (!p.x.isFinite || !p.y.isFinite) return false;
      if (p.x < -0.01 || p.x > 1.01 || p.y < -0.01 || p.y > 1.01) return false;
    }
    var a = 0.0;
    for (var i = 0; i < 4; i++) {
      final p = c[i], q = c[(i + 1) % 4];
      a += p.x * q.y - q.x * p.y;
    }
    return (a / 2).abs() > 1e-4;
  }

  /// All ORIGINAL, usable photos of this media group, deduplicated by
  /// content fingerprint. Group photos are shared by every physical board;
  /// per-photo `unitIds` only describe which boards the photo shows.
  List<SitePhoto> get groupPhotos {
    final byContent = <String, SitePhoto>{};
    final ids = activeUnits.map((u) => u.id).toSet();
    for (final p in photos) {
      if (!EvidencePolicy.isUsable(p.path)) continue;
      final key = EvidencePolicy.fingerprintOf(p.path);
      final kept = byContent[key];
      if (kept == null || (_hasMarking(p, ids) && !_hasMarking(kept, ids))) {
        byContent[key] = p; // keep the copy that carries a real marking
      }
    }
    return byContent.values.toList();
  }

  static bool _hasMarking(SitePhoto p, Set<String> ids) => p.annotations.any(
    (a) =>
        a.type == AnnotationType.rectangle &&
        (a.itemId == null || ids.contains(a.itemId)) &&
        a.w.isFinite &&
        a.h.isFinite &&
        a.w > 0 &&
        a.h > 0,
  );

  /// Kept for tour/legacy consumers: group photos (not unit-specific).
  List<SitePhoto> requirementPhotosOf(SignageUnit u) => groupPhotos;

  /// "GSB Single Side 02": the media type name and the board's number. A group of one board is just its name.
  String unitTitle(SignageUnit u) {
    final i = units.indexWhere((e) => e.id == u.id);
    final n = (i < 0 ? 0 : i + 1).toString().padLeft(2, '0');
    final base = name.trim().isEmpty ? 'Board' : name.trim();
    return activeUnits.length <= 1 ? base : '$base $n';
  }

  /// Does board [u] own photo [p]? See [PhotoRequirement].
  bool unitOwnsPhoto(SitePhoto p, SignageUnit u) =>
      activeUnits.length <= 1 ||
      p.unitIds.contains(u.id) ||
      (p.unitIds.isEmpty && hasSignageMarking(p, u));

  /// The original photos of ONE physical board (its own photo collection).
  List<SitePhoto> photosOfUnit(SignageUnit u) => [
    for (final p in groupPhotos)
      if (unitOwnsPhoto(p, u)) p,
  ];

  /// What each board still needs, in words that name the board. Empty when every board is complete.
  List<String> get unitProblems {
    final r = photoRequirement;
    final out = <String>[];
    for (final u in activeUnits) {
      if (r.shortUnitIds.contains(u.id)) {
        out.add('${unitTitle(u)} requires a minimum of ${PhotoRequirement.minPhotos} photos.');
      }
      if (r.missingUnitIds.contains(u.id)) {
        out.add('${unitTitle(u)} requires at least one marked photo.');
      }
    }
    return out;
  }

  /// Group-level evidence result.
  ///
  /// A group of several physical boards (quantity > 1) needs a DIFFERENT
  /// photo for each board: a board counts as marked only when it has its own
  /// photo carrying its signage marking; two boards marked on the one same
  /// photo cover just one of them (see [_unitsWithOwnPhoto]).
  PhotoRequirement get photoRequirement {
    final ps = groupPhotos;
    final units = activeUnits;
    final marked = _unitsWithOwnPhoto(ps, units, owns: unitOwnsPhoto);
    final missing = <String>[
      for (final u in units)
        if (!marked.contains(u.id)) u.id,
    ];
    return PhotoRequirement(
      photoCount: ps.length,
      markedCount: marked.length,
      totalUnits: units.length,
      missingUnitIds: missing,
      shortUnitIds: [
        for (final u in units)
          if (ps.where((p) => unitOwnsPhoto(p, u)).length < PhotoRequirement.minPhotos) u.id,
      ],
    );
  }

  /// Ids of the boards that can each be given a photo of their own: a photo
  /// carrying THAT board's signage marking, never the same photo for two
  /// boards (maximum matching; a single-board group simply needs one marked
  /// photo).
  static Set<String> _unitsWithOwnPhoto(
    List<SitePhoto> photos,
    List<SignageUnit> units, {
    required bool Function(SitePhoto, SignageUnit) owns,
  }) {
    final sole = units.length <= 1;
    final options = [
      for (final u in units)
        [
          for (var i = 0; i < photos.length; i++)
            if (owns(photos[i], u) && hasSignageMarking(photos[i], u, sole: sole)) i,
        ],
    ];
    final owner = <int, int>{}; // photo index -> unit index
    bool assign(int u, Set<int> seen) {
      for (final p in options[u]) {
        if (!seen.add(p)) continue;
        final held = owner[p];
        if (held == null || assign(held, seen)) {
          owner[p] = u;
          return true;
        }
      }
      return false;
    }

    if (sole) {
      return {
        for (var u = 0; u < units.length; u++)
          if (options[u].isNotEmpty) units[u].id,
      };
    }
    for (var u = 0; u < units.length; u++) {
      assign(u, <int>{});
    }
    return {for (final u in owner.values) units[u].id};
  }

  /// Legacy per-unit accessor. Photo count is the shared group count; the
  /// marking flag reflects THIS board only.
  PhotoRequirement photoRequirementOf(SignageUnit u) {
    final r = photoRequirement;
    return PhotoRequirement(
      photoCount: photosOfUnit(u).length,
      markedCount: r.missingUnitIds.contains(u.id) ? 0 : 1,
      totalUnits: 1,
      missingUnitIds: r.missingUnitIds.contains(u.id) ? [u.id] : const [],
      shortUnitIds: r.shortUnitIds.contains(u.id) ? [u.id] : const [],
    );
  }

  /// True when the group has enough distinct photos and every active board
  /// has its own valid saved marking.
  bool get photosRequirementComplete => photoRequirement.isComplete;
}
