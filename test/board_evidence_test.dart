import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/submit_validator.dart';

/// Board-by-board evidence on the live submit check: every physical board needs a photo of its own and a signage marking on it
/// (the same rule the server enforces), whatever its size or installation.
BoardItem _line(int qty, {List<(double, double, String)>? sizes}) => BoardItem(
      key: 'm1',
      name: 'NLB Single Side',
      mediaType: 'NLB',
      seq: 1,
      quantity: qty,
      units: [
        for (var i = 0; i < qty; i++)
          BoardUnitItem(
            key: 'm1-u${i + 1}',
            unitNo: i + 1,
            width: sizes?[i].$1 ?? 6,
            height: sizes?[i].$2 ?? 4,
            installationType: sizes?[i].$3 ?? 'wall_mount',
          ),
      ],
    );

ShopPhoto _photo(String id, {String? unit, String media = 'm1', String category = 'SHOP_FRONT', List<Map<String, dynamic>> marks = const [], String? edited, DateTime? removed}) => ShopPhoto.fromJson({
      'id': id,
      'category': category,
      'mediaKey': media,
      if (unit != null) 'unitKey': unit,
      'annotations': marks,
      if (edited != null) 'editedUrl': edited,
      if (removed != null) 'removedAt': removed.toIso8601String(),
    });

Map<String, dynamic> _rect(String? unit, {num w = 40, num h = 20}) => {'type': 'rectangle', 'x': 1, 'y': 2, 'w': w, 'h': h, if (unit != null) 'itemId': unit};

List<String> _problems(List<BoardItem> boards, List<ShopPhoto> photos) => boardEvidenceProblems(boards, photos);

void main() {
  test('quantity N needs N separate photos with N markings; the first N-1 are never enough', () {
    for (final n in [1, 2, 3, 4]) {
      final b = _line(n);
      final all = [for (var i = 1; i <= n; i++) _photo('p$i', unit: 'm1-u$i', marks: [_rect('m1-u$i')])];
      expect(_problems([b], all), isEmpty, reason: 'qty $n complete');
      expect(_problems([b], all.take(n - 1).toList()), hasLength(1), reason: 'qty $n: one board has nothing');
      expect(_problems([b], const []), hasLength(n));
    }
  });

  test('the total is never what is checked: three photos on Board 01, none on Board 02', () {
    final p = [_photo('a', unit: 'm1-u1', marks: [_rect('m1-u1')]), _photo('b', unit: 'm1-u1'), _photo('c', unit: 'm1-u1')];
    expect(_problems([_line(2)], p), ['Capture at least one site photo for NLB Single Side 02']);
  });

  test('a photo without its marking says so; another board marking, arrows, text and zero-size rectangles never count', () {
    final b = _line(2);
    final one = _photo('a', unit: 'm1-u1', marks: [_rect('m1-u1')]);
    for (final marks in [
      <Map<String, dynamic>>[],
      [_rect('m1-u1')], // Board 01's marking on Board 02's photo
      [{'type': 'arrow', 'x': 1, 'y': 1, 'itemId': 'm1-u2'}],
      [{'type': 'text', 'text': 'x', 'itemId': 'm1-u2'}],
      [_rect('m1-u2', w: 0, h: 0)],
      [_rect(null)], // unlinked: only a single-board line accepts it
    ]) {
      expect(_problems([b], [one, _photo('b', unit: 'm1-u2', marks: marks)]), ['Complete the signage marking for NLB Single Side 02'], reason: '$marks');
    }
    expect(_problems([b], [one, _photo('b', unit: 'm1-u2', marks: [_rect('m1-u2')])]), isEmpty);
  });

  test('one capture cannot serve two boards: it belongs to the one board it is tagged with', () {
    final shared = _photo('s', unit: 'm1-u1', marks: [_rect('m1-u1'), _rect('m1-u2')]);
    expect(_problems([_line(2)], [shared]), ['Capture at least one site photo for NLB Single Side 02']);
  });

  test('photo with no unit = first board; with no line = nobody; removed and 2D / 3D pictures do not count', () {
    expect(_problems([_line(2)], [_photo('a', marks: [_rect('m1-u1')])]), hasLength(1));
    expect(_problems([_line(1)], [_photo('a', unit: 'm1-u1', media: '', marks: [_rect('m1-u1')])]), hasLength(1));
    expect(_problems([_line(1)], [_photo('a', unit: 'm1-u1', marks: [_rect('m1-u1')], removed: DateTime(2026))]), hasLength(1));
    expect(_problems([_line(1)], [_photo('a', unit: 'm1-u1', category: 'DRAWING_2D', marks: [_rect('m1-u1')])]), hasLength(1));
  });

  test('a single-board line accepts its unlinked rectangle; a marked copy without vector marks (perspective) counts', () {
    expect(_problems([_line(1)], [_photo('a', marks: [_rect(null)])]), isEmpty);
    expect(_problems([_line(1)], [_photo('a', edited: 'https://x/y.jpg')]), isEmpty);
    expect(_problems([_line(1)], [_photo('a', marks: [{'type': 'arrow', 'x': 1}], edited: 'https://x/y.jpg')]), hasLength(1));
  });

  test('every size / installation combination asks the same: its own photo and marking per board', () {
    final combos = <List<(double, double, String)>>[
      [(6, 4, 'wall_mount'), (6, 4, 'wall_mount')],
      [(6, 4, 'wall_mount'), (6, 4, 'shop_fascia')],
      [(6, 4, 'wall_mount'), (3, 2, 'wall_mount')],
      [(6, 4, 'wall_mount'), (3, 2, 'shop_fascia')],
    ];
    for (final c in combos) {
      final b = _line(2, sizes: c);
      expect(_problems([b], [_photo('a', unit: 'm1-u1', marks: [_rect('m1-u1')])]), ['Capture at least one site photo for NLB Single Side 02'], reason: '$c');
      expect(_problems([b], [_photo('a', unit: 'm1-u1', marks: [_rect('m1-u1')]), _photo('b', unit: 'm1-u2', marks: [_rect('m1-u2')])]), isEmpty, reason: '$c');
    }
  });

  test('lines from an older phone (no units) are not checked here; quantity decrease recalculates; another media group never helps', () {
    expect(_problems([BoardItem(key: 'm1', quantity: 2)], const []), isEmpty);
    final photos = [_photo('a', unit: 'm1-u1', marks: [_rect('m1-u1')]), _photo('b', unit: 'm1-u2', marks: [_rect('m1-u2')])];
    final three = _line(3);
    expect(_problems([three], photos), ['Capture at least one site photo for NLB Single Side 03']);
    three.units.removeLast();
    expect(_problems([three], photos), isEmpty);
    final other = BoardItem(key: 'm2', name: 'GSB', quantity: 1, units: [BoardUnitItem(key: 'm2-u1')]);
    expect(_problems([other], photos), ['Capture at least one site photo for GSB']);
  });

  test('validateForSubmit carries the board lines', () {
    final lines = validateForSubmit(photos: [_photo('a', unit: 'm1-u1', marks: [_rect('m1-u1')])], boards: [_line(2)], installation: Installation());
    expect(lines.where((l) => l.contains('NLB Single Side 02')), ['Capture at least one site photo for NLB Single Side 02']);
  });
}
