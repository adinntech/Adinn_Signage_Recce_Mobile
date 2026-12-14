import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/theme/app_theme.dart';
import '../../data/models/models.dart';
import '../../data/models/rework_flags.dart';
import '../../l10n/l10n.dart';
import '../../state/app_controller.dart';
import '../board/board_editor_screen.dart';
import '../photos/site_photo_view.dart';

/// Reviewer rework shown inside the shop: wording, the red-flag chip, the Shop Details summary and the ONE navigation resolver that
/// both the project shop list and the notifications use to reach the exact flagged photo. Everything here is an overlay on the
/// server's persisted rework requests ([ReworkFlags]); opening or reading a flag never resolves it.

String reworkRequiredText(BuildContext c) =>
    c.isTamil ? 'திருத்தம் தேவை' : 'Rework required';
String reviewerAskedText(BuildContext c) => c.isTamil
    ? 'மதிப்பாய்வாளர் மாற்றங்களைக் கோரியுள்ளார்'
    : 'Reviewer asked for changes';
String viewReworkText(BuildContext c) =>
    c.isTamil ? 'திருத்த விவரங்களைப் பார்க்கவும்' : 'View rework';
String correctionAddedText(BuildContext c) =>
    c.isTamil ? 'திருத்தம் சேர்க்கப்பட்டது' : 'Correction added';

/// Small red flag + label (media cards). Tabs use [ReworkFlagIcon] only, to stay narrow.
class ReworkChip extends StatelessWidget {
  const ReworkChip({super.key, required this.label, this.done = false});

  final String label;

  /// A correction already exists (still to be submitted): green instead of red.
  final bool done;

  @override
  Widget build(BuildContext context) {
    final color = done ? AdinnColors.success : AdinnColors.red;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.6)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(done ? Icons.check_circle : Icons.flag, size: 13, color: color),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The small flag drawn on a media / physical-board tab.
class ReworkFlagIcon extends StatelessWidget {
  const ReworkFlagIcon({super.key, this.done = false});
  final bool done;

  @override
  Widget build(BuildContext context) => Icon(
    done ? Icons.check_circle : Icons.flag,
    size: 14,
    color: done ? AdinnColors.success : AdinnColors.red,
  );
}

/// Shop Details: "Rework required" with the number of items and a "View rework" action. Nothing for a shop without open rework.
class ReworkSummaryCard extends StatelessWidget {
  const ReworkSummaryCard({super.key, required this.shopId});

  final String shopId;

  @override
  Widget build(BuildContext context) {
    final flags = context.watch<AppController>().reworkFlagsOf(shopId);
    if (flags.isEmpty) return const SizedBox.shrink();
    final open = flags.openCount;
    final groups = flags.boardIds.length;
    final done = open == 0 && flags.photos.isNotEmpty;
    final color = done ? AdinnColors.success : AdinnColors.red;
    final detail = open > 0
        ? context.uf(
            open == 1
                ? '{0} item to correct · {1} media type'
                : '{0} items to correct · {1} media type(s)',
            [open, groups],
          )
        : reviewerAskedText(context);
    return Container(
      key: const Key('rework_summary_card'),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.5), width: 1.2),
      ),
      child: Row(
        children: [
          Icon(done ? Icons.check_circle : Icons.flag, color: color),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  done
                      ? correctionAddedText(context)
                      : reworkRequiredText(context),
                  style: TextStyle(color: color, fontWeight: FontWeight.w800),
                ),
                if (!done) Text(detail, style: const TextStyle(fontSize: 12.5)),
              ],
            ),
          ),
          TextButton(
            key: const Key('rework_view'),
            onPressed: () => openReworkTarget(context, shopId: shopId),
            child: Text(viewReworkText(context)),
          ),
        ],
      ),
    );
  }
}

bool _opening = false;

/// Opens the exact flagged photo of [shopId] (the shop must be attached: the live screen has read it). [photoId] picks one flagged
/// photo; without it a single open target opens directly and several offer a list. Never opens an unrelated photo: when the photo is
/// gone the reviewer's own feedback is shown with the reason instead.
Future<void> openReworkTarget(
  BuildContext context, {
  required String shopId,
  String? photoId,
}) async {
  if (_opening) return; // rapid taps never stack two routes
  _opening = true;
  try {
    final c = context.read<AppController>();
    final navigator = Navigator.of(context);
    final shop = c.shop(shopId);
    if (shop == null) return;
    final flags = c.reworkFlagsOf(shopId);
    ReworkPhotoFlag? target;
    if (photoId != null) {
      target = flags.photo(photoId);
    } else {
      final open = flags.openPhotos;
      final pool = open.isNotEmpty ? open : flags.photos;
      if (pool.length == 1) {
        target = pool.single;
      } else if (pool.length > 1) {
        target = await showModalBottomSheet<ReworkPhotoFlag>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          useSafeArea: true,
          builder: (_) => _ReworkPicker(shop: shop, flags: flags, pool: pool),
        );
        if (target == null) return;
      }
    }
    if (target == null) {
      // No photo is named: a board detail (size, quantity, media type) or a shop-level remark.
      final fixed = flags.boardFixes.keys.where(
        (id) => shop.boards.any((b) => b.id == id),
      );
      if (fixed.isNotEmpty) {
        unawaited(
          navigator.push(
            MaterialPageRoute<void>(
              builder: (_) => BoardEditorScreen(
                shopId: shopId,
                boardId: fixed.first,
                initialStep: BoardEditorScreen.boardDetailsStep,
              ),
            ),
          ),
        );
      } else if (context.mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                context.ui(
                  flags.isEmpty
                      ? 'There is no unresolved rework on this shop.'
                      : 'The reviewer asked for changes without naming a photo. Check the Review & Chat messages.',
                ),
              ),
            ),
          );
      }
      return;
    }
    final t = target;
    final board = shop.boards.where((b) => b.id == t.boardId).firstOrNull;
    final photo = board?.photos
        .where((p) => t.photoIds.contains(p.id))
        .firstOrNull;
    if (board == null || photo == null) {
      if (context.mounted) {
        await showReworkFeedbackSheet(
          context,
          t,
          unavailable: context.ui(
            'This photo is no longer on the shop (it was replaced or removed).',
          ),
        );
      }
      return;
    }
    // Not awaited: the guard only covers the moments before the route exists (the route itself blocks further taps).
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(
          builder: (_) => BoardEditorScreen(
            shopId: shopId,
            boardId: board.id,
            initialStep: BoardEditorScreen.photosStep,
            initialUnitId: photo.unitIds.firstOrNull,
            initialPhotoId: photo.id,
          ),
        ),
      ),
    );
  } finally {
    _opening = false;
  }
}

/// The reviewers' original feedback for one flagged photo: every open comment with its reviewer role, in their own words.
Future<void> showReworkFeedbackSheet(
  BuildContext context,
  ReworkPhotoFlag flag, {
  String? unavailable,
  VoidCallback? onOpenEditor,
  String openLabel = 'Open photo',
}) {
  return showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    useSafeArea: true,
    builder: (ctx) => Padding(
      key: const Key('rework_feedback_sheet'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.flag, color: AdinnColors.red),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '${flag.boardLabel.isEmpty ? '' : '${flag.boardLabel} · '}${flag.angle}',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            reviewerAskedText(ctx),
            style: const TextStyle(
              color: AdinnColors.red,
              fontWeight: FontWeight.w700,
            ),
          ),
          if (unavailable != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(unavailable),
            ),
          const SizedBox(height: 8),
          for (final cm in flag.comments)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                [
                  if ((cm.role ?? '').isNotEmpty) cm.role!,
                  if (cm.text.trim().isNotEmpty) cm.text.trim(),
                ].join(': '),
              ),
            ),
          if (flag.comments.isEmpty) Text(ctx.ui('No comment was written.')),
          const SizedBox(height: 8),
          if (onOpenEditor != null)
            FilledButton(
              key: const Key('rework_open_editor'),
              onPressed: () {
                Navigator.pop(ctx);
                onOpenEditor();
              },
              child: Text(ctx.ui(openLabel)),
            )
          else
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(ctx.ui('Close')),
            ),
        ],
      ),
    ),
  );
}

/// Several open requests: grouped by media type, each with the thumbnail, the angle, the reviewer role and the reviewer's comment.
class _ReworkPicker extends StatelessWidget {
  const _ReworkPicker({
    required this.shop,
    required this.flags,
    required this.pool,
  });

  final Shop shop;
  final ReworkFlags flags;
  final List<ReworkPhotoFlag> pool;

  @override
  Widget build(BuildContext context) {
    final byBoard = <String, List<ReworkPhotoFlag>>{};
    for (final f in pool) {
      byBoard.putIfAbsent(f.boardId, () => []).add(f);
    }
    return ListView(
      key: const Key('rework_picker'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      shrinkWrap: true,
      children: [
        Text(
          reworkRequiredText(context),
          style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 17),
        ),
        const SizedBox(height: 8),
        for (final e in byBoard.entries) ...[
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Text(
              e.value.first.boardLabel.isEmpty
                  ? context.ui('Media')
                  : e.value.first.boardLabel,
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
          for (final f in e.value) _row(context, f),
        ],
      ],
    );
  }

  Widget _row(BuildContext context, ReworkPhotoFlag f) {
    final photo = shop.boards
        .where((b) => b.id == f.boardId)
        .expand((b) => b.photos)
        .where((p) => f.photoIds.contains(p.id))
        .firstOrNull;
    final text = f.comments
        .map(
          (c) => [
            if ((c.role ?? '').isNotEmpty) c.role!,
            if (c.text.trim().isNotEmpty) c.text.trim(),
          ].join(': '),
        )
        .join('\n');
    return Card(
      child: ListTile(
        key: Key('rework_pick_${f.photoIds.first}'),
        leading: SizedBox(
          width: 56,
          child: photo == null
              ? const Icon(Icons.image_not_supported_outlined)
              : AnnotatedPhotoView(photo, cacheWidth: 160),
        ),
        title: Text(
          f.angle,
          style: const TextStyle(fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          text.isEmpty ? reviewerAskedText(context) : text,
          maxLines: 3,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: ReworkFlagIcon(done: f.answered),
        onTap: () => Navigator.pop(context, f),
      ),
    );
  }
}


/// The shop is under review, but a reviewer rejected photo(s) the person may replace now: the exact count, "Correct now" and "Send correction".
/// Only the replaced photos go back to review; every other board stays as it is (the server enforces it).
class CorrectionCard extends StatefulWidget {
  const CorrectionCard({super.key, required this.shopId});
  final String shopId;

  @override
  State<CorrectionCard> createState() => _CorrectionCardState();
}

class _CorrectionCardState extends State<CorrectionCard> {
  bool _busy = false;

  Future<void> _send() async {
    if (_busy) return; // a double tap never sends twice
    final c = context.read<AppController>();
    final n = c.reworkFlagsOf(widget.shopId).openCount;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.ui('Send correction?')),
        content: Text(ctx.uf('Only the replaced photo(s) of the {0} rejected item(s) go back to review. Other boards are not sent again.', [n])),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(ctx.ui('Cancel'))),
          FilledButton(key: const Key('correction_confirm'), onPressed: () => Navigator.pop(ctx, true), child: Text(ctx.ui('Send correction'))),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busy = true);
    try {
      final out = await c.submitCorrection(widget.shopId);
      if (!mounted) return;
      final problem = out?.problems.firstOrNull;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(problem ?? context.ui('Correction sent for review.'))));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Counted from the server's correction scope: an uploaded replacement or a saved measurement still counts until it is sent.
    final n = context.watch<AppController>().correctionTargetsOf(widget.shopId).fold<int>(0, (a, t) => a + t.photos.length + (t.isMeasurement ? 1 : 0));
    return Card(
      key: const Key('correction_card'),
      color: const Color(0xFFFFF1F1),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(children: [
              const Icon(Icons.flag, color: AdinnColors.red),
              const SizedBox(width: 8),
              Expanded(child: Text(context.uf('Rework Required — {0} item(s)', [n]), style: const TextStyle(fontWeight: FontWeight.w800, color: AdinnColors.red))),
            ]),
            const SizedBox(height: 6),
            Text(context.ui('Correct only what the reviewer flagged (photo and / or measurement) and submit each board. Other boards stay locked and under review.')),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: OutlinedButton(
                  key: const Key('correction_open'),
                  onPressed: () => openReworkTarget(context, shopId: widget.shopId),
                  child: Text(context.ui('Correct now')),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: FilledButton(
                  key: const Key('correction_send'),
                  onPressed: _busy ? null : _send,
                  child: Text(context.ui('Send correction')),
                ),
              ),
            ]),
          ],
        ),
      ),
    );
  }
}
