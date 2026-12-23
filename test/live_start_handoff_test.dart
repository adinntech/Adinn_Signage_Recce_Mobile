import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/features/live_recce/data/start_handoff.dart';

StartHandoff _h() => StartHandoff(trackingWait: const Duration(milliseconds: 40), activeHold: const Duration(milliseconds: 5), pollEvery: const Duration(milliseconds: 5));

void main() {
  test('success: submitting -> confirmed -> tracking initializing -> tracking active -> idle, never success before the server', () async {
    final h = _h();
    final seen = <StartPhase>[];
    h.addListener(() => seen.add(h.phase));
    var tracking = false;
    await h.run(
      submit: () async {
        expect(h.phase, StartPhase.startSubmitting, reason: 'loader is shown before the request finishes');
        tracking = true;
        return StartSubmit.ok;
      },
      lostAnswer: () => false,
      reconcile: () async => fail('no reconcile on a clear success'),
      trackingActive: () => tracking,
      errorText: () => null,
    );
    expect(seen, [StartPhase.startSubmitting, StartPhase.startConfirmed, StartPhase.trackingInitializing, StartPhase.trackingActive, StartPhase.idle]);
  });

  test('tracking not running in time: hands over to the normal Started view without claiming Live Tracking', () async {
    final h = _h();
    final seen = <StartPhase>[];
    h.addListener(() => seen.add(h.phase));
    await h.run(submit: () async => StartSubmit.ok, lostAnswer: () => false, reconcile: () async => null, trackingActive: () => false, errorText: () => null);
    expect(seen, isNot(contains(StartPhase.trackingActive)));
    expect(h.phase, StartPhase.idle);
  });

  test('clear failure (4xx / no GPS): START_FAILED with the controller message, no server read', () async {
    final h = _h();
    var reads = 0;
    await h.run(submit: () async => StartSubmit.failed, lostAnswer: () => false, reconcile: () async => reads++ > 99, trackingActive: null, errorText: () => 'Server says no');
    expect(h.phase, StartPhase.startFailed);
    expect(h.message, 'Server says no');
    expect(reads, 0);
    expect(h.inFlight, isFalse, reason: 'Retry is allowed');
  });

  test('timeout but the server DID create the session: confirmed from the server read, no retry offered', () async {
    final h = _h();
    await h.run(submit: () async => StartSubmit.failed, lostAnswer: () => true, reconcile: () async => true, trackingActive: null, errorText: () => 'timeout');
    expect(h.phase, StartPhase.idle);
    expect(h.showsError, isFalse);
  });

  test('timeout and the server says not started: START_TIMEOUT (safe retry)', () async {
    final h = _h();
    await h.run(submit: () async => StartSubmit.failed, lostAnswer: () => true, reconcile: () async => false, trackingActive: null, errorText: () => null);
    expect(h.phase, StartPhase.startTimeout);
  });

  test('timeout and the server cannot be read: START_STATUS_UNKNOWN; Check status re-reads and never re-sends', () async {
    final h = _h();
    var sends = 0;
    await h.run(submit: () async {
      sends++;
      return StartSubmit.failed;
    }, lostAnswer: () => true, reconcile: () async => null, trackingActive: null, errorText: () => null);
    expect(h.phase, StartPhase.startStatusUnknown);
    await h.check(reconcile: () async => true, trackingActive: null);
    expect(h.phase, StartPhase.idle);
    expect(sends, 1);
  });

  test('cancelled before anything was sent: back to idle', () async {
    final h = _h();
    await h.run(submit: () async => StartSubmit.cancelled, lostAnswer: () => false, reconcile: () async => null, trackingActive: null, errorText: () => null);
    expect(h.phase, StartPhase.idle);
  });

  test('in flight while selecting or submitting; reset / dispose drop a late answer', () async {
    final h = _h();
    h.selecting();
    expect(h.inFlight, isTrue);
    expect(h.showsLoader, isFalse, reason: 'no loader under the travel sheet');
    h.submitting();
    expect(h.inFlight, isTrue);
    expect(h.showsLoader, isTrue);
    final late = h.run(submit: () async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return StartSubmit.ok;
    }, lostAnswer: () => false, reconcile: () async => null, trackingActive: null, errorText: () => null);
    h.reset(); // e.g. the person switched project
    await late;
    expect(h.phase, StartPhase.idle);
    h.dispose();
    h.selecting(); // after dispose: ignored, no exception
  });
}
