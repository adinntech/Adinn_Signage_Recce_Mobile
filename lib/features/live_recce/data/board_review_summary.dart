part of 'recce_models.dart';

/* ------------------------------------------------------------------ board-wise review status (Shop Details top banner) */

/// What one physical board shows in the board-wise summary (approved 2026-12-26).
enum BoardReviewKind { verified, rejected, reverted, waiting }

/// One line of the summary: [count] physical boards in [kind], decided by [team] (null when the role is missing or unknown).
typedef BoardReviewLine = ({BoardReviewKind kind, int count, String? team});

const _decided = {'APPROVED', 'REJECTED', 'REVERTED'};
const _teamOrder = ['Operations Team', 'Client Servicing Team', 'Admin Team'];

/// The latest real decision (approve / reject / revert) on the unit's CURRENT version, or null. Older versions are never read, so a
/// rejection that was fixed and sent again does not count. Ties on time keep the later row (the server appends in order).
UnitVersionReview? _latestDecision(UnitHistory u) {
  UnitVersion? cur;
  for (final v in u.versions) {
    if (v.version == u.currentVersion) cur = v;
  }
  if (cur == null) return null;
  UnitVersionReview? best;
  for (final r in cur.reviews) {
    if (!_decided.contains(r.decision)) continue;
    final b = best;
    if (b == null || b.decidedAt == null || (r.decidedAt != null && !r.decidedAt!.isBefore(b.decidedAt!))) best = r;
  }
  return best;
}

/// The kind and deciding team of one unit, or null when it is not counted (DRAFT, or a status this app does not know).
({BoardReviewKind kind, String? team})? boardReviewOf(UnitHistory u) {
  final last = _latestDecision(u);
  switch (u.status) {
    case 'APPROVED':
      return (kind: BoardReviewKind.verified, team: null);
    case 'SUBMITTED' || 'UNDER_REVIEW':
      return (kind: BoardReviewKind.waiting, team: null);
    case 'REWORK' || 'REJECTED':
      // Reverted only when the latest decision on this version is the revert itself; the unit status alone is REWORK for both.
      if (last?.decision == 'REVERTED') return (kind: BoardReviewKind.reverted, team: refusalTeamOf(last!.reviewerRole));
      return (kind: BoardReviewKind.rejected, team: last?.decision == 'REJECTED' ? refusalTeamOf(last!.reviewerRole) : null);
    default:
      return null;
  }
}

/// The board-wise summary of a shop, or null when no board has a review decision yet (the normal recce banner stays).
///
/// Counts physical units: one per unique `unitId` (a media line with quantity 3 has three units; the media line itself is never
/// counted, and a repeated unit record is counted once, the copy with the highest current version). Rejected and reverted boards are
/// grouped by the team that actually decided; a missing role is shown without a team.
List<BoardReviewLine>? boardReviewSummary(List<UnitHistory> units) {
  final byId = <String, UnitHistory>{};
  for (final u in units) {
    if (u.unitId.isEmpty) continue;
    final had = byId[u.unitId];
    if (had == null || u.currentVersion > had.currentVersion) byId[u.unitId] = u;
  }
  final counts = <(BoardReviewKind, String?), int>{};
  for (final u in byId.values) {
    final r = boardReviewOf(u);
    if (r == null) continue;
    counts.update((r.kind, r.team), (n) => n + 1, ifAbsent: () => 1);
  }
  if (!counts.keys.any((k) => k.$1 != BoardReviewKind.waiting)) return null;
  int teamRank(String? t) => t == null ? _teamOrder.length : _teamOrder.indexOf(t);
  final keys = counts.keys.toList()
    ..sort((a, b) {
      final k = a.$1.index.compareTo(b.$1.index);
      return k != 0 ? k : teamRank(a.$2).compareTo(teamRank(b.$2));
    });
  return [for (final k in keys) (kind: k.$1, count: counts[k]!, team: k.$2)];
}
