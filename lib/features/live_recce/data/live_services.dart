import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/network/dio_client.dart';
import '../../../core/network/token_manager.dart';
import '../../../core/storage/session_store.dart';
import '../../live_auth/data/auth_repository.dart';
import '../../live_auth/domain/auth_models.dart' show AuthFailure, LiveRole;
import '../../live_auth/presentation/live_auth_controller.dart';
import 'catalog_controller.dart';
import 'chat_controller.dart';
import 'live_draft_cache.dart';
import 'marked_copy_outbox.dart';
import 'dashboard_controller.dart';
import 'notifications_controller.dart';
import 'recce_api.dart';
import 'recce_controllers.dart';
import 'project_lifecycle_controller.dart';
import 'travel_controller.dart';
import 'sales_manager_controller.dart';
import 'push_registrar.dart';
import 'tracking_controller.dart';
import 'upload_queue.dart';

/// Thrown by [LiveServices.signOut] while a project session is running; [codes] are the project codes to list.
class ActiveSessionsBlock implements Exception {
  ActiveSessionsBlock(this.codes);
  final List<String> codes;
}

/// Wires the live backend: Dio + token refresh, auth, recce API, upload queue, the shop list, and the Milestone 3 parts (shop chats,
/// field dashboard, notifications). Created once in `main()` and handed to [AdinnRecceApp]; widget tests simply do not create it.
class LiveServices {
  LiveServices._({
    required this.auth,
    required this.api,
    required this.queue,
    required this.shops,
    required this.chat,
    required this.dashboard,
    required this.notifications,
    required this.catalog,
    required this.marked,
    required this.lifecycle,
    TravelController? travelPart,
    this.tracking,
    this.push,
  }) {
    // The thread read in a shop also reads that shop's message notifications; new "shops added" news reads the shop list again.
    salesManagers = SalesManagerHub(api);
    travel = travelPart ?? TravelController(api, lifecycle);
    // An MPIN change while a project runs signs in again with the new MPIN instead of signing out (tracking keeps uploading).
    auth.hasActiveSessions ??= () => lifecycle.activeProjects.isNotEmpty || (tracking?.activeSessionIds.isNotEmpty ?? false);
    chat.onThreadRead ??= notifications.markSiteMessagesRead;
    notifications.onNewShops ??= () => shops.load(silent: true);
    notifications.onReviewed ??= () {
      shops.load(silent: true);
      dashboard.load(silent: true);
    };
  }

  factory LiveServices.create({SessionStore? store}) {
    final session = store ?? SecureSessionStore();
    final tokens = TokenManager(refreshDio: createPlainDio(), store: session);
    final repo = AuthRepository(plainDio: createPlainDio(), tokens: tokens, store: session);
    final api = RecceApi(createAuthedDio(tokens));
    final queue = UploadQueue(api);
    final tracking = TrackingController(api); // device id: saved once per install by the controller
    return LiveServices.withParts(
      auth: LiveAuthController(repo),
      api: api,
      queue: queue,
      shops: ShopListController(api, queue),
      marked: MarkedCopyOutbox(api),
      tracking: tracking,
      push: PushRegistrar(api),
      lifecycle: ProjectLifecycleController(api, queue: queue, tracking: tracking),
    );
  }

  /// The same wiring with parts you provide (tests use fakes: no network, no secure storage). The Milestone 3 parts are built over
  /// [api] when not given; none of them reads anything until a screen asks.
  @visibleForTesting
  LiveServices.withParts({
    required LiveAuthController auth,
    required RecceApi api,
    required UploadQueue queue,
    required ShopListController shops,
    ChatHub? chat,
    FieldDashboardController? dashboard,
    NotificationsController? notifications,
    CatalogController? catalog,
    MarkedCopyOutbox? marked,
    ProjectLifecycleController? lifecycle,
    TrackingController? tracking,
    PushRegistrar? push,
    TravelController? travel,
  }) : this._(
          auth: auth,
          api: api,
          queue: queue,
          shops: shops,
          chat: chat ?? ChatHub(api),
          dashboard: dashboard ?? FieldDashboardController(api, canSeeSuspense: () => auth.user?.role == LiveRole.recceExecutive),
          notifications: notifications ?? NotificationsController(api),
          catalog: catalog ?? CatalogController(api),
          marked: marked ?? MarkedCopyOutbox(api, autoRetry: false),
          tracking: tracking,
          push: push,
          lifecycle: lifecycle ?? ProjectLifecycleController(api, queue: queue, tracking: tracking),
          travelPart: travel,
        );

  final LiveAuthController auth;
  final RecceApi api;
  final UploadQueue queue;

  /// The marked (burned-in) copies of photos on their way to the server (retry, saved on the phone).
  final MarkedCopyOutbox marked;
  final ShopListController shops;

  /// Start / End / Complete & End of each project of this login (server state).
  final ProjectLifecycleController lifecycle;

  /// In-house bike travel (odometer evidence) of each project; used by RECCE_EXECUTIVE logins only.
  late final TravelController travel;

  /// The single device-level GPS tracking of every active project session (null in tests that do not need it).
  final TrackingController? tracking;

  /// Registers this phone for push alerts (null in tests).
  final PushRegistrar? push;

  /// The optional sales manager details of the shops opened in this session (one controller per shop).
  late final SalesManagerHub salesManagers;

  /// Open shop threads and their unread counts.
  final ChatHub chat;
  final FieldDashboardController dashboard;
  final NotificationsController notifications;

  /// The media catalog (media types, installation methods, site questions): the server's copy, saved on the phone, with the copy
  /// built into the app as the last resort. Not tied to a person, so it survives a sign out.
  final CatalogController catalog;

  static const _lastUserKey = 'live_last_user_id';
  String? _lastUser;

  /// The signed-in id whose shops this session already loaded; null while signed out. It is set before any await, so
  /// the many auth notifications of one session (busy, error, ...) can never start a second load.
  String? _activeUser;

  /// True during an explicit sign out (stops tracking); false for an expired / server-ended login (keeps a running project's service).
  var _signingOut = false;

  /// Restores the session and the saved upload queue. Never throws.
  Future<void> init() async {
    auth.addListener(_onAuth);
    await auth.restore();
    await queue.load();
    await marked.load();
    await catalog.init();
  }

  Future<void> _onAuth() async {
    final id = auth.user?.id;
    if (id == null) {
      _activeUser = null; // signed out or expired: the next sign in (even the same person) loads the shops again
      // Phase 2: an expired / server-ended login is not an End. A running project keeps its visible tracking service (it uploads with
      // its own grant); only an explicit sign out (allowed only without a running project) stops it.
      clearLive(keepTracking: !_signingOut);
      return;
    }
    if (id == _activeUser) return; // same session, only a status change (busy, error ...)
    _activeUser = id;
    // A different person signed in: photos waiting for the previous login must never go to this one.
    try {
      final prefs = await SharedPreferences.getInstance();
      final previous = _lastUser ?? prefs.getString(_lastUserKey);
      if (previous != null && previous != id) {
        await queue.clearAll();
        await marked.clearAll();
        await LiveDraftCache().clearAll();
      }
      await prefs.setString(_lastUserKey, id);
    } catch (_) {
      // storage unavailable: keep going
    }
    _lastUser = id;
    unawaited(catalog.refresh()); // the admin may have changed it since the last sign in
    // The administrator has no shops (the phone shows only the Media catalog for that login), so nothing is read for them.
    if (_activeUser == id && auth.user?.isAdmin != true) {
      await tracking?.bind(id);
      unawaited(push?.register(tracking?.deviceId ?? ''));
      shops.load();
      lifecycle.loadAll();
      if (auth.user?.role == LiveRole.recceExecutive) travel.loadPending();
    } // skipped when the person signed out while the queue was being cleared
  }

  /// Everything of the signed-in person is dropped: shops, open chats (their timers stop), unread counts, dashboard numbers and
  /// notifications (the poll stops). Safe to call twice.
  void clearLive({bool keepTracking = false}) {
    final keep = keepTracking && lifecycle.activeProjects.isNotEmpty;
    shops.reset();
    lifecycle.reset();
    travel.reset();
    unawaited(keep ? tracking?.detach() : tracking?.stopAll());
    salesManagers.reset();
    chat.reset();
    dashboard.reset();
    notifications.reset();
  }

  /// Explicit sign out: the queue is emptied (the screen asks first when photos are still waiting).
  /// [onServerLogout] runs right after the server confirmed the sign out (credentials already cleared, login screen showing), before
  /// the bounded local cleanup: a progress dialog closes there instead of waiting for the cleanup.
  Future<void> signOut({void Function()? onServerLogout}) async {
    // A running project session blocks a normal sign out (the person ends the project first).
    final running = lifecycle.activeProjects;
    if (running.isNotEmpty) throw ActiveSessionsBlock(running.map((p) => p.projectCode.isEmpty ? p.projectId : p.projectCode).toList());
    // The server decides too (a session started on another phone): it refuses before anything is cleared here.
    _signingOut = true;
    try {
      await auth.logout();
    } on AuthFailure catch (e) {
      if (e.code == 'ACTIVE_SESSIONS') {
        unawaited(lifecycle.loadAll());
        throw ActiveSessionsBlock(const []);
      }
      rethrow;
    } finally {
      _signingOut = false;
    }
    onServerLogout?.call();
    // The server logout is confirmed. Local cleanup must always finish: every step is bounded and a failure never keeps the person
    // on the sign out screen (the old login is already gone, so nothing here can reuse it).
    clearLive();
    Future<void> step(Future<void> Function() f) async {
      try {
        await f().timeout(const Duration(seconds: 5));
      } catch (_) {}
    }
    await step(() async => await push?.unregister());
    await step(queue.clearAll);
    await step(marked.clearAll);
    await step(() => LiveDraftCache().clearAll());
  }
}
