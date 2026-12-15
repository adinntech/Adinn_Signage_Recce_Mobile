import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:printing/printing.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/common_widgets.dart';
import '../../../data/services/location_service.dart';
import '../../../l10n/l10n.dart';
import '../../photos/gps_camera.dart';
import '../data/recce_bill_models.dart';
import '../data/recce_bills_controller.dart';
import '../data/recce_models.dart' show formatInr;

/* ================================================================== pickers (shared by the form and the edit sheet) */

/// Picks bill pictures / PDFs. Camera = one photo, Gallery = several pictures, PDF = several PDFs.
///
/// A CAMERA photo carries its own fresh GPS read when it is accepted (2026-12-15) and is refused without one (the person sees why and
/// can Retry / Open settings). A gallery picture or a PDF gets no location and is never changed. [service] / [shooter] are test hooks.
Future<List<LocalBillFile>> pickBillFiles(BuildContext context, {LocationService? service, CameraShooter? shooter}) async {
  final source = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        ListTile(key: const ValueKey('bill-pick-camera'), leading: const Icon(Icons.photo_camera_outlined), title: Text(ctx.ui('Camera')), onTap: () => Navigator.pop(ctx, 'camera')),
        ListTile(key: const ValueKey('bill-pick-gallery'), leading: const Icon(Icons.photo_library_outlined), title: Text(ctx.ui('Gallery (multiple)')), onTap: () => Navigator.pop(ctx, 'gallery')),
        ListTile(key: const ValueKey('bill-pick-pdf'), leading: const Icon(Icons.picture_as_pdf_outlined), title: Text(ctx.ui('PDF file(s)')), onTap: () => Navigator.pop(ctx, 'pdf')),
      ]),
    ),
  );
  if (source == null || !context.mounted) return const [];
  try {
    if (source == 'camera') {
      final shot = await captureCameraWithGps(context, systemCamera: true, service: service, shooter: shooter);
      return shot == null ? const [] : [LocalBillFile(path: shot.file.path, name: _nameOf(shot.file, 'jpg'), gps: shot.gps)];
    }
    final List<XFile> picked = switch (source) {
      'gallery' => await ImagePicker().pickMultiImage(maxWidth: 2400, maxHeight: 2400, imageQuality: 85),
      _ => await fs.openFiles(acceptedTypeGroups: const [fs.XTypeGroup(label: 'PDF', extensions: ['pdf'], mimeTypes: ['application/pdf'])]),
    };
    return [
      for (final x in picked)
        LocalBillFile(path: x.path, name: _nameOf(x, source == 'pdf' ? 'pdf' : 'jpg')),
    ];
  } catch (e) {
    if (context.mounted) showSnack(context, context.ui('Could not open the file picker'), error: true);
    return const [];
  }
}

String _nameOf(XFile x, String fallbackExt) {
  final n = x.name.isNotEmpty ? x.name : x.path.split(RegExp(r'[\\/]')).last;
  return n.contains('.') ? n : '$n.$fallbackExt';
}

/* ================================================================== screen */

/// Submit Bills / Bill History of one project (in-house recce login only; the server refuses any other login).
class RecceBillsScreen extends StatefulWidget {
  const RecceBillsScreen({super.key, required this.controller, required this.projectName, this.initialTab = 0});
  final RecceBillsController controller;
  final String projectName;

  /// 0 = Submit Bills, 1 = Bill History.
  final int initialTab;

  @override
  State<RecceBillsScreen> createState() => _RecceBillsScreenState();
}

class _RecceBillsScreenState extends State<RecceBillsScreen> {
  @override
  void initState() {
    super.initState();
    widget.controller.load();
  }

  @override
  Widget build(BuildContext context) {
    return ChangeNotifierProvider<RecceBillsController>.value(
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
                  Text(context.ui('Bills')),
                  Text(widget.projectName, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
                ]),
                bottom: TabBar(
                  labelColor: AdinnColors.red,
                  indicatorColor: AdinnColors.red,
                  tabs: [
                    Tab(key: const ValueKey('bills-tab-submit'), text: context.ui('Submit Bills')),
                    Tab(key: const ValueKey('bills-tab-history'), text: context.ui('Bill History')),
                  ],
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

/* ================================================================== Submit Bills */

class _SubmitTab extends StatelessWidget {
  const _SubmitTab();

  Future<void> _submit(BuildContext context, RecceBillsController c) async {
    FocusScope.of(context).unfocus();
    final filled = c.filledRows;
    if (filled.isNotEmpty && c.validate().isEmpty) {
      final ok = await confirmDialog(
        context,
        title: 'Submit bills?',
        message: context.uf('{0} bill(s) · total {1}. They go to Recce Operations for review.', [filled.length, formatInr(c.draftTotalPaise) ?? '-']),
        confirmText: 'Submit',
      );
      if (!ok || !context.mounted) return;
    }
    final done = await c.submit();
    if (!context.mounted) return;
    if (done) {
      showSnack(context, context.ui('Bills submitted'));
      DefaultTabController.of(context).animateTo(1);
    } else if (c.submitError != null) {
      showSnack(context, context.ui(c.submitError!), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<RecceBillsController>();
    return Column(children: [
      Expanded(
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
          children: [
            for (var i = 0; i < c.rows.length; i++) ...[
              _BillRowCard(key: ValueKey('bill-row-${c.rows[i].key}'), row: c.rows[i], index: i, errors: c.rowErrors[c.rows[i].key] ?? const []),
              const SizedBox(height: 12),
            ],
            OutlinedButton.icon(
              key: const ValueKey('bill-add-row'),
              onPressed: c.canAddRow && !c.submitting ? c.addRow : null,
              icon: const Icon(Icons.add),
              label: Text(context.ui('Add Another Bill')),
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
                Text(context.ui('Total'), style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
                Text(formatInr(c.draftTotalPaise) ?? '-', key: const ValueKey('bill-draft-total'), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800)),
              ]),
            ),
            FilledButton.icon(
              key: const ValueKey('bill-submit'),
              onPressed: c.submitting ? null : () => _submit(context, c),
              icon: c.submitting ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.send),
              label: Text(context.ui('Submit Bills')),
            ),
          ]),
        ),
      ),
    ]);
  }
}

class _BillRowCard extends StatefulWidget {
  const _BillRowCard({super.key, required this.row, required this.index, required this.errors});
  final BillDraftRow row;
  final int index;
  final List<String> errors;

  @override
  State<_BillRowCard> createState() => _BillRowCardState();
}

class _BillRowCardState extends State<_BillRowCard> {
  late final _custom = TextEditingController(text: widget.row.customText);
  late final _amount = TextEditingController(text: widget.row.amount);

  @override
  void dispose() {
    _custom.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _attach(RecceBillsController c) async {
    final files = await pickBillFiles(context);
    if (files.isEmpty || !mounted) return;
    final refused = c.addFiles(widget.row.key, files);
    if (refused.isNotEmpty) {
      showSnack(context, context.uf('Not added (only JPG, PNG or PDF, at most {0} per bill): {1}', [maxFilesPerBill, refused.join(', ')]), error: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.read<RecceBillsController>();
    final r = widget.row;
    // Attachment and amount are required for every bill that is sent; the description is optional.
    final tried = widget.errors.isNotEmpty;
    final fileMissing = tried && r.files.isEmpty;
    final amountError = r.amount.trim().isEmpty && !tried ? null : parseBillAmount(r.amount).error;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: widget.errors.isEmpty ? AdinnColors.line : AdinnColors.red),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: Text(context.uf('Bill {0}', [widget.index + 1]), style: const TextStyle(fontWeight: FontWeight.w800))),
          IconButton(
            key: ValueKey('bill-remove-${r.key}'),
            tooltip: context.ui('Remove'),
            onPressed: c.submitting ? null : () => c.removeRow(r.key),
            icon: const Icon(Icons.delete_outline, color: AdinnColors.muted),
          ),
        ]),
        Text('${context.ui('Attachments')} *', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: fileMissing ? AdinnColors.redDark : AdinnColors.muted)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final f in r.files)
            InputChip(
              avatar: Icon(f.isPdf ? Icons.picture_as_pdf_outlined : Icons.image_outlined, size: 18),
              label: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 140), child: Text(f.name, overflow: TextOverflow.ellipsis)),
              onDeleted: c.submitting ? null : () => c.removeFile(r.key, f),
            ),
          ActionChip(
            key: ValueKey('bill-attach-${r.key}'),
            avatar: const Icon(Icons.attach_file, size: 18),
            label: Text(context.ui('Add picture / PDF')),
            side: fileMissing ? const BorderSide(color: AdinnColors.red) : null,
            onPressed: c.submitting || r.files.length >= maxFilesPerBill ? null : () => _attach(c),
          ),
        ]),
        if (fileMissing)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(context.ui('Attach at least one bill picture or PDF'), key: ValueKey('bill-file-error-${r.key}'), style: const TextStyle(color: AdinnColors.redDark, fontSize: 12)),
          ),
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          key: ValueKey('bill-desc-${r.key}-${r.descChoice}'),
          initialValue: r.descChoice,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: context.ui('Description (optional)'),
            suffixIcon: r.descChoice == null
                ? null
                : IconButton(
                    key: ValueKey('bill-desc-clear-${r.key}'),
                    tooltip: context.ui('Clear'),
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: c.submitting ? null : () => c.setDescriptionChoice(r.key, null),
                  ),
          ),
          hint: Text(context.ui('Select description')),
          items: [
            for (final d in [...billDescriptionPresets, billDescriptionCustom]) DropdownMenuItem(value: d, child: Text(context.ui(d))),
          ],
          onChanged: c.submitting ? null : (v) => c.setDescriptionChoice(r.key, v),
        ),
        if (r.descChoice == billDescriptionCustom) ...[
          const SizedBox(height: 8),
          TextField(
            key: ValueKey('bill-custom-${r.key}'),
            controller: _custom,
            enabled: !c.submitting,
            minLines: 1,
            maxLines: 4,
            maxLength: 1000,
            onChanged: (v) {
              c.setCustomDescription(r.key, v);
              setState(() {});
            },
            decoration: InputDecoration(
              labelText: context.ui('Enter custom description'),
              counterText: '',
              errorText: tried && r.customText.trim().isEmpty ? context.ui('Enter the custom description') : null,
            ),
          ),
        ],
        const SizedBox(height: 6),
        VoiceNotesEditor(
          files: r.voice,
          enabled: !c.submitting,
          onAdd: (f) {
            if (!c.addVoice(r.key, f)) showSnack(context, context.uf('At most {0} voice notes per bill', [maxVoicePerBill]), error: true);
          },
          onRemove: (f) => c.removeVoice(r.key, f),
        ),
        const SizedBox(height: 8),
        TextField(
          key: ValueKey('bill-amount-${r.key}'),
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
        for (final e in widget.errors.where((e) => e != 'Attach at least one bill picture or PDF' && e != 'Enter the custom description' && e != parseBillAmount(r.amount).error))
          Text('• ${context.ui(e)}', style: const TextStyle(color: AdinnColors.redDark, fontSize: 12.5, fontWeight: FontWeight.w600)),
      ]),
    );
  }
}

/* ================================================================== voice notes (record / play / remove) */

/// Records .m4a voice notes into the app's temporary folder and lists them with play / remove. Used by the form and the edit sheet.
class VoiceNotesEditor extends StatefulWidget {
  const VoiceNotesEditor({super.key, required this.files, required this.onAdd, required this.onRemove, this.enabled = true, this.allowPause = false, this.prefix = 'bill_voice'});
  final List<LocalBillFile> files;
  final ValueChanged<LocalBillFile> onAdd;
  final ValueChanged<LocalBillFile> onRemove;
  final bool enabled;

  /// Offers Pause / Resume while recording (off for the bill form, which keeps its simple record / stop).
  final bool allowPause;

  /// File name prefix of new recordings.
  final String prefix;

  @override
  State<VoiceNotesEditor> createState() => _VoiceNotesEditorState();
}

class _VoiceNotesEditorState extends State<VoiceNotesEditor> {
  AudioRecorder? _recorder;
  String? _path;
  Timer? _ticker;
  Duration _elapsed = Duration.zero;
  bool _paused = false;

  @override
  void dispose() {
    _ticker?.cancel();
    if (_path != null) _recorder?.cancel();
    _recorder?.dispose();
    super.dispose();
  }

  Future<void> _start() async {
    final status = await Permission.microphone.request();
    if (!mounted) return;
    if (!status.isGranted) {
      showSnack(context, context.ui('Microphone permission is needed to record voice notes'), error: true);
      if (status.isPermanentlyDenied) await openAppSettings();
      return;
    }
    try {
      final dir = await getTemporaryDirectory();
      final path = '${dir.path}${Platform.pathSeparator}${widget.prefix}_${DateTime.now().millisecondsSinceEpoch}.m4a';
      _recorder ??= AudioRecorder();
      await _recorder!.start(const RecordConfig(encoder: AudioEncoder.aacLc), path: path);
      if (!mounted) return;
      setState(() {
        _path = path;
        _elapsed = Duration.zero;
        _paused = false;
      });
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && !_paused) setState(() => _elapsed += const Duration(seconds: 1));
      });
    } catch (_) {
      if (mounted) showSnack(context, context.ui('Could not start recording'), error: true);
    }
  }

  Future<void> _togglePause() async {
    try {
      if (_paused) {
        await _recorder?.resume();
      } else {
        await _recorder?.pause();
      }
      if (mounted) setState(() => _paused = !_paused);
    } catch (_) {
      if (mounted) showSnack(context, context.ui('Could not pause the recording'), error: true);
    }
  }

  Future<void> _stop() async {
    _ticker?.cancel();
    String? path;
    try {
      path = await _recorder?.stop() ?? _path;
    } catch (_) {
      path = null; // interrupted (call, another app took the microphone): nothing usable was kept
      if (mounted) showSnack(context, context.ui('The recording was interrupted. Record it again.'), error: true);
    }
    if (!mounted) return;
    setState(() {
      _path = null;
      _paused = false;
    });
    if (path == null || !File(path).existsSync()) return;
    widget.onAdd(LocalBillFile(path: path, name: path.split(Platform.pathSeparator).last));
  }

  @override
  Widget build(BuildContext context) {
    final recording = _path != null;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      for (final f in widget.files)
        Padding(
          padding: const EdgeInsets.only(bottom: 4),
          child: _AudioTile(
            label: f.name,
            load: () async => f.path,
            onRemove: widget.enabled && !recording ? () => widget.onRemove(f) : null,
          ),
        ),
      Wrap(spacing: 4, children: [
        TextButton.icon(
          key: const ValueKey('voice-record'),
          onPressed: !widget.enabled ? null : (recording ? _stop : _start),
          icon: Icon(recording ? Icons.stop_circle_outlined : Icons.mic_none, color: recording ? AdinnColors.red : null),
          label: Text(recording ? '${context.ui('Stop recording')} ${fmtDuration(_elapsed)}' : context.ui('Record voice note')),
        ),
        if (recording && widget.allowPause)
          TextButton.icon(
            key: const ValueKey('voice-pause'),
            onPressed: _togglePause,
            icon: Icon(_paused ? Icons.play_circle_outline : Icons.pause_circle_outline),
            label: Text(context.ui(_paused ? 'Resume' : 'Pause')),
          ),
      ]),
    ]);
  }
}

/// A stored voice note (played after an authorised download). Same look as the notes in the bill form.
class StoredAudioTile extends StatelessWidget {
  const StoredAudioTile({super.key, required this.label, required this.load});
  final String label;

  /// Returns a local file path of the audio.
  final Future<String> Function() load;

  @override
  Widget build(BuildContext context) => _AudioTile(label: label, load: load);
}

/// One voice note: play / stop and optional remove. [load] returns a local file path (downloaded first for a stored note).
class _AudioTile extends StatefulWidget {
  const _AudioTile({required this.label, required this.load, this.onRemove});
  final String label;
  final Future<String> Function() load;
  final VoidCallback? onRemove;

  @override
  State<_AudioTile> createState() => _AudioTileState();
}

class _AudioTileState extends State<_AudioTile> {
  AudioPlayer? _player;
  bool _playing = false;
  bool _busy = false;
  StreamSubscription<void>? _done;

  @override
  void dispose() {
    _done?.cancel();
    _player?.dispose();
    super.dispose();
  }

  Future<void> _toggle() async {
    if (_playing) {
      await _player?.stop();
      if (mounted) setState(() => _playing = false);
      return;
    }
    setState(() => _busy = true);
    try {
      final path = await widget.load();
      final p = _player ??= AudioPlayer();
      _done ??= p.onPlayerComplete.listen((_) {
        if (mounted) setState(() => _playing = false);
      });
      await p.play(DeviceFileSource(path));
      if (mounted) setState(() => _playing = true);
    } catch (_) {
      if (mounted) showSnack(context, context.ui('Could not play this voice note'), error: true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(color: AdinnColors.canvas, borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        IconButton(
          onPressed: _busy ? null : _toggle,
          icon: _busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : Icon(_playing ? Icons.stop : Icons.play_arrow),
        ),
        const Icon(Icons.graphic_eq, size: 18, color: AdinnColors.muted),
        const SizedBox(width: 6),
        Expanded(child: Text(widget.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 12.5))),
        if (widget.onRemove != null) IconButton(tooltip: context.ui('Remove'), onPressed: widget.onRemove, icon: const Icon(Icons.close, size: 18)),
      ]),
    );
  }
}

/* ================================================================== Bill History */

String billStatusLabel(RecceBill b) => switch (b.status) {
      RecceBillStatus.pending => b.resubmitted ? 'Resubmitted' : 'Pending Review',
      RecceBillStatus.rejected => 'Rejected',
      RecceBillStatus.settling => 'Being settled',
      RecceBillStatus.settled => 'Approved · Settled',
      RecceBillStatus.unknown => 'Unknown',
    };

Color _statusColor(RecceBillStatus s) => switch (s) {
      RecceBillStatus.pending => AdinnColors.warning,
      RecceBillStatus.rejected => AdinnColors.redDark,
      RecceBillStatus.settling => AdinnColors.info,
      RecceBillStatus.settled => AdinnColors.success,
      RecceBillStatus.unknown => AdinnColors.muted,
    };

const _actionLabels = {
  'SUBMITTED': 'Submitted',
  'EDITED': 'Edited',
  'RESUBMITTED': 'Resubmitted',
  'REJECTED': 'Rejected',
  'APPROVED': 'Approved',
  'SETTLED': 'Settled',
};

class _HistoryTab extends StatelessWidget {
  const _HistoryTab();

  @override
  Widget build(BuildContext context) {
    final c = context.watch<RecceBillsController>();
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
              key: const ValueKey('bills-error'),
              padding: const EdgeInsets.all(12),
              margin: const EdgeInsets.only(bottom: 10),
              decoration: BoxDecoration(color: AdinnColors.redLight, borderRadius: BorderRadius.circular(12)),
              child: Row(children: [
                Expanded(child: Text('${context.ui('Could not load the bills.')} ${c.error}', style: const TextStyle(color: AdinnColors.redDark, fontWeight: FontWeight.w600, fontSize: 13))),
                TextButton(onPressed: c.load, child: Text(context.ui('Retry'))),
              ]),
            ),
          if (d != null) ...[
            Row(children: [
              Expanded(child: _MiniTotal(label: 'Pending Review', value: d.pending, color: AdinnColors.warning)),
              const SizedBox(width: 8),
              Expanded(child: _MiniTotal(label: 'Settled', value: d.settled, color: AdinnColors.success)),
              const SizedBox(width: 8),
              Expanded(child: _MiniTotal(label: 'Rejected', value: d.rejected, color: AdinnColors.redDark)),
            ]),
            const SizedBox(height: 12),
            if (d.bills.isEmpty)
              const Padding(padding: EdgeInsets.only(top: 40), child: EmptyState(icon: Icons.receipt_long_outlined, title: 'No bills yet', message: 'Bills you submit for this project appear here.'))
            else
              for (final b in d.bills) ...[_BillCard(key: ValueKey('bill-card-${b.id}'), bill: b), const SizedBox(height: 10)],
          ],
        ],
      ),
    );
  }
}

class _MiniTotal extends StatelessWidget {
  const _MiniTotal({required this.label, required this.value, required this.color});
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
          Text(context.uf('{0} bill(s)', [value.count]), style: const TextStyle(fontSize: 11, color: AdinnColors.muted)),
        ]),
      );
}

class _BillCard extends StatelessWidget {
  const _BillCard({super.key, required this.bill});
  final RecceBill bill;

  @override
  Widget build(BuildContext context) {
    final c = context.read<RecceBillsController>();
    final color = _statusColor(bill.status);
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
            Expanded(child: Text(bill.billNo, style: const TextStyle(fontWeight: FontWeight.w800))),
            Text(formatInr(bill.paise) ?? '-', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          ]),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const SizedBox(height: 4),
            Row(children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(20)),
                child: Text(context.ui(billStatusLabel(bill)), key: ValueKey('bill-status-${bill.id}'), style: TextStyle(color: color, fontSize: 11.5, fontWeight: FontWeight.w700)),
              ),
              if (bill.currentVersion > 1) ...[const SizedBox(width: 6), Text('V${bill.currentVersion}', style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700))],
            ]),
            if (bill.submittedAt != null) Text('${context.ui('Submitted')} ${fmtDateTime(bill.submittedAt!)}', style: const TextStyle(fontSize: 11.5, color: AdinnColors.muted)),
            if (bill.status == RecceBillStatus.rejected && bill.rejectionReason != null)
              Container(
                key: ValueKey('bill-reject-reason-${bill.id}'),
                margin: const EdgeInsets.only(top: 6),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(color: AdinnColors.redLight, borderRadius: BorderRadius.circular(8)),
                child: Text('${context.ui('Rejected')}${bill.rejectedBy != null ? ' · ${bill.rejectedBy}' : ''}: ${bill.rejectionReason}', style: const TextStyle(color: AdinnColors.redDark, fontSize: 12.5)),
              ),
          ]),
          children: [
            if (bill.description.isNotEmpty) Text(bill.description),
            const SizedBox(height: 6),
            _StoredFiles(bill: bill, files: bill.files, voice: bill.voice),
            if (bill.status == RecceBillStatus.settled && bill.approvedAt != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('${context.ui('Approved')}${bill.approvedBy != null ? ' · ${bill.approvedBy}' : ''} · ${fmtDateTime(bill.approvedAt!)}', style: const TextStyle(color: AdinnColors.success, fontSize: 12.5)),
              ),
            const SizedBox(height: 8),
            Text(context.ui('History'), style: const TextStyle(fontWeight: FontWeight.w700)),
            for (final e in bill.events.reversed)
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
            if (bill.versions.length > 1) ...[
              const SizedBox(height: 8),
              Text(context.ui('Versions'), style: const TextStyle(fontWeight: FontWeight.w700)),
              for (final v in bill.versions.reversed)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('V${v.version} · ${formatInr(v.paise) ?? '-'}${v.submittedAt != null ? ' · ${fmtDateTime(v.submittedAt!)}' : ''}', style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600)),
                    if (v.description.isNotEmpty) Text(v.description, style: const TextStyle(fontSize: 12.5)),
                    _StoredFiles(bill: bill, files: v.files, voice: v.voice),
                  ]),
                ),
            ],
            if (bill.editable) ...[
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.tonalIcon(
                  key: ValueKey('bill-edit-${bill.id}'),
                  onPressed: c.editing ? null : () => showEditBillSheet(context, c, bill),
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(context.ui(bill.status == RecceBillStatus.rejected ? 'Edit & Resubmit' : 'Edit Bill')),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Stored files of a bill (or one version): pictures / PDFs open in a viewer, voice notes play. Bytes are fetched on tap only.
class _StoredFiles extends StatelessWidget {
  const _StoredFiles({required this.bill, required this.files, required this.voice});
  final RecceBill bill;
  final List<BillFile> files;
  final List<BillFile> voice;

  @override
  Widget build(BuildContext context) {
    final c = context.read<RecceBillsController>();
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (files.isNotEmpty)
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final f in files)
            ActionChip(
              avatar: Icon(f.isPdf ? Icons.picture_as_pdf_outlined : Icons.image_outlined, size: 18),
              label: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 150), child: Text(f.name, overflow: TextOverflow.ellipsis)),
              onPressed: () => openBillFile(context, c, bill.id, f),
            ),
        ]),
      for (final v in voice)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: _AudioTile(label: v.name, load: () => _downloadToTemp(c, bill.id, v)),
        ),
    ]);
  }
}

Future<String> _downloadToTemp(RecceBillsController c, String billId, BillFile f) async {
  final bytes = await c.fileBytes(billId, f.id);
  final dir = await getTemporaryDirectory();
  final ext = f.name.contains('.') ? f.name.split('.').last : 'm4a';
  final file = File('${dir.path}${Platform.pathSeparator}bill_${f.id}.$ext');
  await file.writeAsBytes(bytes, flush: true);
  return file.path;
}

Future<void> openBillFile(BuildContext context, RecceBillsController c, String billId, BillFile f) async {
  try {
    final bytes = await c.fileBytes(billId, f.id);
    if (!context.mounted) return;
    await Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (ctx) => Scaffold(
        appBar: AppBar(title: Text(f.name)),
        body: f.isPdf
            ? PdfPreview(build: (_) async => bytes, canChangeOrientation: false, canChangePageFormat: false, canDebug: false)
            : InteractiveViewer(maxScale: 6, child: Center(child: Image.memory(bytes, errorBuilder: (_, _, _) => Text(ctx.ui('Could not open this file.'))))),
      ),
    ));
  } catch (e) {
    if (context.mounted) showSnack(context, context.ui('Could not open this file.'), error: true);
  }
}

/* ================================================================== edit / resubmit */

Future<void> showEditBillSheet(BuildContext context, RecceBillsController c, RecceBill bill) async {
  final saved = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (_) => ChangeNotifierProvider<RecceBillsController>.value(value: c, child: _EditBillSheet(bill: bill)),
  );
  if (saved == true && context.mounted) showSnack(context, context.ui(bill.status == RecceBillStatus.rejected ? 'Bill resubmitted' : 'Bill updated'));
}

class _EditBillSheet extends StatefulWidget {
  const _EditBillSheet({required this.bill});
  final RecceBill bill;

  @override
  State<_EditBillSheet> createState() => _EditBillSheetState();
}

class _EditBillSheetState extends State<_EditBillSheet> {
  late final _amount = TextEditingController(text: widget.bill.paise == null ? '' : (paiseToRupees(widget.bill.paise!)).toString());
  late final _desc = TextEditingController(text: widget.bill.description);
  late final Set<String> _keepFiles = {for (final f in widget.bill.files) f.id};
  late final Set<String> _keepVoice = {for (final f in widget.bill.voice) f.id};
  final List<LocalBillFile> _newFiles = [];
  final List<LocalBillFile> _newVoice = [];
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    _desc.dispose();
    super.dispose();
  }

  Future<void> _save(RecceBillsController c) async {
    final err = await c.edit(widget.bill,
        amount: _amount.text,
        description: _desc.text,
        keepFiles: _keepFiles.toList(),
        keepVoice: _keepVoice.toList(),
        newFiles: _newFiles,
        newVoice: _newVoice);
    if (!mounted) return;
    if (err == null) {
      Navigator.pop(context, true);
    } else {
      setState(() => _error = err);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.watch<RecceBillsController>();
    final b = widget.bill;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        children: [
          Text('${context.ui(b.status == RecceBillStatus.rejected ? 'Edit & Resubmit' : 'Edit Bill')} · ${b.billNo}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
          if (b.rejectionReason != null && b.status == RecceBillStatus.rejected)
            Padding(padding: const EdgeInsets.only(top: 6), child: Text('${context.ui('Reason')}: ${b.rejectionReason}', style: const TextStyle(color: AdinnColors.redDark))),
          const SizedBox(height: 12),
          Text('${context.ui('Attachments')} *', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: AdinnColors.muted)),
          for (final f in b.files)
            CheckboxListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              value: _keepFiles.contains(f.id),
              onChanged: c.editing ? null : (v) => setState(() => v == true ? _keepFiles.add(f.id) : _keepFiles.remove(f.id)),
              title: Text(f.name, maxLines: 1, overflow: TextOverflow.ellipsis),
              secondary: IconButton(icon: const Icon(Icons.visibility_outlined), onPressed: () => openBillFile(context, c, b.id, f)),
            ),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final f in _newFiles)
              InputChip(label: Text(f.name, overflow: TextOverflow.ellipsis), onDeleted: c.editing ? null : () => setState(() => _newFiles.remove(f))),
            ActionChip(
              avatar: const Icon(Icons.attach_file, size: 18),
              label: Text(context.ui('Add picture / PDF')),
              onPressed: c.editing
                  ? null
                  : () async {
                      final picked = await pickBillFiles(context);
                      if (!mounted) return;
                      setState(() => _newFiles.addAll(picked.where((f) => billFileExtensions.contains(f.extension))));
                    },
            ),
          ]),
          const SizedBox(height: 12),
          TextField(controller: _desc, enabled: !c.editing, minLines: 1, maxLines: 4, maxLength: 1000, decoration: InputDecoration(labelText: context.ui('Description (optional)'), counterText: '')),
          for (final v in b.voice)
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
            onAdd: (f) => setState(() => _newVoice.add(f)),
            onRemove: (f) => setState(() => _newVoice.remove(f)),
          ),
          TextField(
            key: const ValueKey('bill-edit-amount'),
            controller: _amount,
            enabled: !c.editing,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')), LengthLimitingTextInputFormatter(10)],
            decoration: InputDecoration(labelText: '${context.ui('Amount (₹)')} *', prefixText: '₹ '),
          ),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(context.ui(_error!), style: const TextStyle(color: AdinnColors.redDark, fontWeight: FontWeight.w600))),
          const SizedBox(height: 14),
          FilledButton(
            key: const ValueKey('bill-edit-save'),
            onPressed: c.editing ? null : () => _save(c),
            child: c.editing
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : Text(context.ui(b.status == RecceBillStatus.rejected ? 'Resubmit' : 'Save changes')),
          ),
        ],
      ),
    );
  }
}
