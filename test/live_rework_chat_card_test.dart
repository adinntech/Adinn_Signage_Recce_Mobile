import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/rework_alert.dart';

/// The "Photo Rework Requested" card: parsed like any system card, its PHOTO refs are the exact rejected captures (the existing
/// chat tap opens them in the rework sheet), and a flagged capture is counted once.
Map<String, dynamic> _photo(String id) => {
      'id': id, 'category': 'SHOP_FRONT', 'state': 'SUBMITTED', 'mediaKey': 'b1', 'unitKey': 'b1-u1', 'version': 1,
      'review': {'status': 'REWORK_REQUIRED'},
    };

void main() {
  test('rework card deserializes with title, feedback line and exact photo refs; unknown refs are dropped', () {
    final m = ChatMessage.fromJson({
      'id': 'm1',
      'card': {
        'title': 'Photo Rework Requested',
        'tone': 'warn',
        'lines': [
          {'label': 'Reviewer Feedback', 'value': 'Wrong angle'}
        ],
      },
      'refs': [
        {'type': 'VERSION', 'id': '1'},
        {'type': 'PHOTO', 'id': 'p-ss01'},
        {'type': 'REWORK', 'id': 'rw_x'},
      ],
    });
    expect(m.isSystem, isTrue);
    expect(m.card!.title, 'Photo Rework Requested');
    expect(m.refs.where((r) => r.type == ChatRefType.photo).map((r) => r.id), ['p-ss01']);
    expect(m.refs.length, 2);
  });

  test('a flagged capture counts once even when the photo list repeats it', () {
    final d = ShopDetail.fromJson({
      'id': 's1',
      'photos': [_photo('p1'), _photo('p1'), _photo('p2')],
    });
    final a = ReworkAlert.of(d);
    expect(a.photos.map((p) => p.photo.id).toList(), ['p1', 'p2']);
  });
}
