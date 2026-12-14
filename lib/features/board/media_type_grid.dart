import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';
import '../../data/catalog/signage_catalog.dart';
import '../../l10n/l10n.dart';

/// The media type cards: one card per media type (icon, short name, full name, description), two to a row. The ONE media type
/// selector of the app: the legacy board editor and the live recce "Add boards" screen both use it.
///
/// One choice: pass [selected] and [onSelect]. Several choices: also pass [selectedCodes]; a tap then toggles that card (it calls
/// [onSelect] with the card's media type either way, the caller decides whether it was ticked or unticked).
/// [media] is the list to draw (the live flow passes the catalog the admin edits); null draws the built-in list.
class MediaTypeGrid extends StatelessWidget {
  const MediaTypeGrid({super.key, required this.selected, required this.onSelect, required this.enabled, this.media, this.selectedCodes});

  final String? selected;
  final ValueChanged<MediaType> onSelect;
  final bool enabled;
  final List<MediaType>? media;
  final Set<String>? selectedCodes;

  @override
  Widget build(BuildContext context) {
    final list = media ?? SignageCatalog.catalogMedia;
    return GridView.count(
      crossAxisCount: 2,
      padding: EdgeInsets.zero,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
      childAspectRatio: 1.05,
      children: [
        for (final m in [
          ...list,
          // A legacy type stays visible only on a group that already uses it.
          if (media == null && SignageCatalog.isLegacy(selected)) SignageCatalog.media(selected)!,
        ])
          MediaTypeCard(
            media: m,
            selected: selectedCodes != null ? selectedCodes!.contains(m.code) : m.code == selected,
            multi: selectedCodes != null,
            onTap: enabled ? () => onSelect(m) : null,
          ),
      ],
    );
  }
}

/// The board editor's media step (saran_3d look): short name + one-line subtitle, "+ Other" last. [doubleSided] decides the list:
/// a single board offers [SignageCatalog.selectableCodes], a double board the double types
/// ([SignageCatalog.doubleSelectableCodes]). GSB / NLB taps open the Single / Double sheet, which flips the list.
class BoardMediaGrid extends StatelessWidget {
  const BoardMediaGrid({super.key, required this.selected, required this.doubleSided, required this.onSelect, required this.enabled});

  final String? selected;
  final bool doubleSided;
  final ValueChanged<MediaType> onSelect;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    // Read only (submitted, or a rework of photos / measurements only): the media this board really uses and nothing else; no
    // alternative card, no "+ Other". A saved deprecated or unknown code is shown as stored, never replaced by a current one.
    if (!enabled) {
      final saved = selected == null ? null : SignageCatalog.media(selected);
      if (saved == null) {
        return Text(selected ?? context.ui('No media type selected'), key: const Key('media_saved_text'), style: const TextStyle(fontWeight: FontWeight.w700));
      }
      return Align(
        alignment: AlignmentDirectional.centerStart,
        child: FractionallySizedBox(
          widthFactor: 0.5,
          child: AspectRatio(
            aspectRatio: 0.92,
            child: MediaTypeCard(
              media: saved,
              selected: true,
              subtitle: SignageCatalog.isOtherMedia(saved.code) ? context.t.otherMediaHint : SignageCatalog.cardSubtitle(saved),
              title: SignageCatalog.isOtherMedia(saved.code) ? context.t.otherMedia : null,
            ),
          ),
        ),
      );
    }
    final list = SignageCatalog.selectableMediaFor(doubleSided: doubleSided);
    return GridView.count(
      crossAxisCount: 2,
      padding: EdgeInsets.zero,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 10,
      crossAxisSpacing: 10,
      childAspectRatio: 0.92,
      children: [
        for (final m in [
          ...list,
          // A saved type that is not in this list (legacy / other side) stays visible on the group that already uses it.
          if (selected != null &&
              !list.any((x) => x.code == selected) &&
              selected != SignageCatalog.otherMedia &&
              SignageCatalog.media(selected) != null)
            SignageCatalog.media(selected)!,
          SignageCatalog.media(SignageCatalog.otherMedia)!,
        ])
          MediaTypeCard(
            media: m,
            selected: m.code == selected,
            onTap: enabled ? () => onSelect(m) : null,
            subtitle: SignageCatalog.isOtherMedia(m.code) ? context.t.otherMediaHint : SignageCatalog.cardSubtitle(m),
            title: SignageCatalog.isOtherMedia(m.code) ? context.t.otherMedia : null,
          ),
      ],
    );
  }
}

class MediaTypeCard extends StatelessWidget {
  const MediaTypeCard({super.key, required this.media, required this.selected, this.onTap, this.multi = false, this.subtitle, this.title});

  final MediaType media;
  final bool selected;

  /// Compact style: [title] (default short name) and this one-line subtitle instead of the full name + description.
  final String? subtitle;
  final String? title;

  /// Several cards can be ticked: every card shows a checkbox (ticked or empty).
  final bool multi;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? AdinnColors.redLight : Colors.white,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        key: Key('media_${media.code}'),
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: selected ? AdinnColors.red : AdinnColors.line, width: selected ? 2 : 1),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(media.icon, color: media.color),
                  const Spacer(),
                  if (multi)
                    Icon(selected ? Icons.check_box : Icons.check_box_outline_blank, key: Key('check_${media.code}'), color: selected ? AdinnColors.red : AdinnColors.muted, size: 22)
                  else if (selected)
                    const Icon(Icons.check_circle, color: AdinnColors.red, size: 18),
                ],
              ),
              const SizedBox(height: 6),
              Text(title ?? media.shortName, style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
              if (subtitle == null)
                Text(media.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
              const SizedBox(height: 2),
              Expanded(
                child: Text(
                  subtitle ?? media.description,
                  overflow: TextOverflow.fade,
                  style: subtitle == null ? const TextStyle(fontSize: 10.5, color: AdinnColors.muted) : const TextStyle(fontSize: 12, height: 1.3, color: AdinnColors.muted),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
