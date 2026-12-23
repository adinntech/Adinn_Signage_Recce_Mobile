/// The person's own Start / End / Complete & End state on ONE project (server calculated; the phone never works it out).
class LifecycleCounts {
  const LifecycleCounts({this.assigned = 0, this.submitted = 0, this.approved = 0, this.pending = 0, this.rework = 0, this.unclaimed = 0});

  final int assigned, submitted, approved, pending, rework, unclaimed;

  factory LifecycleCounts.fromJson(Object? j) {
    final m = j is Map ? j : const {};
    int i(String k) => m[k] is num ? (m[k] as num).toInt() : 0;
    return LifecycleCounts(assigned: i('assigned'), submitted: i('submitted'), approved: i('approved'), pending: i('pending'), rework: i('rework'), unclaimed: i('unclaimed'));
  }
}

class ProjectLifecycle {
  const ProjectLifecycle({
    required this.projectId,
    this.lifecycle = 'ACTIVE',
    this.sessionState = 'NOT_STARTED',
    this.canStart = false,
    this.canEnd = false,
    this.canCompleteEnd = false,
    this.bottomAction,
    this.editable = false,
    this.readOnlyReason,
    this.counts = const LifecycleCounts(),
    this.startedAt,
    this.completedAt,
    this.endedAt,
    this.activeSessionId,
    this.projectCode = '',
    this.lastFixAt,
  });

  final String projectId;

  /// ACTIVE, REWORK_REQUIRED or COMPLETED (the existing rework wording).
  final String lifecycle;

  /// NOT_STARTED, IN_PROGRESS or ENDED.
  final String sessionState;
  final bool canStart, canEnd, canCompleteEnd;

  /// What the bottom button shows: null (disabled), `END` or `COMPLETE_END`.
  final String? bottomAction;
  final bool editable;
  final String? readOnlyReason;
  final LifecycleCounts counts;
  final DateTime? startedAt, completedAt;

  /// Server time of the last End (null before the first End / older server). Shown as is, never computed on the phone.
  final DateTime? endedAt;
  bool get ended => sessionState == 'ENDED';

  /// The running work session (server id), its project code and the newest GPS time the server has for it.
  final String? activeSessionId;
  final String projectCode;
  final DateTime? lastFixAt;

  bool get started => sessionState == 'IN_PROGRESS';
  bool get completed => lifecycle == 'COMPLETED';
  bool get rework => lifecycle == 'REWORK_REQUIRED';

  factory ProjectLifecycle.fromJson(Map<String, dynamic> j) => ProjectLifecycle(
        projectId: (j['projectId'] ?? '').toString(),
        lifecycle: (j['lifecycle'] ?? 'ACTIVE').toString(),
        sessionState: (j['sessionState'] ?? 'NOT_STARTED').toString(),
        canStart: j['canStart'] == true,
        canEnd: j['canEnd'] == true,
        canCompleteEnd: j['canCompleteEnd'] == true,
        bottomAction: j['bottomAction']?.toString(),
        editable: j['editable'] == true,
        readOnlyReason: j['readOnlyReason']?.toString(),
        counts: LifecycleCounts.fromJson(j['counts']),
        startedAt: DateTime.tryParse((j['startedAt'] ?? '').toString())?.toLocal(),
        completedAt: DateTime.tryParse((j['completedAt'] ?? '').toString())?.toLocal(),
        endedAt: DateTime.tryParse((j['endedAt'] ?? '').toString())?.toLocal(),
        activeSessionId: j['activeSession'] is Map ? (j['activeSession']['id'])?.toString() : null,
        projectCode: j['activeSession'] is Map ? (j['activeSession']['projectCode'] ?? '').toString() : '',
        lastFixAt: j['activeSession'] is Map && j['activeSession']['tracking'] is Map
            ? DateTime.tryParse((j['activeSession']['tracking']['lastFixAt'] ?? '').toString())?.toLocal()
            : null,
      );
}
