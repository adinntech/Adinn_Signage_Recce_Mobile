import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/common_widgets.dart';
import '../../../l10n/l10n.dart';
import '../data/recce_models.dart';
import '../data/shop_contact_controller.dart';
import 'recce_bills_screen.dart' show StoredAudioTile, VoiceNotesEditor;
import 'shop_directions.dart';

/// Shown INSTEAD of the shop's recce screens while the server says the contact of this shop is not confirmed yet ([ShopDetail.contactLocked]).
/// Only the basic shop details, the call button, the contact verification and the contact history are reachable; every recce panel
/// stays out of the tree (and the server refuses any recce write too).
class ShopContactGateScreen extends StatelessWidget {
  const ShopContactGateScreen({super.key, required this.detail, required this.contact, required this.onConfirmed, this.onHeld});
  final ShopDetail detail;
  final ShopContactController contact;

  /// Called after the server recorded "Yes": the caller reads the shop again (and starts the recce as before).
  final Future<void> Function() onConfirmed;

  /// Called after the server recorded "No" (shop on hold): the caller refreshes the shop list / dashboard.
  final VoidCallback? onHeld;

  @override
  Widget build(BuildContext context) {
    final d = detail;
    return Scaffold(
      appBar: AppBar(title: Text(d.shopName ?? d.siteCode, overflow: TextOverflow.ellipsis)),
      body: RefreshIndicator(
        onRefresh: () => contact.load(silent: true),
        child: ListenableBuilder(
          listenable: contact,
          builder: (context, _) => ListView(
            key: const ValueKey('contact-gate'),
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
            children: [
              ContactStatusBanner(state: contact.contact ?? d.contact),
              const SizedBox(height: 12),
              SectionCard(
                title: context.ui('Shop details'),
                icon: Icons.storefront_outlined,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  InfoRow(context.ui('Project'), '${d.project.code} · ${d.project.name}'),
                  InfoRow(context.ui('Shop ID'), d.siteCode),
                  InfoRow(context.ui('Owner'), d.contactPerson ?? '-'),
                  InfoRow(context.ui('Phone'), d.mobile ?? '-'),
                  InfoRow(context.ui('Address'), d.address.isEmpty ? '-' : d.address),
                ]),
              ),
              const SizedBox(height: 12),
              ShopDirectionsCard(detail: d),
              const SizedBox(height: 12),
              ShopContactVerificationCard(phone: d.mobile, contact: contact, onConfirmed: onConfirmed, onHeld: onHeld),
              const SizedBox(height: 12),
              ContactHistoryCard(contact: contact),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Contact verification required" / "On Hold" / "Contact Confirmed" line at the top of the gate screen.
class ContactStatusBanner extends StatelessWidget {
  const ContactStatusBanner({super.key, required this.state});
  final ShopContactState? state;

  @override
  Widget build(BuildContext context) {
    final s = state;
    if (s == null) return const SizedBox.shrink();
    final (color, icon, title) = s.onHold
        ? (AdinnColors.warning, Icons.pause_circle_outline, context.ui('On Hold'))
        : s.confirmed
            ? (AdinnColors.success, Icons.verified_outlined, context.ui('Contact Confirmed'))
            : s.reopened
                ? (AdinnColors.info, Icons.restart_alt, context.ui('Reopened — Contact Verification Required'))
                : (AdinnColors.info, Icons.phone_in_talk_outlined, context.ui('Contact verification required'));
    final reopened = s.reopened && !s.onHold && !s.confirmed;
    final sub = reopened
        ? [
            context.ui('The previous shop refusal has been reverted. Complete contact verification and proceed with normal Recce.'),
            if ((s.reopenReason ?? '').isNotEmpty) '${context.ui('Revert reason')}: ${s.reopenReason}',
          ].join('\n')
        : s.onHold
        ? [
            if (s.holdReasonLabel != null) context.ui(s.holdReasonLabel!),
            if (s.heldAt != null) context.uf('Held on {0}', [fmtDateTime(s.heldAt!)]),
          ].join(' · ')
        : s.confirmed
            ? ''
            : context.ui('Call the shop owner and confirm before starting the recce.');
    return Container(
      key: const ValueKey('contact-banner'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(12), border: Border.all(color: color.withValues(alpha: 0.4))),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: color),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontWeight: FontWeight.w800, color: color)),
            if (sub.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 2), child: Text(sub, style: const TextStyle(fontSize: 12.5, color: AdinnColors.ink))),
            if (s.attemptCount > 0)
              Padding(padding: const EdgeInsets.only(top: 2), child: Text(context.uf('{0} contact attempt(s)', [s.attemptCount]), style: const TextStyle(fontSize: 12, color: AdinnColors.muted))),
          ]),
        ),
      ]),
    );
  }
}

/// Call button, "Did the shop owner attend the call?" (nothing preselected), reason / remarks / voice for No, and the send button.
class ShopContactVerificationCard extends StatefulWidget {
  const ShopContactVerificationCard({super.key, required this.phone, required this.contact, required this.onConfirmed, this.onHeld});
  final String? phone;
  final ShopContactController contact;
  final Future<void> Function() onConfirmed;
  final VoidCallback? onHeld;

  @override
  State<ShopContactVerificationCard> createState() => _ShopContactVerificationCardState();
}

class _ShopContactVerificationCardState extends State<ShopContactVerificationCard> {
  final _remarks = TextEditingController();
  bool _finishing = false;

  @override
  void initState() {
    super.initState();
    _remarks.text = widget.contact.remarks;
  }

  @override
  void dispose() {
    _remarks.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final c = widget.contact;
    FocusScope.of(context).unfocus();
    final yes = c.attended == true;
    final ok = await c.submit();
    if (!mounted) return;
    if (!ok) {
      if (c.submitError != null) showSnack(context, context.ui(c.submitError!), error: true);
      return;
    }
    _remarks.clear();
    if (yes) {
      setState(() => _finishing = true);
      showSnack(context, context.ui('Contact confirmed. You can start the recce.'));
      try {
        await widget.onConfirmed();
      } finally {
        if (mounted) setState(() => _finishing = false);
      }
    } else {
      showSnack(context, context.ui('Shop put on hold. You can continue with your other shops.'));
      widget.onHeld?.call();
    }
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: widget.contact, builder: (context, _) => _card(context));

  Widget _card(BuildContext context) {
    final c = widget.contact;
    final state = c.contact;
    final phone = widget.phone?.trim() ?? '';
    if (c.view == null) {
      return SectionCard(
        title: context.ui('Shop Contact Verification'),
        icon: Icons.phone_in_talk_outlined,
        child: c.loadError != null
            ? Column(key: const ValueKey('contact-error'), crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(c.loadError!, style: const TextStyle(color: AdinnColors.redDark)),
                const SizedBox(height: 8),
                OutlinedButton.icon(onPressed: () => c.load(), icon: const Icon(Icons.refresh), label: Text(context.ui('Retry'))),
              ])
            : const Padding(padding: EdgeInsets.all(12), child: Center(child: CircularProgressIndicator(key: ValueKey('contact-loading')))),
      );
    }
    final busy = c.submitting || _finishing;
    return SectionCard(
      title: context.ui('Shop Contact Verification'),
      icon: Icons.phone_in_talk_outlined,
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        OutlinedButton.icon(
          key: const ValueKey('contact-call'),
          // Opening the dialer records nothing: the person confirms the outcome below.
          onPressed: phone.isEmpty ? null : () => dialNumber(context, phone),
          icon: const Icon(Icons.call),
          label: Text(phone.isEmpty ? context.ui('No phone number for this shop') : context.ui('Call Shop Owner')),
        ),
        const SizedBox(height: 12),
        if (state != null && state.onHold && !c.retryOpen)
          FilledButton.icon(
            key: const ValueKey('contact-retry'),
            onPressed: busy ? null : c.openRetry,
            icon: const Icon(Icons.replay),
            label: Text(context.ui('Retry Contact / Revisit Shop')),
          ),
        if (c.showQuestion) ..._question(context, c, busy),
      ]),
    );
  }

  List<Widget> _question(BuildContext context, ShopContactController c, bool busy) {
    final no = c.attended == false;
    final problem = c.validate();
    return [
      Text(context.ui('Did the shop owner attend the call?'), style: const TextStyle(fontWeight: FontWeight.w700)),
      const SizedBox(height: 6),
      Wrap(spacing: 8, children: [
        ChoiceChip(
          key: const ValueKey('contact-yes'),
          label: Text(context.ui('Yes')),
          selected: c.attended == true,
          onSelected: busy ? null : (_) => c.setAttended(true),
        ),
        ChoiceChip(
          key: const ValueKey('contact-no'),
          label: Text(context.ui('No')),
          selected: no,
          onSelected: busy ? null : (_) => c.setAttended(false),
        ),
      ]),
      if (no) ...[
        const SizedBox(height: 12),
        DropdownButtonFormField<String>(
          key: const ValueKey('contact-reason'),
          initialValue: c.activeReasonCode,
          isExpanded: true,
          decoration: InputDecoration(labelText: '${context.ui('Reason')} *'),
          hint: Text(context.ui('Choose the reason')),
          items: [
            for (final r in c.reasons) DropdownMenuItem(value: r.code, child: Text(context.ui(r.label), maxLines: 2, overflow: TextOverflow.ellipsis)),
          ],
          onChanged: busy ? null : c.setReason,
        ),
        const SizedBox(height: 10),
        TextField(
          key: const ValueKey('contact-remarks'),
          controller: _remarks,
          enabled: !busy,
          minLines: 2,
          maxLines: 4,
          maxLength: 1000,
          onChanged: c.setRemarks,
          decoration: InputDecoration(labelText: c.reason?.isOther == true ? '${context.ui('Remarks')} *' : context.ui('Remarks')),
        ),
        Text(context.ui('Voice remarks (optional)'), style: const TextStyle(fontSize: 12.5, color: AdinnColors.muted)),
        VoiceNotesEditor(
          files: c.voice,
          onAdd: c.addVoice,
          onRemove: c.removeVoice,
          enabled: !busy && c.voice.length < 3,
          allowPause: true,
          prefix: 'contact_voice',
        ),
      ],
      if (c.submitting && c.voice.isNotEmpty && no) ...[
        const SizedBox(height: 8),
        LinearProgressIndicator(key: const ValueKey('contact-progress'), value: c.progress > 0 ? c.progress : null),
      ],
      if (c.submitError != null) ...[
        const SizedBox(height: 8),
        Text(context.ui(c.submitError!), key: const ValueKey('contact-submit-error'), style: const TextStyle(color: AdinnColors.redDark, fontSize: 12.5)),
      ],
      const SizedBox(height: 12),
      Row(children: [
        if (c.retryOpen) ...[
          TextButton(onPressed: busy ? null : c.cancelRetry, child: Text(context.ui('Cancel'))),
          const SizedBox(width: 8),
        ],
        Expanded(
          child: FilledButton.icon(
            key: const ValueKey('contact-submit'),
            onPressed: busy || problem != null ? null : _send,
            icon: busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : Icon(c.attended == false ? Icons.pause_circle_outline : Icons.check_circle_outline),
            label: Text(
              context.ui(c.attended == false ? 'Submit & Hold Shop' : busy ? 'Confirming...' : 'Confirm & Continue'),
              maxLines: 2,
              textAlign: TextAlign.center,
            ),
          ),
        ),
      ]),
      if (problem != null && c.attended != null)
        Padding(padding: const EdgeInsets.only(top: 6), child: Text(context.ui(problem), style: const TextStyle(fontSize: 12, color: AdinnColors.muted))),
    ];
  }
}

/// Every contact attempt of the shop, oldest first (server history; never edited on the phone).
class ContactHistoryCard extends StatelessWidget {
  const ContactHistoryCard({super.key, required this.contact});
  final ShopContactController contact;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: contact,
      builder: (context, _) {
        final h = contact.history;
        return SectionCard(
          key: const ValueKey('contact-history'),
          title: context.ui('Contact History'),
          icon: Icons.history,
          child: h.isEmpty
              ? Text(context.ui('No contact attempts yet.'), style: const TextStyle(color: AdinnColors.muted))
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final a in h) _AttemptTile(attempt: a, contact: contact, last: identical(a, h.last)),
                ]),
        );
      },
    );
  }
}

class _AttemptTile extends StatelessWidget {
  const _AttemptTile({required this.attempt, required this.contact, required this.last});
  final ContactAttempt attempt;
  final ShopContactController contact;
  final bool last;

  @override
  Widget build(BuildContext context) {
    final a = attempt;
    final color = a.attended ? AdinnColors.success : AdinnColors.warning;
    final label = contactStatusLabels[a.newStatus] ?? a.newStatus;
    return Padding(
      key: ValueKey('contact-attempt-${a.attemptNo}'),
      padding: EdgeInsets.only(bottom: last ? 0 : 12),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Column(children: [
          CircleAvatar(radius: 12, backgroundColor: color, child: Text('${a.attemptNo}', style: const TextStyle(fontSize: 11, color: Colors.white, fontWeight: FontWeight.w700))),
        ]),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              '${context.uf('Attempt {0}', [a.attemptNo])}${a.createdAt != null ? ' – ${fmtDateTime(a.createdAt!)}' : ''}',
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            Text('${context.ui('Contact result')}: ${context.ui(a.attended ? 'Yes' : 'No')}', style: const TextStyle(fontSize: 12.5)),
            if (a.reasonLabel != null) Text('${context.ui('Reason')}: ${context.ui(a.reasonLabel!)}', style: const TextStyle(fontSize: 12.5)),
            if (a.remarks.isNotEmpty) Text('${context.ui('Remarks')}: ${a.remarks}', style: const TextStyle(fontSize: 12.5)),
            Text(
              '${context.ui('Status')}: ${context.ui(contactStatusLabels[a.previousStatus] ?? a.previousStatus)} → ${context.ui(label)}',
              style: TextStyle(fontSize: 12.5, color: color, fontWeight: FontWeight.w600),
            ),
            if (a.attended) Text(context.ui('Recce activities unlocked'), style: const TextStyle(fontSize: 12, color: AdinnColors.success)),
            Text(
              [if (a.by != null) a.by!, context.ui(a.userType == 'VENDOR' ? 'Vendor' : 'In-house')].join(' · '),
              style: const TextStyle(fontSize: 12, color: AdinnColors.muted),
            ),
            for (final v in a.voice)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: StoredAudioTile(label: v.name, load: () => _download(contact, a.id, v)),
              ),
          ]),
        ),
      ]),
    );
  }

  static Future<String> _download(ShopContactController c, String attemptId, ContactVoice v) async {
    final bytes = await c.voiceBytes(attemptId, v.id);
    final dir = await getTemporaryDirectory();
    final ext = v.name.contains('.') ? v.name.split('.').last : 'm4a';
    final file = File('${dir.path}${Platform.pathSeparator}contact_${v.id}.$ext');
    await file.writeAsBytes(bytes, flush: true);
    return file.path;
  }
}
