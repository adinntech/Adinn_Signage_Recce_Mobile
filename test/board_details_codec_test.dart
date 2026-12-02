import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/features/live_recce/bridge/board_details_codec.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';

/// The phone-only detail of a board as the server stores it: what is saved, that it meets the server's limits, that it comes back
/// unchanged, and that a stale, damaged or unknown blob never breaks a board. Pure functions, no network.

SitePhoto _photo(String id, {List<Annotation>? ann}) => SitePhoto(
      id: id,
      path: 'https://files.example/$id.jpg',
      label: 'Front view',
      capturedAt: DateTime(2026, 12, 1),
      width: 4000,
      height: 3000,
      annotations: ann,
    );

Annotation _rect(String id, String unitId, {double x = 2000, double y = 1500}) =>
    Annotation(id: id, type: AnnotationType.rectangle, x: x, y: y, w: 800, h: 400, itemId: unitId);

/// A board as the screens build it from the server's own fields (3 units after a removal: ids u1, u3, u4).
Board _filled() {
  final b = Board(id: 'b1', name: 'GSB-01', mediaCode: 'GSB', installationCode: 'wall_mount', width: 6, height: 4, quantity: 3);
  b.units = [SignageUnit(id: 'b1_u1'), SignageUnit(id: 'b1_u3'), SignageUnit(id: 'b1_u4')];
  b.unitSeq = 4;
  b.sizeMode = SizeMode.different;
  b.units[0].width = 6;
  b.units[0].height = 4;
  b.units[1]
    ..width = 5
    ..height = 3
    ..placement = 'Left wall'
    ..notes = 'Check the pole'
    ..installationDetails = 'Mount 9 ft'
    ..siteAnswers = {'fascia_material': 'ACP', 'count': 3, 'lit': true}
    ..checklist = {'q1': ChecklistResponse(questionId: 'q1', value: 'yes', remarks: 'ok')}
    ..electrical = ElectricalSurvey(pointLocation: 'by the door', remarks: 'two sockets')
    ..measurements = MeasurementDetails(texts: {'pole_position': 'left'}, valuesMm: {'gap': 1200.5});
  b.units[0].siteAnswers = {'ignored': 'unit 1 answers stay in the board answers'};
  b.units[2].installationCode = 'pole_mount';
  b.photos = [
    _photo('a', ann: [_rect('r1', 'b1_u1'), _rect('r2', 'b1_u3', x: 3000, y: 2000)])
      ..unitIds = ['b1_u1', 'b1_u3']
      ..gsbView = 'left',
    _photo('b'), // nothing drawn: not part of the blob
  ];
  b.gsbLedSide = 'rear';
  b.gsbOverrides = [];
  b.answersArchive = {'old_key': 'old value'};
  b.legacyMediaCode = 'GSB_OLD';
  return b;
}

/// What a fresh read of the same server board builds (units regenerated, nothing phone-only).
Board _fresh({int quantity = 3, double width = 6, double height = 4, String unit = 'ft'}) {
  final b = Board(
    id: 'b1',
    name: 'GSB-01',
    mediaCode: 'GSB',
    installationCode: 'wall_mount',
    width: width,
    height: height,
    quantity: quantity,
    unit: MeasureUnit.values.firstWhere((u) => u.name == unit),
    photos: [_photo('a'), _photo('b')],
  );
  for (final u in b.units) {
    u.placement = 'Above the door';
  }
  return b;
}

Map<String, dynamic> _roundTrip(Map<String, dynamic> details) => jsonDecode(jsonEncode(details)) as Map<String, dynamic>;

void main() {
  group('encode', () {
    test('what is saved: base, units (unit 1 without answers), photos with marks, extras; no voice, no previews', () {
      final d = encodeBoardDetails(_filled());
      expect(d['v'], boardDetailsVersion);
      final data = d['data'] as Map<String, dynamic>;
      expect(data['base'], {'quantity': 3, 'width': 6, 'height': 4, 'unit': 'ft', 'mediaCode': 'GSB', 'installationType': 'wall_mount'});
      expect(data['sizeMode'], 'different');
      expect(data['unitSeq'], 4);
      final units = data['units'] as List;
      expect([for (final u in units) (u as Map)['id']], ['b1_u1', 'b1_u3', 'b1_u4']);
      expect((units[0] as Map).containsKey('siteAnswers'), isFalse);
      expect((units[1] as Map)['siteAnswers'], {'fascia_material': 'ACP', 'count': 3, 'lit': true});
      final photos = data['photos'] as List;
      expect(photos.length, 1, reason: 'a photo with nothing drawn is not part of the blob');
      final p = photos.single as Map;
      expect(p['id'], 'a');
      expect((p['w'], p['h']), (4000, 3000));
      expect(p['gv'], 'left');
      expect(p['u'], ['b1_u1', 'b1_u3']);
      expect((p['ann'] as List).length, 2);
      expect(data['extras'], {'gsbLedSide': 'rear', 'answersArchive': {'old_key': 'old value'}, 'legacyMediaCode': 'GSB_OLD'});
      expect(jsonEncode(d).contains('voice'), isFalse);
      expect(jsonEncode(d).contains('previews'), isFalse);
    });

    test('the encoded blob meets every server limit and survives JSON', () {
      final d = encodeBoardDetails(_filled());
      expect(boardDetailsProblem(d), isNull);
      expect(_roundTrip(d), d);
    });

    test('object keys the server refuses are carried safely and come back as they were', () {
      final b = _filled();
      final long = 'k' * 120;
      b.units[1].siteAnswers = {'a.b': 'dot', r'$set': 'dollar', long: 'long key', 'fine_key': 'plain', '_kv_': 'marker'};
      final d = _roundTrip(encodeBoardDetails(b));
      expect(boardDetailsProblem(d), isNull);
      final back = _fresh();
      applyBoardDetails(back, d);
      expect(back.units[1].siteAnswers, {'a.b': 'dot', r'$set': 'dollar', long: 'long key', 'fine_key': 'plain', '_kv_': 'marker'});
    });

    test('a text over 500 characters is split and joined again, nothing is cut', () {
      final b = _filled();
      final text = List.generate(1300, (i) => String.fromCharCode(97 + i % 26)).join();
      b.units[1].notes = text;
      final d = _roundTrip(encodeBoardDetails(b));
      expect(boardDetailsProblem(d), isNull);
      final back = _fresh();
      applyBoardDetails(back, d);
      expect(back.units[1].notes, text);
    });

    test('a freehand line is thinned to 150 points, first and last kept', () {
      final flat = [for (var i = 0; i < 2000; i++) i.toDouble()]; // 1000 points
      final thin = thinPoints(flat);
      expect(thin.length, maxFreehandPoints * 2);
      expect((thin.first, thin[1]), (0.0, 1.0));
      expect((thin[thin.length - 2], thin.last), (1998.0, 1999.0));
      final b = _filled();
      b.photos.first.annotations = [Annotation(id: 'f', type: AnnotationType.freehand, points: flat)];
      final d = encodeBoardDetails(b);
      expect(boardDetailsProblem(d), isNull);
      final back = _fresh();
      applyBoardDetails(back, _roundTrip(d));
      expect(back.photos.first.annotations.single.points.length, maxFreehandPoints * 2);
      // a short line is untouched
      expect(thinPoints([1, 2, 3, 4]), [1, 2, 3, 4]);
    });

    test('too much detail is reported, never cut: over 64 KB, a list over 300, nesting over 8 levels, a bad key', () {
      final big = _filled();
      big.photos.first.annotations = [for (var i = 0; i < 300; i++) Annotation(id: 'a$i', type: AnnotationType.text, label: 'L' * 200)];
      expect(boardDetailsProblem(encodeBoardDetails(big)), contains('KB'));

      final many = _filled();
      many.photos.first.annotations = [for (var i = 0; i < 301; i++) Annotation(id: 'a$i', type: AnnotationType.arrow)];
      expect(boardDetailsProblem(encodeBoardDetails(many)), contains('300'));

      expect(boardDetailsProblem({'v': 1, 'data': {'a': [[[[[[[[1]]]]]]]]}}), contains('deeper'));
      expect(boardDetailsProblem({'v': 1, 'data': {'a.b': 1}}), isNotNull);
      expect(boardDetailsProblem({'v': 1, 'data': {'a': 'x' * 501}}), contains('500'));
    });

    test('the signature ignores key order and 4 versus 4.0', () {
      expect(detailsSignature({'a': 4.0, 'b': [1.0, 2]}), detailsSignature({'b': [1, 2.0], 'a': 4}));
      expect(detailsSignature({'a': 4}) == detailsSignature({'a': 5}), isFalse);
    });
  });

  group('apply', () {
    test('everything comes back: unit ids and order, unit data, sizes, marks in real pixels, extras', () {
      final d = _roundTrip(encodeBoardDetails(_filled()));
      final b = _fresh();
      expect([for (final u in b.units) u.id], ['b1_u1', 'b1_u2', 'b1_u3'], reason: 'a plain read regenerates the ids');
      applyBoardDetails(b, d);
      expect([for (final u in b.units) u.id], ['b1_u1', 'b1_u3', 'b1_u4']);
      expect(b.unitSeq, 4);
      expect(b.sizeMode, SizeMode.different);
      expect((b.units[1].width, b.units[1].height), (5, 3));
      final u = b.units[1];
      expect(u.placement, 'Left wall');
      expect(u.notes, 'Check the pole');
      expect(u.installationDetails, 'Mount 9 ft');
      expect(u.siteAnswers, {'fascia_material': 'ACP', 'count': 3, 'lit': true});
      expect(u.checklist['q1']!.value, 'yes');
      expect(u.electrical.pointLocation, 'by the door');
      expect(u.measurements.texts['pole_position'], 'left');
      expect(u.measurements.valuesMm['gap'], 1200.5);
      expect(b.units[2].installationCode, 'pole_mount');
      // unit 1: the server's placement and answers win
      expect(b.units[0].placement, 'Above the door');
      expect(b.units[0].siteAnswers, isEmpty);
      final p = b.photos.firstWhere((x) => x.id == 'a');
      expect(p.annotations.map((a) => (a.id, a.itemId, a.x, a.y, a.w, a.h)).toList(), [
        ('r1', 'b1_u1', 2000.0, 1500.0, 800.0, 400.0),
        ('r2', 'b1_u3', 3000.0, 2000.0, 800.0, 400.0),
      ]);
      expect(p.unitIds, ['b1_u1', 'b1_u3']);
      expect(p.gsbView, 'left');
      expect(b.photos.firstWhere((x) => x.id == 'b').annotations, isEmpty);
      expect(b.gsbLedSide, 'rear');
      expect(b.answersArchive, {'old_key': 'old value'});
      expect(b.legacyMediaCode, 'GSB_OLD');
      // the next unit ever added does not reuse an id
      b.quantity = 4;
      b.syncUnits();
      expect(b.units.last.id, 'b1_u5');
    });

    test('a photo the server gave no size is shown at the size it was marked at', () {
      final d = _roundTrip(encodeBoardDetails(_filled()));
      final b = _fresh();
      for (final p in b.photos) {
        p.width = 1200;
        p.height = 900;
      }
      applyBoardDetails(b, d);
      final p = b.photos.firstWhere((x) => x.id == 'a');
      expect((p.width, p.height), (4000, 3000));
    });

    test('stale: when the server size changed, per-unit sizes and "different sizes" are dropped, the answers stay', () {
      final d = _roundTrip(encodeBoardDetails(_filled()));
      for (final b in [_fresh(width: 8), _fresh(height: 5), _fresh(unit: 'm')]) {
        applyBoardDetails(b, d);
        expect(b.sizeMode, SizeMode.same);
        expect(b.units.every((u) => u.width == null && u.height == null), isTrue);
        expect(b.units[1].siteAnswers['fascia_material'], 'ACP');
        expect(b.units[1].placement, 'Left wall');
      }
    });

    test('stale: more units on the server than saved keep the saved ones and add new ones with new ids', () {
      final d = _roundTrip(encodeBoardDetails(_filled()));
      final b = _fresh(quantity: 4);
      applyBoardDetails(b, d);
      expect([for (final u in b.units) u.id], ['b1_u1', 'b1_u3', 'b1_u4', 'b1_u5']);
      expect(b.units[3].placement, 'Above the door');
      expect(b.units.where((u) => u.siteAnswers.isNotEmpty).length, 1);
      expect(b.sizeMode, SizeMode.same, reason: 'quantity changed: sizes are stale');
    });

    test('stale: fewer units on the server drop the saved extras', () {
      final d = _roundTrip(encodeBoardDetails(_filled()));
      final b = _fresh(quantity: 2);
      applyBoardDetails(b, d);
      expect([for (final u in b.units) u.id], ['b1_u1', 'b1_u3']);
    });

    test('stale: another media type on the server drops the unit installation overrides only', () {
      final d = _roundTrip(encodeBoardDetails(_filled()));
      final b = Board(id: 'b1', name: 'ACP', mediaCode: 'ACP', installationCode: 'wall_mount', width: 6, height: 4, quantity: 3);
      applyBoardDetails(b, d);
      expect(b.units[2].installationCode, isNull);
      expect(b.units[1].siteAnswers['fascia_material'], 'ACP');
    });

    test('marks of a photo the server no longer has are ignored', () {
      final d = _roundTrip(encodeBoardDetails(_filled()));
      final b = _fresh();
      b.photos = [_photo('zzz')];
      applyBoardDetails(b, d);
      expect(b.photos.single.annotations, isEmpty);
    });

    test('old server (null), damaged and unknown blobs change nothing and never throw', () {
      final cases = <Object?>[
        null,
        'text',
        42,
        <String, dynamic>{},
        {'v': 'one', 'data': {}},
        {'v': 1, 'data': 'garbage'},
        {'v': 1, 'data': {'units': 'x', 'photos': 7, 'extras': [], 'base': 'b', 'unitSeq': 'n'}},
        {'v': 1, 'data': {'units': [1, null, 'x', {'id': 5}, {'id': ''}], 'photos': [null, 3, {'id': 'a', 'ann': 'no', 'mk': 4, 'u': 'no', 'w': 'big'}]}},
        {'v': 99, 'data': {'brandNew': {'x': 1}, '_kv_': 5, '_str_': 'x'}},
        {'v': 1, 'data': {'units': [{'id': 'b1_u1', 'width': 'wide', 'checklist': 'no', 'measurements': 'no', 'electrical': 5, 'siteAnswers': 3}]}},
      ];
      for (final c in cases) {
        final b = _fresh();
        expect(() => applyBoardDetails(b, c), returnsNormally, reason: '$c');
        expect(b.units.length, 3, reason: '$c');
        expect(b.photos.length, 2, reason: '$c');
        expect(b.quantity, 3, reason: '$c');
        expect(b.photos.every((p) => p.annotations.isEmpty), isTrue, reason: '$c');
      }
    });
  });

  group('BoardItem', () {
    test('details are read only as {v: int, data: map}; toJson carries them only when set', () {
      final plain = BoardItem.fromJson({'key': 'b1'});
      expect(plain.details, isNull);
      expect(plain.toJson().containsKey('details'), isFalse);

      final item = BoardItem.fromJson({
        'key': 'b1',
        'details': {'v': 1, 'data': {'a': 1}, 'updatedAt': '2026-12-02T10:00:00.000Z'},
      });
      expect(item.details, {'v': 1, 'data': {'a': 1}});
      expect(item.detailsUpdatedAt, isNotNull);
      expect(item.toJson()['details'], {'v': 1, 'data': {'a': 1}});
      expect(item.copy().details, {'v': 1, 'data': {'a': 1}});
      expect(item.copy().detailsUpdatedAt, item.detailsUpdatedAt);

      for (final bad in [null, 'x', {'v': 'a', 'data': {}}, {'v': 1, 'data': 5}, {'data': {}}]) {
        expect(BoardItem.fromJson({'key': 'b1', 'details': bad}).details, isNull, reason: '$bad');
      }
    });

    test('to the server, an unchanged detail is left out (absent = keep what is stored); a changed one is sent', () {
      final item = BoardItem.fromJson({
        'key': 'b1',
        'details': {'v': 1, 'data': {'a': 1}},
      });
      expect(item.toJson(forServer: true).containsKey('details'), isFalse);
      item.detailsDirty = true;
      expect(item.toJson(forServer: true)['details'], {'v': 1, 'data': {'a': 1}});
    });
  });
}
