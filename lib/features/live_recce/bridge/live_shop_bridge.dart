import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../data/catalog/signage_catalog.dart';
import '../../../core/widgets/input_formats.dart';
import '../../../data/models/models.dart';
import '../../../data/models/rework_flags.dart';
import '../data/rework_alert.dart';
import '../../../state/app_controller.dart';
import '../../../state/live_link.dart';
import '../../../features/survey/photo_render.dart' show renderMarkedPhotoJpeg;
import '../../../features/survey/site_markup_painter.dart' show MarkupLabels;
import '../data/live_draft_cache.dart';
import '../data/marked_copy_outbox.dart';
import '../data/recce_api.dart';
import '../data/report_marks.dart';
import '../data/recce_controllers.dart';
import '../data/recce_models.dart';
import 'board_details_codec.dart';

/// The server's catalog has no "Other" media type, so a custom ("+ Other") media group is stored as an ordinary board line without
/// a media code; its description travels in this answer (the server keeps answers of any key, text up to 300 characters). The
/// answer being present is what marks the line as an Other media group when the shop is read again.
const otherMediaAnswerKey = 'other_media';

/// Sent instead of a description when the group was described by a voice note only (the recording itself stays on the phone).
const otherMediaVoiceMarker = 'Voice note';

/// Shows ONE shop of the server with the screens built on the local [Shop] / [Board] models (the shop detail page, the media type
/// picker, the board editor) and carries what the person does there back to the server.
///
///  * server -> screens: every fresh read of the shop ([ShopDetailController.detail]) becomes a [Shop] in the [AppController]
///    ([hydrate]); the boards are one-to-one (board key = board id).
///  * screens -> server: a local edit ([localChanged]) is copied into the controller's boards and saved as the server draft
///    after a short pause; a photo taken on the phone goes through the upload queue into the first free photo place of its board.
///  * submit goes through [ShopDetailController.submit], so the server's own checks apply.
class LiveShopBridge extends ChangeNotifier implements LiveShopLink, LiveLinkPhotoRefresh, LiveLinkCorrection, LiveLinkRetake, LiveLinkShopOverview {
  LiveShopBridge({required this.app, required this.ctrl, required this.userId, required this.userName, this.userPhone = '', this.cache, this.renderMarked = _renderMarked, this.renderReport, this.reportMarks}) {
    ctrl.pruneAnswersOnSave = false;
    ctrl.localInstallation = _hasLocalInstallation;
    ctrl.addListener(_onCtrl);
  }

  /// The "Other" installation is not sent to the server (its catalog has no such code, see [_copyBoards]): a unit whose effective
  /// installation is Other WITH a valid description (text or voice) still has its installation chosen. Never true for a standard code
  /// the server should hold, nor for an Other installation that was not described.
  bool _hasLocalInstallation(BoardItem item, String? unitKey) {
    final b = app.shop(siteId)?.boards.where((x) => x.id == item.key).firstOrNull;
    if (b == null) return false;
    final units = [for (final u in b.activeUnits) if (unitKey == null || u.id == unitKey) u];
    if (units.isEmpty) return false;
    // A line the server returned WITHOUT units (an older server) has no per-board codes of its own on this phone's copy: the boards'
    // standard codes, checked against the media, count from the phone's own state. Never a missing or incompatible code.
    final standardOk = unitKey == null;
    return units.every((u) {
      final code = b.installationOf(u);
      if (SignageCatalog.isOtherInstallation(code)) return u.customInstallation?.isValid ?? false;
      return standardOk && code != null && (SignageCatalog.allowsInstallation(b, code) || (SignageCatalog.media(b.mediaCode)?.installations.contains(code) ?? false));
    });
  }

  /// The on-device retry journal (null = none, e.g. in a test that does not need it).
  final LiveDraftCache? cache;

  /// Builds the final report PDF of this shop with the phone's existing report engine (null = reports are not sent to the server, e.g. in a
  /// test). Nothing is stored on the phone by it, so no history entry is made.
  final Future<Uint8List> Function(String siteId)? renderReport;

  /// Where the "report still to send" marker of a shop is kept (shop id -> version). Defaults to the app's SharedPreferences.
  final ReportMarks? reportMarks;

  /// Real stage of the report after a submit ("Generating PDF…", "Uploading PDF…"), or null.
  String? reportStage;

  /// Draws the marked copy of a photo (a test gives its own: the real one reads the picture from its file or link).
  final Future<Uint8List?> Function(SitePhoto photo, MarkupLabels labels) renderMarked;

  static Future<Uint8List?> _renderMarked(SitePhoto photo, MarkupLabels labels) => renderMarkedPhotoJpeg(photo, labels: labels);

  final AppController app;
  final ShopDetailController ctrl;
  final String userId;
  final String userName;
  final String userPhone;

  String get siteId => ctrl.siteId;
  String get projectId => 'live-project-${ctrl.detail?.project.id ?? ''}';
  String get taskId => 'live-task-$siteId';

  /// The server's refusal of the last draft save (shown to the person), or null.
  String? syncError;
  bool syncing = false;

  Timer? _debounce;

  /// Counts local edits. A save that finishes while this moved on must not put the server's older copy over the newer edit.
  var _editSeq = 0;
  var _attached = false;
  var _disposed = false;
  ShopDetail? _hydratedFor;
  var _hydratedPending = '';

  /// Photos that came from the server, and photos of this phone already handed to the upload queue.
  Set<String> _serverPhotoIds = {};
  final Set<String> _queuedIds = {};

  /// Board key -> signature of the phone-only detail the server last acknowledged (null = it holds none). Only a detail that
  /// differs goes into a save.
  Map<String, String?> _acked = {};

  /// Boards whose detail broke a server limit in the last copy ("too much detail on GSB-01"): not sent, shown to the person.
  List<String> _detailsProblems = [];

  /// A local edit waits to be saved (or is being saved): the server's copy must not overwrite it meanwhile.
  bool get _localPending => (_debounce?.isActive ?? false) || syncing || ctrl.dirty;

  /// An edit that is not on the server yet (screens ask before closing).
  bool get hasPending => _localPending;

  /* ------------------------------------------------------------------ server -> screens */

  String _pendingSig() => [...ctrl.pending.map((u) => '${u.id}:${u.status.name}'), ...ctrl.syncing.map((u) => '${u.id}:sync')].join(',');

  void _onCtrl() {
    if (_disposed) return;
    final d = ctrl.detail;
    if (d == null || _localPending) return;
    final pending = _pendingSig();
    if (identical(d, _hydratedFor) && pending == _hydratedPending) return;
    hydrate();
  }

  /// Builds the local shop from the current server read and gives it to the [AppController].
  void hydrate({List<BoardItem>? items, bool keepLocal = true}) {
    final d = ctrl.detail;
    if (d == null || _disposed) return;
    _hydratedFor = d;
    _hydratedPending = _pendingSig();
    if (items == null) _ackFrom(d);
    final shop = _shopFrom(d, items ?? d.mediaItems, keepLocal: keepLocal);
    if (!_attached) {
      _attached = true;
      app.attachLiveShop(
        user: AppUser(id: userId, code: userId, pin: '0000', name: userName, role: UserRole.vendor, mobile: userPhone),
        project: Project(
          id: projectId,
          code: d.project.code,
          name: d.project.name,
          client: d.project.client ?? '',
          description: '',
          region: '',
          startDate: d.assignedAt ?? DateTime.now(),
          endDate: d.project.expectedBy ?? DateTime.now(),
          coordinatorName: '',
          coordinatorPhone: '',
        ),
        task: RecceTask(
          id: taskId,
          projectId: projectId,
          title: d.title,
          location: d.address,
          city: '',
          dueDate: d.project.expectedBy ?? DateTime.now(),
          assignedVendorId: userId,
        ),
        shop: shop,
        link: this,
      );
    } else {
      app.replaceLiveShop(shop);
    }
    app.setReworkFlags(siteId, _reworkFlagsFrom(d));
    app.setCorrectionIds(siteId, ctrl.inCorrection ? d.correctionPhotoIds : const {});
    notifyListeners();
    _syncMarkedSoon();
  }

  /// The reviewers' open requests as flags for the screens: every flagged photo by its stable id (server id and client id) with ALL
  /// its open comments (Operations and Client Servicing can both ask), and the media groups with a board-detail request.
  ReworkFlags _reworkFlagsFrom(ShopDetail d) {
    final open = d.reworks.where((r) => r.isOpen).toList();
    final alert = ReworkAlert.of(
      d,
      answeredPhoto: (p) => ctrl.draftReplacementOf(p) != null || ctrl.pendingReplacementOf(p) != null,
    );
    final photos = <ReworkPhotoFlag>[];
    for (final fp in alert.photos) {
      final p = fp.photo;
      final comments = <ReworkComment>[
        for (final r in open)
          for (final i in r.items.where((i) => i.photo == p.id && !i.resolved))
            ReworkComment(text: r.noteFor(i).reason, by: r.requestedBy, role: r.stageLabel, rejected: i.rejected),
      ];
      if (comments.isEmpty && fp.note != null) {
        comments.add(ReworkComment(text: fp.note!.reason, by: fp.note!.by, role: fp.note!.role, rejected: fp.rejected));
      }
      photos.add(ReworkPhotoFlag(
        photoIds: {p.id, if (p.clientId != null) p.clientId!},
        boardId: p.mediaKey,
        boardLabel: fp.board,
        angle: fp.angle,
        comments: comments,
        answered: fp.answered,
      ));
    }
    final fixes = <String, int>{};
    for (final f in alert.boardFixes) {
      if (f.mediaKey.isNotEmpty) fixes[f.mediaKey] = (fixes[f.mediaKey] ?? 0) + 1;
    }
    return ReworkFlags(photos: photos, boardFixes: fixes, shopOpen: open.isNotEmpty);
  }

  /// A fresh shop (nothing saved yet) comes with one blank placeholder board from the server. It is not shown: the shop starts with
  /// "No signage added" and the person adds the real media types.
  /// Also hidden after the shop has been started (assigned to a login = IN_PROGRESS), as long as nothing was chosen or captured on
  /// it: no media type and no photo. A board the person really worked on always has one of them.
  static bool _isSeed(ShopDetail d, BoardItem b) =>
      b.mediaCode.isEmpty &&
      !b.answers.containsKey(otherMediaAnswerKey) && // a custom ("Other") media group has no media code either
      (d.status == 'NOT_STARTED' || !d.photos.any((p) => p.mediaKey == b.key && p.removedAt == null));

  /// The site checklist, electrical survey and per-board answers are kept on this phone only (the server draft does not carry them).
  /// A fresh read of the shop builds new boards, so what was answered is copied over from the boards shown until now; otherwise every
  /// save would make the answered questions "pending" again.
  static void _keepLocalAnswers(Shop? old, List<Board> fresh) {
    if (old == null) return;
    for (final b in fresh) {
      final before = old.boards.where((x) => x.id == b.id).firstOrNull;
      if (before == null) continue;
      // A voice note of a custom ("Other") media group stays on this phone (the server keeps the typed description only).
      final spec = b.customMedia;
      final voice = before.customMedia?.voice;
      if (spec != null && voice != null) {
        spec.voice = voice;
        if (spec.text.trim() == otherMediaVoiceMarker) spec.text = '';
      }
      // The server's catalog does not know the "Other" installation, so it is not sent (see _copyBoards): keep it on this phone.
      if (b.installationCode == null && SignageCatalog.isOtherInstallation(before.installationCode)) {
        b.installationCode = before.installationCode;
      }
      // Markings drawn on a photo (the board marked on it) stay with the same photo.
      for (final p in b.photos) {
        final was = before.photos.where((x) => x.id == p.id).firstOrNull;
        if (was == null) continue;
        p.annotations = List.of(was.annotations);
        p.markup = was.markup;
        // A replacement's board comes from the server (see _photoFrom); an upload card that had none never clears it.
        if (was.unitIds.isNotEmpty || p.unitIds.isEmpty) p.unitIds = List.of(was.unitIds);
        p.gsbView = was.gsbView;
      }
      // Phone-only extras of the line: voice notes, live previews / AR / exported marked photos, comparisons, the drawing, the GSB
      // overrides and LED side and the archived answers of a media type the line had before. The server holds none of them.
      b.voiceNotes = List.of(before.voiceNotes);
      b.previews = List.of(before.previews);
      b.comparisons = List.of(before.comparisons);
      b.drawingPath = before.drawingPath;
      b.gsbOverrides = List.of(before.gsbOverrides);
      b.gsbLedSide = before.gsbLedSide;
      b.answersArchive = Map.of(before.answersArchive);
      b.legacyMediaCode ??= before.legacyMediaCode;
      // "Different sizes" lives on this phone only: the server holds ONE width and height per line (the first board's, see
      // AppController._mirrorPrimarySize). When the server copy is still that same size, the boards keep their own sizes.
      final first = before.units.firstOrNull;
      if (before.sizeMode == SizeMode.different &&
          before.quantity == b.quantity &&
          before.unit == b.unit &&
          first != null &&
          first.width == b.width &&
          first.height == b.height) {
        b.sizeMode = SizeMode.different;
        for (final u in b.units) {
          final was = before.units.where((x) => x.id == u.id).firstOrNull;
          if (was == null) continue;
          u.width = was.width;
          u.height = was.height;
        }
      }
      for (final u in b.units) {
        final was = before.units.where((x) => x.id == u.id).firstOrNull;
        if (was == null) continue;
        u.checklist = Map.of(was.checklist);
        u.electrical = was.electrical;
        u.siteAnswers = Map.of(was.siteAnswers);
        u.measurements = was.measurements;
        u.installationDetails = was.installationDetails;
        u.notes = was.notes;
        u.customInstallation ??= was.customInstallation;
        u.installationCode ??= was.installationCode;
      }
      // The server holds ONE position per line (unit 1's): the placement of units 2..n lives on this phone only.
      for (final u in b.units.skip(1)) {
        final was = before.units.where((x) => x.id == u.id).firstOrNull;
        if (was != null) u.placement = was.placement;
      }
    }
  }

  void _ackFrom(ShopDetail d) {
    _acked = {for (final b in d.mediaItems) b.key: b.details == null ? null : detailsSignature(b.details!['data'])};
  }

  Shop _shopFrom(ShopDetail d, List<BoardItem> items, {bool keepLocal = true}) {
    final boards = [for (final b in items) if (!_isSeed(d, b)) _boardFrom(d, b)];
    if (keepLocal) _keepLocalAnswers(app.shop(siteId), boards);
    final firstFix = boards.expand((b) => b.photos).map((p) => p.geo).whereType<GeoFix>().firstOrNull;
    // The shop's GST number comes from the server; a number typed here that the server does not have yet (offline, or the save is on
    // its way) is kept until it does, so a refresh never wipes what the person typed.
    final before = app.shop(siteId);
    final serverGst = d.gstNumber.isNotEmpty;
    final gst = serverGst ? d.gstNumber : (before?.gstNumber ?? '');
    final gstCheck = serverGst && d.gstCheck?.gstin == d.gstNumber ? d.gstCheck : (before?.gstCheck?.gstin == gst ? before?.gstCheck : null);
    return Shop(
      id: siteId,
      projectId: projectId,
      taskId: taskId,
      name: d.shopName ?? d.siteCode,
      code: d.siteCode,
      gstNumber: gst,
      gstCheck: gstCheck,
      ownerName: d.contactPerson ?? '',
      phone: d.mobile ?? '',
      address: d.address,
      geo: firstFix,
      status: _statusOf(d),
      boards: boards,
      createdAt: d.assignedAt,
    );
  }

  RecceStatus _statusOf(ShopDetail d) {
    if (ctrl.canEdit) {
      return switch (d.status) {
        'NOT_STARTED' => RecceStatus.notStarted,
        'REWORK_REQUIRED' || 'REJECTED' => RecceStatus.rejectedBusiness,
        _ => RecceStatus.inProgress,
      };
    }
    return switch (d.status) {
      'APPROVED' => RecceStatus.approved,
      'REJECTED' => RecceStatus.rejectedBusiness,
      _ => RecceStatus.pendingBusiness,
    };
  }

  Board _boardFrom(ShopDetail d, BoardItem b) {
    final catalog = ctrl.catalog;
    final media = b.mediaCode.isEmpty ? null : catalog.mediaByCode(b.mediaCode);
    final photos = <SitePhoto>[
      ..._orderedServerPhotos(d, b, pendingReplaces: {for (final u in [...ctrl.pending, ...ctrl.syncing]) ?u.replaces}).map((p) => _photoFrom(d, p)),
      // Photos taken on this phone that are still on their way up.
      // ... and photos the server stored whose picture the shop read does not list yet (kept from the phone's copy: no "Photo not found").
      for (final u in [...ctrl.pending, ...ctrl.syncing])
        if (u.mediaKey == b.key)
          SitePhoto(
            id: u.id,
            path: u.path,
            label: d.categoryLabel(u.category),
            capturedAt: u.capturedAt ?? DateTime.now(),
            width: u.width ?? 1200,
            height: u.height ?? 900,
            geo: _fix(u.lat, u.lng, u.accuracy, u.capturedAt),
          ),
    ];
    _serverPhotoIds = {..._serverPhotoIds, for (final p in d.photos) ...[p.id, if (p.clientId != null) p.clientId!]};
    // A custom ("Other") media group: no media code on the server, the description is in an answer.
    final otherText = b.mediaCode.isEmpty ? b.answers[otherMediaAnswerKey]?.toString().trim() : null;
    final isOther = otherText != null && otherText.isNotEmpty;
    final isNlb = b.mediaCode == SignageCatalog.nlb;
    final board = Board(
      id: b.key,
      name: b.isNumbered ? b.label : (media?.shortName ?? b.name),
      mediaCode: isOther ? SignageCatalog.otherMedia : (b.mediaCode.isEmpty ? null : b.mediaCode),
      customMedia: isOther ? CustomSpec(text: otherText) : null,
      // NLB Single / Double Side are the two NLB fabrication subtypes (the server only keeps single / double).
      nlbSubtype: isNlb ? (b.sided == 'DOUBLE' ? 'NLB_BOX_FRAME' : 'NLB_SINGLE_FRAME') : null,
      installationCode: b.installationType,
      answers: {...b.answers}..remove(otherMediaAnswerKey),
      width: b.width,
      height: b.height,
      unit: _unitOf(b.unit),
      quantity: b.quantity < 1 ? 1 : b.quantity,
      textNote: b.notes,
      photos: photos,
      // A GSB line always has an explicit side on the server (single or double), so the type sheet preselects it; other media keep null.
      doubleSided: b.sided == 'DOUBLE' ? true : (b.mediaCode == SignageCatalog.gsb ? false : null),
      checklistRequired: true,
    );
    for (final u in board.units) {
      u.placement = b.position;
    }
    // What the server's board fields cannot hold (per-unit data, the markings on the photos ...): rebuilt from the saved detail.
    applyBoardDetails(board, b.details);
    return board;
  }

  /// The live photos of board [b] that the screens show, in the order the board's places read: the seven standard photos (Front view,
  /// Left angle, Right angle, Back view, Close-up, Long shot, Surroundings), then every other category in the order the server sent
  /// them. Superseded and removed photos, photos without a picture yet and the generated 2D / 3D pictures (not site photos, see
  /// [isRenderCategory]) are left out. The order is stable and no photo id changes (markings are copied by id).
  static List<ShopPhoto> _orderedServerPhotos(ShopDetail d, BoardItem b, {Set<String> pendingReplaces = const {}}) {
    final all = [
      for (final p in d.photos)
        if (p.mediaKey == b.key && p.removedAt == null && p.supersededBy == null && !isRenderCategory(p.category) && (p.url ?? '').isNotEmpty) p,
    ];
    // A rejected photo that already has its replacement (a draft that `replaces` it, or one still uploading) is not shown as a second
    // current photo: the replacement takes its place in the list. The old photo stays on the server (history; SUPERSEDED on submit).
    final replacedBy = {for (final p in all) if (p.isDraft && p.replaces != null) p.replaces!: p};
    final shown = <ShopPhoto>[
      for (final p in all)
        if (replacedBy.containsKey(p.id)) replacedBy[p.id]!
        else if (pendingReplaces.contains(p.id)) ...const <ShopPhoto>[]
        else if (!(p.isDraft && p.replaces != null && all.any((o) => o.id == p.replaces))) p,
    ];
    int rank(ShopPhoto p) {
      final i = boardPhotoCategories.indexWhere((c) => c.key == p.category);
      return i < 0 ? boardPhotoCategories.length : i;
    }

    // List.sort is not stable: the arrival position breaks ties, so photos of one category keep the server's order.
    final order = {for (var i = 0; i < shown.length; i++) shown[i]: i};
    return shown..sort((x, y) => rank(x) != rank(y) ? rank(x).compareTo(rank(y)) : order[x]!.compareTo(order[y]!));
  }

  /// A REPLACEMENT photo (it `replaces` a rejected one) also takes its board (unit) and its marks from the server: while the shop is
  /// locked for review its board details cannot be saved, so without this the replacement counted for no board ("Photos 0 / 1",
  /// "Boards Marked 0 / 1") and its marks were gone after a restart. Board details, when saved, still win (applied afterwards);
  /// marks made on this phone win too (see [_keepLocalAnswers]). Other photos are unchanged.
  SitePhoto _photoFrom(ShopDetail d, ShopPhoto p) {
    final replacement = p.replaces != null;
    return SitePhoto(
      id: p.clientId ?? p.id,
      path: p.url!,
      label: d.categoryLabel(p.category),
      angleNo: p.angleNo,
      capturedAt: p.capturedAt ?? p.uploadedAt ?? DateTime.now(),
      width: p.width ?? 1200,
      height: p.height ?? 900,
      geo: _fix(p.lat, p.lng, p.gpsAccuracy, p.capturedAt),
      rework: _reworkOf(d, p),
      replacesId: p.replaces,
      unitIds: replacement && p.unitKey != null ? [p.unitKey!] : null,
      annotations: replacement ? _annotationsOf(p) : null,
    );
  }

  static List<Annotation>? _annotationsOf(ShopPhoto p) {
    final out = <Annotation>[];
    for (final a in p.annotationsJson) {
      try {
        out.add(Annotation.fromJson(a));
      } catch (_) {
        // a mark this build cannot read is skipped (never guessed)
      }
    }
    return out.isEmpty ? null : out;
  }

  /// Open reviewer request that names exactly this photo (matched by the server photo id, never by angle or position).
  PhotoReworkFlag? _reworkOf(ShopDetail d, ShopPhoto p) {
    final n = d.reworkNoteFor(p);
    if (n == null) return null;
    return PhotoReworkFlag(
      comment: [n.note, n.reason, n.instructions].firstWhere((t) => t.trim().isNotEmpty, orElse: () => ''),
      reviewerRole: n.role,
      at: n.at,
    );
  }

  /// The angle names a new photo of board [boardId] can be taken for: the names of its photo places ([ShopDetail.photoCategoriesFor]
  /// plus what the server requires on top), written by [ShopDetail.categoryLabel] like every photo card, so the angle picked is the
  /// angle stored and shown. A board the server does not hold yet is a new board: the new seven.
  @override
  List<String> photoAngles(String boardId) {
    final d = ctrl.detail;
    if (d == null) return const [];
    final saved = d.mediaItems.where((m) => m.key == boardId).firstOrNull;
    final categories = saved != null
        ? [for (final s in ctrl.photoSlotsOf(saved)) s.category]
        : [for (final c in boardPhotoCategories) c.key];
    return [for (final c in categories) d.categoryLabel(c)];
  }

  @override
  GeoFix? get shopMapLocation {
    final d = ctrl.detail;
    return d == null ? null : _fix(d.lat, d.lng, 0, null);
  }

  GeoFix? _fix(double? lat, double? lng, double? acc, DateTime? at) =>
      lat == null || lng == null || (lat == 0 && lng == 0) ? null : GeoFix(latitude: lat, longitude: lng, accuracyM: acc ?? 0, capturedAt: at ?? DateTime.now());

  static MeasureUnit _unitOf(String u) => switch (u) {
        'IN' => MeasureUnit.inch,
        'M' => MeasureUnit.m,
        'MM' => MeasureUnit.mm,
        _ => MeasureUnit.ft,
      };

  static String _unitCode(MeasureUnit u) => switch (u) {
        MeasureUnit.ft => 'FT',
        MeasureUnit.inch => 'IN',
        MeasureUnit.m => 'M',
        MeasureUnit.mm => 'MM',
      };

  /* ------------------------------------------------------------------ screens -> server */

  @override
  void localChanged() {
    if (_disposed || !(ctrl.canEdit || ctrl.inCorrection)) return;
    _editSeq++;
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 900), () => unawaited(_push()));
    notifyListeners();
  }

  @override
  Future<String?> saveDraft() async {
    _debounce?.cancel();
    return _push();
  }

  /// Copies the local boards into the controller's boards, hands new photos to the upload queue and saves the draft.
  Future<String?> _push() async {
    final shop = app.shop(siteId);
    if (shop == null || _disposed) return null;
    if (!ctrl.canEdit) {
      // Locked under review: only a photo that replaces a rejected one goes to the server (the draft itself is never saved here).
      if (!ctrl.inCorrection) return null;
      try {
        await _syncPhotos(shop);
        _syncMarkedSoon(fromEdit: true);
      } catch (e) {
        return e.toString();
      }
      notifyListeners();
      return null;
    }
    if (syncing) {
      _debounce?.cancel();
      _debounce = Timer(const Duration(milliseconds: 600), () => unawaited(_push()));
      return null;
    }
    syncing = true;
    syncError = null;
    final editsAtStart = _editSeq;
    notifyListeners();
    String? error;
    try {
      _copyBoards(shop);
      await _syncPhotos(shop);
      _syncMarkedSoon(fromEdit: true);
      // An empty list is saved too: removing the last media type must reach the server, or it comes back on the next read.
      if (ctrl.dirty) {
        // The journal is written before the request: a save that never arrives (no network, app killed) is not lost with the screen.
        await _journalWrite();
        error = await ctrl.saveDraft();
        if (error == null) {
          final saved = ctrl.detail;
          if (saved != null) _ackFrom(saved);
          if (_editSeq == editsAtStart) await cache?.clear(userId, siteId);
        }
      }
    } catch (e) {
      error = e.toString();
    } finally {
      syncing = false;
    }
    // A board whose detail is over a server limit is never cut silently: the rest is saved, and this says what was left out.
    if (error == null && _detailsProblems.isNotEmpty) error = _detailsProblems.map((n) => 'Too much detail on $n').join('; ');
    syncError = error;
    if (_disposed) return error;
    if (error == null && (_editSeq != editsAtStart || (_debounce?.isActive ?? false))) {
      // The person kept typing while this save was on its way (a width entered, then the height): the server's copy is older than
      // what is on the screen. Showing it would wipe that edit; the next save (already scheduled) sends it and shows the result.
      notifyListeners();
    } else if (error == null) {
      _hydratedFor = null; // the next read of the shop is shown
      hydrate();
    } else {
      notifyListeners();
    }
    return error;
  }

  static String _cap(String s, int max) => s.length > max ? s.substring(0, max) : s;

  static String _detailsSig(BoardItem b) => b.details == null ? '' : detailsSignature(b.details!['data']);

  /// The newest time the server stored a board detail, as of the last read (the journal's base).
  DateTime? get _serverDetailsAt {
    DateTime? top;
    for (final b in ctrl.detail?.mediaItems ?? const <BoardItem>[]) {
      final at = b.detailsUpdatedAt;
      if (at != null && (top == null || at.isAfter(top))) top = at;
    }
    return top;
  }

  Future<void> _journalWrite() async {
    final c = cache;
    if (c != null) await c.save(userId, siteId, ctrl.boards, baseAt: _serverDetailsAt);
  }

  /// Puts the boards of the last unacknowledged draft (the journal) over the server's copy, and sends them again. Called once after
  /// the shop is read. A journal is used only when the server has nothing newer than what it was written against (a newer copy
  /// came from the web or another phone and wins); otherwise it is deleted. Returns whether a journal was applied.
  Future<bool> restoreJournal() async {
    final c = cache;
    final d = ctrl.detail;
    if (c == null || d == null || _disposed || !ctrl.canEdit || _localPending) return false;
    final journal = await c.load(userId, siteId);
    if (journal == null || _disposed) return false;
    final serverAt = _serverDetailsAt;
    final base = journal.baseAt;
    // An empty journal is a real unsent edit (the last media type removed), not "nothing to restore".
    if (serverAt != null && (base == null || serverAt.isAfter(base))) {
      await c.clear(userId, siteId);
      return false;
    }
    final items = [
      for (final j in journal.boards)
        BoardItem.fromJson({...j.toJson(), 'required': d.mediaItems.where((m) => m.key == j.key).firstOrNull?.requiredPhotos ?? const <String>[]})
          ..detailsDirty = j.details != null,
    ];
    ctrl.boards = items;
    ctrl.markDirty();
    hydrate(items: items, keepLocal: false); // the journal is newer than the copy just read: it is not overlaid by it
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 300), () => unawaited(_push()));
    return true;
  }

  /// What decides whether the draft has to be sent again: every board field the server holds, each unit, and the phone-only detail.
  static String _draftSig(List<BoardItem> boards) =>
      '${boards.map((b) => '${b.key}|${b.mediaCode}|${b.installationType}|${b.width}|${b.height}|${b.unit}|${b.quantity}|${b.sided}|${b.notes}|${b.position}|${b.answers}|${b.units.map((u) => u.toJson()).join(',')}').join(';')}#${boards.map(_detailsSig).join(';')}';

  /// The server's rules for a unit (see `mediaItemBody.units`): a key of letters, digits, `_` and `-`; an installation code of lower-case
  /// letters, digits and `_`. A value that breaks a rule is left out, never sent (one bad value would refuse the whole save).
  static final _unitKeyRule = RegExp(r'^[A-Za-z0-9_-]{1,40}$');
  static final _installationRule = RegExp(r'^[a-z0-9_]{2,40}$');

  /// Photo + unit pairs already moved on the server (see [_syncPhotos]).
  final Set<String> _unitRetagged = {};

  /// The unit of board [b] that photo [p] belongs to: the unit it was taken for or marked for, else the board's first unit. [p] null = the
  /// board's first unit. Null when the board has no unit the server accepts.
  String? _unitKeyOf(Board b, SitePhoto? p) {
    final units = b.activeUnits;
    final ok = {for (final u in units) if (_unitKeyRule.hasMatch(u.id)) u.id};
    if (p != null) {
      for (final id in [...p.unitIds, ...p.annotations.map((a) => a.itemId).whereType<String>(), ...p.markup.unitIds]) {
        if (ok.contains(id)) return id;
      }
    }
    return units.isNotEmpty && ok.contains(units.first.id) ? units.first.id : null;
  }

  /// The units of board [b] as the server stores them: one per quantity, with the unit's own size, installation, answers and notes.
  /// The first unit's answers live in the board's own answers on this phone ([SignageCatalog.answersOf] reads the right place).
  List<BoardUnitItem> _unitItems(Board b) {
    final out = <BoardUnitItem>[];
    final units = b.activeUnits;
    for (var i = 0; i < units.length && out.length < 100; i++) {
      final u = units[i];
      if (!_unitKeyRule.hasMatch(u.id)) continue;
      final inst = b.installationOf(u);
      final labels = {for (final q in SignageCatalog.questionsForUnit(b, u)) q.id: q.label};
      final answers = SignageCatalog.answersOf(b, u);
      out.add(BoardUnitItem(
        key: u.id,
        unitNo: i + 1,
        width: b.widthOf(u),
        height: b.heightOf(u),
        unit: _unitCode(b.unit),
        installationType: inst != null && !SignageCatalog.isOtherInstallation(inst) && _installationRule.hasMatch(inst) ? inst : null,
        answers: [
          for (final e in answers.entries)
            if (e.key.isNotEmpty && e.key.length <= 40 && e.key != otherMediaAnswerKey && '${e.value ?? ''}'.trim().isNotEmpty)
              {'key': e.key, if (labels[e.key] != null) 'question': _cap(labels[e.key]!, 200), 'answer': _cap('${e.value}'.trim(), maxTextAnswerLength)},
        ].take(60).toList(),
        notes: _cap(u.notes, maxNoteLength),
      ));
    }
    return out;
  }

  void _copyBoards(Shop shop) {
    final catalog = ctrl.catalog;
    final before = _draftSig(ctrl.boards);
    final next = <BoardItem>[];
    final problems = <String>[];
    for (final b in shop.boards) {
      final item = ctrl.boards.where((x) => x.key == b.id).firstOrNull ?? BoardItem(key: b.id);
      final isOther = SignageCatalog.isOtherMedia(b.mediaCode);
      // The server does not know the "Other" media type: it never gets a media code of it (see [otherMediaAnswerKey]).
      final media = (b.mediaCode ?? '').isEmpty || isOther ? null : catalog.mediaByCode(b.mediaCode);
      final isNew = !ctrl.boards.any((x) => x.key == b.id);
      // A media type CHANGED on an existing board (same stable key) is sent too: the item follows the board's media code, and
      // its number ("Foam Vinyl-01") is re-issued for the new type (the board keeps its key, quantity and photos).
      final mediaChanged = media != null && !isNew && item.mediaCode != media.code;
      final otherChanged = isOther && !isNew && item.mediaCode.isNotEmpty;
      if (media != null && (isNew || item.mediaCode.isEmpty || mediaChanged)) {
        item.mediaCode = media.code;
        item.mediaType = media.shortName;
        item.name = media.name;
        item.seq = nextBoardSeq([...ctrl.boards.where((x) => x.key != item.key), ...next], media.shortName);
      } else if (isOther && (isNew || item.mediaType.isEmpty || otherChanged)) {
        final other = SignageCatalog.media(SignageCatalog.otherMedia);
        item.mediaCode = ''; // the server has no "Other" media code
        item.mediaType = other?.shortName ?? 'Other';
        item.name = other?.name ?? 'Other Media Type';
        item.seq = nextBoardSeq([...ctrl.boards.where((x) => x.key != item.key), ...next], item.mediaType);
      }
      // The server's catalog has no "Other" installation either: it stays on this phone ([_keepLocalAnswers]).
      item.installationType = SignageCatalog.isOtherInstallation(b.installationCode) ? null : b.installationCode;
      item.answers
        ..clear()
        ..addAll({for (final e in b.answers.entries) e.key: e.value is String ? _cap(e.value as String, maxTextAnswerLength) : e.value});
      if (isOther) {
        final text = (b.customMedia?.text ?? '').trim();
        item.answers[otherMediaAnswerKey] = text.isEmpty
            ? otherMediaVoiceMarker
            : (text.length > CustomSpec.maxTextLength ? text.substring(0, CustomSpec.maxTextLength) : text);
      }
      item.width = b.width;
      item.height = b.height;
      item.unit = _unitCode(b.unit);
      item.quantity = b.quantity;
      item.sided = b.doubleSided == true || b.isNlbBoxFrame ? 'DOUBLE' : 'SINGLE';
      // The boxes already stop at the server's limits; text from before that rule is cut here so one long text never refuses the save.
      item.notes = _cap(b.textNote, maxNoteLength);
      item.position = _cap(b.units.isEmpty ? '' : b.units.first.placement, maxPlacementLength);
      // One entry per unit (quantity 2 = two): each unit's OWN size, installation and answers reach the server, so a reviewer sees every unit.
      item.units = _unitItems(b);
      // The phone-only detail of the board (per-unit answers, markings ...). Over a server limit it is not sent (the stored copy
      // stays) and the person is told which board.
      final enc = encodeBoardDetails(b);
      if (boardDetailsProblem(enc) == null) {
        item.details = enc;
        item.detailsDirty = detailsSignature(enc['data']) != _acked[item.key];
      } else {
        item.detailsDirty = false;
        problems.add(b.name);
      }
      next.add(item);
    }
    // All details of one request together must stay under the server's request limit: the biggest ones wait (and are reported).
    var total = next.where((i) => i.detailsDirty).fold<int>(0, (s, i) => s + _detailsSig(i).length);
    while (total > detailsMaxRequestBytes) {
      final big = (next.where((i) => i.detailsDirty).toList()..sort((a, b) => _detailsSig(b).length.compareTo(_detailsSig(a).length))).first;
      big.detailsDirty = false;
      total -= _detailsSig(big).length;
      problems.add(shop.boards.where((x) => x.id == big.key).firstOrNull?.name ?? big.key);
    }
    _detailsProblems = problems;
    final after = _draftSig(next);
    if (before != after || next.length != ctrl.boards.length) {
      ctrl.boards
        ..clear()
        ..addAll(next);
      ctrl.markDirty();
    }
  }

  /// A photo taken on this phone is queued for the first free photo place of its board (the place named like its label first);
  /// a photo removed on the screen is deleted from the server's draft.
  Future<void> _syncPhotos(Shop shop) async {
    final d = ctrl.detail;
    if (d == null) return;
    final localIds = {for (final b in shop.boards) for (final p in b.photos) p.id};
    // Uploads still queued for a removed media type would re-attach photos to it on the server: drop them.
    final boardIds = {for (final b in shop.boards) b.id};
    for (final u in ctrl.queue.forShop(siteId)) {
      if (u.mediaKey.isNotEmpty && !boardIds.contains(u.mediaKey)) {
        ctrl.queue.cancel(u.id);
        _queuedIds.remove(u.id);
      }
    }
    for (final b in shop.boards) {
      final saved = d.mediaItems.where((m) => m.key == b.id).firstOrNull;
      for (final p in b.photos) {
        if (p.isDemo || p.path.startsWith('http') || _serverPhotoIds.contains(p.id) || _queuedIds.contains(p.id)) continue;
        if (saved == null) continue; // the server does not hold this board yet: its photos wait for the next save
        // The server only takes a photo for a board (unit) its line already holds: a unit added since waits for the next save.
        final unitKey = _unitKeyOf(b, p);
        if (unitKey != null && saved.units.isNotEmpty && !saved.units.any((u) => u.key == unitKey)) continue;
        // A locked shop under review accepts ONLY the photo that replaces a rejected one (same board, unit and angle): the server checks it too.
        // A photo taken with the targeted Retake action names the rejected photo it replaces: that link is used as-is (same board only),
        // never guessed from the angle. Without it, a locked shop still falls back to the scoped match below.
        final named = p.replacesId == null ? null : d.photos.where((x) => (x.id == p.replacesId || x.clientId == p.replacesId) && x.mediaKey == b.id && !x.isDraft && x.supersededBy == null).firstOrNull;
        final old = named ?? (ctrl.inCorrection ? _correctionTargetFor(d, b, p, unitKey) : null);
        if (ctrl.inCorrection && old == null) continue;
        if (ctrl.inCorrection && named != null && !d.correctionPhotoIds.contains(named.id)) continue;
        final slot = _freeSlot(saved, p.label);
        if (slot == null && old == null) continue;
        _queuedIds.add(p.id);
        if (old != null) {
          ctrl.queue.add(UploadItem.replacement(
            old,
            id: p.id,
            siteId: siteId,
            path: p.path,
            capturedAt: p.capturedAt,
            lat: p.geo?.latitude,
            lng: p.geo?.longitude,
            accuracy: p.geo?.accuracyM,
            width: p.width,
            height: p.height,
          ));
          continue;
        }
        ctrl.queue.add(UploadItem(
          id: p.id,
          siteId: siteId,
          path: p.path,
          category: slot!.category,
          mediaKey: b.id,
          unitKey: unitKey,
          caption: p.label,
          capturedAt: p.capturedAt,
          lat: p.geo?.latitude,
          lng: p.geo?.longitude,
          accuracy: p.geo?.accuracyM,
          width: p.width,
          height: p.height,
        ));
      }
    }
    // A draft photo the person marked for another unit than the server holds moves to that unit (an older photo has no unit = the first).
    for (final b in shop.boards) {
      final first = _unitKeyOf(b, null);
      for (final ph in d.photos) {
        if (ph.mediaKey != b.id || !ph.isDraft || ph.removedAt != null || ph.supersededBy != null || isRenderCategory(ph.category)) continue;
        final p = b.photos.where((x) => x.id == ph.id || (ph.clientId != null && x.id == ph.clientId)).firstOrNull;
        if (p == null) continue;
        final want = _unitKeyOf(b, p);
        if (want != null && want != (ph.unitKey ?? first) && !_unitRetagged.contains('${ph.id}>$want')) {
          _unitRetagged.add('${ph.id}>$want'); // once per photo and unit: a failure is not retried in a loop
          await ctrl.setPhotoUnit(ph, want);
        }
      }
    }
    for (final ph in d.photos) {
      if (ph.isDraft && ph.removedAt == null && ph.mediaKey.isNotEmpty && !localIds.contains(ph.id) && !localIds.contains(ph.clientId) && boardIds.contains(ph.mediaKey)) {
        // Photos of a removed media type are dropped by the draft save itself (atomically, shared files kept).
        await ctrl.deletePhoto(ph);
      }
    }
  }

  /* ------------------------------------------------------------------ marked copies */

  var _markedBusy = false;
  var _markedAgain = false;
  var _markedAgainFromEdit = false;

  /// Photos seen WITH marks in this visit: only for these may "no marks any more" remove the stored marked copy.
  final Set<String> _markedSeen = {};

  /// Marked photos whose marked copy could not be drawn in the last run (the picture could not be read, e.g. an expired link).
  final Set<String> _renderFailed = {};

  /// Marked copies are sent in the background and never hold a draft save: one run at a time, a change that comes meanwhile runs after.
  /// [fromEdit]: the run follows an edit of the person (a save), not just a fresh read of the shop.
  void _syncMarkedSoon({bool fromEdit = false}) {
    if (_disposed || ctrl.marked == null || !(ctrl.canEdit || ctrl.inCorrection)) return;
    if (_markedBusy) {
      _markedAgain = true;
      _markedAgainFromEdit = _markedAgainFromEdit || fromEdit;
      return;
    }
    _markedBusy = true;
    unawaited(syncMarkedCopies(fromEdit: fromEdit).whenComplete(() {
      _markedBusy = false;
      if (_markedAgain && !_disposed) {
        final again = _markedAgainFromEdit;
        _markedAgain = false;
        _markedAgainFromEdit = false;
        _syncMarkedSoon(fromEdit: again);
      }
    }));
  }

  /// Hands the marked copy of every photo whose marks changed to the outbox: the photo drawn with its board marks, text, arrows and
  /// freehand (the advanced markup too) at its real pixel size, sent to the server as a copy of its own next to the untouched original.
  /// A photo that is still uploading waits for its server id. Every mark removed = the marked copy is removed from the server.
  /// The screens keep showing the ORIGINAL picture with the marks drawn over it ([_photoFrom] never uses the marked copy, or the marks
  /// would be drawn twice). Never throws.
  ///
  /// A stored marked copy is removed only when the person removed the marks: the run follows their edit ([fromEdit]) and the photo was
  /// seen with marks in this visit. A shop read again that merely shows no marks (the saved detail did not come back) never deletes it.
  @visibleForTesting
  Future<void> syncMarkedCopies({bool fromEdit = false}) async {
    final out = ctrl.marked;
    final d = ctrl.detail;
    final shop = app.shop(siteId);
    if (out == null || d == null || shop == null || _disposed || !(ctrl.canEdit || ctrl.inCorrection)) return;
    try {
      final server = <String, ShopPhoto>{};
      for (final p in d.photos) {
        if (p.removedAt != null) continue;
        server[p.id] = p;
        if (p.clientId != null) server[p.clientId!] = p;
      }
      out.bind(siteId, {for (final e in server.entries) if (e.value.isDraft) e.key: e.value.id});
      out.retainOnly(siteId, {for (final b in shop.boards) for (final p in b.photos) p.id});
      final labels = MarkupLabels.forShop(shop);
      for (final b in shop.boards) {
        for (final p in b.photos) {
          if (_disposed) return;
          final sp = server[p.id];
          if (p.isDemo || (sp != null && !sp.isDraft)) continue; // a submitted photo is evidence: its marked copy cannot change
          final empty = p.annotations.isEmpty && p.markup.isEmpty;
          final ann = markedAnnotationsJson([for (final a in p.annotations) a.toJson()]);
          final sig = marksSignature(ann, empty ? const {} : p.markup.toJson(), empty: empty);
          if (!empty) _markedSeen.add(p.id);
          if (!empty && sp?.editedUrl != null) out.adopt(siteId, p.id, sig); // the server already holds a marked copy: not sent again
          if (!out.needs(siteId, p.id, sig)) continue;
          if (empty) {
            if (!fromEdit || !_markedSeen.contains(p.id)) continue;
            await out.submit(siteId: siteId, photoId: p.id, signature: sig, annotations: const [], serverId: sp?.id);
            continue;
          }
          final bytes = await renderMarked(p, labels);
          if (bytes == null) {
            _renderFailed.add(p.id); // the picture cannot be read now: the next save tries again (a submit waits for it, see [_flushMarkedCopies])
            continue;
          }
          _renderFailed.remove(p.id);
          await out.submit(siteId: siteId, photoId: p.id, signature: sig, annotations: ann, bytes: bytes, serverId: sp?.id);
        }
      }
    } catch (_) {
      // the marked copy is an extra: a failure here never disturbs the shop; the next change tries again
    }
  }

  /// The photo place a photo labelled [label] goes to: the free place whose name is exactly that label (the angle picker offers the
  /// places' own names, so a picked angle always finds its place). A label no place carries (an unsynced photo from an older build,
  /// a name typed by hand) is still never dropped: it takes the first free place. The server's own name for a place is accepted too,
  /// so a label such as "Full Shop Front View" written by an older build still finds the Front view place.
  /// The rejected server photo a new local photo [p] of board [b] replaces: same board and unit, named like its angle, not answered yet.
  ShopPhoto? _correctionTargetFor(ShopDetail d, Board b, SitePhoto p, String? unitKey) {
    final want = p.label.trim().toLowerCase();
    for (final old in d.photos) {
      if (!d.correctionPhotoIds.contains(old.id) || old.mediaKey != b.id) continue;
      if (unitKey != null && old.unitKey != null && old.unitKey != unitKey) continue;
      final names = [d.categoryLabel(old.category), photoCategoryLabel(old.category), ?d.categoryNames[old.category]].map((n) => n.toLowerCase());
      if (!names.contains(want)) continue;
      if (ctrl.draftReplacementOf(old) != null || ctrl.pendingReplacementOf(old) != null) continue;
      return old;
    }
    return null;
  }

  PhotoSlot? _freeSlot(BoardItem saved, String label) {
    final d = ctrl.detail!;
    final slots = ctrl.photoSlotsOf(saved);
    bool free(PhotoSlot s) => d.photoOf(s.category, s.mediaKey) == null && !ctrl.pending.any((u) => u.category == s.category && u.mediaKey == s.mediaKey);
    final want = label.trim().toLowerCase();
    bool named(PhotoSlot s) => [d.categoryLabel(s.category), photoCategoryLabel(s.category), ?d.categoryNames[s.category]].any((n) => n.toLowerCase() == want);
    // Several photos of ONE angle are allowed (the server keeps every photo of a board and category; only the shop's total is capped):
    // a photo labelled "Front view" always goes to the Front view place, free or not. Only a label no place carries falls back to
    // the first free place (never to an occupied other angle).
    return slots.where((s) => named(s) && free(s)).firstOrNull ?? slots.where(named).firstOrNull ?? slots.where(free).firstOrNull;
  }

  /* ------------------------------------------------------------------ submit */

  /// Queues any marked copy not queued yet and waits (up to [limit]) until the outbox holds nothing of this shop. Failed jobs are
  /// retried at once. Returns how many marked copies are still not stored (0 = all stored, safe to submit).
  Future<int> _flushMarkedCopies({Duration limit = const Duration(seconds: 90)}) async {
    final out = ctrl.marked;
    if (out == null) return 0;
    final end = DateTime.now().add(limit);
    // Photo links of the server run out after a few minutes: an expired link cannot be drawn on, so read them fresh first.
    await refreshPhotoLinks();
    var refreshedOnce = false;
    while (!_disposed) {
      await syncMarkedCopies();
      if (out.pendingCount(siteId) == 0) {
        if (_renderFailed.isEmpty) return 0;
        // A marked photo that could not be drawn must not go to the reviewers as a plain photo: one more try with fresh links, then stop.
        if (refreshedOnce) return _renderFailed.length;
        refreshedOnce = true;
        await ctrl.refresh();
        continue;
      }
      for (final j in out.forShop(siteId).where((j) => j.status == MarkedStatus.failed)) {
        out.retry(siteId, j.photoId);
      }
      if (DateTime.now().isAfter(end)) break;
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    return out.pendingCount(siteId);
  }

  @override
  Future<LiveSubmitResult> submit(String remarks) async {
    _debounce?.cancel();
    final err = await _push();
    if (err != null) return LiveSubmitResult(problems: [err]);
    // The marked copies must be on the server BEFORE the version is sent: once submitted a photo is locked (409) and a marked copy
    // still in the outbox would be dropped, so the reviewers (CS / OPS) would see the plain photo without the marks.
    final waiting = await _flushMarkedCopies();
    if (waiting > 0) {
      return LiveSubmitResult(problems: ['$waiting marked photo(s) are not on the server yet (still uploading, or the picture could not be read). Keep the app open on a good connection and press Submit again in a moment.']);
    }
    if (remarks.trim().isNotEmpty) ctrl.setNotes(remarks.trim());
    final out = await ctrl.submit();
    if (out.problems.isNotEmpty) return LiveSubmitResult(problems: out.problems);
    if (out.serverError != null) return LiveSubmitResult(problems: [out.serverError!]);
    await cache?.clear(userId, siteId);
    _hydratedFor = null;
    hydrate();
    // The submitted version's official report PDF goes to the server now. A failure never undoes the submit: it is told and retried.
    final v = out.version;
    final note = renderReport != null && v != null ? await syncReport(v) : null;
    return LiveSubmitResult(version: out.version, note: note);
  }

  @override
  (ShopDetailController, ShopPhoto)? retakeTarget(String localPhotoId) {
    final d = ctrl.detail;
    if (d == null) return null;
    // A card shows a phone-taken photo under its clientId (see _photoFrom): match either id, never by angle or position.
    final old = d.photos.where((p) => (p.id == localPhotoId || p.clientId == localPhotoId) && !p.isDraft && p.supersededBy == null && p.needsRework).firstOrNull;
    if (old == null || !(ctrl.canEdit || ctrl.canCorrectPhoto(old))) return null;
    return (ctrl, old);
  }

  /* ------------------------------------------------------------------ shop overview (shop-level, 2026-12-31) */

  @override
  bool get shopOverviewRequired => ctrl.detail?.shopOverviewRequired ?? false;

  @override
  Listenable get shopOverviewChanges => Listenable.merge([ctrl, ctrl.queue]);

  @override
  List<ShopOverviewItem> get shopOverviewItems {
    final d = ctrl.detail;
    final stored = d == null ? const <ShopPhoto>[] : d.shopOverviewPhotos.where((p) => (p.url ?? '').isNotEmpty).toList();
    final storedIds = {for (final p in stored) ...[p.id, ?p.clientId]};
    return [
      for (final p in stored) ShopOverviewItem(id: p.id, path: p.url!, removable: p.isDraft && ctrl.canEdit, capturedAt: p.capturedAt, uploadedAt: p.uploadedAt, lat: p.lat, lng: p.lng, accuracyM: p.gpsAccuracy),
      // Still in the upload queue: shown, never counted. A photo the server already lists is not shown twice.
      for (final u in ctrl.pending)
        if (u.category == shopOverviewCategory.key && u.mediaKey.isEmpty && !storedIds.contains(u.id))
          ShopOverviewItem(id: u.id, path: u.path, uploading: true, failed: u.status == UploadStatus.failed, error: u.status == UploadStatus.failed ? u.error : null, removable: true, capturedAt: u.capturedAt, lat: u.lat, lng: u.lng, accuracyM: u.accuracy),
    ];
  }

  @override
  void retryShopOverview(String id) {
    if (ctrl.pending.any((u) => u.id == id && u.category == shopOverviewCategory.key)) ctrl.queue.retry(id);
  }

  @override
  bool addShopOverview(SitePhoto photo) {
    if (!ctrl.canEdit) return false; // a locked shop (review, round lock, session not started) never takes a new overview
    // One per shop: a second capture (another media type, a double tap) is refused while one is stored or still uploading.
    if (shopOverviewItems.isNotEmpty) return false;
    // Location evidence: a fresh, accurate fix of its own (the screen asks to retry before this; this is the last guard).
    if (shopOverviewGpsProblem(photo) != null) return false;
    // Same idempotent queue as every photo: the id is the clientId, so a retry is stored once (server side too).
    ctrl.queue.add(UploadItem(
      id: photo.id,
      siteId: siteId,
      path: photo.path,
      category: shopOverviewCategory.key,
      caption: shopOverviewCategory.label,
      capturedAt: photo.capturedAt,
      lat: photo.geo?.latitude,
      lng: photo.geo?.longitude,
      accuracy: photo.geo?.accuracyM,
      width: photo.width,
      height: photo.height,
    ));
    return true;
  }

  @override
  Future<String?> removeShopOverview(String id) async {
    if (ctrl.pending.any((u) => u.id == id)) {
      ctrl.queue.cancel(id);
      return null;
    }
    final p = ctrl.detail?.shopOverviewPhotos.where((x) => x.id == id).firstOrNull;
    if (p == null) return null;
    if (!p.isDraft || !ctrl.canEdit) return 'A submitted Shop overview photo cannot be removed';
    return ctrl.deletePhoto(p);
  }

  @override
  List<CorrectionTarget> correctionOf(String unitKey) => ctrl.correctionOf(unitKey);

  @override
  List<CorrectionTarget> get correctionTargets => ctrl.inCorrection ? ctrl.detail!.correction : const [];

  @override
  CorrectionProgress correctionProgress(String unitKey) => ctrl.correctionProgress(unitKey);

  @override
  bool isCorrectionReplacement(String localPhotoId) {
    final d = ctrl.detail;
    if (d == null || !ctrl.inCorrection) return false;
    final p = d.photos.where((x) => x.id == localPhotoId || x.clientId == localPhotoId).firstOrNull;
    return p != null && p.isDraft && p.removedAt == null && p.replaces != null && d.correctionPhotoIds.contains(p.replaces);
  }

  @override
  Future<String?> saveCorrectionMeasurement(String unitKey, {double? width, double? height, String? unit}) async {
    final err = await ctrl.saveCorrectionMeasurement(unitKey, width: width, height: height, unit: unit);
    if (err == null) {
      _hydratedFor = null;
      hydrate();
    }
    return err;
  }

  @override
  Future<LiveSubmitResult> submitCorrection({String? unitKey}) async {
    final waiting = await _flushMarkedCopies();
    if (waiting > 0) {
      return LiveSubmitResult(problems: ['$waiting marked photo(s) are not on the server yet. Keep the app open on a good connection and try again in a moment.']);
    }
    final err = await ctrl.submitCorrection(unitKey: unitKey);
    if (err != null) return LiveSubmitResult(problems: [err]);
    await cache?.clear(userId, siteId);
    _hydratedFor = null;
    hydrate();
    return const LiveSubmitResult();
  }

  var _reportRun = false;

  /// Generates the final report PDF of submitted version [version] and stores it on the server (once: the server keeps one per version and
  /// a repeat returns the stored one, so a retry, a double tap or a lost answer never makes a second record). Returns null when the server
  /// holds the report, else the sentence to show; the marker stays so the next visit of the shop sends it again.
  Future<String?> syncReport(int version) async {
    final render = renderReport;
    if (render == null) return null;
    if (_reportRun) return 'The report PDF is already being sent.';
    _reportRun = true;
    final marks = reportMarks ?? const PrefsReportMarks();
    await marks.set(siteId, version);
    try {
      reportStage = 'Checking report…';
      notifyListeners();
      if (!await ctrl.hasReport(version)) {
        reportStage = 'Generating PDF…';
        notifyListeners();
        final bytes = await render(siteId);
        if (bytes.length < 64 || String.fromCharCodes(bytes.sublist(0, 5)) != '%PDF-') throw StateError('The PDF came out invalid.');
        reportStage = 'Uploading PDF…';
        notifyListeners();
        await ctrl.uploadReport(version, bytes);
      }
      await marks.clear(siteId);
      return null;
    } catch (e) {
      return 'Submitted. The report PDF could not be sent to the office yet (${e is StateError ? e.message : e}). It will be sent again when you open this shop.';
    } finally {
      _reportRun = false;
      reportStage = null;
      if (!_disposed) notifyListeners();
    }
  }

  /// A submit whose report did not reach the server (no network, app closed): sent now, once the shop is loaded and unchanged since
  /// that submit (its data is the submitted version). Returns the sentence to show, or null (nothing pending, or done).
  Future<String?> retryPendingReport() async {
    if (renderReport == null || ctrl.detail == null) return null;
    final v = await (reportMarks ?? const PrefsReportMarks()).get(siteId);
    if (v == null) return null;
    final d = ctrl.detail!;
    if (d.version != v || ctrl.canEdit || ctrl.dirty || hasPending) return null; // newer data than the submitted version: never sent as its report
    return syncReport(v);
  }

  /// Signed photo links last only minutes: read the shop again when they may have run out (the fresh read is shown by the listener).
  /// Skipped while an edit waits to be saved (a read now must not put the server's older copy over it; the save re-reads anyway).
  @override
  Future<void> refreshPhotoLinks() async {
    if (_disposed || _localPending) return;
    if (ctrl.urlsStale) await ctrl.refresh();
  }

  /// Reads the shop from the server again and shows it.
  Future<void> reload() async {
    await ctrl.refresh();
    _hydratedFor = null;
    hydrate();
  }

  @override
  void dispose() {
    _disposed = true;
    _debounce?.cancel();
    ctrl.removeListener(_onCtrl);
    app.detachLiveShop(siteId, projectId: projectId, taskId: taskId, link: this);
    super.dispose();
  }
}
