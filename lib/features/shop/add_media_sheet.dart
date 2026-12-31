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
/// again). Sibling subtypes (GSB / NLB Single and Double Side) never block
/// each other.
({String reason, List<Object> args})? mediaOptionBlock(
  MediaOption o,
  Set<String> existing,
  Iterable<String> selected,
) {
  if (existing.contains(o.key)) return (reason: 'already added', args: const []);
  // GSB and NLB Single / Double Side are independent subtypes: only the
  // exact subtype already in the shop is blocked.
  return null;
}

/// A media type Operations suggested for the shop (live shops; from the server). [optionKey] = the matching Add Media option, or
/// null when this phone has no option for that media code (shown, but cannot be added from the list).
class SuggestedMediaHint {
  const SuggestedMediaHint({required this.label, required this.optionKey, this.serverAdded = false});
  final String label;
  final String? optionKey;
  final bool serverAdded;
}

/// The Add Media option for a server media code + side (SINGLE / DOUBLE); matched by code, never by label. Null = no option.
String? mediaOptionKeyFor(String? mediaCode, String? side) {
  if (mediaCode == null || mediaCode.isEmpty) return null;
  final code = mediaCode.toUpperCase();
  final matches = SignageCatalog.mediaOptions.where((o) => o.mediaCode == code).toList();
  if (matches.isEmpty) return null;
  if (matches.length == 1 || side == null) return matches.first.key;
  final dbl = side.toUpperCase() == 'DOUBLE';
  for (final o in matches) {
    if ((o.doubleSided == true) == dbl) return o.key;
  }
  return matches.first.key;
}

/// "+ Add media type": media selection straight away (no quantity / media
/// count questions). Returns null when cancelled.
Future<AddMediaResult?> showAddMediaSheet(
  BuildContext context, {
  Set<String> existing = const {},
  List<String> preselect = const [],
}) {
  return showModalBottomSheet<AddMediaResult>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
    ),
    builder: (_) => AddMediaSheet(existing: existing, preselect: preselect),
  );
}

/// The ONE add-media implementation (Shop Details and the editor's media
/// tabs): sheet → create the boards once → returns them (empty = cancelled).
/// Existing boards are never touched.
Future<List<Board>> runAddMedia(
  BuildContext context,
  AppController c,
  String shopId, {
  List<String> preselect = const [],
}) async {
  final shop = c.shop(shopId);
  if (shop == null || !c.canEdit(shop)) return const [];
  final existing = existingMediaKeys(shop);
  final result = await showAddMediaSheet(
    context,
    existing: existing,
    // Suggested media already in the shop are never preselected (the sheet blocks them anyway).
    preselect: [for (final k in preselect) if (!existing.contains(k)) k],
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
  const AddMediaSheet({super.key, this.existing = const {}, this.preselect = const []});

  final Set<String> existing;

  /// Option keys selected when the sheet opens (suggested media); the person can still change the selection.
  final List<String> preselect;

  @override
  State<AddMediaSheet> createState() => _AddMediaSheetState();
}

class _AddMediaSheetState extends State<AddMediaSheet> {
  late final List<String> _selected = [
    for (final k in widget.preselect)
      if (!widget.existing.contains(k) && SignageCatalog.mediaOptions.any((o) => o.key == k)) k,
  ]; // option keys, in tap order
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
