import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/services/location_service.dart';

/// Project Start reading: a coarse first reading is retried (bounded), the best real one is used, Start is never blocked by accuracy.
class _Loc implements LocationService {
  _Loc(this.script);
  final List<Object> script;
  int calls = 0;

  @override
  Future<GeoFix> currentFix({Duration timeout = const Duration(seconds: 20)}) async {
    final next = script[calls < script.length ? calls : script.length - 1];
    calls++;
    if (next is GeoFix) return next;
    throw next;
  }

  @override
  Future<bool> openSettings({bool appSettings = false}) async => true;
}

GeoFix _fix(double accuracy, {double lat = 9.9}) => GeoFix(latitude: lat, longitude: 78.1, accuracyM: accuracy, capturedAt: DateTime(2026, 12, 23, 18, 46));
const _timeout = LocationException(LocationIssue.timeout, 'no fix');
Future<GeoFix> _start(_Loc l, {Duration extra = const Duration(seconds: 15)}) => startFixOf(l, extra: extra, pause: Duration.zero);

void main() {
  test('a good first reading is used at once', () async {
    final l = _Loc([_fix(20)]);
    expect((await _start(l)).accuracyM, 20);
    expect(l.calls, 1);
  });

  test('a coarse first reading is retried until a good one', () async {
    final l = _Loc([_fix(357, lat: 9.8), _fix(100), _fix(23, lat: 9.91), _fix(5)]);
    final f = await _start(l);
    expect((f.accuracyM, f.latitude), (23, 9.91));
    expect(l.calls, 3);
  });

  test('always coarse: bounded number of reads, the best real reading is returned', () async {
    final l = _Loc([_fix(253), _fix(100), _fix(180)]);
    expect((await _start(l)).accuracyM, 100);
    expect(l.calls, 4);
  });

  test('a timeout or GPS switched off during the retry keeps the first real reading', () async {
    final l = _Loc([_fix(100), _timeout]);
    expect((await _start(l)).accuracyM, 100);
    expect(l.calls, 2);
  });

  test('no time left: no retry', () async {
    final l = _Loc([_fix(100), _fix(5)]);
    expect((await _start(l, extra: Duration.zero)).accuracyM, 100);
    expect(l.calls, 1);
  });

  test('no first reading (GPS off, permission denied, timeout) still fails: nothing is invented', () async {
    for (final issue in LocationIssue.values) {
      final l = _Loc([LocationException(issue, 'x')]);
      await expectLater(_start(l), throwsA(isA<LocationException>().having((e) => e.issue, 'issue', issue)));
      expect(l.calls, 1);
    }
  });
}
