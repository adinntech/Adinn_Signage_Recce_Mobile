/// In-house recce cash returns (`/recce/inhouse/projects/:projectId/returns`, backend `recce-returns` module).
///
/// Amounts arrive in rupees and are kept as integer paise. The phone never posts anything: Recce Operations approves a return
/// on the web, the server then adds it to `returned` and the outstanding drops. Files, versions and events reuse the bill types.
library;

import 'recce_bill_models.dart';

export 'recce_bill_models.dart' show BillFile, BillVersion, BillEvent, BillCountAmount, LocalBillFile, BillDraftRow, paiseToRupees;

typedef ReturnJson = Map<String, dynamic>;

int? _paiseOf(dynamic v) => v is num && v.isFinite ? (v * 100).round() : null;
int _int(dynamic v, [int fallback = 0]) => v is num && v.isFinite ? v.toInt() : fallback;
String? _str(dynamic v) => v is String && v.isNotEmpty ? v : null;
DateTime? _date(dynamic v) => v is String ? DateTime.tryParse(v)?.toLocal() : null;
List<ReturnJson> _maps(dynamic v) => v is List ? [for (final e in v) if (e is Map) Map<String, dynamic>.from(e)] : const [];
ReturnJson _map(dynamic v) => v is Map ? Map<String, dynamic>.from(v) : const <String, dynamic>{};

enum RecceReturnStatus { pending, rejected, posting, returned, unknown }

RecceReturnStatus returnStatusOf(String? s) => switch (s) {
      'PENDING' => RecceReturnStatus.pending,
      'REJECTED' => RecceReturnStatus.rejected,
      'POSTING' => RecceReturnStatus.posting,
      'RETURNED' => RecceReturnStatus.returned,
      _ => RecceReturnStatus.unknown,
    };

class RecceReturn {
  const RecceReturn({
    required this.id,
    required this.returnNo,
    required this.status,
    required this.currentVersion,
    required this.paise,
    this.resubmitted = false,
    this.description = '',
    this.files = const [],
    this.voice = const [],
    this.submittedAt,
    this.lastSubmittedAt,
    this.updatedAt,
    this.editable = false,
    this.rejectionReason,
    this.rejectedBy,
    this.rejectedAt,
    this.approvedBy,
    this.approvedAt,
    this.returnedAt,
    this.versions = const [],
    this.events = const [],
  });

  final String id;
  final String returnNo;
  final RecceReturnStatus status;
  final int currentVersion;
  final int? paise;
  final bool resubmitted;
  final String description;
  final List<BillFile> files;
  final List<BillFile> voice;
  final DateTime? submittedAt;
  final DateTime? lastSubmittedAt;
  final DateTime? updatedAt;

  /// Server flag: PENDING or REJECTED (an approved return never changes).
  final bool editable;
  final String? rejectionReason;
  final String? rejectedBy;
  final DateTime? rejectedAt;
  final String? approvedBy;
  final DateTime? approvedAt;
  final DateTime? returnedAt;
  final List<BillVersion> versions;
  final List<BillEvent> events;

  factory RecceReturn.fromJson(ReturnJson j) {
    final rej = j['rejection'] is Map ? _map(j['rejection']) : null;
    final app = j['approval'] is Map ? _map(j['approval']) : null;
    return RecceReturn(
      id: _str(j['id']) ?? '',
      returnNo: _str(j['returnNo']) ?? '',
      status: returnStatusOf(j['status'] as String?),
      currentVersion: _int(j['currentVersion'], 1),
      paise: _paiseOf(j['amount']),
      resubmitted: j['resubmitted'] == true,
      description: (j['description'] as String?) ?? '',
      files: _maps(j['files']).map(BillFile.fromJson).toList(),
      voice: _maps(j['voice']).map(BillFile.fromJson).toList(),
      submittedAt: _date(j['submittedAt']),
      lastSubmittedAt: _date(j['lastSubmittedAt']),
      updatedAt: _date(j['updatedAt']),
      editable: j['editable'] == true,
      rejectionReason: rej == null ? null : _str(rej['reason']),
      rejectedBy: rej == null ? null : _str(rej['by']),
      rejectedAt: rej == null ? null : _date(rej['at']),
      approvedBy: app == null ? null : _str(app['by']),
      approvedAt: app == null ? null : _date(app['at']),
      returnedAt: _date(j['returnedAt']),
      versions: _maps(j['versions']).map(BillVersion.fromJson).toList(),
      events: _maps(j['events']).map(BillEvent.fromJson).toList(),
    );
  }
}

/// What this login may still return on the project, as the server computed it (outstanding - open returns - open bills).
class ReturnAvailability {
  const ReturnAvailability({this.outstandingPaise, this.pendingBillsPaise, this.pendingReturnsPaise, this.availablePaise});
  final int? outstandingPaise;
  final int? pendingBillsPaise;
  final int? pendingReturnsPaise;
  final int? availablePaise;

  factory ReturnAvailability.fromJson(dynamic v) {
    final j = _map(v);
    return ReturnAvailability(
      outstandingPaise: _paiseOf(j['outstanding']),
      pendingBillsPaise: _paiseOf(j['pendingBills']),
      pendingReturnsPaise: _paiseOf(j['pendingReturns']),
      availablePaise: _paiseOf(j['available']),
    );
  }
}

/// `GET /recce/inhouse/projects/:projectId/returns`: this login's own returns of one project (newest first) and their totals.
class RecceReturnList {
  const RecceReturnList({
    required this.projectId,
    this.returns = const [],
    this.pending = const BillCountAmount(),
    this.returned = const BillCountAmount(),
    this.rejected = const BillCountAmount(),
    this.availability = const ReturnAvailability(),
  });
  final String projectId;
  final List<RecceReturn> returns;
  final BillCountAmount pending;
  final BillCountAmount returned;
  final BillCountAmount rejected;
  final ReturnAvailability availability;

  factory RecceReturnList.fromJson(ReturnJson j) {
    final s = _map(j['summary']);
    return RecceReturnList(
      projectId: _str(j['projectId']) ?? '',
      returns: _maps(j['returns']).map(RecceReturn.fromJson).toList(),
      pending: BillCountAmount.fromJson(s['pending']),
      returned: BillCountAmount.fromJson(s['returned']),
      rejected: BillCountAmount.fromJson(s['rejected']),
      availability: ReturnAvailability.fromJson(j['availability']),
    );
  }
}

/// Payment screenshots are pictures only (the server checks the content again).
const returnFileExtensions = {'jpg', 'jpeg', 'png'};
const maxReturnRows = 20;
const maxFilesPerReturn = 10;
const maxVoicePerReturn = 3;

/// Same amount rules as a bill (> 0, at most 2 decimals, at most ₹10,00,000), with the return wording.
({int? paise, String? error}) parseReturnAmount(String text) {
  final r = parseBillAmount(text);
  return r.error == 'Enter the bill amount' ? (paise: null, error: 'Enter the return amount') : r;
}
