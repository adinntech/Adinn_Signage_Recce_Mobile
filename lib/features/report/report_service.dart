import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../../core/branding/adinn_brand.dart';
import '../../core/utils/formatters.dart';
import '../../core/utils/gst.dart';
import '../../data/models/models.dart';
import '../../data/storage/media_storage.dart';
import '../../state/app_controller.dart';
import '../photos/site_photo_view.dart' show readPhotoBytes;
import '../survey/photo_render.dart';
import '../survey/site_markup_painter.dart';
import '../model3d/signage_spec.dart';
import '../model3d/technical_drawing.dart';
import 'model_image_renderer.dart';
import 'report_data.dart';
import 'report_pdf.dart';
import 'shop_level_issues.dart';
import 'tamil_summary.dart';

/// Upper bounds so a stuck stage ends the report with a clear error instead of an endless spinner.
const kReportImageTimeout = Duration(seconds: 60);
const kReportStageTimeout = Duration(seconds: 90);
const kReportBuildTimeout = Duration(minutes: 3);

int _reportOps = 0;

/// Diagnostics of the report pipeline (no customer data, no URLs, no tokens).
void _reportLog(int op, String msg) => debugPrint('[report#$op] $msg');

/// Long side of pictures placed in the PDF (pixels).
const kReportImageMaxSide = 1400;

/// JPEG quality of PDF pictures.
const kReportJpegQuality = 75;

/// Resolves the pictures of a report. Injectable so tests never decode
/// real files or use platform image codecs.
abstract class ReportImageLoader {
  /// A site photo, optionally with annotations + advanced markup.
  Future<ReportImage?> photo(
    SitePhoto photo, {
    required bool annotated,
    MarkupLabels? labels,
  });

  /// An image file on the device (previews, comparisons, drawings).
  Future<ReportImage?> file(String path);
}

/// A loader that remembers what it downloaded for the report being built ([ReportService] clears it before and after each report).
abstract interface class ReportImageCache {
  void clearCache();
}

/// Default loader: renders with the engine (fast, downscaled decode) and
/// JPEG-compresses in a background isolate.
///
/// A photo with markings is asked for twice in a row (original, then annotated) and a server photo is a download: the bytes of the
/// LAST link are kept so it is fetched once. Only one entry (never the whole shop) so memory stays small; [clearCache] drops it.
class DeviceReportImageLoader implements ReportImageLoader, ReportImageCache {
  DeviceReportImageLoader({this.maxSide = kReportImageMaxSide, Future<Uint8List?> Function(String path)? fetch})
    : _fetch = fetch ?? readPhotoBytes;

  final int maxSide;
  final Future<Uint8List?> Function(String path) _fetch;
  String? _cachedPath;
  Future<Uint8List?>? _cachedBytes;

  @override
  void clearCache() {
    _cachedPath = null;
    _cachedBytes = null;
  }

  Future<Uint8List?> _bytes(String path) {
    if (!path.startsWith('http')) return _fetch(path);
    if (_cachedPath == path && _cachedBytes != null) return _cachedBytes!;
    _cachedPath = path;
    final f = _fetch(path);
    _cachedBytes = f;
    // A failed download is not remembered: the next ask tries again.
    unawaited(f.then((b) {
      if (b == null && identical(_cachedBytes, f)) clearCache();
    }));
    return f;
  }

  Future<ReportImage?> _compress(ui.Image? image) async {
    if (image == null) return null;
    try {
      final jpeg = await jpegOf(image, quality: kReportJpegQuality);
      if (jpeg == null) return null;
      return ReportImage(jpeg, image.width, image.height);
    } catch (_) {
      return null;
    } finally {
      image.dispose();
    }
  }

  @override
  Future<ReportImage?> photo(
    SitePhoto photo, {
    required bool annotated,
    MarkupLabels? labels,
  }) async {
    try {
      final image = await renderPhotoComposite(
        photo,
        maxSide: maxSide,
        annotations: annotated,
        markup: annotated ? photo.markup : null,
        labels: labels,
        readBytes: _bytes,
      );
      // awaited so a failure is handled here, not lost as a stray Future
      return await _compress(image);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<ReportImage?> file(String path) async {
    if (path.isEmpty || path.startsWith(SitePhoto.demoPrefix)) return null;
    return _compress(await decodeImageFile(path, maxSide: maxSide, readBytes: _bytes));
  }
}

const kRecceIncompleteMessage =
    'Complete all required recce details to download the report.';

const kGroupIncompleteMessage =
    'Complete every board of this media type to download its report.';

/// The shop data a report is built from (submitted snapshot while under
/// review / approved, else the live draft) – validation uses the SAME data.
Shop reportSource(Shop live) =>
    reportUsesSnapshot(live) ? live.latestSubmission!.shopSnapshot : live;

/// Shop-level mandatory details (same rules as Review & Submit: one shared helper, [shopLevelIssues]). [live] = the shop
/// comes from the server (see there for what that relaxes).
List<String> shopLevelBlockers(Shop s, {bool live = false}) =>
    shopLevelIssues(s, live: live);

/// Why a final Vendor Recce PDF of this scope cannot be generated (empty =
/// allowed). [groupIds] null = Combined PDF (every media group of the
/// shop); otherwise a Separate PDF of exactly those media groups – other,
/// unrelated media groups never block it.
List<String> recceReportBlockers(
  AppController c,
  Shop live, {
  Set<String>? groupIds,
}) {
  final s = reportSource(live);
  // Combined report: the complete shop recce incl. shop-level mandatory
  // details. Separate report: only the shop's identity (name) – optional
  // details such as phone / address / GPS never block a completed media
  // group (missing ones simply show as not available).
  final out = groupIds == null
      ? [...shopLevelBlockers(s, live: c.isLiveShop(live.id))]
      : [if (s.name.trim().isEmpty) 'Shop name is missing'];
  if (groupIds == null) {
    if (s.boards.isEmpty) out.add('Add at least one board');
    for (final b in s.boards) {
      for (final i in c.boardIssues(b)) {
        out.add('${b.name}: $i');
      }
    }
    return out;
  }
  if (groupIds.isEmpty) return [...out, 'Select a media type'];
  for (final id in groupIds) {
    final b = s.boards.where((e) => e.id == id).firstOrNull;
    if (b == null) {
      out.add('Unknown media group for this shop');
      continue;
    }
    for (final i in c.boardIssues(b)) {
      out.add('${b.name}: $i');
    }
  }
  return out;
}

/// Combined PDF allowed: the whole shop's Vendor Recce is complete.
bool recceComplete(AppController c, Shop s) =>
    recceReportBlockers(c, s).isEmpty;

/// Separate PDF of media group [b] allowed: every physical board of THIS
/// group is complete (plus shop-level details).
bool groupReportReady(AppController c, Shop s, Board b) =>
    recceReportBlockers(c, s, groupIds: {b.id}).isEmpty;

class _Rendered {
  const _Rendered(this.shop, this.build, this.output, this.now, this.by);

  final Shop shop;
  final ReportBuild build;
  final ReportOutput output;
  final DateTime now;
  final String by;
}

/// Generates, stores and reads measurement PDFs. Everything is local: no
/// upload, no e-mail.
class ReportService {
  ReportService({
    ReportImageLoader? images,
    ModelImageRenderer? models,
    this.writer,
    this.reader,
    DateTime Function()? clock,
    this.useIsolate = true,
    this.compress = true,
  }) : images = images ?? DeviceReportImageLoader(),
       // Device default renders offscreen; a custom (test) image loader
       // without a model renderer gets none – the PDF then reports the
       // 2D / 3D images as not generated.
       models =
           models ??
           (images == null ? const OffscreenModelImageRenderer() : null),
       clock = clock ?? DateTime.now;

  final ReportImageLoader images;

  /// Pictures of the LAST report built that could not be loaded (a site photo that was asked for and did not come): shown as
  /// "Image not available" in the PDF, so the screen tells the person how many.
  int lastMissingPhotos = 0;

  /// 2D drawing / 3D model pictures (null = not available).
  final ModelImageRenderer? models;

  /// Saves the PDF bytes and returns the file path (default: app storage).
  final Future<String> Function(Uint8List bytes)? writer;

  /// Reads a saved PDF (default: the file at the path; null if missing).
  final Future<Uint8List?> Function(String path)? reader;
  final DateTime Function() clock;

  /// Build the PDF in a background isolate (disable in widget tests).
  final bool useIsolate;
  final bool compress;

  Future<String> _write(AppController c, Uint8List bytes) async {
    if (writer != null) return writer!(bytes);
    final media = c.media ?? MediaStorage();
    final path = await media.newFilePath('reports', 'pdf');
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  Future<Map<String, ReportImage>> _loadImages(
    ReportBuild build,
    MarkupLabels labels,
    void Function(String)? onProgress,
    int op,
  ) async {
    final out = <String, ReportImage>{};
    final cache = images is ReportImageCache ? images as ReportImageCache : null;
    cache?.clearCache();
    lastMissingPhotos = 0;
    var i = 0;
    for (final ref in build.images) {
      i++;
      onProgress?.call('Preparing pictures $i of ${build.images.length}…');
      ReportImage? image;
      try {
        image = await _loadOne(build, ref, labels).timeout(kReportImageTimeout);
      } on TimeoutException {
        _reportLog(op, 'image ${ref.kind.name} $i/${build.images.length} timed out');
        image = null;
      } catch (e) {
        _reportLog(op, 'image ${ref.kind.name} $i/${build.images.length} failed: ${e.runtimeType}');
        image = null;
      }
      if (image != null) {
        out[ref.key] = image;
      } else if (ref.kind == ReportImageKind.photo || ref.kind == ReportImageKind.annotated) {
        lastMissingPhotos++;
      }
    }
    _reportLog(op, 'pictures done: ${out.length}/${build.images.length}, missing photos $lastMissingPhotos');
    cache?.clearCache();
    return out;
  }

  Future<ReportImage?> _loadOne(ReportBuild build, ReportImageRef ref, MarkupLabels labels) async {
    ReportImage? image;
    {
      {
        switch (ref.kind) {
          case ReportImageKind.photo:
          case ReportImageKind.annotated:
            final photo = build.source.boards
                .where((b) => b.id == ref.boardId)
                .expand((b) => b.photos)
                .where((p) => p.id == ref.photoId)
                .firstOrNull;
            if (photo != null) {
              image = await images.photo(
                photo,
                annotated: ref.kind == ReportImageKind.annotated,
                labels: labels,
              );
            }
          case ReportImageKind.file:
            image = await images.file(ref.path ?? '');
          case ReportImageKind.drawing2d:
          case ReportImageKind.model3d:
            final b = build.source.boards
                .where((e) => e.id == ref.boardId)
                .firstOrNull;
            final u = b?.unitById(ref.unitId);
            final r = models;
            if (b != null && u != null && r != null) {
              final spec = SignageModelSpec.of(b, u);
              image = ref.kind == ReportImageKind.model3d
                  ? await r.model(
                      spec,
                      brand: labels.brand,
                      yaw: ref.view == 'rear' ? kRearIsoYaw : kFrontIsoYaw,
                    )
                  : await r.drawing(
                      spec,
                      DrawingView.values.firstWhere(
                        (v) => v.name == ref.view,
                        orElse: () => DrawingView.front,
                      ),
                    );
            }
        }
      }
    }
    return image;
  }

  /// Tamil mode: the Site Details Summary of every group is shaped by
  /// Flutter's text engine and embedded as an image (see [TamilSummary]).
  /// A failure keeps the English summary (the report is never blocked).
  Future<void> _tamilSummaries(
    Map<String, dynamic> data,
    Map<String, ReportImage> pictures,
  ) async {
    for (final g in (data['groups'] as List? ?? const [])) {
      if (g is! Map<String, dynamic>) continue;
      final rows = <List<String>>[
        if ('${g['gst'] ?? ''}'.isNotEmpty) ['GST எண்', '${g['gst']}'],
        if (g['gstCheck'] is Map)
          ...GstCheck.fromJson(
            Map<String, dynamic>.from(g['gstCheck'] as Map),
          ).reportRows(tamil: true),
        for (final r in (g['siteAnswers'] as List? ?? const []))
          if (r is List && r.length >= 2)
            ['${r[0]}', '${r[1]}', if (r.length > 2) '${r[2]}'],
      ];
      if (rows.isEmpty) continue;
      // No silent English fallback: a render failure fails the report.
      final key = 'sum_${g['groupId']}';
      pictures[key] = await TamilSummary.render(
        title: 'தள விவரச் சுருக்கம்',
        rows: rows,
      );
      g['summaryKey'] = key;
    }
  }

  static final _logoCache = <bool, ReportImage?>{};

  /// The supplied logo of the report language as an OPAQUE PNG (flattened on
  /// white, downscaled to 900 px wide: sharp when printed, small in the PDF).
  /// Aspect ratio is kept exactly. Null when the asset cannot be read.
  static Future<ReportImage?> reportLogo({required bool tamil}) async {
    if (_logoCache.containsKey(tamil)) return _logoCache[tamil];
    ReportImage? out;
    try {
      final raw = img.decodePng(await AdinnBrand.bytes(tamil: tamil));
      if (raw != null) {
        final src = raw.width > 900 ? img.copyResize(raw, width: 900) : raw;
        final flat = img.Image(width: src.width, height: src.height)
          ..clear(img.ColorRgb8(255, 255, 255));
        img.compositeImage(flat, src);
        out = ReportImage(
          Uint8List.fromList(img.encodePng(flat)),
          flat.width,
          flat.height,
        );
      }
    } catch (_) {
      out = null;
    }
    return _logoCache[tamil] = out;
  }

  /// Builds the PDF for [shopId], saves it locally and records it with
  /// [AppController.addReport]. The stored snapshot never changes later.
  Future<RecceReport> generate(
    AppController c,
    String shopId, {
    void Function(String message)? onProgress,
    Set<String>? groupIds,
    bool requireComplete = false,
    bool tamil = false,
  }) async {
    final r = await _render(
      c,
      shopId,
      onProgress: onProgress,
      groupIds: groupIds,
      requireComplete: requireComplete,
      tamil: tamil,
    );
    onProgress?.call('Saving…');
    final path = await _write(c, r.output.bytes).timeout(
      kReportStageTimeout,
      onTimeout: () => throw StateError('The PDF could not be saved in time.'),
    );
    debugPrint('[report] stored ${r.output.bytes.length} bytes');
    final shop = r.shop;
    final report = RecceReport(
      id: newId('rp'),
      shopId: shop.id,
      projectId: shop.projectId,
      taskId: shop.taskId,
      version: shop.currentVersion,
      status: shop.status,
      isDraft: shop.status != RecceStatus.approved,
      generatedAt: r.now,
      generatedByName: r.by,
      path: path,
      sizeBytes: r.output.bytes.length,
      pageCount: r.output.pageCount,
      snapshot: {
        ...r.build.data,
        'images': [for (final i in r.build.images) i.toJson()],
      },
    );
    c.addReport(report);
    return report;
  }

  /// The same report in the other language for the preview's ENG / அ
  /// switch: nothing is stored and no report record is created.
  Future<Uint8List> renderBytes(
    AppController c,
    String shopId, {
    Set<String>? groupIds,
    bool requireComplete = false,
    required bool tamil,
  }) async => (await _render(
    c,
    shopId,
    groupIds: groupIds,
    requireComplete: requireComplete,
    tamil: tamil,
  )).output.bytes;

  Future<_Rendered> _render(
    AppController c,
    String shopId, {
    void Function(String message)? onProgress,
    Set<String>? groupIds,
    bool requireComplete = false,
    bool tamil = false,
  }) async {
    final shop = c.shop(shopId);
    if (shop == null) throw StateError('Shop not found');
    // Final Recce PDF: re-check the requested scope right before exporting,
    // on the same data the report is built from.
    if (requireComplete) {
      final visible = c.visibleShops.any((e) => e.id == shop.id);
      if (!visible) throw StateError('You cannot access this shop report.');
      final blockers = recceReportBlockers(c, shop, groupIds: groupIds);
      if (blockers.isNotEmpty) {
        throw StateError(
          groupIds == null
              ? kRecceIncompleteMessage
              : '$kGroupIncompleteMessage (${blockers.first})',
        );
      }
    }
    final op = ++_reportOps;
    final sw = Stopwatch()..start();
    Future<T> stage<T>(String name, Future<T> f, Duration limit) async {
      _reportLog(op, 'stage "$name" start (${sw.elapsedMilliseconds} ms)');
      try {
        final v = await f.timeout(limit);
        _reportLog(op, 'stage "$name" done (${sw.elapsedMilliseconds} ms)');
        return v;
      } on TimeoutException {
        _reportLog(op, 'stage "$name" TIMED OUT');
        throw StateError('The report stopped while "$name" (no answer in ${limit.inSeconds} s).');
      } catch (e) {
        _reportLog(op, 'stage "$name" failed: ${e.runtimeType}');
        rethrow;
      }
    }

    _reportLog(op, 'start: ${groupIds == null ? 'combined' : '${groupIds.length} group(s)'}, ${tamil ? 'Tamil' : 'English'}');
    final now = clock();
    final by = c.currentUser?.name ?? 'Unknown user';
    onProgress?.call('Collecting recce data…');
    final build = buildReportData(
      c,
      shop,
      now: now,
      generatedBy: by,
      groupIds: groupIds,
    );
    final project = c.project(shop.projectId);
    final labels = MarkupLabels.forShop(
      build.source,
      brand: project?.client ?? '',
    );
    final pictures = await runZoned(
      () => _loadImages(build, labels, onProgress, op),
      zoneValues: {#reportTamil: tamil},
    );
    if (tamil) await stage('Tamil summary', _tamilSummaries(build.data, pictures), kReportStageTimeout);
    onProgress?.call('Building PDF…');
    final logo = await stage('logo', reportLogo(tamil: tamil), kReportStageTimeout);
    var input = ReportInput(
      data: build.data,
      images: pictures,
      compress: compress,
      tamil: tamil,
      logo: logo,
    );
    // Tamil report, OR user-entered Tamil / non-Latin text in an English
    // report: both need the shaping pass (the built-in PDF fonts would drop
    // those characters).
    if (tamil || reportNeedsShaping(build.data)) {
      // Pass 1 lists every Tamil text block; the main isolate shapes them
      // (Flutter's text engine); pass 2 embeds them. Only these blocks are
      // images - the page text itself stays real PDF text.
      final ta = <String, ReportImage>{};
      final requests = await stage('Tamil text list', collectTamilRequests(input), kReportStageTimeout);
      for (final r in requests) {
        ta[r.key] = await stage('Tamil text', TamilSummary.renderText(r), kReportStageTimeout);
      }
      input = ReportInput(
        data: build.data,
        images: pictures,
        compress: compress,
        tamil: tamil,
        taImages: ta,
        logo: logo,
      );
    }
    final output = await stage(
      'PDF layout',
      Future.sync(() => useIsolate ? compute(buildReportPdf, input) : buildReportPdf(input)),
      kReportBuildTimeout,
    );
    if (output.bytes.isEmpty) throw StateError('The PDF came out empty.');
    _reportLog(op, 'PDF built: ${output.bytes.length} bytes, ${output.pageCount} page(s)');
    return _Rendered(shop, build, output, now, by);
  }

  /// Bytes of a saved report; null when the file is gone.
  Future<Uint8List?> read(RecceReport r) async {
    if (reader != null) return reader!(r.path);
    try {
      final f = File(r.path);
      if (!await f.exists()) return null;
      return await f.readAsBytes();
    } catch (_) {
      return null;
    }
  }
}

/// "245 KB" / "1.4 MB".
String fmtBytes(int bytes) => bytes < 1024 * 1024
    ? '${(bytes / 1024).ceil()} KB'
    : '${fmtNum(bytes / (1024 * 1024), maxDecimals: 1)} MB';
