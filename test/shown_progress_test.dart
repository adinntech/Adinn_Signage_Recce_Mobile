import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';

void main() {
  test('100% only once approved; 99% at most before that', () {
    expect(shownProgress('APPROVED', 40), 100);
    expect(shownProgress('IN_PROGRESS', 100), 99);
    expect(shownProgress('READY_TO_SUBMIT', 100), 99);
    expect(shownProgress('SUBMITTED', 100), 99);
    expect(shownProgress('IN_PROGRESS', 63), 63);
    expect(shownProgress('NOT_STARTED', 0), 0);
    expect(shownProgress('IN_PROGRESS', -5), 0);
  });

  test('server numbers are capped when read', () {
    final d = ShopDetail.fromJson({
      'siteId': 's1',
      'project': {'id': 'p', 'code': 'c', 'name': 'n'},
      'status': 'SUBMITTED',
      'progress': {'percent': 100, 'missing': []},
    });
    expect(d.progressPercent, 99);
    final ok = ShopDetail.fromJson({
      'siteId': 's1',
      'project': {'id': 'p', 'code': 'c', 'name': 'n'},
      'status': 'APPROVED',
      'progress': {'percent': 100, 'missing': []},
    });
    expect(ok.progressPercent, 100);
  });
}
