import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_file_row.dart';
import '../../../core/widgets/common_widgets.dart';
import '../../../l10n/l10n.dart';
import '../data/live_services.dart';
import '../data/recce_controllers.dart';
import '../data/recce_models.dart';
import 'live_widgets.dart';
import 'version_compare_screen.dart';

/// "Versions" of the Review tab: V1, V2... each with who and when it was submitted, the decision of every review stage,
/// the boards, the installation answers and the photo count. The list comes from `GET /recce/shops/:siteId/versions`.
class VersionsSection extends StatelessWidget {
  const VersionsSection({super.key, required this.ctrl});

  final ShopDetailController ctrl;

  void _compare(BuildContext context) {
    final api = context.read<LiveServices>().api;
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => VersionCompareScreen(api: api, siteId: ctrl.siteId, shopTitle: ctrl.detail?.title ?? 'Shop', versions: ctrl.versionList),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final versions = ctrl.versionList;
    final submitted = (ctrl.detail?.version ?? 0) > 0;
    return SectionCard(
      title: 'Versions',
      icon: Icons.history,
      trailing: versions.length >= 2
          ? TextButton.icon(onPressed: () => _compare(context), icon: const Icon(Icons.compare_arrows, size: 18), label: const Text('Compare'))
          : null,
      child: _body(context, versions, submitted),
    );
  }

  Widget _body(BuildContext context, List<RecceVersion> versions, bool submitted) {
    if (!submitted && versions.isEmpty) return const Text('Nothing submitted yet.', style: TextStyle(color: AdinnColors.muted));
    if (ctrl.versionsLoading && versions.isEmpty) return const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
    if (ctrl.versionsError != null && versions.isEmpty) {
      return Row(children: [
        Expanded(child: Text(ctrl.versionsError!, style: const TextStyle(color: AdinnColors.red))),
        TextButton.icon(onPressed: () => ctrl.loadVersions(force: true), icon: const Icon(Icons.refresh), label: const Text('Retry')),
      ]);
    }
    if (versions.isEmpty) return const Text('Nothing submitted yet.', style: TextStyle(color: AdinnColors.muted));
    return Column(children: [for (final v in versions) VersionTile(version: v, initiallyExpanded: v.current)]);
  }
}

/// One version row: "V1 - GSB 6 x 4 ft - Rework Required"; tap to see the decisions, boards, installation and photos.
class VersionTile extends StatelessWidget {
  const VersionTile({super.key, required this.version, this.initiallyExpanded = false});

  final RecceVersion version;
  final bool initiallyExpanded;

  @override
  Widget build(BuildContext context) {
    final v = version;
    final color = statusColor(v.status);
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        key: PageStorageKey('version-${v.version}'),
        initiallyExpanded: initiallyExpanded,
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(left: 4, bottom: 10),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        leading: CircleAvatar(radius: 15, backgroundColor: color.withValues(alpha: 0.12), child: Text('V${v.version}', style: TextStyle(color: color, fontWeight: FontWeight.w800, fontSize: 11))),
        title: Text(v.rowTitle, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
        subtitle: Text(
          [
            if (v.submittedAt != null) fmtDateTime(v.submittedAt!),
            if (v.submittedBy != null) 'by ${v.submittedBy}',
            '${v.photos.length} photo${v.photos.length == 1 ? '' : 's'}',
            if (v.current) 'Latest',
          ].join('  |  '),
          style: const TextStyle(fontSize: 12),
        ),
        children: [
          const _Label('Review'),
          if (v.decisions.isEmpty)
            const Text('No review decisions yet.', style: TextStyle(color: AdinnColors.muted, fontSize: 13))
          else
            for (final d in v.orderedDecisions) StageDecisionTile(d, dense: true),
          const _Label('Boards'),
          if (v.mediaItems.isEmpty)
            const Text('No boards.', style: TextStyle(color: AdinnColors.muted, fontSize: 13))
          else
            for (final b in v.mediaItems) Text('${b.key}: ${boardSummaryText(b)}', style: const TextStyle(fontSize: 13)),
          const _Label('Installation'),
          Text(v.installationSummary, style: const TextStyle(fontSize: 13)),
          if (v.notes.isNotEmpty) ...[const _Label('Notes'), Text(v.notes, style: const TextStyle(fontSize: 13))],
          if (v.reworks.isNotEmpty) ...[
            const _Label('Rework requests'),
            for (final r in v.reworks)
              Text(
                '${r.stageLabel}: ${r.instructions.isEmpty ? 'rework requested' : r.instructions}${r.isOpen ? '' : ' (done)'}',
                style: const TextStyle(fontSize: 13),
              ),
          ],
        ],
      ),
    );
  }
}

class _Label extends StatelessWidget {
  const _Label(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 8, bottom: 2),
        child: Text(text.toUpperCase(), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w800, color: AdinnColors.muted, letterSpacing: 0.6)),
      );
}

/// "Unit versions" of the Review tab: one block per physical board with its own V1, V2... (independent of the shop version).
/// Read only: every version shows the evidence that belonged to THAT version (original + drawing photo, size, reviewer feedback).
class UnitVersionsSection extends StatefulWidget {
  const UnitVersionsSection({super.key, required this.ctrl});

  final ShopDetailController ctrl;

  @override
  State<UnitVersionsSection> createState() => _UnitVersionsSectionState();
}

class _UnitVersionsSectionState extends State<UnitVersionsSection> {
  @override
  void initState() {
    super.initState();
    if ((widget.ctrl.detail?.version ?? 0) > 0) WidgetsBinding.instance.addPostFrameCallback((_) => widget.ctrl.loadUnitHistory());
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.ctrl;
    if ((c.detail?.version ?? 0) == 0) return const SizedBox.shrink();
    final shopV = c.detail?.version ?? 0;
    return SectionCard(
      title: context.ui('Unit versions'),
      icon: Icons.layers_outlined,
      child: c.unitHistoryError != null && c.unitHistory.isEmpty
          ? Row(children: [
              Expanded(child: Text(c.unitHistoryError!, style: const TextStyle(color: AdinnColors.red))),
              TextButton.icon(onPressed: () => c.loadUnitHistory(force: true), icon: const Icon(Icons.refresh), label: Text(context.ui('Retry'))),
            ])
          : c.unitHistory.isEmpty
              ? (c.unitHistoryLoading ? const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator(strokeWidth: 2))) : Text(context.ui('No unit history yet.'), style: const TextStyle(color: AdinnColors.muted)))
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('${context.ui('Shop version')} V$shopV · ${context.ui('Each board has its own version')}', style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
                  const SizedBox(height: 6),
                  for (final u in c.unitHistory) _UnitTile(unit: u),
                ]),
    );
  }
}

class _UnitTile extends StatelessWidget {
  const _UnitTile({required this.unit});
  final UnitHistory unit;

  @override
  Widget build(BuildContext context) {
    final title = unit.boardName.isEmpty ? unit.unitId : '${unit.boardName} · ${unit.unitId}';
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        key: PageStorageKey('unit-${unit.mediaKey}-${unit.unitId}'),
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(left: 8, bottom: 8),
        expandedCrossAxisAlignment: CrossAxisAlignment.start,
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14)),
        subtitle: Text('${context.ui('Version')} V${unit.currentVersion}', key: Key('unit-ver-${unit.unitId}'), style: const TextStyle(fontSize: 12)),
        children: [for (final v in unit.versions.reversed) _UnitVersionTile(v: v, unitId: unit.unitId)],
      ),
    );
  }
}

class _UnitVersionTile extends StatelessWidget {
  const _UnitVersionTile({required this.v, required this.unitId});
  final UnitVersion v;
  final String unitId;

  @override
  Widget build(BuildContext context) {
    final head = '${context.ui('Version')} ${v.version}${v.current ? ' — ${context.ui('Current')}' : ''}${v.shopVersion == null ? '' : ' · ${context.ui('Shop version')} V${v.shopVersion}'}';
    return ExpansionTile(
      key: PageStorageKey('unit-$unitId-v${v.version}'),
      initiallyExpanded: v.current,
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(left: 8, bottom: 6),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      title: Text(head, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
      subtitle: v.submittedAt == null ? null : Text(fmtDateTime(v.submittedAt!), style: const TextStyle(fontSize: 11)),
      children: [
        if (v.measurement.isNotEmpty) Text('${context.ui('Size')}: ${v.measurement}', style: const TextStyle(fontSize: 12)),
        for (final p in v.photos)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Wrap(spacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text('${photoCategoryLabel(p.category)}${p.angleNo == null ? '' : ' #${p.angleNo}'}${p.state == 'SUPERSEDED' ? ' (${context.ui('Replaced')})' : ''}', style: const TextStyle(fontSize: 12)),
              if (p.url != null) TextButton(onPressed: () => showAppPhotoViewer(context, title: context.ui('Original Photo'), url: p.url), child: Text(context.ui('Original'))),
              if (p.editedUrl != null) TextButton(onPressed: () => showAppPhotoViewer(context, title: context.ui('Drawing Photo'), url: p.editedUrl), child: Text(context.ui('Drawing'))),
            ]),
          ),
        for (final r in v.reviews)
          Text('${r.stageLabel}: ${r.decision}${r.reviewer == null ? '' : ' · ${r.reviewer}'}${r.comment.isEmpty ? '' : ' — ${r.comment}'}', style: const TextStyle(fontSize: 12, color: AdinnColors.red)),
      ],
    );
  }
}
