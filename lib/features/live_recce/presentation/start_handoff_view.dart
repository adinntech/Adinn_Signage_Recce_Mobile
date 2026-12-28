import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../l10n/l10n.dart';
import '../data/start_handoff.dart';

/// Inline loader of a Start: the Start button itself shows a small spinner and "Starting..." while the request (and the hand-over to
/// live tracking) is on its way. Same button, same place, same colours; it cannot be tapped again. The rest of the screen is untouched.
/// (The state machine behind it, [StartHandoff], is unchanged.)
class StartHandoffLoader extends StatelessWidget {
  const StartHandoffLoader({super.key, required this.phase, this.kind = HandoffKind.start});

  final StartPhase phase;
  final HandoffKind kind;

  @override
  Widget build(BuildContext context) {
    final end = kind == HandoffKind.end;
    final done = phase == StartPhase.trackingActive;
    final text = end ? (done ? 'Ended' : 'Ending...') : (done ? 'Started' : 'Starting...');
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Semantics(
        key: ValueKey('${kind.name}-handoff-loader'),
        liveRegion: true,
        label: context.ui(text),
        child: InlineLoadingButton(label: text, done: done, labelKey: ValueKey('${kind.name}-handoff-title')),
      ),
    );
  }
}

/// A filled button that shows "[spinner] label" in place of its normal content. It keeps the normal (enabled) colours, is not tappable
/// and keeps the size of an ordinary button.
class InlineLoadingButton extends StatelessWidget {
  const InlineLoadingButton({super.key, required this.label, this.done = false, this.labelKey});

  final String label;
  final bool done;
  final Key? labelKey;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return FilledButton.icon(
      onPressed: null,
      style: FilledButton.styleFrom(disabledBackgroundColor: cs.primary, disabledForegroundColor: cs.onPrimary),
      icon: done
          ? const Icon(Icons.check, size: 18)
          : SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, valueColor: AlwaysStoppedAnimation<Color>(cs.onPrimary))),
      label: Text(context.ui(label), key: labelKey),
    );
  }
}

/// Failure / timeout / unknown status of a Start, with the only safe next step for each.
class StartHandoffError extends StatelessWidget {
  const StartHandoffError({super.key, required this.phase, required this.message, required this.onRetry, required this.onCheck, required this.onDismiss, this.kind = HandoffKind.start});

  final StartPhase phase;
  final HandoffKind kind;
  final String? message;
  final VoidCallback onRetry, onCheck, onDismiss;

  @override
  Widget build(BuildContext context) {
    final unknown = phase == StartPhase.startStatusUnknown;
    final (title, body) = kind == HandoffKind.end
        ? switch (phase) {
            StartPhase.startTimeout => ('End not confirmed', 'The server did not answer in time and your project is still started. You can try again safely.'),
            StartPhase.startStatusUnknown => ('Could not confirm the End', 'We could not reach the server to check whether your project ended. Check your internet, then check the status.'),
            _ => ('Could not end the project', message ?? 'Something went wrong. Please try again.'),
          }
        : switch (phase) {
      StartPhase.startTimeout => ('Start not confirmed', 'The server did not answer in time and your project is not started yet. You can try again safely.'),
      StartPhase.startStatusUnknown => ('Could not confirm the start', 'We could not reach the server to check whether your project started. Check your internet, then check the status.'),
      _ => ('Could not start the project', message ?? 'Something went wrong. Please try again.'),
    };
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Semantics(
        key: ValueKey('${kind.name}-handoff-error'),
        liveRegion: true,
        child: Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: AdinnColors.red.withValues(alpha: 0.06),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: AdinnColors.red.withValues(alpha: 0.35)),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Row(children: [
              const Icon(Icons.error_outline, color: AdinnColors.red),
              const SizedBox(width: 10),
              Expanded(child: Text(context.ui(title), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15))),
            ]),
            const SizedBox(height: 6),
            Text(context.ui(body), key: ValueKey('${kind.name}-handoff-message'), style: const TextStyle(fontSize: 13)),
            const SizedBox(height: 12),
            Row(children: [
              TextButton(key: ValueKey('${kind.name}-handoff-dismiss'), onPressed: onDismiss, child: Text(context.ui('Close'))),
              const Spacer(),
              // Unknown: never offer a new Start before the server state is known.
              unknown
                  ? FilledButton.icon(key: ValueKey('${kind.name}-handoff-check'), onPressed: onCheck, icon: const Icon(Icons.refresh), label: Text(context.ui('Check status')))
                  : FilledButton.icon(key: ValueKey('${kind.name}-handoff-retry'), onPressed: onRetry, icon: const Icon(Icons.replay), label: Text(context.ui('Retry'))),
            ]),
          ]),
        ),
      ),
    );
  }
}
