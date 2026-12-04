/// What the reviewers flagged on ONE live shop, in the shape the local Shop / Board screens need. Pure display data worked out from
/// the persisted rework requests the server sent (nothing is stored or invented here, and no second rework record exists). The flags
/// are an overlay: they never touch the photo, the markings or the recce completion state.

/// One reviewer request on a photo.
class ReworkComment {
  const ReworkComment({required this.text, this.by, this.role, this.rejected = false});

  /// The reviewer's own words (never translated).
  final String text;
  final String? by;

  /// "Recce Operations" / "Client Servicing".
  final String? role;
  final bool rejected;
}

/// A photo the reviewers asked to correct. [photoIds] holds every id the local photo may carry (server id and client id): the
/// photo is found by identity, never by angle label, file name or position.
class ReworkPhotoFlag {
  const ReworkPhotoFlag({
    required this.photoIds,
    required this.boardId,
    required this.boardLabel,
    required this.angle,
    this.comments = const [],
    this.answered = false,
    this.unitId,
  });

  final Set<String> photoIds;

  /// The media group (board key) the photo belongs to.
  final String boardId;

  /// "GSB-01".
  final String boardLabel;
  final String angle;
  final List<ReworkComment> comments;

  /// A new picture for it already exists (still to be submitted).
  final bool answered;

  /// The physical board, when the photo is tied to one (null = the whole media group).
  final String? unitId;

  bool get rejected => comments.any((c) => c.rejected);
}

class ReworkFlags {
  const ReworkFlags({this.photos = const [], this.boardFixes = const {}, this.shopOpen = false});

  static const empty = ReworkFlags();

  final List<ReworkPhotoFlag> photos;

  /// Media group id -> open board-detail requests (size, quantity, media type).
  final Map<String, int> boardFixes;

  /// The shop has an open rework request (also when it names no photo: a checklist note, for example).
  final bool shopOpen;

  bool get isEmpty => photos.isEmpty && boardFixes.isEmpty && !shopOpen;

  /// Photos still waiting for a correction.
  List<ReworkPhotoFlag> get openPhotos => [for (final p in photos) if (!p.answered) p];

  /// Everything still to correct (photos + board details).
  int get openCount => openPhotos.length + boardFixes.values.fold(0, (s, n) => s + n);

  /// Media groups that have something flagged.
  Set<String> get boardIds => {for (final p in photos) p.boardId, ...boardFixes.keys};

  List<ReworkPhotoFlag> photosOf(String boardId) => [for (final p in photos) if (p.boardId == boardId) p];

  /// Open (not yet corrected) photos + board details of one media group.
  int openForBoard(String boardId) => photosOf(boardId).where((p) => !p.answered).length + (boardFixes[boardId] ?? 0);

  bool boardFlagged(String boardId) => photosOf(boardId).isNotEmpty || (boardFixes[boardId] ?? 0) > 0;

  ReworkPhotoFlag? photo(String id) {
    for (final p in photos) {
      if (p.photoIds.contains(id)) return p;
    }
    return null;
  }

  /// Physical boards of [boardId] that carry a flagged photo.
  Set<String> unitIdsOf(String boardId) => {for (final p in photosOf(boardId)) if (p.unitId != null) p.unitId!};

  /// Cheap equality so the screens only rebuild when something really changed.
  String get signature => [
        shopOpen,
        for (final p in photos) '${p.photoIds.join('+')}|${p.boardId}|${p.answered}|${p.comments.map((c) => c.text).join('/')}',
        for (final e in boardFixes.entries) '${e.key}:${e.value}',
      ].join(';');
}
