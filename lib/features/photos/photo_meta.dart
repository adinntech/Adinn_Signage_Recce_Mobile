import '../../core/utils/formatters.dart';
import '../../data/models/models.dart';

/// The ONE wording of a photo's capture time and GPS tag, used by the full-screen viewer, the photo tiles of a board and the
/// Recce PDF so the three never read differently.

/// "Captured 2 Dec 2026, 9:50 AM"
String photoCapturedText(SitePhoto p) => 'Captured ${fmtDateTime(p.capturedAt)}';

/// "GPS 9.92503, 78.09586 (±20 m)" (+ the distance from the shop when [shopGeo] is given) or "No GPS tag".
String photoGpsText(SitePhoto p, {GeoFix? shopGeo}) {
  final g = p.geo;
  if (g == null) return 'No GPS tag';
  final distance = shopGeo != null ? ' • ${fmtDistance(g.distanceTo(shopGeo))} from shop' : '';
  return 'GPS ${g.coordinates} (±${g.accuracyM.round()} m)$distance';
}

/// The line printed under a photo in the PDF: "Captured 2 Dec 2026, 9:50 AM | Lat 9.92503, Long 78.09586 (±20 m)" or
/// "Captured 2 Dec 2026, 9:50 AM | GPS: not available".
String photoMetaLine(SitePhoto p) {
  final g = p.geo;
  final gps = g == null ? 'GPS: not available' : 'Lat ${g.latText}, Long ${g.lngText} (±${g.accuracyM.round()} m)';
  return '${photoCapturedText(p)} | $gps';
}
