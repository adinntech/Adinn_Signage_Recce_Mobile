import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/state/app_controller.dart';

/// Qualifying site evidence for EVERY active physical board of [b]: at
/// least two distinct original photos (different files) linked to all boards,
/// and a genuine Signage rectangle for each board on a photo of its OWN (a
/// group of several boards needs a different photo per board).
List<SitePhoto> validEvidence(Board b, {String tag = 'ev'}) {
  final ids = [for (final u in b.activeUnits) u.id];
  final count = ids.length < 2 ? 2 : ids.length;
  const labels = ['Front view', 'Left angle'];
  return [
    for (var i = 0; i < count; i++)
      SitePhoto(
        id: '${tag}_${i + 1}_${b.id}',
        path: 'demo://${i + 1}',
        label: i < labels.length ? labels[i] : 'Angle ${i + 1}',
        capturedAt: DateTime(2026, 11, 24),
        width: 100,
        height: 80,
        unitIds: ids,
        annotations: [
          if (i < ids.length)
            Annotation(
              id: '${tag}_m_${b.id}_${ids[i]}',
              type: AnnotationType.rectangle,
              itemId: ids[i],
              x: 50,
              y: 40,
              w: 40,
              h: 20,
            ),
        ],
      ),
  ];
}

/// Extends the EXISTING photos of [b] so every active board (for example a
/// board added later with increaseQuantity) is linked to the photos and has
/// its own signage marking on a photo no other board is marked on; a photo is
/// added when there are not enough. Requires two distinct photos to exist
/// already.
void ensureEvidenceForAllUnits(Board b) {
  assert(b.photos.length >= 2, 'needs two distinct photos');
  bool marked(SitePhoto p) => p.annotations.any(
    (a) => a.type == AnnotationType.rectangle && a.itemId != null,
  );
  for (final u in b.activeUnits) {
    for (final p in b.photos.take(2)) {
      if (!p.unitIds.contains(u.id)) {
        p.unitIds = [...p.unitIds, u.id];
      }
    }
    if (b.photos.any((p) => p.annotations.any((a) => a.itemId == u.id))) {
      continue;
    }
    var target = b.photos.where((p) => !marked(p)).firstOrNull;
    if (target == null) {
      target = SitePhoto(
        id: 'ens_photo_${b.id}_${u.id}',
        path: 'demo://${b.photos.length + 1}',
        label: 'Angle ${b.photos.length + 1}',
        capturedAt: DateTime(2026, 11, 24),
        width: 100,
        height: 80,
        unitIds: [for (final x in b.activeUnits) x.id],
      );
      b.photos.add(target);
    }
    target.annotations.add(
      Annotation(
        id: 'ens_${u.id}',
        type: AnnotationType.rectangle,
        itemId: u.id,
        x: 50,
        y: 40,
        w: 40,
        h: 20,
      ),
    );
  }
}

/// Adds [validEvidence] through the controller.
void addValidEvidence(AppController c, String shopId, Board b) {
  for (final p in validEvidence(b)) {
    c.addPhoto(shopId, b.id, p);
  }
}
