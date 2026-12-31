import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/shop/add_media_sheet.dart';

void main() {
  test('server suggestedMedia is parsed and mapped by code + side', () {
    final s = [
      for (final j in [
        {'mediaCode': 'GSB', 'side': 'DOUBLE', 'label': 'GSB - Double Side', 'added': false},
        {'mediaCode': 'NLB', 'side': 'DOUBLE', 'label': 'NLB - Double Side', 'added': true},
        {'mediaCode': 'GSB', 'side': 'SINGLE', 'label': 'GSB - Single Side'},
        {'mediaCode': 'FOAM_VINYL', 'side': 'SINGLE', 'label': 'Foam Vinyl - Single Side'},
        {'mediaCode': 'UNKNOWN', 'side': null, 'label': 'X'},
      ])
        SuggestedMedia.fromJson(j),
    ];
    expect(s[1].added, isTrue);
    expect(s[2].added, isFalse);
    expect(mediaOptionKeyFor(s[0].mediaCode, s[0].side), 'GSB_DOUBLE');
    expect(mediaOptionKeyFor(s[1].mediaCode, s[1].side), 'NLB_BOX_FRAME');
    expect(mediaOptionKeyFor(s[2].mediaCode, s[2].side), 'GSB_SINGLE');
    expect(mediaOptionKeyFor(s[3].mediaCode, s[3].side), 'FOAM_VINYL');
    expect(mediaOptionKeyFor(s[4].mediaCode, s[4].side), isNull);
    expect(mediaOptionKeyFor(null, null), isNull);
  });
}
