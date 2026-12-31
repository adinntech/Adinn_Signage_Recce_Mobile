import 'package:flutter/foundation.dart' show Listenable;

import '../data/models/models.dart';
import '../features/live_recce/data/recce_controllers.dart' show ShopDetailController;
import '../features/live_recce/data/recce_models.dart' show CorrectionProgress, CorrectionTarget, ShopPhoto;

/// Shop overview location policy (2026-12-31): the photo's OWN fix (never a tracking point), accuracy within 50 m (same default as the
/// server's SHOP_OVERVIEW_MAX_ACCURACY_M) and read within [shopOverviewMaxFixGap] of the shutter.
const shopOverviewMaxAccuracyM = 50.0;
const shopOverviewMaxFixGap = Duration(seconds: 60);

enum ShopOverviewGpsProblem { missing, inaccurate, stale }

/// Why [p]'s location is not valid shop overview evidence (null = valid).
ShopOverviewGpsProblem? shopOverviewGpsProblem(SitePhoto p) => shopOverviewFixProblem(p.geo, p.capturedAt);

/// Same rule for a fix [g] read for a photo taken at [shutterAt].
ShopOverviewGpsProblem? shopOverviewFixProblem(GeoFix? g, DateTime shutterAt) {
  if (g == null || !g.latitude.isFinite || !g.longitude.isFinite || g.latitude.abs() > 90 || g.longitude.abs() > 180 || (g.latitude == 0 && g.longitude == 0)) {
    return ShopOverviewGpsProblem.missing;
  }
  if (!g.accuracyM.isFinite || g.accuracyM < 0 || g.accuracyM > shopOverviewMaxAccuracyM) return ShopOverviewGpsProblem.inaccurate;
  if (g.capturedAt.difference(shutterAt).abs() > shopOverviewMaxFixGap) return ShopOverviewGpsProblem.stale;
  return null;
}

const shopOverviewRequiredIssue = 'Shop overview photo required';

/// True when [link]'s shop needs its overview and the server does not hold one yet (only an uploaded photo counts).
bool shopOverviewPending(Object? link) =>
    link is LiveLinkShopOverview && link.shopOverviewRequired && !link.shopOverviewItems.any((i) => !i.uploading);

/// What a shop that comes from the server (not from the device's own demo data) lets the usual screens do. The screens only know
/// this small interface; the real work (saving the draft, uploading photos, submitting) is done by the live recce controllers.
abstract class LiveShopLink {

  /// The local copy of the shop was edited: the link copies what changed to the server's draft (soon, in one go).
  void localChanged();

  /// The angle names a new photo of the board [boardId] can be taken for: exactly the photo places the server holds for that board,
  /// named as the photo is shown afterwards. Empty = not known yet (the screen offers its own list).
  List<String> photoAngles(String boardId);

  /// The shop's own map location (its address on the map), or null when not known. A new photo is checked against it.
  GeoFix? get shopMapLocation;

  /// Saves the draft on the server now. Returns the server's error text, or null.
  Future<String?> saveDraft();

  /// Submits the shop to the server. Returns the problems to show (local checks or the server's text), or an empty list
  /// when it went through; [version] is set on success.
  Future<LiveSubmitResult> submit(String remarks);
}

/// Optional capability of a [LiveShopLink]: read the shop again when its signed photo links may have run out (before a report is
/// built, which downloads every photo). A link that does not have it is simply skipped.
abstract interface class LiveLinkPhotoRefresh {
  Future<void> refreshPhotoLinks();
}

/// Optional capability of a [LiveShopLink]: send ONLY the corrected (replaced) photos of boards a reviewer sent back, while the shop is
/// still under review. The server decides what may be corrected; the shop stays locked for everything else.
abstract interface class LiveLinkCorrection {
  /// [unitKey] = send only that board.
  Future<LiveSubmitResult> submitCorrection({String? unitKey});

  /// The open correction targets of one board (photos and / or measurement fields).
  List<CorrectionTarget> correctionOf(String unitKey);

  /// Saves the corrected measurement of one board; null on success, else the text to show.
  Future<String?> saveCorrectionMeasurement(String unitKey, {double? width, double? height, String? unit});

  /// Every open correction target of the shop (photos and / or measurement fields), as the server derived it.
  List<CorrectionTarget> get correctionTargets;

  /// What one board still needs before Submit Rework.
  CorrectionProgress correctionProgress(String unitKey);

  /// Is the photo card [localPhotoId] an uploaded (draft) replacement of a rejected photo in the server's correction scope? Such a
  /// photo may be opened in the photo editor to mark it again while the shop is otherwise locked.
  bool isCorrectionReplacement(String localPhotoId);
}

class LiveSubmitResult {
  const LiveSubmitResult({this.problems = const [], this.version, this.note});
  final List<String> problems;
  final int? version;

  /// Set when the version WAS submitted but something after it still needs attention (the report PDF did not reach the server yet).
  final String? note;
  bool get ok => problems.isEmpty;
}

/// One shop overview photo as the screen shows it: stored on the server, or still in the upload queue (it does not count yet).
class ShopOverviewItem {
  const ShopOverviewItem({required this.id, required this.path, this.uploading = false, this.failed = false, this.error, this.removable = false, this.capturedAt, this.uploadedAt, this.lat, this.lng, this.accuracyM});

  /// Device time of the shutter (never the upload time) and the server's receipt time (null until the server holds it).
  final DateTime? capturedAt;
  final DateTime? uploadedAt;

  /// The photo's own fresh GPS fix (never a tracking point).
  final double? lat;
  final double? lng;
  final double? accuracyM;
  final String id;

  /// Server link, or the phone's own file while it is queued.
  final String path;

  /// Saved on the phone, still in the upload queue (not on the server yet).
  final bool uploading;

  /// The upload stopped; the photo is kept on the phone and can be sent again.
  final bool failed;

  /// Why a queued upload stopped (null while it is going / waiting).
  final String? error;

  /// A queued photo or a server DRAFT may be removed; a submitted one never.
  final bool removable;
}

/// Optional capability of a [LiveShopLink] (2026-12-31): the ONE shop-level overview photo of the whole shop. It is never stored with
/// a board, never one board's own photo and never marked. Only a photo the server holds counts for submit.
abstract interface class LiveLinkShopOverview {
  /// The overview is needed for submit (the shop was never submitted).
  bool get shopOverviewRequired;

  /// Stored overview photos first, then the ones still uploading.
  List<ShopOverviewItem> get shopOverviewItems;

  /// Fires when [shopOverviewItems] may have changed (shop read, upload progress).
  Listenable get shopOverviewChanges;

  /// Queues a captured overview photo (same idempotent upload queue as every photo: its id is the clientId). False = refused because
  /// the shop already has one (stored or still uploading): one per shop, never a second record.
  bool addShopOverview(SitePhoto photo);

  /// Sends a failed overview upload again (same clientId, so the server stores it once).
  void retryShopOverview(String id);

  /// Removes one overview photo: a queued one is cancelled, a server draft is deleted. Null on success, else the text to show.
  Future<String?> removeShopOverview(String id);
}

/// Optional capability of a [LiveShopLink]: the server photo behind a reviewer-flagged photo card (the card's id may be the phone's
/// clientId) and the controller that replaces it, when this login may retake it now. Shared by the Site Photos popup and the Chat sheet.
abstract interface class LiveLinkRetake {
  (ShopDetailController, ShopPhoto)? retakeTarget(String localPhotoId);
}
