import '../data/models/models.dart';
import '../features/live_recce/data/recce_controllers.dart' show ShopDetailController;
import '../features/live_recce/data/recce_models.dart' show CorrectionProgress, CorrectionTarget, ShopPhoto;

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

/// Optional capability of a [LiveShopLink]: the server photo behind a reviewer-flagged photo card (the card's id may be the phone's
/// clientId) and the controller that replaces it, when this login may retake it now. Shared by the Site Photos popup and the Chat sheet.
abstract interface class LiveLinkRetake {
  (ShopDetailController, ShopPhoto)? retakeTarget(String localPhotoId);
}
