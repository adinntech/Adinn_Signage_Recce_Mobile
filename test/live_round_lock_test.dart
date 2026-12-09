import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';

/// Reported 2026-12-09: after a reviewer rejected one photo (or only a width) the shop is in REWORK_REQUIRED and the phone unlocked the
/// WHOLE form. The server now answers such a shop with `editable:false` plus the `correction` scope (same shape as a shop under review),
/// so the phone keeps everything read only except the named items. These tests use the answer shapes the real backend produces
/// (backend `tests/recce-round-lock.test.ts` proves the server side against a real database).
Map<String, dynamic> _detail({
  required String rawStatus,
  required bool editable,
  Map<String, dynamic>? correction,
  List<Map<String, dynamic>> reworks = const [],
  int version = 1,
}) =>
    {
      'siteId': 's1',
      'siteCode': 'S-1',
      'shopName': 'Single Board Shop',
      'project': {'id': 'p1', 'code': 'ADN-1', 'name': 'South', 'closed': false},
      'status': rawStatus,
      'rawStatus': rawStatus,
      'editable': editable,
      'version': version,
      'mediaItems': [
        {'key': 'b1', 'name': 'GSB', 'mediaType': 'GSB', 'seq': 1, 'quantity': 1, 'width': 6, 'height': 4, 'unit': 'FT'},
      ],
      'photos': [
        {'id': 'p-bad', 'category': 'SHOP_FRONT', 'mediaKey': 'b1', 'unitKey': 'b1-u1', 'state': 'SUBMITTED', 'url': 'https://x/a.jpg', 'review': {'status': 'REWORK_REQUIRED', 'note': 'Blurred'}},
        {'id': 'p-ok', 'category': 'NAME_BOARD', 'mediaKey': 'b1', 'unitKey': 'b1-u1', 'state': 'SUBMITTED', 'url': 'https://x/b.jpg', 'review': {'status': 'PENDING'}},
      ],
      'progress': {'percent': 100, 'required': 0, 'done': 0, 'missing': []},
      'correction': correction,
      'reworks': reworks,
    };

Map<String, dynamic> _target({List<Map<String, dynamic>> photos = const [], List<Map<String, dynamic>> fields = const []}) => {
      'targets': [
        {'reworkId': 'rw1', 'mediaKey': 'b1', 'unitKey': 'b1-u1', 'unitId': 'SS-01', 'stage': 'CS', 'version': 1, 'photos': photos, 'fields': fields},
      ],
    };

Map<String, dynamic> _openRework() => {
      'id': 'rw1',
      'versionNo': 1,
      'stage': 'CS',
      'stageLabel': 'Client Servicing',
      'kind': 'REWORK',
      'status': 'OPEN',
      'instructions': 'SS-01: Blurred',
      'requestedBy': 'Vignesh',
      'items': [
        {'id': 'it1', 'type': 'REPLACE_PHOTO', 'category': 'SHOP_FRONT', 'mediaKey': 'b1', 'photo': 'p-bad', 'note': 'Blurred', 'rejected': true, 'resolved': false},
      ],
    };

void main() {
  test('Case 1: photo-only rework in REWORK_REQUIRED: locked, only the rejected photo is correctable, no measurement panel', () {
    final d = ShopDetail.fromJson(_detail(
      rawStatus: 'REWORK_REQUIRED',
      editable: false,
      correction: _target(photos: [
        {'photoId': 'p-bad', 'category': 'SHOP_FRONT', 'reason': 'Blurred'},
      ]),
      reworks: [_openRework()],
    ));
    expect(d.editable, isFalse);
    expect(d.inCorrection, isTrue);
    expect(d.correctionPhotoIds, {'p-bad'}); // the other photo is not in the scope
    expect(d.correction.single.isMeasurement, isFalse);
    expect(d.awaitingBusinessReview(), isFalse); // rework still active: no waiting label
  });

  test('Case 2: measurement-only rework after a photo rework: width only, the corrected photo is not editable any more', () {
    final d = ShopDetail.fromJson(_detail(
      rawStatus: 'REWORK_REQUIRED',
      editable: false,
      version: 1,
      correction: _target(fields: [
        {'field': 'width', 'reason': 'Width is wrong'},
      ]),
      reworks: [_openRework()],
    ));
    expect(d.inCorrection, isTrue);
    expect(d.correctionPhotoIds, isEmpty); // the earlier photo permission is gone
    final t = d.correction.single;
    expect(t.isMeasurement, isTrue);
    expect(t.unitKey, 'b1-u1');
  });

  test('after the correction is sent the shop is back in review: no scope, waiting label, nothing editable', () {
    final d = ShopDetail.fromJson(_detail(rawStatus: 'UNDER_REVIEW', editable: false, correction: null, version: 2));
    expect(d.inCorrection, isFalse);
    expect(d.correctionPhotoIds, isEmpty);
    expect(d.awaitingBusinessReview(), isTrue);
  });

  test('a rework with no named item (comment only) keeps the older, editable behaviour so nobody is stuck', () {
    final d = ShopDetail.fromJson(_detail(rawStatus: 'REWORK_REQUIRED', editable: true, correction: null, reworks: [_openRework()]));
    expect(d.editable, isTrue);
    expect(d.inCorrection, isFalse);
  });

  test('a normal first recce is untouched: editable, no scope', () {
    final d = ShopDetail.fromJson(_detail(rawStatus: 'IN_PROGRESS', editable: true, correction: null, version: 0));
    expect(d.editable, isTrue);
    expect(d.inCorrection, isFalse);
    expect(d.awaitingBusinessReview(), isFalse);
  });
}
