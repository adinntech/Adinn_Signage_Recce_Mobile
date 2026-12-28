/// Phase 3e: tracking diagnostics reported by the Android service and the phone-side Tracking Health Monitor.
///
/// Monitoring, GPS acceptance and server sync are separate facts: a monitoring cycle does not mean a new point, a heartbeat is never
/// a location, a queued point is not synced. Every value here comes from the service status map; nothing is guessed (null = not
/// reported, e.g. an older build or INTERVAL mode). No coordinate and no token is part of it.
library;

/// What the MOTION engine decided for the last judged reading (mirrors Kotlin `Decision`).
enum TrackingDecision {
  accepted('ACCEPTED'),
  below50m('BELOW_50M'),
  lowAccuracy('LOW_ACCURACY'),
  jump('JUMP'),
  stationary('STATIONARY'),
  validationPending('VALIDATION_PENDING');

  const TrackingDecision(this.wire);
  final String wire;
  static TrackingDecision? parse(Object? v) {
    for (final d in values) {
      if (d.wire == v) return d;
    }
    return null;
  }
}

class TrackingDiagnostics {
  const TrackingDiagnostics({
    this.serviceStartedAt,
    this.lastMonitorAt,
    this.lastDecision,
    this.acceptedCount = 0,
    this.rejectedCount = 0,
    this.skippedCount = 0,
    this.lastDistanceM,
    this.lastAccuracyM,
    this.permission,
    this.gpsOn,
    this.gpsRecovering = false,
    this.lastRecoveryAt,
    this.recoveryCount = 0,
    this.degradedSource,
    this.pendingHeartbeats = 0,
  });

  final DateTime? serviceStartedAt;
  /// Last time the service really judged a reading (MOTION) or opened an acquisition window (INTERVAL).
  final DateTime? lastMonitorAt;
  final TrackingDecision? lastDecision;
  final int acceptedCount, rejectedCount, skippedCount;
  /// Distance of the last judged reading from the last STORED point (rounded metres); null = none / not reported.
  final int? lastDistanceM;
  final int? lastAccuracyM;
  final bool? permission, gpsOn;
  /// GPS recovery: a temporary high-accuracy burst runs now (stationary, no usable low-power reading for 5 min); when the last one
  /// started and how many ran in this tracking run.
  final bool gpsRecovering;
  final DateTime? lastRecoveryAt;
  final int recoveryCount;
  /// Weaker location source the phone has now: 'PASSIVE_ONLY' | 'NETWORK_ONLY'; null = normal / not reported.
  final String? degradedSource;
  /// Status-only heartbeats still waiting on the phone (not yet accepted by the server).
  final int pendingHeartbeats;

  static DateTime? _at(Object? v) => v is int && v > 0 ? DateTime.fromMillisecondsSinceEpoch(v) : null;
  static int _n(Object? v) => v is int && v >= 0 ? v : 0;

  /// Reads the Kotlin `status()` map. Missing keys (older service) stay null / 0.
  factory TrackingDiagnostics.fromStatus(Map<String, dynamic> st) => TrackingDiagnostics(
        serviceStartedAt: _at(st['serviceStartedAt']),
        lastMonitorAt: _at(st['lastMonitorAt']),
        lastDecision: TrackingDecision.parse(st['lastDecision']),
        acceptedCount: _n(st['acceptedCount']),
        rejectedCount: _n(st['rejectedCount']),
        skippedCount: _n(st['skippedCount']),
        lastDistanceM: st['lastDistanceM'] is int ? st['lastDistanceM'] as int : null,
        lastAccuracyM: st['lastAccuracyM'] is int ? st['lastAccuracyM'] as int : null,
        permission: st['permission'] is bool ? st['permission'] as bool : null,
        gpsOn: st['gpsOn'] is bool ? st['gpsOn'] as bool : null,
        gpsRecovering: st['gpsRecovering'] == true,
        lastRecoveryAt: _at(st['lastRecoveryAt']),
        recoveryCount: _n(st['recoveryCount']),
        degradedSource: st['monitoringDegraded'] is String && (st['monitoringDegraded'] as String).isNotEmpty ? st['monitoringDegraded'] as String : null,
        pendingHeartbeats: _n(st['pendingHeartbeats']),
      );

  @override
  bool operator ==(Object other) =>
      other is TrackingDiagnostics &&
      other.serviceStartedAt == serviceStartedAt &&
      other.lastMonitorAt == lastMonitorAt &&
      other.lastDecision == lastDecision &&
      other.acceptedCount == acceptedCount &&
      other.rejectedCount == rejectedCount &&
      other.skippedCount == skippedCount &&
      other.lastDistanceM == lastDistanceM &&
      other.lastAccuracyM == lastAccuracyM &&
      other.permission == permission &&
      other.gpsOn == gpsOn &&
      other.gpsRecovering == gpsRecovering &&
      other.lastRecoveryAt == lastRecoveryAt &&
      other.recoveryCount == recoveryCount &&
      other.degradedSource == degradedSource &&
      other.pendingHeartbeats == pendingHeartbeats;

  @override
  int get hashCode => Object.hash(serviceStartedAt, lastMonitorAt, lastDecision, acceptedCount, rejectedCount, skippedCount, lastDistanceM, lastAccuracyM, permission, gpsOn,
      gpsRecovering, lastRecoveryAt, recoveryCount, degradedSource, pendingHeartbeats);
}

/// One state for the status screen, chosen from proven facts in a fixed order (the first that applies wins).
enum TrackingHealthState {
  locationPermissionRequired('LOCATION_PERMISSION_REQUIRED'),
  locationUnavailable('LOCATION_UNAVAILABLE'),
  monitoringInterrupted('MONITORING_INTERRUPTED'),
  gpsRecovering('GPS_RECOVERING'),
  gpsValidationPending('GPS_VALIDATION_PENDING'),
  uploadPending('UPLOAD_PENDING'),
  stationary('STATIONARY'),
  serverSynced('SERVER_SYNCED'),
  monitoringActive('MONITORING_ACTIVE');

  const TrackingHealthState(this.wire);
  final String wire;
}

/// Phone-side health. Order: permission > location off > interrupted > GPS recovery burst running > departure being validated >
/// points waiting to upload > stationary > everything stored is on the server > monitoring. `null` when tracking is not running.
TrackingHealthState? trackingHealthOf({
  required bool tracking,
  required bool interrupted,
  required String? fault,
  required int pending,
  required String? motionState,
  required DateTime? lastFixAt,
  required DateTime? lastSyncAt,
  TrackingDiagnostics? diag,
}) {
  if (!tracking) return null;
  if (diag?.permission == false || fault == 'PERMISSION_DENIED') return TrackingHealthState.locationPermissionRequired;
  if (fault == 'GPS_DISABLED' || fault == 'LOCATION_UNAVAILABLE' || (diag?.gpsOn == false && fault != null)) return TrackingHealthState.locationUnavailable;
  if (interrupted) return TrackingHealthState.monitoringInterrupted;
  if (diag?.gpsRecovering == true) return TrackingHealthState.gpsRecovering;
  if (diag?.lastDecision == TrackingDecision.validationPending) return TrackingHealthState.gpsValidationPending;
  if (pending > 0) return TrackingHealthState.uploadPending;
  if (motionState == 'STATIONARY') return TrackingHealthState.stationary;
  if (lastSyncAt != null && (lastFixAt == null || !lastSyncAt.isBefore(lastFixAt))) return TrackingHealthState.serverSynced;
  return TrackingHealthState.monitoringActive;
}


/// The one-line tracking status on the project screen (Resume appears ONLY for [recoveryRequired]).
enum TrackingLineState { recoveryRequired, locationBlocked, gpsWeak, pendingSync, interrupted, active }

/// Chosen from proven facts only. GPS Weak = the service is still monitoring (fresh monitor time) but its last reading was refused for
/// accuracy: the service is NOT reported as stopped. Pending Sync = points wait on the phone while the upload is offline / behind.
TrackingLineState trackingLineOf({
  required bool recoveryRequired,
  required bool interrupted,
  required String? fault,
  required int pending,
  required bool offline,
  required DateTime? lastSyncAt,
  required DateTime now,
  TrackingDiagnostics? diag,
}) {
  if (recoveryRequired) return TrackingLineState.recoveryRequired;
  if (diag?.permission == false || const {'PERMISSION_DENIED', 'GPS_DISABLED', 'LOCATION_UNAVAILABLE', 'NOTIFICATION_DENIED'}.contains(fault)) return TrackingLineState.locationBlocked;
  final monitoring = diag?.lastMonitorAt != null && now.difference(diag!.lastMonitorAt!) <= const Duration(minutes: 5);
  if (monitoring && diag.lastDecision == TrackingDecision.lowAccuracy) return TrackingLineState.gpsWeak;
  if (pending > 0 && (offline || lastSyncAt == null || now.difference(lastSyncAt) > const Duration(minutes: 2))) return TrackingLineState.pendingSync;
  if (interrupted) return TrackingLineState.interrupted;
  return TrackingLineState.active;
}
