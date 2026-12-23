import 'dart:async';

import 'package:flutter/foundation.dart';

/// Screen states of a project Start (display only; the server decides whether a project is started).
enum StartPhase {
  idle,
  travelModeSelection,
  startSubmitting,
  startConfirmed,
  trackingInitializing,
  trackingActive,
  startFailed,
  startTimeout,
  startStatusUnknown,
}

/// Which project action the loader is showing.
enum HandoffKind { start, end }

/// Outcome of one Start submission as the screen sees it.
enum StartSubmit { ok, failed, cancelled }

/// Drives the Skeleton Handoff Loader of a project Start. It never decides success by itself: success is shown only after the
/// server answered Started, or after a lost answer was reconciled by reading the project state from the server. A lost answer
/// never offers Retry before that read; Retry re-sends through the controllers, which keep the same idempotency key, so the
/// server answers with the first session instead of creating a second one.
///
/// The same machine drives the project END ([kind] = [HandoffKind.end]); the phases then read as
/// END_SUBMITTING (startSubmitting: final GPS reading + End request), END_SERVER_CONFIRMED (startConfirmed),
/// END_TRACKING_STOPPING (trackingInitializing: waits until tracking of this project stopped), END_SUCCESS (trackingActive),
/// END_FAILED / END_TIMEOUT / END_STATUS_UNKNOWN, END_CONFIRMATION (travelModeSelection: the End dialog is open).
/// For End, [run]'s `trackingActive` probe answers "tracking of this project has stopped" and `reconcile` answers "ended".
class StartHandoff extends ChangeNotifier {
  StartHandoff({
    this.kind = HandoffKind.start,
    this.trackingWait = const Duration(seconds: 8),
    this.activeHold = const Duration(milliseconds: 1200),
    this.pollEvery = const Duration(milliseconds: 250),
  });

  /// How long the loader waits for the tracking service before handing over to the normal Started view (the session is already
  /// confirmed by then; the existing tracking status line keeps reporting health).
  final HandoffKind kind;
  final Duration trackingWait;
  final Duration activeHold;
  final Duration pollEvery;

  StartPhase _phase = StartPhase.idle;
  String? _message;
  var _disposed = false;
  var _run = 0;

  StartPhase get phase => _phase;
  String? get message => _message;

  /// True while a Start is on its way: every Start entry point must refuse a second tap.
  bool get inFlight => switch (_phase) {
        StartPhase.travelModeSelection || StartPhase.startSubmitting || StartPhase.startConfirmed || StartPhase.trackingInitializing => true,
        _ => false,
      };

  /// Shows the loader (submitting / confirming / tracking) instead of the normal Start bar.
  bool get showsLoader => switch (_phase) {
        StartPhase.startSubmitting || StartPhase.startConfirmed || StartPhase.trackingInitializing || StartPhase.trackingActive => true,
        _ => false,
      };

  bool get showsError => _phase == StartPhase.startFailed || _phase == StartPhase.startTimeout || _phase == StartPhase.startStatusUnknown;

  void _set(StartPhase p, {String? message}) {
    if (_disposed) return;
    _phase = p;
    _message = message;
    notifyListeners();
  }

  void selecting() => _set(StartPhase.travelModeSelection);
  void submitting() => _set(StartPhase.startSubmitting);
  void reset() {
    _run++;
    _set(StartPhase.idle);
  }

  /// One Start attempt.
  /// [submit] sends it (ok / failed / cancelled = the person backed out before anything was sent);
  /// [lostAnswer] true when the failure had no clear server answer; [reconcile] reads the project from the server: true = started,
  /// false = not started, null = the state could not be read; [trackingActive] whether the device tracking runs for this project;
  /// [errorText] the controller's message.
  Future<void> run({
    required Future<StartSubmit> Function() submit,
    required bool Function() lostAnswer,
    required Future<bool?> Function() reconcile,
    required bool Function()? trackingActive,
    required String? Function() errorText,
    bool alreadySubmitting = false,
  }) async {
    final run = ++_run;
    if (!alreadySubmitting) submitting();
    final r = await submit();
    if (run != _run || _disposed) return;
    if (r == StartSubmit.cancelled) return reset();
    if (r == StartSubmit.ok) return _confirmed(run, trackingActive);
    if (!lostAnswer()) return _set(StartPhase.startFailed, message: errorText());
    await _reconcile(run, reconcile, trackingActive);
  }

  /// "Check status" of the unknown / timeout states: reads the server again, never re-sends the Start.
  Future<void> check({required Future<bool?> Function() reconcile, required bool Function()? trackingActive}) async {
    final run = ++_run;
    _set(StartPhase.startSubmitting);
    await _reconcile(run, reconcile, trackingActive);
  }

  Future<void> _reconcile(int run, Future<bool?> Function() reconcile, bool Function()? trackingActive) async {
    final started = await reconcile();
    if (run != _run || _disposed) return;
    if (started == true) return _confirmed(run, trackingActive);
    if (started == null) return _set(StartPhase.startStatusUnknown);
    _set(StartPhase.startTimeout);
  }

  Future<void> _confirmed(int run, bool Function()? trackingActive) async {
    _set(StartPhase.startConfirmed);
    if (trackingActive == null) return _set(StartPhase.idle); // no device tracking on this build: nothing to wait for
    _set(StartPhase.trackingInitializing);
    final until = DateTime.now().add(trackingWait);
    while (!trackingActive() && DateTime.now().isBefore(until)) {
      await Future<void>.delayed(pollEvery);
      if (run != _run || _disposed) return;
    }
    if (trackingActive()) {
      _set(StartPhase.trackingActive);
      await Future<void>.delayed(activeHold);
      if (run != _run || _disposed) return;
    }
    _set(StartPhase.idle); // the normal Started view (and its tracking status line) takes over
  }

  @override
  void dispose() {
    _disposed = true;
    _run++;
    super.dispose();
  }
}
