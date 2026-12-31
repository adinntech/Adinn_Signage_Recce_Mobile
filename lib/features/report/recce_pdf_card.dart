import '../../l10n/l10n.dart';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../core/utils/formatters.dart';
import '../../core/widgets/common_widgets.dart';
import '../../core/widgets/save_pdf_flow.dart';
import '../../data/catalog/signage_catalog.dart';
import '../../data/models/models.dart';
import '../../state/app_controller.dart';
import '../board/media_tabs.dart';
import 'report_service.dart';
import 'reports_screen.dart';

/// Which boards go into a Recce PDF.
class RecceReportScope {
  const RecceReportScope.combined() : groupIds = null;
  const RecceReportScope.group(Set<String> this.groupIds);

  /// Null = combined report (all media groups).
  final Set<String>? groupIds;

  bool get combined => groupIds == null;
}

/// File name: shop + media group (or All_Media) + report date.
String recceReportFileName(Shop shop, String part, DateTime when) {
  String clean(String s) => s
      .replaceAll(RegExp(r'[^A-Za-z0-9]+'), '_')
      .replaceAll(RegExp(r'^_+|_+$'), '');
  final d =
      '${when.year}${when.month.toString().padLeft(2, '0')}'
      '${when.day.toString().padLeft(2, '0')}';
  return 'Recce_${clean(shop.name)}_${clean(part)}_$d.pdf';
}

/// The part of the file name that tells the PDFs of one shop apart:
/// `All_Media` for the combined report, else the media name(s) of the chosen
/// groups. Two groups with the same media name (e.g. two Acrylic boards) use
/// their own board names, so separate PDFs never look alike.
String recceReportPart(Shop shop, Set<String>? groupIds) {
  if (groupIds == null) return 'All_Media';
  String label(Board b) {
    final media = SignageCatalog.mediaNameLabel(b);
    final clash = shop.boards.any(
      (o) => o.id != b.id && SignageCatalog.mediaNameLabel(o) == media,
    );
    return clash && b.name.trim().isNotEmpty ? b.name : media;
  }

  return shop.boards.where((b) => groupIds.contains(b.id)).map(label).join('_');
}

/// "Recce Report" card on Shop Details: Preview / Download, enabled only
/// when the whole shop's Vendor Recce is complete.
class RecceReportCard extends StatefulWidget {
  const RecceReportCard({super.key, required this.shopId, this.service});

  final String shopId;
  final ReportService? service;

  /// Platform adapters for widget tests (null in production): the report
  /// service (storage), the PDF viewer (printing plugin) and the Download
  /// action (when null, Download saves through [FileSaver.sink]).
  static ReportService? testService;
  static Future<void> Function(Uint8List bytes, String name)? testViewer;
  static Future<void> Function(Uint8List bytes, String name)? testShare;

  @override
  State<RecceReportCard> createState() => _RecceReportCardState();
}

/// ["GSB-01: Unit 01 signage marking is missing"] – the first open item of the first board that is not complete, else empty.
List<String> _firstBoardIssue(AppController c, Shop shop) {
  for (final b in shop.boards) {
    final issues = c.boardIssues(b);
    if (issues.isNotEmpty) return ['${b.name}: ${issues.first}'];
  }
  return const [];
}

/// Reports being prepared, by shop. The operation is owned here, not by a card State: a card that is scrolled away (and
/// rebuilt later) picks the running operation up again and shows its real progress.
final Map<String, ValueNotifier<String>> _runningReports = {};

class _RecceReportCardState extends State<RecceReportCard>
    with AutomaticKeepAliveClientMixin {
  // Shop Details is a lazy ListView: scrolling the card off-screen would dispose this State and drop the running report
  // (mounted == false → result never delivered, busy flag lost). Stay alive while a report is being prepared.
  @override
  bool get wantKeepAlive => _busy || _choosing;

  late final ReportService _service =
      widget.service ?? RecceReportCard.testService ?? ReportService();
  bool get _busy => _runningReports.containsKey(widget.shopId);
  String get _progress => _runningReports[widget.shopId]?.value ?? '';
  ValueNotifier<String>? _watched;

  void _onProgress() {
    if (mounted) setState(() {});
  }

  void _watch() {
    final n = _runningReports[widget.shopId];
    if (identical(n, _watched)) return;
    _watched?.removeListener(_onProgress);
    _watched = n?..addListener(_onProgress);
  }

  @override
  void initState() {
    super.initState();
    _watch();
  }

  @override
  void dispose() {
    _watched?.removeListener(_onProgress);
    super.dispose();
  }

  bool _choosing = false;

  Future<void> _run({required bool preview}) async {
    // No duplicate popups or exports from rapid taps.
    if (_busy || _choosing) return;
    final c = context.read<AppController>();
    // Captured BEFORE any await: the result must reach the screen even when this card was scrolled away meanwhile.
    final navigator = Navigator.of(context, rootNavigator: true);
    final tamilNow = c.isTamil;
    // A live shop: signed photo links run out after minutes, so read the shop again first when they may have (a failure here
    // is not fatal: the report then reports the photos it could not load).
    try {
      await c
          .refreshLivePhotoLinks(widget.shopId)
          .timeout(const Duration(seconds: 20));
    } catch (_) {}
    if (!mounted) return;
    final shop = c.shop(widget.shopId);
    if (shop == null) return;
    // One media group (one or several boards): act directly, no scope
    // question. Several groups keep the Combined / Separate choice.
    final groups = [
      for (final b in shop.boards)
        if (SignageCatalog.media(b.mediaCode) != null) b,
    ];
    if (groups.isEmpty) return;
    final RecceReportScope? scope;
    if (groups.length == 1) {
      scope = RecceReportScope.group({groups.single.id});
    } else {
      _choosing = true;
      updateKeepAlive();
      try {
        scope = await _chooseScope(shop);
      } finally {
        _choosing = false;
        if (mounted) updateKeepAlive();
      }
    }
    if (scope == null || !mounted) return;
    final ids = scope.groupIds;
    final progress = ValueNotifier<String>('Starting…');
    _runningReports[widget.shopId] = progress;
    _watch();
    setState(() {});
    updateKeepAlive();
    final shopId = widget.shopId;
    try {
      final r = await _service.generate(
        c,
        widget.shopId,
        groupIds: ids,
        requireComplete: true,
        tamil: c.isTamil,
        onProgress: (m) => progress.value = m,
      );
      final Uint8List? bytes = await _service.read(r);
      if (bytes == null || bytes.isEmpty) {
        throw StateError('The PDF file could not be read.');
      }
      // Never hand over a report full of placeholders silently: say how many photos did not come (a Download shows it after its
      // own "saved" message, so that one is not hidden).
      final missing = _service.lastMissingPhotos;
      void warnMissing() {
        if (missing > 0) {
          showSnack(
            navigator.context,
            navigator.context.uf(
              '{0} photo(s) could not be loaded and show as "Image not available" in this PDF. Check the connection and create it again.',
              [missing],
            ),
            error: true,
          );
        }
      }

      final name = recceReportFileName(
        shop,
        recceReportPart(shop, ids),
        r.generatedAt,
      );
      if (preview && RecceReportCard.testViewer != null) {
        warnMissing();
        await RecceReportCard.testViewer!(bytes, name);
      } else if (!preview && RecceReportCard.testShare != null) {
        await RecceReportCard.testShare!(bytes, name);
        warnMissing();
      } else if (preview) {
        warnMissing();
        await navigator.push(
          MaterialPageRoute<void>(
            builder: (_) => ReportPreviewScreen(
              bytes: bytes,
              title: 'Recce report',
              fileName: name,
              initialTamil: tamilNow,
              rebuild: (ta) => _service.renderBytes(
                c,
                widget.shopId,
                groupIds: ids,
                requireComplete: true,
                tamil: ta,
              ),
            ),
          ),
        );
      } else {
        // Really store the PDF (Downloads/AdinnRecce) and show where it is;
        // a save failure is reported there with Retry.
        // ignore: use_build_context_synchronously
        await savePdfAndNotify(navigator.context, bytes, name);
        warnMissing();
      }
    } catch (e) {
      debugPrint('[report] failed for shop $shopId: $e');
      // The root navigator outlives this card: its context is the safe one after the await.
      // ignore: use_build_context_synchronously
      showSnack(
        navigator.context,
        // ignore: use_build_context_synchronously
        navigator.context.uf('Could not create the report: {0}. '
        'Tap again to retry.', [e is StateError ? e.message : e]),
        error: true,
      );
    } finally {
      _runningReports.remove(shopId);
      if (identical(_watched, progress)) {
        progress.removeListener(_onProgress);
        _watched = null;
      }
      if (mounted) {
        _watch();
        setState(() {});
        updateKeepAlive();
      }
    }
  }

  Future<RecceReportScope?> _chooseScope(Shop shop) {
    final groups = [
      for (final b in shop.boards)
        if (SignageCatalog.media(b.mediaCode) != null) b,
    ];
    final c = context.read<AppController>();
    final combinedBlockers = recceReportBlockers(c, shop);
    final combinedOk = combinedBlockers.isEmpty;
    final readyIds = {
      for (final b in groups)
        if (groupReportReady(c, shop, b)) b.id,
    };
    final allGroupsReady =
        groups.isNotEmpty && readyIds.length == groups.length;
    String? choice = combinedOk ? 'all' : readyIds.firstOrNull;
    bool allowed(String? v) =>
        v != null && (v == 'all' ? combinedOk : readyIds.contains(v));
    return showModalBottomSheet<RecceReportScope>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(context.ui('Download Recce Report'),
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                RadioGroup<String>(
                  groupValue: choice,
                  // Unavailable scopes cannot be chosen.
                  onChanged: (v) => set(() {
                    if (allowed(v)) choice = v;
                  }),
                  child: Column(
                    children: [
                      // enabled:false = it can neither be tapped nor chosen.
                      RadioListTile<String>(
                        key: const Key('scope_all'),
                        value: 'all',
                        enabled: combinedOk,
                        title: Text(
                          context.ui('Combined PDF – All Media Types'),
                        ),
                        subtitle: Text(
                          combinedOk
                              ? context.ui(
                                  'One PDF with shop details, every board, '
                                  'drawings and 3D views.',
                                )
                              : allGroupsReady
                              // Every media type is complete: say what else blocks the combined PDF.
                              ? context.uf('Disabled – {0}', [
                                  context.ui(combinedBlockers.first),
                                ])
                              : context.ui(
                                  'Disabled – every media type must be '
                                  'completed first.',
                                ),
                        ),
                      ),
                      for (final b in groups)
                        RadioListTile<String>(
                          key: Key('scope_${b.id}'),
                          value: b.id,
                          enabled: readyIds.contains(b.id),
                          title: Text(
                            context.uf('Separate PDF – {0}', [
                              SignageCatalog.mediaDisplayLabel(
                                b,
                                otherSuffix:
                                    context.isTamil ? 'பிற வகை' : 'Other',
                              ),
                            ]),
                          ),
                          subtitle: Text(
                            readyIds.contains(b.id)
                                ? context.uf(
                                    b.quantity == 1
                                        ? '{0} · {1} board · Completed'
                                        : '{0} · {1} boards · Completed',
                                    [b.name, b.quantity],
                                  )
                                : context.uf('{0} – {1}', [
                                    context.ui(mediaTabStatus(c, b, shopId: widget.shopId).label),
                                    context.ui(
                                      recceReportBlockers(
                                            c,
                                            shop,
                                            groupIds: {b.id},
                                          ).firstOrNull ??
                                          '',
                                    ),
                                  ]),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                FilledButton(
                  key: const Key('scope_go'),
                  onPressed: !allowed(choice)
                      ? null
                      : () => Navigator.pop(
                          ctx,
                          choice == 'all'
                              ? const RecceReportScope.combined()
                              : RecceReportScope.group({choice!}),
                        ),
                  child: Text(context.ui('Continue')),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final c = context.watch<AppController>();
    final shop = c.shop(widget.shopId);
    if (shop == null) return const SizedBox.shrink();
    // Enabled when the combined report OR at least one media group's
    // separate report is allowed.
    final combinedBlockers = recceReportBlockers(c, shop);
    final complete = combinedBlockers.isEmpty;
    final readyCount = shop.boards
        .where((b) => groupReportReady(c, shop, b))
        .length;
    final ready = complete || readyCount > 0;
    return Container(
      key: const Key('recce_report_card'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AdinnColors.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.picture_as_pdf_outlined, color: AdinnColors.red),
              SizedBox(width: 8),
              Text(context.ui('Recce Report'),
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            complete
                ? context.ui(
                    'Vendor recce complete. Download a combined or media-wise '
                    'report. (Does not change approval status.)',
                  )
                : ready
                ? readyCount == shop.boards.length
                      // Every media type is complete, so what blocks the combined PDF is something else: say what.
                      ? context.uf(
                          '{0} of {1} media type(s) complete – their separate '
                          'PDF is available. The combined PDF is blocked: {2}',
                          [
                            readyCount,
                            shop.boards.length,
                            combinedBlockers.take(2).map(context.ui).join('; '),
                          ],
                        )
                      : context.uf(
                          '{0} of {1} media type(s) complete – their separate PDF '
                          'is available. The combined PDF needs every media type '
                          'completed.',
                          [readyCount, shop.boards.length],
                        )
                : [
                    context.ui(kRecceIncompleteMessage),
                    ...shopLevelBlockers(
                      reportSource(shop),
                      live: c.isLiveShop(shop.id),
                    ).map(context.ui),
                    // The real reason is usually a board: show the first open item of the first unfinished board.
                    ..._firstBoardIssue(c, shop).map(context.ui),
                  ].join(' '),
            key: const Key('recce_report_reason'),
            style: TextStyle(
              fontSize: 12.5,
              height: 1.35,
              color: ready ? AdinnColors.muted : AdinnColors.warning,
            ),
          ),
          if (_busy) ...[
            const SizedBox(height: 8),
            const LinearProgressIndicator(),
            const SizedBox(height: 4),
            Text(_progress, style: const TextStyle(fontSize: 12)),
          ],
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  key: const Key('recce_pdf_preview'),
                  onPressed: ready && !_busy
                      ? () => _run(preview: true)
                      : null,
                  icon: const Icon(Icons.visibility_outlined),
                  label: Text(context.ui('Preview PDF')),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton.icon(
                  key: const Key('recce_pdf_download'),
                  onPressed: ready && !_busy
                      ? () => _run(preview: false)
                      : null,
                  icon: const Icon(Icons.download_outlined),
                  label: Text(context.ui('Download PDF')),
                ),
              ),
            ],
          ),
          if (!ready)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '${shop.boards.where((b) => c.boardIssues(b).isEmpty).length}'
                ' of ${shop.boards.length} media group(s) complete '
                '· ${fmtNum(shop.boards.fold<int>(0, (s, b) => s + b.activeUnits.length).toDouble())} board(s)',
                style: const TextStyle(fontSize: 11.5, color: AdinnColors.muted),
              ),
            ),
        ],
      ),
    );
  }
}
