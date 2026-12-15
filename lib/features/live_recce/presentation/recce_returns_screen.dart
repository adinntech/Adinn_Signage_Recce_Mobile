import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/common_widgets.dart';
import '../../../data/services/location_service.dart';
import '../../../l10n/l10n.dart';
import '../../photos/gps_camera.dart';
import '../data/dashboard_controller.dart';
import '../data/live_services.dart';
import '../data/recce_models.dart' show formatInr;
import '../data/recce_return_models.dart';
import '../data/recce_returns_controller.dart';
import 'recce_bills_screen.dart' show StoredAudioTile, VoiceNotesEditor;

/// Opens Return Amount of one project. After a submit / edit the project suspense and the dashboard are re-read from the server.
Future<void> openProjectReturns(BuildContext context, String projectId, String projectName, {int initialTab = 0}) async {
  final live = context.read<LiveServices?>();
  if (live == null) return;
  final dash = context.read<FieldDashboardController>();
  final ctrl = RecceReturnsController(live.api, projectId, onChanged: () {
    dash.loadProject(projectId);
    dash.load(silent: true);
  });
  await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => RecceReturnsScreen(controller: ctrl, projectName: projectName, initialTab: initialTab)));
  ctrl.dispose();
}

/* ================================================================== picker (pictures only) */

/// Picks payment screenshots: Camera = one photo, Gallery = several pictures. No PDFs.
///
/// A CAMERA photo carries its own fresh GPS read when it is accepted (2026-12-15) and is refused without one; gallery pictures get no
/// location. [service] / [shooter] are test hooks.
Future<List<LocalBillFile>> pickReturnScreenshots(BuildContext context, {LocationService? service, CameraShooter? shooter}) async {
  final source = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(key: const ValueKey('return-pick-camera'), leading: const Icon(Icons.photo_camera_outlined), title: Text(ctx.ui('Camera')), onTap: () => Navigator.pop(ctx, 'camera')),
        ListTile(key: const ValueKey('return-pick-gallery'), leading: const Icon(Icons.photo_library_outlined), title: Text(ctx.ui('Gallery (multiple)')), onTap: () => Navigator.pop(ctx, 'gallery')),
      ]),
    ),
  );
  if (source == null || !context.mounted) return const [];
  try {
    if (source == 'camera') {
      final shot = await captureCameraWithGps(context, systemCamera: true, service: service, shooter: shooter);
      return shot == null ? const [] : [LocalBillFile(path: shot.file.path, name: _nameOf(shot.file), gps: shot.gps)];
    }
    final List<XFile> picked = await ImagePicker().pickMultiImage(maxWidth: 2400, maxHeight: 2400, imageQuality: 85);
    return [
      for (final x in picked) LocalBillFile(path: x.path, name: _nameOf(x)),
    ];
  } catch (e) {
    if (context.mounted) showSnack(context, context.ui('Could not open the file picker'), error: true);
    return const [];
  }
}

String _nameOf(XFile x) {
  final n = x.name.isNotEmpty ? x.name : x.path.split(RegExp(r'[\\/]')).last;
  return n.contains('.') ? n : '$n.jpg';
}

/* ================================================================== screen */

/// Return Amount of one project (in-house recce login only; the server refuses any other login).
class RecceReturnsScreen extends StatefulWidget {
  const RecceReturnsScreen({super.key, required this.controller, required this.projectName, this.initialTab = 0});
  final RecceReturnsController controller;
  final String projectName;

  /// 0 = Submit Return, 1 = Return History.
  final int initialTab;

  @override
  State<RecceReturnsScreen> createState() => _RecceReturnsScreenState();
}

class _RecceReturnsScreenState extends State<RecceReturnsScreen> {
  @override
  void initState() {
    super.initState();
    widget.controller.load();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<RecceReturnsController>.value(
      value: widget.controller,
      child: DefaultTabController(
        length: 2,
        initialIndex: widget.initialTab.clamp(0, 1),
        child: Builder(
          builder: (context) => PopScope(
            canPop: !widget.controller.submitting,
            child: Scaffold(
              appBar: AppBar(
                title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(context.ui('Return Amount')),
                  Text(widget.projectName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
                ]),
                bottom: PreferredSize(
                  preferredSize: const Size.fromHeight(108),
                  child: Column(children: [
                    const _BalanceStrip(),
                    TabBar(
                      labelColor: AdinnColors.red,
                      indicatorColor: AdinnColors.red,
                      tabs: [
                        Tab(key: const ValueKey('returns-tab-submit'), text: context.ui('Submit Return')),
                        Tab(key: const ValueKey('returns-tab-history'), text: context.ui('Return History')),
                      ],
                    ),
                  ]),
                ),
              ),
              body: const TabBarView(children: [_SubmitTab(), _HistoryTab()]),
            ),
          ),
        ),
      ),
    );
  }
}

/// Current outstanding and what can still be returned, exactly as the server sent them.
class _BalanceStrip extends StatelessWidget {
  const _BalanceStrip();

  @override
  Widget build(BuildContext context) {
    final c = context.watch<RecceReturnsController>();
    final a = c.data?.availability;
    String v(int? p) => a == null ? '…' : (formatInr(p) ?? context.ui('Not available'));
    return Container(
      height: 60,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      color: AdinnColors.canvas,
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(context.ui('Current Outstanding'), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: AdinnColors.muted)),
            FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(v(a?.outstandingPaise), key: const ValueKey('returns-outstanding'), style: const TextStyle(fontWeight: FontWeight.w800))),
          ]),
        ),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.end, mainAxisAlignment: MainAxisAlignment.center, children: [
            Text(context.ui('Can return now'), maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, color: AdinnColors.muted)),
            FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerRight, child: Text(v(a?.availablePaise), key: const ValueKey('returns-available'), style: const TextStyle(fontWeight: FontWeight.w800, color: AdinnColors.success))),
          ]),
        ),
      ]),
    );
  }
}

/* ================================================================== Submit Return */

class _SubmitTab extends StatelessWidget {
  const _SubmitTab();

  Future<void> _submit(BuildContext context, RecceReturnsController c) async {
    FocusScope.of(context).unfocus();
    final filled = c.filledRows;
    if (filled.isNotEmpty && c.validate().isEmpty && !c.totalExceedsAvailable) {
      final ok = await confirmDialog(
        context,
        title: 'Submit return?',
        message: context.uf('{0} return(s) · total {1}. They go to Recce Operations for approval; the outstanding changes only after approval.', [filled.length, formatInr(c.draftTotalPaise) ?? '-']),
        confirmText: 'Submit',
      );
      if (!ok || !context.mounted) return;
    }
    final done = await c.submit();
    if (!context.mounted) return;
    if (done) {
      showSnack(context, context.ui('Return submitted'));
      DefaultTabController.of(context).animateTo(1);
    } else if (c.submitError != null) {
      showSnack(context, context.ui(c.submitError!), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<RecceReturnsController>();
    final over = c.totalExceedsAvailable;
    return Column(children: [
      Expanded(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          children: [
            if (c.error != null && c.data == null)
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(children: [
                  Expanded(child: Text('${context.ui('Could not load the returns.')} ${c.error}', style: const TextStyle(color: AdinnColors.redDark, fontSize: 12.5))),
                  TextButton(onPressed: c.load, child: Text(context.ui('Retry'))),
                ]),
              ),
            for (var i = 0; i < c.rows.length; i++) ...[
              _ReturnRowCard(key: ValueKey('return-row-${c.rows[i].key}'), row: c.rows[i], index: i, errors: c.rowErrors[c.rows[i].key] ?? const []),
              const SizedBox(height: 12),
            ],
            OutlinedButton.icon(
              key: const ValueKey('return-add-row'),
              onPressed: c.canAddRow && !c.submitting ? c.addRow : null,
              icon: const Icon(Icons.add),
              label: Text(context.ui('Add Another Return')),
            ),
          ],
        ),
      ),
      SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          decoration: const BoxDecoration(color: Colors.white, border: Border(top: BorderSide(color: AdinnColors.line))),
          child: Row(children: [
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                Text(context.ui('Total Return Amount'), style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
                Text(formatInr(c.draftTotalPaise) ?? '-', key: const ValueKey('return-draft-total'), style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: over ? AdinnColors.redDark : null)),
                if (over)
                  Text(context.ui('More than you can return'), key: const ValueKey('return-over-available'), style: const TextStyle(fontSize: 11, color: AdinnColors.redDark, fontWeight: FontWeight.w600)),
              ]),
            ),
            const SizedBox(width: 8),
            // Long (Tamil) labels wrap instead of pushing the total off the screen.
            Flexible(
              child: FilledButton.icon(
                key: const ValueKey('return-submit'),
                onPressed: c.submitting ? null : () => _submit(context, c),
                icon: c.submitting ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.send),
                label: Text(context.ui('Submit Return'), maxLines: 2, overflow: TextOverflow.ellipsis, textAlign: TextAlign.center),
              ),
            ),
          ]),
        ),
      ),
    ]);
  }
}

class _ReturnRowCard extends StatefulWidget {
  const _ReturnRowCard({super.key, required this.row, required this.index, required this.errors});
  final BillDraftRow row;
  final int index;
  final List<String> errors;

  @override
  State<_ReturnRowCard> createState() => _ReturnRowCardState();
}

class _ReturnRowCardState extends State<_ReturnRowCard> {
  late final _desc = TextEditingController(text: widget.row.description);
  late final _amount = TextEditingController(text: widget.row.amount);

  @override
  void dispose() {
    _desc.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _attach(RecceReturnsController c) async {
    final files = await pickReturnScreenshots(context);
    if (files.isEmpty || !mounted) return;
    final refused = c.addFiles(widget.row.key, files);
    if (refused.isNotEmpty) {
      showSnack(context, context.uf('Not added (only JPG or PNG, at most {0} per return): {1}', [maxFilesPerReturn, refused.join(', ')]), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.read<RecceReturnsController>();
    final r = widget.row;
    final tried = widget.errors.isNotEmpty;
    final fileMissing = tried && r.files.isEmpty;
    final amountError = r.amount.trim().isEmpty && !tried ? null : parseReturnAmount(r.amount).error;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: widget.errors.isEmpty ? AdinnColors.line : AdinnColors.red),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(context.uf('Return {0}', [widget.index + 1]), style: const TextStyle(fontWeight: FontWeight.w800))),
          IconButton(
            key: ValueKey('return-remove-${r.key}'),
            tooltip: context.ui('Remove'),
            onPressed: c.submitting ? null : () => c.removeRow(r.key),
            icon: const Icon(Icons.delete_outline, color: AdinnColors.muted),
          ),
        ]),
        Text('${context.ui('Payment Screenshot')} *', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fileMissing ? AdinnColors.redDark : AdinnColors.muted)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final f in r.files)
            InputChip(
              avatar: const Icon(Icons.image_outlined, size: 18),
              label: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 140), child: Text(f.name, overflow: TextOverflow.ellipsis)),
              onDeleted: c.submitting ? null : () => c.removeFile(r.key, f),
            ),
          ActionChip(
            key: ValueKey('return-attach-${r.key}'),
            avatar: const Icon(Icons.add_a_photo_outlined, size: 18),
            label: Text(context.ui('Add screenshot')),
            side: fileMissing ? const BorderSide(color: AdinnColors.red) : null,
            onPressed: c.submitting || r.files.length >= maxFilesPerReturn ? null : () => _attach(c),
          ),
        ]),
        if (fileMissing)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(context.ui('Attach at least one payment screenshot'), key: ValueKey('return-file-error-${r.key}'), style: const TextStyle(color: AdinnColors.redDark, fontSize: 12)),
          ),
        const SizedBox(height: 12),
        TextField(
          key: ValueKey('return-desc-${r.key}'),
          controller: _desc,
          enabled: !c.submitting,
          minLines: 1,
          maxLines: 4,
          maxLength: 1000,
          onChanged: (v) => c.setDescription(r.key, v),
          decoration: InputDecoration(labelText: context.ui('Description (optional)'), counterText: ''),
        ),
        const SizedBox(height: 6),
        VoiceNotesEditor(
          files: r.voice,
          enabled: !c.submitting,
          allowPause: true,
          prefix: 'return_voice',
          onAdd: (f) {
            if (!c.addVoice(r.key, f)) showSnack(context, context.uf('At most {0} voice notes per return', [maxVoicePerReturn]), error: true);
          },
          onRemove: (f) => c.removeVoice(r.key, f),
        ),
        const SizedBox(height: 8),
        TextField(
          key: ValueKey('return-amount-${r.key}'),
          controller: _amount,
          enabled: !c.submitting,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')), LengthLimitingTextInputFormatter(10)],
          onChanged: (v) {
            c.setAmount(r.key, v);
            setState(() {});
          },
          decoration: InputDecoration(labelText: '${context.ui('Amount (₹)')} *', prefixText: '₹ ', errorText: amountError == null ? null : context.ui(amountError)),
        ),
        for (final e in widget.errors.where((e) => e != 'Attach at least one payment screenshot' && e != parseReturnAmount(r.amount).error))
          Text('• ${context.ui(e)}', style: const TextStyle(color: AdinnColors.redDark, fontSize: 12.5, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

/* ================================================================== Return History */

String returnStatusLabel(RecceReturn r) => switch (r.status) {
      RecceReturnStatus.pending => r.resubmitted ? 'Resubmitted' : 'Pending Review',
      RecceReturnStatus.rejected => 'Rejected',
      RecceReturnStatus.posting => 'Being posted',
      RecceReturnStatus.returned => 'Approved · Returned',
      RecceReturnStatus.unknown => 'Unknown',
    };

Color _statusColor(RecceReturnStatus s) => switch (s) {
      RecceReturnStatus.pending => AdinnColors.warning,
      RecceReturnStatus.rejected => AdinnColors.redDark,
      RecceReturnStatus.posting => AdinnColors.info,
      RecceReturnStatus.returned => AdinnColors.success,
      RecceReturnStatus.unknown => AdinnColors.muted,
    };

const _actionLabels = {
  'SUBMITTED': 'Submitted',
  'EDITED': 'Edited',
  'RESUBMITTED': 'Resubmitted',
  'REJECTED': 'Rejected',
  'RETURNED': 'Approved · Returned',
};

class _HistoryTab extends StatelessWidget {
  const _HistoryTab();

  @override
  Widget build(BuildContext context) {
    final c = context.watch<RecceReturnsController>();
    final d = c.data;
    return RefreshIndicator(
      onRefresh: c.load,
      color: AdinnColors.red,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          if (c.loading && d == null) const LinearProgressIndicator(minHeight: 3),
          if (c.error != null)
            Container(
              key: const ValueKey('returns-error'),
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(color: AdinnColors.redLight, borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                Expanded(child: Text('${context.ui('Could not load the returns.')} ${c.error}', style: const TextStyle(color: AdinnColors.redDark, fontWeight: FontWeight.w600, fontSize: 13))),
                TextButton(onPressed: c.load, child: Text(context.ui('Retry'))),
              ]),
            ),
          if (d != null) ...[
            Row(children: [
              Expanded(child: _MiniTotal(key: const ValueKey('returns-total-pending'), label: 'Pending Review', value: d.pending, color: AdinnColors.warning)),
              const SizedBox(width: 8),
              Expanded(child: _MiniTotal(key: const ValueKey('returns-total-returned'), label: 'Approved · Returned', value: d.returned, color: AdinnColors.success)),
              const SizedBox(width: 8),
              Expanded(child: _MiniTotal(key: const ValueKey('returns-total-rejected'), label: 'Rejected', value: d.rejected, color: AdinnColors.redDark)),
            ]),
            const SizedBox(height: 12),
            if (d.returns.isEmpty)
              const Padding(padding: EdgeInsets.only(top: 40), child: EmptyState(icon: Icons.currency_rupee, title: 'No returns yet', message: 'Cash returns you submit for this project appear here.'))
            else
              for (final r in d.returns) ...[_ReturnCard(key: ValueKey('return-card-${r.id}'), ret: r), const SizedBox(height: 10)],
          ],
        ],
      ),
    );
  }
}

class _MiniTotal extends StatelessWidget {
  const _MiniTotal({super.key, required this.label, required this.value, required this.color});
  final String label;
  final BillCountAmount value;
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(color: color.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(context.ui(label), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: color)),
          FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(formatInr(value.paise) ?? context.ui('Not available'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15))),
          Text(context.uf('{0} return(s)', [value.count]), style: const TextStyle(fontSize: 11, color: AdinnColors.muted)),
        ]),
      );
}

class _ReturnCard extends StatelessWidget {
  const _ReturnCard({super.key, required this.ret});
  final RecceReturn ret;

  @override
  Widget build(BuildContext context) {
    final c = context.read<RecceReturnsController>();
    final color = _statusColor(ret.status);
    return Material(
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14), side: const BorderSide(color: AdinnColors.line)),
      child: Theme(
        data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
        child: ExpansionTile(
          tilePadding: const EdgeInsets.symmetric(horizontal: 12),
          childrenPadding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
          expandedCrossAxisAlignment: CrossAxisAlignment.start,
          title: Row(children: [
            Expanded(child: Text(ret.returnNo, style: const TextStyle(fontWeight: FontWeight.w800))),
            Text(formatInr(ret.paise) ?? '-', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          ]),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 4),
            Row(children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(20)),
                child: Text(context.ui(returnStatusLabel(ret)), key: ValueKey('return-status-${ret.id}'), style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w700)),
              ),
              if (ret.currentVersion > 1) ...[const SizedBox(width: 6), Text('V${ret.currentVersion}', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700))],
            ]),
            if (ret.submittedAt != null) Text('${context.ui('Submitted')} ${fmtDateTime(ret.submittedAt!)}', style: const TextStyle(fontSize: 11.5, color: AdinnColors.muted)),
            if (ret.status == RecceReturnStatus.rejected && ret.rejectionReason != null)
              Container(
                key: ValueKey('return-reject-reason-${ret.id}'),
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: AdinnColors.redLight, borderRadius: BorderRadius.circular(8)),
                child: Text(
                  '${context.ui('Rejected')}${ret.rejectedBy != null ? ' · ${ret.rejectedBy}' : ''}${ret.rejectedAt != null ? ' · ${fmtDateTime(ret.rejectedAt!)}' : ''}: ${ret.rejectionReason}',
                  style: const TextStyle(color: AdinnColors.redDark, fontSize: 12.5),
                ),
              ),
          ]),
          children: [
            if (ret.description.isNotEmpty) Text(ret.description),
            const SizedBox(height: 6),
            _StoredFiles(ret: ret, files: ret.files, voice: ret.voice),
            if (ret.status == RecceReturnStatus.returned && ret.approvedAt != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('${context.ui('Approved')}${ret.approvedBy != null ? ' · ${ret.approvedBy}' : ''} · ${fmtDateTime(ret.approvedAt!)}', style: const TextStyle(color: AdinnColors.success, fontSize: 12.5)),
              ),
            if (ret.updatedAt != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text('${context.ui('Last updated')} ${fmtDateTime(ret.updatedAt!)}', style: const TextStyle(fontSize: 11.5, color: AdinnColors.muted)),
              ),
            const SizedBox(height: 8),
            Text(context.ui('History'), style: const TextStyle(fontWeight: FontWeight.w700)),
            for (final e in ret.events.reversed)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  [
                    context.ui(_actionLabels[e.action] ?? e.action),
                    if (e.version != null) 'V${e.version}',
                    if (e.paise != null) formatInr(e.paise) ?? '',
                    if (e.by != null) e.by!,
                    if (e.at != null) fmtDateTime(e.at!),
                  ].join(' · ') +
                      (e.reason != null ? '\n${context.ui('Reason')}: ${e.reason}' : ''),
                  style: const TextStyle(fontSize: 12.5),
                ),
              ),
            if (ret.versions.length > 1) ...[
              const SizedBox(height: 8),
              Text(context.ui('Versions'), style: const TextStyle(fontWeight: FontWeight.w700)),
              for (final v in ret.versions.reversed)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('V${v.version} · ${formatInr(v.paise) ?? '-'}${v.submittedAt != null ? ' · ${fmtDateTime(v.submittedAt!)}' : ''}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                    if (v.description.isNotEmpty) Text(v.description, style: const TextStyle(fontSize: 12.5)),
                    _StoredFiles(ret: ret, files: v.files, voice: v.voice),
                  ]),
                ),
            ],
            if (ret.editable) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonalIcon(
                  key: ValueKey('return-edit-${ret.id}'),
                  onPressed: c.editing ? null : () => showEditReturnSheet(context, c, ret),
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(context.ui(ret.status == RecceReturnStatus.rejected ? 'Edit & Resubmit' : 'Edit Return')),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Stored screenshots open in a viewer, voice notes play. Bytes are fetched on tap only, through the authorised file route.
class _StoredFiles extends StatelessWidget {
  const _StoredFiles({required this.ret, required this.files, required this.voice});
  final RecceReturn ret;
  final List<BillFile> files;
  final List<BillFile> voice;

  @override
  Widget build(BuildContext context) {
    final c = context.read<RecceReturnsController>();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (files.isNotEmpty)
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final f in files)
            ActionChip(
              avatar: const Icon(Icons.image_outlined, size: 18),
              label: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 150), child: Text(f.name, overflow: TextOverflow.ellipsis)),
              onPressed: () => openReturnFile(context, c, ret.id, f),
            ),
        ]),
      for (final v in voice)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: StoredAudioTile(label: v.name, load: () => _downloadToTemp(c, ret.id, v)),
        ),
    ]);
  }
}

Future<String> _downloadToTemp(RecceReturnsController c, String returnId, BillFile f) async {
  final bytes = await c.fileBytes(returnId, f.id);
  final dir = await getTemporaryDirectory();
  final ext = f.name.contains('.') ? f.name.split('.').last : 'm4a';
  final file = File('${dir.path}${Platform.pathSeparator}return_${f.id}.$ext');
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

Future<void> openReturnFile(BuildContext context, RecceReturnsController c, String returnId, BillFile f) async {
  try {
    final bytes = await c.fileBytes(returnId, f.id);
    if (!context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (ctx) => Scaffold(
        appBar: AppBar(title: Text(f.name)),
        body: InteractiveViewer(maxScale: 6, child: Center(child: Image.memory(bytes, errorBuilder: (_, _, _) => Text(ctx.ui('Could not open this file.'))))),
      ),
    ));
  } catch (e) {
    if (context.mounted) showSnack(context, context.ui('Could not open this file.'), error: true);
  }
}

/* ================================================================== edit / resubmit */

Future<void> showEditReturnSheet(BuildContext context, RecceReturnsController c, RecceReturn ret) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => ChangeNotifierProvider<RecceReturnsController>.value(value: c, child: _EditReturnSheet(ret: ret)),
  );
  if (saved == true && context.mounted) showSnack(context, context.ui(ret.status == RecceReturnStatus.rejected ? 'Return resubmitted' : 'Return updated'));
}

class _EditReturnSheet extends StatefulWidget {
  const _EditReturnSheet({required this.ret});
  final RecceReturn ret;

  @override
  State<_EditReturnSheet> createState() => _EditReturnSheetState();
}

class _EditReturnSheetState extends State<_EditReturnSheet> {
  late final _amount = TextEditingController(text: widget.ret.paise == null ? '' : (paiseToRupees(widget.ret.paise!)).toString());
  late final _desc = TextEditingController(text: widget.ret.description);
  late final Set<String> _keepFiles = {for (final f in widget.ret.files) f.id};
  late final Set<String> _keepVoice = {for (final f in widget.ret.voice) f.id};
  final List<LocalBillFile> _newFiles = [];
  final List<LocalBillFile> _newVoice = [];
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _desc.dispose();
    super.dispose();
  }

  Future<void> _save(RecceReturnsController c) async {
    final err = await c.edit(widget.ret,
        amount: _amount.text, description: _desc.text, keepFiles: _keepFiles.toList(), keepVoice: _keepVoice.toList(), newFiles: _newFiles, newVoice: _newVoice);
    if (!mounted) return;
    if (err == null) {
      Navigator.pop(context, true);
    } else {
      setState(() => _error = err);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<RecceReturnsController>();
    final r = widget.ret;
    final rejected = r.status == RecceReturnStatus.rejected;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Text('${context.ui(rejected ? 'Edit & Resubmit' : 'Edit Return')} · ${r.returnNo}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          if (r.rejectionReason != null && rejected)
            Padding(padding: const EdgeInsets.only(top: 6), child: Text('${context.ui('Reason')}: ${r.rejectionReason}', style: const TextStyle(color: AdinnColors.redDark))),
          const SizedBox(height: 12),
          Text('${context.ui('Payment Screenshot')} *', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AdinnColors.muted)),
          for (final f in r.files)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: _keepFiles.contains(f.id),
              onChanged: c.editing ? null : (v) => setState(() => v == true ? _keepFiles.add(f.id) : _keepFiles.remove(f.id)),
              title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              secondary: IconButton(icon: const Icon(Icons.visibility_outlined), onPressed: () => openReturnFile(context, c, r.id, f)),
            ),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final f in _newFiles) InputChip(label: Text(f.name, overflow: TextOverflow.ellipsis), onDeleted: c.editing ? null : () => setState(() => _newFiles.remove(f))),
            ActionChip(
              avatar: const Icon(Icons.add_a_photo_outlined, size: 18),
              label: Text(context.ui('Add screenshot')),
              onPressed: c.editing
                  ? null
                  : () async {
                      final picked = await pickReturnScreenshots(context);
                      if (!mounted) return;
                      setState(() => _newFiles.addAll(picked.where((f) => returnFileExtensions.contains(f.extension))));
                    },
            ),
          ]),
          const SizedBox(height: 12),
          TextField(controller: _desc, enabled: !c.editing, minLines: 1, maxLines: 4, maxLength: 1000, decoration: InputDecoration(labelText: context.ui('Description (optional)'), counterText: '')),
          for (final v in r.voice)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: _keepVoice.contains(v.id),
              onChanged: c.editing ? null : (x) => setState(() => x == true ? _keepVoice.add(v.id) : _keepVoice.remove(v.id)),
              title: Text('${context.ui('Keep voice note')} · ${v.name}', maxLines: 1, overflow: TextOverflow.ellipsis),
            ),
          VoiceNotesEditor(
            files: _newVoice,
            enabled: !c.editing,
            allowPause: true,
            prefix: 'return_voice',
            onAdd: (f) => setState(() => _newVoice.add(f)),
            onRemove: (f) => setState(() => _newVoice.remove(f)),
          ),
          TextField(
            key: const ValueKey('return-edit-amount'),
            controller: _amount,
            enabled: !c.editing,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')), LengthLimitingTextInputFormatter(10)],
            decoration: InputDecoration(labelText: '${context.ui('Amount (₹)')} *', prefixText: '₹ '),
          ),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(context.ui(_error!), style: const TextStyle(color: AdinnColors.redDark, fontWeight: FontWeight.w600))),
          const SizedBox(height: 14),
          FilledButton(
            key: const ValueKey('return-edit-save'),
            onPressed: c.editing ? null : () => _save(c),
            child: c.editing
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : Text(context.ui(rejected ? 'Resubmit' : 'Save changes')),
          ),
        ],
      ),
    );
  }
}
