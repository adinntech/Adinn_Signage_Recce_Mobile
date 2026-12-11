import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/features/live_recce/data/native_recording_matcher.dart';

NativeCandidate _c(String n, DateTime t) => NativeCandidate(uri: 'u-$n', name: n, modifiedAt: t, size: 5000);

void main() {
  final start = DateTime(2026, 12, 11, 10, 0);
  final end = DateTime(2026, 12, 11, 10, 2);

  test('a file made inside the call window with a matching length is a confident match', () {
    final m = pickNativeMatch([_c('Call_x.m4a', DateTime(2026, 12, 11, 10, 2, 5))], sessionStart: start, sessionEnd: end, durationSeconds: 120, fileSeconds: {'u-Call_x.m4a': 118});
    expect(m, isNotNull);
    expect(m!.$2, containsAll([MatchSignal.sessionWindow, MatchSignal.createdInCallRange, MatchSignal.durationMatch]));
  });

  test('personal / unrelated audio is never matched: old file, wrong length, no number', () {
    final old = _c('song.m4a', DateTime(2026, 12, 10, 18, 0));
    final late = _c('later.m4a', DateTime(2026, 12, 11, 12, 0));
    expect(pickNativeMatch([old, late], sessionStart: start, sessionEnd: end, durationSeconds: 120, fileSeconds: {'u-song.m4a': 120, 'u-later.m4a': 120}), isNull);
    final inside = _c('memo.m4a', DateTime(2026, 12, 11, 10, 1));
    expect(pickNativeMatch([inside], sessionStart: start, sessionEnd: end, durationSeconds: 120, fileSeconds: {'u-memo.m4a': 15}), isNull); // window only: 2 signals
    expect(pickNativeMatch([inside], sessionStart: start, sessionEnd: end), isNull); // length unknown
  });

  test('the shop number in the file name counts; two equally good files are ambiguous (no upload)', () {
    final a = _c('Call_9876543210_1.m4a', DateTime(2026, 12, 11, 10, 2));
    expect(pickNativeMatch([a], sessionStart: start, sessionEnd: end, phoneDigits: '9876543210'), isNotNull);
    final b = _c('Call_9876543210_2.m4a', DateTime(2026, 12, 11, 10, 2, 30));
    expect(pickNativeMatch([a, b], sessionStart: start, sessionEnd: end, phoneDigits: '9876543210'), isNull);
  });
}
