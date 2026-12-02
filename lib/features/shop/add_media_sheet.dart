import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../../data/catalog/signage_catalog.dart';
import '../../data/models/models.dart';
import '../../l10n/l10n.dart';
import '../notes/other_spec_dialog.dart';
import '../../state/app_controller.dart';

/// Confirmed result of the Add Media Type sheet.
class AddMediaResult {
  const AddMediaResult(this.plans, {this.other});

  /// A confirmed custom ("+ Other") media description: creates ONE custom
  /// media group.
  final CustomSpec? other;

  /// One group (one physical board) per selected media subtype.
  final List<MediaGroupPlan> plans;

  int get totalBoards => plans.fold(0, (s, p) => s + p.quantity);
}

/// Option keys of the media subtypes that [shop] already has (they are not
/// offered again). NLB boards of ANY subtype (also one without a recorded
/// subtype) count, so the NLB options are never offered a second time.
Set<String> existingMediaKeys(Shop shop) => {
  for (final b in shop.boards)
    for (final o in SignageCatalog.mediaOptions)
      if (o.mediaCode == b.mediaCode &&
          (o.mediaCode != SignageCatalog.gsb ||
              o.doubleSided == (b.doubleSided == true)) &&
          (o.mediaCode != SignageCatalog.nlb || o.key == SignageCatalog.nlbKeyOf(b)))
        o.key,
};

/// Why [o] cannot be picked right now, or null when it can: that very option
/// is already in the shop (its quantity is edited on the board, not added
/// again), or its NLB Single / Double Side partner is selected in the
/// open sheet. Boards already in the shop never block the partner option: NLB
/// Single Side with quantity 2 still leaves NLB Double Side available.
({String reason, List<Object> args})? mediaOptionBlock(
  MediaOption o,
  Set<String> existing,
  Iterable<String> selected,
) {
  if (existing.contains(o.key)) return (reason: 'already added', args: const []);
  // GSB Single / Double are independent subtypes; only NLB is one-subtype.
  if (o.mediaCode != SignageCatalog.nlb) return null;
  for (final other in SignageCatalog.mediaOptions) {
    if (other.key == o.key || other.mediaCode != o.mediaCode) continue;
    if (selected.contains(other.key)) {
      return (reason: '{0} is selected', args: [other.label]);
    }
  }
  return null;
}

/// "+ Add media type": media selection straight away (no quantity / media
/// count questions). Returns null when cancelled.
Future<AddMediaResult?> showAddMediaSheet(
  BuildContext context, {
  Set<String> existing = const {},
}) {
  return showModalBottomSheet<AddMediaResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => AddMediaSheet(existing: existing),
  );
}

/// The ONE add-media implementation (Shop Details and the editor's media
/// tabs): sheet → create the boards once → returns them (empty = cancelled).
/// Existing boards are never touched.
Future<List<Board>> runAddMedia(
  BuildContext context,
  AppController c,
  String shopId,
) async {
  final shop = c.shop(shopId);
  if (shop == null || !c.canEdit(shop)) return const [];
  final result = await showAddMediaSheet(
    context,
    existing: existingMediaKeys(shop),
  );
  if (result == null) return const [];
  try {
    final other = result.other;
    // Validate the custom description first: nothing is created when it is
    // invalid (the selected media types are then not created either).
    if (other != null && !other.isValid) {
      throw ArgumentError('Enter a description or record a voice note.');
    }
    final created = result.plans.isEmpty
        ? <Board>[]
        : c.addMediaGroups(shopId, result.plans);
    if (other != null) created.add(c.addOtherMedia(shopId, other));
    return created;
  } on Object catch (e) {
    if (context.mounted) {
      showSnack(
        context,
        context.ui(e is ArgumentError ? '${e.message}' : '$e'),
        error: true,
      );
    }
    return const [];
  }
}

class AddMediaSheet extends StatefulWidget {
  const AddMediaSheet({super.key, this.existing = const {}});

  final Set<String> existing;

  @override
  State<AddMediaSheet> createState() => _AddMediaSheetState();
}

class _AddMediaSheetState extends State<AddMediaSheet> {
  final List<String> _selected = []; // option keys, in tap order
  bool _done = false; // a double tap never creates twice
  bool _otherOpen = false; // the "+ Other" dialog is open

  void _finish(AddMediaResult r) {
    if (_done) return;
    _done = true;
    Navigator.of(context).pop(r);
  }

  /// The selected media types, in tap order (one group each).
  List<MediaGroupPlan> _plans() => [
    for (final k in _selected)
      MediaGroupPlan(
        SignageCatalog.mediaOptions.firstWhere((o) => o.key == k),
        1,
      ),
  ];

  /// "+ Other": a custom media described by text or voice. Whatever is
  /// selected in the sheet is created together with it.
  Future<void> _addOther() async {
    if (_done || _otherOpen) return;
    _otherOpen = true;
    final spec = await showOtherSpecDialog(
      context,
      title: context.t.otherMediaTitle,
      hint: context.t.otherMediaHint,
    );
    _otherOpen = false;
    if (spec != null && mounted) _finish(AddMediaResult(_plans(), other: spec));
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(
        left: 20,
        right: 20,
        bottom: 16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(context.ui('Select the media type'),
                    key: Key('sheet_title'),
                    style: TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
                  ),
                  const SizedBox(height: 6),
                  Text(context.ui('Choose one or more. Each becomes a board; add more '
                    'boards of the same type later with Number of Boards.'),
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.35,
                      color: AdinnColors.muted,
                    ),
                  ),
                  const SizedBox(height: 14),
                  for (final o in SignageCatalog.mediaOptions)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: _OptionRow(
                        key: Key('opt_${o.key}'),
                        option: o,
                        selected: _selected.contains(o.key),
                        block: mediaOptionBlock(o, widget.existing, _selected),
                        onTap: () => setState(() {
                          if (!_selected.remove(o.key)) _selected.add(o.key);
                        }),
                      ),
                    ),
                  // "+ Other": a custom media described by text or voice.
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      child: InkWell(
                        key: const Key('opt_OTHER'),
                        borderRadius: BorderRadius.circular(12),
                        onTap: _addOther,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 12,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: AdinnColors.line),
                          ),
                          child: Row(
                            children: [
                              const Icon(Icons.add_circle_outline),
                              const SizedBox(width: 12),
                              Text(
                                context.t.otherMedia,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              TextButton(
                key: const Key('sheet_cancel'),
                onPressed: () => Navigator.of(context).pop(),
                child: Text(context.ui('Cancel')),
              ),
              const Spacer(),
              FilledButton(
                key: const Key('sheet_next'),
                onPressed: _selected.isEmpty
                    ? null
                    : () => _finish(AddMediaResult(_plans())),
                child: Text(context.ui('Continue')),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _OptionRow extends StatelessWidget {
  const _OptionRow({
    super.key,
    required this.option,
    required this.selected,
    required this.block,
    required this.onTap,
  });

  final MediaOption option;
  final bool selected;

  /// Why the option cannot be picked (already in this shop, or the other NLB
  /// subtype is taken / selected); null = selectable.
  final ({String reason, List<Object> args})? block;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final m = SignageCatalog.media(option.mediaCode);
    final blocked = block != null;
    return Opacity(
      opacity: blocked ? 0.5 : 1,
      child: Material(
        color: selected ? AdinnColors.redLight : Colors.white,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: blocked ? null : onTap,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? AdinnColors.red : AdinnColors.line,
              ),
            ),
            child: Row(
              children: [
                Icon(m?.icon ?? Icons.crop_square, color: m?.color),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    blocked
                        ? '${context.mediaLabel(option.label)} · ${context.uf(block!.reason, [for (final a in block!.args) context.mediaLabel('$a')])}'
                        : context.mediaLabel(option.label),
                    style: const TextStyle(fontWeight: FontWeight.w700),
                  ),
                ),
                Icon(
                  selected
                      ? Icons.check_box
                      : Icons.check_box_outline_blank,
                  color: selected ? AdinnColors.red : AdinnColors.muted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
