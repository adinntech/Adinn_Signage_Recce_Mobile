import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../l10n/l10n.dart';
import '../data/recce_models.dart';

/// The six supporting figures under the main Outstanding tile, in grid order (2 columns x 3 rows). Outstanding is the main figure
/// and has its own full-width tile ([SuspenseMainTile]).
const suspenseTiles = <(SuspenseMetric, String, IconData, Color)>[
  (
    SuspenseMetric.estimated,
    'Estimated Amount',
    Icons.calculate_outlined,
    AdinnColors.muted,
  ),
  (
    SuspenseMetric.allocated,
    'Allocated Amount',
    Icons.assignment_outlined,
    AdinnColors.info,
  ),
  (
    SuspenseMetric.issued,
    'Issued Amount',
    Icons.payments_outlined,
    AdinnColors.info,
  ),
  (
    SuspenseMetric.settled,
    'Settled Amount',
    Icons.check_circle_outline,
    AdinnColors.success,
  ),
  (
    SuspenseMetric.pendingIssue,
    'Pending Issue',
    Icons.schedule,
    AdinnColors.warning,
  ),
  (
    SuspenseMetric.returned,
    'Returned Amount',
    Icons.keyboard_return,
    AdinnColors.purple,
  ),
];

/// Every figure of one allocation, in the order shown when its card is opened.
const _allocationLines = <(SuspenseMetric, String)>[
  (SuspenseMetric.estimated, 'Estimated'),
  (SuspenseMetric.allocated, 'Allocated'),
  (SuspenseMetric.issued, 'Issued'),
  (SuspenseMetric.settled, 'Settled'),
  (SuspenseMetric.returned, 'Returned'),
  (SuspenseMetric.pendingIssue, 'Pending Issue'),
  (SuspenseMetric.outstanding, 'Outstanding'),
];

/// Backend allocation status -> label (an unknown status is shown as sent).
String suspenseStatusLabel(String s) => switch (s) {
  'PENDING_ISSUE' => 'Pending Issue',
  'ISSUED' => 'Issued',
  'SETTLED' => 'Settled',
  'CANCELLED' => 'Cancelled',
  _ => s,
};

/// Read-only suspense section: heading, the main Outstanding figure, six supporting figures, an optional note and (collapsed)
/// area-wise allocation details. No action buttons. [totals] null = not loaded: a loading bar or the error with Retry is shown,
/// never a zero.
class SuspenseSection extends StatelessWidget {
  const SuspenseSection({
    super.key,
    required this.title,
    this.mainLabel = 'Outstanding Suspense',
    this.subtitle,
    this.totals,
    this.loading = false,
    this.error,
    this.onRetry,
    this.note,
    this.allocations = const [],
    this.submittedBills,
    this.action,
  });

  final String title;

  /// "Submitted Bills & Amount" (server value); null = the server sent none, the tile is not shown.
  final SubmittedBills? submittedBills;

  /// Optional button under the figures (project screen: "Submit Bills").
  final Widget? action;
  final String mainLabel;

  /// Shown under the main amount (e.g. "1 project(s) · 6 shop(s)").
  final String? subtitle;
  final SuspenseTotals? totals;
  final bool loading;
  final String? error;
  final VoidCallback? onRetry;
  final String? note;
  final List<SuspenseAllocation> allocations;

  @override
  Widget build(BuildContext context) {
    final t = totals;
    return Column(
      key: const ValueKey('suspense-section'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          context.ui(title),
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
        ),
        const SizedBox(height: 8),
        if (loading && t == null)
          const LinearProgressIndicator(
            key: ValueKey('suspense-loading'),
            minHeight: 3,
          ),
        if (t == null && !loading && error != null)
          Container(
            key: const ValueKey('suspense-error'),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AdinnColors.redLight,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${context.ui('Could not load the suspense.')} $error',
                    style: const TextStyle(
                      color: AdinnColors.redDark,
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (onRetry != null)
                  TextButton(
                    onPressed: onRetry,
                    child: Text(context.ui('Retry')),
                  ),
              ],
            ),
          ),
        if (t != null) ...[
          SuspenseMainTile(
            label: mainLabel,
            paise: t.outstanding,
            subtitle: subtitle,
          ),
          if (submittedBills != null) ...[
            const SizedBox(height: 10),
            SubmittedBillsTile(bills: submittedBills!),
          ],
          const SizedBox(height: 10),
          SuspenseTileGrid(totals: t),
          if (note != null) ...[
            const SizedBox(height: 6),
            Text(
              context.ui(note!),
              style: const TextStyle(fontSize: 11.5, color: AdinnColors.muted),
            ),
          ],
          if (allocations.isNotEmpty) ...[
            const SizedBox(height: 8),
            SuspenseAllocationDetails(allocations: allocations),
          ],
        ],
        if (action != null) ...[
          const SizedBox(height: 10),
          action!,
        ],
      ],
    );
  }
}

/// Full-width "Submitted Bills & Amount": bills sent to Recce Operations and not yet approved or rejected. Shown as sent by the
/// server; approval moves the amount into Settled there (this tile then drops), the phone never recomputes it.
class SubmittedBillsTile extends StatelessWidget {
  const SubmittedBillsTile({super.key, required this.bills});
  final SubmittedBills bills;

  @override
  Widget build(BuildContext context) {
    final money = formatInr(bills.paise);
    final count = bills.count;
    return Container(
      key: const ValueKey('suspense-submitted-bills'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: AdinnColors.warning.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AdinnColors.warning.withValues(alpha: 0.3)),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(12)),
            child: const Icon(Icons.receipt_long_outlined, color: AdinnColors.warning, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.ui('Submitted Bills & Amount'),
                  maxLines: 2,
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: AdinnColors.ink),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    money ?? context.ui('Not available'),
                    maxLines: 1,
                    style: TextStyle(
                      fontSize: money == null ? 15 : 20,
                      fontWeight: money == null ? FontWeight.w600 : FontWeight.w800,
                      color: money == null ? AdinnColors.muted : AdinnColors.ink,
                    ),
                  ),
                ),
                Text(
                  count == null
                      ? context.ui('Waiting for review')
                      : context.uf('{0} bill(s) waiting for review', [count]),
                  maxLines: 2,
                  style: const TextStyle(fontSize: 12, color: AdinnColors.muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The main figure: Outstanding (backend `outstanding`, shown as sent), full width and larger than the other amounts.
class SuspenseMainTile extends StatelessWidget {
  const SuspenseMainTile({
    super.key,
    required this.label,
    required this.paise,
    this.subtitle,
  });

  final String label;
  final int? paise;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    final money = formatInr(paise);
    return Container(
      key: const ValueKey('suspense-outstanding'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AdinnColors.redLight,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AdinnColors.red.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Container(
            width: 44,
            height: 44,
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Icon(
              Icons.account_balance_wallet_outlined,
              color: AdinnColors.red,
              size: 24,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  context.ui(label),
                  maxLines: 2,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: AdinnColors.redDark,
                  ),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    money ?? context.ui('Not available'),
                    maxLines: 1,
                    style: money == null
                        ? const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: AdinnColors.muted,
                          )
                        : const TextStyle(
                            fontSize: 26,
                            fontWeight: FontWeight.w800,
                            color: AdinnColors.ink,
                            height: 1.2,
                          ),
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    maxLines: 2,
                    style: const TextStyle(
                      fontSize: 12,
                      color: AdinnColors.muted,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The six supporting tiles. Height is fixed and grows with the phone's text size, like the dashboard tiles.
class SuspenseTileGrid extends StatelessWidget {
  const SuspenseTileGrid({super.key, required this.totals});
  final SuspenseTotals totals;

  @override
  Widget build(BuildContext context) {
    final scale = (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(
      1.0,
      1.6,
    );
    return GridView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.zero,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 2,
        mainAxisSpacing: 10,
        crossAxisSpacing: 10,
        mainAxisExtent: 72 * scale,
      ),
      children: [
        for (final (m, label, icon, color) in suspenseTiles)
          SuspenseTile(
            metric: m,
            label: label,
            icon: icon,
            color: color,
            paise: totals.of(m),
          ),
      ],
    );
  }
}

class SuspenseTile extends StatelessWidget {
  const SuspenseTile({
    super.key,
    required this.metric,
    required this.label,
    required this.icon,
    required this.color,
    required this.paise,
  });

  final SuspenseMetric metric;
  final String label;
  final IconData icon;
  final Color color;
  final int? paise;

  @override
  Widget build(BuildContext context) {
    final money = formatInr(paise);
    return Container(
      key: ValueKey('suspense-${metric.name}'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AdinnColors.line),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: color.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: color, size: 19),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    context.ui(label),
                    maxLines: 1,
                    style: const TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: AdinnColors.muted,
                    ),
                  ),
                ),
                FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Text(
                    money ?? context.ui('Not available'),
                    maxLines: 1,
                    style: money == null
                        ? const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                            color: AdinnColors.muted,
                          )
                        : const TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.w700,
                            color: AdinnColors.ink,
                            height: 1.2,
                          ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// "Area-wise Allocation Details": collapsed by default; one card per allocation (area / leg), each collapsed too, showing its
/// name, shops, status and outstanding; opened, every figure and the dates. Shows only what the server sent (no internal ids).
class SuspenseAllocationDetails extends StatelessWidget {
  const SuspenseAllocationDetails({super.key, required this.allocations});
  final List<SuspenseAllocation> allocations;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          key: const ValueKey('suspense-allocations'),
          initiallyExpanded: false,
          title: Text(
            context.ui('Area-wise Allocation Details'),
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
          ),
          childrenPadding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
          children: [
            for (var i = 0; i < allocations.length; i++) ...[
              if (i > 0) const SizedBox(height: 8),
              _AllocationCard(a: allocations[i], index: i),
            ],
          ],
        ),
      ),
    );
  }
}

class _AllocationCard extends StatelessWidget {
  const _AllocationCard({required this.a, required this.index});
  final SuspenseAllocation a;
  final int index;

  @override
  Widget build(BuildContext context) {
    String amount(int? p) => formatInr(p) ?? context.ui('Not available');
    final head =
        '${context.uf('{0} shop(s)', [a.shops ?? '—'])} | ${context.ui(suspenseStatusLabel(a.status))}';
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: AdinnColors.line),
      ),
      child: ExpansionTile(
        key: ValueKey('suspense-allocation-$index'),
        initiallyExpanded: false,
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: 12),
        childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        title: Text(
          a.legName ?? '—',
          style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
        ),
        subtitle: Text(
          '$head\n${context.ui('Outstanding')}: ${amount(a.amounts.outstanding)}',
          style: const TextStyle(fontSize: 12, color: AdinnColors.muted),
        ),
        children: [
          for (final (m, label) in _allocationLines)
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      context.ui(label),
                      style: const TextStyle(
                        fontSize: 12.5,
                        color: AdinnColors.muted,
                      ),
                    ),
                  ),
                  Text(
                    amount(a.amounts.of(m)),
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: m == SuspenseMetric.outstanding
                          ? FontWeight.w800
                          : FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          if (a.allocatedAt != null)
            _date(context, 'Allocated on', a.allocatedAt!),
          if (a.issuedAt != null) _date(context, 'Issued on', a.issuedAt!),
        ],
      ),
    );
  }

  Widget _date(BuildContext context, String label, DateTime d) => Padding(
    padding: const EdgeInsets.only(top: 3),
    child: Row(
      children: [
        Expanded(
          child: Text(
            context.ui(label),
            style: const TextStyle(fontSize: 12, color: AdinnColors.muted),
          ),
        ),
        Text(fmtDate(d), style: const TextStyle(fontSize: 12)),
      ],
    ),
  );
}
