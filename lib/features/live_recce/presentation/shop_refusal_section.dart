import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_file_row.dart';
import '../../../core/widgets/common_widgets.dart';
import '../../../data/models/models.dart' show GeoFix;
import '../../../l10n/l10n.dart';
import '../data/recce_models.dart';
import '../data/shop_refusal_controller.dart';
import 'capture_flow.dart';
import 'recce_bills_screen.dart' show VoiceNotesEditor;

/// "Shop Refused" in the shop's bottom bar: shown only when the server says this login may refuse the shop now
/// ([ShopDetail.canRefuse]: contact confirmed, project started, recce not submitted, no active refusal).
class ShopRefusedButton extends StatelessWidget {
  const ShopRefusedButton({super.key, required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
        key: const Key('open_refusal'),
        style: OutlinedButton.styleFrom(
          foregroundColor: AdinnColors.redDark,
          side: const BorderSide(color: AdinnColors.red),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
        ),
        onPressed: onPressed,
        icon: const Icon(Icons.block),
        label: Text(context.ui('SHOP REFUSED'), textAlign: TextAlign.center, maxLines: 2, overflow: TextOverflow.ellipsis),
      );
}

/// The proof of a physical visit to a shop whose owner refused the board: a rear-camera photo with its own fresh GPS fix (never the
/// shop's or the project's Start location), a reason, optional remarks and voice notes. The server checks everything again.
class ShopRefusalScreen extends StatefulWidget {
  const ShopRefusalScreen({super.key, required this.detail, required this.controller, this.onSubmitted});
  final ShopDetail detail;
  final ShopRefusalController controller;

  /// Called after the server recorded the refusal (the caller reads the shop and the lists again).
  final Future<void> Function()? onSubmitted;

  @override
  State<ShopRefusalScreen> createState() => _ShopRefusalScreenState();
}

class _ShopRefusalScreenState extends State<ShopRefusalScreen> {
  final _remarks = TextEditingController();
  bool _capturing = false;

  ShopRefusalController get c => widget.controller;

  @override
  void initState() {
    super.initState();
    _remarks.text = c.remarks;
  }

  @override
  void dispose() {
    _remarks.dispose();
    super.dispose();
  }

  Future<void> _capture() async {
    if (_capturing || c.submitting) return;
    setState(() => _capturing = true);
    try {
      // Rear camera only, fresh GPS read just before the shutter, preview with Retake / OK. Never the gallery.
      final shot = await captureGeoPhoto(context, label: context.ui('Shop visit proof'));
      if (shot == null || !mounted) return;
      c.setPhoto(RefusalPhoto(path: shot.path, lat: shot.lat, lng: shot.lng, accuracy: shot.accuracy, capturedAt: shot.capturedAt, gpsAt: shot.gpsAt ?? shot.capturedAt));
    } finally {
      if (mounted) setState(() => _capturing = false);
    }
  }

  Future<void> _send() async {
    FocusScope.of(context).unfocus();
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.ui('Submit shop refusal?')),
        content: Text(ctx.ui('The recce of this shop stops here. Client Servicing or Recce Operations will verify the visit proof.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.ui('Cancel'))),
          FilledButton(key: const Key('refusal-confirm'), onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.ui('Submit'))),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    final ok = await c.submit();
    if (!mounted) return;
    if (!ok) {
      if (c.submitError != null) showSnack(context, context.ui(c.submitError!), error: true);
      return;
    }
    showSnack(context, context.ui('Shop refusal sent for verification.'));
    await widget.onSubmitted?.call();
    if (mounted) Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final d = widget.detail;
    return Scaffold(
      appBar: AppBar(title: Text(context.ui('Shop Refused'))),
      body: ListenableBuilder(
        listenable: c,
        builder: (context, _) {
          final busy = c.submitting || _capturing;
          final problem = c.validate();
          final p = c.photo;
          return ListView(
            key: const ValueKey('refusal-form'),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              Text('${d.shopName ?? d.siteCode} · ${d.siteCode}', style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              Text('${d.project.code} · ${d.project.name}', style: const TextStyle(color: AdinnColors.muted, fontSize: 12.5)),
              const SizedBox(height: 12),
              SectionCard(
                title: context.ui('Shop photo (visit proof)'),
                icon: Icons.photo_camera_outlined,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (p != null) ...[
                    ClipRRect(borderRadius: BorderRadius.circular(10), child: SizedBox(height: 200, child: AppFileRow.image(null, p.path, fit: BoxFit.cover))),
                    const SizedBox(height: 8),
                    Text('${context.ui('Latitude')} ${p.lat.toStringAsFixed(6)} · ${context.ui('Longitude')} ${p.lng.toStringAsFixed(6)}', style: const TextStyle(fontSize: 12.5)),
                    Text('${context.ui('Accuracy')} ±${p.accuracy.toStringAsFixed(0)} m · ${fmtDateTime(p.capturedAt)}', style: const TextStyle(fontSize: 12.5)),
                    if (p.accuracy > gpsAccuracyLimitM)
                      Text(context.ui('Weak GPS: the reviewer will see the accuracy.'), style: const TextStyle(fontSize: 12, color: AdinnColors.warning)),
                    if (d.lat != null && d.lng != null)
                      Text(
                        context.uf('About {0} m from the shop location (straight line)', [GeoFix.distanceMetres(p.lat, p.lng, d.lat!, d.lng!).round()]),
                        key: const ValueKey('refusal-distance'),
                        style: const TextStyle(fontSize: 12, color: AdinnColors.muted),
                      ),
                    const SizedBox(height: 8),
                  ] else
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(context.ui('Take a photo of the shop with the rear camera. Location is read at the moment of the photo.'), style: const TextStyle(fontSize: 12.5, color: AdinnColors.muted)),
                    ),
                  OutlinedButton.icon(
                    key: const ValueKey('refusal-camera'),
                    onPressed: busy ? null : _capture,
                    icon: _capturing ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.photo_camera),
                    label: Text(context.ui(p == null ? 'Take Photo' : 'Retake Photo')),
                  ),
                ]),
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: context.ui('Reason'),
                icon: Icons.notes_outlined,
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  DropdownButtonFormField<String>(
                    key: const ValueKey('refusal-reason'),
                    initialValue: c.reason?.code,
                    isExpanded: true,
                    decoration: InputDecoration(labelText: '${context.ui('Description')} *'),
                    hint: Text(context.ui('Choose the reason')),
                    items: [
                      for (final r in c.reasons) DropdownMenuItem(value: r.code, child: Text(context.ui(r.label), maxLines: 2, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: busy ? null : c.setReason,
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    key: const ValueKey('refusal-remarks'),
                    controller: _remarks,
                    enabled: !busy,
                    minLines: 2,
                    maxLines: 4,
                    maxLength: 1000,
                    onChanged: c.setRemarks,
                    decoration: InputDecoration(labelText: c.reason?.isOther == true ? '${context.ui('Remarks')} *' : context.ui('Remarks')),
                  ),
                  Text(context.ui('Voice note (optional)'), style: const TextStyle(fontSize: 12.5, color: AdinnColors.muted)),
                  VoiceNotesEditor(
                    files: c.voice,
                    onAdd: c.addVoice,
                    onRemove: c.removeVoice,
                    enabled: !busy && c.voice.length < 3,
                    allowPause: true,
                    prefix: 'refusal_voice',
                  ),
                ]),
              ),
              if (c.submitting) ...[
                const SizedBox(height: 8),
                LinearProgressIndicator(key: const ValueKey('refusal-progress'), value: c.progress > 0 ? c.progress : null),
              ],
              if (c.submitError != null) ...[
                const SizedBox(height: 8),
                Text(context.ui(c.submitError!), key: const ValueKey('refusal-error'), style: const TextStyle(color: AdinnColors.redDark, fontSize: 12.5)),
              ],
              const SizedBox(height: 16),
              FilledButton.icon(
                key: const ValueKey('refusal-submit'),
                style: FilledButton.styleFrom(backgroundColor: AdinnColors.red, padding: const EdgeInsets.symmetric(vertical: 14)),
                onPressed: busy || problem != null ? null : _send,
                icon: c.submitting ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.send),
                label: Text(context.ui('Submit Refusal')),
              ),
              if (problem != null)
                Padding(padding: const EdgeInsets.only(top: 6), child: Text(context.ui(problem), style: const TextStyle(fontSize: 12, color: AdinnColors.muted))),
            ],
          );
        },
      ),
    );
  }
}

/// Refusal status of the shop below the shop details: pending review / approved / not accepted (with the reviewer's reason), or the
/// reverted note. Nothing is shown for a shop that was never refused.
/// Shown instead of the "Shop Refused" button once signage media was saved for the shop (the server decides: `blockedReason`).
class RefusalUnavailableNote extends StatelessWidget {
  const RefusalUnavailableNote({super.key, required this.state});
  final ShopRefusalState? state;

  @override
  Widget build(BuildContext context) {
    if (state?.blockedReason != 'MEDIA_ADDED') return const SizedBox.shrink();
    return Padding(
      key: const Key('refusal_unavailable_note'),
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.info_outline, size: 16, color: AdinnColors.warning),
        const SizedBox(width: 6),
        Expanded(child: Text(context.ui('Shop refusal is unavailable while active signage media exists.'), style: const TextStyle(fontSize: 12.5))),
      ]),
    );
  }
}

/// The top banner of a live shop while its refusal is the current workflow state (see [refusalBannerOf]); it takes the place of the
/// recce status banner, which would otherwise show a false "waiting for Business Team approval" (2026-12-26). The team is the role
/// the server stored for that very decision; an unknown role shows no team.
class RefusalTopBanner extends StatelessWidget {
  const RefusalTopBanner({super.key, required this.kind, this.team});
  final RefusalBannerKind kind;
  final String? team;

  @override
  Widget build(BuildContext context) {
    final (color, icon, plain, withTeam) = switch (kind) {
      RefusalBannerKind.pending => (AdinnColors.warning, Icons.hourglass_top, 'Shop Refusal Waiting for Review', null),
      RefusalBannerKind.approved => (AdinnColors.success, Icons.check_circle, 'Shop Refusal Approved', 'Shop Refusal Approved by {0}'),
      RefusalBannerKind.rejected => (AdinnColors.red, Icons.cancel, 'Shop Refusal Rejected', 'Shop Refusal Rejected by {0}'),
      RefusalBannerKind.reverted => (AdinnColors.warning, Icons.undo, 'Shop Refusal Reverted', 'Shop Refusal Reverted by {0}'),
    };
    final t = team;
    final title = t == null || withTeam == null ? context.ui(plain) : context.uf(withTeam, [context.ui(t)]);
    return Container(
      key: ValueKey('refusal-banner-${kind.name}'),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(children: [
        Icon(icon, color: color),
        const SizedBox(width: 8),
        Expanded(child: Text(title, style: TextStyle(color: color, fontWeight: FontWeight.w800))),
      ]),
    );
  }
}

/// [RefusalTopBanner] for [d], or null when the normal recce banner should show.
Widget? refusalTopBannerFor(ShopDetail? d) {
  if (d == null) return null;
  final b = refusalBannerOf(d.refusal, d.version);
  return b == null ? null : RefusalTopBanner(kind: b.kind, team: b.team);
}

class RefusalStatusCard extends StatelessWidget {
  const RefusalStatusCard({super.key, required this.state});
  final ShopRefusalState? state;

  @override
  Widget build(BuildContext context) {
    final s = state;
    if (s == null || s.status == null) return const SizedBox.shrink();
    final (color, icon) = s.pending
        ? (AdinnColors.warning, Icons.hourglass_top)
        : s.approved
            ? (AdinnColors.redDark, Icons.block)
            : s.rejected
                ? (AdinnColors.muted, Icons.cancel_outlined)
                : (AdinnColors.info, Icons.restart_alt);
    final lines = <String>[
      if (s.reasonLabel != null && !s.reverted) '${context.ui('Reason')}: ${context.ui(s.reasonLabel!)}',
      if (s.submittedAt != null && !s.reverted) context.uf('Submitted on {0}', [fmtDateTime(s.submittedAt!)]),
      if (s.pending) context.ui('Waiting for Client Servicing or Recce Operations to verify the visit proof. The recce of this shop is paused.'),
      if (s.approved) context.ui('The shop is closed as refused. No recce is needed for this shop.'),
      if (s.rejected) ...[
        context.ui('The refusal was not accepted. Continue the normal recce of this shop.'),
        if ((s.rejectionReason ?? '').isNotEmpty) '${context.ui('Reviewer reason')}: ${s.rejectionReason}',
      ],
      if (s.reverted) ...[
        context.ui('The previous shop refusal has been reverted. Complete contact verification and proceed with normal Recce.'),
        if ((s.reopenReason ?? '').isNotEmpty) '${context.ui('Revert reason')}: ${s.reopenReason}',
      ],
    ];
    return Container(
      key: const ValueKey('refusal-status'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(12), border: Border.all(color: color.withValues(alpha: 0.4))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: color),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(context.ui(s.reverted ? 'Reopened for Recce' : s.label), style: TextStyle(fontWeight: FontWeight.w800, color: color)),
            for (final l in lines) Padding(padding: const EdgeInsets.only(top: 2), child: Text(l, style: const TextStyle(fontSize: 12.5, color: AdinnColors.ink))),
          ]),
        ),
      ]),
    );
  }
}
