import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../data/models/models.dart' show GeoFix;
import '../../data/services/location_service.dart';
import '../../l10n/l10n.dart';
import '../live_recce/data/recce_models.dart' show gpsAccuracyLimitM;
import '../location/gps_widgets.dart' show locationServiceOf;

/// The ONE place that decides how a camera photo gets its own GPS location (2026-12-15). Every real camera capture in the app
/// (site photos, rework retake, shop refusal proof, visiting card, bills, return proofs, chat camera) uses [ShutterGps]:
///   * ONE fresh one-shot location request, started at the shutter (or, for the system-camera fallback, the moment the camera returns),
///     never while the preview is only open and never as a continuous stream;
///   * never an old cached position (see [freshFixOf]), never the shop's saved location, never the last project fix;
///   * a Retake / second shutter is a new capture: [reset] is called, so a discarded photo's fix is never reused;
///   * EXIF is never read: the fix is the phone's own reading.
/// Gallery pictures and PDFs never come here and never get a location.

/// Accuracy worse than this is "weak". Same as the server's `GPS_WEAK` flag (the server's `GPS_UNVERIFIED` is [gpsAccuracyLimitM]).
const gpsWeakLimitM = 200.0;

/// True when [lat] / [lng] are real numbers inside the world range and not the "0,0" a phone reports when it knows nothing.
bool validCoordinates(double lat, double lng) {
  if (!lat.isFinite || !lng.isFinite) return false;
  if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return false;
  if (lat == 0 && lng == 0) return false;
  return true;
}

/// The location of ONE camera capture, kept apart from the picture's EXIF. [flags] use the server's names.
class CaptureGps {
  const CaptureGps({required this.lat, required this.lng, required this.accuracy, required this.fixAt, required this.shutterAt, this.mocked = false, this.stale = false, this.approximate = false});

  final double lat;
  final double lng;
  final double accuracy;

  /// When the phone read the position.
  final DateTime fixAt;

  /// When the photo was taken (shutter / the moment the camera returned).
  final DateTime shutterAt;
  final bool mocked;

  /// The reading is older than [freshFixMaxAge] compared with the shutter.
  final bool stale;

  /// The app has only the approximate location permission (phone only, guidance; never sent, never a gate).
  final bool approximate;

  bool get unverified => accuracy > gpsAccuracyLimitM;
  bool get weak => accuracy > gpsWeakLimitM;

  List<String> get flags => [
        if (unverified) 'GPS_UNVERIFIED',
        if (weak) 'GPS_WEAK',
        if (stale) 'GPS_STALE',
        if (mocked) 'GPS_MOCKED',
      ];

  /// Null when the fix has an impossible coordinate (then it is not evidence).
  static CaptureGps? from(GeoFix fix, DateTime shutterAt, {bool approximate = false}) {
    if (!validCoordinates(fix.latitude, fix.longitude)) return null;
    final age = shutterAt.difference(fix.capturedAt);
    return CaptureGps(
      lat: fix.latitude,
      lng: fix.longitude,
      accuracy: fix.accuracyM < 0 || !fix.accuracyM.isFinite ? double.infinity : fix.accuracyM,
      fixAt: fix.capturedAt.toUtc(),
      shutterAt: shutterAt.toUtc(),
      mocked: fix.isMocked,
      stale: age > freshFixMaxAge,
      approximate: approximate,
    );
  }

  Map<String, dynamic> toJson() => {
        'lat': lat,
        'lng': lng,
        'accuracy': accuracy,
        'fixAt': fixAt.toIso8601String(),
        'capturedAt': shutterAt.toIso8601String(),
        if (mocked) 'mocked': true,
        if (flags.isNotEmpty) 'flags': flags,
      };
}

/// One capture's location request. Create one per capture attempt (or call [reset] before a retake).
class ShutterGps {
  ShutterGps(this.service, {this.timeout = const Duration(seconds: 15), DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final LocationService service;
  final Duration timeout;
  final DateTime Function() _clock;

  Future<void>? _pending;
  GeoFix? _fix;
  bool _approximate = false;
  Object? _error;
  DateTime? _shutterAt;
  var _gen = 0;

  /// How many location requests this object really sent (tests: one per capture, never two at once).
  int requests = 0;

  bool get started => _pending != null;
  DateTime? get shutterAt => _shutterAt;
  Object? get error => _error;

  /// Starts the one-shot read now. A second call while a request is running (or finished) does nothing: no duplicate request.
  void begin() {
    if (_pending != null) return;
    _shutterAt ??= _clock();
    _send();
  }

  void _send() {
    final gen = ++_gen;
    requests++;
    _pending = () async {
      try {
        final fix = await freshFixOf(service, timeout: timeout);
        // Only a weak reading asks why: an "approximate only" permission explains it (guidance, the photo is still allowed).
        final approx = fix.accuracyM > gpsAccuracyLimitM && await approximateOnlyOf(service);
        if (gen != _gen) return;
        _fix = fix;
        _approximate = approx;
        _error = null;
      } catch (e) {
        if (gen != _gen) return;
        _fix = null;
        _error = e;
      }
    }();
  }

  /// A new capture (Retake): nothing of the previous one survives, and an answer still on its way is ignored.
  void reset() {
    _gen++;
    _pending = null;
    _fix = null;
    _approximate = false;
    _error = null;
    _shutterAt = null;
  }

  /// Waits for the request and returns the capture's location, or null with [error] set. No dialog.
  Future<CaptureGps?> read() async {
    begin();
    await _pending;
    final f = _fix;
    if (f == null) return null;
    final g = CaptureGps.from(f, _shutterAt ?? _clock(), approximate: _approximate);
    if (g == null) {
      _error = const LocationException(LocationIssue.unavailable, 'Could not read your location.');
      return null;
    }
    return g;
  }

  /// Like [read], but when the location cannot be read the person sees why (English / Tamil) with Retry, Open settings and Cancel.
  /// Retry sends a NEW request (the shutter time stays). Null = cancelled or [interactive] false: the photo is not GPS evidence.
  Future<CaptureGps?> resolve(BuildContext context, {bool interactive = true}) async {
    begin();
    while (true) {
      if (!context.mounted) return null;
      final spin = _pending != null && interactive;
      NavigatorState? nav;
      if (spin) {
        nav = Navigator.of(context, rootNavigator: true);
        showDialog<void>(context: context, barrierDismissible: false, builder: (ctx) => PopScope(canPop: false, child: AlertDialog(content: Row(children: [const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3)), const SizedBox(width: 16), Expanded(child: Text(ctx.ui('Getting your location...')))]))));
      }
      final g = await read();
      if (spin) nav!.pop();
      if (g != null) return g;
      if (!interactive || !context.mounted) return null;
      final err = _error;
      final e = err is LocationException ? err : const LocationException(LocationIssue.unavailable, 'Could not read your location.');
      final action = await askLocationAction(context, e);
      if (action == null || action == LocationAction.cancel) return null;
      if (action == LocationAction.settings) await openLocationSettingsSafely(service, appSettings: e.issue == LocationIssue.permissionDeniedForever);
      _retryRead();
    }
  }

  /// Asks the phone for a NEW fix (the shutter time stays): used when a reading is valid GPS but not good enough for the evidence.
  void retry() => _retryRead();

  void _retryRead() {
    _gen++;
    _pending = null;
    _fix = null;
    _approximate = false;
    _error = null;
    _send();
  }
}

enum LocationAction { retry, settings, cancel }

/// Opens the system or app settings. A browser cannot and a phone may refuse: either way nothing escapes.
Future<void> openLocationSettingsSafely(LocationService service, {required bool appSettings}) async {
  if (kIsWeb) return;
  try {
    await service.openSettings(appSettings: appSettings);
  } on UnsupportedError {
    // not supported on this platform
  } catch (_) {
    // settings page could not be opened
  }
}

/// "Location is needed": why, then Retry / Open settings / Cancel.
Future<LocationAction?> askLocationAction(BuildContext context, LocationException e) {
  // A browser cannot open the phone's settings, so it only offers Retry.
  final canOpen = !kIsWeb && (e.issue == LocationIssue.serviceDisabled || e.issue == LocationIssue.permissionDenied || e.issue == LocationIssue.permissionDeniedForever);
  return showDialog<LocationAction>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.location_off_outlined, color: AdinnColors.red, size: 32),
      title: Text(ctx.ui('Location is needed')),
      content: Text('${ctx.ui(e.message)}\n\n${ctx.ui('Every photo taken with the camera must carry the GPS location where it was taken.')}'),
      actions: [
        TextButton(key: const Key('gps-cancel'), onPressed: () => Navigator.pop(ctx, LocationAction.cancel), child: Text(ctx.ui('Cancel'))),
        if (canOpen) TextButton(key: const Key('gps-settings'), onPressed: () => Navigator.pop(ctx, LocationAction.settings), child: Text(ctx.ui('Open settings'))),
        FilledButton(key: const Key('gps-retry'), onPressed: () => Navigator.pop(ctx, LocationAction.retry), child: Text(ctx.ui('Retry'))),
      ],
    ),
  );
}

/// The phone's location service of this widget tree (a test provides its own).
LocationService gpsServiceOf(BuildContext context) => locationServiceOf(context);
