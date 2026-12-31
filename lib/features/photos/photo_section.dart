import 'dart:math' as math;
import 'dart:io';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';
import '../../data/catalog/signage_catalog.dart';
import '../../data/models/models.dart';
import '../../data/storage/web_media.dart';
import '../../state/app_controller.dart';
import '../annotation/annotation_editor_screen.dart';
import '../../l10n/l10n.dart';
import '../annotation/photo_tour.dart';
import '../compare/comparison_screen.dart';
import '../location/gps_widgets.dart';
import '../review_comments/photo_comments_screen.dart';
import '../live_recce/presentation/rework_sheet.dart' show replaceFlaggedPhoto;
import '../live_recce/data/recce_models.dart' show shopOverviewCategory;
import '../../state/live_link.dart' show LiveLinkShopOverview, ShopOverviewItem, ShopOverviewGpsProblem, shopOverviewFixProblem, shopOverviewGpsProblem, shopOverviewMaxAccuracyM;
import '../shop/rework_ui.dart';
import '../survey/markup_entry.dart';
import '../survey/site_markup_controller.dart';
import 'annotation_apply.dart';
import '../../data/models/photo_requirement.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'photo_meta.dart';
import 'camera_gps.dart';
import 'photo_confirm.dart';
import 'photo_workspace_screen.dart';
import 'site_photo_view.dart';
import '../../core/widgets/adinn_app_bar.dart';

/// "Shop Overview Photo" (one per shop, shared by every media type; it belongs to the SHOP). Always shown on a live shop:
/// - none yet: Required (or optional for an older shop), what it is, the GPS note and "Capture Shop Overview";
/// - captured: thumbnail, device capture time, the photo's own GPS + accuracy, server receipt time and the upload state
///   (uploaded / pending on the phone / failed + Retry upload). Only a photo the server holds counts as evidence.
class _ShopOverviewCard extends StatelessWidget {
  const _ShopOverviewCard({required this.link, required this.editable, required this.onCapture, required this.busy});
  final LiveLinkShopOverview link;
  final bool editable;
  final bool busy;
  final VoidCallback onCapture;

  static String _time(DateTime? t) => t == null ? '—' : DateFormat('d MMM y, h:mm a').format(t.toLocal());

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: link.shopOverviewChanges,
        builder: (context, _) {
          final items = link.shopOverviewItems;
          final item = items.isEmpty ? null : items.firstWhere((i) => !i.uploading, orElse: () => items.first);
          final done = item != null && !item.uploading;
          final failed = item != null && item.failed;
          final required = link.shopOverviewRequired;
          if (item == null && !editable && !required) return const SizedBox.shrink();
          final tone = done ? AdinnColors.success : (failed || (item == null && required) ? AdinnColors.red : AdinnColors.warning);
          final chip = done
              ? 'Captured'
              : item == null
                  ? (required ? 'Required' : 'Optional')
                  : failed
                      ? 'Upload failed'
                      : 'Upload pending';
          return Container(
            key: const Key('shop_overview_card'),
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: tone.withValues(alpha: 0.05),
              border: Border.all(color: tone.withValues(alpha: 0.35)),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(children: [
                  Icon(Icons.storefront, size: 20, color: tone),
                  const SizedBox(width: 6),
                  Expanded(child: Text(context.ui('Shop Overview Photo'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15))),
                  Container(
                    key: const Key('shop_overview_status'),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(color: tone.withValues(alpha: 0.12), borderRadius: BorderRadius.circular(20)),
                    child: Text(context.ui(chip), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: tone)),
                  ),
                ]),
                const SizedBox(height: 4),
                if (item == null) ...[
                  Text(context.ui('Capture one overview photo of the entire shop. This photo will be shared across all media types of this shop.'),
                      style: const TextStyle(fontSize: 12.5, color: AdinnColors.muted)),
                  const SizedBox(height: 6),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    const Icon(Icons.location_on_outlined, size: 16, color: AdinnColors.muted),
                    const SizedBox(width: 4),
                    Expanded(child: Text(context.ui('Capture time and GPS location are required for shop overview evidence.'), style: const TextStyle(fontSize: 12, color: AdinnColors.muted))),
                  ]),
                  if (editable) ...[
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton.icon(
                        key: const Key('shop_overview_capture'),
                        onPressed: busy ? null : onCapture,
                        icon: const Icon(Icons.photo_camera_outlined),
                        label: Text(context.ui('Capture Shop Overview')),
                      ),
                    ),
                  ],
                ] else ...[
                  Text(context.ui('Shared by every media type of this shop'), style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
                  const SizedBox(height: 8),
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    _thumb(context, item),
                    const SizedBox(width: 10),
                    Expanded(
                      child: DefaultTextStyle.merge(
                        style: const TextStyle(fontSize: 12.5),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${context.ui('Captured')}: ${_time(item.capturedAt)}', key: const Key('shop_overview_captured_at')),
                          if (item.lat != null && item.lng != null)
                            Text('GPS: ${item.lat!.toStringAsFixed(5)}, ${item.lng!.toStringAsFixed(5)}', key: const Key('shop_overview_gps')),
                          if (item.accuracyM != null)
                            Text('${context.ui('Accuracy')}: ${item.accuracyM!.round()} m'),
                          if (done && item.uploadedAt != null) Text('${context.ui('Uploaded')}: ${_time(item.uploadedAt)}'),
                          const SizedBox(height: 2),
                          Text(
                            context.ui(done
                                ? 'Uploaded successfully'
                                : failed
                                    ? 'Upload failed'
                                    : 'Upload pending (saved on phone)'),
                            style: TextStyle(fontWeight: FontWeight.w700, color: tone),
                          ),
                        ]),
                      ),
                    ),
                  ]),
                  if (failed && (item.error ?? '').trim().isNotEmpty)
                    Padding(
                      key: const Key('shop_overview_error'),
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(item.error!.trim(), style: const TextStyle(fontSize: 12, color: AdinnColors.red)),
                    ),
                  if (failed && editable)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: const Key('shop_overview_retry'),
                        onPressed: () => link.retryShopOverview(item.id),
                        icon: const Icon(Icons.refresh),
                        label: Text(context.ui('Retry upload')),
                      ),
                    ),
                ],
              ],
            ),
          );
        },
      );

  Widget _thumb(BuildContext context, ShopOverviewItem i) {
    final Widget img = i.path.startsWith('http')
        ? Image.network(i.path, fit: BoxFit.cover, errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined))
        : kIsWeb
            ? const Icon(Icons.photo_outlined)
            : Image.file(File(i.path), fit: BoxFit.cover, errorBuilder: (_, _, _) => const Icon(Icons.photo_outlined));
    return SizedBox(
      key: Key('shop_overview_${i.id}'),
      width: 96,
      height: 72,
      child: Stack(fit: StackFit.expand, children: [
        InkWell(
          onTap: () => showDialog<void>(
            context: context,
            builder: (ctx) => Dialog(
              insetPadding: const EdgeInsets.all(12),
              child: Stack(children: [
                InteractiveViewer(child: img),
                Positioned(right: 4, top: 4, child: IconButton(icon: const Icon(Icons.close), onPressed: () => Navigator.pop(ctx))),
              ]),
            ),
          ),
          child: ClipRRect(borderRadius: BorderRadius.circular(8), child: img),
        ),
        // Delete (then capture again = replace): only a draft the server has not taken into a submitted version, with a confirmation.
        if (editable && i.removable)
          Positioned(
            right: 0,
            top: 0,
            child: InkWell(
              key: Key('shop_overview_remove_${i.id}'),
              onTap: () async {
                final ok = await confirmDialog(context, title: 'Delete photo?', message: 'The Shop overview photo will be removed.', confirmText: 'Delete', destructive: true);
                if (!ok) return;
                final err = await link.removeShopOverview(i.id);
                if (err != null && context.mounted) showSnack(context, err, error: true);
              },
              child: Container(
                decoration: const BoxDecoration(color: Colors.black54, shape: BoxShape.circle),
                padding: const EdgeInsets.all(3),
                child: const Icon(Icons.close, size: 14, color: Colors.white),
              ),
            ),
          ),
      ]),
    );
  }
}
/// Capture, label, annotate and delete site photos of one board.
class PhotoSection extends StatefulWidget {
  const PhotoSection({
    super.key,
    required this.shopId,
    required this.board,
    required this.editable,
    this.onBoardSizeApplied,
    this.unitId,
    this.focusPhotoId,
  });

  /// A reviewer-flagged photo (stable id): scrolled into view, highlighted, and its feedback shown once.
  final String? focusPhotoId;

  /// The physical board currently selected in the editor. New photos, the
  /// annotation editor and the tour all belong to THIS board.
  final String? unitId;

  final String shopId;
  final Board board;
  final bool editable;

  /// Called when the annotation editor pushed a measured size to the board.
  final VoidCallback? onBoardSizeApplied;

  /// Test fixture for the camera / gallery: returns the picked photo's
  /// pixels (path / size) without the camera plugin, permission prompt or
  /// file copy. Everything after the pick (angle sheet, evidence rules, tour,
  /// editor) is the real flow. Null in production.
  static Future<SitePhoto?> Function(ImageSource source)? testCapture;

  @override
  State<PhotoSection> createState() => _PhotoSectionState();
}

class _PhotoSectionState extends State<PhotoSection> {
  bool _busy = false;

  /// The photo being pointed at from a rework link (highlight only; nothing is resolved by it).
  String? _focusId;
  bool _focusShown = false;

  @override
  void initState() {
    super.initState();
    _focusId = widget.focusPhotoId;
    if (_focusId != null) WidgetsBinding.instance.addPostFrameCallback((_) => _showFocus());
  }

  /// Scrolls to the flagged photo and shows the reviewers' original feedback once. A photo that is not here shows nothing and
  /// never falls back to another one.
  Future<void> _showFocus({int attempt = 0}) async {
    final id = _focusId;
    if (id == null || _focusShown || !mounted) return;
    final photo = widget.board.photos.where((p) => p.id == id).firstOrNull;
    if (photo == null) return;
    final tile = _tileKeys[photo.id]?.currentContext;
    if (tile == null) {
      if (attempt < 8) {
        await WidgetsBinding.instance.endOfFrame;
        return _showFocus(attempt: attempt + 1);
      }
      return;
    }
    _focusShown = true;
    await Scrollable.ensureVisible(tile, alignment: 0.3, duration: const Duration(milliseconds: 300));
    if (!mounted) return;
    final flag = context.read<AppController>().reworkFlagsOf(widget.shopId).photo(photo.id);
    if (flag == null) return;
    await showReworkFeedbackSheet(
      context,
      flag,
      onOpenEditor: () => _reworkPopup(photo),
      openLabel: 'Retake Photo',
    );
    if (mounted) setState(() => _focusId = null);
  }

  /// Selected physical board (never silently the first one).
  SignageUnit? get _unit =>
      widget.board.unitById(widget.unitId) ??
      widget.board.activeUnits.firstOrNull;

  /// Photos of a multi-board group are linked to the board they were taken
  /// for (a single-board group needs no explicit link).
  List<String> get _newPhotoUnits {
    final u = _unit;
    return u != null && widget.board.activeUnits.length > 1 ? [u.id] : const [];
  }

  // Signage-marking tour of the photo just captured.
  final _tileKeys = <String, GlobalKey>{};
  PhotoTour? _tour;
  String? _tourPhotoId;
  OverlayEntry? _tourEntry;

  @override
  void dispose() {
    _tourEntry?.remove();
    super.dispose();
  }

  void _endTileTour() {
    _tourEntry?.remove();
    _tourEntry = null;
    _tourPhotoId = null;
  }

  /// Step 0: highlight the captured photo's tile; tapping it (or Open) opens
  /// the Photo Editor with the rest of the tour.
  Future<void> _startTileTour(SitePhoto photo) async {
    final b = widget.board;
    final unit = _unit;
    if (unit == null) return;
    final tour = PhotoTour.forNewPhoto(b, unit, photo);
    _endTileTour();
    _tour = tour;
    _tourPhotoId = photo.id;
    // Let the new tile build, bring it into view, then highlight it.
    await WidgetsBinding.instance.endOfFrame;
    final tile = _tileKeys[photo.id]?.currentContext;
    if (tile != null && mounted) {
      await Scrollable.ensureVisible(tile, alignment: 0.3);
      await WidgetsBinding.instance.endOfFrame;
    }
    final key = _tileKeys[photo.id];
    if (!mounted || key == null || _tourPhotoId != photo.id) return;
    _tourEntry = OverlayEntry(
      builder: (_) => TileTourOverlay(
        tour: tour,
        target: key,
        onOpen: () => _openFromTour(photo),
        onSkip: () {
          tour.skip();
          _endTileTour();
        },
      ),
    );
    Overlay.of(context).insert(_tourEntry!);
  }

  void _openFromTour(SitePhoto photo) {
    final tour = _tour;
    _endTileTour();
    tour?.advanceTo(1);
    _openWorkspace(photo, tour: tour);
  }

  /// Angles the picker offers. A shop from the server offers exactly the photo places of THIS board that are still free (so the
  /// angle picked is the angle stored and shown); a device-only shop offers the seven catalog angles, which are the same seven
  /// names (Front view ... Surroundings) a live board's places carry.
  List<String> _angleOptions({String? current}) {
    final live =
        context.read<AppController>().liveLink(widget.shopId)?.photoAngles(widget.board.id) ?? const <String>[];
    // Every angle stays offered even when it already has a photo: several photos of one angle are allowed.
    return live.isEmpty ? SignageCatalog.photoLabels : live;
  }

  bool get _isLive => context.read<AppController>().isLiveShop(widget.shopId);

  /// The shop-level overview capability of a live shop (null for a device-only shop).
  LiveLinkShopOverview? get _overview {
    final l = context.read<AppController>().liveLink(widget.shopId);
    if (l case final LiveLinkShopOverview o) return o;
    return null;
  }

  /// The angle sheet offers "Shop overview" only where it can be stored: a live shop that may be edited now.
  bool get _offersOverview => widget.editable && _overview != null;

  Future<String?> _pickLabel({String? current}) {
    final options = _angleOptions(current: current);
    // Offered FIRST, and only while the shop has no overview yet (stored, uploading or failed-but-kept): one per shop, so a second
    // media type never offers it again and a duplicate capture cannot start.
    final candidate = _offersOverview && current == null ? _overview : null;
    final overview = candidate != null && candidate.shopOverviewItems.isEmpty ? candidate : null;
    if (options.isEmpty) {
      showSnack(context, context.ui('Every angle of this board already has a photo'), error: true);
      return Future.value();
    }
    return showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      // Seven angles: scrollable so small phones never overflow.
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  ctx.ui('Which angle is this photo?'),
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 16,
                  ),
                ),
              ),
              if (overview != null) ...[
                ListTile(
                  key: const Key('angle_shop_overview'),
                  leading: Icon(shopOverviewCategory.icon, color: AdinnColors.red),
                  title: Text(ctx.ui(shopOverviewCategory.label)),
                  subtitle: Text(ctx.ui('Shop level · one per shop')),
                  trailing: overview.shopOverviewRequired
                      ? Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                          decoration: BoxDecoration(color: AdinnColors.red.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(10)),
                          child: Text(ctx.ui('Required'), style: const TextStyle(color: AdinnColors.red, fontSize: 12, fontWeight: FontWeight.w700)),
                        )
                      : null,
                  onTap: () => Navigator.pop(ctx, shopOverviewCategory.label),
                ),
                const Divider(height: 8),
              ],
              for (final l in options)
                ListTile(
                  leading: Icon(
                    l == current
                        ? Icons.radio_button_checked
                        : Icons.photo_outlined,
                    color: AdinnColors.red,
                  ),
                  title: Text(ctx.ui(l)),
                  onTap: () => Navigator.pop(ctx, l),
                ),
            ],
          ),
        ),
      ),
    );
  }

  /// Every media type asks "Which angle is this photo?" after capture; the
  /// angle is the photo's label and sets Live Preview's starting turn.
  /// Null = nothing was picked: the photo is NOT added (an angle is never
  /// guessed, which used to label a photo "Right angle" behind the user's back).
  Future<String?> _labelForNewPhoto() => _pickLabel();

  /// Rejected photos the server lets this login replace now although the shop is under review (everything else stays locked).
  Set<String> get _fixes => context.read<AppController>().correctionIdsOf(widget.shopId);
  bool get _inFix => context.read<AppController>().inCorrection(widget.shopId);

  /// A photo taken on this phone to replace a rejected one can be marked / opened; a submitted or approved photo never can.
  bool _canTouch(SitePhoto p) => widget.editable || (_inFix && (!p.path.startsWith('http') || _isFixReplacement(p)));

  /// An uploaded replacement of a rejected photo inside the server's correction scope (2026-12-08): it may be opened in the photo
  /// editor to mark it again (Original + Drawing stay one evidence item) although the shop is otherwise locked.
  bool _isFixReplacement(SitePhoto p) => !widget.editable && context.read<AppController>().isCorrectionReplacement(widget.shopId, p.id);

  /// The rejected photo itself (submitted, named by the server's correction scope) while the shop is locked: it may be replaced.
  /// A reviewer-flagged photo was tapped: "Rework Photo" with View Photo / Retake Photo. Retake goes through the SAME handler as the
  /// Chat rework sheet (`replaceFlaggedPhoto`: camera only, GPS, `replaces` = the exact server photo id). Retake is offered only when
  /// the server lets this login replace that photo now (editable rework shop, or the scoped correction while under review).
  Future<void> _reworkPopup(SitePhoto p) async {
    final c = context.read<AppController>();
    final target = c.retakeTarget(widget.shopId, p.id);
    final offline = !c.isLiveShop(widget.shopId) && widget.editable;
    final saved = target != null && (target.$1.draftReplacementOf(target.$2) != null || target.$1.pendingReplacementOf(target.$2) != null);
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 4),
            child: Text(ctx.ui('Rework Photo'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: AdinnColors.red)),
          ),
          if (p.rework != null && p.rework!.comment.trim().isNotEmpty)
            Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text(p.rework!.comment.trim(), style: const TextStyle(color: AdinnColors.red))),
          if (saved) Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text(ctx.ui('Replacement Saved'), style: const TextStyle(color: AdinnColors.success, fontWeight: FontWeight.w700))),
          ListTile(key: const Key('rework_popup_view'), leading: const Icon(Icons.visibility_outlined), title: Text(ctx.ui('View Photo')), onTap: () => Navigator.pop(ctx, 'view')),
          if (target != null || offline)
            ListTile(key: const Key('rework_popup_retake'), leading: const Icon(Icons.photo_camera_outlined, color: AdinnColors.red), title: Text(ctx.ui('Retake Photo')), onTap: () => Navigator.pop(ctx, 'retake')),
          ListTile(leading: const Icon(Icons.close), title: Text(ctx.ui('Cancel')), onTap: () => Navigator.pop(ctx)),
        ]),
      ),
    );
    if (!mounted || pick == null) return;
    if (pick == 'view') return _view(p);
    if (target != null) {
      await replaceFlaggedPhoto(context, target.$1, target.$2);
    } else if (offline) {
      await _capture(ImageSource.camera, replacing: p);
    }
  }


  Future<void> _fixSheet(SitePhoto p) async {
    final flag = context.read<AppController>().reworkFlagsOf(widget.shopId).photo(p.id);
    if (flag == null) return _view(p);
    await showReworkFeedbackSheet(context, flag, onOpenEditor: () => _capture(ImageSource.camera, replacing: p), openLabel: 'Replace photo');
  }

  /// A new photo labelled "Shop overview" goes to the SHOP (upload queue, no board, no unit, no marking tour), never into this board's
  /// photos. Returns true when it was taken care of here.
  bool _routeToOverview(String label, SitePhoto? replacing, SitePhoto photo) {
    if (replacing != null || label != shopOverviewCategory.label) return false;
    final overview = _overview;
    if (overview == null || !widget.editable) return false;
    final added = overview.addShopOverview(photo);
    if (mounted) {
      showSnack(
        context,
        context.ui(added ? 'Shop overview photo saved for this shop' : 'This shop already has a Shop overview photo'),
        error: !added,
      );
    }
    setState(() {});
    return true;
  }

  /// Asks until the overview's own fix is valid (accuracy, freshness) or the person cancels. Null = no valid location.
  Future<GeoFix?> _overviewFix(ShutterGps gps, GeoFix? fix, DateTime shutterAt) async {
    var current = fix;
    while (mounted) {
      final problem = shopOverviewFixProblem(current, shutterAt);
      if (problem == null) return current;
      final msg = switch (problem) {
        ShopOverviewGpsProblem.missing => context.ui('GPS location is not available.'),
        ShopOverviewGpsProblem.inaccurate => context.uf('GPS accuracy is {0} m. The shop overview needs {1} m or better.', [current!.accuracyM.round(), shopOverviewMaxAccuracyM.round()]),
        ShopOverviewGpsProblem.stale => context.ui('The GPS reading is too old for this photo.'),
      };
      final retry = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          icon: const Icon(Icons.location_searching, color: AdinnColors.warning, size: 32),
          title: Text(ctx.ui('Location Pending')),
          content: Text('$msg\n\n${ctx.ui('Move to an open area and retry the location.')}'),
          actions: [
            TextButton(key: const Key('overview-gps-cancel'), onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.ui('Cancel'))),
            FilledButton(key: const Key('overview-gps-retry'), onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.ui('Retry Location'))),
          ],
        ),
      );
      if (retry != true || !mounted) return null;
      gps.retry();
      final g = await gps.resolve(context, interactive: true);
      current = g == null ? null : GeoFix(latitude: g.lat, longitude: g.lng, accuracyM: g.accuracy, capturedAt: g.fixAt, isMocked: g.mocked);
    }
    return null;
  }

  Future<void> _capture(ImageSource source, {SitePhoto? replacing, String? presetLabel}) async {
    if (_busy) return;
    // Site Photos & Annotation are camera-only (2026-12-08): live photo + GPS, never a gallery picture (new photo, retake or rework).
    if (source != ImageSource.camera) return;
    final c = context.read<AppController>();
    // The target is fixed NOW: a slow camera / Retake never moves the photo to another shop or board.
    final shopId = widget.shopId;
    final boardId = widget.board.id;
    final fixture = PhotoSection.testCapture;
    if (fixture != null) {
      final base = await fixture(source);
      if (base == null || !mounted) return;
      final label = replacing?.label ?? presetLabel ?? await _labelForNewPhoto();
      if (label == null || !mounted) return;
      if (_isLive && (source != ImageSource.camera || base.geo == null)) {
        showSnack(context, context.ui('Photo not added: GPS location is not available. Turn on location, move to an open area and take it again.'), error: true);
        return;
      }
      final photo = SitePhoto(
        id: newId('ph'),
        path: base.path,
        label: label,
        capturedAt: DateTime.now(),
        width: base.width,
        height: base.height,
        geo: source == ImageSource.camera ? base.geo : null,
        unitIds: replacing?.unitIds ?? _newPhotoUnits,
        replacesId: replacing?.id,
      );
      if (replacing == null && label == shopOverviewCategory.label && _overview != null && shopOverviewGpsProblem(photo) != null) {
        showSnack(context, context.ui('Shop overview not saved: a valid GPS location is needed.'), error: true);
        return;
      }
      if (_routeToOverview(label, replacing, photo)) return;
      c.addPhoto(shopId, boardId, photo);
      await _startTileTour(photo);
      return;
    }
    final location = locationServiceOf(context);
    final media = c.media;
    if (media == null) {
      showSnack(context, context.ui('Storage not available'), error: true);
      return;
    }
    if (source == ImageSource.camera && !kIsWeb) {
      final status = await Permission.camera.request();
      if (!mounted) return;
      if (!status.isGranted) {
        showSnack(
          context,
          status.isPermanentlyDenied
              ? 'Camera blocked. Enable it in app settings.'
              : 'Camera permission is needed to capture site photos',
          error: true,
        );
        if (status.isPermanentlyDenied) await openAppSettings();
        return;
      }
    }
    setState(() => _busy = true);
    try {
      // Our own camera screen that starts on the REAR lens (the phone's camera app ignores the rear hint on many devices); it falls
      // back to the system camera (still a camera, never the gallery) when it cannot start.
      // 2026-12-15: the capture's own FRESH one-shot GPS read starts at the shutter (and again for every Retake); never a cached or
      // shop position. A live recce asks the person to fix location problems (Retry / Open settings) or the picture is dropped.
      final gps = ShutterGps(location);
      final picked = await captureConfirmedSitePhoto(context, boardName: widget.board.name, gps: gps);
      if (picked == null || !mounted) return;
      final captured = await gps.resolve(context, interactive: _isLive);
      if (!mounted) return;
      final shutterAt = gps.shutterAt ?? DateTime.now();
      final fix = captured == null ? null : GeoFix(latitude: captured.lat, longitude: captured.lng, accuracyM: captured.accuracy, capturedAt: captured.fixAt, isMocked: captured.mocked);
      final bytes = await picked.readAsBytes();
      final decoded = await decodeImageFromList(bytes);
      final ext = picked.name.toLowerCase().endsWith('.png') ? 'png' : 'jpg';
      final path = await media.newFilePath('photos', ext);
      if (kIsWeb) {
        putMem(path, bytes); // a browser has no device folder: the picture is kept in memory
      } else {
        await File(path).writeAsBytes(bytes, flush: true);
      }
      final width = decoded.width;
      final height = decoded.height;
      decoded.dispose();
      if (!mounted) return;
      final label = replacing?.label ?? presetLabel ?? await _labelForNewPhoto();
      if (label == null) {
        // No angle picked: the photo is dropped, never saved under a guessed angle.
        if (!kIsWeb) {
          try {
            await File(path).delete();
          } catch (_) {}
        }
        if (mounted) showSnack(context, context.ui('Photo not added. Pick the angle to save it.'));
        return;
      }
      var geo = fix;
      // Shop overview = location evidence: its own fresh fix within 50 m, read within a minute of the shutter. Retry location asks
      // the phone again (never a tracking point or a cached one); Cancel drops the picture (nothing half-valid is kept).
      if (replacing == null && label == shopOverviewCategory.label && _overview != null) {
        geo = await _overviewFix(gps, geo, shutterAt);
        if (geo == null || !mounted) {
          if (!kIsWeb) {
            try {
              await File(path).delete();
            } catch (_) {}
          }
          if (mounted) showSnack(context, context.ui('Shop overview not saved: a valid GPS location is needed.'), error: true);
          return;
        }
      }
      if (_isLive && geo == null) {
        // A live recce can only be submitted when EVERY photo carries its latitude and longitude: no GPS, no photo.
        if (!kIsWeb) {
          try {
            await File(path).delete();
          } catch (_) {}
        }
        if (mounted) {
          showSnack(
            context,
            context.ui(source == ImageSource.camera
                ? 'Photo not added: GPS location is not available. Turn on location, move to an open area and take it again.'
                : 'Photo not added: GPS location is not available. Turn on location, move to an open area and pick the picture again.'),
            error: true,
          );
        }
        return;
      }
      final photo = SitePhoto(
        id: newId('ph'),
        path: path,
        label: label,
        capturedAt: shutterAt,
        width: width,
        height: height,
        geo: geo,
        unitIds: replacing?.unitIds ?? _newPhotoUnits,
        replacesId: replacing?.id,
      );
      if (_routeToOverview(label, replacing, photo)) return;
      c.addPhoto(shopId, boardId, photo);
      // Verify the tag against the shop's address location on the map (a warning, the photo is kept).
      final shopAt = c.liveLink(shopId)?.shopMapLocation;
      if (geo != null && shopAt != null && mounted) {
        final away = geo.distanceTo(shopAt);
        if (away > AppController.photoDistanceWarningM) {
          showSnack(
            context,
            context.uf('Location saved, but it is {0} away from the shop address on the map. Check you are at the right shop.', [fmtDistance(away)]),
            error: true,
          );
        }
      }
      if (source == ImageSource.camera && geo == null && mounted) {
        showSnack(
          context,
          context.ui('Photo saved without GPS tag (location unavailable)'),
        );
      }
      // Straight into the photo preview section (editor / live / AR), with
      // the signage-marking tour. Skip eligibility comes from the SAVED
      // evidence of this physical board, not from a "seen" flag.
      if (mounted) await _startTileTour(photo);
    } catch (e) {
      if (mounted)
        showSnack(
          context,
          context.uf('Could not save photo: {0}', [e]),
          error: true,
        );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Photo preview section: Photo Editor / Live Preview / Camera AR tabs.
  Future<void> _openWorkspace(
    SitePhoto photo, {
    int tab = 0,
    PhotoTour? tour,
  }) async {
    final b = widget.board;
    final before = (b.width, b.height, b.unit);
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PhotoWorkspaceScreen(
          shopId: widget.shopId,
          boardId: b.id,
          photoId: photo.id,
          initialUnitId: _unit?.id,
          initialTab: tab,
          tour: tour,
        ),
      ),
    );
    if (before != (b.width, b.height, b.unit)) {
      widget.onBoardSizeApplied?.call();
    }
  }

  /// Classic full-screen annotation editor.
  Future<void> _annotate(SitePhoto photo) async {
    final b = widget.board;
    final c0 = context.read<AppController>();
    final result = await Navigator.of(context).push<AnnotationEditorResult>(
      MaterialPageRoute(
        builder: (ctx) => AnnotationEditorScreen(
          photo: photo,
          boardName: b.name,
          defaultUnit: b.unit,
          units: unitOptionsFor(b),
          extraTools: siteMarkupTools(
            ctx,
            shopId: widget.shopId,
            boardId: b.id,
            photoId: photo.id,
          ),
          underlay: LiveMarkupUnderlay(
            controller: c0,
            shopId: widget.shopId,
            photo: photo,
          ),
        ),
      ),
    );
    if (result == null || !mounted) return;
    final c = context.read<AppController>();
    if (applyAnnotationResult(c, widget.shopId, b, photo.id, result)) {
      widget.onBoardSizeApplied?.call();
    }
    if (mounted) showSnack(context, context.ui('Annotations saved'));
  }

  void _view(SitePhoto photo) {
    final shopGeo = context.read<AppController>().shop(widget.shopId)?.geo;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => PhotoViewerScreen(photo: photo, shopGeo: shopGeo),
      ),
    );
  }

  Future<void> _menu(SitePhoto photo) async {
    final action = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.zoom_in),
                title: Text(context.ui('View full screen')),
                onTap: () => Navigator.pop(ctx, 'view'),
              ),
              ListTile(
                leading: const Icon(Icons.layers_outlined),
                title: Text(context.ui('Live Preview (3D on photo)')),
                onTap: () => Navigator.pop(ctx, 'live'),
              ),
              ListTile(
                leading: const Icon(Icons.view_in_ar),
                title: Text(context.ui('Camera AR')),
                onTap: () => Navigator.pop(ctx, 'ar'),
              ),
              ListTile(
                key: const Key('photo_menu_compare'),
                leading: const Icon(Icons.compare),
                title: Text(context.ui('Before / Proposed comparison')),
                onTap: () => Navigator.pop(ctx, 'compare'),
              ),
              if (context
                  .read<AppController>()
                  .reviewComments(widget.shopId, photoId: photo.id)
                  .isNotEmpty)
                ListTile(
                  key: const Key('photo_menu_comments'),
                  leading: const Icon(Icons.mode_comment_outlined),
                  title: Text(context.ui('Reviewer comments on this photo')),
                  onTap: () => Navigator.pop(ctx, 'comments'),
                ),
              ListTile(
                key: const Key('photo_menu_markup'),
                leading: const Icon(Icons.crop_rotate),
                title: Text(
                  widget.editable
                      ? 'Site markup (perspective, markers, electrical, '
                            'obstructions)'
                      : 'View site markup',
                ),
                onTap: () => Navigator.pop(ctx, 'markup'),
              ),
              if (widget.editable) ...[
                ListTile(
                  leading: const Icon(Icons.draw_outlined),
                  title: Text(context.ui('Annotate / mark board')),
                  onTap: () => Navigator.pop(ctx, 'annotate'),
                ),
                // A photo of a server shop sits in its photo place: its angle cannot be renamed here.
                if (!_isLive)
                  ListTile(
                    leading: const Icon(Icons.label_outline),
                    title: Text(context.ui('Change angle label')),
                    onTap: () => Navigator.pop(ctx, 'label'),
                  ),
                ListTile(
                  leading: const Icon(
                    Icons.delete_outline,
                    color: AdinnColors.red,
                  ),
                  title: Text(context.ui('Delete photo')),
                  onTap: () => Navigator.pop(ctx, 'delete'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (!mounted || action == null) return;
    final c = context.read<AppController>();
    switch (action) {
      case 'view':
        _view(photo);
      case 'live':
        await _openWorkspace(photo, tab: 1);
      case 'ar':
        await _openWorkspace(photo, tab: 2);
      case 'annotate':
        await _annotate(photo);
      case 'compare':
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => ComparisonScreen(
              shopId: widget.shopId,
              boardId: widget.board.id,
              photoId: photo.id,
            ),
          ),
        );
      case 'comments':
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => PhotoCommentsScreen(
              shopId: widget.shopId,
              boardId: widget.board.id,
              photoId: photo.id,
            ),
          ),
        );
      case 'markup':
        await openSiteMarkup(
          context,
          shopId: widget.shopId,
          boardId: widget.board.id,
          photoId: photo.id,
          tool: SiteMarkupTool.select,
        );
      case 'label':
        final l = await _pickLabel(current: photo.label);
        if (l != null) {
          photo.label = l;
          c.touchBoard(widget.shopId, widget.board);
        }
      case 'delete':
        final ok = await confirmDialog(
          context,
          title: 'Delete photo?',
          message: 'The photo and its markings will be removed.',
          confirmText: 'Delete',
          destructive: true,
        );
        if (ok) await c.removePhoto(widget.shopId, widget.board.id, photo.id);
    }
  }

  /// The photos shown for the selected physical board. A group of several boards shows each board its OWN photos (tagged with its id);
  /// a photo with no board tag (taken while the group was one board, or before tagging) belongs to the FIRST board, plus any board it is
  /// explicitly marked for (shared photos keep working); it is never inherited by a board added later.
  List<SitePhoto> get _shownPhotos {
    final all = widget.board.photos;
    final u = _unit;
    final active = widget.board.activeUnits;
    if (u == null || active.length <= 1) return all;
    final first = active.first.id == u.id;
    return [
      for (final p in all)
        if (p.unitIds.contains(u.id) || (p.unitIds.isEmpty && (first || p.annotations.any((a) => a.itemId == u.id) || p.markup.unitIds.contains(u.id)))) p,
    ];
  }

  /// "Photos 2 / 2 minimum  |  Marked photo: yes": the selected board's own evidence status (green = done, orange = missing).
  Widget _evidenceStatus() {
    final u = _unit;
    if (u == null) return const SizedBox.shrink();
    final r = widget.board.photoRequirementOf(u);
    final photosOk = !r.needsPhotos;
    final markedOk = !r.needsMarkings;
    Widget chip(String text, bool ok, Key key) => Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: (ok ? AdinnColors.success : AdinnColors.warning).withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(ok ? Icons.check_circle : Icons.error_outline, size: 14, color: ok ? AdinnColors.success : AdinnColors.warning),
          const SizedBox(width: 4),
          Text(text, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: ok ? AdinnColors.success : AdinnColors.warning)),
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Wrap(
        spacing: 8,
        runSpacing: 4,
        children: [
          chip(context.uf('Photos {0} / {1} minimum', [r.photoCount, PhotoRequirement.minPhotos]), photosOk, const Key('evidence_photos_chip')),
          chip(context.ui(markedOk ? 'Marked photo: done' : 'Marked photo needed'), markedOk, const Key('evidence_marked_chip')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final photos = _shownPhotos;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.editable) ...[
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  key: const Key('capture_camera'),
                  onPressed: _busy ? null : () => _capture(ImageSource.camera),
                  icon: const Icon(Icons.photo_camera_outlined),
                  label: Text(context.ui('Camera')),
                ),
              ),
              // No Gallery (2026-12-08): site photos are camera-only, also outside a rework.
            ],
          ),
          if (_busy) const LinearProgressIndicator(),
          const SizedBox(height: 4),
        ],
        if (widget.board.activeUnits.isNotEmpty) _evidenceStatus(),
        if (_overview case final o?) _ShopOverviewCard(link: o, editable: widget.editable, busy: _busy, onCapture: () => _capture(ImageSource.camera, presetLabel: shopOverviewCategory.label)),
        if (photos.isEmpty)
          Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              context.ui(
                'No photos yet. Capture front view, left angle, right angle, back view, close-up, long shot and surroundings.',
              ),
              style: TextStyle(color: AdinnColors.muted),
            ),
          ),
        if (photos.isNotEmpty)
          LayoutBuilder(
            builder: (context, box) {
              final cols = box.maxWidth > 520 ? 3 : 2;
              const gap = 10.0;
              final cellW = (box.maxWidth - gap * (cols - 1)) / cols;
              // A rejected photo the server lets us replace gets a Replace Photo button under it: a little more room.
              final ratio = photos.any((p) => p.rework != null || _isFixReplacement(p)) ? 0.66 : 0.78;
              // A photo with drawings shows its Original Photo and its Drawing Photo side by side, so its tile is two cells wide.
              return Wrap(
                spacing: gap,
                runSpacing: gap,
                children: [
                  for (final p in photos)
                    SizedBox(
                      width: p.hasDrawing ? math.min(box.maxWidth, cellW * 2 + gap) : cellW,
                      height: cellW / ratio,
                      child: _photoTile(p),
                    ),
                ],
              );
            },
          ),
        if (photos.isNotEmpty && widget.editable)
          Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              context.ui(
                'Tap a photo to annotate it, preview the 3D signage on it (Live Preview) or open Camera AR.',
              ),
              style: TextStyle(fontSize: 12, color: AdinnColors.muted),
            ),
          ),
      ],
    );
  }

  /// One photo of the section: its name (angle + stable number), the Original Photo, next to it the Drawing Photo when it has drawings.
  Widget _photoTile(SitePhoto p) {
                  return KeyedSubtree(
                    key: _tileKeys.putIfAbsent(p.id, GlobalKey.new),
                    child: InkWell(
                      key: Key('photo_tile_${p.id}'),
                      borderRadius: BorderRadius.circular(10),
                      onTap: () => p.rework != null && p.path.startsWith('http')
                          ? _reworkPopup(p)
                          : !widget.editable
                          ? (_canTouch(p) ? _openWorkspace(p) : (_inFix && _fixes.contains(p.id) ? _fixSheet(p) : _view(p)))
                          : _tourPhotoId == p.id
                          ? _openFromTour(p)
                          : _openWorkspace(p),
                      onLongPress: () => _menu(p),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Stack(
                              fit: StackFit.expand,
                              children: [
                                _thumbs(p),
                                if (p.rework != null) ...[
                                  Positioned.fill(
                                    child: IgnorePointer(
                                      child: DecoratedBox(
                                        decoration: BoxDecoration(
                                          borderRadius: BorderRadius.circular(10),
                                          border: Border.all(
                                            color: AdinnColors.red,
                                            width: _focusId == p.id ? 4 : 2,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  Positioned(
                                    top: 4,
                                    right: 4,
                                    child: Container(
                                      key: Key('photo_rework_flag_${p.id}'),
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 6,
                                        vertical: 2,
                                      ),
                                      decoration: BoxDecoration(
                                        color: AdinnColors.red,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(
                                            Icons.flag,
                                            size: 13,
                                            color: Colors.white,
                                          ),
                                          const SizedBox(width: 3),
                                          Text(
                                            context.isTamil
                                                ? 'திருத்தம் தேவை'
                                                : 'Rework required',
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 10.5,
                                              fontWeight: FontWeight.w700,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ],
                              ],
                            ),
                          ),
                          const SizedBox(height: 4),
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  p.shownName(context),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              if (p.geo != null)
                                const Padding(
                                  padding: EdgeInsets.only(right: 2),
                                  child: Icon(
                                    Icons.location_on,
                                    size: 14,
                                    color: AdinnColors.success,
                                  ),
                                ),
                              if (p.unitIds.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(right: 2),
                                  child: Text(
                                    '${p.unitIds.length}u',
                                    style: const TextStyle(
                                      fontSize: 10,
                                      color: AdinnColors.info,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                              if (p.annotations.isNotEmpty)
                                Icon(
                                  Icons.draw,
                                  size: 14,
                                  color: AdinnColors.red.withValues(alpha: 0.8),
                                ),
                              InkWell(
                                onTap: () => _menu(p),
                                child: const Padding(
                                  padding: EdgeInsets.all(2),
                                  child: Icon(Icons.more_vert, size: 18),
                                ),
              ),
                            ],
                          ),
                          // Every photo shows when and where it was taken (the same words as the full-screen viewer).
                          Text(
                            context.uf('Captured {0}', [fmtDateTime(p.capturedAt)]),
                            key: Key('photo_time_${p.id}'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 10.5, color: AdinnColors.muted),
                          ),
                          Text(
                            p.geo == null ? context.ui('No GPS tag') : 'GPS ${p.geo!.coordinates}',
                            key: Key('photo_gps_${p.id}'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 10.5, color: p.geo == null ? AdinnColors.warning : AdinnColors.muted),
                          ),
                          // The replacement of a rejected photo: one visible action that opens the existing photo editor.
                          if (_isFixReplacement(p))
                            Semantics(
                              button: true,
                              label: context.ui('Edit Marking'),
                              child: TextButton.icon(
                                key: Key('photo_edit_marking_${p.id}'),
                                style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4), minimumSize: const Size(0, 30), visualDensity: VisualDensity.compact),
                                onPressed: () => _openWorkspace(p),
                                icon: const Icon(Icons.edit_outlined, size: 16),
                                label: Text(context.ui('Edit Marking'), maxLines: 1, overflow: TextOverflow.ellipsis),
                              ),
                            ),
                          if (p.rework != null &&
                              (p.rework!.comment.trim().isNotEmpty ||
                                  (p.rework!.reviewerRole ?? '').isNotEmpty))
                            Text(
                              [
                                if ((p.rework!.reviewerRole ?? '').isNotEmpty)
                                  p.rework!.reviewerRole!,
                                if (p.rework!.comment.trim().isNotEmpty)
                                  p.rework!.comment.trim(),
                              ].join(': '),
                              key: Key('photo_rework_note_${p.id}'),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                fontSize: 10.5,
                                color: AdinnColors.red,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                        ],
                      ),
                    ),
                  );
  }

  Widget _thumb(String caption, Widget image, Key key) => Column(
    key: key,
    children: [
      Expanded(child: Center(child: image)),
      Text(
        caption,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 10.5, color: AdinnColors.muted),
      ),
    ],
  );

  Widget _thumbs(SitePhoto p) {
    final original = _thumb(
      '${p.shownName(context)} — ${context.ui('Original Photo')}',
      ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: AspectRatio(aspectRatio: p.aspectRatio, child: SitePhotoImage(p, cacheWidth: 500)),
      ),
      Key('photo_original_${p.id}'),
    );
    if (!p.hasDrawing) return original;
    return Row(
      children: [
        Expanded(child: original),
        const SizedBox(width: 6),
        Expanded(
          child: _thumb(
            '${p.shownName(context)} — ${context.ui('Drawing Photo')}',
            AnnotatedPhotoView(p, cacheWidth: 500),
            Key('photo_drawing_${p.id}'),
          ),
        ),
      ],
    );
  }
}

/// Full-screen, zoomable, read-only photo with annotations.
class PhotoViewerScreen extends StatelessWidget {
  const PhotoViewerScreen({super.key, required this.photo, this.shopGeo});

  final SitePhoto photo;

  /// When given, the distance between photo and shop GPS is shown.
  final GeoFix? shopGeo;

  @override
  Widget build(BuildContext context) {
    final gpsLine = photoGpsText(photo, shopGeo: shopGeo);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AdinnAppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Text(photo.label, style: const TextStyle(color: Colors.white)),
      ),
      body: InteractiveViewer(
        maxScale: 6,
        child: Center(child: AnnotatedPhotoView(photo, borderRadius: 0)),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Text(
            '${photoCapturedText(photo)} • '
            '${photo.width}×${photo.height}px • '
            '${photo.annotations.length} marking(s)\n$gpsLine',
            textAlign: TextAlign.center,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ),
      ),
    );
  }
}
