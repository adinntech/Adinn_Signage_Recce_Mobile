import 'package:flutter/services.dart';

import '../../../core/network/api_exception.dart';
import 'project_lifecycle_models.dart';

/// In-house bike travel (odometer evidence). The phone only collects evidence and shows what the server answers: money, verification
/// and review verdicts belong to the server.
abstract final class TravelMode {
  /// Current choices at Project Start (in-house): With Bike (start odometer), Public Transport (no odometer, no bike journey) and
  /// Both = Bike + Public Transport (odometer at Start only when starting on the bike; separate bike journeys during the session).
  static const withBike = 'WITH_BIKE';
  static const publicTransport = 'PUBLIC_TRANSPORT';
  static const both = 'BOTH';

  /// Older values, still read from the server for history and older sessions (never sent by this app version).
  static const withoutBike = 'WITHOUT_BIKE';
  static const bike = 'BIKE';
  static const all = [withBike, withoutBike, bike, publicTransport, both];

  /// The Start call carries no odometer evidence for these modes.
  static bool noOdometerAtStart(String mode) => mode == withoutBike || mode == publicTransport;

  /// The Start call must carry the odometer evidence (the session starts on the bike).
  static bool odometerRequiredAtStart(String mode) => mode == withBike || mode == bike;

  /// Sessions in which a NEW bike journey can be started while the project stays active (same rule as the server). Public Transport
  /// and the older Without Bike never offer one; an already open journey can still be ended (see [TravelCard]).
  static bool allowsJourneys(String? mode) => mode == withBike || mode == both;

  /// A bike odometer was (or may be) part of this mode.
  static bool bikeCapable(String? mode) => mode == withBike || mode == bike || mode == both;
}

/// Biggest odometer reading accepted by the entry field (digits, one dot, two decimals).
final _kmPattern = RegExp(r'^\d{1,7}(\.\d{1,2})?$');
final _kmTyping = RegExp(r'^\d{0,7}(\.\d{0,2})?$');

/// A typed reading as a number, or null when it is empty / not a plain non-negative number with at most 2 decimals. Never guessed.
double? parseOdometerKm(String text) {
  final t = text.trim();
  if (!_kmPattern.hasMatch(t)) return null;
  return double.tryParse(t);
}

/// Allows only digits and one dot while typing, with at most 2 decimals.
class OdometerKmFormatter extends TextInputFormatter {
  const OdometerKmFormatter();
  @override
  TextEditingValue formatEditUpdate(TextEditingValue oldValue, TextEditingValue newValue) => _kmTyping.hasMatch(newValue.text) ? newValue : oldValue;
}

/// Gap allowed between the GPS fix and the shutter (and the age of the fix when the evidence is sent).
const travelGpsMaxAge = Duration(minutes: 5);

/// What the person captured for one odometer reading (photo file + typed km + the GPS read at the shutter). Kept in memory
/// between retries of the same attempt.
class TravelDraft {
  const TravelDraft({this.path, this.lat, this.lng, this.accuracy, this.capturedAt, this.gpsAt, this.kmText = ''});

  final String? path;
  final double? lat, lng, accuracy;
  final DateTime? capturedAt, gpsAt;
  final String kmText;

  bool get hasPhoto => path != null && lat != null && lng != null && accuracy != null && capturedAt != null && gpsAt != null;
  double? get km => parseOdometerKm(kmText);

  /// GPS read at the shutter, close to the capture time and not older than 5 minutes now.
  bool gpsFresh([DateTime? now]) {
    if (!hasPhoto) return false;
    final n = (now ?? DateTime.now()).toUtc();
    return n.difference(gpsAt!.toUtc()) <= travelGpsMaxAge && capturedAt!.toUtc().difference(gpsAt!.toUtc()).abs() <= travelGpsMaxAge;
  }

  TravelDraft withKm(String text) => TravelDraft(path: path, lat: lat, lng: lng, accuracy: accuracy, capturedAt: capturedAt, gpsAt: gpsAt, kmText: text);

  /// Complete evidence, or null while the photo, the reading or the GPS is missing / stale.
  OdometerEvidence? evidence([DateTime? now]) {
    final k = km;
    if (k == null || !gpsFresh(now)) return null;
    return OdometerEvidence(path: path!, km: k, capturedAt: capturedAt!, lat: lat!, lng: lng!, accuracy: accuracy!, fixAt: gpsAt!);
  }
}

class OdometerEvidence {
  const OdometerEvidence({required this.path, required this.km, required this.capturedAt, required this.lat, required this.lng, required this.accuracy, required this.fixAt});

  final String path;
  final double km;
  final DateTime capturedAt, fixAt;
  final double lat, lng, accuracy;

  Map<String, dynamic> toMeta() => {
        'km': km,
        'capturedAt': capturedAt.toUtc().toIso8601String(),
        'gps': {'lat': lat, 'lng': lng, 'accuracy': accuracy, 'fixAt': fixAt.toUtc().toIso8601String()},
      };

  /// Saved with an End pressed offline (the photo file stays in the app's own media folder until it is sent).
  Map<String, dynamic> toStored() => {...toMeta(), 'path': path};
  static OdometerEvidence? fromStored(Object? m) {
    if (m is! Map) return null;
    final g = m['gps'];
    try {
      return OdometerEvidence(path: m['path'] as String, km: (m['km'] as num).toDouble(), capturedAt: DateTime.parse(m['capturedAt'] as String), lat: ((g as Map)['lat'] as num).toDouble(), lng: (g['lng'] as num).toDouble(), accuracy: (g['accuracy'] as num).toDouble(), fixAt: DateTime.parse(g['fixAt'] as String));
    } catch (_) {
      return null;
    }
  }

  /// Same photo and same reading (a retry of the same attempt keeps its idempotency key only then).
  bool sameAs(OdometerEvidence? o) => o != null && o.path == path && o.km == km;
}

/// Provisional comparison shown before the reading is sent; the server amount is the one that counts.
class TravelPreview {
  const TravelPreview({required this.startKm, required this.endKm, required this.ratePerKm});
  final double startKm, endKm, ratePerKm;

  bool get blocked => endKm < startKm;
  int get _hundredths => (endKm * 100).round() - (startKm * 100).round();
  double get distanceKm => _hundredths / 100;

  /// Allowance in paise: distance x rate, rounded to the paisa (25 -> 52 km at 3.50 = 9450).
  int get amountPaise => (_hundredths * (ratePerKm * 100).round() / 100).round();
}

class TravelJourney {
  const TravelJourney({required this.id, this.seq = 0, this.kind = 'PROJECT', this.status = '', this.startPhotoId, this.startKm, this.endKm, this.distanceKm, this.ratePerKm, this.amount, this.startAt, this.endAt});

  final String id;
  final int seq;
  final String kind, status;
  final String? startPhotoId;
  final double? startKm, endKm, distanceKm, ratePerKm, amount;
  final DateTime? startAt, endAt;

  bool get isReturn => kind == 'RETURN';
  bool get open => endKm == null && status != 'CLOSED' && status != 'COMPLETED';

  static double? _n(Object? v) => v is num ? v.toDouble() : null;

  factory TravelJourney.fromJson(Map<String, dynamic> j) {
    final s = j['start'] is Map ? j['start'] as Map : const {};
    final e = j['end'] is Map ? j['end'] as Map : const {};
    return TravelJourney(
      id: (j['id'] ?? '').toString(),
      seq: j['seq'] is num ? (j['seq'] as num).toInt() : 0,
      kind: (j['kind'] ?? 'PROJECT').toString(),
      status: (j['status'] ?? '').toString(),
      startPhotoId: s['photo'] is Map ? (s['photo']['id'])?.toString() : null,
      startKm: _n(s['km']),
      endKm: _n(e['km']),
      distanceKm: _n(j['distanceKm']),
      ratePerKm: _n(j['ratePerKm']),
      amount: _n(j['amount']),
      startAt: DateTime.tryParse((s['capturedAt'] ?? '').toString())?.toLocal(),
      endAt: DateTime.tryParse((e['capturedAt'] ?? '').toString())?.toLocal(),
    );
  }
}

class TravelCorrection {
  const TravelCorrection({required this.journeyId, required this.side, this.reason = ''});
  final String journeyId, side, reason;
}

class TravelRecord {
  const TravelRecord({
    required this.id,
    this.mode = '',
    this.state = 'TRAVEL_IN_PROGRESS',
    this.rev = 0,
    this.distanceKm = 0,
    this.amount = 0,
    this.closedJourneys = 0,
    this.returnDeclared = false,
    this.returnClosed = false,
    this.noFurther = false,
    this.correction,
    this.journeys = const [],
  });

  final String id, mode, state;
  final int rev;
  final double distanceKm, amount;
  final int closedJourneys;
  final bool returnDeclared, returnClosed, noFurther;
  final TravelCorrection? correction;
  final List<TravelJourney> journeys;

  bool get bikeCapable => TravelMode.bikeCapable(mode);

  /// Any bike journey was recorded (also in a session started without the bike).
  bool get hasBikeTravel => journeys.isNotEmpty || closedJourneys > 0;
  bool get returnPending => state == 'RETURN_TRAVEL_PENDING';
  bool get hasReturnJourney => journeys.any((j) => j.isReturn);
  List<TravelJourney> get closed => [for (final j in journeys) if (!j.open) j];

  factory TravelRecord.fromJson(Map<String, dynamic> j) {
    final t = j['totals'] is Map ? j['totals'] as Map : const {};
    final r = j['returnTravel'] is Map ? j['returnTravel'] as Map : const {};
    final rv = j['review'] is Map ? j['review'] as Map : const {};
    final c = rv['correction'] is Map ? rv['correction'] as Map : null;
    return TravelRecord(
      id: (j['id'] ?? '').toString(),
      mode: (j['mode'] ?? '').toString(),
      state: (j['state'] ?? 'TRAVEL_IN_PROGRESS').toString(),
      rev: j['rev'] is num ? (j['rev'] as num).toInt() : 0,
      distanceKm: t['distanceKm'] is num ? (t['distanceKm'] as num).toDouble() : 0,
      amount: t['amount'] is num ? (t['amount'] as num).toDouble() : 0,
      closedJourneys: t['closedJourneys'] is num ? (t['closedJourneys'] as num).toInt() : 0,
      returnDeclared: r['declared'] == true,
      returnClosed: r['closed'] == true,
      noFurther: r['noFurther'] == true,
      correction: c == null ? null : TravelCorrection(journeyId: (c['journeyId'] ?? '').toString(), side: (c['side'] ?? '').toString(), reason: (c['reason'] ?? '').toString()),
      journeys: [for (final e in (j['journeys'] is List ? j['journeys'] as List : const [])) if (e is Map) TravelJourney.fromJson(Map<String, dynamic>.from(e))],
    );
  }
}

class TravelCan {
  const TravelCan({this.startProjectJourney = false, this.endProjectJourney = false, this.declareReturn = false, this.startReturnJourney = false, this.endReturnJourney = false, this.finishTravel = false, this.correct = false});
  final bool startProjectJourney, endProjectJourney, declareReturn, startReturnJourney, endReturnJourney, finishTravel, correct;

  factory TravelCan.fromJson(Object? o) {
    final m = o is Map ? o : const {};
    bool b(String k) => m[k] == true;
    return TravelCan(
      startProjectJourney: b('startProjectJourney'),
      endProjectJourney: b('endProjectJourney'),
      declareReturn: b('declareReturn'),
      startReturnJourney: b('startReturnJourney'),
      endReturnJourney: b('endReturnJourney'),
      finishTravel: b('finishTravel'),
      correct: b('correct'),
    );
  }
}

/// The server's travel answer for one project.
class TravelState {
  const TravelState({required this.projectId, this.ratePerKm = 0, this.record, this.currentSessionMode, this.activeJourney, this.can = const TravelCan(), this.blockedByOtherProject = false});

  final String projectId;
  final double ratePerKm;
  final TravelRecord? record;
  final String? currentSessionMode;
  final TravelJourney? activeJourney;
  final TravelCan can;
  final bool blockedByOtherProject;

  bool get hasRecord => record != null;

  /// Mode of the current session (server), else the record's mode.
  String? get sessionMode => currentSessionMode ?? record?.mode;

  /// Complete & End offers "Return bike travel pending?": the server allows the declaration, or the record has bike travel.
  bool get offersReturnChoice => can.declareReturn || (record != null && (record!.bikeCapable || record!.hasBikeTravel));

  factory TravelState.fromJson(Map<String, dynamic> j, {String projectId = ''}) {
    final pid = (j['projectId'] ?? projectId).toString();
    return TravelState(
      projectId: pid.isEmpty ? projectId : pid,
      ratePerKm: j['ratePerKm'] is num ? (j['ratePerKm'] as num).toDouble() : 0,
      record: j['record'] is Map ? TravelRecord.fromJson(Map<String, dynamic>.from(j['record'] as Map)) : null,
      currentSessionMode: j['currentSessionMode']?.toString(),
      activeJourney: j['activeJourney'] is Map ? TravelJourney.fromJson(Map<String, dynamic>.from(j['activeJourney'] as Map)) : null,
      can: TravelCan.fromJson(j['can']),
      blockedByOtherProject: j['blockedByOtherProject'] == true,
    );
  }
}

class TravelPendingItem {
  const TravelPendingItem({required this.projectId, this.code = '', this.name = '', required this.state});
  final String projectId, code, name;
  final TravelState state;

  factory TravelPendingItem.fromJson(Map<String, dynamic> j) {
    final p = j['project'] is Map ? j['project'] as Map : const {};
    final id = (p['id'] ?? j['projectId'] ?? '').toString();
    return TravelPendingItem(projectId: id, code: (p['code'] ?? '').toString(), name: (p['name'] ?? '').toString(), state: TravelState.fromJson(j, projectId: id));
  }
}

/// start / end / complete-end answer: the lifecycle and the travel state together.
class TravelResult {
  const TravelResult(this.lifecycle, this.travel);
  final ProjectLifecycle? lifecycle;
  final TravelState travel;
}

/// Plain-language text (English; shown through `context.ui`) for the travel error codes. Unknown codes keep the server message.
String travelErrorText(ApiException e) => switch (e.code) {
      'ODOMETER_REQUIRED' => 'Odometer photo and reading are required.',
      'ODOMETER_PHOTO_REQUIRED' => 'Take the odometer photo with the camera.',
      'ODOMETER_LOWER_THAN_START' => 'The end reading cannot be lower than the start reading.',
      'GPS_REQUIRED' => 'GPS location is required. Turn on location and take the photo again.',
      'GPS_STALE' => 'The GPS reading is too old. Take the photo again.',
      'PHOTO_TOO_OLD' => 'The photo is too old. Take a new photo.',
      'PHOTO_TIME_INVALID' => 'The photo time is not valid. Take a new photo.',
      'BIKE_JOURNEY_ACTIVE' => 'Another bike journey is still open. End it first.',
      'TRAVEL_MODE_NOT_BOTH' => 'Bike journeys are not used in Public Transport mode. Choose Both at Start to record bike journeys.',
      'RETURN_TRAVEL_NOT_PENDING' => 'Return travel is not pending for this project.',
      'RETURN_EVIDENCE_OR_NO_FURTHER' => 'Record a return bike journey, or choose No further return bike travel.',
      'PROJECT_STILL_ACTIVE' => 'End the project first.',
      'CORRECTION_NOT_REQUESTED' => 'No correction was requested.',
      'STALE_TRAVEL_RECORD' => 'The travel record changed. Please try again.',
      _ => e.message,
    };
