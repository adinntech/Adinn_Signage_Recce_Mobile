/// In-house recce daily bills (`/recce/inhouse/projects/:projectId/bills`, backend `recce-bills` module).
///
/// Amounts arrive in rupees and are kept here as integer paise (no float drift). The phone never settles anything: Recce
/// Operations approves a bill on the web, the server then moves its amount into `settled` and the outstanding drops.
library;

import '../../photos/camera_gps.dart' show CaptureGps;

typedef BillJson = Map<String, dynamic>;

int? _paiseOf(dynamic v) => v is num && v.isFinite ? (v * 100).round() : null;
int _int(dynamic v, [int fallback = 0]) => v is num && v.isFinite ? v.toInt() : fallback;
String? _str(dynamic v) => v is String && v.isNotEmpty ? v : null;
DateTime? _date(dynamic v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;
List<BillJson> _maps(dynamic v) => v is List ? [for (final e in v) if (e is Map) Map<String, dynamic>.from(e)] : const [];

enum RecceBillStatus { pending, rejected, settling, settled, unknown }

RecceBillStatus billStatusOf(String? s) => switch (s) {
      'PENDING' => RecceBillStatus.pending,
      'REJECTED' => RecceBillStatus.rejected,
      'SETTLING' => RecceBillStatus.settling,
      'SETTLED' => RecceBillStatus.settled,
      _ => RecceBillStatus.unknown,
    };

/// A stored bill picture / PDF / voice note (bytes only through the authorised file route).
class BillFile {
  const BillFile({required this.id, required this.name, this.mimeType, this.size});
  final String id;
  final String name;
  final String? mimeType;
  final int? size;

  bool get isImage => (mimeType ?? '').startsWith('image/');
  bool get isPdf => mimeType == 'application/pdf';
  bool get isAudio => (mimeType ?? '').startsWith('audio/');

  factory BillFile.fromJson(BillJson j) =>
      BillFile(id: _str(j['id']) ?? '', name: _str(j['name']) ?? 'file', mimeType: _str(j['mimeType']), size: j['size'] is num ? _int(j['size']) : null);
}

class BillVersion {
  const BillVersion({required this.version, required this.paise, this.description = '', this.files = const [], this.voice = const [], this.submittedAt});
  final int version;
  final int? paise;
  final String description;
  final List<BillFile> files;
  final List<BillFile> voice;
  final DateTime? submittedAt;

  factory BillVersion.fromJson(BillJson j) => BillVersion(
        version: _int(j['version'], 1),
        paise: _paiseOf(j['amount']),
        description: (j['description'] as String?) ?? '',
        files: _maps(j['files']).map(BillFile.fromJson).toList(),
        voice: _maps(j['voice']).map(BillFile.fromJson).toList(),
        submittedAt: _date(j['submittedAt']),
      );
}

class BillEvent {
  const BillEvent({required this.action, this.at, this.version, this.paise, this.reason, this.by});
  final String action;
  final DateTime? at;
  final int? version;
  final int? paise;
  final String? reason;
  final String? by;

  factory BillEvent.fromJson(BillJson j) => BillEvent(
        action: _str(j['action']) ?? '',
        at: _date(j['at']),
        version: j['version'] is num ? _int(j['version']) : null,
        paise: _paiseOf(j['amount']),
        reason: _str(j['reason']),
        by: _str(j['by']),
      );
}

class RecceBill {
  const RecceBill({
    required this.id,
    required this.billNo,
    required this.status,
    required this.currentVersion,
    required this.paise,
    this.resubmitted = false,
    this.description = '',
    this.files = const [],
    this.voice = const [],
    this.submittedAt,
    this.lastSubmittedAt,
    this.editable = false,
    this.rejectionReason,
    this.rejectedBy,
    this.rejectedAt,
    this.approvedBy,
    this.approvedAt,
    this.settledAt,
    this.versions = const [],
    this.events = const [],
  });

  final String id;
  final String billNo;
  final RecceBillStatus status;
  final int currentVersion;
  final int? paise;
  final bool resubmitted;
  final String description;
  final List<BillFile> files;
  final List<BillFile> voice;
  final DateTime? submittedAt;
  final DateTime? lastSubmittedAt;

  /// Server flag: PENDING or REJECTED (editable until settled).
  final bool editable;
  final String? rejectionReason;
  final String? rejectedBy;
  final DateTime? rejectedAt;
  final String? approvedBy;
  final DateTime? approvedAt;
  final DateTime? settledAt;
  final List<BillVersion> versions;
  final List<BillEvent> events;

  factory RecceBill.fromJson(BillJson j) {
    final rej = j['rejection'] is Map ? Map<String, dynamic>.from(j['rejection'] as Map) : null;
    final app = j['approval'] is Map ? Map<String, dynamic>.from(j['approval'] as Map) : null;
    return RecceBill(
      id: _str(j['id']) ?? '',
      billNo: _str(j['billNo']) ?? '',
      status: billStatusOf(j['status'] as String?),
      currentVersion: _int(j['currentVersion'], 1),
      paise: _paiseOf(j['amount']),
      resubmitted: j['resubmitted'] == true,
      description: (j['description'] as String?) ?? '',
      files: _maps(j['files']).map(BillFile.fromJson).toList(),
      voice: _maps(j['voice']).map(BillFile.fromJson).toList(),
      submittedAt: _date(j['submittedAt']),
      lastSubmittedAt: _date(j['lastSubmittedAt']),
      editable: j['editable'] == true,
      rejectionReason: rej == null ? null : _str(rej['reason']),
      rejectedBy: rej == null ? null : _str(rej['by']),
      rejectedAt: rej == null ? null : _date(rej['at']),
      approvedBy: app == null ? null : _str(app['by']),
      approvedAt: app == null ? null : _date(app['at']),
      settledAt: _date(j['settledAt']),
      versions: _maps(j['versions']).map(BillVersion.fromJson).toList(),
      events: _maps(j['events']).map(BillEvent.fromJson).toList(),
    );
  }
}

class BillCountAmount {
  const BillCountAmount({this.count = 0, this.paise});
  final int count;
  final int? paise;
  factory BillCountAmount.fromJson(dynamic v) {
    final j = v is Map ? Map<String, dynamic>.from(v) : const <String, dynamic>{};
    return BillCountAmount(count: _int(j['count']), paise: _paiseOf(j['amount']));
  }
}

/// `GET /recce/inhouse/projects/:projectId/bills`: this login's own bills of one project (newest first) and their totals.
class RecceBillList {
  const RecceBillList({required this.projectId, this.bills = const [], this.pending = const BillCountAmount(), this.rejected = const BillCountAmount(), this.settled = const BillCountAmount(), this.total = const BillCountAmount()});
  final String projectId;
  final List<RecceBill> bills;
  final BillCountAmount pending;
  final BillCountAmount rejected;
  final BillCountAmount settled;
  final BillCountAmount total;

  factory RecceBillList.fromJson(BillJson j) {
    final s = j['summary'] is Map ? Map<String, dynamic>.from(j['summary'] as Map) : const <String, dynamic>{};
    return RecceBillList(
      projectId: _str(j['projectId']) ?? '',
      bills: _maps(j['bills']).map(RecceBill.fromJson).toList(),
      pending: BillCountAmount.fromJson(s['pending']),
      rejected: BillCountAmount.fromJson(s['rejected']),
      settled: BillCountAmount.fromJson(s['settled']),
      total: BillCountAmount.fromJson(s['total']),
    );
  }
}

/// A file picked on the phone, not yet uploaded.
class LocalBillFile {
  const LocalBillFile({required this.path, required this.name, this.gps});
  final String path;
  final String name;

  /// The camera capture's own location (null for a gallery picture or a PDF: those never get one). Kept on the phone with the row;
  /// the bill / return endpoints have no field for it yet, so it is not uploaded.
  final CaptureGps? gps;
  String get extension {
    final i = name.lastIndexOf('.');
    return i < 0 ? '' : name.substring(i + 1).toLowerCase();
  }

  bool get isPdf => extension == 'pdf';
}

/// One row of the Submit Bills screen. [key] is stable for the life of the row (never the list index).
class BillDraftRow {
  BillDraftRow(this.key);
  final String key;
  final List<LocalBillFile> files = [];
  final List<LocalBillFile> voice = [];
  /// The effective description that is sent (preset label, the typed custom text, or free text set directly). Never "Custom".
  String description = '';
  /// Dropdown state of the Submit Bills screen: null (none), one of [billDescriptionPresets], or [billDescriptionCustom].
  String? descChoice;
  /// What was typed under "Custom"; kept while another choice is selected but never sent then.
  String customText = '';
  String amount = '';

  bool get isBlank => files.isEmpty && voice.isEmpty && description.trim().isEmpty && amount.trim().isEmpty;
}

/// Preset descriptions of a bill; the stored value is the English label (Tamil is display only). Custom = what the person types.
const billDescriptionPresets = <String>['Food', 'Travel', 'Accommodation', 'Refreshment'];
const billDescriptionCustom = 'Custom';

/// Bill picture / PDF extensions the server accepts; voice notes are recorded as .m4a.
const billFileExtensions = {'jpg', 'jpeg', 'png', 'pdf'};
const maxBillRows = 20;
const maxFilesPerBill = 10;
const maxVoicePerBill = 3;
const maxBillPaise = 100000000; // ₹10,00,000

final _amountPattern = RegExp(r'^\d{1,7}(\.\d{1,2})?$');

/// Amount text -> paise, or the reason it is invalid (same rules as the server: > 0, at most 2 decimals, at most ₹10,00,000).
({int? paise, String? error}) parseBillAmount(String text) {
  final t = text.trim();
  if (t.isEmpty) return (paise: null, error: 'Enter the bill amount');
  if (!_amountPattern.hasMatch(t)) {
    return (paise: null, error: t.contains('.') && t.split('.').last.length > 2 ? 'Use at most 2 decimal places' : 'Enter a valid amount');
  }
  final parts = t.split('.');
  final paise = int.parse(parts[0]) * 100 + (parts.length > 1 ? int.parse(parts[1].padRight(2, '0')) : 0);
  if (paise <= 0) return (paise: null, error: 'The amount must be more than zero');
  if (paise > maxBillPaise) return (paise: null, error: 'The amount is too large');
  return (paise: paise, error: null);
}

/// Paise -> the rupee number sent to the server (exact for 2 decimals).
num paiseToRupees(int paise) => paise % 100 == 0 ? paise ~/ 100 : paise / 100;
