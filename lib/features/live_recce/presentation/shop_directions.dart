import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/theme/app_theme.dart';
import '../../../l10n/l10n.dart';
import '../../photos/camera_gps.dart' show validCoordinates;
import '../data/recce_models.dart' show ShopDetail;
import '../data/travel_controller.dart';
import 'travel_screens.dart' show isInHouseTravelUser;

/// Location sources the server marks as approximate (geocoded from the address / area / pincode, not a real GPS pin).
const approximateGeoQualities = {'ADDRESS', 'AREA', 'PINCODE'};

bool isApproximateGeoQuality(String? q) => q != null && approximateGeoQualities.contains(q.toUpperCase());

/// Google Maps directions link to the shop's own saved location, or null when [lat] / [lng] are missing, not finite, out of range
/// or 0,0. No origin is sent: Google Maps starts from the phone's live location. [twoWheeler] adds `travelmode=two-wheeler`
/// (only when the person is known to be on a bike journey); otherwise the travel mode is left to Google Maps.
Uri? shopDirectionsUri(double? lat, double? lng, {bool twoWheeler = false}) {
  if (lat == null || lng == null || !validCoordinates(lat, lng)) return null;
  return Uri.https('www.google.com', '/maps/dir/', {
    'api': '1',
    'destination': '$lat,$lng',
    if (twoWheeler) 'travelmode': 'two-wheeler',
  });
}

/// Test hook: replaces the real launcher. Returns true when the link was opened.
typedef DirectionsLauncher = Future<bool> Function(Uri uri);
DirectionsLauncher? directionsLauncherOverride;

/// Opens [uri] in the Google Maps app (external application), else with the platform default (browser). False when nothing opened.
Future<bool> launchDirections(Uri uri) async {
  final hook = directionsLauncherOverride;
  if (hook != null) return hook(uri);
  for (final mode in const [LaunchMode.externalApplication, LaunchMode.platformDefault]) {
    try {
      if (await launchUrl(uri, mode: mode)) return true;
    } catch (_) {
      // try the next mode
    }
  }
  return false;
}

/// "Get Directions" to the current shop (in-house and vendor). Read only: it only opens Google Maps. It never starts or ends a
/// session, marks a visit, changes the contact, sends evidence or stops tracking, and it does not leave this screen.
class ShopDirectionsCard extends StatefulWidget {
  const ShopDirectionsCard({super.key, required this.detail});
  final ShopDetail detail;

  @override
  State<ShopDirectionsCard> createState() => _ShopDirectionsCardState();
}

class _ShopDirectionsCardState extends State<ShopDirectionsCard> {
  var _opening = false;

  @override
  void initState() {
    super.initState();
    // In-house: the travel state tells whether a bike journey is open (two-wheeler directions). Read once when unknown.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !isInHouseTravelUser(context)) return;
      final tc = context.read<TravelController>();
      final pid = widget.detail.project.id;
      if (pid.isNotEmpty && tc.of(pid) == null) unawaited(tc.load(pid));
    });
  }

  bool _onBikeJourney() {
    if (!isInHouseTravelUser(context)) return false;
    final j = context.read<TravelController>().of(widget.detail.project.id)?.activeJourney;
    return j != null && j.open;
  }

  void _say(String text) {
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(context.ui(text))));
  }

  Future<void> _open() async {
    if (_opening) return;
    final uri = shopDirectionsUri(widget.detail.lat, widget.detail.lng, twoWheeler: _onBikeJourney());
    if (uri == null) return _say('Shop location not available.');
    setState(() => _opening = true);
    final ok = await launchDirections(uri);
    if (!mounted) return;
    setState(() => _opening = false);
    if (!ok) _say('Could not open Google Maps.');
  }

  @override
  Widget build(BuildContext context) {
    if (isInHouseTravelUser(context)) context.watch<TravelController>(); // two-wheeler follows the journey state
    final d = widget.detail;
    final has = shopDirectionsUri(d.lat, d.lng) != null;
    final approx = has && isApproximateGeoQuality(d.geoQuality);
    final small = Theme.of(context).textTheme.bodySmall;
    return Column(key: const ValueKey('shop-directions'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      FilledButton.tonalIcon(
        key: const ValueKey('get-directions'),
        onPressed: _opening ? null : _open,
        icon: const Icon(Icons.navigation_outlined),
        label: Text(context.ui('Get Directions')),
      ),
      if (!has)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Text(context.ui('Shop location not available.'), key: const ValueKey('directions-missing'), style: small?.copyWith(color: AdinnColors.muted)),
        )
      else if (approx)
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Row(children: [
            const Icon(Icons.info_outline, size: 16, color: AdinnColors.warning),
            const SizedBox(width: 4),
            Expanded(child: Text(context.ui('Approximate location (from address)'), key: const ValueKey('directions-approx'), style: small?.copyWith(color: AdinnColors.warning))),
          ]),
        ),
    ]);
  }
}
