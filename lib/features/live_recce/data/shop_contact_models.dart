part of 'recce_models.dart';

/* ------------------------------------------------------------------ shop contact verification (server: shop-contact module) */

/// Contact statuses as the server sends them.
abstract final class ContactStatus {
  static const pending = 'CONTACT_PENDING';
  static const onHold = 'ON_HOLD';
  static const confirmed = 'CONTACT_CONFIRMED';
}

const contactStatusLabels = <String, String>{
  ContactStatus.pending: 'Contact Pending',
  ContactStatus.onHold: 'On Hold',
  ContactStatus.confirmed: 'Contact Confirmed',
};

/// The `contact` block of a shop (list row, detail, contact view). Everything is decided by the server; the phone never unlocks a
/// shop by itself. A missing block (older server) means "no verification": [locked] false.
class ShopContactState {
  const ShopContactState({
    required this.status,
    this.required = false,
    this.locked = false,
    this.canRetry = false,
    this.attemptCount = 0,
    this.lastAttemptAt,
    this.heldAt,
    this.holdReasonCode,
    this.holdReasonLabel,
    this.confirmedAt,
    this.reopened = false,
    this.reopenedAt,
    this.reopenReason,
  });

  final String status;
  final bool required;

  /// True while the recce of this shop may not start (server: not started and not confirmed by the current assignee).
  final bool locked;
  final bool canRetry;
  final int attemptCount;
  final DateTime? lastAttemptAt;
  final DateTime? heldAt;
  final String? holdReasonCode;
  final String? holdReasonLabel;
  final DateTime? confirmedAt;

  /// The shop was reopened after a reverted shop refusal: a fresh contact verification is required (the server enforces it).
  final bool reopened;
  final DateTime? reopenedAt;
  final String? reopenReason;

  bool get onHold => status == ContactStatus.onHold;
  bool get confirmed => status == ContactStatus.confirmed;
  String get label => contactStatusLabels[status] ?? status;

  static ShopContactState? fromJson(dynamic v) {
    if (v is! Map) return null;
    final j = Map<String, dynamic>.from(v);
    final status = _s(j['status']);
    if (status == null) return null;
    final reason = _m(j['latestHoldReason']);
    return ShopContactState(
      status: status,
      required: j['required'] == true,
      locked: j['locked'] == true,
      canRetry: j['canRetry'] == true,
      attemptCount: _i(j['attemptCount']),
      lastAttemptAt: _dt(j['lastAttemptAt']),
      heldAt: _dt(j['heldAt']),
      holdReasonCode: _s(reason['code']),
      holdReasonLabel: _s(reason['label']),
      confirmedAt: _dt(j['confirmedAt']),
      reopened: j['reopened'] == true,
      reopenedAt: _dt(j['reopenedAt']),
      reopenReason: _s(j['reopenReason']),
    );
  }
}

class HoldReason {
  const HoldReason(this.code, this.label);
  final String code;
  final String label;
  bool get isOther => code == 'OTHER';
}

/// Reasons no longer offered for a new attempt (older servers may still list them); stored history keeps showing them.
const retiredHoldReasonCodes = <String>{'BOARD_NOT_NEEDED', 'LATER_VISIT'};

/// Shown when the server sends no list (never happens with a current server); same codes and order as the server.
const defaultHoldReasons = <HoldReason>[
  HoldReason('NO_ANSWER', 'Shop owner did not attend the call'),
  HoldReason('OWNER_NOT_AVAILABLE', 'Shop owner not available'),
  HoldReason('SHOP_CLOSED', 'Shop temporarily closed'),
  HoldReason('UNREACHABLE', 'Phone switched off / unreachable'),
  HoldReason('WRONG_NUMBER', 'Wrong contact number'),
  HoldReason('OTHER', 'Other'),
];

class ContactVoice {
  const ContactVoice({required this.id, required this.name, this.size = 0});
  final String id;
  final String name;
  final int size;
}

/// One contact attempt (immutable history on the server).
class ContactAttempt {
  const ContactAttempt({
    required this.id,
    required this.attemptNo,
    required this.attended,
    this.reasonCode,
    this.reasonLabel,
    this.remarks = '',
    this.voice = const [],
    required this.previousStatus,
    required this.newStatus,
    required this.userType,
    this.by,
    this.createdAt,
  });

  final String id;
  final int attemptNo;
  final bool attended;
  final String? reasonCode;
  final String? reasonLabel;
  final String remarks;
  final List<ContactVoice> voice;
  final String previousStatus;
  final String newStatus;
  final String userType;
  final String? by;
  final DateTime? createdAt;

  factory ContactAttempt.fromJson(Json j) => ContactAttempt(
        id: (j['id'] ?? '').toString(),
        attemptNo: _i(j['attemptNo']),
        attended: j['attended'] == true,
        reasonCode: _s(j['reasonCode']),
        reasonLabel: _s(j['reasonLabel']),
        remarks: (j['remarks'] ?? '').toString(),
        voice: [for (final v in _ml(j['voice'])) ContactVoice(id: (v['id'] ?? '').toString(), name: (v['name'] ?? 'voice').toString(), size: _i(v['size']))],
        previousStatus: (j['previousStatus'] ?? '').toString(),
        newStatus: (j['newStatus'] ?? '').toString(),
        userType: (j['userType'] ?? '').toString(),
        by: _s(j['by']),
        createdAt: _dt(j['createdAt']),
      );
}

/// `GET /recce/shops/:siteId/contact` (also the answer of a new attempt).
class ShopContactView {
  const ShopContactView({required this.contact, this.reasons = defaultHoldReasons, this.history = const [], this.replayed = false});
  final ShopContactState contact;
  final List<HoldReason> reasons;
  final List<ContactAttempt> history;
  final bool replayed;

  factory ShopContactView.fromJson(Json j) {
    final reasons = [
      for (final r in _ml(j['reasons']))
        if (_s(r['code']) != null) HoldReason(_s(r['code'])!, _s(r['label']) ?? _s(r['code'])!),
    ];
    final history = [for (final a in _ml(j['history'])) ContactAttempt.fromJson(a)]..sort((a, b) => a.attemptNo.compareTo(b.attemptNo));
    return ShopContactView(
      contact: ShopContactState.fromJson(j['contact']) ?? const ShopContactState(status: ContactStatus.pending),
      reasons: reasons.isEmpty ? defaultHoldReasons : reasons,
      history: history,
      replayed: j['replayed'] == true,
    );
  }
}
