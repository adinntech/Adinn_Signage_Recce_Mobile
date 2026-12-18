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
import '../data/travel_controller.dart';
import '../data/travel_models.dart';
import 'travel_screens.dart';
import '../data/tracking_controller.dart';
import 'tracking_status_screen.dart';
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
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _loadSuspense();
        _loadLifecycle();
      });
    }
  }

  Future<void> _loadLifecycle() async {
    final id = widget.projectId;
    if (!mounted || id == null || id.isEmpty) return;
    final travel = isInHouseTravelUser(context) ? context.read<TravelController>().load(id) : null;
    await Future.wait([
      ?context.read<ProjectLifecycleController?>()?.load(id),
      ?travel,
    ]);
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

  Future<void> _refresh(ShopListController list) => Future.wait([list.load(), _loadSuspense(), _loadLifecycle()]);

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

  var _starting = false;

  /// In-house login: the travel mode is asked first (Cancel starts nothing). A vendor keeps the plain Start below.
  Future<void> _startInHouse(TravelController tc) async {
    if (_starting) return; // double tap
    _starting = true;
    try {
      final id = widget.projectId!;
      final choice = await showTravelModeDialog(context);
      if (choice == null || !mounted) return;
      final mode = choice.mode;
      final location = context.read<LocationService>();
      var ok = false;
      if (!choice.odometer) {
        ok = await tc.start(id, mode, location);
      } else {
        ok = await openStartBikeTravel(context, tc, id, (ev) => tc.start(id, mode, location, evidence: ev));
        if (!mounted) return;
        if (!ok) return; // cancelled or still failing: the screen already showed why
      }
      if (!mounted || ok) return;
      final msg = tc.error(id);
      if (msg != null) _say(context.ui(msg));
    } finally {
      _starting = false;
    }
  }

  Future<void> _start() async {
    final lc = _lc(context);
    if (lc == null) return;
    final batteryOk = await ensureBatteryUnrestricted(context);
    if (!mounted) return;
    if (!batteryOk) {
      _say(context.ui('Allow unrestricted battery use to start the project.'));
      return;
    }
    if (isInHouseTravelUser(context)) return _startInHouse(context.read<TravelController>());
    final ok = await lc.start(widget.projectId!, context.read<LocationService>());
    if (!mounted || ok) return;
    final msg = lc.error(widget.projectId!);
    if (msg != null) _say(msg, action: SnackBarAction(label: context.ui('Retry'), onPressed: _start));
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

  Future<void> _bottomAction(ProjectLifecycle p) async {
    final lc = _lc(context);
    if (lc == null) return;
    final waiting = context.read<UploadQueue?>()?.totalPending ?? 0;
    final complete = p.bottomAction == 'COMPLETE_END';
    if (complete && waiting > 0) {
      // Never complete with photos still on the phone: they must reach the server first.
      _say(context.uf('{0} photo(s) are still uploading. Wait until they finish, then complete.', [waiting]));
      return;
    }
    final tc = isInHouseTravelUser(context) ? context.read<TravelController>() : null;
    final travel = tc?.of(widget.projectId!);
    final viaTravel = tc != null && travel?.record != null;
    if (viaTravel && complete) {
      // Started with the bike, or any bike journey recorded: Complete & End also asks whether return bike travel is still pending.
      final offer = travel!.offersReturnChoice;
      final r = await showCompleteEndDialog(context,
          body: context.ui('All your shops are submitted. This closes the project for you; it cannot be started again.'), bikeCapable: offer);
      if (!r.ok || !mounted) return;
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
    if (!ok || !mounted) return;
    if (viaTravel) {
      await _endThroughTravel(tc, travel!, complete: false);
      return;
    }
    final done = complete ? await lc.completeAndEnd(widget.projectId!, location: context.read<LocationService>()) : await lc.end(widget.projectId!, location: context.read<LocationService>());
    if (!mounted || done) return;
    final msg = lc.error(widget.projectId!);
    if (msg != null) _say(msg);
  }

  /// End / Complete & End of an in-house session that has a travel record: an open bike journey needs the End Bike Travel evidence.
  Future<void> _endThroughTravel(TravelController tc, TravelState travel, {required bool complete, bool? returnPending}) async {
    final id = widget.projectId!;
    final location = context.read<LocationService>();
    final open = travel.activeJourney;
    var ok = false;
    if (open != null) {
      ok = await openEndBikeTravel(context, tc, id, open, (ev) => tc.end(id, location, evidence: ev, complete: complete, returnTravelPending: returnPending), action: complete ? 'complete-end' : 'end');
      if (!mounted || ok) return;
    } else {
      ok = await tc.end(id, location, complete: complete, returnTravelPending: returnPending);
    }
    if (!mounted || ok) return;
    final msg = tc.error(id);
    if (msg != null) _say(context.ui(msg));
  }

  /// Top of the shop list: the project state of this login and the Start button (filled while it can be started, an outlined
  /// "Started" once the session is active).
  Widget? _startBar(BuildContext context) {
    final lc = _lc(context, watch: true);
    final id = widget.projectId;
    if (lc == null || id == null) return null;
    final p = lc.of(id);
    if (p == null) return null; // not known yet (or an older server): the screen stays as it was
    final busy = lc.busy(id);
    final label = p.completed ? 'Completed' : p.started ? 'Started' : 'Start';
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: AdinnColors.muted);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (p.canStart || busy)
          FilledButton.icon(
            key: const ValueKey('project-start'),
            onPressed: busy || !p.canStart ? null : _start,
            icon: busy ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.play_arrow),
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
    if (p == null) return null;
    final busy = lc.busy(id);
    final complete = p.bottomAction == 'COMPLETE_END';
    final text = p.completed ? 'Completed' : complete ? 'Complete & End' : 'End';
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
        child: FilledButton(
          key: const ValueKey('project-end'),
          onPressed: busy || p.bottomAction == null ? null : () => _bottomAction(p),
          child: busy ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)) : Text(context.ui(text)),
        ),
      ),
    );
  }

  @override
  void dispose() {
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
                      label: Text('${f.label} (${scoped.where(f.matchesShop).length})'),
                      selected: _filter == f,
                      onSelected: (_) => setState(() => _filter = f),
                    ),
                  ),
              ],
            ),
          ),
          Expanded(child: _body(list, shown)),
        ],
      ),
    );
  }

  Widget _body(ShopListController list, List<ShopSummary> shown) {
    if (!list.loaded && list.loading) return const Center(child: CircularProgressIndicator());
    if (!list.loaded && list.error != null) return ErrorRetry(message: list.error!, onRetry: list.load);
    final suspense = _suspenseHeader(context);
    final start = _startBar(context);
    final travelCard = widget.projectId != null && isInHouseTravelUser(context) ? TravelCard(projectId: widget.projectId!) : null;
    final tops = <Widget>[?start, ?travelCard, ?suspense];
    final header = tops.isEmpty ? null : (tops.length == 1 ? tops.first : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: tops));
    final skip = header == null ? 0 : 1;
    return RefreshIndicator(
      onRefresh: () => _refresh(list),
      color: AdinnColors.red,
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

  @override
  Widget build(BuildContext context) {
    final t = context.watch<TrackingController?>();
    final style = Theme.of(context).textTheme.bodySmall?.copyWith(color: AdinnColors.muted);
    final s = widget.startedAt;
    final off = t != null && t.interrupted;
    final last = t?.lastFixAt ?? widget.lastFixAt;
    final pending = t?.pending ?? 0;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(key: const ValueKey('tracking-status'), children: [
        if (s != null) Text('${context.ui('Started at')} ${_time(s)}  •  ${_hms(DateTime.now().difference(s))}', textAlign: TextAlign.center, style: style),
        if (t != null)
          InkWell(
            // Opens the same status screen as the "Location Not Updated" notification (cause + what to do).
            onTap: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const TrackingStatusScreen())),
            child: Text(
              off ? context.ui('Live Tracking Interrupted. Check GPS, internet and the app.') : context.ui('Live Tracking ON'),
              key: const ValueKey('tracking-state'),
              textAlign: TextAlign.center,
              style: style?.copyWith(color: off ? Theme.of(context).colorScheme.error : null, fontWeight: FontWeight.w600),
            ),
          ),
        if (last != null) Text('${context.ui('Last GPS')} ${_time(last)}', textAlign: TextAlign.center, style: style),
        if (pending > 0) Text(context.uf('{0} location point(s) waiting to sync', [pending]), key: const ValueKey('tracking-pending'), textAlign: TextAlign.center, style: style),
      ]),
    );
  }
}
