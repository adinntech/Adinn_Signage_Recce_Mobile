import 'recce_models.dart';

/// How many of a board's angle photos must be taken (any of them). The others are optional.
const minAnglesPerBoard = 1;

/// The submit line when the shop has no overview photo yet.
const shopOverviewMissingMessage = 'Capture one Shop overview photo for this shop';

/// Local check before "Submit Version N". The server validates again and its error text is shown if it disagrees.
/// Returns human-readable problems; an empty list means the shop can be submitted.
///
/// Photos: the seven board categories ([boardPhotoCategories]: Front view, Left angle, Right angle, Back view, Close-up, Long shot,
/// Surroundings) are required for EVERY board (the product owner's checklist), each with GPS. A board that was already submitted
/// under the previous seven is checked against those instead: [photoCategoriesFor] is `ShopDetail.photoCategoriesFor` (without it
/// every board has the new seven). On top of them, whatever the SERVER reports as still missing ([serverMissing] =
/// `detail.progress.missing`, e.g. a NAME_BOARD the office requires) is required too. Nothing else is: the phone never blocks on a
/// photo the server does not need.
///
/// During rework (V2, V3...) the photos already stored with the earlier version, approved or not, count as present, so nothing
/// that is unrelated to the reviewer's request has to be taken again. The only extra rule is the server's own: every photo the
/// reviewer marked for replacement needs its replacement, and every extra photo asked for needs a new photo.
List<String> validateForSubmit({
  required List<ShopPhoto> photos,
  required List<BoardItem> boards,
  required Installation installation,
  int pendingUploads = 0,
  List<ReworkEntry> reworks = const [],
  Set<String> pendingReplaces = const {},
  Set<String> pendingCategories = const {},
  List<MissingEvidence> serverMissing = const [],
  List<String> installationProblems = const [],
  bool shopInstallationRequired = true,
  List<PhotoCategoryDef> Function(BoardItem board)? photoCategoriesFor,
  Map<String, String> boardLabels = const {},
  bool shopOverviewRequired = false,
}) {
  final problems = <String>[];

  // Shop level: ONE overview photo for the whole shop (never one per board). Only a photo the server holds counts: one still
  // uploading is reported by the "still uploading" line below, a removed or replaced one never counts.
  if (shopOverviewRequired && !photos.any(isShopOverview)) {
    problems.add(shopOverviewMissingMessage);
  }

  // Every physical board needs its own seven photos. A photo with no board (taken before boards had their own) counts for all.
  // With one board the lines read "Front view photo is missing"; with several they name the board: "GSB-02: Front view photo is missing".
  final placesOf = photoCategoriesFor ?? (_) => boardPhotoCategories;
  final standardOf = <String, Set<String>>{};
  for (final b in boards) {
    final prefix = boards.length > 1 ? '${b.label}: ' : '';
    final places = placesOf(b);
    standardOf[b.key] = {for (final c in places) c.key};
    // Any [minAnglesPerBoard] of the angles are enough: the rest stay optional. A photo that exists must still have GPS.
    var taken = 0;
    for (final c in places) {
      final inCategory = photos.where((p) => p.category == c.key && (p.mediaKey == b.key || p.mediaKey.isEmpty)).toList();
      if (inCategory.isEmpty) continue;
      taken++;
      if (!inCategory.any((p) => p.hasGps)) {
        problems.add('$prefix${c.label} photo has no GPS location. Retake it with location on');
      }
    }
    if (taken < minAnglesPerBoard) {
      problems.add('${prefix}Capture at least one valid site photo (any of the ${places.length} angles).');
    }
  }
  problems.addAll(boardEvidenceProblems(boards, photos));
  problems.addAll(missingExtraPhotos(serverMissing, photos, boardLabels: {for (final b in boards) b.key: b.label}, standardOf: standardOf));

  if (boards.isEmpty) problems.add('Add at least one board');
  for (final b in boards) {
    final who = '${b.name.trim().isEmpty ? 'Board' : b.name.trim()} (${b.key})';
    if (b.name.trim().isEmpty) problems.add('Board ${b.key}: choose the type');
    if (b.quantity < 1) problems.add('$who: quantity must be at least 1');
    if ((b.width ?? 0) <= 0) problems.add('$who: enter the width');
    if ((b.height ?? 0) <= 0) problems.add('$who: enter the height');
  }

  // Each board's own installation requirement (its installation method and the site questions of its media type), first submit only.
  problems.addAll(installationProblems);

  final open = shopInstallationRequired ? installation.unanswered : const <String>[];
  if (open.isNotEmpty) problems.add('Installation not answered: ${open.join(', ')}');
  final height = installation.heightProblem;
  if (height != null) problems.add(height);

  problems.addAll(unansweredRework(reworks, photos, pendingReplaces: pendingReplaces, pendingCategories: pendingCategories, boardLabels: {for (final b in boards) b.key: b.label, ...boardLabels}));

  if (pendingUploads > 0) {
    problems.add('$pendingUploads photo${pendingUploads == 1 ? ' is' : 's are'} still uploading');
  }
  return problems;
}

/// Board-by-board evidence (the same rule as the server's `boardEvidence`): every physical board (unit) of a line needs a live original
/// photo of its OWN and a saved Signage marking on one of them. A photo belongs to the unit it is tagged with (a photo with no unit: the
/// line's first unit; a photo with no line: no board), so one capture never serves two boards and another board's photo or marking never
/// counts. A marking is a Signage rectangle linked to the unit (an unlinked one only on a single-board line) or a marked copy with no vector
/// marks (a perspective placement). Lines without units (older phones) are not checked here.
List<String> boardEvidenceProblems(List<BoardItem> boards, List<ShopPhoto> photos) {
  final out = <String>[];
  for (final b in boards) {
    if (b.units.isEmpty) continue;
    final first = b.units.first.key;
    for (final u in b.units) {
      final own = [
        for (final p in photos)
          if (p.mediaKey == b.key && p.removedAt == null && p.supersededBy == null && !isRenderCategory(p.category) && (p.unitKey ?? first) == u.key) p,
      ];
      final who = b.units.length > 1 ? '${b.name.trim().isEmpty ? b.label : b.name.trim()} ${u.unitNo.toString().padLeft(2, '0')}' : (b.name.trim().isEmpty ? b.label : b.name.trim());
      if (own.isEmpty) {
        out.add('Capture at least one site photo for $who');
        continue;
      }
      final marked = own.any((p) => p.signageUnits.contains(u.key) || (b.units.length == 1 && p.unlinkedSignage) || (!p.hasVectorMarks && p.editedUrl != null));
      if (!marked) out.add('Complete the signage marking for $who');
    }
  }
  return out;
}

/// The photos the server reports as missing that are NOT a standard tile of THAT board (those have their own lines), one line per
/// category and board, unless a live photo of that category already exists for the board. `DIMENSIONS` is not a photo and is checked
/// with the boards. [boardLabels] (board key to "GSB-02") names the board when the shop has more than one. [standardOf] (board key to
/// the keys of its standard places) says which categories the board's own lines already cover; a board it does not list has the new
/// seven. A category the board has no standard place for (NAME_BOARD, or an older SIDE_VIEW the server still requires) gets a line here.
List<String> missingExtraPhotos(
  List<MissingEvidence> serverMissing,
  List<ShopPhoto> photos, {
  Map<String, String> boardLabels = const {},
  Map<String, Set<String>> standardOf = const {},
}) {
  final out = <String>[];
  final seen = <String>{};
  final defaults = {for (final c in boardPhotoCategories) c.key};
  for (final m in serverMissing) {
    if (!m.isPhoto || (standardOf[m.mediaKey] ?? defaults).contains(m.category) || m.satisfiedBy(photos) || !seen.add('${m.mediaKey}|${m.category}')) continue;
    final board = boardLabels.length > 1 ? boardLabels[m.mediaKey] : null;
    out.add('${board == null ? '' : '$board: '}${m.label.isEmpty ? photoCategoryLabel(m.category) : m.label} photo is missing');
  }
  return out;
}

/// What the open rework request still waits for. A replacement that is still uploading is not repeated here (the
/// "still uploading" line covers it). FIX_MEASUREMENT items need nothing: the server does not require an answer for them.
///
/// A request for a NEW photo (an ADDITIONAL_PHOTO item, or a REPLACE_PHOTO that names a category but no photo) is answered by a
/// new draft photo of that category (of that board when the item names one), or by one still uploading.
List<String> unansweredRework(
  List<ReworkEntry> reworks,
  List<ShopPhoto> photos, {
  Set<String> pendingReplaces = const {},
  Set<String> pendingCategories = const {},
  Map<String, String> boardLabels = const {},
}) {
  final out = <String>[];
  final seen = <String>{};
  final drafts = photos.where((p) => p.isDraft).toList();
  for (final r in reworks.where((r) => r.isOpen)) {
    for (final i in r.items.where((i) => !i.resolved)) {
      if (i.type == 'REPLACE_PHOTO' && i.photo != null) {
        // One rejected photo is ONE requirement, however many requests name it (CS and OPS, or a repeated send-back).
        if (!seen.add(i.photo!)) continue;
        final answered = drafts.any((d) => d.replaces == i.photo) || pendingReplaces.contains(i.photo);
        final old = photos.where((p) => p.id == i.photo).firstOrNull;
        // Board-specific when the board is known: "GSB-01 b1-u1: Replace the Front view #2 the reviewer marked".
        final key = old?.mediaKey ?? i.mediaKey;
        final board = boardLabels[key];
        final where = board == null ? '' : '$board — ';
        final no = board != null && old?.angleNo != null ? ' #${old!.angleNo}' : '';
        if (!answered) out.add(board == null ? 'Replace the ${i.categoryLabel ?? 'photo'} the reviewer marked' : '$where${i.categoryLabel ?? (i.category != null ? photoCategoryLabel(i.category!) : 'Photo')}$no replacement required');
      } else if (i.asksForNewPhoto) {
        final answered = i.answeredBy(drafts) || pendingCategories.contains(i.category);
        if (!answered) out.add('Add the ${i.categoryLabel ?? photoCategoryLabel(i.category!)} photo the reviewer asked for');
      }
    }
  }
  return out;
}
