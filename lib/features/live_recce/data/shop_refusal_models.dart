part of 'recce_models.dart';

/* ------------------------------------------------------------------ shop refusal with visit proof (server: shop-refusal module) */

/// Refusal statuses as the server sends them.
abstract final class RefusalStatus {
  static const pendingReview = 'PENDING_REVIEW';
  static const approved = 'APPROVED';
  static const rejected = 'REJECTED';
  static const reverted = 'REVERTED';
}

const refusalStatusLabels = <String, String>{
  RefusalStatus.pendingReview: 'Refusal Pending Review',
  RefusalStatus.approved: 'Refusal Approved',
  RefusalStatus.rejected: 'Refusal Not Accepted',
  RefusalStatus.reverted: 'Refusal Reverted',
};

class RefusalReason {
  const RefusalReason(this.code, this.label);
  final String code;
  final String label;
  bool get isOther => code == 'OTHER';
}

/// Shown when the server sends no list; same codes and order as the server.
const defaultRefusalReasons = <RefusalReason>[
  RefusalReason('BOARD_NOT_NEEDED', 'Shop owner does not need the board'),
  RefusalReason('INSTALLATION_NOT_ALLOWED', 'Shop owner does not allow the board installation'),
  RefusalReason('LANDLORD_NOT_ALLOWED', 'Building owner / landlord does not allow the board'),
  RefusalReason('OTHER', 'Other'),
];

/// The small refusal summary of a shop list row.
class RefusalRowInfo {
  const RefusalRowInfo({required this.id, required this.status, this.reasonLabel = ''});
  final String id;
  final String status;
  final String reasonLabel;
  bool get active => status == RefusalStatus.pendingReview || status == RefusalStatus.approved;
  String get label => refusalStatusLabels[status] ?? status;

  static RefusalRowInfo? fromJson(dynamic v) {
    if (v is! Map) return null;
    final j = Map<String, dynamic>.from(v);
    final status = _s(j['status']);
    if (status == null) return null;
    return RefusalRowInfo(id: (j['id'] ?? '').toString(), status: status, reasonLabel: (j['reasonLabel'] ?? '').toString());
  }
}

/// The `refusal` block of a shop (detail and `GET .../refusal`). The server decides [canRefuse]; the phone only shows it.
class ShopRefusalState {
  const ShopRefusalState({
    this.status,
    this.active = false,
    this.canRefuse = false,
    this.blockedReason,
    this.currentId,
    this.reasonLabel,
    this.remarks = '',
    this.submittedAt,
    this.decidedAt,
    this.decidedRole,
    this.rejectionReason,
    this.reopenedAt,
    this.reopenReason,
    this.reopenedRole,
    this.reasons = defaultRefusalReasons,
  });

  final String? status;

  /// Pending review or approved: the shop is closed for normal recce (read only).
  final bool active;
  final bool canRefuse;
  final String? blockedReason;
  final String? currentId;
  final String? reasonLabel;
  final String remarks;
  final DateTime? submittedAt;
  final DateTime? decidedAt;
  final String? decidedRole;
  final String? rejectionReason;

  /// The last refusal was reverted by a reviewer: the shop is back to normal recce (fresh contact verification first).
  final DateTime? reopenedAt;
  final String? reopenReason;

  /// The role of the reviewer who reverted (server `reopened.role`). Null on older servers.
  final String? reopenedRole;
  final List<RefusalReason> reasons;

  bool get pending => status == RefusalStatus.pendingReview;
  bool get approved => status == RefusalStatus.approved;
  bool get rejected => status == RefusalStatus.rejected;
  bool get reverted => status == RefusalStatus.reverted;
  String get label => refusalStatusLabels[status] ?? (status ?? '');

  static ShopRefusalState? fromJson(dynamic v) {
    if (v is! Map) return null;
    final j = Map<String, dynamic>.from(v);
    final cur = _m(j['current']);
    final reopened = _m(j['reopened']);
    final reasons = [
      for (final r in _ml(j['reasons']))
        if (_s(r['code']) != null) RefusalReason(_s(r['code'])!, _s(r['label']) ?? _s(r['code'])!),
    ];
    return ShopRefusalState(
      status: _s(j['status']),
      active: j['active'] == true,
      canRefuse: j['canRefuse'] == true,
      blockedReason: _s(j['blockedReason']),
      currentId: _s(cur['id']),
      reasonLabel: _s(cur['reasonLabel']),
      remarks: (cur['remarks'] ?? '').toString(),
      submittedAt: _dt(cur['submittedAt']),
      decidedAt: _dt(cur['decidedAt']),
      decidedRole: _s(cur['decidedRole']),
      rejectionReason: _s(cur['rejectionReason']),
      reopenedAt: _dt(reopened['at']),
      reopenReason: _s(reopened['reason']),
      reopenedRole: _s(reopened['role']),
      reasons: reasons.isEmpty ? defaultRefusalReasons : reasons,
    );
  }
}

/// What the top banner of a live shop says about its refusal (2026-12-26). Null = no refusal banner: the normal recce banner shows.
enum RefusalBannerKind { pending, approved, rejected, reverted }

/// The team of a reviewer role as the server stored it for that decision. Null = unknown role: no team is guessed.
String? refusalTeamOf(String? role) => switch (role) {
      'OPERATIONS' || 'RECCE_COORDINATOR' => 'Operations Team',
      'CLIENT_SERVICING' => 'Client Servicing Team',
      'SUPER_ADMIN' => 'Admin Team',
      _ => null,
    };

/// The refusal banner of a shop and the team that took THAT decision. [shopVersion] = the shop's recce submission version
/// (server `version` = currentVersion). A refusal can only be sent while the shop was never submitted (currentVersion 0), and a reject or
/// revert does not submit, so a version above 0 means a recce was submitted after the refusal: the normal recce banner takes over then.
({RefusalBannerKind kind, String? team})? refusalBannerOf(ShopRefusalState? s, int shopVersion) {
  if (s == null) return null;
  if (s.pending) return (kind: RefusalBannerKind.pending, team: null);
  if (s.approved) return (kind: RefusalBannerKind.approved, team: refusalTeamOf(s.decidedRole));
  if (shopVersion > 0) return null;
  if (s.rejected) return (kind: RefusalBannerKind.rejected, team: refusalTeamOf(s.decidedRole));
  // The revert's own actor: `decidedRole` is still the original approver here and is never used for a revert.
  if (s.reverted) return (kind: RefusalBannerKind.reverted, team: refusalTeamOf(s.reopenedRole));
  return null;
}

/// One stored refusal (history, no money).
class RefusalRecord {
  const RefusalRecord({
    required this.id,
    required this.status,
    required this.reasonLabel,
    this.remarks = '',
    this.submittedAt,
    this.photoId,
    this.voice = const [],
    this.lat,
    this.lng,
    this.accuracy,
    this.distanceM,
    this.approvedRole,
    this.approvedAt,
    this.rejectionReason,
    this.revertReason,
    this.revertedAt,
  });

  final String id;
  final String status;
  final String reasonLabel;
  final String remarks;
  final DateTime? submittedAt;
  final String? photoId;
  final List<ContactVoice> voice;
  final double? lat;
  final double? lng;
  final double? accuracy;
  final int? distanceM;
  final String? approvedRole;
  final DateTime? approvedAt;
  final String? rejectionReason;
  final String? revertReason;
  final DateTime? revertedAt;
  String get label => refusalStatusLabels[status] ?? status;

  factory RefusalRecord.fromJson(Json j) {
    final gps = _m(j['gps']);
    final approval = _m(j['approval']);
    final rejection = _m(j['rejection']);
    final revert = _m(j['revert']);
    return RefusalRecord(
      id: (j['id'] ?? '').toString(),
      status: (j['status'] ?? '').toString(),
      reasonLabel: (j['reasonLabel'] ?? '').toString(),
      remarks: (j['remarks'] ?? '').toString(),
      submittedAt: _dt(j['submittedAt']),
      photoId: _s(_m(j['photo'])['id']),
      voice: [for (final v in _ml(j['voice'])) ContactVoice(id: (v['id'] ?? '').toString(), name: (v['name'] ?? 'voice').toString(), size: _i(v['size']))],
      lat: (gps['lat'] as num?)?.toDouble(),
      lng: (gps['lng'] as num?)?.toDouble(),
      accuracy: (gps['accuracy'] as num?)?.toDouble(),
      distanceM: (j['distanceM'] as num?)?.round(),
      approvedRole: _s(approval['role']),
      approvedAt: _dt(approval['at']),
      rejectionReason: _s(rejection['note']),
      revertReason: _s(revert['reason']),
      revertedAt: _dt(revert['at']),
    );
  }
}

/// `GET /recce/shops/:siteId/refusal` (also the answer of a submit).
class ShopRefusalView {
  const ShopRefusalView({required this.refusal, this.history = const [], this.replayed = false});
  final ShopRefusalState refusal;
  final List<RefusalRecord> history;
  final bool replayed;

  factory ShopRefusalView.fromJson(Json j) => ShopRefusalView(
        refusal: ShopRefusalState.fromJson(j['refusal']) ?? const ShopRefusalState(),
        history: [for (final r in _ml(j['history'])) RefusalRecord.fromJson(r)],
        replayed: j['replayed'] == true,
      );
}
