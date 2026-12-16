import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';

void main() {
  AppNotification note(String type, {String projectId = 'p1'}) => AppNotification(id: 'n', type: type, projectId: projectId, projectCode: '84343878');

  test('Start reminder and automatic End open the project (never a shop, never a new session)', () {
    expect(note('START_REMINDER').kind, NotificationType.startReminder);
    expect(note('START_REMINDER').opensProject, isTrue);
    expect(note('SESSION_AUTO_ENDED').opensProject, isTrue);
    expect(note('START_REMINDER').isTrackingAlert, isFalse);
  });

  test('without a project id nothing is opened; unknown kinds from a newer server fall back to other', () {
    expect(note('START_REMINDER', projectId: '').opensProject, isFalse);
    expect(note('SOMETHING_NEW').kind, NotificationType.other);
    expect(note('SOMETHING_NEW').opensProject, isFalse);
    expect(note('RECCE_MESSAGE').opensProject, isFalse);
  });
}
