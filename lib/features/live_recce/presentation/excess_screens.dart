import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/common_widgets.dart';
import '../../../l10n/l10n.dart';
import '../data/dashboard_controller.dart';
import '../data/live_services.dart';
import '../data/recce_bill_models.dart';
import '../data/recce_bills_controller.dart';
import '../data/recce_models.dart';
import 'recce_bills_screen.dart' show RecceBillsScreen, billStatusLabel;

/// Read-only views of the Excess Amount (expense above the net issued cash). Every amount is the server value; nothing is
/// calculated or settled here.

class _Line extends StatelessWidget {
  const _Line(this.label, this.paise, {this.bold = false, this.color, this.sub});
  final String label;
  final int? paise;
  final bool bold;
  final Color? color;
  final String? sub;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Text(
              sub == null ? context.ui(label) : '${context.ui(label)} ($sub)',
              style: TextStyle(fontSize: 13, color: AdinnColors.muted, fontWeight: bold ? FontWeight.w700 : FontWeight.w500),
            ),
          ),
          Text(formatInr(paise) ?? context.ui('Not available'),
              style: TextStyle(fontSize: 13.5, fontWeight: bold ? FontWeight.w800 : FontWeight.w600, color: color ?? AdinnColors.ink)),
        ]),
      );
}

/* ================================================================== navigation helpers (in-house login only) */

/// Opens the bills of one project. After a submit / edit the dashboard and that project's suspense are re-read from the server.
Future<void> openProjectBills(BuildContext context, String projectId, String projectName, {int initialTab = 0}) async {
  final live = context.read<LiveServices?>();
  if (live == null) return;
  final dash = context.read<FieldDashboardController>();
  final ctrl = RecceBillsController(live.api, projectId, onChanged: () {
    dash.loadProject(projectId);
    dash.load(silent: true);
  });
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RecceBillsScreen(controller: ctrl, projectName: projectName, initialTab: initialTab)));
  ctrl.dispose();
}

/// Dashboard Excess Amount tile: project-wise excess of this login.
Future<void> openExcessDetails(BuildContext context) async {
  final live = context.read<LiveServices?>();
  if (live == null) return;
  await Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => ExcessDetailsScreen(
      load: live.api.myExcess,
      onOpenProject: (ctx, p) => openProjectBills(ctx, p.projectId, p.code ?? p.name ?? '', initialTab: 1),
    ),
  ));
}

/// Project Excess Amount tile: this project only.
Future<void> openProjectExcess(BuildContext context, ProjectSuspense suspense, String projectName) async {
  final live = context.read<LiveServices?>();
  if (live == null) return;
  final ctrl = RecceBillsController(live.api, suspense.projectId);
  await Navigator.of(context).push(MaterialPageRoute<void>(
    builder: (_) => ProjectExcessScreen(
      suspense: suspense,
      bills: ctrl,
      projectName: projectName,
      onOpenBills: (ctx) async {
        await openProjectBills(ctx, suspense.projectId, projectName, initialTab: 1);
        await ctrl.load();
      },
    ),
  ));
  ctrl.dispose();
}

/* ================================================================== dashboard: every project with an excess */

/// Project-wise excess of the signed-in in-house login (`GET /recce/inhouse/suspense/excess`).
class ExcessDetailsScreen extends StatefulWidget {
  const ExcessDetailsScreen({super.key, required this.load, required this.onOpenProject});
  final Future<ExcessSummary> Function() load;
  final void Function(BuildContext context, ExcessProject project) onOpenProject;

  @override
  State<ExcessDetailsScreen> createState() => _ExcessDetailsScreenState();
}

class _ExcessDetailsScreenState extends State<ExcessDetailsScreen> {
  ExcessSummary? _data;
  String? _error;
  bool _loading = false;
  var _gen = 0;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final gen = ++_gen;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final d = await widget.load();
      if (!mounted || gen != _gen) return;
      setState(() => _data = d);
    } catch (e) {
      if (!mounted || gen != _gen) return;
      setState(() => _error = RecceBillsController.billErrorText(e));
    } finally {
      if (mounted && gen == _gen) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    return Scaffold(
      appBar: AppBar(title: Text(context.ui('Excess Amount'))),
      body: RefreshIndicator(
        onRefresh: _reload,
        color: AdinnColors.red,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
          children: [
            if (_loading && d == null) const LinearProgressIndicator(key: ValueKey('excess-loading'), minHeight: 3),
            if (_error != null)
              Container(
                key: const ValueKey('excess-error'),
                padding: const EdgeInsets.all(12),
                margin: const EdgeInsets.only(bottom: 10),
                decoration: BoxDecoration(color: AdinnColors.redLight, borderRadius: BorderRadius.circular(12)),
                child: Row(children: [
                  Expanded(child: Text(context.ui(_error!), style: const TextStyle(color: AdinnColors.redDark, fontWeight: FontWeight.w600, fontSize: 13))),
                  TextButton(onPressed: _reload, child: Text(context.ui('Retry'))),
                ]),
              ),
            if (d != null) ...[
              Container(
                key: const ValueKey('excess-total'),
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(color: AdinnColors.redLight, borderRadius: BorderRadius.circular(14)),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(context.ui('Total Excess Amount'), style: const TextStyle(fontWeight: FontWeight.w700, color: AdinnColors.redDark)),
                  Text(formatInr(d.excess) ?? context.ui('Not available'), style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
                  Text(context.uf('{0} project(s) with excess expense', [d.projects.length]), style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
                ]),
              ),
              const SizedBox(height: 12),
              if (d.projects.isEmpty)
                const Padding(
                  padding: EdgeInsets.only(top: 40),
                  child: EmptyState(icon: Icons.verified_outlined, title: 'No excess expense', message: 'Your bills are within the cash issued for every project.'),
                )
              else
                for (final p in d.projects) ...[_ExcessProjectCard(p: p, onOpen: () => widget.onOpenProject(context, p)), const SizedBox(height: 10)],
            ],
          ],
        ),
      ),
    );
  }
}

class _ExcessProjectCard extends StatelessWidget {
  const _ExcessProjectCard({required this.p, required this.onOpen});
  final ExcessProject p;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final statuses = [
      if (p.pendingBills > 0) context.uf('{0} pending review', [p.pendingBills]),
      if (p.settlingBills > 0) context.uf('{0} being settled', [p.settlingBills]),
    ].join(' · ');
    return Material(
      key: ValueKey('excess-project-${p.projectId}'),
      color: Colors.white,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: AdinnColors.line)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.name ?? p.code ?? '-', maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontWeight: FontWeight.w800)),
                if (p.code != null) Text(p.code!, style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
              ]),
            ),
            Text(formatInr(p.excess) ?? '-', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800, color: AdinnColors.redDark)),
          ]),
          const Divider(height: 16),
          _Line('Issued Amount', p.issued),
          _Line('Outstanding Suspense', p.outstanding),
          _Line('Settled Amount', p.settled),
          _Line('Submitted Bills & Amount', p.submittedBills, sub: p.billCount == null ? null : context.uf('{0} bill(s)', [p.billCount])),
          _Line('Returned Amount', p.returned),
          _Line('Total recognised expense', p.recognized, bold: true),
          _Line('Excess Amount', p.excess, bold: true, color: AdinnColors.redDark),
          if (statuses.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(statuses, style: const TextStyle(fontSize: 12, color: AdinnColors.muted))),
          if (p.lastUpdatedAt != null)
            Text('${context.ui('Last updated')} ${fmtDateTime(p.lastUpdatedAt!)}', style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              key: ValueKey('excess-open-${p.projectId}'),
              onPressed: onOpen,
              icon: const Icon(Icons.receipt_long_outlined, size: 18),
              label: Text(context.ui('View bills')),
            ),
          ),
        ]),
      ),
    );
  }
}

/* ================================================================== one project */

/// Excess of ONE project (selected on the project screen): the server breakdown and the open bills that make it up.
class ProjectExcessScreen extends StatefulWidget {
  const ProjectExcessScreen({super.key, required this.suspense, required this.bills, required this.projectName, required this.onOpenBills});
  final ProjectSuspense suspense;
  final RecceBillsController bills;
  final String projectName;
  final Future<void> Function(BuildContext context) onOpenBills;

  @override
  State<ProjectExcessScreen> createState() => _ProjectExcessScreenState();
}

class _ProjectExcessScreenState extends State<ProjectExcessScreen> {
  @override
  void initState() {
    super.initState();
    widget.bills.load();
  }

  @override
  Widget build(BuildContext context) {
    // The latest server figures of this project (refreshed after a bill change), else the ones it was opened with.
    final s = context.watch<FieldDashboardController?>()?.projectSuspense(widget.suspense.projectId) ?? widget.suspense;
    final t = s.totals;
    return ChangeNotifierProvider<RecceBillsController>.value(
      value: widget.bills,
      child: Scaffold(
        appBar: AppBar(
          title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(context.ui('Excess Amount')),
            Text(widget.projectName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
          ]),
        ),
        body: Consumer<RecceBillsController>(
          builder: (context, c, _) {
            // Bills that count towards the excess: waiting for review or being settled (rejected / settled bills do not).
            final open = (c.data?.bills ?? const <RecceBill>[]).where((b) => b.status == RecceBillStatus.pending || b.status == RecceBillStatus.settling).toList();
            return RefreshIndicator(
              onRefresh: c.load,
              color: AdinnColors.red,
              child: ListView(
                physics: const AlwaysScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  Container(
                    key: const ValueKey('project-excess-breakdown'),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(14), border: Border.all(color: AdinnColors.line)),
                    child: Column(children: [
                      _Line('Issued Amount', t.issued),
                      _Line('Returned Amount', t.returned),
                      _Line('Settled Amount', t.settled),
                      _Line('Submitted Bills & Amount', s.submittedBills?.paise, sub: s.submittedBills?.count == null ? null : context.uf('{0} bill(s)', [s.submittedBills!.count])),
                      _Line('Outstanding Suspense', t.outstanding),
                      const Divider(height: 14),
                      _Line('Total recognised expense', s.recognizedPaise, bold: true),
                      _Line('Excess Amount', s.excessPaise, bold: true, color: (s.excessPaise ?? 0) > 0 ? AdinnColors.redDark : null),
                    ]),
                  ),
                  const SizedBox(height: 6),
                  Text(context.ui('Excess = settled + submitted bills above the issued cash (less returned cash). Calculated by the server.'),
                      style: const TextStyle(fontSize: 11.5, color: AdinnColors.muted)),
                  const SizedBox(height: 14),
                  Text(context.ui('Bills counted'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
                  const SizedBox(height: 6),
                  if (c.loading && c.data == null) const LinearProgressIndicator(minHeight: 3),
                  if (c.error != null)
                    Row(children: [
                      Expanded(child: Text(context.ui(c.error!), style: const TextStyle(color: AdinnColors.redDark))),
                      TextButton(onPressed: c.load, child: Text(context.ui('Retry'))),
                    ]),
                  if (c.data != null && open.isEmpty)
                    Padding(padding: const EdgeInsets.symmetric(vertical: 12), child: Text(context.ui('No bills waiting for review.'), style: const TextStyle(color: AdinnColors.muted))),
                  for (final b in open)
                    ListTile(
                      key: ValueKey('excess-bill-${b.id}'),
                      contentPadding: EdgeInsets.zero,
                      title: Text(b.billNo, style: const TextStyle(fontWeight: FontWeight.w700)),
                      subtitle: Text([
                        context.ui(billStatusLabel(b)),
                        if (b.lastSubmittedAt != null) fmtDateTime(b.lastSubmittedAt!),
                        if (b.description.isNotEmpty) b.description,
                      ].join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
                      trailing: Text(formatInr(b.paise) ?? '-', style: const TextStyle(fontWeight: FontWeight.w800)),
                    ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    key: const ValueKey('excess-open-bills'),
                    onPressed: () => widget.onOpenBills(context),
                    icon: const Icon(Icons.history),
                    label: Text(context.ui('Bill History')),
                  ),
                ],
              ),
            );
          },
        ),
      ),
    );
  }
}
