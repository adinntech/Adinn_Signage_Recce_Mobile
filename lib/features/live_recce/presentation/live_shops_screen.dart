import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/common_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../live_auth/domain/auth_models.dart' show LiveRole;
import '../../live_auth/presentation/live_auth_controller.dart';
import 'battery_prompt.dart';
import '../data/chat_controller.dart';
import '../data/dashboard_controller.dart';
import '../data/notifications_controller.dart';
import '../data/project_lifecycle_controller.dart';
import '../data/start_handoff.dart';
import 'start_handoff_view.dart';
import '../data/travel_controller.dart';
import '../data/travel_models.dart';
import 'travel_screens.dart';
import '../data/tracking_controller.dart';
import '../data/tracking_health.dart';
import 'tracking_status_screen.dart';
import 'project_loading.dart';
import '../data/project_lifecycle_models.dart';
import '../data/upload_queue.dart';
import '../../../data/services/location_service.dart';
import '../data/recce_controllers.dart';
import '../data/recce_models.dart';
import '../bridge/live_saran_shop_screen.dart';
import '../data/live_services.dart';
import 'live_shop_screen.dart';
import 'excess_screens.dart';
import 'live_widgets.dart';
import 'recce_returns_screen.dart' show openProjectReturns;
import 'suspense_widgets.dart';

/// Opens one shop; [tab] is one of [ShopTab] (a notification about a message opens the Chat tab). Null: the shop opens on the step
/// the person is at (see [LiveShopScreen.initialTab]).
void openShop(BuildContext context, String siteId, {int? tab, bool rework = false}) {
  // No tab asked for: the shop opens on the shop detail / board screens fed with the live data. A tab (a notification about a
  // message or a review) opens the classic tabbed screen.
  Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => tab == null ? LiveSaranShopScreen(siteId: siteId, openRework: rework) : LiveShopScreen(siteId: siteId, initialTab: tab)));
}

/// Assigned Shops: search + status filter chips. Optionally limited to one project.
class LiveShopsScreen extends StatefulWidget {
  const LiveShopsScreen({super.key, this.projectId, this.title = 'Assigned shops', this.initialFilter = ShopFilter.all});

  final String? projectId;
  final String title;
  final ShopFilter initialFilter;

  @override
  State<LiveShopsScreen> createState() => _LiveShopsScreenState();
}

class _LiveShopsScreenState extends State<LiveShopsScreen> {
  final _search = TextEditingController();
  late ShopFilter _filter = widget.initialFilter;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadSuspense();
      _loadLifecycle();
    });
  }

  @override
  void didUpdateWidget(LiveShopsScreen old) {
    super.didUpdateWidget(old);
    // After the frame: the read notifies listeners, which must not happen while this widget is being built.
    if (old.projectId != widget.projectId) {
      _endHandoff.reset();
      _handoff.reset(); // a Start pending for the old project never paints over the new one
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _loadSuspense();
        _loadLifecycle();
      });
    }
  }

  Future<void> _loadLifecycle() async {
    final id = widget.projectId;
    if (!mounted || id == null || id.isEmpty) return;
    _askedOf = context.read<ProjectLifecycleController?>();
    final travel = isInHouseTravelUser(context) ? context.read<TravelController>().load(id) : null;
    final sw = Stopwatch()..start();
    await Future.wait([
      ?context.read<ProjectLifecycleController?>()?.load(id).whenComplete(() => _debugTiming('lifecycle', sw)),
      ?travel?.whenComplete(() => _debugTiming('travel', sw)),
    ]);
  }

  /// Debug builds only: how long each read took (no ids, tokens or coordinates).
  void _debugTiming(String what, Stopwatch sw) {
    assert(() {
      debugPrint('[project-load] $what ${sw.elapsedMilliseconds} ms');
      return true;
    }());
  }

  /// In-house login on one project: its suspense is read when the screen opens and on pull-to-refresh (never on a rebuild).
  bool _showsSuspense(BuildContext context) {
    final id = widget.projectId;
    if (id == null || id.isEmpty) return false;
    final role = context.read<LiveAuthController?>()?.user?.role;
    final dash = context.read<FieldDashboardController?>();
    return role == LiveRole.recceExecutive && dash != null && dash.canSeeSuspense;
  }

  Future<void> _loadSuspense() async {
    if (!mounted || !_showsSuspense(context)) return;
    await context.read<FieldDashboardController>().loadProject(widget.projectId!);
  }

  /// One refresh at a time: a pull while one runs joins it (no second set of requests).
  Future<void>? _refreshing;
  Future<void> _refresh(ShopListController list) => _refreshing ??= _runRefresh(list);
  Future<void> _runRefresh(ShopListController list) async {
    setState(() {});
    try {
      await Future.wait([list.load(), _loadSuspense(), _loadLifecycle()]);
    } finally {
      _refreshing = null;
      if (mounted) setState(() {});
    }
  }

  /// A project screen is ready when its shops AND its lifecycle state (Start / End) are known. Until then placeholders are shown
  /// instead of a Start or End that might be wrong. Screens without a project (all shops) or without the live lifecycle are ready
  /// with their shop list.
  bool _ready(ShopListController list) {
    if (_refreshing != null) return false;
    if (!list.loaded && list.loading) return false;
    final lc = _lc(context, watch: true);
    final id = widget.projectId;
    if (lc == null || id == null) return true;
    if (lc.of(id) == null && !lc.loading(id) && lc.error(id) == null && !identical(_askedOf, lc)) {
      // Nothing known, nothing asked yet from THIS controller (e.g. a new sign in under the same screen): ask once now.
      _askedOf = lc;
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadLifecycle());
    }
    return lc.of(id) != null;
  }
  Object? _askedOf;

  /// Lifecycle could not be read and nothing is known yet: retry, never a guessed Start / End.
  bool _lifecycleFailed() {
    final lc = _lc(context);
    final id = widget.projectId;
    return lc != null && id != null && lc.of(id) == null && !lc.loading(id) && lc.error(id) != null;
  }

  /// Project Suspense: the six figures of THIS project only (never the overall amount, never another project's).
  Widget? _suspenseHeader(BuildContext context) {
    if (!_showsSuspense(context)) return null;
    final dash = context.watch<FieldDashboardController>();
    final id = widget.projectId!;
    final p = dash.projectSuspense(id);
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: SuspenseSection(
        key: ValueKey('project-suspense-$id'),
        title: 'Project Suspense',
        mainLabel: 'Project Outstanding Suspense',
        totals: p?.totals,
        loading: dash.projectSuspenseLoading(id),
        error: dash.projectSuspenseError(id),
        onRetry: _loadSuspense,
        allocations: p?.allocations ?? const [],
        submittedBills: p?.submittedBills,
        excessPaise: p?.excessPaise,
        showExcess: p != null,
        onExcessTap: p == null ? null : () => openProjectExcess(context, p, widget.title),
        action: _moneyActions(context, id, p),
      ),
    );
  }

  /// Submit Bills, then Return Amount below it (with the server's pending-return figure, if any). In-house only.
  Widget? _moneyActions(BuildContext context, String projectId, ProjectSuspense? p) {
    final bills = _submitBillsButton(context, projectId);
    if (bills == null) return null;
    final pendingCount = p?.pendingReturnCount ?? 0;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, mainAxisSize: MainAxisSize.min, children: [
      bills,
      const SizedBox(height: 8),
      OutlinedButton.icon(
        key: const ValueKey('open-return-amount'),
        onPressed: () async {
          await openProjectReturns(context, projectId, widget.title);
          if (mounted) _loadSuspense();
        },
        icon: const Icon(Icons.currency_rupee),
        label: Text(context.ui('Return Amount')),
      ),
      if (pendingCount > 0)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(
            context.uf('{0} return(s) pending review · {1}', [pendingCount, formatInr(p?.pendingReturnPaise) ?? '-']),
            key: const ValueKey('pending-return-note'),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 12, color: AdinnColors.warning, fontWeight: FontWeight.w600),
          ),
        ),
    ]);
  }

  /// In-house only (same gate as the suspense header). The bills screen re-reads the project suspense and dashboard after a
  /// submit / edit; nothing is recalculated on the phone.
  Widget? _submitBillsButton(BuildContext context, String projectId) {
    final live = context.read<LiveServices?>();
    if (live == null) return null;
    return OutlinedButton.icon(
      key: const ValueKey('open-submit-bills'),
      onPressed: () async {
        await openProjectBills(context, projectId, widget.title);
        if (mounted) _loadSuspense();
      },
      icon: const Icon(Icons.receipt_long_outlined),
      label: Text(context.ui('Submit Bills')),
    );
  }


  /// The controller only exists on the live path and only for a screen opened on one project.
  ProjectLifecycleController? _lc(BuildContext context, {bool watch = false}) {
    if (widget.projectId == null || widget.projectId!.isEmpty) return null;
    return watch ? context.watch<ProjectLifecycleController?>() : context.read<ProjectLifecycleController?>();
  }

  void _say(String text, {SnackBarAction? action}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text), action: action));
  }

  /// Skeleton Handoff Loader state of the Start on this screen (display only; the server decides).
  final _handoff = StartHandoff();

  /// Reads the project from the server after a lost Start answer: true = started, false = not started, null = could not read.
  Future<bool?> _reconcile(String id) async {
    final lc = _lc(context);
    if (lc == null) return null;
    final tc = isInHouseTravelUser(context) ? context.read<TravelController>() : null;
    await lc.load(id);
    if (lc.of(id)?.started == true) {
      if (tc != null) unawaited(tc.load(id));
      return true;
    }
    return lc.error(id) == null ? false : null;
  }

  /// Null when this build has no device tracking (nothing to wait for).
  bool Function()? _trackingProbe(String id) {
    final t = context.read<TrackingController?>();
    if (t == null) return null;
    return () => mounted && t.tracking && t.activeProjectIds.contains(id);
  }

  Future<void> _runHandoff(String id, Future<StartSubmit> Function() submit, {required bool Function() lost, required String? Function() error, bool alreadySubmitting = false}) =>
      _handoff.run(
        submit: submit,
        lostAnswer: lost,
        reconcile: () => _reconcile(id),
        trackingActive: _trackingProbe(id),
        errorText: error,
        alreadySubmitting: alreadySubmitting,
      );

  /// In-house login: the travel mode is asked first (Cancel starts nothing). A vendor keeps the plain Start below.
  Future<void> _startInHouse(TravelController tc) async {
    final id = widget.projectId!;
    _handoff.selecting();
    final choice = await showTravelModeDialog(context);
    if (!mounted) return;
    if (choice == null) return _handoff.reset();
    final mode = choice.mode;
    final location = context.read<LocationService>();
    if (!choice.odometer) {
      // Loader shows at once, before the GPS fix and the request.
      return _runHandoff(id, () async => await tc.start(id, mode, location) ? StartSubmit.ok : StartSubmit.failed,
          lost: () => tc.lostAnswer(id), error: () => tc.error(id) == null ? null : context.ui(tc.error(id)!));
    }
    // With Bike: the odometer screen captures and sends the Start itself and shows its own progress and errors.
    _handoff.reset();
    final ok = await openStartBikeTravel(context, tc, id, (ev) => tc.start(id, mode, location, evidence: ev));
    if (!mounted) return;
    if (ok) {
      await _runHandoff(id, () async => StartSubmit.ok, lost: () => false, error: () => null);
    } else if (tc.lostAnswer(id)) {
      // Left the odometer screen after an unclear answer: read the server before anything else is offered.
      await _runHandoff(id, () async => StartSubmit.failed, lost: () => true, error: () => null);
    }
  }

  Future<void> _start() async {
    if (_handoff.inFlight || _endHandoff.inFlight) return; // double tap / second entry while a Start or an End is on its way
    final lc = _lc(context);
    if (lc == null) return;
    final id = widget.projectId!;
    _handoff.submitting(); // immediate feedback, also while the battery check runs
    final notifyOk = await ensureTrackingNotifications(context);
    if (!mounted) return;
    if (!notifyOk) {
      _handoff.reset();
      _say(context.ui('Allow notifications to start the project.'));
      return;
    }
    final batteryOk = await ensureBatteryUnrestricted(context);
    if (!mounted) return;
    if (!batteryOk) {
      _handoff.reset();
      _say(context.ui('Allow unrestricted battery use to start the project.'));
      return;
    }
    if (isInHouseTravelUser(context)) return _startInHouse(context.read<TravelController>());
    final location = context.read<LocationService>();
    await _runHandoff(id, () async => await lc.start(id, location) ? StartSubmit.ok : StartSubmit.failed,
        lost: () => lc.lostAnswer(id), error: () => lc.error(id), alreadySubmitting: true);
  }

  /// Retry after START_FAILED / START_TIMEOUT. The controllers keep the idempotency key of a lost answer, so a server that already
  /// started the project answers with that session (no second session).
  void _retryStart() {
    _handoff.reset();
    unawaited(_start());
  }

  void _checkStartStatus() {
    final id = widget.projectId;
    if (id == null) return;
    unawaited(_handoff.check(reconcile: () => _reconcile(id), trackingActive: _trackingProbe(id)));
  }

  Future<bool> _confirm(String title, String body, String yes) async =>
      await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(context.ui('Cancel'))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(yes)),
          ],
        ),
      ) ??
      false;

  /// Skeleton Handoff Loader of the End / Complete & End (same machine and widgets as the Start loader).
  final _endHandoff = StartHandoff(kind: HandoffKind.end);

  /// After a lost End answer: true = the server says the session is no longer running, false = still started, null = unreadable.
  Future<bool?> _reconcileEnd(String id) async {
    final lc = _lc(context);
    if (lc == null) return null;
    final tc = isInHouseTravelUser(context) ? context.read<TravelController>() : null;
    await lc.load(id);
    if (lc.error(id) != null) return null;
    final ended = lc.of(id)?.started == false;
    if (ended && tc != null) unawaited(tc.load(id));
    return ended;
  }

  /// Null when this build has no device tracking. Otherwise: tracking of this project has stopped on the phone.
  bool Function()? _trackingStoppedProbe(String id) {
    final t = context.read<TrackingController?>();
    if (t == null) return null;
    return () => mounted && !t.activeProjectIds.contains(id);
  }

  Future<void> _runEnd(String id, Future<StartSubmit> Function() submit, {required bool Function() lost, required String? Function() error}) => _endHandoff.run(
        submit: submit,
        lostAnswer: lost,
        reconcile: () => _reconcileEnd(id),
        trackingActive: _trackingStoppedProbe(id),
        errorText: error,
      );

  Future<void> _bottomAction(ProjectLifecycle p) async {
    if (_endHandoff.inFlight || _handoff.inFlight) return; // double tap, or a Start still on its way
    final lc = _lc(context);
    if (lc == null) return;
    final id = widget.projectId!;
    final waiting = context.read<UploadQueue?>()?.totalPending ?? 0;
    final complete = p.bottomAction == 'COMPLETE_END';
    if (complete && waiting > 0) {
      // Never complete with photos still on the phone: they must reach the server first.
      _say(context.uf('{0} photo(s) are still uploading. Wait until they finish, then complete.', [waiting]));
      return;
    }
    final tc = isInHouseTravelUser(context) ? context.read<TravelController>() : null;
    final travel = tc?.of(id);
    final viaTravel = tc != null && travel?.record != null;
    _endHandoff.selecting(); // END_CONFIRMATION: the End button is disabled while the dialog is open
    if (viaTravel && complete) {
      // Started with the bike, or any bike journey recorded: Complete & End also asks whether return bike travel is still pending.
      final offer = travel!.offersReturnChoice;
      final r = await showCompleteEndDialog(context,
          body: context.ui('All your shops are submitted. This closes the project for you; it cannot be started again.'), bikeCapable: offer);
      if (!mounted) return;
      if (!r.ok) return _endHandoff.reset();
      await _endThroughTravel(tc, travel, complete: true, returnPending: offer ? r.returnPending : null);
      return;
    }
    final ok = await _confirm(
      context.ui(complete ? 'Complete & End' : 'End'),
      complete
          ? context.ui('All your shops are submitted. This closes the project for you; it cannot be started again.')
          : waiting > 0
              ? context.uf('End this project session? Live tracking for this project will stop and your shops become read only until you press Start again. {0} photo(s) are still waiting to upload; they stay on this phone and upload later.', [waiting])
              : context.ui('End this project session? Live tracking for this project will stop and your shops become read only until you press Start again. Nothing is deleted.'),
      context.ui(complete ? 'Complete & End' : 'End'),
    );
    if (!mounted) return;
    if (!ok) return _endHandoff.reset();
    if (viaTravel) {
      await _endThroughTravel(tc, travel!, complete: false);
      return;
    }
    final location = context.read<LocationService>();
    await _runEnd(id, () async => await (complete ? lc.completeAndEnd(id, location: location) : lc.end(id, location: location)) ? StartSubmit.ok : StartSubmit.failed,
        lost: () => lc.lostAnswer(id), error: () => lc.error(id));
  }

  /// End / Complete & End of an in-house session that has a travel record: an open bike journey needs the End Bike Travel evidence.
  Future<void> _endThroughTravel(TravelController tc, TravelState travel, {required bool complete, bool? returnPending}) async {
    final id = widget.projectId!;
    final location = context.read<LocationService>();
    final open = travel.activeJourney;
    if (open == null) {
      return _runEnd(id, () async => await tc.end(id, location, complete: complete, returnTravelPending: returnPending) ? StartSubmit.ok : StartSubmit.failed,
          lost: () => tc.lostAnswer(id), error: () => tc.error(id) == null ? null : context.ui(tc.error(id)!));
    }
    // The End Bike Travel screen captures and sends the End itself and shows its own progress and errors.
    _endHandoff.reset();
    final ok = await openEndBikeTravel(context, tc, id, open, (ev) => tc.end(id, location, evidence: ev, complete: complete, returnTravelPending: returnPending), action: complete ? 'complete-end' : 'end');
    if (!mounted) return;
    if (ok) {
      await _runEnd(id, () async => StartSubmit.ok, lost: () => false, error: () => null);
    } else if (tc.lostAnswer(id)) {
      await _runEnd(id, () async => StartSubmit.failed, lost: () => true, error: () => null);
    }
  }

  /// Retry after END_FAILED / END_TIMEOUT: back through the normal confirmation (the controllers keep the key of a lost answer).
  void _retryEnd() {
    _endHandoff.reset();
    final p = _lc(context)?.of(widget.projectId);
    if (p != null && p.bottomAction != null) unawaited(_bottomAction(p));
  }

  void _checkEndStatus() {
    final id = widget.projectId;
    if (id == null) return;
    unawaited(_endHandoff.check(reconcile: () => _reconcileEnd(id), trackingActive: _trackingStoppedProbe(id)));
  }

  String _clock(DateTime t) => MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(t));

  /// Final location of the last End as this phone sent it: kept apart from the End itself (End never waits for GPS).
  String? _endLocationText(String? outcome) => switch (outcome) {
        null => null,
        'SENT' => context.ui('Final location: sent with the End'),
        'GPS_DISABLED' => context.ui('Final location: not available (GPS off)'),
        'PERMISSION_DENIED' => context.ui('Final location: not available (permission denied)'),
        'TIMEOUT' => context.ui('Final location: not available (no GPS fix in time)'),
        _ => context.ui('Final location: not available'),
      };
  /// Top of the shop list: the project state of this login and the Start button (filled while it can be started, an outlined
  /// "Started" once the session is active).
  Widget? _startBar(BuildContext context) {
    final lc = _lc(context, watch: true);
    final id = widget.projectId;
    if (lc == null || id == null) return null;
    final p = lc.of(id);
    if (p == null) return null; // not known yet (or an older server): the screen stays as it was
    return ListenableBuilder(
      listenable: Listenable.merge([_handoff, _endHandoff]),
      builder: (context, _) {
        // While an End is on its way the End button (bottom bar) shows the inline loader; this bar keeps its normal content.
        if (_endHandoff.showsError) {
          return StartHandoffError(kind: HandoffKind.end, phase: _endHandoff.phase, message: _endHandoff.message, onRetry: _retryEnd, onCheck: _checkEndStatus, onDismiss: _endHandoff.reset);
        }
        if (_handoff.showsLoader) return StartHandoffLoader(phase: _handoff.phase);
        if (_handoff.showsError) {
          return StartHandoffError(phase: _handoff.phase, message: _handoff.message, onRetry: _retryStart, onCheck: _checkStartStatus, onDismiss: _handoff.reset);
        }
        return _startBarBody(context, lc, id, p);
      },
    );
  }

  Widget _startBarBody(BuildContext context, ProjectLifecycleController lc, String id, ProjectLifecycle p) {
    // Disabled (no spinner) while the travel mode sheet is open; the spinner is only for a call that is really running.
    final busy = lc.busy(id) || _handoff.inFlight || _endHandoff.inFlight;
    final spinning = lc.busy(id);
    final label = p.completed ? 'Completed' : p.started ? 'Started' : 'Start';
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: AdinnColors.muted);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (p.canStart || busy)
          FilledButton.icon(
            key: const ValueKey('project-start'),
            onPressed: busy || !p.canStart ? null : _start,
            icon: spinning ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.play_arrow),
            label: Text(context.ui('Start')),
          )
        else
          OutlinedButton.icon(
            key: const ValueKey('project-started'),
            onPressed: null,
            icon: Icon(p.completed ? Icons.verified_outlined : Icons.check_circle_outline),
            label: Text(context.ui(label)),
          ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            p.completed
                ? context.ui('Completed. Shops are read only.')
                : p.started
                    ? context.ui(p.rework ? 'Started. Only the items sent back for rework can be corrected.' : 'Started. You can work on your shops.')
                    : context.ui(p.rework ? 'Rework required. Press Start to correct the items sent back.' : 'Press Start to begin. Shops are read only until you start.'),
            key: const ValueKey('project-start-note'),
            textAlign: TextAlign.center,
            style: style,
          ),
        ),
        if (p.started) _TrackingStatus(startedAt: p.startedAt, lastFixAt: p.lastFixAt),
        if (p.ended && p.endedAt != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(context.uf('Ended at {0}', [_clock(p.endedAt!)]), key: const ValueKey('project-ended-at'), textAlign: TextAlign.center, style: style),
          ),
        if (p.ended && _endLocationText(lc.endLocationOutcome(id)) != null)
          Text(_endLocationText(lc.endLocationOutcome(id))!, key: const ValueKey('project-end-location'), textAlign: TextAlign.center, style: style),
        if (p.counts.assigned == 0 && p.counts.unclaimed > 0)
          Padding(padding: const EdgeInsets.only(top: 2), child: Text(context.ui('No shop is assigned to you individually yet. Working on a shop assigns it to you.'), textAlign: TextAlign.center, style: style)),
      ]),
    );
  }

  /// Bottom action: disabled before Start; End while any shop is not finished; Complete & End when the SERVER says every assigned shop is.
  Widget? _bottomBar(BuildContext context) {
    final lc = _lc(context, watch: true);
    final id = widget.projectId;
    if (lc == null || id == null) return null;
    final p = lc.of(id);
    if (_refreshing != null || (p == null && !_lifecycleFailed())) return const ActionBarSkeleton();
    if (p == null) return null; // read failed: the Retry is in the list; no End is guessed
    final spinning = lc.busy(id);
    final complete = p.bottomAction == 'COMPLETE_END';
    final text = p.completed ? 'Completed' : complete ? 'Complete & End' : 'End';
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: ListenableBuilder(
          listenable: Listenable.merge([_handoff, _endHandoff]),
          builder: (context, _) => FilledButton(
          key: const ValueKey('project-end'),
          // Loading keeps the normal button colours (disabled only so it cannot be tapped twice).
          style: _endHandoff.showsLoader || (spinning && p.started)
              ? FilledButton.styleFrom(disabledBackgroundColor: Theme.of(context).colorScheme.primary, disabledForegroundColor: Theme.of(context).colorScheme.onPrimary)
              : null,
          // Disabled while an End (or a Start) is on its way: one End request only.
          onPressed: spinning || _endHandoff.inFlight || _handoff.inFlight || p.bottomAction == null ? null : () => _bottomAction(p),
          child: _endHandoff.showsLoader || (spinning && p.started)
              ? _EndLoading(done: _endHandoff.phase == StartPhase.trackingActive)
              : spinning ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : Text(context.ui(text)),
        ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _handoff.dispose();
    _endHandoff.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final list = context.watch<ShopListController>();
    context.watch<ChatHub>(); // the unread counts on the rows
    context.watch<NotificationsController>();
    final scoped = widget.projectId == null ? list.shops : list.shops.where((s) => s.projectId == widget.projectId).toList();
    final shown = list.filtered(query: _search.text, filter: _filter, projectId: widget.projectId);
    final ready = _ready(list);
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      bottomNavigationBar: _bottomBar(context),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
            child: TextField(
              controller: _search,
              inputFormatters: [LengthLimitingTextInputFormatter(60)],
              onChanged: (_) => setState(() {}),
              decoration: InputDecoration(
                hintText: 'Search shop, code or address',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _search.text.isEmpty
                    ? null
                    : IconButton(icon: const Icon(Icons.close), onPressed: () => setState(_search.clear)),
              ),
            ),
          ),
          SizedBox(
            height: 48,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
              children: [
                for (final f in ShopFilter.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(ready ? '${f.label} (${scoped.where(f.matchesShop).length})' : f.label),
                      selected: _filter == f,
                      onSelected: (_) => setState(() => _filter = f),
                    ),
                  ),
              ],
            ),
          ),
          if (_refreshing != null) const RefreshStrip(),
          Expanded(child: _body(list, shown, ready)),
        ],
      ),
    );
  }

  Widget _body(ShopListController list, List<ShopSummary> shown, bool ready) {
    if (!list.loaded && list.error != null && _refreshing == null) return ErrorRetry(message: list.error!, onRetry: list.load);
    if (_lifecycleFailed() && _refreshing == null && list.loaded) {
      final lc = _lc(context)!;
      return ErrorRetry(message: lc.error(widget.projectId!)!, onRetry: _loadLifecycle);
    }
    if (!ready) {
      // Pull-to-refresh stays usable on the placeholders (it joins the refresh already running).
      return RefreshIndicator.noSpinner(
        onRefresh: () => _refresh(list),
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: const [ShopListSkeleton()]),
      );
    }
    final suspense = _suspenseHeader(context);
    final start = _startBar(context);
    final travelCard = widget.projectId != null && isInHouseTravelUser(context) ? TravelCard(projectId: widget.projectId!) : null;
    final tops = <Widget>[?start, ?travelCard, ?suspense];
    final header = tops.isEmpty ? null : (tops.length == 1 ? tops.first : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: tops));
    final skip = header == null ? 0 : 1;
    return RefreshIndicator.noSpinner(
      onRefresh: () => _refresh(list),
      child: shown.isEmpty
          ? ListView(padding: header == null ? null : const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
              ?header,
              const SizedBox(height: 60),
              const EmptyState(icon: Icons.storefront_outlined, title: 'No shops here', message: 'Shops assigned to you by Operations appear here.'),
            ])
          : ListView.separated(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
              itemCount: shown.length + skip,
              separatorBuilder: (_, _) => const SizedBox(height: 10),
              itemBuilder: (_, j) => j < skip ? header! : _card(shown, j - skip),
            ),
    );
  }

  Widget _card(List<ShopSummary> shown, int i) => ShopCard(
                shop: shown[i],
                showProject: widget.projectId == null,
                unread: shopUnreadCount(context.read<ChatHub>(), context.read<NotificationsController>(), shown[i].siteId),
                onTap: () => openShop(context, shown[i].siteId),
                onReworkTap: () => openShop(context, shown[i].siteId, rework: true),
              );
}


/// Running time, Live Tracking ON / Interrupted, the last GPS time and what is still waiting to reach the server. The time ticks here
/// only (a one-second timer); the server stores the real start time.
class _TrackingStatus extends StatefulWidget {
  const _TrackingStatus({required this.startedAt, this.lastFixAt});
  final DateTime? startedAt, lastFixAt;

  @override
  State<_TrackingStatus> createState() => _TrackingStatusState();
}

class _TrackingStatusState extends State<_TrackingStatus> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  static String _hms(Duration d) => '${d.inHours.toString().padLeft(2, '0')}:${(d.inMinutes % 60).toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';
  static String _time(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  void _openStatus(BuildContext context) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TrackingStatusScreen()));

  /// The tracking status lines. Resume tracking is offered ONLY when the phone really stopped the service (recovery required);
  /// a weak GPS, an offline upload or a short gap never shows it. The project's own End button stays where it is.
  List<Widget> _line(BuildContext context, TrackingController t, TextStyle? style) {
    final err = Theme.of(context).colorScheme.error;
    final warn = Colors.orange.shade800;
    Widget title(String text, Color? color) => InkWell(
          onTap: () => _openStatus(context),
          child: Text(text, key: const ValueKey('tracking-state'), textAlign: TextAlign.center, style: style?.copyWith(color: color, fontWeight: FontWeight.w600)),
        );
    Widget note(String text, {Key? key}) => Text(text, key: key, textAlign: TextAlign.center, style: style);
    final acc = t.diagnostics?.lastAccuracyM;
    switch (t.line) {
      case TrackingLineState.recoveryRequired:
        return [
          title(context.ui('Live tracking was interrupted'), err),
          note(context.ui("The phone's tracking service stopped. Your previous GPS records have been preserved."), key: const ValueKey('tracking-recovery-note')),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: FilledButton.icon(key: const ValueKey('tracking-resume-inline'), onPressed: () => t.resumeRecovery(), icon: const Icon(Icons.play_arrow), label: Text(context.ui('Resume tracking'))),
          ),
        ];
      case TrackingLineState.locationBlocked:
        return [title(context.ui('Location blocked. Tap to fix location permission or GPS.'), err)];
      case TrackingLineState.gpsWeak:
        return [
          title(context.ui('GPS Weak'), warn),
          note(acc != null ? context.uf('Tracking service is running. Last reading was ±{0} m, so it was not recorded.', [acc]) : context.ui('Tracking service is running. The last reading was not accurate enough to record.'), key: const ValueKey('tracking-weak-note')),
        ];
      case TrackingLineState.pendingSync:
        return [
          title(context.ui('Offline / Pending Sync'), warn),
          note(t.lastSyncAt != null ? '${context.ui('Tracking continues on the phone. Last upload')} ${_time(t.lastSyncAt!)}' : context.ui('Tracking continues on the phone.')),
        ];
      case TrackingLineState.interrupted:
        return [title(context.ui('Live Tracking Interrupted. Check GPS, internet and the app.'), err)];
      case TrackingLineState.active:
        return [title(context.ui('Tracking Active'), null)];
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = context.watch<TrackingController?>();
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: AdinnColors.muted);
    final s = widget.startedAt;
    final last = t?.lastFixAt ?? widget.lastFixAt;
    final pending = t?.pending ?? 0;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(key: const ValueKey('tracking-status'), children: [
        if (s != null) Text('${context.ui('Started at')} ${_time(s)}  •  ${_hms(DateTime.now().difference(s))}', textAlign: TextAlign.center, style: style),
        if (t != null) ..._line(context, t, style),
        if (last != null) Text('${context.ui('Last GPS')} ${_time(last)}', textAlign: TextAlign.center, style: style),
        if (pending > 0) Text(context.uf('{0} location point(s) waiting to sync', [pending]), key: const ValueKey('tracking-pending'), textAlign: TextAlign.center, style: style),
      ]),
    );
  }
}

/// Content of the End / Complete & End button while the End is on its way: "[spinner] Ending...".
class _EndLoading extends StatelessWidget {
  const _EndLoading({required this.done});
  final bool done;
  @override
  Widget build(BuildContext context) {
    final on = Theme.of(context).colorScheme.onPrimary;
    return Row(key: const ValueKey('end-handoff-loader'), mainAxisSize: MainAxisSize.min, children: [
      done ? Icon(Icons.check, size: 18, color: on) : SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, valueColor: AlwaysStoppedAnimation<Color>(on))),
      const SizedBox(width: 8),
      Text(context.ui(done ? 'Ended' : 'Ending...'), key: const ValueKey('end-handoff-title')),
    ]);
  }
}
