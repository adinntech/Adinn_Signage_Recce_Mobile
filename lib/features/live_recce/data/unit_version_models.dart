part of 'recce_models.dart';

/// Read-only history of one physical unit (`GET /recce/shops/:siteId/unit-versions`). The unit version is independent of the shop
/// version: a scoped correction makes the unit V2 while the shop stays V1. Every version is the immutable stored snapshot.
class UnitVersionPhoto {
  const UnitVersionPhoto({required this.id, this.category = '', this.angleNo, this.state = '', this.url, this.editedUrl, this.replaces});
  final String id;
  final String category;
  final int? angleNo;
  final String state;
  final String? url;
  final String? editedUrl;
  final String? replaces;

  factory UnitVersionPhoto.fromJson(Json j) => UnitVersionPhoto(
        id: _s(j['id']) ?? '',
        category: _s(j['category']) ?? '',
        angleNo: j['angleNo'] is num ? (j['angleNo'] as num).toInt() : null,
        state: _s(j['state']) ?? '',
        url: _s(j['url']),
        editedUrl: _s(j['editedUrl']),
        replaces: _s(j['replaces']),
      );
}

class UnitVersionReview {
  const UnitVersionReview({this.stageLabel = '', this.decision = '', this.reviewer, this.reviewerRole, this.comment = '', this.decidedAt});
  final String stageLabel;
  /// The role of the person who actually decided (server `reviewerRole`, from the login). Null before a decision and on older servers;
  /// the team is never guessed from [stageLabel] (an Admin override is stored on the OPS / CS stage).
  final String? reviewerRole;
  final String decision;
  final String? reviewer;
  final String comment;
  final DateTime? decidedAt;

  factory UnitVersionReview.fromJson(Json j) => UnitVersionReview(
        stageLabel: _s(j['stageLabel']) ?? _s(j['stage']) ?? '',
        decision: _s(j['decision']) ?? '',
        reviewer: _s(j['reviewer']),
        reviewerRole: _s(j['reviewerRole']),
        comment: _s(j['comment']) ?? '',
        decidedAt: _dt(j['decidedAt']),
      );
}

class UnitVersion {
  const UnitVersion({required this.version, this.current = false, this.shopVersion, this.submittedAt, this.photos = const [], this.reviews = const [], this.measurement = ''});
  final int version;
  final bool current;
  final int? shopVersion;
  final DateTime? submittedAt;
  final List<UnitVersionPhoto> photos;
  final List<UnitVersionReview> reviews;
  final String measurement;

  factory UnitVersion.fromJson(Json j) {
    final m = j['measurement'];
    final size = m is Map && m['width'] != null && m['height'] != null ? '${m['width']} x ${m['height']} ${m['unit'] ?? ''}'.trim() : '';
    return UnitVersion(
      version: _i(j['version']),
      current: j['current'] == true,
      shopVersion: j['shopVersion'] is num ? (j['shopVersion'] as num).toInt() : null,
      submittedAt: _dt(j['submittedAt']),
      photos: [for (final p in _ml(j['photos'])) UnitVersionPhoto.fromJson(p)],
      reviews: [for (final r in _ml(j['reviews'])) UnitVersionReview.fromJson(r)],
      measurement: size,
    );
  }
}

class UnitHistory {
  const UnitHistory({required this.mediaKey, required this.unitId, this.boardName = '', this.status = '', this.currentVersion = 0, this.versions = const []});
  final String mediaKey;
  final String unitId;
  final String boardName;
  final String status;
  final int currentVersion;
  final List<UnitVersion> versions;

  factory UnitHistory.fromJson(Json j) => UnitHistory(
        mediaKey: _s(j['mediaKey']) ?? '',
        unitId: _s(j['unitId']) ?? '',
        boardName: _s(j['boardName']) ?? '',
        status: _s(j['status']) ?? '',
        currentVersion: _i(j['currentVersion']),
        versions: [for (final v in _ml(j['versions'])) UnitVersion.fromJson(v)],
      );

  /// The answer of the endpoint; a missing or odd body is an empty history, never a thrown cast.
  static List<UnitHistory> listFrom(dynamic data) => [for (final u in _ml(_m(data)['units'])) UnitHistory.fromJson(u)];
}
