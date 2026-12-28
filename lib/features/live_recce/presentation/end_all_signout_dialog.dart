import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/theme/app_theme.dart';
import '../../../data/services/location_service.dart';
import '../../../l10n/l10n.dart';
import '../data/end_all_signout.dart';
import '../data/live_services.dart';

/// Replaces the old "Cannot Logout / OK" dialog: lists the running projects and offers "End All Projects & Sign Out" (see
/// [EndAllSignOut]).
Future<void> showEndAllSignOutDialog(BuildContext context) {
  final services = context.read<LiveServices>();
  final location = context.read<LocationService>();
  late final EndAllSignOut flow;
  // The dialog closes as soon as the server confirmed the sign out; the bounded local cleanup that follows never keeps it open.
  flow = EndAllSignOut(lifecycle: services.lifecycle, location: location, signOut: () => services.signOut(onServerLogout: flow.serverLoggedOut));
  return showEndAllFlowDialog(context, flow);
}

/// The dialog for an already built flow (the real dialog widget; also used by the widget tests).
Future<void> showEndAllFlowDialog(BuildContext context, EndAllSignOut flow) => showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _EndAllDialog(flow: flow),
    );

/// The four visible stages of the ONE dialog (the container never closes and reopens between them).
enum _Stage { confirmation, checking, ending, completed, failed }

class _EndAllDialog extends StatefulWidget {
  const _EndAllDialog({required this.flow});
  final EndAllSignOut flow;
  @override
  State<_EndAllDialog> createState() => _EndAllDialogState();
}

class _EndAllDialogState extends State<_EndAllDialog> with WidgetsBindingObserver {
  var _started = false;
  var _closed = false;
  var _openedSettings = false;

  EndAllSignOut get f => widget.flow;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    f.addListener(_changed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    f.removeListener(_changed);
    f.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    if (f.phase == EndAllPhase.done) {
      if (_closed) return; // later notifications must never pop a second route
      _closed = true;
      Navigator.of(context, rootNavigator: true).pop(); // pop() directly: PopScope(canPop:false) would make maybePop() refuse
      return;
    }
    setState(() {});
  }

  /// Back from Android settings: nothing is started by itself. The person presses Retry Location, which reads a NEW fix.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _openedSettings && mounted) {
      _openedSettings = false;
      setState(() {});
    }
  }

  Future<void> _go() {
    _started = true;
    return f.run();
  }

  Future<void> _enable() async {
    final opened = await f.enableGps();
    _openedSettings = opened && (f.issue == null || f.issue == LocationIssue.serviceDisabled || f.issue == LocationIssue.permissionDeniedForever);
    if (mounted) setState(() {});
  }

  _Stage get _stage => switch (f.phase) {
        EndAllPhase.idle => _Stage.confirmation,
        EndAllPhase.loadingSessions || EndAllPhase.capturingLocation => _Stage.checking,
        EndAllPhase.ending => _Stage.ending,
        EndAllPhase.signingOut || EndAllPhase.done => _Stage.completed,
        EndAllPhase.locationFailed || EndAllPhase.endFailed => _Stage.failed,
      };

  List<EndAllItem> get _shown {
    if (f.items.isNotEmpty) return f.items;
    return [for (final p in f.lifecycle.activeProjects) EndAllItem(p.projectId, p.projectCode.isEmpty ? p.projectId : p.projectCode)];
  }

  @override
  Widget build(BuildContext context) {
    final stage = _stage;
    final busy = f.busy;
    final shown = _shown;
    final locFailed = f.phase == EndAllPhase.locationFailed;
    final ended = shown.where((i) => i.state == EndItemState.ended).length;

    final (IconData icon, Color tone, bool spin) = switch (stage) {
      _Stage.confirmation => (Icons.logout_rounded, AdinnColors.red, false),
      _Stage.checking => (f.phase == EndAllPhase.capturingLocation ? Icons.my_location_rounded : Icons.search_rounded, AdinnColors.red, true),
      _Stage.ending => (Icons.settings_rounded, AdinnColors.red, true),
      _Stage.completed => (Icons.check_rounded, Colors.green.shade700, false),
      _Stage.failed => (locFailed ? Icons.location_off_rounded : Icons.error_outline_rounded, AdinnColors.red, false),
    };
    final title = switch (stage) {
      _Stage.confirmation => 'End All Projects & Sign Out',
      _Stage.checking => 'Processing Sign Out',
      _Stage.ending => 'Ending Active Projects',
      _Stage.completed => 'Projects Ended Successfully',
      _Stage.failed => locFailed ? 'Location Required' : 'Sign Out Not Completed',
    };
    final text = switch (f.phase) {
      EndAllPhase.idle => 'You have active project sessions. End all active projects before signing out.',
      EndAllPhase.loadingSessions => 'Verifying your active project sessions.',
      EndAllPhase.capturingLocation => 'Capturing your current location...',
      EndAllPhase.ending => 'Please wait while we complete your project sessions.',
      EndAllPhase.signingOut || EndAllPhase.done => 'All active project sessions have been ended. Signing you out...',
      EndAllPhase.endFailed => f.message ?? 'Some projects could not be ended. You are still signed in. Retry to end the remaining projects.',
      EndAllPhase.locationFailed => 'Your current GPS location is required to end all active project sessions and sign out.',
    };

    return PopScope(
      canPop: false,
      child: Dialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.white,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Align(
                alignment: Alignment.topRight,
                child: SizedBox(
                  height: 32,
                  child: busy || stage == _Stage.completed
                      ? null
                      : IconButton(key: const ValueKey('endall-close'), padding: EdgeInsets.zero, icon: const Icon(Icons.close), onPressed: () => Navigator.pop(context)),
                ),
              ),
              Center(child: _Badge(icon: icon, tone: tone, spin: spin)),
              const SizedBox(height: 14),
              Text(context.ui(title), key: const ValueKey('endall-title'), textAlign: TextAlign.center, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
              const SizedBox(height: 6),
              Text(context.ui(text), key: const ValueKey('endall-text'), textAlign: TextAlign.center, style: const TextStyle(color: AdinnColors.muted, height: 1.35)),
              if (locFailed && f.message != null) ...[
                const SizedBox(height: 8),
                Text(context.ui(f.message!), key: const ValueKey('endall-location-reason'), textAlign: TextAlign.center, style: const TextStyle(fontWeight: FontWeight.w600)),
              ],
              if (_openedSettings && locFailed) ...[
                const SizedBox(height: 8),
                Text(context.ui('Back from settings? Press Retry Location to read a new GPS location.'), textAlign: TextAlign.center),
              ],
              const SizedBox(height: 16),
              if (stage == _Stage.confirmation)
                _Summary(count: shown.length, ids: [for (final i in shown) i.label])
              else ...[
                _Steps(stage: stage, ended: ended, total: shown.length),
                const SizedBox(height: 12),
                if (stage == _Stage.ending || stage == _Stage.completed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 10),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                      Text(context.uf('{0} of {1} ended', [ended, shown.length]), key: const ValueKey('endall-progress-text'), style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
                      const SizedBox(height: 4),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(key: const ValueKey('endall-progress'), minHeight: 6, value: shown.isEmpty ? 1 : ended / shown.length, color: Colors.green.shade600, backgroundColor: const Color(0xFFEDEFF2)),
                      ),
                    ]),
                  ),
                for (final i in shown) Padding(padding: const EdgeInsets.only(bottom: 8), child: _ProjectRow(item: i, checking: stage == _Stage.checking)),
              ],
              const SizedBox(height: 8),
              if (!busy && stage != _Stage.completed) _actions(context, locFailed),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _actions(BuildContext context, bool locFailed) {
    final outline = OutlinedButton.styleFrom(foregroundColor: AdinnColors.red, side: const BorderSide(color: AdinnColors.red), minimumSize: const Size(0, 48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)));
    final filled = FilledButton.styleFrom(backgroundColor: AdinnColors.red, minimumSize: const Size(0, 48), shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)));
    if (locFailed) {
      return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        FilledButton.icon(key: const ValueKey('endall-enable-gps'), style: filled, onPressed: _enable, icon: const Icon(Icons.location_on_outlined), label: Text(context.ui('Enable GPS'))),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: OutlinedButton(key: const ValueKey('endall-cancel'), style: outline, onPressed: () => Navigator.pop(context), child: Text(context.ui('Cancel')))),
          const SizedBox(width: 10),
          Expanded(child: OutlinedButton(key: const ValueKey('endall-retry-location'), style: outline, onPressed: _go, child: Text(context.ui('Retry Location')))),
        ]),
      ]);
    }
    return Row(children: [
      Expanded(flex: 2, child: OutlinedButton(key: const ValueKey('endall-cancel'), style: outline, onPressed: () => Navigator.pop(context), child: Text(context.ui('Cancel')))),
      const SizedBox(width: 10),
      Expanded(
        flex: 3,
        child: FilledButton.icon(
          key: const ValueKey('endall-go'),
          style: filled,
          onPressed: _go,
          icon: Icon(_started ? Icons.refresh : Icons.logout_rounded, size: 20),
          label: FittedBox(child: Text(context.ui(_started ? 'Retry' : 'End All Projects & Sign Out'))),
        ),
      ),
    ]);
  }
}

/// Round icon badge; a red arc turns around it while work is running.
class _Badge extends StatefulWidget {
  const _Badge({required this.icon, required this.tone, required this.spin});
  final IconData icon;
  final Color tone;
  final bool spin;
  @override
  State<_Badge> createState() => _BadgeState();
}

class _BadgeState extends State<_Badge> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(vsync: this, duration: const Duration(milliseconds: 1100));

  @override
  void initState() {
    super.initState();
    if (widget.spin) _c.repeat();
  }

  @override
  void didUpdateWidget(_Badge old) {
    super.didUpdateWidget(old);
    if (widget.spin && !_c.isAnimating) _c.repeat();
    if (!widget.spin && _c.isAnimating) _c.stop();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SizedBox(
        width: 76,
        height: 76,
        child: Stack(alignment: Alignment.center, children: [
          Container(width: 68, height: 68, decoration: BoxDecoration(shape: BoxShape.circle, color: widget.tone.withValues(alpha: 0.10))),
          if (widget.spin) RotationTransition(turns: _c, child: SizedBox(width: 76, height: 76, child: CircularProgressIndicator(value: 0.3, strokeWidth: 3, color: widget.tone))),
          AnimatedSwitcher(duration: const Duration(milliseconds: 200), child: Icon(widget.icon, key: ValueKey(widget.icon), color: widget.tone, size: 32)),
        ]),
      );
}

/// Stage 1: how many projects are running and which.
class _Summary extends StatelessWidget {
  const _Summary({required this.count, required this.ids});
  final int count;
  final List<String> ids;
  @override
  Widget build(BuildContext context) {
    Widget tile(IconData icon, String label, String value, Key key) => Expanded(
          child: Row(children: [
            CircleAvatar(radius: 18, backgroundColor: AdinnColors.red.withValues(alpha: 0.10), child: Icon(icon, size: 18, color: AdinnColors.red)),
            const SizedBox(width: 10),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(context.ui(label), style: const TextStyle(fontSize: 12, color: AdinnColors.muted)),
                Text(value, key: key, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w800)),
              ]),
            ),
          ]),
        );
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: const Color(0xFFF7F8FA), borderRadius: BorderRadius.circular(14), border: Border.all(color: const Color(0xFFEDEFF2))),
      child: IntrinsicHeight(
        child: Row(children: [
          tile(Icons.layers_outlined, 'Active Projects', '$count', const ValueKey('endall-count')),
          const VerticalDivider(width: 20),
          tile(Icons.folder_outlined, 'Project(s)', ids.join(', '), const ValueKey('endall-ids')),
        ]),
      ),
    );
  }
}

/// Three progress steps: Checking active projects -> Ending active projects -> Signing out.
class _Steps extends StatelessWidget {
  const _Steps({required this.stage, required this.ended, required this.total});
  final _Stage stage;
  final int ended, total;
  @override
  Widget build(BuildContext context) {
    final at = switch (stage) { _Stage.checking => 0, _Stage.ending => 1, _Stage.completed => 2, _ => -1 };
    Widget step(int n, String doing, String done) {
      final state = stage == _Stage.failed ? (n == 0 ? 1 : 0) : (n < at ? 2 : n == at ? 1 : 0); // 0 waiting, 1 current, 2 done
      final dot = switch (state) {
        2 => Icon(Icons.check_circle, color: Colors.green.shade600, size: 22),
        1 => const Icon(Icons.radio_button_checked, color: AdinnColors.red, size: 22),
        _ => const Icon(Icons.radio_button_unchecked, color: Color(0xFFB8BEC7), size: 22),
      };
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(children: [
          dot,
          const SizedBox(width: 10),
          Expanded(child: Text(context.ui(state == 2 ? done : doing), key: ValueKey('endall-step-$n'), style: TextStyle(fontWeight: state == 1 ? FontWeight.w700 : FontWeight.w500, color: state == 0 ? AdinnColors.muted : null))),
        ]),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      step(0, 'Checking active projects', 'Active projects checked'),
      step(1, 'Ending active projects', context.uf('Active projects ended ({0})', [ended])),
      step(2, 'Signing out...', 'Signed out'),
    ]);
  }
}

/// One project with its own state (waiting / ending / ended / failed and why).
class _ProjectRow extends StatelessWidget {
  const _ProjectRow({required this.item, required this.checking});
  final EndAllItem item;
  final bool checking;
  @override
  Widget build(BuildContext context) {
    final (String label, Color fg, Color bg, Widget lead) = switch (item.state) {
      EndItemState.ended => ('Ended', Colors.green.shade800, Colors.green.shade50, Icon(Icons.check_circle, size: 16, color: Colors.green.shade700)),
      EndItemState.failed => ('Failed', AdinnColors.red, AdinnColors.red.withValues(alpha: 0.08), const Icon(Icons.warning_amber_rounded, size: 16, color: AdinnColors.red)),
      EndItemState.ending => ('Ending...', AdinnColors.red, AdinnColors.red.withValues(alpha: 0.08), const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: AdinnColors.red))),
      EndItemState.waiting => (checking ? 'Checking...' : 'Waiting', AdinnColors.muted, const Color(0xFFF1F2F4), const Icon(Icons.schedule, size: 16, color: AdinnColors.muted)),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: const Color(0xFFF7F8FA), borderRadius: BorderRadius.circular(12), border: Border.all(color: item.state == EndItemState.failed ? AdinnColors.red.withValues(alpha: 0.4) : const Color(0xFFEDEFF2))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          const Icon(Icons.folder_outlined, size: 20, color: AdinnColors.red),
          const SizedBox(width: 10),
          Expanded(child: Text(item.label, key: ValueKey('endall-item-${item.projectId}'), style: const TextStyle(fontWeight: FontWeight.w700))),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [lead, const SizedBox(width: 6), Text(context.ui(label), key: ValueKey('endall-state-${item.projectId}'), style: TextStyle(fontSize: 12, color: fg, fontWeight: FontWeight.w600))]),
          ),
        ]),
        if (item.state == EndItemState.failed && item.error != null)
          Padding(padding: const EdgeInsets.only(top: 6, left: 30), child: Text(context.ui(item.error!), style: const TextStyle(color: AdinnColors.red, fontSize: 12))),
      ]),
    );
  }
}
