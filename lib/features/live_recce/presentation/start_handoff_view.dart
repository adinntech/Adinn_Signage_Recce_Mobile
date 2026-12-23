import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../l10n/l10n.dart';
import '../data/start_handoff.dart';

/// Skeleton Handoff Loader: takes the place of the Start bar while a Start is on its way. Only the Start bar is replaced; the rest
/// of the shop list stays usable (read only, as before Start).
class StartHandoffLoader extends StatelessWidget {
  const StartHandoffLoader({super.key, required this.phase, this.kind = HandoffKind.start});

  final StartPhase phase;
  final HandoffKind kind;

  @override
  Widget build(BuildContext context) {
    final end = kind == HandoffKind.end;
    final (title, body) = end
        ? switch (phase) {
            StartPhase.startConfirmed => ('Project ended', 'The server confirmed your End.'),
            StartPhase.trackingInitializing => ('Stopping live tracking...', 'Your project is ended. Stopping location tracking for this project.'),
            StartPhase.trackingActive => ('Project ended', 'Live tracking for this project is off.'),
            _ => ('Ending your project...', 'Reading your final location and confirming the End with the server. Please wait.'),
          }
        : switch (phase) {
      StartPhase.startConfirmed => ('Project started', 'The server confirmed your start.'),
      StartPhase.trackingInitializing => ('Starting live tracking...', 'Your project is started. Turning on location tracking.'),
      StartPhase.trackingActive => ('Live tracking is on', 'You can work on your shops.'),
      _ => ('Starting your project...', 'Reading your location and confirming the start with the server. Please wait.'),
    };
    final done = phase == StartPhase.trackingActive;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Semantics(
        key: ValueKey('${kind.name}-handoff-loader'),
        liveRegion: true,
        label: '${context.ui(title)} ${context.ui(body)}',
        child: ExcludeSemantics(
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: done ? AdinnColors.success.withValues(alpha: 0.5) : Colors.black12),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                done
                    ? const Icon(Icons.check_circle, color: AdinnColors.success, size: 22)
                    : const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2.4)),
                const SizedBox(width: 10),
                Expanded(child: Text(context.ui(title), key: ValueKey('${kind.name}-handoff-title'), style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15))),
              ]),
              const SizedBox(height: 6),
              Text(context.ui(body), style: const TextStyle(fontSize: 12.5, color: AdinnColors.muted)),
              const SizedBox(height: 12),
              if (!done) ...[
                ClipRRect(borderRadius: BorderRadius.circular(4), child: const LinearProgressIndicator(minHeight: 4)),
                const SizedBox(height: 12),
                const _Skeleton(width: double.infinity, height: 40),
                const SizedBox(height: 8),
                const Row(children: [Expanded(child: _Skeleton(width: double.infinity, height: 12)), SizedBox(width: 40)]),
              ],
            ]),
          ),
        ),
      ),
    );
  }
}

class _Skeleton extends StatelessWidget {
  const _Skeleton({required this.width, required this.height});
  final double width, height;
  @override
  Widget build(BuildContext context) => Container(width: width, height: height, decoration: BoxDecoration(color: const Color(0xFFE9ECF1), borderRadius: BorderRadius.circular(8)));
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
