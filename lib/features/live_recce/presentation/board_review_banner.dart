import 'package:flutter/material.dart';
import '../../../core/theme/app_theme.dart';
import '../../../l10n/l10n.dart';
import '../data/recce_models.dart';

/// Board-wise review status at the top of Shop Details (approved 2026-12-26), one line per status and deciding team, e.g.
/// "2 Boards Verified" / "1 Board Rejected by Operations Team" / "1 Board Waiting for Review". The colour follows the most serious
/// line: rejected red, reverted amber, waiting the pending amber, all verified green. Lines wrap on narrow screens.
class BoardReviewBanner extends StatelessWidget {
  const BoardReviewBanner({super.key, required this.lines});
  final List<BoardReviewLine> lines;

  static (Color, IconData) styleOf(BoardReviewKind k) => switch (k) {
        BoardReviewKind.verified => (AdinnColors.success, Icons.check_circle),
        BoardReviewKind.rejected => (AdinnColors.red, Icons.cancel),
        BoardReviewKind.reverted => (AdinnColors.warning, Icons.undo),
        BoardReviewKind.waiting => (AdinnColors.warning, Icons.hourglass_top),
      };

  static String textOf(BuildContext context, BoardReviewLine l) {
    final one = l.count == 1;
    final (plain, byTeam) = switch (l.kind) {
      BoardReviewKind.verified => (one ? '{0} Board Verified' : '{0} Boards Verified', null),
      BoardReviewKind.waiting => (one ? '{0} Board Waiting for Review' : '{0} Boards Waiting for Review', null),
      BoardReviewKind.rejected => (one ? '{0} Board Rejected' : '{0} Boards Rejected', one ? '{0} Board Rejected by {1}' : '{0} Boards Rejected by {1}'),
      BoardReviewKind.reverted => (one ? '{0} Board Reverted' : '{0} Boards Reverted', one ? '{0} Board Reverted by {1}' : '{0} Boards Reverted by {1}'),
    };
    final team = l.team;
    return team == null || byTeam == null ? context.uf(plain, [l.count]) : context.uf(byTeam, [l.count, context.ui(team)]);
  }

  @override
  Widget build(BuildContext context) {
    final kinds = lines.map((l) => l.kind).toSet();
    final main = kinds.contains(BoardReviewKind.rejected)
        ? BoardReviewKind.rejected
        : kinds.contains(BoardReviewKind.reverted)
            ? BoardReviewKind.reverted
            : kinds.contains(BoardReviewKind.waiting)
                ? BoardReviewKind.waiting
                : BoardReviewKind.verified;
    final (color, _) = styleOf(main);
    return Container(
      key: ValueKey('board-review-banner-${main.name}'),
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final (i, l) in lines.indexed)
          Padding(
            padding: EdgeInsets.only(top: i == 0 ? 0 : 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Icon(styleOf(l.kind).$2, color: styleOf(l.kind).$1, size: 20),
              const SizedBox(width: 8),
              Expanded(child: Text(textOf(context, l), style: TextStyle(color: styleOf(l.kind).$1, fontWeight: FontWeight.w800))),
            ]),
          ),
      ]),
    );
  }
}

/// The board-wise banner for [lines], or null (the normal recce banner stays).
Widget? boardReviewBannerFor(List<BoardReviewLine>? lines) => lines == null || lines.isEmpty ? null : BoardReviewBanner(lines: lines);
