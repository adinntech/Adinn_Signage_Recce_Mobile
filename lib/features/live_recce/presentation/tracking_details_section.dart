import 'package:flutter/material.dart';

import '../../../core/theme/app_theme.dart';
import '../../../l10n/l10n.dart';
import '../data/native_tracking.dart';
import '../data/tracking_controller.dart';
import '../data/tracking_health.dart';

/// Phase 3e: what the tracking service really did (capture mode, last monitoring cycle, decisions, heartbeat, upload). Read only, status
/// facts from the service; no coordinate is shown. "Not reported" = an older service build or a value that does not exist yet.
class TrackingDetailsSection extends StatelessWidget {
  const TrackingDetailsSection({super.key, required this.t});
  final TrackingController t;

  static String _time(DateTime? d) {
    if (d == null) return '—';
    final l = d.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
    return '${two(l.day)}/${two(l.month)} $h:${two(l.minute)}:${two(l.second)} ${l.hour < 12 ? 'AM' : 'PM'}';
  }

  static const _healthText = {
    TrackingHealthState.locationPermissionRequired: 'Location permission required',
    TrackingHealthState.locationUnavailable: 'Location unavailable',
    TrackingHealthState.monitoringInterrupted: 'Monitoring interrupted',
    TrackingHealthState.gpsRecovering: 'Rechecking GPS (short high-accuracy check)',
    TrackingHealthState.gpsValidationPending: 'Checking a possible departure (second reading needed)',
    TrackingHealthState.uploadPending: 'Points waiting to upload',
    TrackingHealthState.stationary: 'Stationary (heartbeat only, no new point)',
    TrackingHealthState.serverSynced: 'All stored points sent to the server',
    TrackingHealthState.monitoringActive: 'Monitoring active',
  };
  static const _sourceText = {
    'PASSIVE_ONLY': 'Passive only (no network location; GPS rechecked every 5 min)',
    'NETWORK_ONLY': 'Network only (GPS is off)',
  };
  static const _uploadErrorText = {
    'NETWORK': 'No internet',
    'SERVER': 'Server problem',
    'AUTH_EXPIRED': 'Upload permission expired (open the app)',
    'AUTH_REVOKED': 'Upload permission ended (open the app)',
    'ACCOUNT_INACTIVE': 'Account not active',
    'REFUSED': 'Some data was refused by the server',
  };
  static const _decisionText = {
    TrackingDecision.accepted: 'Accepted (point stored)',
    TrackingDecision.below50m: 'Below 50 m (not stored)',
    TrackingDecision.lowAccuracy: 'Low accuracy (rejected)',
    TrackingDecision.jump: 'GPS jump (rejected)',
    TrackingDecision.stationary: 'Stationary (not stored)',
    TrackingDecision.validationPending: 'Waiting for a second reading',
  };

  @override
  Widget build(BuildContext context) {
    final style = Theme.of(context).textTheme.bodyMedium;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: AdinnColors.muted);
    final d = t.diagnostics;
    final mode = t.serviceMode;
    final motion = mode == TrackingCaptureMode.motion;
    final health = t.health;
    final modeText = mode == null
        ? context.ui('Not reported')
        : motion
            ? context.ui('Movement-based (check every 30 s, store after 50 m)')
            : context.ui('Interval (about every 10 min)');
    Widget row(String key, String label, String value) => Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(flex: 2, child: Text(context.ui(label), style: muted)),
            Expanded(flex: 3, child: Text(value, key: ValueKey('tracking-detail-$key'), style: style)),
          ]),
        );
    final upload = t.pending > 0
        ? context.uf('{0} point(s) waiting', [t.pending])
        : t.lastSyncAt != null
            ? '${context.ui('Sent')} ${_time(t.lastSyncAt)}'
            : '—';
    return Card(
      key: const ValueKey('tracking-details'),
      margin: const EdgeInsets.only(top: 16),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(context.ui('Tracking details'), style: style?.copyWith(fontWeight: FontWeight.w600)),
          row('health', 'Status', health == null ? '—' : context.ui(_healthText[health]!)),
          row('mode', 'Capture mode', modeText),
          row('monitor', 'Last monitoring cycle', _time(d?.lastMonitorAt)),
          row('fix', 'Last accepted GPS', _time(t.lastFixAt)),
          if (motion) ...[
            row('decision', 'Last decision', d?.lastDecision == null ? '—' : context.ui(_decisionText[d!.lastDecision]!)),
            row('distance', 'Distance from last stored point', d?.lastDistanceM == null ? '—' : '${d!.lastDistanceM} m${d.lastAccuracyM == null ? '' : ' · ±${d.lastAccuracyM} m'}'),
            row('counts', 'Accepted / rejected / not stored', d == null ? '—' : '${d.acceptedCount} / ${d.rejectedCount} / ${d.skippedCount}'),
            // GPS health and service health are separate facts: a heartbeat says the service runs, not that GPS works.
            row('valid-gps', 'Last usable GPS reading', _time(t.lastObservedAt)),
            row('heartbeat', 'Last heartbeat', _time(t.lastHeartbeatAt)),
            row('recovery', 'GPS recheck', d == null
                ? '—'
                : d.gpsRecovering
                    ? context.ui('Running now')
                    : d.recoveryCount == 0
                        ? context.ui('Not needed')
                        : context.uf('{0} time(s), last {1}', [d.recoveryCount, _time(d.lastRecoveryAt)])),
            if (d?.degradedSource != null) row('source', 'Location source', context.ui(_sourceText[d!.degradedSource] ?? d.degradedSource!)),
            row('hb-pending', 'Heartbeats waiting', '${d?.pendingHeartbeats ?? 0}'),
          ],
          row('upload', 'Upload status', upload),
          if (t.uploadError != null) row('upload-error', 'Last upload problem', context.ui(_uploadErrorText[t.uploadError] ?? t.uploadError!)),
          if (t.serviceStartError != null) row('fg-error', 'Service start problem', t.serviceStartError!),
          const SizedBox(height: 6),
          Text(context.ui('A check of the location is not a new point: a point is stored only after real movement. A heartbeat is not a location.'), style: muted),
        ]),
      ),
    );
  }
}
