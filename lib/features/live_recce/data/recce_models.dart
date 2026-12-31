/// Typed models of the shop-wise recce API (contract: docs/recce-development/04-database-and-api-design.md).
/// Parsing is tolerant: a field the backend has not shipped yet falls back to a safe default.
library;

import 'package:flutter/material.dart';

import '../../../core/utils/gst.dart';

part 'recce_history_models.dart';
part 'chat_models.dart';
part 'unit_version_models.dart';
part 'dashboard_models.dart';
part 'suspense_models.dart';
part 'notification_models.dart';
part 'shop_contact_models.dart';
part 'shop_refusal_models.dart';
part 'board_review_summary.dart';

typedef Json = Map<String, dynamic>;

String? _s(dynamic v) {
  final s = v?.toString().trim() ?? '';
  return s.isEmpty ? null : s;
}

double? _d(dynamic v) => v is num ? v.toDouble() : (v is String ? double.tryParse(v) : null);
int _i(dynamic v, [int fallback = 0]) => v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? fallback : fallback);
DateTime? _dt(dynamic v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;
Json _m(dynamic v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
List<Json> _ml(dynamic v) => v is List ? [for (final e in v) if (e is Map) Map<String, dynamic>.from(e)] : <Json>[];
List<String> _sl(dynamic v) => v is List ? [for (final e in v) if (e != null) e.toString()] : <String>[];

/* ------------------------------------------------------------------ statuses */

/// DRAFT and READY_TO_SUBMIT are worked out by the server.
const recceStatusLabels = <String, String>{
  'NOT_STARTED': 'Not started',
  'IN_PROGRESS': 'In progress',
  'DRAFT': 'Draft',
  'READY_TO_SUBMIT': 'Ready to submit',
  'SUBMITTED': 'Submitted',
  'UNDER_REVIEW': 'Under review',
  'APPROVED': 'Completed', // display only: the server's fully approved shop (enum unchanged)
  'REWORK_REQUIRED': 'Rework required',
  'REJECTED': 'Rejected',
  // Display only: the shop's latest refusal is approved (CS or Recce Operations). Not a server recce status.
  'SHOP_REFUSED': 'Shop Refused',
};

String statusLabel(String s) => recceStatusLabels[s] ?? s;

Color statusColor(String s) => switch (s) {
      'APPROVED' => const Color(0xFF1E8E3E),
      'REWORK_REQUIRED' => const Color(0xFFE37400),
      'REJECTED' || 'SHOP_REFUSED' => const Color(0xFFB3261E),
      'SUBMITTED' || 'UNDER_REVIEW' => const Color(0xFF1A73E8),
      'READY_TO_SUBMIT' => const Color(0xFF00897B),
      'IN_PROGRESS' || 'DRAFT' => const Color(0xFF7B1FA2),
      _ => const Color(0xFF6B6F76),
    };

/// Dashboard cards: Total / Submitted / Approved / Pending / Rework, from `meta.summary`.
class DashboardCounts {
  const DashboardCounts({this.total = 0, this.submitted = 0, this.approved = 0, this.pending = 0, this.rework = 0});

  final int total;
  final int submitted;
  final int approved;
  final int pending;
  final int rework;

  factory DashboardCounts.fromSummary(Map<String, int> s) {
    int n(String k) => s[k] ?? 0;
    return DashboardCounts(
      total: s.values.fold(0, (a, b) => a + b),
      submitted: n('SUBMITTED') + n('UNDER_REVIEW'),
      approved: n('APPROVED'),
      pending: n('NOT_STARTED') + n('IN_PROGRESS') + n('DRAFT') + n('READY_TO_SUBMIT'),
      rework: n('REWORK_REQUIRED'),
    );
  }
}

/// Status filter chips of the shop list.
enum ShopFilter {
  all('All', {}),
  notStarted('Not started', {'NOT_STARTED'}),
  inProgress('In progress', {'IN_PROGRESS', 'DRAFT', 'READY_TO_SUBMIT'}),
  submitted('Submitted', {'SUBMITTED', 'UNDER_REVIEW'}),
  rework('Rework', {'REWORK_REQUIRED'}),
  approved('Approved', {'APPROVED'}),
  refused('Shop Refused', {'SHOP_REFUSED'});

  const ShopFilter(this.label, this.statuses);
  final String label;
  final Set<String> statuses;

  bool matches(String status) => statuses.isEmpty || statuses.contains(status);

  /// The shop-level form: "Rework" also holds shops still under review that have a rejected photo the person may correct now.
  /// A shop whose latest refusal is approved matches only Shop Refused (never In progress / Not started / ...).
  bool matchesShop(ShopSummary s) =>
      matches(s.refusalApproved ? 'SHOP_REFUSED' : s.status) || (this == ShopFilter.rework && s.correctionOpen && !s.refusalApproved);
}

/* ------------------------------------------------------------------ list */

class ShopSummary {
  const ShopSummary({
    required this.siteId,
    required this.projectId,
    required this.projectCode,
    required this.projectName,
    this.client,
    required this.siteCode,
    this.shopName,
    this.address = '',
    this.mediaTypes = const [],
    this.assignedAt,
    this.expectedBy,
    required this.status,
    this.progress = 0,
    this.photoCount = 0,
    this.missing = 0,
    this.reworkOpen = false,
    this.correctionBoards = 0,
    this.correctionItems = 0,
    this.version = 0,
    this.contact,
    this.refusal,
  });

  final String siteId;
  final String projectId;
  final String projectCode;
  final String projectName;
  final String? client;
  final String siteCode;
  final String? shopName;
  final String address;
  final List<String> mediaTypes; // "GSB x 2"
  final DateTime? assignedAt;
  final DateTime? expectedBy;
  final String status;
  final int progress;
  final int photoCount;
  final int missing;
  final bool reworkOpen;

  /// Rework a reviewer asked for that this login may correct NOW although the shop is still under review (server-derived):
  /// affected boards and rejected photos, kept apart. 0 = nothing to correct.
  final int correctionBoards;
  final int correctionItems;
  bool get correctionOpen => correctionItems > 0;
  final int version;

  /// Shop contact verification (server; null = older server, nothing to verify).
  final ShopContactState? contact;
  bool get onHold => contact?.onHold == true && contact?.required == true;

  /// Latest shop refusal of this shop (server; null = never refused / older server).
  final RefusalRowInfo? refusal;

  /// The latest refusal is approved: the shop is resolved as refused (pending, rejected and reverted refusals are not).
  bool get refusalApproved => refusal?.status == RefusalStatus.approved;

  /// Status shown on the card: Shop Refused, else an open correction as Rework required, else the server status.
  String get displayStatus => refusalApproved ? 'SHOP_REFUSED' : correctionOpen ? 'REWORK_REQUIRED' : status;

  String get title => shopName ?? siteCode;

  factory ShopSummary.fromJson(Json j) => ShopSummary(
        siteId: j['siteId'].toString(),
        projectId: (j['projectId'] ?? '').toString(),
        projectCode: (j['projectCode'] ?? '').toString(),
        projectName: (j['projectName'] ?? '').toString(),
        client: _s(j['client']),
        siteCode: (j['siteCode'] ?? '').toString(),
        shopName: _s(j['shopName']),
        address: (j['address'] ?? '').toString(),
        mediaTypes: [for (final m in _ml(j['mediaTypes'])) '${m['name']} x ${m['quantity'] ?? 1}'],
        assignedAt: _dt(j['assignedAt']),
        expectedBy: _dt(j['expectedBy']),
        status: (j['status'] ?? 'NOT_STARTED').toString(),
        progress: shownProgress(_s(j['status']) ?? 'NOT_STARTED', _i(j['progress'])),
        photoCount: _i(j['photoCount']),
        missing: _i(j['missing']),
        reworkOpen: j['reworkOpen'] == true || _i(j['correction'] is Map ? (j['correction'] as Map)['items'] : 0) > 0,
        correctionBoards: _i(j['correction'] is Map ? (j['correction'] as Map)['boards'] : 0),
        correctionItems: _i(j['correction'] is Map ? (j['correction'] as Map)['items'] : 0),
        version: _i(j['version']),
        contact: ShopContactState.fromJson(j['contact']),
        refusal: RefusalRowInfo.fromJson(j['refusal']),
      );
}

/// One page of `GET /recce/shops` with `meta.summary` (counts per status for the whole login).
class ShopListPage {
  const ShopListPage({required this.items, required this.total, required this.summary});

  final List<ShopSummary> items;
  final int total;
  final Map<String, int> summary;

  factory ShopListPage.fromEnvelope(dynamic body) {
    final map = body is Map ? body : const {};
    final meta = _m(map['meta']);
    final raw = _m(meta['summary']);
    return ShopListPage(
      items: [for (final e in _ml(map['data'])) ShopSummary.fromJson(e)],
      total: _i(meta['total']),
      summary: {for (final e in raw.entries) e.key: _i(e.value)},
    );
  }
}

/// A project with the shops given to this login (the Projects screen).
class ProjectGroup {
  const ProjectGroup({required this.projectId, required this.code, required this.name, this.client, required this.shops});

  final String projectId;
  final String code;
  final String name;
  final String? client;
  final List<ShopSummary> shops;

  int get done => shops.where((s) => s.status == 'APPROVED').length;
  int get submitted => shops.where((s) => s.status == 'SUBMITTED' || s.status == 'UNDER_REVIEW').length;
  int get rework => shops.where((s) => s.status == 'REWORK_REQUIRED').length;

  /// Shops / boards / photos that need a correction now (counted apart; a shop with 2 boards and 3 photos is 1 / 2 / 3).
  int get correctionShops => shops.where((s) => s.correctionOpen).length;
  int get correctionBoards => shops.fold(0, (a, s) => a + s.correctionBoards);
  int get correctionItems => shops.fold(0, (a, s) => a + s.correctionItems);
  DateTime? get expectedBy => shops.map((s) => s.expectedBy).whereType<DateTime>().fold<DateTime?>(null, (a, b) => a == null || b.isBefore(a) ? b : a);
}

List<ProjectGroup> groupByProject(List<ShopSummary> shops) {
  final byId = <String, List<ShopSummary>>{};
  for (final s in shops) {
    byId.putIfAbsent(s.projectId, () => []).add(s);
  }
  return [
    for (final e in byId.entries)
      ProjectGroup(projectId: e.key, code: e.value.first.projectCode, name: e.value.first.projectName, client: e.value.first.client, shops: e.value),
  ]..sort((a, b) => a.code.compareTo(b.code));
}

/* ------------------------------------------------------------------ photos */

class PhotoCategoryDef {
  const PhotoCategoryDef(this.key, this.label, this.icon);
  final String key;
  final String label;
  final IconData icon;
}

/// The six photos of the OLD shop-wide checklist (before boards had their own photos). No board is asked for them any more; the
/// list is kept as a LABEL source only, so an old photo (for example `SIDE_VIEW`) still reads "Side View". The SERVER decides
/// what is required (`RecceConfig.requiredPhotos`, reported in `progress.missing`): see [ShopDetail.extraTilesFor].
const requiredPhotoCategories = <PhotoCategoryDef>[
  PhotoCategoryDef('SHOP_FRONT', 'Front view', Icons.storefront_outlined),
  PhotoCategoryDef('SIDE_VIEW', 'Side View', Icons.swap_horiz),
  PhotoCategoryDef('LONG_SHOT', 'Long shot', Icons.panorama_horizontal_outlined),
  PhotoCategoryDef('ANNOTATED_VIEW', 'Annotated View', Icons.draw_outlined),
  PhotoCategoryDef('LOCATION_VIEW', 'Location View', Icons.place_outlined),
  PhotoCategoryDef('ACCESS_PATH', 'Access Path', Icons.alt_route),
];

/// The seven photos EVERY physical board needs (product owner, 2026-12-02), in capture order: Front view, Left angle, Right angle,
/// Back view, Close-up, Long shot, Surroundings. The first three and `LONG_SHOT` are the server categories that always existed
/// (only their labels changed); `BACK_VIEW`, `CLOSE_UP` and `SURROUNDINGS` were added to the server for this. The labels are the
/// same words as `SignageCatalog.photoLabels` (so the Tamil entries and the GSB view lookup keep working) and as the server's
/// own category labels. Each photo is sent with the board's key as its `mediaKey`, so one board's Front view never stands in for
/// another board's. A board that was already submitted under the previous seven keeps those: see [ShopDetail.photoCategoriesFor].
const boardPhotoCategories = <PhotoCategoryDef>[
  PhotoCategoryDef('SHOP_FRONT', 'Front view', Icons.storefront_outlined),
  PhotoCategoryDef('LEFT_SIDE', 'Left angle', Icons.arrow_back),
  PhotoCategoryDef('RIGHT_SIDE', 'Right angle', Icons.arrow_forward),
  PhotoCategoryDef('BACK_VIEW', 'Back view', Icons.flip_to_back_outlined),
  PhotoCategoryDef('CLOSE_UP', 'Close-up', Icons.zoom_in),
  PhotoCategoryDef('LONG_SHOT', 'Long shot', Icons.panorama_horizontal_outlined),
  PhotoCategoryDef('SURROUNDINGS', 'Surroundings', Icons.landscape_outlined),
];

/// The seven photos a board was asked for from 2026-11-23 until [boardPhotoCategories] replaced them. Only a board that was
/// already submitted with them (and has no Back view, Close-up or Surroundings photo) is still checked against this list, so a
/// rework resubmit is never blocked by photos nobody asked for. The first four use the new wording (key and server label say so).
const legacyBoardPhotoCategories = <PhotoCategoryDef>[
  PhotoCategoryDef('SHOP_FRONT', 'Front view', Icons.storefront_outlined),
  PhotoCategoryDef('LEFT_SIDE', 'Left angle', Icons.arrow_back),
  PhotoCategoryDef('RIGHT_SIDE', 'Right angle', Icons.arrow_forward),
  PhotoCategoryDef('LONG_SHOT', 'Long shot', Icons.panorama_horizontal_outlined),
  PhotoCategoryDef('ANNOTATED_VIEW', 'Annotated View', Icons.draw_outlined),
  PhotoCategoryDef('LOCATION_VIEW', 'Location View', Icons.place_outlined),
  PhotoCategoryDef('ACCESS_PATH', 'Access Path', Icons.alt_route),
];

/// The shop overview (2026-12-31): ONE picture of the whole shop, stored shop-level (no board key, no unit). One is enough for the
/// shop however many boards it has; it is never a board's own photo and never a place for a signage marking. Server key `SHOP_OVERVIEW`.
const shopOverviewCategory = PhotoCategoryDef('SHOP_OVERVIEW', 'Shop overview', Icons.storefront);

/// A live (not removed, not replaced) shop-level overview photo.
bool isShopOverview(ShopPhoto p) => p.category == shopOverviewCategory.key && p.mediaKey.isEmpty && p.removedAt == null && p.supersededBy == null;

/// The categories only the new seven have: a board that holds a submitted photo of one of them is on the new set.
const _newOnlyPhotoCategories = {'BACK_VIEW', 'CLOSE_UP', 'SURROUNDINGS'};

/// The generated pictures of a board (2D drawing, 3D preview). They are not site photos: they carry no GPS, are never one of the
/// board's photo places and never decide which set of places a board uses. Same two keys as the server's `isRenderCategory`.
bool isRenderCategory(String key) => key == 'DRAWING_2D' || key == 'VIEW_3D';

/// One photo place of one board: a category on a board (`mediaKey` = the board's key).
class PhotoSlot {
  const PhotoSlot(this.category, this.mediaKey);
  final String category;
  final String mediaKey;
}

/// The name the PHONE gives a photo category it knows (the new seven, the previous seven and the old six), or null for any other
/// key. It wins over the server's own label, so a photo reads the same on every screen whatever wording the server sends.
String? localPhotoLabel(String key) {
  for (final c in [...boardPhotoCategories, ...legacyBoardPhotoCategories, ...requiredPhotoCategories, shopOverviewCategory]) {
    if (c.key == key) return c.label;
  }
  return null;
}

/// One entry of `progress.missing`: a required photo category (or `DIMENSIONS`) that a board still lacks.
class MissingEvidence {
  const MissingEvidence({required this.category, this.label = '', this.mediaKey = '', this.mediaName = ''});

  static const dimensions = 'DIMENSIONS';

  final String category;
  final String label;
  final String mediaKey; // the board that needs it
  final String mediaName;

  /// A photo (not the width / height / quantity check).
  bool get isPhoto => category.isNotEmpty && category != dimensions;

  /// Same rule as the server (`missingFor`): a live photo of the category that belongs to this board or to no board.
  bool satisfiedBy(Iterable<ShopPhoto> photos) => photos.any((p) => p.category == category && (p.mediaKey.isEmpty || p.mediaKey == mediaKey));

  factory MissingEvidence.fromJson(Json j) => MissingEvidence(
        category: (j['category'] ?? '').toString(),
        label: (j['label'] ?? '').toString(),
        mediaKey: (j['mediaKey'] ?? '').toString(),
        mediaName: (j['mediaName'] ?? '').toString(),
      );
}

/// A photo category the server requires on top of the board's standard places (for example NAME_BOARD): it gets its own capture tile.
class ExtraPhotoSlot {
  const ExtraPhotoSlot({required this.category, required this.label});
  final String category;
  final String label;
}

/// The percentage shown for a shop: 100 only once it is APPROVED, 99 at most before that (the server sends the same rule).
int shownProgress(String status, int percent) => status == 'APPROVED' ? 100 : percent.clamp(0, 99);

/// GPS accuracy (metres) worse than this is shown as "location unverified" (the server flags it too).
const gpsAccuracyLimitM = 50.0;

class ReworkNote {
  const ReworkNote({this.reason = '', this.note = '', this.instructions = '', this.by, this.role, this.at, this.reworkId, this.itemId, this.rejected = false, this.itemType = '', this.label = '', this.section = ''});

  /// The checklist item this note is about ("Shop front visible", "Measurements available"); empty for a photo or a board detail. The
  /// reviewer's own remark for that item is [note].
  final String label;

  /// The part of the app a checklist item belongs to: SHOP | PHOTOS | BOARDS | INSTALLATION; empty when unknown.
  final String section;

  /// The reviewer REJECTED this photo / board detail (not just "rework"): [reason] is the reason for rejection.
  final bool rejected;

  /// The rework item type this note came from (REPLACE_PHOTO, FIX_QUANTITY, FIX_MEDIA_TYPE, FIX_MEASUREMENT ...); empty when unknown.
  final String itemType;

  /// The text to show first: an explicit reason, else the note on this photo, else the overall instructions.
  final String reason;

  /// The note the reviewer wrote on this one photo (the open rework item).
  final String note;

  /// The overall instructions of the rework request.
  final String instructions;
  final String? by;
  final String? role; // stageLabel: "Recce Operations" / "Client Servicing"
  final DateTime? at;
  final String? reworkId;
  final String? itemId;

  static String? _name(dynamic v) => v is Map ? _s(v['name']) : _s(v);

  /// Reads `photo.review.openRework` (`reworkId, itemId, note, stage, stageLabel, instructions, requestedBy, requestedAt`).
  /// Older field names are still accepted.
  factory ReworkNote.fromJson(Json j) {
    final note = _s(j['note']) ?? '';
    final instructions = _s(j['instructions']) ?? '';
    return ReworkNote(
      reason: _s(j['reason']) ?? (note.isNotEmpty ? note : (instructions.isNotEmpty ? instructions : (_s(j['comment']) ?? ''))),
      note: note,
      instructions: instructions,
      by: _name(j['requestedBy'] ?? j['by'] ?? j['reviewer']),
      role: _s(j['stageLabel'] ?? j['requestedByRole'] ?? j['role'] ?? j['stage']),
      at: _dt(j['requestedAt'] ?? j['at'] ?? j['createdAt']),
      reworkId: _s(j['reworkId']),
      itemId: _s(j['itemId']),
      rejected: j['rejected'] == true,
      label: _s(j['label']) ?? '',
      section: _s(j['section']) ?? '',
    );
  }
}

class PhotoReview {
  const PhotoReview({this.status = 'PENDING', this.openRework});

  final String status;
  final ReworkNote? openRework;

  factory PhotoReview.fromJson(dynamic v) {
    final j = _m(v);
    return PhotoReview(
      status: (j['status'] ?? 'PENDING').toString(),
      openRework: j['openRework'] is Map ? ReworkNote.fromJson(_m(j['openRework'])) : null,
    );
  }
}

class ShopPhoto {
  const ShopPhoto({
    required this.id,
    this.clientId,
    required this.category,
    this.state = 'DRAFT',
    this.mediaKey = '',
    this.unitKey,
    this.caption = '',
    this.capturedAt,
    this.lat,
    this.lng,
    this.gpsAccuracy,
    this.gpsVerified = false,
    this.source,
    this.url,
    this.editedUrl,
    this.flags = const [],
    this.review = const PhotoReview(),
    this.version,
    this.replaces,
    this.supersededBy,
    this.uploadedAt,
    this.uploadedBy,
    this.capturedByRole,
    this.device,
    this.removedAt,
    this.removedBy,
    this.removeReason,
    this.width,
    this.height,
    this.angleNo,
    this.signageUnits = const {},
    this.unlinkedSignage = false,
    this.hasVectorMarks = false,
    this.annotationsJson = const [],
  });

  final String id;

  /// The server's stable "#n" of this photo within its (board, angle); null when an older server did not send it.
  final int? angleNo;

  /// What the server holds as this photo's marks (`annotations`): the boards (unit keys) with a real Signage rectangle on it, whether an
  /// unlinked Signage rectangle exists (counts only on a single-board line) and whether there are any vector marks at all. Read-only.
  final Set<String> signageUnits;
  final bool unlinkedSignage;
  final bool hasVectorMarks;

  /// The server's own copy of this photo's vector marks (the phone's Annotation JSON, see markedAnnotationsJson). Used only to restore
  /// the marks of a correction replacement after a restart (its board details cannot be saved while the shop is locked).
  final List<Json> annotationsJson;
  /// The id this phone gave the photo when it took it (the upload key). The screens keep using it so an open photo and its
  /// markings stay the same photo after the upload finishes and the server id replaces the local one.
  final String? clientId;
  final String category;
  final String state;
  final String mediaKey;

  /// The unit of the board the photo belongs to (the server's `unitKey`); null on photos taken before units were sent (read as the first unit).
  final String? unitKey;
  final String caption;
  final DateTime? capturedAt;
  final double? lat;
  final double? lng;
  final double? gpsAccuracy;
  final bool gpsVerified;
  final String? source;
  final String? url;
  final String? editedUrl;
  final List<String> flags;
  final PhotoReview review;
  final int? version; // the version that first carried this photo (null while DRAFT)
  final String? replaces; // the older photo this one replaces
  final String? supersededBy; // the newer photo that replaced this one
  final DateTime? uploadedAt;
  final String? uploadedBy;
  final String? capturedByRole;
  final String? device;
  final DateTime? removedAt;
  final String? removedBy;
  final String? removeReason;

  /// Pixel size of the stored picture as the server saw it (null when the server does not know it).
  final int? width;
  final int? height;

  bool get isDraft => state == 'DRAFT';
  bool get isApproved => review.status == 'APPROVED';

  bool get hasGps => lat != null && lng != null && !(lat == 0 && lng == 0);
  bool get weakGps => gpsAccuracy != null && gpsAccuracy! > gpsAccuracyLimitM;

  /// Shown as "location unverified": no usable GPS, weak accuracy, or the server did not verify it.
  bool get locationUnverified => !hasGps || weakGps || !gpsVerified;
  bool get needsRework => review.status == 'REWORK_REQUIRED';

  /// The reviewer rejected this photo (it also [needsRework]: it has to be retaken, and the reason is `review.openRework`).
  bool get isRejected => needsRework && review.openRework?.rejected == true;

  /// What the photo is called while it waits for a new picture: "Rejected" or "Rework required".
  String get attentionLabel => isRejected ? 'Rejected' : 'Rework required';
  String? get displayUrl => editedUrl ?? url;

  factory ShopPhoto.fromJson(Json j) => ShopPhoto(
        id: j['id'].toString(),
        angleNo: j['angleNo'] is num && (j['angleNo'] as num) >= 1 ? (j['angleNo'] as num).toInt() : null,
        signageUnits: _signageUnits(j['annotations']).$1,
        unlinkedSignage: _signageUnits(j['annotations']).$2,
        hasVectorMarks: j['annotations'] is List && (j['annotations'] as List).isNotEmpty,
        annotationsJson: _ml(j['annotations']),
        clientId: (j['clientId'] ?? '').toString().isEmpty ? null : j['clientId'].toString(),
        category: (j['category'] ?? '').toString(),
        state: (j['state'] ?? 'DRAFT').toString(),
        mediaKey: (j['mediaKey'] ?? '').toString(),
        unitKey: _s(j['unitKey']),
        caption: (j['caption'] ?? '').toString(),
        capturedAt: _dt(j['capturedAt']),
        lat: _d(j['lat']),
        lng: _d(j['lng']),
        gpsAccuracy: _d(j['gpsAccuracy']),
        gpsVerified: j['gpsVerified'] == true,
        source: _s(j['source']),
        url: _s(j['url']),
        editedUrl: _s(j['editedUrl']),
        flags: [for (final f in (j['flags'] is List ? j['flags'] as List : const [])) f is Map ? (f['code'] ?? '').toString() : f.toString()],
        review: PhotoReview.fromJson(j['review']),
        version: j['version'] is num ? (j['version'] as num).toInt() : null,
        replaces: _s(j['replaces']),
        supersededBy: _s(j['supersededBy']),
        uploadedAt: _dt(j['uploadedAt']),
        uploadedBy: _s(j['uploadedBy']),
        capturedByRole: _s(j['capturedByRole']),
        device: _s(j['device']),
        removedAt: _dt(j['removedAt']),
        removedBy: _s(j['removedBy']),
        removeReason: _s(j['removeReason']),
        width: _px(j['width']),
        height: _px(j['height']),
      );

  /// The boards with a Signage rectangle (real area) among the marks, and whether one has no board link.
  static (Set<String>, bool) _signageUnits(dynamic marks) {
    final units = <String>{};
    var unlinked = false;
    if (marks is List) {
      for (final m in marks) {
        if (m is! Map || m['type'] != 'rectangle') continue;
        final w = m['w'], h = m['h'];
        if (w is! num || h is! num || !w.isFinite || !h.isFinite || w <= 0 || h <= 0) continue;
        final id = m['itemId'];
        if (id is String && id.isNotEmpty) {
          units.add(id);
        } else {
          unlinked = true;
        }
      }
    }
    return (units, unlinked);
  }

  /// A usable pixel size (positive whole number), else null.
  static int? _px(dynamic v) {
    final n = v is num ? v.round() : int.tryParse('${v ?? ''}');
    return n != null && n > 0 ? n : null;
  }
}

/// Label of a photo category: the phone's own name when it knows the key ([localPhotoLabel]: the board's seven, the previous seven,
/// the old six), else the key written in words ("NAME_BOARD" -> "Name board").
String photoCategoryLabel(String key) {
  final known = localPhotoLabel(key);
  if (known != null) return known;
  if (key.isEmpty) return 'Photo';
  final words = key.toLowerCase().split('_').join(' ');
  return words[0].toUpperCase() + words.substring(1);
}

/* ------------------------------------------------------------------ boards and installation */

const boardTypes = ['GSB', 'Acrylic', 'ACP', 'Vinyl', 'Flex', 'LED', 'Other'];
const boardUnits = ['FT', 'IN', 'M', 'CM', 'MM'];
const maxBoardItems = 12;

/// One unit of a board line (quantity 2 = two of these), with its OWN size, installation, site answers and notes. It is sent with the
/// board (`mediaItems[].units[]`); the unit's photos and its 2D / 3D pictures point at [key] (the phone's unit id, eg "b1_u2").
class BoardUnitItem {
  BoardUnitItem({
    required this.key,
    this.unitNo = 1,
    this.width,
    this.height,
    this.unit = 'FT',
    this.installationType,
    List<Map<String, String>>? answers,
    this.notes = '',
  }) : answers = answers ?? [];

  final String key;
  final int unitNo;
  double? width;
  double? height;
  String unit;
  String? installationType;

  /// Site-question answers of this unit: `{key, question, answer}` each.
  final List<Map<String, String>> answers;
  String notes;

  Json toJson() => {
        'key': key,
        'unitNo': unitNo,
        'width': ?width,
        'height': ?height,
        'unit': unit,
        'installationType': ?installationType,
        if (answers.isNotEmpty) 'answers': answers,
        if (notes.trim().isNotEmpty) 'notes': notes.trim(),
      };

  factory BoardUnitItem.fromJson(Json j) => BoardUnitItem(
        key: j['key'].toString(),
        unitNo: _i(j['unitNo'], 1),
        width: _d(j['width']),
        height: _d(j['height']),
        unit: boardUnits.contains(j['unit']) ? j['unit'] as String : 'FT',
        installationType: _s(j['installationType']),
        answers: [
          for (final a in (j['answers'] is List ? j['answers'] as List : const []))
            if (a is Map) {for (final e in a.entries) '${e.key}': '${e.value ?? ''}'},
        ],
        notes: (j['notes'] ?? '').toString(),
      );
}

/// One physical board. Boards made with "Add boards" (from 2026-11-23) are always quantity 1, have their own permanent [key]
/// (photos, reviews and rework point at it) and a number: [mediaType] + [seq] read "GSB-01". Older lines have no number and may
/// stand for several identical boards ([quantity] above 1).
class BoardItem {
  BoardItem({
    required this.key,
    this.name = 'GSB',
    this.mediaType = '',
    this.seq = 0,
    this.mediaCode = '',
    this.installationType,
    Map<String, dynamic>? answers,
    this.requiredPhotos = const [],
    this.quantity = 1,
    this.width,
    this.height,
    this.unit = 'FT',
    this.sided = 'SINGLE',
    this.condition = 'PROPOSED',
    this.position = '',
    this.notes = '',
    this.details,
    this.detailsUpdatedAt,
    List<BoardUnitItem>? units,
  })  : answers = answers ?? {},
        units = units ?? [];

  String key;
  String name;

  /// The units of this line (one per quantity), each with its own size, installation, answers. Empty = not sent (older lines / phones).
  List<BoardUnitItem> units;

  /// Short name of the media type the board was made from ("GSB", "ACP 2D"), as the person saw it. Empty on older lines.
  String mediaType;

  /// Number among the boards of the same media type (1 = "GSB-01"). 0 on older lines.
  int seq;

  /// Catalog code of the media type the board was made from (empty on older lines): it finds the installation methods and questions.
  String mediaCode;

  /// Catalog code of the installation method chosen for THIS board, and the answers to the site questions of this board, by key.
  String? installationType;
  final Map<String, dynamic> answers;

  /// Photo categories the SERVER requires for this board (`mediaItems[].required`). Read-only: never sent back.
  final List<String> requiredPhotos;
  int quantity;
  double? width;
  double? height;
  String unit;
  String sided; // SINGLE | DOUBLE
  String condition; // EXISTING | PROPOSED
  String position;
  String notes;

  /// The phone-only detail of this board (`{v, data}`, see board_details_codec.dart): per-unit answers, photo markings and so on.
  /// Null = the server holds none (old server, or nothing saved yet).
  Map<String, dynamic>? details;

  /// When the server stored [details] (its own clock); null for a blob that was never read from the server.
  DateTime? detailsUpdatedAt;

  /// Set by the bridge when [details] changed since the server last acknowledged it: only then it goes into the save
  /// (an absent `details` keeps what the server stores). Not part of any JSON.
  bool detailsDirty = false;

  /// A board that has its own number (made with "Add boards").
  bool get isNumbered => mediaType.isNotEmpty && seq > 0;

  /// "GSB-01" for a numbered board; an older line shows its name and key.
  String get label => isNumbered ? '$mediaType-${seq.toString().padLeft(2, '0')}' : (name.trim().isEmpty ? key : '${name.trim()} ($key)');

  factory BoardItem.fromJson(Json j) => BoardItem(
        key: j['key'].toString(),
        name: (j['name'] ?? 'GSB').toString(),
        mediaType: (j['mediaType'] ?? '').toString(),
        seq: _i(j['seq']),
        mediaCode: (j['mediaCode'] ?? '').toString(),
        installationType: (j['installationType'] ?? '').toString().isEmpty ? null : j['installationType'].toString(),
        answers: j['answers'] is Map ? Map<String, dynamic>.from(j['answers'] as Map) : null,
        requiredPhotos: _sl(j['required']),
        quantity: _i(j['quantity'], 1),
        width: _d(j['width']),
        height: _d(j['height']),
        unit: boardUnits.contains(j['unit']) ? j['unit'] as String : 'FT',
        sided: j['sided'] == 'DOUBLE' ? 'DOUBLE' : 'SINGLE',
        condition: j['condition'] == 'EXISTING' ? 'EXISTING' : 'PROPOSED',
        position: (j['position'] ?? '').toString(),
        notes: (j['notes'] ?? '').toString(),
        details: _detailsOf(j['details']),
        detailsUpdatedAt: j['details'] is Map ? _dt((j['details'] as Map)['updatedAt']) : null,
        units: [
          for (final u in (j['units'] is List ? j['units'] as List : const []))
            if (u is Map && u['key'] != null) BoardUnitItem.fromJson(Map<String, dynamic>.from(u)),
        ],
      );

  /// `{v, data}` when [j] is a map with a whole-number version and a map of data, else null (a damaged blob is ignored).
  static Map<String, dynamic>? _detailsOf(dynamic j) {
    if (j is! Map || j['v'] is! int || j['data'] is! Map) return null;
    return {'v': j['v'], 'data': Map<String, dynamic>.from(j['data'] as Map)};
  }

  /// Body item of `PUT /recce/shops/:siteId/draft`. [forServer] leaves `details` out while it is unchanged since the server
  /// stored it (absent = keep what is stored); every other use (copies, the on-device journal, test fakes) carries it whenever set.
  Json toJson({bool forServer = false}) => {
        'key': key,
        'name': name.trim(),
        if (isNumbered) ...{'mediaType': mediaType, 'seq': seq},
        if (mediaCode.isNotEmpty) 'mediaCode': mediaCode,
        if (installationType != null) 'installationType': installationType,
        if (answers.isNotEmpty) 'answers': answers,
        'quantity': quantity,
        'width': ?width,
        'height': ?height,
        'unit': unit,
        'sided': sided,
        'condition': condition,
        if (position.trim().isNotEmpty) 'position': position.trim(),
        if (notes.trim().isNotEmpty) 'notes': notes.trim(),
        if (units.isNotEmpty) 'units': [for (final u in units) u.toJson()],
        if (details != null && (!forServer || detailsDirty)) 'details': {'v': details!['v'], 'data': details!['data']},
      };

  BoardItem copy() => BoardItem.fromJson({...toJson(), 'required': requiredPhotos})
    ..detailsUpdatedAt = detailsUpdatedAt
    ..detailsDirty = detailsDirty;

  bool get hasSize => (width ?? 0) > 0 && (height ?? 0) > 0;
}

/// The number the next board of [mediaType] gets: one above the highest number already used by that type (a removed board's
/// number is not handed out again while a higher one exists).
int nextBoardSeq(Iterable<BoardItem> boards, String mediaType) {
  var top = 0;
  for (final b in boards) {
    if (b.mediaType == mediaType && b.seq > top) top = b.seq;
  }
  return top + 1;
}

/// Next free `b1, b2, ...` key.
String nextBoardKey(Iterable<String> used) {
  final taken = used.toSet();
  var n = 1;
  while (taken.contains('b$n')) {
    n++;
  }
  return 'b$n';
}

const triYes = 'YES';
const triNo = 'NO';
const triUnknown = 'NOT_ASSESSED';

/// Installation feasibility. An unanswered field is NOT_ASSESSED, never read as NO.
class Installation {
  Installation({
    this.ladderRequired = triUnknown,
    this.scaffoldingRequired = triUnknown,
    this.craneRequired = triUnknown,
    this.hydraRequired = triUnknown,
    this.manualInstallationPossible = triUnknown,
    this.electricalAccess = triUnknown,
    this.installationHeightFt,
    List<String>? accessRestrictions,
    this.obstruction = '',
    this.roadsideConstraints = '',
    this.safetyNotes = '',
    List<String>? additionalEquipment,
    this.notes = '',
  })  : accessRestrictions = accessRestrictions ?? [],
        additionalEquipment = additionalEquipment ?? [];

  String ladderRequired;
  String scaffoldingRequired;
  String craneRequired;
  String hydraRequired;
  String manualInstallationPossible;
  String electricalAccess; // AVAILABLE | NOT_AVAILABLE | NOT_ASSESSED
  double? installationHeightFt;
  List<String> accessRestrictions;
  String obstruction;
  String roadsideConstraints;
  String safetyNotes;
  List<String> additionalEquipment;
  String notes;

  static String _tri(dynamic v) => v == triYes || v == triNo ? v as String : triUnknown;

  factory Installation.fromJson(dynamic v) {
    final j = _m(v);
    return Installation(
      ladderRequired: _tri(j['ladderRequired']),
      scaffoldingRequired: _tri(j['scaffoldingRequired']),
      craneRequired: _tri(j['craneRequired']),
      hydraRequired: _tri(j['hydraRequired']),
      manualInstallationPossible: _tri(j['manualInstallationPossible']),
      electricalAccess: j['electricalAccess'] == 'AVAILABLE' || j['electricalAccess'] == 'NOT_AVAILABLE' ? j['electricalAccess'] as String : triUnknown,
      installationHeightFt: _d(j['installationHeightFt']),
      accessRestrictions: _sl(j['accessRestrictions']),
      obstruction: (j['obstruction'] ?? '').toString(),
      roadsideConstraints: (j['roadsideConstraints'] ?? '').toString(),
      safetyNotes: (j['safetyNotes'] ?? '').toString(),
      additionalEquipment: _sl(j['additionalEquipment']),
      notes: (j['notes'] ?? '').toString(),
    );
  }

  Json toJson() => {
        'ladderRequired': ladderRequired,
        'scaffoldingRequired': scaffoldingRequired,
        'craneRequired': craneRequired,
        'hydraRequired': hydraRequired,
        'manualInstallationPossible': manualInstallationPossible,
        'electricalAccess': electricalAccess,
        'installationHeightFt': ?installationHeightFt,
        'accessRestrictions': accessRestrictions,
        'obstruction': obstruction.trim(),
        'roadsideConstraints': roadsideConstraints.trim(),
        'safetyNotes': safetyNotes.trim(),
        'additionalEquipment': additionalEquipment,
        'notes': notes.trim(),
      };

  /// Body of `PUT /recce/shops/:siteId/draft`. A cleared height is sent as an explicit `null`: the server only removes the stored
  /// value on `null` (a missing key means "leave it as it is"), so [toJson] alone could never clear it.
  Json toDraftJson() => {...toJson(), 'installationHeightFt': installationHeightFt};

  /// Largest installation height the server accepts (`installationBody`: max 500).
  static const maxHeightFt = 500.0;

  /// The reason the height cannot be saved, or null.
  String? get heightProblem {
    final h = installationHeightFt;
    return h != null && h > maxHeightFt ? 'Installation height can be at most ${maxHeightFt.toInt()} ft' : null;
  }

  /// Labels of the five required yes/no answers that are still NOT_ASSESSED.
  List<String> get unanswered => [
        if (ladderRequired == triUnknown) 'Ladder',
        if (scaffoldingRequired == triUnknown) 'Scaffolding',
        if (craneRequired == triUnknown) 'Crane',
        if (hydraRequired == triUnknown) 'Hydra',
        if (manualInstallationPossible == triUnknown) 'Manual installation',
      ];
}

/* ------------------------------------------------------------------ review / versions */

class ReviewEntry {
  const ReviewEntry({required this.versionNo, required this.stageLabel, this.decision, this.comment = '', this.reviewer, this.decidedAt});

  final int versionNo;
  final String stageLabel;
  final String? decision; // null while pending
  final String comment;
  final String? reviewer;
  final DateTime? decidedAt;

  factory ReviewEntry.fromJson(Json j) => ReviewEntry(
        versionNo: _i(j['versionNo']),
        stageLabel: (j['stageLabel'] ?? j['stage'] ?? '').toString(),
        decision: _s(j['decision']),
        comment: (j['comment'] ?? '').toString(),
        reviewer: _s(j['reviewer']),
        decidedAt: _dt(j['decidedAt']),
      );
}

class ReworkItem {
  const ReworkItem({
    required this.type,
    this.id = '',
    this.category,
    this.categoryLabel,
    this.mediaKey = '',
    this.photo,
    this.note = '',
    this.resolved = false,
    this.resolvedInVersion,
    this.rejected = false,
    this.section,
    this.label = '',
  });

  /// A reworked CHECKLIST item (2026-11-25): the part of the app it belongs to (SHOP | PHOTOS | BOARDS | INSTALLATION; null on older
  /// items) and the checklist label ("Shop front visible"). [note] is the reviewer's own remark for that one item.
  final String? section;
  final String label;

  /// A checklist item the reviewer sent back that is not a photo or a board detail (type OTHER): it shows in its section, with its remark.
  bool get isSectionNote => type == 'OTHER';

  /// The section an OTHER item shows in; one without a section (an older item, or a key the server does not know) belongs to the shop.
  String get sectionKey => (section ?? '').isEmpty ? 'SHOP' : section!;

  /// A photo or board detail the reviewer rejected (not just "rework"): [note] is the reason for rejection.
  final bool rejected;
  final String type; // REPLACE_PHOTO | ADDITIONAL_PHOTO | FIX_MEASUREMENT (size) | FIX_QUANTITY | FIX_MEDIA_TYPE | OTHER

  /// A request to check / correct one detail of a board (its size, quantity or media type). The server asks for no answer to resubmit.
  bool get isBoardFix => boardFixTypes.contains(type);
  final String id;
  final String? category;
  final int? resolvedInVersion;
  final String? categoryLabel;
  final String mediaKey;
  final String? photo;
  final String note;
  final bool resolved;

  /// Asks for a NEW photo of [category]: an extra photo, or a "replace" that names a category but no photo (nothing to link
  /// `replaces` to, so it can only be answered with a new photo of that category).
  bool get asksForNewPhoto => !resolved && category != null && (type == 'ADDITIONAL_PHOTO' || (type == 'REPLACE_PHOTO' && photo == null));

  /// Whether one of the DRAFT photos [drafts] answers it: same category, and the same board when the item names one (server rule).
  bool answeredBy(Iterable<ShopPhoto> drafts) => drafts.any((d) => d.category == category && (mediaKey.isEmpty || d.mediaKey == mediaKey));

  factory ReworkItem.fromJson(Json j) => ReworkItem(
        type: (j['type'] ?? '').toString(),
        id: (j['id'] ?? '').toString(),
        category: _s(j['category']),
        resolvedInVersion: j['resolvedInVersion'] is num ? (j['resolvedInVersion'] as num).toInt() : null,
        categoryLabel: _s(j['categoryLabel']),
        mediaKey: (j['mediaKey'] ?? '').toString(),
        photo: _s(j['photo']),
        note: (j['note'] ?? '').toString(),
        resolved: j['resolved'] == true,
        rejected: j['rejected'] == true,
        section: _s(j['section']),
        label: (j['label'] ?? '').toString(),
      );
}

class ReworkEntry {
  const ReworkEntry({
    required this.id,
    required this.versionNo,
    required this.stageLabel,
    required this.kind,
    required this.status,
    this.instructions = '',
    this.requestedBy,
    this.requestedAt,
    this.resolvedAt,
    this.items = const [],
  });

  final String id;
  final int versionNo;
  final String stageLabel;
  final String kind;
  final String status; // OPEN | RESOLVED | ...
  final String instructions;
  final String? requestedBy;
  final DateTime? requestedAt;
  final DateTime? resolvedAt;
  final List<ReworkItem> items;

  bool get isOpen => status == 'OPEN';

  /// What this request says about one of its items: the item's note first, else the overall instructions; who asked and when.
  ReworkNote noteFor(ReworkItem i) => ReworkNote(
        reason: i.note.isNotEmpty ? i.note : instructions,
        note: i.note,
        instructions: instructions,
        by: requestedBy,
        role: stageLabel,
        at: requestedAt,
        reworkId: id,
        itemId: i.id.isEmpty ? null : i.id,
        rejected: i.rejected,
        itemType: i.type,
        label: i.label,
        section: i.section ?? '',
      );

  factory ReworkEntry.fromJson(Json j) => ReworkEntry(
        id: (j['id'] ?? '').toString(),
        versionNo: _i(j['versionNo']),
        stageLabel: (j['stageLabel'] ?? j['stage'] ?? '').toString(),
        kind: (j['kind'] ?? '').toString(),
        status: (j['status'] ?? '').toString(),
        instructions: (j['instructions'] ?? '').toString(),
        requestedBy: ReworkNote._name(j['requestedBy']),
        requestedAt: _dt(j['requestedAt']),
        resolvedAt: _dt(j['resolvedAt']),
        items: [for (final i in _ml(j['items'])) ReworkItem.fromJson(i)],
      );
}

/// An open rework item that asks for a new photo ("Additional photo requested"), with the reviewer's note and who asked.
class RequestedPhoto {
  const RequestedPhoto({required this.item, required this.note, required this.label});

  final ReworkItem item;
  final ReworkNote note;
  final String label;

  String get category => item.category ?? '';
  String get mediaKey => item.mediaKey;
  String get key => item.id.isNotEmpty ? item.id : '${note.reworkId}|$category|$mediaKey';

  /// The newest of [drafts] that answers this request, or null.
  ShopPhoto? answer(Iterable<ShopPhoto> drafts) {
    ShopPhoto? found;
    for (final d in drafts) {
      if (d.isDraft && item.answeredBy([d])) found = d;
    }
    return found;
  }
}

class VersionEntry {
  const VersionEntry({required this.version, this.submittedAt, this.photoCount = 0});

  final int version;
  final DateTime? submittedAt;
  final int photoCount;

  factory VersionEntry.fromJson(Json j) =>
      VersionEntry(version: _i(j['version']), submittedAt: _dt(j['submittedAt']), photoCount: _i(j['photoCount']));
}

/* ------------------------------------------------------------------ detail */

class ProjectInfo {
  const ProjectInfo({required this.id, required this.code, required this.name, this.client, this.expectedBy, this.closed = false});

  final String id;
  final String code;
  final String name;
  final String? client;
  final DateTime? expectedBy;
  final bool closed;

  factory ProjectInfo.fromJson(dynamic v) {
    final j = _m(v);
    return ProjectInfo(
      id: (j['id'] ?? '').toString(),
      code: (j['code'] ?? '').toString(),
      name: (j['name'] ?? '').toString(),
      client: _s(j['client']),
      expectedBy: _dt(j['expectedBy']),
      closed: j['closed'] == true,
    );
  }
}

/// `GET /recce/shops/:siteId` (also returned by draft, photo upload and submit).
class ShopDetail {
  const ShopDetail({
    required this.siteId,
    required this.siteCode,
    this.shopName,
    this.gstNumber = '',
    this.gstCheck,
    this.address = '',
    this.contactPerson,
    this.mobile,
    this.lat,
    this.lng,
    this.geoQuality,
    required this.project,
    required this.status,
    this.editable = false,
    this.version = 0,
    this.assignedAt,
    this.mediaItems = const [],
    required this.installation,
    this.notes = '',
    this.photos = const [],
    this.progressPercent = 0,
    this.missing = const [],
    this.serverRequired = const [],
    this.categoryNames = const {},
    this.versions = const [],
    this.reviews = const [],
    this.reworks = const [],
    this.correction = const [],
    this.contact,
    this.sessionLock,
    this.refusal,
    this.suggestedMedia = const [],
  });

  /// Media types Operations / CS suggested for this shop (server `suggestedMedia`, hints only: no board until the person adds it).
  final List<SuggestedMedia> suggestedMedia;

  /// Shop refusal with visit proof (server). [refusalActive] = a refusal is pending review or approved: no normal recce.
  final ShopRefusalState? refusal;
  bool get refusalActive => refusal?.active == true;
  bool get canRefuse => refusal?.canRefuse == true;

  /// The latest refusal is approved: the header shows Shop Refused instead of the recce status.
  bool get refusalApproved => refusal?.approved == true;

  /// Set by the server while the project work session is not active (`PROJECT_NOT_STARTED` / `PROJECT_COMPLETED`): read only.
  final String? sessionLock;

  /// Shop contact verification (server). [contactLocked] = the recce may not start yet (call the owner and confirm first).
  final ShopContactState? contact;
  bool get contactLocked => contact?.locked == true;

  /// What the server lets this login correct NOW while the shop is still under review (derived there; `editable` stays false).
  final List<CorrectionTarget> correction;

  /// The rejected photos that may be replaced now (stable server ids).
  Set<String> get correctionPhotoIds => {for (final t in correction) for (final p in t.photos) p.photoId};
  bool get inCorrection => !editable && correction.isNotEmpty;

  /// Display only: a rework was sent back and is now with the reviewers again (no active rework, shop in review). Shown only after the
  /// server confirmed the resubmission (status / version come from the server). [unitResubmitted] = a board went V1 -> V2 inside this round.
  bool awaitingBusinessReview({bool unitResubmitted = false}) =>
      (status == 'SUBMITTED' || status == 'UNDER_REVIEW') &&
      !inCorrection &&
      !reworks.any((r) => r.isOpen) &&
      (version > 1 || unitResubmitted || reworks.isNotEmpty);

  final String siteId;
  final String siteCode;
  final String? shopName;

  /// The shop's GST number kept on the server (empty = none) and the portal check of that number.
  final String gstNumber;
  final GstCheck? gstCheck;
  final String address;
  final String? contactPerson;
  final String? mobile;

  /// The shop's own map location (from its address); a photo is checked against it. Null = not known.
  final double? lat;
  final double? lng;

  /// Where [lat] / [lng] came from (server `geoQuality`: MANUAL, GPS, ADDRESS, AREA, PINCODE). Null = not sent (older server).
  final String? geoQuality;
  final ProjectInfo project;
  final String status;
  final bool editable;
  final int version;
  final DateTime? assignedAt;
  final List<BoardItem> mediaItems;
  final Installation installation;
  final String notes;
  final List<ShopPhoto> photos;
  final int progressPercent;

  /// `progress.missing`: what the SERVER still needs before this shop can be submitted (photo categories per board, and DIMENSIONS).
  final List<MissingEvidence> missing;

  /// Photo categories the server requires for the boards of this shop (`mediaItems[].required`), whether taken yet or not.
  final List<String> serverRequired;

  /// `categories`: every photo category the server knows, key to label.
  final Map<String, String> categoryNames;
  final List<VersionEntry> versions;
  final List<ReviewEntry> reviews;
  final List<ReworkEntry> reworks;

  String get title => shopName ?? siteCode;

  /// The shop overview is required only for a shop's FIRST submit (version 0): a rework / resubmit is never blocked by this newer rule.
  bool get shopOverviewRequired => version == 0;

  /// The shop's live overview photos (shop-level, stored on the server; uploads still queued are not here).
  List<ShopPhoto> get shopOverviewPhotos => [for (final p in photos) if (isShopOverview(p)) p];

  /// Newest photo of a category (the list is ordered oldest first).
  ShopPhoto? photoFor(String category) {
    ShopPhoto? found;
    for (final p in photos) {
      if (p.category == category) found = p;
    }
    return found;
  }

  /// Newest photo of [category] for the board [boardKey]. A photo with no board (taken before boards had their own photos) stands
  /// in for every board, the same rule as the server's `missingFor`; a photo of the board itself always wins.
  ShopPhoto? photoOf(String category, String boardKey) {
    ShopPhoto? own;
    ShopPhoto? shared;
    for (final p in photos) {
      if (p.category != category) continue;
      if (p.mediaKey == boardKey) {
        own = p;
      } else if (p.mediaKey.isEmpty) {
        shared = p;
      }
    }
    return own ?? shared;
  }

  /// This photo was resubmitted: it replaced an earlier (flagged) photo and went for review with the current version.
  bool isResubmitted(ShopPhoto? p) => p != null && p.replaces != null && !p.isDraft && p.version == version;

  /// How many photos of the board [boardKey] were resubmitted in the current version.
  int resubmittedCount(String boardKey) => photos.where((p) => p.mediaKey == boardKey && isResubmitted(p)).length;

  /// The standard photo places of [board]: the new seven ([boardPhotoCategories]), except for a board that was already SUBMITTED
  /// under the previous seven. A board that has a stored, non-draft photo and none of Back view, Close-up or Surroundings among
  /// them keeps the previous seven ([legacyBoardPhotoCategories]), so a rework resubmit is not blocked by three photos nobody asked
  /// for. Only submitted photos decide: a draft the person is taking now never changes the list, and the generated 2D / 3D pictures
  /// are not site photos. A new board, or any board of a shop that was never submitted, always has the new seven.
  ///
  /// THE one place that decides a board's photo places: the capture tiles, the upload places, the angle picker and the submit
  /// check all read it.
  List<PhotoCategoryDef> photoCategoriesFor(BoardItem board) {
    var submitted = false;
    for (final p in photos) {
      if (p.isDraft || p.removedAt != null || p.mediaKey != board.key || isRenderCategory(p.category)) continue;
      if (_newOnlyPhotoCategories.contains(p.category)) return boardPhotoCategories;
      submitted = true;
    }
    return submitted ? legacyBoardPhotoCategories : boardPhotoCategories;
  }

  /// Photo categories the server requires for [board] beyond its standard places ([photoCategoriesFor]), for example NAME_BOARD:
  /// its own required list plus anything `progress.missing` names for it. Each gets a capture tile in the board's section. A
  /// category that is one of the board's own places (the Front view the server also requires) is not repeated.
  List<PhotoCategoryDef> extraTilesFor(BoardItem board) {
    final out = <String, PhotoCategoryDef>{};
    final own = {for (final c in photoCategoriesFor(board)) c.key};
    void add(String category, String? label) {
      if (category.isEmpty || category == MissingEvidence.dimensions || own.contains(category) || out.containsKey(category)) return;
      out[category] = PhotoCategoryDef(category, categoryLabel(category, fallback: label), Icons.add_a_photo_outlined);
    }

    for (final c in board.requiredPhotos) {
      add(c, null);
    }
    for (final m in missing) {
      if (m.isPhoto && m.mediaKey == board.key) add(m.category, m.label);
    }
    return out.values.toList();
  }

  /// Name of a photo category: the phone's own name for the categories it knows ([localPhotoLabel]), else the server's label
  /// ([fallback] when the list lacks it), else the key written in words. THE label rule: every screen, the angle picker, the
  /// photo cards and the PDF caption read their names through it.
  String categoryLabel(String key, {String? fallback}) {
    final own = localPhotoLabel(key);
    if (own != null) return own;
    final name = categoryNames[key] ?? ((fallback ?? '').isNotEmpty ? fallback : null);
    return name ?? photoCategoryLabel(key);
  }

  /// Photo categories the server needs beyond the standard places (for example NAME_BOARD, MEASUREMENT): every required category of
  /// the boards plus anything `progress.missing` names. Each one gets a capture tile so the shop can actually be completed. A
  /// category is only "extra" when some board has no standard place for it (with no board at all: the new seven).
  List<ExtraPhotoSlot> get extraPhotoSlots {
    final out = <String, ExtraPhotoSlot>{};
    final places = mediaItems.isEmpty ? [boardPhotoCategories] : [for (final b in mediaItems) photoCategoriesFor(b)];
    void add(String category, String? label) {
      if (category.isEmpty || category == MissingEvidence.dimensions || places.every((list) => list.any((c) => c.key == category)) || out.containsKey(category)) return;
      out[category] = ExtraPhotoSlot(category: category, label: categoryLabel(category, fallback: label));
    }

    for (final c in serverRequired) {
      add(c, null);
    }
    for (final m in missing) {
      if (m.isPhoto) add(m.category, m.label);
    }
    return out.values.toList();
  }

  /// Open rework items that ask for a new photo, each with the reviewer's note (the "Additional photo requested" cards).
  List<RequestedPhoto> get requestedPhotos {
    final out = <RequestedPhoto>[];
    for (final r in reworks.where((r) => r.isOpen)) {
      for (final i in r.items.where((i) => i.asksForNewPhoto)) {
        out.add(RequestedPhoto(item: i, note: r.noteFor(i), label: categoryLabel(i.category!, fallback: i.categoryLabel)));
      }
    }
    return out;
  }

  /// Reason shown for a flagged photo: its own `review.openRework`, else the open rework item that names the photo.
  ReworkNote? reworkNoteFor(ShopPhoto p) {
    if (p.review.openRework != null) return p.review.openRework;
    for (final r in reworks.where((r) => r.isOpen)) {
      for (final i in r.items) {
        if (i.photo == p.id) return r.noteFor(i);
      }
    }
    return null;
  }

  /// Every open request to check / correct a detail of this board (`mediaKey`): its size (FIX_MEASUREMENT), quantity (FIX_QUANTITY) or
  /// media type (FIX_MEDIA_TYPE), each as a note (with `itemType`) for the board card. Empty when there is none.
  List<ReworkNote> boardReworksFor(String mediaKey) {
    if (mediaKey.isEmpty) return const [];
    return [
      for (final r in reworks.where((r) => r.isOpen))
        for (final i in r.items)
          if (i.isBoardFix && !i.resolved && i.mediaKey == mediaKey) r.noteFor(i),
    ];
  }

  /// The first open board request that names this board, as a note for the board card; null when there is none.
  ReworkNote? measurementReworkFor(String mediaKey) => boardReworksFor(mediaKey).firstOrNull;

  /// Open board requests (size, quantity or media type) that cannot sit on a board card: web reviewers may send them without a
  /// `mediaKey`, or with the key of a board that is not in [boardKeys] any more. They are shown as a general banner so the note is
  /// never lost. [forBoard] is the board key the item named (empty when it named none).
  List<({ReworkNote note, String forBoard})> measurementReworksWithoutBoard(Iterable<String> boardKeys) {
    final keys = boardKeys.toSet();
    final out = <({ReworkNote note, String forBoard})>[];
    for (final r in reworks.where((r) => r.isOpen)) {
      for (final i in r.items) {
        if (i.isBoardFix && !i.resolved && (i.mediaKey.isEmpty || !keys.contains(i.mediaKey))) {
          out.add((note: r.noteFor(i), forBoard: i.mediaKey));
        }
      }
    }
    return out;
  }

  /// Board key to its readable number ("GSB-02"), for texts that name a board.
  Map<String, String> get boardLabels => {for (final b in mediaItems) b.key: b.label};

  factory ShopDetail.fromJson(Json j) {
    final progress = _m(j['progress']);
    final needed = <String>[];
    for (final m in _ml(j['mediaItems'])) {
      for (final c in _sl(m['required'])) {
        if (!needed.contains(c)) needed.add(c);
      }
    }
    return ShopDetail(
      siteId: j['siteId'].toString(),
      siteCode: (j['siteCode'] ?? '').toString(),
      shopName: _s(j['shopName']),
      gstNumber: (j['gstNumber'] ?? '').toString(),
      gstCheck: j['gstCheck'] is Map ? GstCheck.fromJson(Map<String, dynamic>.from(j['gstCheck'] as Map)) : null,
      address: (j['address'] ?? '').toString(),
      contactPerson: _s(j['contactPerson']),
      mobile: _s(j['mobile']),
      lat: (j['lat'] as num?)?.toDouble(),
      lng: (j['lng'] as num?)?.toDouble(),
      geoQuality: _s(j['geoQuality']),
      project: ProjectInfo.fromJson(j['project']),
      status: (j['status'] ?? 'NOT_STARTED').toString(),
      editable: j['editable'] == true,
      version: _i(j['version']),
      assignedAt: _dt(j['assignedAt']),
      mediaItems: [for (final e in _ml(j['mediaItems'])) BoardItem.fromJson(e)],
      installation: Installation.fromJson(j['installation']),
      notes: (j['notes'] ?? '').toString(),
      photos: [for (final e in _ml(j['photos'])) ShopPhoto.fromJson(e)],
      progressPercent: shownProgress((j['status'] ?? 'NOT_STARTED').toString(), _i(progress['percent'])),
      missing: [for (final e in _ml(progress['missing'])) MissingEvidence.fromJson(e)],
      serverRequired: needed,
      categoryNames: {
        for (final e in _ml(j['categories']))
          if (_s(e['key']) != null) _s(e['key'])!: _s(e['label']) ?? _s(e['key'])!,
      },
      versions: [for (final e in _ml(j['versions'])) VersionEntry.fromJson(e)],
      reviews: [for (final e in _ml(j['reviews'])) ReviewEntry.fromJson(e)],
      reworks: [for (final e in _ml(j['reworks'])) ReworkEntry.fromJson(e)],
      // A project that is not started (or completed) allows no correction either: the server refuses it, so the phone shows none.
      correction: j['correction'] is Map && !(j['session'] is Map && (j['session'] as Map)['active'] == false) ? [for (final e in _ml((j['correction'] as Map)['targets'])) CorrectionTarget.fromJson(e)] : const [],
      sessionLock: j['session'] is Map && (j['session'] as Map)['active'] == false ? (j['session'] as Map)['reason']?.toString() : null,
      contact: ShopContactState.fromJson(j['contact']),
      refusal: ShopRefusalState.fromJson(j['refusal']),
      suggestedMedia: [for (final e in _ml(j['suggestedMedia'])) SuggestedMedia.fromJson(e)],
    );
  }
}

/// One board (unit) whose rejected photo(s) may be corrected now, with the reviewer's stage and reasons.
class CorrectionTarget {
  const CorrectionTarget({required this.reworkId, required this.mediaKey, required this.unitKey, required this.unitId, required this.stage, required this.version, required this.photos, this.fields = const [], this.fieldReasons = const [], this.measurement, this.draftMeasurement});
  final String reworkId;
  final String mediaKey;
  final String unitKey;
  final String unitId;
  final String stage;
  final int version;
  final List<CorrectionPhoto> photos;

  /// Measurement fields the reviewer sent back (width | height | both); empty for a photo-only rework.
  final List<String> fields;

  /// The reviewer's words for the measurement items (same order as [fields]; empty strings dropped when shown).
  final List<String> fieldReasons;
  final Map<String, dynamic>? measurement;
  /// The corrected measurement saved on the server, not sent yet.
  final Map<String, dynamic>? draftMeasurement;

  bool get isMeasurement => fields.isNotEmpty;
  bool get measurementSaved => draftMeasurement != null;
  bool allows(String field) => fields.contains('both') || fields.contains(field);

  factory CorrectionTarget.fromJson(Map<String, dynamic> j) => CorrectionTarget(
        reworkId: (j['reworkId'] ?? '').toString(),
        mediaKey: (j['mediaKey'] ?? '').toString(),
        unitKey: (j['unitKey'] ?? '').toString(),
        unitId: (j['unitId'] ?? '').toString(),
        stage: (j['stage'] ?? '').toString(),
        version: _i(j['version']),
        photos: [for (final e in _ml(j['photos'])) CorrectionPhoto.fromJson(e)],
        fields: [for (final f in _ml(j['fields'])) (f['field'] ?? 'both').toString()],
        fieldReasons: [for (final f in _ml(j['fields'])) (f['reason'] ?? '').toString()],
        measurement: j['measurement'] is Map ? _m(j['measurement']) : null,
        draftMeasurement: j['draftMeasurement'] is Map ? _m(j['draftMeasurement']) : null,
      );
}

/// What one board (unit key) still needs before Submit Rework, read from the server's own data (the same rule the server applies on
/// send): every rejected photo has an uploaded replacement (still uploading = not yet), a replacement of a marked photo is marked again,
/// and a requested measurement is saved.
class CorrectionProgress {
  const CorrectionProgress({this.photos = 0, this.replaced = 0, this.unmarked = 0, this.measurementAsked = false, this.measurementSaved = false});
  static const none = CorrectionProgress();

  final int photos;
  final int replaced;
  final int unmarked;
  final bool measurementAsked;
  final bool measurementSaved;

  bool get any => photos > 0 || measurementAsked;
  int get photosLeft => photos - replaced;
  bool get complete => any && photosLeft == 0 && unmarked == 0 && (!measurementAsked || measurementSaved);

  /// Items not done yet (one per rejected photo, one for the measurement): what the "Rework Required" lines count.
  int get itemsLeft => photosLeft + unmarked + (measurementAsked && !measurementSaved ? 1 : 0);
}

class CorrectionPhoto {
  const CorrectionPhoto({required this.photoId, this.category = '', this.reason = ''});
  final String photoId;
  final String category;
  final String reason;
  factory CorrectionPhoto.fromJson(Map<String, dynamic> j) => CorrectionPhoto(photoId: (j['photoId'] ?? '').toString(), category: (j['category'] ?? '').toString(), reason: (j['reason'] ?? '').toString());
}


/// Optional sales manager details of one shop of one project (all four parts optional). The visiting card itself is fetched on demand;
/// here only whether one exists and its name/size.
class SalesManager {
  const SalesManager({this.name = '', this.email = '', this.phone = '', this.cardName, this.cardSize = 0});
  final String name;
  final String email;
  final String phone;
  final String? cardName;
  final int cardSize;

  bool get hasCard => cardName != null;
  bool get isEmpty => name.isEmpty && email.isEmpty && phone.isEmpty && !hasCard;

  factory SalesManager.fromJson(Map<String, dynamic> j) {
    final c = j['card'];
    return SalesManager(
      name: (j['name'] ?? '').toString(),
      email: (j['email'] ?? '').toString(),
      phone: (j['phone'] ?? '').toString(),
      cardName: c is Map && (c['name'] ?? '').toString().isNotEmpty ? c['name'].toString() : null,
      cardSize: c is Map ? ((c['size'] as num?)?.toInt() ?? 0) : 0,
    );
  }
}

/// One media type suggested for the shop (server `suggestedMedia[]`): master media code + side (SINGLE / DOUBLE) + label.
/// [added] = the server already holds a board of this media + side.
class SuggestedMedia {
  const SuggestedMedia({required this.mediaCode, required this.side, required this.label, required this.added});
  final String? mediaCode;
  final String? side;
  final String label;
  final bool added;

  factory SuggestedMedia.fromJson(Map<String, dynamic> j) => SuggestedMedia(
        mediaCode: j['mediaCode']?.toString(),
        side: j['side']?.toString(),
        label: j['label']?.toString() ?? '',
        added: j['added'] == true,
      );
}
