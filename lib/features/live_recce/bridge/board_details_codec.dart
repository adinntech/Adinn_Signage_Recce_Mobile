import 'dart:convert';
import 'dart:math' as math;

import '../../../data/catalog/signage_catalog.dart';
import '../../../data/models/models.dart';

/// The phone-only data of ONE board as the server stores it (`mediaItems[i].details`): what the server's board fields cannot hold.
/// Per-unit answers, checklist, electrical, measurements, sizes, placement, installation override and notes; the markings drawn on
/// each photo; the GSB extras. Voice notes, live previews / AR pictures and comparison images are files of this phone and are NOT
/// part of it. Pure functions, no I/O.
///
/// The server's limits (see `DETAILS_LIMITS` in the backend) are met by construction, never by silent cutting:
///  * object keys that are not `[A-Za-z0-9_-]{1,80}` are carried as `{"_kv_": [[key, value], ...]}`;
///  * a text longer than 500 characters is carried as `{"_str_": [part, ...]}`;
///  * a freehand line is thinned to [maxFreehandPoints] points (a drawn line looks the same);
///  * what still breaks a limit (too big, too deep, a list over 300) is reported by [boardDetailsProblem] and is NOT sent.
const boardDetailsVersion = 1;

/// The server's limits of one board's blob.
const detailsMaxBytes = 64 * 1024;
const detailsMaxRequestBytes = 480 * 1024;
const detailsMaxDepth = 8;
const detailsMaxString = 500;
const detailsMaxArray = 300;

/// A list holds at most 300 items and a freehand line is a flat x, y list: 150 points.
const maxFreehandPoints = detailsMaxArray ~/ 2;

final _safeKey = RegExp(r'^[A-Za-z0-9_-]{1,80}$');
const _kv = '_kv_';
const _str = '_str_';
const _chunk = 400;

/* ------------------------------------------------------------------ encode */

/// `{v, data}` for [b]. Always has a `base` (what the server shows for the board), so a later read can tell stale parts.
Map<String, dynamic> encodeBoardDetails(Board b) {
  final firstId = b.units.firstOrNull?.id;
  final data = <String, dynamic>{
    'base': _base(b),
    if (b.sizeMode == SizeMode.different) 'sizeMode': SizeMode.different.name,
    'unitSeq': b.unitSeq,
    'units': [
      for (final u in b.units)
        _unit(u, first: u.id == firstId),
    ],
    'photos': [
      for (final p in b.photos)
        if (!p.isDemo && (p.annotations.isNotEmpty || !p.markup.isEmpty || p.unitIds.isNotEmpty || p.gsbView != null)) _photo(p),
    ],
    'extras': {
      if (b.gsbOverrides.isNotEmpty) 'gsbOverrides': [for (final o in b.gsbOverrides) o.toJson()],
      'gsbLedSide': b.gsbLedSide,
      if (b.answersArchive.isNotEmpty) 'answersArchive': b.answersArchive,
      'legacyMediaCode': b.legacyMediaCode,
      // "Same installation: Other" is not one of the server's codes (`base` reads it as empty): kept here so a fresh read restores it.
      if (SignageCatalog.isOtherInstallation(b.installationCode)) 'otherInstallation': true,
    },
  };
  return {'v': boardDetailsVersion, 'data': _safe(data) as Map<String, dynamic>};
}

/// What the server itself shows for the board (the "Other" media and installation are not sent, so they read as empty here too).
Map<String, dynamic> _base(Board b) => {
      'quantity': b.quantity,
      'width': b.width,
      'height': b.height,
      'unit': b.unit.name,
      'mediaCode': SignageCatalog.isOtherMedia(b.mediaCode) ? '' : (b.mediaCode ?? ''),
      'installationType': SignageCatalog.isOtherInstallation(b.installationCode) ? '' : (b.installationCode ?? ''),
    };

Map<String, dynamic> _unit(SignageUnit u, {required bool first}) {
  final j = u.toJson();
  if (first) j.remove('siteAnswers'); // unit 1 answers live in the server's own `answers`
  j.removeWhere((k, v) => v == null || (v is String && v.isEmpty && k != 'id'));
  return j;
}

Map<String, dynamic> _photo(SitePhoto p) => {
      'id': p.id,
      'w': p.width,
      'h': p.height,
      if (p.annotations.isNotEmpty) 'ann': [for (final a in p.annotations) _annotation(a)],
      if (!p.markup.isEmpty) 'mk': p.markup.toJson(),
      if (p.unitIds.isNotEmpty) 'u': p.unitIds,
      if (p.gsbView != null) 'gv': p.gsbView,
    };

Map<String, dynamic> _annotation(Annotation a) {
  final j = a.toJson();
  final pts = j['points'];
  if (pts is List && pts.length > maxFreehandPoints * 2) j['points'] = thinPoints(pts.cast<double>());
  return j;
}

/// A flat x, y list thinned to [maxFreehandPoints] points, keeping the first and the last one.
List<double> thinPoints(List<double> flat) {
  final n = flat.length ~/ 2;
  if (n <= maxFreehandPoints) return flat;
  final out = <double>[];
  for (var i = 0; i < maxFreehandPoints; i++) {
    final k = (i * (n - 1) / (maxFreehandPoints - 1)).round();
    out..add(flat[k * 2])..add(flat[k * 2 + 1]);
  }
  return out;
}

/// Makes a JSON value acceptable to the server: no null values, finite numbers, safe object keys, short texts.
Object? _safe(Object? v) {
  if (v is Map) {
    final entries = [
      for (final e in v.entries)
        if (e.value != null) MapEntry(e.key.toString(), _safe(e.value)),
    ];
    final plain = entries.every((e) => _safeKey.hasMatch(e.key) && e.key != _kv && e.key != _str);
    if (plain) return {for (final e in entries) e.key: e.value};
    return {
      _kv: [
        for (final e in entries) [_safe(e.key), e.value],
      ],
    };
  }
  if (v is List) return [for (final x in v) _safe(x)];
  if (v is double && !v.isFinite) return null;
  if (v is String && v.length > detailsMaxString) {
    return {
      _str: [for (var i = 0; i < v.length; i += _chunk) v.substring(i, math.min(i + _chunk, v.length))],
    };
  }
  return v;
}

/// Reverse of [_safe]'s key and text carriers. Anything that does not look like a carrier is left as it is.
Object? _unsafe(Object? v) {
  if (v is Map) {
    if (v.length == 1 && v[_kv] is List) {
      final out = <String, dynamic>{};
      for (final p in v[_kv] as List) {
        if (p is List && p.length == 2) out[_text(_unsafe(p[0]))] = _unsafe(p[1]);
      }
      return out;
    }
    if (v.length == 1 && v[_str] is List) return (v[_str] as List).whereType<String>().join();
    return {for (final e in v.entries) e.key.toString(): _unsafe(e.value)};
  }
  if (v is List) return [for (final x in v) _unsafe(x)];
  return v;
}

String _text(Object? v) => v is String ? v : '$v';

/* ------------------------------------------------------------------ limits */

/// The first server limit [details] would break (so it must not be sent), or null. Mirrors the backend rules exactly.
String? boardDetailsProblem(Map<String, dynamic> details) {
  final data = details['data'];
  if (data is! Map) return 'no data';
  final bytes = jsonEncode(data).length;
  if (bytes > detailsMaxBytes) return 'more than ${detailsMaxBytes ~/ 1024} KB';
  return _walk(data, 1);
}

String? _walk(Object? v, int depth) {
  if (v is String) return v.length > detailsMaxString ? 'a text over $detailsMaxString characters' : null;
  if (v is List) {
    if (v.length > detailsMaxArray) return 'a list of more than $detailsMaxArray items';
    if (depth > detailsMaxDepth) return 'nested deeper than $detailsMaxDepth levels';
    for (final x in v) {
      final p = _walk(x, depth + 1);
      if (p != null) return p;
    }
    return null;
  }
  if (v is Map) {
    if (depth > detailsMaxDepth) return 'nested deeper than $detailsMaxDepth levels';
    for (final e in v.entries) {
      if (!_safeKey.hasMatch(e.key.toString())) return 'a name that is not allowed';
      final p = _walk(e.value, depth + 1);
      if (p != null) return p;
    }
  }
  return null;
}

/// Stable text of a blob's data (key order and 4 vs 4.0 do not matter), so "did it change" is a plain comparison.
String detailsSignature(Object? data) => jsonEncode(_canon(data));

Object? _canon(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => k.toString()).toList()..sort();
    return {for (final k in keys) k: _canon(v[k])};
  }
  if (v is List) return [for (final x in v) _canon(x)];
  if (v is double && v.isFinite && v == v.truncateToDouble() && v.abs() < 1e15) return v.toInt();
  return v;
}

/* ------------------------------------------------------------------ apply */

/// Puts the saved detail [details] (`{v, data}`, as read from the server) onto [b], which was just built from the server's own
/// board fields. Tolerant: a null, damaged or unknown part is skipped, nothing here throws.
///
/// What depends on the server's values (the sizes of each unit, "different sizes", an installation override) is applied only while
/// `base` still equals what the server shows now; a web edit of quantity / size / unit / media type therefore never gets old
/// per-unit values laid over it. Everything else (answers, checklist, markings ...) is kept.
void applyBoardDetails(Board b, Object? details) {
  try {
    if (details is! Map || details['v'] is! int) return;
    final raw = _unsafe(details['data']);
    if (raw is! Map) return;
    final data = Map<String, dynamic>.from(raw);
    final base = data['base'] is Map ? Map<String, dynamic>.from(data['base'] as Map) : const <String, dynamic>{};
    final now = _base(b);
    final sameMedia = base['mediaCode'] == now['mediaCode'];
    final sameSize = base['quantity'] == now['quantity'] &&
        base['width'] == now['width'] &&
        base['height'] == now['height'] &&
        base['unit'] == now['unit'];
    _applyUnits(b, data, sizesFresh: sameSize, installFresh: sameMedia);
    final extras = data['extras'];
    if (sameMedia && b.installationCode == null && extras is Map && extras['otherInstallation'] == true) {
      b.installationCode = SignageCatalog.otherInstallation;
    }
    if (sameSize && b.quantity > 1 && data['sizeMode'] == SizeMode.different.name) b.sizeMode = SizeMode.different;
    _applyPhotos(b, data['photos']);
    _applyExtras(b, data['extras']);
  } catch (_) {
    // a blob nobody can read is the same as none
  }
}

void _applyUnits(Board b, Map<String, dynamic> data, {required bool sizesFresh, required bool installFresh}) {
  final list = data['units'];
  if (list is! List) return;
  final firstPlacement = b.units.firstOrNull?.placement ?? '';
  final units = <SignageUnit>[];
  final seen = <String>{};
  var top = 0;
  for (final e in list) {
    if (units.length >= b.quantity) break;
    if (e is! Map) continue;
    try {
      final u = SignageUnit.fromJson(Map<String, dynamic>.from(e));
      if (u.id.isEmpty || !seen.add(u.id)) continue;
      if (!sizesFresh) {
        u.width = null;
        u.height = null;
      }
      if (!installFresh) u.installationCode = null;
      if (units.isEmpty) {
        // The server holds unit 1's placement and answers (`position`, `answers`).
        u.placement = firstPlacement;
        u.siteAnswers = {};
      }
      units.add(u);
      final n = int.tryParse(u.id.split('_u').last);
      if (n != null && n > top) top = n;
    } catch (_) {
      continue;
    }
  }
  if (units.isEmpty) return;
  final restored = units.length;
  b.units = units;
  final stored = data['unitSeq'];
  b.unitSeq = math.max(math.max(stored is int ? stored : 0, units.length), top);
  b.syncUnits();
  for (final u in b.units.skip(restored)) {
    u.placement = firstPlacement; // a unit added by a web edit starts where the server's single position says
  }
}

void _applyPhotos(Board b, Object? list) {
  if (list is! List) return;
  for (final e in list) {
    if (e is! Map) continue;
    try {
      final p = b.photos.where((x) => x.id == e['id']).firstOrNull;
      if (p == null) continue;
      final ann = e['ann'];
      if (ann is List) {
        p.annotations = [
          for (final a in ann)
            if (a is Map) Annotation.fromJson(Map<String, dynamic>.from(a)),
        ];
      }
      if (e['mk'] is Map) p.markup = SiteMarkup.fromJson(Map<String, dynamic>.from(e['mk'] as Map));
      if (e['u'] is List) p.unitIds = [for (final u in e['u'] as List) if (u is String) u];
      if (e['gv'] is String) p.gsbView = e['gv'] as String;
      // Marks are in the picture's own pixels: a server photo whose size the server did not know is shown 1200 x 900 until then.
      final w = e['w'];
      final h = e['h'];
      if (p.width == 1200 && p.height == 900 && w is int && h is int && w > 0 && h > 0) {
        p.width = w;
        p.height = h;
      }
    } catch (_) {
      continue;
    }
  }
}

void _applyExtras(Board b, Object? x) {
  if (x is! Map) return;
  try {
    if (x['gsbOverrides'] is List) {
      b.gsbOverrides = [
        for (final o in x['gsbOverrides'] as List)
          if (o is Map) GsbSpecOverride.fromJson(Map<String, dynamic>.from(o)),
      ];
    }
    if (x['gsbLedSide'] is String) b.gsbLedSide = x['gsbLedSide'] as String;
    if (x['answersArchive'] is Map) b.answersArchive = Map<String, dynamic>.from(x['answersArchive'] as Map);
    if (x['legacyMediaCode'] is String) b.legacyMediaCode ??= x['legacyMediaCode'] as String;
  } catch (_) {
    // keep what was built
  }
}
