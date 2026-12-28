import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:geolocator/geolocator.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/network/api_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../data/models/models.dart' show GeoFix;
import 'native_tracking.dart';
import 'recce_api.dart';
import 'tracking_health.dart';
import 'tracking_store.dart';

/// Where periodic positions come from. The real one is a single Android foreground service for the whole device (one notification, one
/// GPS stream), however many projects are active; tests give a fake.
abstract class PositionSource {
  /// Starts delivering positions; [onFault] gets the reason when GPS stops working (disabled, permission lost, service ended).
  void start({required Duration interval, required void Function(GeoFix fix) onFix, required void Function(String reason) onFault});
  Future<void> stop();
}

class GeolocatorPositionSource implements PositionSource {
  StreamSubscription<Position>? _sub;

  @override
  void start({required Duration interval, required void Function(GeoFix fix) onFix, required void Function(String reason) onFault}) {
    _sub?.cancel();
    // Android 13+: the ongoing tracking notification is only visible once notifications are allowed (asked when the person presses
    // Start, never at app launch). Tracking itself does not depend on the answer.
    if (defaultTargetPlatform == TargetPlatform.android) unawaited(Permission.notification.request().then((_) {}, onError: (_) {}));
    final settings = defaultTargetPlatform == TargetPlatform.android
        ? AndroidSettings(
            accuracy: LocationAccuracy.high,
            distanceFilter: 0,
            intervalDuration: interval,
            forceLocationManager: true,
            // The visible, ongoing notification that keeps tracking honest: the person can always see it is on.
            foregroundNotificationConfig: const ForegroundNotificationConfig(
              notificationTitle: 'Adinn Recce: project in progress',
              notificationText: 'Live tracking is ON while your project is started. End the project to stop.',
              notificationChannelName: 'Recce live tracking',
              setOngoing: true,
            ),
          )
        : LocationSettings(accuracy: LocationAccuracy.high, distanceFilter: 0);
    _sub = Geolocator.getPositionStream(locationSettings: settings).listen(
      (p) => onFix(GeoFix(latitude: p.latitude, longitude: p.longitude, accuracyM: p.accuracy, capturedAt: p.timestamp.toLocal())),
      onError: (Object e) => onFault(e is LocationServiceDisabledException ? 'GPS_DISABLED' : e is PermissionDeniedException ? 'PERMISSION_DENIED' : e is TimeoutException ? 'TIMEOUT' : 'SERVICE_INTERRUPTED'),
      onDone: () => onFault('SERVICE_INTERRUPTED'),
    );
  }

  @override
  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
  }
}

/// Metadata keys the Android service records on a reading (kept through the Flutter hand-over queue; Phase 2 fix).
const nativeFixMeta = ['provider', 'speed', 'bearing', 'mock', 'fixAgeMs', 'captureReason', 'motionState', 'captureMode', 'elapsedMs', 'seq', 'streamId', 'configVersion'];

/// Reasons every tracking server accepts; newer ones (final reading before the automatic End, stationary stay update) only after the
/// server announced it understands them (an older server refuses the whole batch on an unknown value).
const _baseReasons = {'SCHEDULED', 'REFINED', 'RESUMED'};
const _newerReasons = {'AUTO_END_FINAL', 'STAY_UPDATE'};

/// The metadata of one queued reading that may go to the server (strict body: only known fields, valid types and ranges).
Map<String, Object?> fixMetaForUpload(Map<String, dynamic> e, bool serverKnowsMotion) {
  final out = <String, Object?>{};
  final provider = e['provider'];
  if (provider is String && provider.isNotEmpty) out['provider'] = provider.length > 30 ? provider.substring(0, 30) : provider;
  final speed = e['speed'];
  if (speed is num && speed >= 0 && speed <= 300) out['speed'] = speed;
  final bearing = e['bearing'];
  if (bearing is num && bearing >= 0 && bearing <= 360) out['bearing'] = bearing;
  if (e['mock'] is bool) out['mock'] = e['mock'];
  final age = e['fixAgeMs'];
  if (age is int && age >= 0 && age <= 24 * 3600 * 1000) out['fixAgeMs'] = age;
  final reason = e['captureReason'];
  if (reason is String && (_baseReasons.contains(reason) || (serverKnowsMotion && _newerReasons.contains(reason)))) out['captureReason'] = reason;
  if (serverKnowsMotion) {
    for (final k in ['motionState', 'captureMode']) {
      if (e[k] is String) out[k] = e[k];
    }
    // Phase 4: the queue position from the Android service (the server shows holes in the sequence) and the config version.
    final seq = e['seq'], stream = e['streamId'], cv = e['configVersion'];
    if (seq is int && seq >= 1 && stream is String && stream.length >= 4 && stream.length <= 80) {
      out['seq'] = seq;
      out['streamId'] = stream;
    }
    if (cv is int && cv >= 1 && cv <= 9) out['configVersion'] = cv;
  }
  return out;
}

/// Why tracking is not working right now, as far as the phone can tell. Never guessed: [unknown] when nothing points to a cause.
enum TrackingCause { none, gpsDisabled, permissionDenied, notificationDenied, recoveryRequired, offline, syncPending, serviceInterrupted, unknown }

/// Fault set by the phone itself when Android refuses the notification permission: the mandatory visible tracking notification
/// cannot be shown, so no location is collected (never silent tracking). Cleared by [TrackingController.restart] once allowed.
const kNotificationDenied = 'NOTIFICATION_DENIED';

/// Phase 5: the app found a started project whose tracking service is no longer running (Force Stop, phone restart, or the phone
/// ended it). Nothing restarts it silently: the person chooses Resume tracking or End project. Reported to the server as a fault.
const kRecoveryRequired = 'RECOVERY_REQUIRED';
const kRecoveryResumed = 'RECOVERY_RESUMED';
const _recoveryFaults = {kRecoveryRequired, kRecoveryResumed};

/// Android 13+ notification permission (older Android grants it at install). Any error = not allowed (fail closed).
Future<bool> systemNotificationAllowed() async {
  try {
    return (await Permission.notification.status).isGranted;
  } catch (_) {
    return false;
  }
}

/// Live GPS tracking of every ACTIVE project session of this login: one device service, one saved queue per person,
/// server-validated sessions. Lives in [LiveServices] (not in a widget), so moving between screens never stops it.
class TrackingController extends ChangeNotifier with WidgetsBindingObserver {
  TrackingController(this._api, {PositionSource? source, NativeTracking? native, TrackingStore? store, this.captureInterval = const Duration(minutes: 10), this.alertAfter = const Duration(minutes: 15), DateTime Function()? clock, this.batchSize = 100, this.captureMode = TrackingCaptureMode.interval, Future<bool> Function()? notificationAllowed})
      : _source = source ?? GeolocatorPositionSource(),
        // The real notification check runs only with the real collectors (an injected fake source means a test or another platform).
        _notificationAllowed = notificationAllowed ?? (source == null && defaultTargetPlatform == TargetPlatform.android ? systemNotificationAllowed : null),
        // The Android service is used only with the real source (an injected fake source means a test or another platform).
        _native = native ?? (source == null && MethodChannelNativeTracking.supported ? MethodChannelNativeTracking() : null),
        _store = store ?? TrackingStore(),
        _now = clock ?? DateTime.now;

  final RecceApi _api;
  final PositionSource _source;
  final Future<bool> Function()? _notificationAllowed;
  final NativeTracking? _native;
  var _nativeOn = false;
  Timer? _drainTimer;
  /// True while the service uploads by itself with a grant; Flutter then never drains its queue (one owner at a time).
  var _nativeUploads = false;
  String _grant = '';
  int _nativePending = 0;
  final TrackingStore _store;
  final DateTime Function() _now;
  final Duration captureInterval, alertAfter;
  final int batchSize;

  /// Capture mode forced by the caller (tests / staging). [TrackingCaptureMode.interval] = let the server decide: MOTION is used only
  /// when the tracking grant says so; without a grant (older server, refused, offline) the service keeps INTERVAL.
  /// The in-app fallback source always works by interval.
  final TrackingCaptureMode captureMode;
  TrackingCaptureMode _grantMode = TrackingCaptureMode.interval;
  int _grantConfig = 1;

  /// Tracking config version handed to the service: the grant's version, only with a MOTION grant the service uploads with.
  int get effectiveConfigVersion => _grant.isNotEmpty && effectiveCaptureMode == TrackingCaptureMode.motion ? _grantConfig : 1;

  /// The mode actually handed to the service.
  TrackingCaptureMode get effectiveCaptureMode =>
      captureMode == TrackingCaptureMode.motion ? TrackingCaptureMode.motion : (_grant.isNotEmpty ? _grantMode : TrackingCaptureMode.interval);

  /// Called with the ids of sessions the server says are no longer active (ended by Operations or on another device).
  void Function(Set<String> endedSessionIds)? onSessionsEnded;

  final _sessions = <String, String>{}; // session id -> project id
  var _tracking = false;
  var _user = '';
  var _generation = 0;
  var _n = 0;
  var _failures = 0;
  var _flushing = false;
  /// The server answered with capability flags (it understands motion state and the newer capture reasons).
  var _serverKnowsMotion = false;
  Timer? _retry;
  DateTime? _lastFixAt, _since, _lastSyncAt;
  String? _fault;
  bool _offline = false;
  ({String siteId, String projectId})? _openShop;
  final _started = Stopwatch()..start();

  static const _deviceKey = 'tracking_device_id';

  /// Stable per install (saved once); sent so the server can tell phones apart.
  String deviceId = '';

  bool get tracking => _tracking;
  int get pending => _store.length + _nativePending;

  /// The Android service sends the points itself (works with the app screen closed).
  bool get backgroundUpload => _nativeUploads;
  DateTime? get lastFixAt => _lastFixAt;
  DateTime? get lastSyncAt => _lastSyncAt;
  Set<String> get activeSessionIds => _sessions.keys.toSet();
  Set<String> get activeProjectIds => _sessions.values.toSet();
  String? get fault => _fault;
  /// The last upload failed for lack of network (points stay on the phone).
  bool get offline => _offline;
  TrackingLineState get line => trackingLineOf(recoveryRequired: recoveryRequired, interrupted: interrupted, fault: _fault, pending: pending, offline: _offline, lastSyncAt: _lastSyncAt, now: _now(), diag: _diag);

  /// Android diagnostics from the service (no coordinates, no tokens). [batteryRestricted] true = the phone may stop the service in the
  /// background (battery optimisation); [lastExitReason] = the code Android gave when it last ended this app's process (API 30+).
  bool? get batteryRestricted => _batteryRestricted;
  int? get lastExitReason => _lastExitReason;
  String? get serviceStartError => _fgError;
  /// The last time the phone stopped the tracking service while a project was started (start of the silent period, and when the
  /// service ran again). Reported by the service itself from its own heartbeat; null when no such stop is known.
  DateTime? get interruptedFrom => _interruptedFrom;
  DateTime? get interruptedTo => _interruptedTo;
  DateTime? _interruptedFrom, _interruptedTo;
  bool? _batteryRestricted;
  int? _lastExitReason;
  String? _fgError;

  /// ON while fresh points arrive; Interrupted once no point was taken for [alertAfter] since the last one (or since tracking
  /// started), or a fault was reported. An interruption never ends the work session.
  bool get interrupted {
    if (!_tracking) return false;
    if (_fault != null) return true;
    final ref = _evidenceAt();
    return ref != null && _now().difference(ref) > alertAfter;
  }

  /// INTERVAL: the last stored point (or tracking start), unchanged. MOTION (reported by the service): no point is stored while the
  /// person stays in one place, so the newest of point / usable GPS reading counts. A service heartbeat only proves the service runs,
  /// never that GPS works, so it is NOT evidence (approved rule: a fresh heartbeat must not hide a GPS monitoring stall).
  DateTime? _evidenceAt() {
    final base = _lastFixAt ?? _since;
    if (_serviceMode != TrackingCaptureMode.motion) return base;
    DateTime? best = base;
    for (final d in [_lastFixAt, _lastObservedAt]) {
      if (d != null && (best == null || d.isAfter(best))) best = d;
    }
    return best;
  }

  /// The mode the running service reports (null = unknown / older service: treated as INTERVAL).
  TrackingCaptureMode? get serviceMode => _serviceMode;
  DateTime? get lastObservedAt => _lastObservedAt;
  DateTime? get lastHeartbeatAt => _lastHeartbeatAt;
  TrackingCaptureMode? _serviceMode;
  DateTime? _lastObservedAt, _lastHeartbeatAt;

  /// Phase 3e diagnostics from the service status (null = older service / not read yet). Status only: no coordinates.
  TrackingDiagnostics? get diagnostics => _diag;
  /// Motion state the service last reported ('MOVING', 'STATIONARY', ...); null in INTERVAL mode or before the first reading.
  String? get motionState => _motionState;
  TrackingDiagnostics? _diag;
  String? _motionState;

  /// Upload problem the service reported for its last attempt (NETWORK | SERVER | AUTH_EXPIRED | ...); null = none / not reported.
  String? get uploadError => _uploadError;
  String? _uploadError;

  /// Phone-side Tracking Health Monitor (see [trackingHealthOf]); null while tracking is off.
  TrackingHealthState? get health => trackingHealthOf(
        tracking: _tracking, interrupted: interrupted, fault: _fault, pending: pending, motionState: _motionState,
        lastFixAt: _lastFixAt, lastSyncAt: _lastSyncAt, diag: _diag);

  /// The best known cause, in this order: a reported GPS fault, no internet for the upload, points still waiting, no point at all.
  TrackingCause get cause {
    if (!_tracking) return TrackingCause.none;
    switch (_fault) {
      case 'GPS_DISABLED':
        return TrackingCause.gpsDisabled;
      case 'PERMISSION_DENIED':
        return TrackingCause.permissionDenied;
      case 'SERVICE_INTERRUPTED':
        return TrackingCause.serviceInterrupted;
      case kNotificationDenied:
        return TrackingCause.notificationDenied;
      case kRecoveryRequired:
        return TrackingCause.recoveryRequired;
    }
    if (_offline) return TrackingCause.offline;
    if (interrupted) return TrackingCause.unknown;
    if (pending > 0) return TrackingCause.syncPending;
    return TrackingCause.none;
  }

  Future<void> _ensureDeviceId() async {
    if (deviceId.isNotEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      var id = prefs.getString(_deviceKey);
      if (id == null || id.isEmpty) {
        id = 'dev-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}-${Random.secure().nextInt(1 << 32).toRadixString(36)}';
        await prefs.setString(_deviceKey, id);
      }
      deviceId = id;
    } catch (_) {
      deviceId = 'dev-${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}';
    }
  }

  /// The signed-in person. Opens ONLY their queue; another person's waiting points stay on the phone, unread and unsent.
  Future<void> bind(String userId) async {
    if (_user == userId) return;
    // The same person signs in again after an expired login: the running service is kept and taken over (no stop, no gap).
    final adopt = _detachedFor == userId;
    if (adopt) _detachedFor = null;
    await stopAll();
    _adopting = adopt;
    await _ensureDeviceId();
    _user = userId;
    await _store.bind(userId);
    // Points the service saved for this person earlier and could not send: taken over by this queue when the service is not running.
    final native = _native;
    if (native != null) {
      final st = await native.status(userId);
      if (st['active'] != true) await drainNative(force: true);
    }
    notifyListeners();
    if (!_store.isEmpty) unawaited(flush()); // points of this person from an earlier sign in
  }

  /// Gives the sessions that are active right now (from the server answers). Starts the device service for the first one, keeps it
  /// for more, stops it when none is left. Never creates a session.
  Future<void> sync(Map<String, String> active) async {
    final gone = Map<String, String>.of(_sessions)..removeWhere((k, _) => active.containsKey(k));
    // The project of an open shop ended: the open shop interaction ends with it.
    final open = _openShop;
    if (open != null && gone.containsValue(open.projectId) && !active.containsValue(open.projectId)) {
      await _shopEvent(open.siteId, open.projectId, 'CLOSE', 'SESSION_ENDED', sessions: gone.entries.where((e) => e.value == open.projectId).map((e) => e.key).toList());
    }
    final changed = !(_sessions.length == active.length && _sessions.keys.every(active.containsKey));
    // Points the service took under the OLD session set keep that set: they are drained before the new set is handed over.
    if (changed && _nativeOn && !_nativeUploads) await drainNative();
    _sessions
      ..clear()
      ..addAll(active);
    if (_adopting && _sessions.isEmpty) {
      // The service left running while signed out has no active session any more (ended by the server meanwhile): stop it now.
      _adopting = false;
      await _native?.stop();
      await drainNative(force: true);
    } else if (_sessions.isNotEmpty && !_tracking) {
      _adopting = false;
      _startSource();
    } else if (_sessions.isEmpty && _tracking) {
      await _stopService();
    } else if (changed && _nativeOn) {
      // The service stamps every later point with the NEW set; earlier points keep theirs (already in the queue).
      await _native!.start(userId: _user, deviceId: deviceId, interval: captureInterval, sessionIds: _sessions.keys.toList(), baseUrl: ApiConfig.baseUrl, grant: _grant, captureMode: effectiveCaptureMode, configVersion: effectiveConfigVersion);
    }
    notifyListeners();
    if (!_store.isEmpty) unawaited(flush());
    if (_sessions.isEmpty && !_tracking) unawaited(sendWaitingEvidence());
  }

  DateTime? _evidenceTriedAt;

  /// After End: stop evidence the service could not send any more (offline) goes out with a fresh upload permission. Collects nothing,
  /// starts no service; at most one try every 2 minutes. What is not acknowledged stays encrypted on the phone.
  Future<void> sendWaitingEvidence() async {
    final native = _native;
    if (native is! EvidenceUpload || _user.isEmpty || _disposed) return;
    final last = _evidenceTriedAt;
    if (last != null && _now().difference(last) < const Duration(minutes: 2)) return;
    final user = _user;
    final st = await native!.status(user);
    final waiting = st['evidencePending'];
    if (waiting is! int || waiting <= 0 || st['running'] == true || user != _user || _sessions.isNotEmpty) return;
    _evidenceTriedAt = _now();
    try {
      await _ensureDeviceId();
      final g = await _api.trackingGrant(deviceId) ?? '';
      if (g.isEmpty || user != _user || _sessions.isNotEmpty) return;
      await (native as EvidenceUpload).flushEvidence(userId: user, deviceId: deviceId, baseUrl: ApiConfig.baseUrl, grant: g);
    } catch (_) {/* offline or refused: tried again on a later refresh */}
  }

  void _startSource() {
    _tracking = true;
    _fault = null;
    _since = _now();
    if (_notificationAllowed != null) {
      unawaited(_gatedStart());
      return;
    }
    _beginCollection();
  }

  /// Phase 2: the tracking notification must be visible. Without the permission nothing is collected and the fault is shown
  /// (the person allows it on the Tracking Status screen; [restart] then starts collecting).
  Future<void> _gatedStart() async {
    final gen = _generation;
    final ok = await _notificationAllowed!();
    if (gen != _generation || !_tracking) return;
    if (!ok) {
      _fault = kNotificationDenied;
      notifyListeners();
      return;
    }
    _beginCollection();
  }

  void _beginCollection() {
    final native = _native;
    if (native != null && _user.isNotEmpty) {
      unawaited(_startNative(native));
      return;
    }
    _source.start(interval: captureInterval, onFix: _onFix, onFault: _onFault);
  }

  /// True while a started project waits for the person to resume tracking after the phone stopped the service (see [resumeRecovery]).
  bool get recoveryRequired => _fault == kRecoveryRequired;
  var _userStart = false;

  /// The person pressed Start (or Resume) just now: the next service start is theirs, never a recovery prompt.
  void noteUserStart() => _userStart = true;

  /// "Resume tracking" on the recovery prompt: the service starts again (visible notification) and the server is told.
  Future<void> resumeRecovery() async {
    if (!recoveryRequired || _sessions.isEmpty) return;
    _fault = null;
    _userStart = true;
    _queueFault(kRecoveryResumed);
    await restart();
  }

  /// The recovery prompt is shown only while the service is really gone. When the service runs again (Android restarted it on its
  /// own after a process kill) the prompt is withdrawn and the running service is taken over with the SAME sessions: nothing is
  /// started here that was not already running, no session is created. Called on app resume.
  Future<void> recheckRecovery() async {
    final native = _native;
    if (native == null || !recoveryRequired || _sessions.isEmpty || _user.isEmpty) return;
    final gen = _generation;
    final st = await native.status(_user);
    if (gen != _generation || !recoveryRequired) return;
    if (st['active'] == true && st['running'] == true) {
      _fault = null;
      _userStart = true; // the service already runs: _startNative hands it the current sessions and grant only
      notifyListeners();
      await _startNative(native);
    }
  }

  void _queueFault(String reason) {
    if (_user.isEmpty || _sessions.isEmpty) return;
    unawaited(_store.add({'kind': 'fault', 'eventId': _eventId(), 'at': _now().toUtc().toIso8601String(), 'reason': reason, 'sessionIds': _sessions.keys.toList()}).then((_) => flush()));
  }

  /// The Android service is the ONLY collector while it runs; the in-app stream is the fallback when it cannot start.
  Future<void> _startNative(NativeTracking native) async {
    final gen = _generation;
    if (!_userStart) {
      // Phase 5: the saved configuration says tracking runs, but the service is gone (Force Stop / restart / killed). Ask, never restart.
      final st = await native.status(_user);
      if (gen != _generation || !_tracking) return;
      if (st['active'] == true && st['running'] == false) {
        _fault = kRecoveryRequired;
        _queueFault(kRecoveryRequired);
        // Watches app resume so a service that Android itself brought back meanwhile (START_STICKY after a process kill, never
        // after a Force Stop) hides the prompt instead of asking the person to resume a service that already runs.
        try {
          WidgetsBinding.instance.addObserver(this);
        } catch (_) {}
        notifyListeners();
        return;
      }
    }
    _userStart = false;
    _grant = await _fetchGrant();
    if (gen != _generation || !_tracking) return;
    final ok = await native.start(userId: _user, deviceId: deviceId, interval: captureInterval, sessionIds: _sessions.keys.toList(), baseUrl: ApiConfig.baseUrl, grant: _grant, captureMode: effectiveCaptureMode, configVersion: effectiveConfigVersion);
    if (gen != _generation || !_tracking) {
      if (ok && !_tracking) await native.stop();
      return;
    }
    if (!ok) {
      _source.start(interval: captureInterval, onFix: _onFix, onFault: _onFault);
      return;
    }
    _nativeOn = true;
    _nativeUploads = _grant.isNotEmpty;
    try {
      WidgetsBinding.instance.addObserver(this);
    } catch (_) {}
    _drainTimer?.cancel();
    _drainTimer = Timer.periodic(const Duration(seconds: 30), (_) => unawaited(pollNative()));
    await pollNative();
  }

  /// A new background-upload permission for this phone ('' when the server refuses or is unreachable: Flutter then uploads).
  Future<String> _fetchGrant() async {
    if (_user.isEmpty) return '';
    await _ensureDeviceId();
    try {
      final g = (await _api.trackingGrant(deviceId)) ?? '';
      _grantMode = g.isEmpty ? TrackingCaptureMode.interval : TrackingCaptureMode.parse(_api.lastGrantCaptureMode);
      _grantConfig = g.isEmpty ? 1 : _api.lastGrantConfigVersion;
      return g;
    } catch (_) {
      _grantMode = TrackingCaptureMode.interval;
      _grantConfig = 1;
      return '';
    }
  }

  /// Reads the service state for the screen. In upload mode the service owns its queue; when its permission ran out the app asks for
  /// a new one, and if that fails it takes the queue over (hand-over drain), so the points are never stuck and never sent twice.
  Future<void> pollNative() async {
    final native = _native;
    if (native == null || !_nativeOn || _disposed || _user.isEmpty) return;
    final user = _user;
    if (!_nativeUploads) {
      // Hand-over mode: the queue comes through drain, but the service diagnostics (interruption, battery, foreground refusal) are still read.
      final st = await native.status(user);
      if (user == _user && st.isNotEmpty) {
        final m = _readMotion(st);
        if (_readDiagnostics(st) || m) notifyListeners();
      }
      return drainNative();
    }
    final st = await native.status(user);
    if (user != _user || st.isEmpty) return;
    if (st['needsGrant'] == true || st['uploading'] == false) {
      final g = await _fetchGrant();
      if (user != _user) return;
      if (g.isNotEmpty) {
        _grant = g;
        await native.start(userId: user, deviceId: deviceId, interval: captureInterval, sessionIds: _sessions.keys.toList(), baseUrl: ApiConfig.baseUrl, grant: g, captureMode: effectiveCaptureMode, configVersion: effectiveConfigVersion);
      } else {
        _nativeUploads = false;
        _grant = '';
        // MOTION is tied to the grant: without one the service falls back to the legacy INTERVAL capture (Flutter uploads its queue).
        if (TrackingCaptureMode.parse(st['captureMode']) != effectiveCaptureMode) {
          await native.start(userId: user, deviceId: deviceId, interval: captureInterval, sessionIds: _sessions.keys.toList(), baseUrl: ApiConfig.baseUrl, grant: '', captureMode: effectiveCaptureMode, configVersion: effectiveConfigVersion);
        }
        return drainNative();
      }
    }
    DateTime? at(Object? v) => v is int && v > 0 ? DateTime.fromMillisecondsSinceEpoch(v) : null;
    _lastFixAt = at(st['lastFixAt']) ?? _lastFixAt;
    _lastSyncAt = at(st['lastSyncAt']) ?? _lastSyncAt;
    _readMotion(st);
    _offline = st['uploadError'] == 'NETWORK';
    final ue = st['uploadError'];
    _uploadError = ue is String && ue.isNotEmpty ? ue : null;
    final f = st['fault'];
    _fault = f is String && f.isNotEmpty ? f : null;
    _nativePending = st['pending'] is int ? st['pending'] as int : 0;
    _readDiagnostics(st);
    if (_fgError != null && _fault == null) _fault = 'SERVICE_INTERRUPTED'; // the service could not go foreground: shown, never hidden
    notifyListeners();
  }

  /// MOTION evidence from the service status (status only, no coordinates); returns true when something changed.
  bool _readMotion(Map<String, dynamic> st) {
    DateTime? at(Object? v) => v is int && v > 0 ? DateTime.fromMillisecondsSinceEpoch(v) : null;
    final before = [_serviceMode, _lastObservedAt, _lastHeartbeatAt, _diag, _motionState];
    _serviceMode = st.containsKey('captureMode') ? TrackingCaptureMode.parse(st['captureMode']) : null;
    _lastObservedAt = at(st['lastObservedAt']) ?? _lastObservedAt;
    _lastHeartbeatAt = at(st['lastHeartbeatAt']) ?? _lastHeartbeatAt;
    _diag = TrackingDiagnostics.fromStatus(st);
    _motionState = st['motionState'] is String ? st['motionState'] as String : null;
    final after = [_serviceMode, _lastObservedAt, _lastHeartbeatAt, _diag, _motionState];
    for (var i = 0; i < before.length; i++) {
      if (before[i] != after[i]) return true;
    }
    return false;
  }

  /// Service diagnostics shown on the status screen; returns true when something changed.
  bool _readDiagnostics(Map<String, dynamic> st) {
    DateTime? at(Object? v) => v is int && v > 0 ? DateTime.fromMillisecondsSinceEpoch(v) : null;
    final before = [_batteryRestricted, _lastExitReason, _interruptedFrom, _interruptedTo, _fgError];
    _batteryRestricted = st['batteryRestricted'] is bool ? st['batteryRestricted'] as bool : null;
    final exit = st['lastExit'];
    _lastExitReason = exit is Map && exit['reason'] is int ? exit['reason'] as int : null;
    _interruptedFrom = at(st['interruptedFrom']);
    _interruptedTo = at(st['interruptedTo']);
    final fg = st['fgError'];
    _fgError = fg is String && fg.isNotEmpty ? fg : null;
    final after = [_batteryRestricted, _lastExitReason, _interruptedFrom, _interruptedTo, _fgError];
    for (var i = 0; i < before.length; i++) {
      if (before[i] != after[i]) return true;
    }
    return false;
  }

  /// Takes what the service saved (also while the app was closed) into this person's queue, then uploads it.
  Future<void> drainNative({bool force = false}) async {
    final native = _native;
    if (native == null || _disposed || _user.isEmpty || _store.user != _user) return;
    if (_nativeUploads && !force) return; // the service sends them itself
    final user = _user;
    final entries = await native.drain(user);
    if (entries.isEmpty) return;
    if (user != _user || _store.user != user) return; // another person signed in meanwhile: nothing is mixed
    DateTime? newestFix;
    String? lastFault;
    for (final e in entries) {
      if (e['kind'] == 'fault') {
        lastFault = e['reason']?.toString();
        await _store.add({'kind': 'fault', 'eventId': e['eventId'], 'at': e['at'], 'reason': e['reason'], 'sessionIds': e['sessionIds'] ?? []});
      } else {
        final at = DateTime.tryParse(e['capturedAt']?.toString() ?? '');
        if (at == null) continue;
        final manual = e['source'] == 'ON_DEMAND'; // a manual reading is not a scheduled one: it never moves the periodic bookkeeping
        if (!manual && (newestFix == null || at.isAfter(newestFix))) newestFix = at;
        if (!manual) lastFault = null;
        // Phase 2: every reading keeps the metadata the service recorded (provider, speed, bearing, motion state, capture reason...).
        await _store.add({'eventId': e['eventId'], 'capturedAt': e['capturedAt'], 'lat': e['lat'], 'lng': e['lng'], 'accuracy': e['accuracy'], 'source': manual ? 'ON_DEMAND' : 'PERIODIC', if (manual) 'captureRequestId': e['captureRequestId'], 'sessionIds': e['sessionIds'] ?? [], for (final k in nativeFixMeta) if (e[k] != null) k: e[k]});
      }
    }
    await native.ack(user); // only after they are saved in the Flutter queue
    if (newestFix != null) _lastFixAt = newestFix.toLocal();
    _fault = lastFault;
    notifyListeners();
    unawaited(flush());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && recoveryRequired && !_nativeOn) unawaited(recheckRecovery());
    if (state == AppLifecycleState.resumed && _nativeOn) unawaited(pollNative());
    if (state == AppLifecycleState.resumed) onResumed?.call();
  }

  /// Called when the app comes back to the front (the project screen re-reads the server's session state: an automatic End at 21:30,
  /// an Operations Force End or an End on another phone while the app was in the background is shown at once). Reads only.
  void Function()? onResumed;

  /// Route of the notification that opened the app ("tracking_status"), once.
  Future<String?> takeLaunchRoute() async => _native?.takeLaunchRoute() ?? Future<String?>.value(null);
  void onNotificationRoute(void Function(String route) l) => _native?.onRoute(l);

  /// "Try again" after the person turned GPS on / allowed the permission: the same stream is opened again. No session is created.
  Future<void> restart() async {
    if (_sessions.isEmpty) return;
    if (_tracking && (_fault == kNotificationDenied || _fault == kRecoveryRequired) && !_nativeOn) {
      // Nothing was collecting (blocked by the notification permission): just try the gated start again.
    } else if (_tracking) {
      if (_nativeOn) {
        await drainNative();
        _nativeOn = false;
        try {
          WidgetsBinding.instance.removeObserver(this);
        } catch (_) {}
      } else {
        await _source.stop();
      }
    }
    _startSource();
    notifyListeners();
    unawaited(flush());
  }

  Future<void> _stopService() async {
    final was = _tracking;
    _tracking = false;
    _lastFixAt = null;
    _since = null;
    _fault = null;
    _serviceMode = null;
    _lastObservedAt = null;
    _lastHeartbeatAt = null;
    _uploadError = null;
    _diag = null;
    _motionState = null;
    _drainTimer?.cancel();
    if (_nativeOn) {
      _nativeOn = false;
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
      await _native?.stop();
      _nativeUploads = false;
      _grant = '';
      _nativePending = 0;
      await drainNative(force: true); // points the service could not send yet move to this queue, nothing is lost
    } else if (was) {
      await _source.stop();
    }
  }

  /// Login expired or ended by the server while a project session is still running (Phase 2 logout guard): the visible Android
  /// service keeps collecting and uploading with its own tracking grant (the server keeps the grants of a field user who has an
  /// active session). Flutter only lets go of it: timers stop, the queue file stays. The next sign-in of the SAME person takes the
  /// service over again; another person signing in stops it. Without a running service this is a normal [stopAll].
  Future<void> detach() async {
    if (!_nativeOn || _user.isEmpty) return stopAll();
    _generation++;
    _retry?.cancel();
    _drainTimer?.cancel();
    try {
      WidgetsBinding.instance.removeObserver(this);
    } catch (_) {}
    _detachedFor = _user;
    _nativeOn = false;
    _nativeUploads = false;
    _grant = '';
    _nativePending = 0;
    _tracking = false;
    _sessions.clear();
    _openShop = null;
    await _store.unbind();
    _user = '';
    _failures = 0;
    _offline = false;
    notifyListeners();
  }

  /// Person whose service was left running by [detach] (null = none).
  String? get detachedFor => _detachedFor;
  String? _detachedFor;
  /// The service of this person was left running and is taken over on the next session answer (or stopped when none is active).
  var _adopting = false;

  /// Sign out, token revoked or another account: the service stops at once. The queue file stays for that same person.
  Future<void> stopAll() async {
    if (_detachedFor != null) {
      // A service left running for a person who is not taken over (another sign-in / explicit stop): it stops now.
      final who = _detachedFor!;
      _detachedFor = null;
      _adopting = false;
      await _native?.stop();
      if (_user == who) await drainNative(force: true);
    }
    _generation++;
    _retry?.cancel();
    _sessions.clear();
    _openShop = null;
    await _stopService();
    await _store.unbind();
    _user = '';
    _failures = 0;
    _offline = false;
    notifyListeners();
  }

  /// A reading from the device. Every active session is a CANDIDATE; the server decides which really contain this moment.
  void _onFix(GeoFix f) {
    if (_sessions.isEmpty || _user.isEmpty) return;
    _fault = null;
    _lastFixAt = f.capturedAt;
    unawaited(_store.add({
      'eventId': _eventId(),
      'capturedAt': f.capturedAt.toUtc().toIso8601String(),
      'lat': f.latitude,
      'lng': f.longitude,
      'accuracy': f.accuracyM,
      'source': 'PERIODIC',
      'sessionIds': _sessions.keys.toList(),
      'elapsedMs': _started.elapsedMilliseconds,
    }).then((_) => flush()));
    notifyListeners();
  }

  void _onFault(String reason) {
    if (!_tracking || _user.isEmpty) return;
    _fault = reason;
    unawaited(_store.add({'kind': 'fault', 'eventId': _eventId(), 'at': _now().toUtc().toIso8601String(), 'reason': reason, 'sessionIds': _sessions.keys.toList()}).then((_) => flush()));
    notifyListeners();
  }

  /* ------------------------------ shop interaction (app time, not physical presence) ------------------------------ */

  void shopOpened(String siteId, String projectId, {bool resumed = false}) {
    if (!_sessions.containsValue(projectId)) return; // no active session for that project: nothing is recorded
    if (_openShop?.siteId == siteId) return;
    final prev = _openShop;
    if (prev != null) unawaited(_shopEvent(prev.siteId, prev.projectId, 'CLOSE', 'CLOSED'));
    _openShop = (siteId: siteId, projectId: projectId);
    unawaited(_shopEvent(siteId, projectId, 'OPEN', resumed ? 'RESUMED' : 'OPENED'));
  }

  void shopClosed(String siteId, {bool background = false}) {
    final open = _openShop;
    if (open == null || open.siteId != siteId) return;
    _openShop = null;
    unawaited(_shopEvent(siteId, open.projectId, 'CLOSE', background ? 'BACKGROUND' : 'CLOSED'));
  }

  Future<void> _shopEvent(String siteId, String projectId, String kind, String reason, {List<String>? sessions}) async {
    final ids = sessions ?? _sessions.entries.where((e) => e.value == projectId).map((e) => e.key).toList();
    if (ids.isEmpty || _user.isEmpty) return;
    await _store.add({'kind': 'shop', 'eventId': _eventId(), 'at': _now().toUtc().toIso8601String(), 'type': kind, 'reason': reason, 'siteId': siteId, 'sessionIds': ids});
    unawaited(flush());
  }

  String _eventId() => '${deviceId.isEmpty ? 'dev' : deviceId}-${_now().microsecondsSinceEpoch}-${_n++}';

  /// Sends what is waiting, oldest first, with the signed-in person's own token. A failed send keeps everything and waits longer each
  /// time (capped at 10 min); a batch the server cannot read is moved to the held file, never deleted.
  Future<void> flush() async {
    if (_disposed || _flushing || _store.isEmpty || _user.isEmpty || _store.user != _user) return;
    _flushing = true;
    final gen = _generation;
    final batch = _store.head(batchSize);
    final ids = batch.map((e) => e['eventId'].toString()).toSet();
    try {
      final fixes = batch.where((e) => e['kind'] == null).toList();
      final faults = batch.where((e) => e['kind'] == 'fault').toList();
      final shop = batch.where((e) => e['kind'] == 'shop').toList();
      final res = await _api.postTrackingFixes({
        if (deviceId.isNotEmpty) 'deviceId': deviceId,
        'fixes': fixes.map((e) => {'eventId': e['eventId'], 'capturedAt': e['capturedAt'], 'lat': e['lat'], 'lng': e['lng'], 'accuracy': e['accuracy'], 'source': e['source'] == 'ON_DEMAND' ? 'ON_DEMAND' : 'PERIODIC', if (e['source'] == 'ON_DEMAND') 'captureRequestId': e['captureRequestId'], 'sessionIds': e['sessionIds'], 'elapsedMs': e['elapsedMs'], ...fixMetaForUpload(e, _serverKnowsMotion)}).toList(),
        // Recovery faults only to a server that announced it understands them (an older one refuses the whole batch on an unknown reason).
        'faults': faults.where((e) => _serverKnowsMotion || !_recoveryFaults.contains(e['reason'])).map((e) => {'eventId': e['eventId'], 'at': e['at'], 'reason': e['reason'], 'sessionIds': e['sessionIds']}).toList(),
        'shopEvents': shop.map((e) => {'eventId': e['eventId'], 'at': e['at'], 'kind': e['type'], 'reason': e['reason'], 'siteId': e['siteId'], 'sessionIds': e['sessionIds']}).toList(),
      });
      if (gen != _generation) return;
      // A server that answers with the capability flags understands every additive metadata field (motion state, newer reasons).
      if (res['heartbeatGps'] == true || res['offlineEnd'] == true) _serverKnowsMotion = true;
      // Everything in the answer is final for the server (taken, repeated, or refused one by one), so it leaves the queue.
      await _store.remove(ids);
      _failures = 0;
      _offline = false;
      _lastSyncAt = _now();
      final ended = <String>{};
      final list = res['sessions'];
      if (list is List) {
        for (final s in list) {
          if (s is Map && s['active'] == false && s['id'] != null && _sessions.containsKey(s['id'].toString())) ended.add(s['id'].toString());
        }
      }
      if (ended.isNotEmpty) onSessionsEnded?.call(ended);
      notifyListeners();
      if (!_store.isEmpty) unawaited(Future<void>.delayed(Duration.zero, flush));
    } on ApiException catch (e) {
      if (gen != _generation) return;
      if (e.statusCode == 400 || e.statusCode == 422) {
        await _store.holdBack(ids, 'REFUSED_${e.statusCode}'); // cannot be fixed by sending again; kept aside, not lost
        _offline = false;
      } else {
        _offline = e.isNetwork;
        _scheduleRetry(); // offline, 401 (token being renewed), 403, 5xx, 429: keep and try later
      }
      notifyListeners();
    } catch (_) {
      if (gen == _generation) _scheduleRetry();
    } finally {
      _flushing = false;
    }
  }

  void _scheduleRetry() {
    _failures++;
    _retry?.cancel();
    final secs = min(15 * pow(2, min(_failures, 6)).toInt(), 600); // 30 s ... 10 min
    _retry = Timer(Duration(seconds: secs), flush);
  }

  var _disposed = false;

  /// An upload or a GPS reading that finishes after the controller is gone changes nothing on screen.
  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    _retry?.cancel();
    _drainTimer?.cancel();
    if (_nativeOn) {
      try {
        WidgetsBinding.instance.removeObserver(this);
      } catch (_) {}
    }
    _source.stop();
    super.dispose();
  }
}
