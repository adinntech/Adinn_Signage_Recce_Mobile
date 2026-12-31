import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../l10n/l10n.dart';
import '../../../state/app_controller.dart';
import '../../live_auth/presentation/live_auth_controller.dart';
import '../../shop/rework_ui.dart';
import '../../report/report_service.dart';
import '../../shop/add_media_sheet.dart';
import '../../shop/shop_detail_screen.dart';
import '../data/live_draft_cache.dart';
import '../data/live_services.dart';
import '../data/recce_controllers.dart';
import '../data/recce_models.dart';
import '../data/shop_contact_controller.dart';
import '../data/shop_refusal_controller.dart';
import '../presentation/board_review_banner.dart';
import '../presentation/live_shop_screen.dart';
import '../presentation/live_widgets.dart';
import '../presentation/shop_contact_section.dart';
import '../presentation/shop_refusal_section.dart';
import '../presentation/shop_directions.dart';
import 'live_shop_bridge.dart';

/// A shop of the server shown with the shop detail / media type / board editor screens (the same ones the offline prototype uses),
/// fed with the live data by a [LiveShopBridge]. The classic tabbed screen (Chat, the site installation answers, rework) stays one
/// tap away.
class LiveSaranShopScreen extends StatefulWidget {
  const LiveSaranShopScreen({super.key, required this.siteId, this.openRework = false});

  final String siteId;

  /// Open the exact reviewer-flagged photo once the shop has loaded (from "Reviewer asked for changes" or a rework notification).
  final bool openRework;

  @override
  State<LiveSaranShopScreen> createState() => _LiveSaranShopScreenState();
}

class _LiveSaranShopScreenState extends State<LiveSaranShopScreen> with WidgetsBindingObserver {
  late final ShopDetailController _ctrl;
  late final LiveShopBridge _bridge;
  late final ShopContactController _contact;
  late final ShopRefusalController _refusal;
  late final LiveServices _services;
  late final AppController _app;
  bool _reworkHandled = false;

  /// Kept while the screen is open: the root messenger outlives the screen, so a failed last save can still be shown after leaving.
  ScaffoldMessengerState? _messenger;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.maybeOf(context);
  }

  @override
  void initState() {
    super.initState();
    final s = context.read<LiveServices>();
    _services = s;
    final user = context.read<LiveAuthController>().user;
    _contact = ShopContactController(s.api, widget.siteId);
    _refusal = ShopRefusalController(s.api, widget.siteId);
    unawaited(_contact.load());
    _app = context.read<AppController>();
    _ctrl = ShopDetailController(s.api, s.queue, widget.siteId, catalog: s.catalog, marked: s.marked);
    _bridge = LiveShopBridge(
      app: _app,
      ctrl: _ctrl,
      userId: user?.id ?? 'live-user',
      userName: user?.name ?? 'Vendor',
      userPhone: user?.phone ?? '',
      cache: LiveDraftCache(),
      // The final report PDF is built by the existing report engine (English, all media groups) from the submitted shop data and sent to
      // the server after a submit. Photo links are refreshed first (the report downloads every picture).
      renderReport: (siteId) async {
        await _bridge.refreshPhotoLinks();
        return ReportService().renderBytes(_app, siteId, requireComplete: true, tamil: false);
      },
    );
    unawaited(s.catalog.refresh());
    unawaited(_ctrl.load().then((_) async {
      _bridge.hydrate();
      if ((_ctrl.detail?.version ?? 0) > 0) unawaited(_ctrl.loadUnitHistory()); // board-wise review status for the top banner
      await _bridge.restoreJournal(); // an unsent draft of an earlier visit (no network, app closed) is shown and sent again
      final note = await _bridge.retryPendingReport(); // the report PDF of a submit that could not send it
      if (note != null && mounted) _messenger?.showSnackBar(SnackBar(content: Text(note)));
    }));
    WidgetsBinding.instance.addObserver(this);
    _interaction(open: true);
  }

  /// Shop interaction time for the project's live tracking: the screen open (and the app in front) = interaction. Recorded only
  /// while the shop's project has an active session; it never claims the person was physically at the shop.
  void _interaction({required bool open, bool background = false, bool resumed = false}) {
    final t = _services.tracking;
    if (t == null) return;
    if (!open) return t.shopClosed(widget.siteId, background: background);
    String? projectId;
    for (final x in _services.shops.shops) {
      if (x.siteId == widget.siteId) projectId = x.projectId;
    }
    if (projectId != null && projectId.isNotEmpty) t.shopOpened(widget.siteId, projectId, resumed: resumed);
  }

  /// Signed photo links run out after a few minutes: read the shop again when the app comes back.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused) _interaction(open: false, background: true);
    if (state == AppLifecycleState.resumed) _interaction(open: true, resumed: true);
    if (state == AppLifecycleState.resumed && !_bridge.hasPending) {
      unawaited(_ctrl.refreshIfStale().then((_) => _bridge.hydrate()));
    }
    // A callback from the owner may have come while the app was in the background: show the server's contact state again.
    if (state == AppLifecycleState.resumed) unawaited(_contact.load(silent: true));
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _interaction(open: false);
    final bridge = _bridge;
    final ctrl = _ctrl;
    final contact = _contact;
    final refusal = _refusal;
    final messenger = _messenger;
    // What was typed last still goes to the server before the screen lets go of the shop. A failed last save is never dropped
    // silently: leaving is not blocked, but the person is told that the latest changes did not reach the server.
    unawaited(() async {
      String? error;
      try {
        error = bridge.hasPending ? await bridge.saveDraft() : null;
      } catch (e) {
        error = e.toString();
      }
      bridge.dispose();
      ctrl.dispose();
      contact.dispose();
      refusal.dispose();
      if (error != null) showLeaveSaveFailed(messenger, error);
    }());
    super.dispose();
  }

  /// Tells the person (on the root messenger, so it still shows after the screen is gone) that the changes made last were not saved.
  static void showLeaveSaveFailed(ScaffoldMessengerState? messenger, String error) {
    if (messenger == null) return;
    messenger.showSnackBar(SnackBar(
      duration: const Duration(seconds: 10),
      content: Text(messenger.context.uf('The last changes to this shop were not saved on the server: {0}', [error])),
    ));
  }

  /// The server recorded "Yes": read the shop again (it starts as before) and refresh the lists that show its contact status.
  Future<void> _afterConfirmed() async {
    await _ctrl.load();
    if (!mounted) return;
    // load() keeps the OLD (locked) detail when the automatic start or its second read fails, so the gate stayed until the person
    // refreshed. Read the shop once more (no start) so the server's confirmed state replaces the stale one; never unlocked locally.
    if (_ctrl.detail?.contactLocked ?? true) {
      await _ctrl.refresh();
      if (!mounted) return;
      final err = _ctrl.loadError;
      if ((_ctrl.detail?.contactLocked ?? true) && err != null) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(err)));
      }
    }
    _bridge.hydrate();
    unawaited(_contact.load(silent: true));
    _refreshLists();
  }

  void _refreshLists() {
    unawaited(_services.shops.load(silent: true));
    unawaited(_services.dashboard.load(silent: true));
  }

  /// Shop Refused: the visit-proof screen. After the server recorded it the shop is read again (read only while it is reviewed).
  Future<void> _openRefusal(BuildContext context) async {
    final detail = _ctrl.detail;
    if (detail == null || !detail.canRefuse) return;
    unawaited(_refusal.load(silent: true));
    await Navigator.of(context).push<bool>(MaterialPageRoute(
      builder: (_) => ShopRefusalScreen(
        detail: detail,
        controller: _refusal,
        onSubmitted: () async {
          await _ctrl.load();
          if (!mounted) return;
          _bridge.hydrate();
          _refreshLists();
        },
      ),
    ));
  }

  void _openClassic(BuildContext context) {
    Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => LiveShopScreen(siteId: widget.siteId, initialTab: ShopTab.chat)));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([_ctrl, _bridge, _contact]),
      builder: (context, _) {
        final detail = _ctrl.detail;
        // Contact not confirmed yet (server): only the contact verification screen; no recce panel is ever built for this shop.
        if (detail != null && detail.contactLocked) {
          return ShopContactGateScreen(detail: detail, contact: _contact, onConfirmed: _afterConfirmed, onHeld: _refreshLists);
        }
        final loaded = _ctrl.detail != null && _app.shop(widget.siteId) != null;
        if (!loaded) {
          return Scaffold(
            appBar: AppBar(),
            body: _ctrl.loading || _ctrl.loadError == null
                ? const Center(child: CircularProgressIndicator())
                : ErrorRetry(message: _ctrl.loadError ?? 'Could not load this shop.', onRetry: () => _ctrl.load().then((_) => _bridge.hydrate())),
          );
        }
        if (widget.openRework && !_reworkHandled) {
          _reworkHandled = true; // once: a rebuild never opens the target again
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) unawaited(openReworkTarget(context, shopId: widget.siteId));
          });
        }
        final err = _bridge.syncError;
        return Stack(
          children: [
            ShopDetailScreen(
              shopId: widget.siteId,
              // An active refusal keeps its own banner; otherwise the board-wise review summary once a board is decided (2026-12-26).
              topBanner: refusalTopBannerFor(detail) ?? boardReviewBannerFor(_ctrl.boardReview),
              suggestedMedia: [
                for (final s in detail?.suggestedMedia ?? const <SuggestedMedia>[])
                  SuggestedMediaHint(label: s.label.isEmpty ? (s.mediaCode ?? '-') : s.label, optionKey: mediaOptionKeyFor(s.mediaCode, s.side), serverAdded: s.added),
              ],
              afterDetails: [
                if (detail != null) ShopDirectionsCard(detail: detail),
                if (detail?.refusal?.status != null) RefusalStatusCard(state: detail!.refusal),
                if (detail != null) RefusalUnavailableNote(state: detail.refusal),
                if (_contact.history.isNotEmpty) ContactHistoryCard(contact: _contact),
              ],
              // Server says no active media AND nothing is waiting on the phone (a pending add / delete never re-opens refusal early).
              bottomExtra: detail != null && detail.canRefuse && (_app.shop(widget.siteId)?.boards.isEmpty ?? true) ? ShopRefusedButton(onPressed: () => unawaited(_openRefusal(context))) : null,
            ),
            if (err != null)
              Positioned(
                left: 0,
                right: 0,
                top: 0,
                child: SafeArea(
                  bottom: false,
                  child: Material(
                    key: const Key('live_sync_error_banner'),
                    color: Colors.red.shade700,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 8, 6, 8),
                      child: Row(
                        children: [
                          const Icon(Icons.error_outline, color: Colors.white, size: 20),
                          const SizedBox(width: 8),
                          Expanded(child: Text(context.uf('Not saved on the server: {0}', [err]), style: const TextStyle(color: Colors.white, fontSize: 13))),
                          TextButton(onPressed: _bridge.syncing ? null : () => unawaited(_bridge.saveDraft()), child: const Text('Retry', style: TextStyle(color: Colors.white))),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              right: 16,
              bottom: 92,
              child: SafeArea(
                child: Material(
                  type: MaterialType.transparency,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_bridge.syncing) const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(strokeWidth: 2)),
                      FloatingActionButton.small(
                        heroTag: 'live-classic-${widget.siteId}',
                        tooltip: 'Chat and site installation',
                        onPressed: () => _openClassic(context),
                        child: const Icon(Icons.chat_bubble_outline),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
