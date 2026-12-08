import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/widgets/common_widgets.dart';
import '../../../l10n/l10n.dart';
import '../../live_auth/domain/auth_models.dart' show LiveRole;
import '../../live_auth/presentation/live_auth_controller.dart';
import '../data/chat_controller.dart';
import '../data/dashboard_controller.dart';
import '../data/notifications_controller.dart';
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
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadSuspense());
  }

  @override
  void didUpdateWidget(LiveShopsScreen old) {
    super.didUpdateWidget(old);
    // After the frame: the read notifies listeners, which must not happen while this widget is being built.
    if (old.projectId != widget.projectId) WidgetsBinding.instance.addPostFrameCallback((_) => _loadSuspense());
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

  Future<void> _refresh(ShopListController list) => Future.wait([list.load(), _loadSuspense()]);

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
    final header = _suspenseHeader(context);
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
