import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../data/services/location_service.dart';
import '../../../l10n/l10n.dart';
import '../data/end_all_signout.dart';
import '../data/live_services.dart';

/// Replaces the old "Cannot Logout / OK" dialog: lists the running projects and offers "End All & Sign Out" (see [EndAllSignOut]).
Future<void> showEndAllSignOutDialog(BuildContext context) {
  final services = context.read<LiveServices>();
  final location = context.read<LocationService>();
  return showEndAllFlowDialog(context, EndAllSignOut(lifecycle: services.lifecycle, location: location, signOut: services.signOut));
}

/// The dialog for an already built flow (the real dialog widget; also used by the widget tests).
Future<void> showEndAllFlowDialog(BuildContext context, EndAllSignOut flow) => showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => _EndAllDialog(flow: flow),
    );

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

  Widget _icon(EndItemState s) => switch (s) {
        EndItemState.ended => const Icon(Icons.check_circle, color: Colors.green, size: 20),
        EndItemState.failed => const Icon(Icons.error, color: Colors.red, size: 20),
        EndItemState.ending => const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)),
        EndItemState.waiting => const Icon(Icons.radio_button_unchecked, size: 20),
      };

  @override
  Widget build(BuildContext context) {
    final busy = f.busy;
    final phase = f.phase;
    final locFailed = phase == EndAllPhase.locationFailed;
    final running = f.lifecycle.activeProjects;
    final shown = f.items.isNotEmpty ? f.items : [for (final p in running) EndAllItem(p.projectId, p.projectCode.isEmpty ? p.projectId : p.projectCode)];
    final title = locFailed ? 'Location Required' : 'Active Project Sessions';
    final text = switch (phase) {
      EndAllPhase.loadingSessions => 'Checking your active projects...',
      EndAllPhase.capturingLocation => 'Capturing your current location...',
      EndAllPhase.ending => 'Ending active projects...',
      EndAllPhase.signingOut => 'Signing out...',
      EndAllPhase.endFailed => f.message ?? 'Some projects could not be ended. You are still signed in. Retry to end the remaining projects.',
      EndAllPhase.locationFailed => 'Your current GPS location is required to end all active project sessions and sign out.',
      _ => 'You have active project sessions. End all active projects before signing out.',
    };
    return PopScope(
      canPop: false,
      child: AlertDialog(
        title: Text(context.ui(title)),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(context.ui(text), key: const ValueKey('endall-text')),
              if (locFailed && f.message != null) ...[const SizedBox(height: 8), Text(context.ui(f.message!), key: const ValueKey('endall-location-reason'), style: const TextStyle(fontWeight: FontWeight.w600))],
              if (_openedSettings && locFailed) ...[const SizedBox(height: 8), Text(context.ui('Back from settings? Press Retry Location to read a new GPS location.'))],
              const SizedBox(height: 12),
              Text(context.uf('{0} active project(s)', [shown.length]), style: const TextStyle(fontWeight: FontWeight.w700)),
              const SizedBox(height: 6),
              for (final i in shown)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    _icon(i.state),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text(i.label, key: ValueKey('endall-item-${i.projectId}')),
                        if (i.state == EndItemState.failed && i.error != null) Text(i.error!, style: const TextStyle(color: Colors.red, fontSize: 12)),
                      ]),
                    ),
                  ]),
                ),
            ]),
          ),
        ),
        actions: busy
            ? const []
            : [
                TextButton(key: const ValueKey('endall-cancel'), onPressed: () => Navigator.pop(context), child: Text(context.ui('Cancel'))),
                if (locFailed) ...[
                  OutlinedButton(key: const ValueKey('endall-retry-location'), onPressed: _go, child: Text(context.ui('Retry Location'))),
                  FilledButton(key: const ValueKey('endall-enable-gps'), onPressed: _enable, child: Text(context.ui('Enable GPS'))),
                ] else
                  FilledButton(key: const ValueKey('endall-go'), onPressed: _go, child: Text(context.ui(_started ? 'Retry' : 'End All & Sign Out'))),
              ],
      ),
    );
  }
}
