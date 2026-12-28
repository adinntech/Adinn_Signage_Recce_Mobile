import 'dart:async';

import 'package:flutter/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:provider/provider.dart';

import '../../../core/theme/app_theme.dart';
import '../../../l10n/l10n.dart';
import '../data/project_lifecycle_controller.dart';
import '../data/tracking_controller.dart';
import 'battery_prompt.dart';
import 'tracking_details_section.dart';

/// Device checks for the status screen (a fake in tests). Nothing here turns GPS on by itself: the person does it in Settings.
abstract class LocationProbe {
  Future<bool> serviceEnabled();
  Future<LocationPermission> permission();
  Future<LocationPermission> requestPermission();
  Future<bool> openLocationSettings();
  Future<bool> openAppSettings();
}

class GeolocatorProbe implements LocationProbe {
  const GeolocatorProbe();
  @override
  Future<bool> serviceEnabled() => Geolocator.isLocationServiceEnabled();
  @override
  Future<LocationPermission> permission() => Geolocator.checkPermission();
  @override
  Future<LocationPermission> requestPermission() => Geolocator.requestPermission();
  @override
  Future<bool> openLocationSettings() => Geolocator.openLocationSettings();
  @override
  Future<bool> openAppSettings() => Geolocator.openAppSettings();
}

/// Opened from the "Location Not Updated" notification: which projects are started, whether live tracking works and the ACTUAL
/// cause when it does not (GPS off, permission, no internet, waiting upload, unknown) with the matching action. It never starts a
/// project session and never switches GPS on silently.
class TrackingStatusScreen extends StatefulWidget {
  const TrackingStatusScreen({super.key, this.probe = const GeolocatorProbe()});
  final LocationProbe probe;

  @override
  State<TrackingStatusScreen> createState() => _TrackingStatusScreenState();
}

class _TrackingStatusScreenState extends State<TrackingStatusScreen> with WidgetsBindingObserver {
  bool? _gpsOn;
  LocationPermission? _perm;
  var _checking = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_check());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Back from Settings: look again, and resume tracking when everything is in order.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_check(resume: true));
  }

  Future<void> _check({bool resume = false}) async {
    setState(() => _checking = true);
    bool? on;
    LocationPermission? perm;
    try {
      on = await widget.probe.serviceEnabled();
      perm = await widget.probe.permission();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _gpsOn = on;
      _perm = perm;
      _checking = false;
    });
    final t = context.read<TrackingController?>();
    // Never for a recovery prompt: after a Force Stop / restart only the person's own "Resume tracking" starts the service again.
    if (resume && t != null && t.tracking && on == true && _allowed(perm) && (t.interrupted || t.fault != null) && !t.recoveryRequired) await t.restart();
  }

  static String _fmt(DateTime d) {
    final l = d.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
    return '${two(l.day)}/${two(l.month)} $h:${two(l.minute)} ${l.hour < 12 ? 'AM' : 'PM'}';
  }

  static bool _allowed(LocationPermission? p) => p == LocationPermission.always || p == LocationPermission.whileInUse;

  Future<void> _allow() async {
    final p = _perm == LocationPermission.deniedForever ? null : await widget.probe.requestPermission();
    if (p == null || p == LocationPermission.deniedForever) await widget.probe.openAppSettings();
    await _check(resume: true);
  }

  @override
  Widget build(BuildContext context) {
    final t = context.watch<TrackingController?>();
    final lc = context.watch<ProjectLifecycleController?>();
    final projects = lc?.activeProjects ?? const [];
    final codes = projects.map((p) => p.projectCode.isEmpty ? p.projectId : p.projectCode).toList();
    final style = Theme.of(context).textTheme.bodyMedium;
    final muted = Theme.of(context).textTheme.bodySmall?.copyWith(color: AdinnColors.muted);

    // The cause shown is the one the phone can PROVE, in this order; "unknown" when nothing proves one.
    String message;
    Widget? action;
    if (projects.isEmpty) {
      message = context.ui('No project is started. Live tracking runs only while a project is started.');
    } else if (_checking) {
      message = context.ui('Checking…');
    } else if (_gpsOn == false) {
      message = context.ui('Location (GPS) is turned off on this phone.');
      action = FilledButton.icon(key: const ValueKey('tracking-enable-location'), onPressed: () => widget.probe.openLocationSettings(), icon: const Icon(Icons.location_on_outlined), label: Text(context.ui('Enable Location')));
    } else if (!_allowed(_perm)) {
      message = context.ui('Location permission is not allowed for this app.');
      action = FilledButton.icon(key: const ValueKey('tracking-allow-permission'), onPressed: _allow, icon: const Icon(Icons.lock_open), label: Text(context.ui('Allow location')));
    } else {
      switch (t?.cause ?? TrackingCause.unknown) {
        case TrackingCause.offline:
          message = context.ui('No internet connection. Location points are saved on this phone and upload when you are back online.');
        case TrackingCause.syncPending:
          message = context.uf('{0} location point(s) are waiting to upload.', [t?.pending ?? 0]);
        case TrackingCause.recoveryRequired:
          message = context.ui('Live tracking of your started project was stopped by the phone (app force-stopped, phone restarted or the app was closed by the system). Nothing was recorded since then. Resume tracking, or press End on the project if you have finished.');
        case TrackingCause.notificationDenied:
          message = context.ui('Notifications are not allowed for this app. Live tracking needs its visible notification, so no location is recorded until you allow notifications.');
        case TrackingCause.serviceInterrupted:
        case TrackingCause.unknown:
        case TrackingCause.gpsDisabled: // reported earlier but GPS is on now
        case TrackingCause.permissionDenied:
          message = context.ui('Location was not updated. The exact cause is not known. Keep the app open and try again.');
        case TrackingCause.none:
          message = context.ui('Live tracking is working.');
      }
      if (t?.cause == TrackingCause.recoveryRequired) {
        action = FilledButton.icon(key: const ValueKey('tracking-resume'), onPressed: () => t!.resumeRecovery(), icon: const Icon(Icons.play_arrow), label: Text(context.ui('Resume tracking')));
      } else if (t?.cause == TrackingCause.notificationDenied) {
        action = FilledButton.icon(key: const ValueKey('tracking-allow-notifications'), onPressed: () async { await requestTrackingNotifications(); await _check(resume: true); }, icon: const Icon(Icons.notifications_active_outlined), label: Text(context.ui('Allow notifications')));
      } else if (t != null && (t.interrupted || t.fault != null || t.pending > 0)) {
        action = FilledButton.icon(key: const ValueKey('tracking-try-again'), onPressed: () async { await t.restart(); await t.flush(); }, icon: const Icon(Icons.refresh), label: Text(context.ui('Try again')));
      }
    }

    return Scaffold(
      appBar: AppBar(title: Text(context.ui('Location Not Updated'))),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (codes.isNotEmpty) Text('${context.ui('Started projects')}: ${codes.join(', ')}', key: const ValueKey('tracking-codes'), style: style?.copyWith(fontWeight: FontWeight.w600)),
          if (t != null && projects.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(t.interrupted ? context.ui('Live Tracking Interrupted. Check GPS, internet and the app.') : context.ui('Live Tracking ON'), style: muted),
            ),
          const SizedBox(height: 12),
          Text(message, key: const ValueKey('tracking-cause'), style: style),
          if (action != null) ...[const SizedBox(height: 16), action],
          if (t != null && projects.isNotEmpty && t.interruptedFrom != null && t.interruptedTo != null) ...[
            const SizedBox(height: 16),
            Text(
              key: const ValueKey('tracking-interrupted'),
              context.uf('The phone stopped live tracking from {0} to {1}. No location was recorded in that time.', [_fmt(t.interruptedFrom!), _fmt(t.interruptedTo!)]),
              style: style,
            ),
          ],
          if (t != null && projects.isNotEmpty && t.tracking) TrackingDetailsSection(t: t),
          if (t != null && projects.isNotEmpty && t.batteryRestricted == true) ...[
            const SizedBox(height: 16),
            Text(key: const ValueKey('tracking-battery-tip'), context.ui('This phone may stop location tracking in the background to save battery. Open App settings, choose Battery and set it to Unrestricted (or "Don\'t optimise").'), style: style),
            const SizedBox(height: 8),
            OutlinedButton.icon(key: const ValueKey('tracking-battery-settings'), onPressed: () => widget.probe.openAppSettings(), icon: const Icon(Icons.battery_alert_outlined), label: Text(context.ui('Open App settings'))),
          ],
          const SizedBox(height: 16),
          Text(context.ui('An interruption does not end your project. Press End on the project when you finish.'), style: muted),
        ],
      ),
    );
  }
}
