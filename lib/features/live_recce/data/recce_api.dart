import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:image_picker/image_picker.dart' show XFile;

import '../../../core/network/api_config.dart';
import '../../../core/network/api_exception.dart';
import '../../../core/utils/gst.dart';
import '../../../data/storage/web_media.dart';
import 'photo_shrink.dart';
import 'catalog_data.dart';
import 'recce_bill_models.dart';
import 'recce_return_models.dart' show RecceReturn, RecceReturnList;
import 'project_lifecycle_models.dart';
import 'recce_models.dart';
import 'travel_models.dart';

String newClientId() => 'c${DateTime.now().microsecondsSinceEpoch}${Random().nextInt(1 << 31)}';

/// The text shown when a save is attempted with no board (the server keeps its earlier boards until at least one is sent).

/// A request the phone refuses to send because the server would reject or silently ignore it. [message] is for the screen.
class RecceInputException implements Exception {
  const RecceInputException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// "Android / Adinn Recce 1.0". Reviewers see which build captured a photo.
String deviceLabel() => '${kIsWeb ? 'web' : Platform.operatingSystem} / ${ApiConfig.appLabel}';

/// One photo waiting to go to the server. The phone keeps the file until the server has stored it.
class UploadItem {
  UploadItem({
    required this.id,
    required this.siteId,
    required this.path,
    required this.category,
    this.mediaKey = '',
    this.unitKey,
    this.caption = '',
    this.capturedAt,
    this.lat,
    this.lng,
    this.accuracy,
    this.width,
    this.height,
    this.replaces,
    this.source = 'LIVE_CAMERA',
    this.device,
    this.status = UploadStatus.queued,
    this.progress = 0,
    this.error,
    this.retryable = true,
  });

  final String id; // clientId: the idempotency key
  final String siteId;
  final String path;
  final String category;
  final String mediaKey;

  /// The unit of the board this photo shows (`mediaItems[].units[].key`, eg "b1_u2"). Null = the board's first unit (older queued photos).
  final String? unitKey;
  final String caption;
  final DateTime? capturedAt;
  final double? lat;
  final double? lng;
  final double? accuracy;
  final int? width;
  final int? height;
  final String? replaces;
  final String source;
  final String? device;
  UploadStatus status;
  double progress;
  String? error;
  bool retryable;

  /// Upload that replaces ONE flagged photo: same category and board as the old photo and `replaces` = the old photo id.
  /// Every other photo stays as it is (the server marks only the old one SUPERSEDED when the next version is submitted).
  factory UploadItem.replacement(
    ShopPhoto old, {
    required String siteId,
    required String path,
    String? id,
    DateTime? capturedAt,
    double? lat,
    double? lng,
    double? accuracy,
    int? width,
    int? height,
    String? device,
  }) =>
      UploadItem(
        id: id ?? newClientId(),
        siteId: siteId,
        path: path,
        category: old.category,
        mediaKey: old.mediaKey,
        unitKey: old.unitKey,
        capturedAt: capturedAt,
        lat: lat,
        lng: lng,
        accuracy: accuracy,
        width: width,
        height: height,
        replaces: old.id,
        device: device,
      );

  /// The same picture and capture details for another photo place (the testing switch "use the first photo for all types").
  /// [path] must be a file of its own: the queue deletes a file after it is uploaded.
  UploadItem copyAs({required String id, required String path, required String category, required String mediaKey}) => UploadItem(
        id: id,
        siteId: siteId,
        path: path,
        category: category,
        mediaKey: mediaKey,
        unitKey: unitKey,
        caption: caption,
        capturedAt: capturedAt,
        lat: lat,
        lng: lng,
        accuracy: accuracy,
        width: width,
        height: height,
        source: source,
        device: device,
      );

  /// One object of the multipart `meta` array.
  Json meta() => {
        'clientId': id,
        'category': category,
        'mediaKey': mediaKey,
        'unitKey': ?unitKey,
        'caption': caption,
        if (capturedAt != null) 'capturedAt': capturedAt!.toUtc().toIso8601String(),
        'lat': ?lat,
        'lng': ?lng,
        'gpsAccuracy': ?accuracy,
        'width': ?width,
        'height': ?height,
        'replaces': ?replaces,
        'source': source,
        'device': ?device,
      };

  Json toJson() => {...meta(), 'siteId': siteId, 'path': path};

  static UploadItem fromJson(Json j) => UploadItem(
        id: j['clientId'] as String,
        siteId: j['siteId'] as String,
        path: j['path'] as String,
        category: j['category'] as String,
        mediaKey: (j['mediaKey'] as String?) ?? '',
        unitKey: j['unitKey'] as String?,
        caption: (j['caption'] as String?) ?? '',
        capturedAt: j['capturedAt'] == null ? null : DateTime.tryParse(j['capturedAt'] as String),
        lat: (j['lat'] as num?)?.toDouble(),
        lng: (j['lng'] as num?)?.toDouble(),
        accuracy: (j['gpsAccuracy'] as num?)?.toDouble(),
        width: (j['width'] as num?)?.toInt(),
        height: (j['height'] as num?)?.toInt(),
        replaces: j['replaces'] as String?,
        source: (j['source'] as String?) ?? 'LIVE_CAMERA',
        device: j['device'] as String?,
      );
}

enum UploadStatus { queued, uploading, failed }

/// Calls the shop-wise recce API. Only the shops given to this login are ever returned (backend filter).
class RecceApi {
  RecceApi(this._dio);
  final Dio _dio;

  Future<T> _run<T>(Future<T> Function() f) async {
    try {
      return await f();
    } on DioException catch (e) {
      throw ApiException.fromDio(e);
    }
  }

  Json _data(Response<dynamic> r) {
    final data = (r.data as Map)['data'];
    return data is Map ? Map<String, dynamic>.from(data) : <String, dynamic>{};
  }

  /// Saves the shop's GST number on the server (empty clears it); the server checks it again and asks the GST portal once. Returns the
  /// stored number and its check (null when cleared).
  Future<({String gstNumber, GstCheck? gstCheck})> saveGst(String siteId, String gstNumber) => _run(() async {
        final d = _data(await _dio.put<dynamic>('/recce/shops/$siteId/gst', data: {'gstNumber': gstNumber}));
        final c = d['gstCheck'];
        return (
          gstNumber: (d['gstNumber'] ?? '').toString(),
          gstCheck: c is Map ? GstCheck.fromJson(Map<String, dynamic>.from(c)) : null,
        );
      });

  /// GST portal check of a (format-valid) GST number. Never blocks the recce.
  Future<GstCheck> checkGst(String gstin) => _run(() async => GstCheck.fromJson(_data(await _dio.get<dynamic>('/recce/gst/${Uri.encodeComponent(gstin)}'))));

  /// All shops of this login (pages of 200); `summary` counts every status.
  Future<ShopListPage> shops() => _run(() async {
        final items = <ShopSummary>[];
        var summary = <String, int>{};
        var total = 0;
        for (var page = 1; page <= 25; page++) {
          final r = await _dio.get<dynamic>('/recce/shops', queryParameters: {'page': page, 'limit': 200});
          final p = ShopListPage.fromEnvelope(r.data);
          items.addAll(p.items);
          summary = p.summary;
          total = p.total;
          if (p.items.length < 200 || items.length >= p.total) break;
        }
        return ShopListPage(items: items, total: total == 0 ? items.length : total, summary: summary);
      });

  /// The media catalog. With [version] (the one the phone holds) the server answers "unchanged" and this returns null.
  Future<CatalogData?> catalog({int? version}) => _run(() async {
        final j = _data(await _dio.get<dynamic>('/catalog', queryParameters: {'version': ?version}));
        return j['unchanged'] == true ? null : CatalogData.fromJson(j);
      });

  /* ---- media catalog admin: SUPER_ADMIN only (`catalog:manage`); `kind` is "media", "installations" or "questions" ---- */

  /// The whole catalog as it is on the server right now (no version check): the admin edits what is stored, not the saved copy.
  Future<CatalogData> catalogFull() => _run(() async => CatalogData.fromJson(_data(await _dio.get<dynamic>('/catalog'))));

  /// How many boards use each media type and installation method (a used entry cannot be deleted, only made inactive).
  Future<CatalogUsage> catalogUsage() => _run(() async => CatalogUsage.fromJson(_data(await _dio.get<dynamic>('/catalog/usage'))));

  Future<void> catalogCreate(String kind, Map<String, dynamic> body) => _run(() async {
        await _dio.post<dynamic>('/catalog/$kind', data: body);
      });

  /// [id] is the media / installation code, or the question's `uid`. [body] holds ONLY the fields that changed (the server fills nothing in).
  Future<void> catalogUpdate(String kind, String id, Map<String, dynamic> body) => _run(() async {
        await _dio.put<dynamic>('/catalog/$kind/${Uri.encodeComponent(id)}', data: body);
      });

  Future<void> catalogDelete(String kind, String id) => _run(() async {
        await _dio.delete<dynamic>('/catalog/$kind/${Uri.encodeComponent(id)}');
      });

  /// [ids] are the codes in the new order, or the uids of the questions of ONE group.
  Future<void> catalogReorder(String kind, List<String> ids) => _run(() async {
        await _dio.post<dynamic>('/catalog/reorder', data: {'kind': kind, 'ids': ids});
      });

  /// Adds back every built-in entry that was deleted; returns how many came back: `{media, installations, questions}`.
  Future<Map<String, int>> catalogLoadDefaults() => _run(() async {
        final j = _data(await _dio.post<dynamic>('/catalog/defaults', data: <String, dynamic>{}));
        return {for (final e in j.entries) e.key: e.value is num ? (e.value as num).toInt() : 0};
      });

  Future<ShopDetail> detail(String siteId) => _run(() async => ShopDetail.fromJson(_data(await _dio.get<dynamic>('/recce/shops/$siteId'))));

  /// Creates the working record (status IN_PROGRESS). Safe to call again.
  Future<void> start(String siteId) => _run(() async {
        await _dio.post<dynamic>('/recce/shops/$siteId/start', data: <String, dynamic>{});
      });

  /// Saves boards, installation and notes. [mediaItems] null = leave the boards as they are; an EMPTY list is refused here
  /// (the server needs at least one board when `mediaItems` is sent), never silently dropped from the body, so the caller can
  /// not report a save that did not keep the boards. The installation goes as [Installation.toDraftJson]: a cleared height is
  /// an explicit `null`.
  Future<ShopDetail> saveDraft(String siteId, {List<BoardItem>? mediaItems, Installation? installation, String? notes}) => _run(() async {
        final body = <String, dynamic>{
          if (mediaItems != null) 'mediaItems': [for (final b in mediaItems) b.toJson(forServer: true)],
          'installation': ?installation?.toDraftJson(),
          'notes': notes ?? '',
        };
        return ShopDetail.fromJson(_data(await _dio.put<dynamic>('/recce/shops/$siteId/draft', data: body)));
      });

  /// The file part of one photo. A picture over the server's size limit is re-encoded smaller first (the server answers 413
  /// to anything above it); a picture that already fits is sent exactly as it was taken. The file name carries the extension
  /// of what the bytes really are (a PNG is `.png`, not `.jpg`).
  Future<MultipartFile> _photoPart(UploadItem u) async {
    MultipartFile of(Uint8List bytes) => MultipartFile.fromBytes(bytes, filename: 'photo_${u.id}.${photoExtension(bytes)}');
    if (kIsWeb) {
      // Browser: no dart:io File. A photo kept in memory (`mem://`) is read from there; a picked file (a blob link) is read as bytes.
      final kept = isMemPath(u.path) ? getMem(u.path) : null;
      if (isMemPath(u.path) && kept == null) throw const RecceInputException('This photo is no longer in the browser (the page was reloaded). Take it again.');
      return of(await shrinkPhoto(kept ?? await XFile(u.path).readAsBytes()));
    }
    final file = File(u.path);
    if (await file.length() <= serverPhotoLimitBytes) return MultipartFile.fromFile(u.path, filename: u.path.split(RegExp(r'[\\/]')).last);
    return of(await shrinkPhoto(await file.readAsBytes()));
  }

  Future<void> uploadPhoto(UploadItem u, {required void Function(double) onProgress, CancelToken? cancel}) => _run(() async {
        final form = FormData.fromMap({
          'photos': await _photoPart(u),
          'meta': jsonEncode([u.meta()]),
        });
        await _dio.post<dynamic>(
          '/recce/shops/${u.siteId}/photos',
          data: form,
          cancelToken: cancel,
          onSendProgress: (s, t) => onProgress(t <= 0 ? 0 : s / t),
        );
      });

  /// Saves the 2D drawing ([kind] `2d`) or the 3D preview (`3d`) picture of ONE board (`PUT /recce/shops/:siteId/boards/:mediaKey/renders/:kind`).
  /// The server keeps it inside the shop's document with that board; sending it again replaces the earlier draft picture.
  /// [unitKey] = the unit of the board the picture is for (one 2D and one 3D picture PER UNIT); null = the board's own picture (older behaviour).
  Future<ShopDetail> saveBoardRender(String siteId, String mediaKey, String kind, Uint8List png, {String? unitKey}) => _run(() async {
        final form = FormData.fromMap({'file': MultipartFile.fromBytes(png, filename: 'board_${unitKey ?? mediaKey}_$kind.png')});
        return ShopDetail.fromJson(_data(await _dio.put<dynamic>(
          '/recce/shops/$siteId/boards/${Uri.encodeComponent(mediaKey)}/renders/$kind',
          data: form,
          queryParameters: {'unitKey': ?unitKey},
        )));
      });

  /// Stores the marked copy of ONE draft photo (`PUT /recce/shops/:siteId/photos/:photoId/annotation`): [edited] is the picture with the
  /// marks burned in (a copy of its own, the original is never touched) and [annotations] the vector marks. Sending it again replaces the
  /// earlier marked copy; [edited] null with an EMPTY [annotations] list removes the marked copy (the person removed every mark).
  Future<void> annotatePhoto(
    String siteId,
    String photoId, {
    required List<Json> annotations,
    Uint8List? edited,
    String filename = 'marked.jpg',
    void Function(double)? onProgress,
    CancelToken? cancel,
  }) =>
      _run(() async {
        final form = FormData.fromMap({
          'annotations': jsonEncode(annotations),
          if (edited != null) 'edited': MultipartFile.fromBytes(edited, filename: filename),
        });
        await _dio.put<dynamic>(
          '/recce/shops/$siteId/photos/${Uri.encodeComponent(photoId)}/annotation',
          data: form,
          cancelToken: cancel,
          onSendProgress: (s, t) => onProgress?.call(t <= 0 ? 0 : s / t),
        );
      });

  /// Tells the server which unit of its board a DRAFT photo belongs to (`PATCH /recce/shops/:siteId/photos/:photoId`).
  Future<void> setPhotoUnit(String siteId, String photoId, String unitKey) => _run(() async {
        await _dio.patch<dynamic>('/recce/shops/$siteId/photos/${Uri.encodeComponent(photoId)}', data: {'unitKey': unitKey});
      });

  Future<void> deletePhoto(String siteId, String photoId, {String? reason}) => _run(() async {
        await _dio.delete<dynamic>('/recce/shops/$siteId/photos/$photoId', queryParameters: {'reason': ?reason});
      });

  List<Json> _list(Response<dynamic> r) {
    final data = (r.data as Map)['data'];
    return data is List ? [for (final e in data) if (e is Map) Map<String, dynamic>.from(e)] : <Json>[];
  }

  /// Every immutable version of the shop, oldest first (`GET /recce/shops/:siteId/versions`).
  Future<List<RecceVersion>> versions(String siteId) => _run(() async {
        final r = await _dio.get<dynamic>('/recce/shops/$siteId/versions');
        return [for (final e in _list(r)) RecceVersion.fromJson(e)];
      });

  /// Version history of every physical unit (`GET /recce/shops/:siteId/unit-versions`); independent of the shop version.
  Future<List<UnitHistory>> unitVersions(String siteId) => _run(() async {
        final r = await _dio.get<dynamic>('/recce/shops/$siteId/unit-versions');
        final body = r.data;
        return UnitHistory.listFrom(body is Map ? body['data'] : null);
      });

  /// What changed between two versions (`GET /recce/shops/:siteId/versions/compare?from=&to=`).
  Future<VersionCompare> compare(String siteId, int from, int to) => _run(() async {
        final r = await _dio.get<dynamic>('/recce/shops/$siteId/versions/compare', queryParameters: {'from': from, 'to': to});
        return VersionCompare.fromJson(_data(r));
      });

  /// Revisions, events and rework requests of one photo (`GET /recce/shops/:siteId/photos/:photoId/history`).
  Future<PhotoHistory> photoHistory(String siteId, String photoId) => _run(() async {
        final r = await _dio.get<dynamic>('/recce/shops/$siteId/photos/$photoId/history');
        return PhotoHistory.fromJson(_data(r));
      });

  /// The shop's timeline as the server sends it, newest first (`GET /recce/shops/:siteId/activity`, up to 300 events).
  Future<List<ActivityEvent>> activity(String siteId, {int limit = 300}) => _run(() async {
        final r = await _dio.get<dynamic>('/recce/shops/$siteId/activity', queryParameters: {'limit': limit});
        return [for (final e in _list(r)) ActivityEvent.fromJson(e)];
      });

  /* ------------------------------------------------------------------ Milestone 3: thread, dashboard, notifications */

  /// One page of the shop thread, NEWEST first (`?limit=&before=`); pass the page's `nextBefore` as [before] for the next, older page.
  Future<ChatPage> messages(String siteId, {int limit = chatPageSize, String? before}) => _run(() async {
        final r = await _dio.get<dynamic>('/recce/shops/$siteId/messages', queryParameters: {'limit': limit, 'before': ?before});
        return ChatPage.fromEnvelope(r.data);
      });

  /// Messages from other people since this login last marked the thread read.
  Future<int> messagesUnread(String siteId) => _run(() async => parseUnread((await _dio.get<dynamic>('/recce/shops/$siteId/messages/unread')).data));

  /// Marks the thread read (safe to repeat); the server also marks this shop's message notifications read.
  Future<void> markMessagesRead(String siteId) => _run(() async {
        await _dio.post<dynamic>('/recce/shops/$siteId/messages/read', data: <String, dynamic>{});
      });

  /// Posts a message: JSON for text and refs, multipart (`body`, `refs` as a JSON string, one image in `file`) with an image.
  /// The picked file is read as bytes (`XFile`), so it works the same in a browser. Returns the created message.
  Future<ChatMessage> postMessage(
    String siteId, {
    String body = '',
    List<ChatRef> refs = const [],
    String? imagePath,
    String? imageName,
    void Function(double)? onProgress,
    CancelToken? cancel,
  }) =>
      _run(() async {
        final text = body.trim();
        final refJson = [for (final r in uniqueRefs(refs)) r.toJson()];
        Object payload = {'body': text, 'refs': refJson};
        if (imagePath != null) {
          final List<int> bytes;
          try {
            bytes = await XFile(imagePath).readAsBytes();
          } catch (_) {
            throw const RecceInputException('The photo could not be read. Pick it again.');
          }
          payload = FormData.fromMap({
            'body': text,
            'refs': jsonEncode(refJson),
            'file': MultipartFile.fromBytes(bytes, filename: chatImageName(imageName ?? imagePath, bytes)),
          });
        }
        final r = await _dio.post<dynamic>(
          '/recce/shops/$siteId/messages',
          data: payload,
          cancelToken: cancel,
          onSendProgress: (s, t) => onProgress?.call(t <= 0 ? 0 : s / t),
        );
        return ChatMessage.fromJson(_data(r));
      });

  /// The field dashboard (`GET /recce/dashboard`): only the shops given to this login.
  Future<FieldDashboard> dashboard() => _run(() async => FieldDashboard.fromJson(_data(await _dio.get<dynamic>('/recce/dashboard'))));

  /// Suspense of ONE project for the signed-in in-house login (`GET /recce/inhouse/projects/:projectId/suspense`, backend
  /// `suspense.service.ts myProject`; the person always comes from the token). Read-only; vendors get 403.
  Future<ProjectSuspense> projectSuspense(String projectId) => _run(
      () async => ProjectSuspense.fromJson(_data(await _dio.get<dynamic>('/recce/inhouse/projects/${Uri.encodeComponent(projectId)}/suspense'))));

  /// Project-wise excess expense of this in-house login (only projects with an excess; server-calculated).
  Future<ExcessSummary> myExcess() => _run(() async => ExcessSummary.fromJson(_data(await _dio.get<dynamic>('/recce/inhouse/suspense/excess'))));

  /* ---- shop contact verification (vendor and in-house logins, own shops only) ---- */

  /// Project Start / End / Complete & End (the person's own state on each project; the server decides everything).
  Future<List<ProjectLifecycle>> projectLifecycles() => _run(() async {
        final r = await _dio.get<dynamic>('/recce/projects/lifecycle');
        final d = (r.data as Map)['data'];
        return [for (final e in (d is List ? d : const [])) if (e is Map) ProjectLifecycle.fromJson(Map<String, dynamic>.from(e))];
      });
  Future<ProjectLifecycle> projectLifecycle(String projectId) => _run(() async => ProjectLifecycle.fromJson(_data(await _dio.get<dynamic>('/recce/projects/$projectId/lifecycle'))));
  /// Highest tracking config version this app's native engine runs (F3). The server decides each session's version from it, the
  /// person's grant and the server setting; it is only a capability, never a claim that the session IS v2.
  /// Highest tracking config the Android service runs (v3 = Phase 6: 10 s GPS / 30 s movement window; v2 and v1 kept).
  static const int supportedTrackingConfigVersion = 3;

  Future<ProjectLifecycle> startProject(String projectId, {required String idempotencyKey, required double lat, required double lng, required double accuracy, DateTime? deviceTime, String? deviceId}) => _run(() async {
        Map<String, dynamic> body(bool withVersion) => {'idempotencyKey': idempotencyKey, 'gps': {'lat': lat, 'lng': lng, 'accuracy': accuracy, if (deviceTime != null) 'deviceTime': deviceTime.toUtc().toIso8601String()}, 'deviceId': ?deviceId, if (withVersion) 'trackingConfigVersion': supportedTrackingConfigVersion};
        final path = '/recce/projects/$projectId/lifecycle/start';
        try {
          return ProjectLifecycle.fromJson(_data(await _dio.post<dynamic>(path, data: body(true))));
        } on DioException catch (e) {
          // An older server refuses the unknown field (strict body, 422): the same request (same idempotency key) once more without it.
          if (e.response?.statusCode != 422 || !'${e.response?.data}'.contains('trackingConfigVersion')) rethrow;
          return ProjectLifecycle.fromJson(_data(await _dio.post<dynamic>(path, data: body(false))));
        }
      });
  /// End / Complete & End. [gps] is a FRESH reading taken for this End; without one the reason it could not be read is sent instead
  /// ([locationUnavailable]), never the Start location.
  Map<String, dynamic> _endBody(String key, Map<String, dynamic>? gps, Map<String, dynamic>? unavailable, String? deviceId, Map<String, dynamic>? offline) => {
        'idempotencyKey': key,
        'gps': ?gps,
        'locationUnavailable': ?unavailable,
        'deviceId': ?deviceId,
        // Phase 5 (additive): an End pressed while offline, sent later with the time it was pressed and its session.
        'offline': ?offline,
      };
  Future<ProjectLifecycle> endProject(String projectId, {required String idempotencyKey, Map<String, dynamic>? gps, Map<String, dynamic>? locationUnavailable, String? deviceId, Map<String, dynamic>? offline, String? endSource}) => _run(() async {
        final path = '/recce/projects/$projectId/lifecycle/end';
        final body = _endBody(idempotencyKey, gps, locationUnavailable, deviceId, offline);
        try {
          return ProjectLifecycle.fromJson(_data(await _dio.post<dynamic>(path, data: {...body, 'endSource': ?endSource})));
        } on DioException catch (e) {
          // An older server refuses the unknown audit field (strict body, 422): the same End (same key) once more without it.
          if (endSource == null || e.response?.statusCode != 422 || !'${e.response?.data}'.contains('endSource')) rethrow;
          return ProjectLifecycle.fromJson(_data(await _dio.post<dynamic>(path, data: body)));
        }
      });
  Future<ProjectLifecycle> completeProject(String projectId, {required String idempotencyKey, Map<String, dynamic>? gps, Map<String, dynamic>? locationUnavailable, String? deviceId, Map<String, dynamic>? offline}) =>
      _run(() async => ProjectLifecycle.fromJson(_data(await _dio.post<dynamic>('/recce/projects/$projectId/lifecycle/complete-end', data: _endBody(idempotencyKey, gps, locationUnavailable, deviceId, offline)))));

  /* ---- in-house bike travel (RECCE_EXECUTIVE only; odometer evidence) ---- */
  String _travel(String projectId) => '/recce/travel/projects/${Uri.encodeComponent(projectId)}';

  Future<TravelState> travelState(String projectId) => _run(() async => TravelState.fromJson(_data(await _dio.get<dynamic>(_travel(projectId))), projectId: projectId));

  Future<List<TravelPendingItem>> travelPending() => _run(() async {
        final d = _data(await _dio.get<dynamic>('/recce/travel/pending'));
        return [for (final e in (d['items'] is List ? d['items'] as List : const [])) if (e is Map) TravelPendingItem.fromJson(Map<String, dynamic>.from(e))];
      });

  /// Multipart `meta` (JSON) + optional `odometer` photo. The same idempotency key inside [meta] returns the first result on a retry.
  Future<Json> _travelForm(String path, Map<String, dynamic> meta, {String? photoPath}) => _run(() async {
        final form = FormData();
        form.fields.add(MapEntry('meta', jsonEncode(meta)));
        if (photoPath != null) {
          final ext = photoPath.toLowerCase().endsWith('.png') ? 'png' : 'jpg';
          form.files.add(MapEntry('odometer', await MultipartFile.fromFile(photoPath, filename: 'odometer.$ext', contentType: DioMediaType('image', ext == 'png' ? 'png' : 'jpeg'))));
        }
        return _data(await _dio.post<dynamic>(path, data: form));
      });

  TravelState _travelOnly(Json d, String projectId) => TravelState.fromJson(d['travel'] is Map ? Map<String, dynamic>.from(d['travel'] as Map) : d, projectId: projectId);
  TravelResult _travelResult(Json d, String projectId) => TravelResult(d['lifecycle'] is Map ? ProjectLifecycle.fromJson(Map<String, dynamic>.from(d['lifecycle'] as Map)) : null, _travelOnly(d, projectId));

  Future<TravelResult> travelStart(String projectId, {required String idempotencyKey, required String mode, required double lat, required double lng, required double accuracy, DateTime? deviceTime, String? deviceId, OdometerEvidence? odometer}) async {
    Map<String, dynamic> meta(bool withVersion) => {
          'idempotencyKey': idempotencyKey,
          'mode': mode,
          'gps': {'lat': lat, 'lng': lng, 'accuracy': accuracy, if (deviceTime != null) 'deviceTime': deviceTime.toUtc().toIso8601String()},
          'deviceId': ?deviceId,
          if (odometer != null) 'odometer': odometer.toMeta(),
          // Same capability as the plain Start: the server snapshots the session's tracking config from it.
          if (withVersion) 'trackingConfigVersion': supportedTrackingConfigVersion,
        };
    final path = '${_travel(projectId)}/start';
    try {
      return _travelResult(await _travelForm(path, meta(true), photoPath: odometer?.path), projectId);
    } on ApiException catch (e) {
      // An older server refuses the unknown field (strict meta, 422): the same Start (same idempotency key) once more without it.
      if (e.statusCode != 422 || !'${e.message} ${e.details}'.contains('trackingConfigVersion')) rethrow;
      return _travelResult(await _travelForm(path, meta(false), photoPath: odometer?.path), projectId);
    }
  }

  /// End or Complete & End through the travel record ([complete] picks `/complete-end`).
  Future<TravelResult> travelEnd(String projectId, {required String idempotencyKey, required bool complete, Map<String, dynamic>? gps, Map<String, dynamic>? locationUnavailable, String? deviceId, OdometerEvidence? odometer, bool? returnTravelPending, Map<String, dynamic>? offline}) async => _travelResult(
        await _travelForm('${_travel(projectId)}/${complete ? 'complete-end' : 'end'}', {
          ..._endBody(idempotencyKey, gps, locationUnavailable, deviceId, offline),
          if (odometer != null) 'odometer': odometer.toMeta(),
          'returnTravelPending': ?returnTravelPending,
        }, photoPath: odometer?.path),
        projectId,
      );

  Future<TravelState> travelJourneyStart(String projectId, {required String idempotencyKey, required String kind, required OdometerEvidence odometer}) async =>
      _travelOnly(await _travelForm('${_travel(projectId)}/journeys/start', {'idempotencyKey': idempotencyKey, 'kind': kind, 'odometer': odometer.toMeta()}, photoPath: odometer.path), projectId);

  Future<TravelState> travelJourneyEnd(String projectId, String journeyId, {required String idempotencyKey, required OdometerEvidence odometer}) async =>
      _travelOnly(await _travelForm('${_travel(projectId)}/journeys/${Uri.encodeComponent(journeyId)}/end', {'idempotencyKey': idempotencyKey, 'odometer': odometer.toMeta()}, photoPath: odometer.path), projectId);

  Future<TravelState> travelCorrection(String projectId, String journeyId, {required String idempotencyKey, required int expectedRev, required String side, required OdometerEvidence odometer}) async => _travelOnly(
        await _travelForm('${_travel(projectId)}/journeys/${Uri.encodeComponent(journeyId)}/correction', {'idempotencyKey': idempotencyKey, 'expectedRev': expectedRev, 'side': side, 'odometer': odometer.toMeta()}, photoPath: odometer.path),
        projectId,
      );

  Future<TravelState> travelDeclareReturn(String projectId) => _run(() async => _travelOnly(_data(await _dio.post<dynamic>('${_travel(projectId)}/return-travel/declare', data: <String, dynamic>{})), projectId));

  Future<TravelState> travelFinish(String projectId, {required bool noFurtherReturnTravel}) =>
      _run(() async => _travelOnly(_data(await _dio.post<dynamic>('${_travel(projectId)}/return-travel/finish', data: {'noFurtherReturnTravel': noFurtherReturnTravel})), projectId));

  /// An odometer photo of this person's own travel record (authorised download).
  Future<Uint8List> travelFile(String projectId, String fileId) => _run(() async {
        final r = await _dio.get<List<int>>('${_travel(projectId)}/files/${Uri.encodeComponent(fileId)}', options: Options(responseType: ResponseType.bytes));
        return Uint8List.fromList(r.data ?? const []);
      });

  /// One batch of periodic GPS fixes (and tracking faults) saved on the phone. The answer names what the server took and which sessions are
  /// still active, so the phone can stop tracking a session Recce Operations ended.
  Future<Map<String, dynamic>> postTrackingFixes(Map<String, dynamic> body) => _run(() async => _data(await _dio.post<dynamic>('/recce/tracking/fixes', data: body)));

  /// A scoped permission for the Android background service to upload THIS person's GPS points from this phone (not a login token;
  /// revoked on sign out). Null when the server does not offer it.
  /// Capture mode the server handed out with the last tracking grant ('INTERVAL' | 'MOTION'); null = an older server (INTERVAL).
  String? lastGrantCaptureMode;
  /// Tracking config version of the last grant (1 = original rules, 2 = 25 m / 20 s stationary sampling). Older server = 1.
  int lastGrantConfigVersion = 1;

  Future<String?> trackingGrant(String deviceId) => _run(() async {
        final d = _data(await _dio.post<dynamic>('/recce/tracking/grant', data: {'deviceId': deviceId}));
        final m = d['captureMode'];
        lastGrantCaptureMode = m is String ? m : null;
        final v = d['trackingConfigVersion'];
        lastGrantConfigVersion = v is num ? v.toInt().clamp(1, supportedTrackingConfigVersion) : 1;
        final t = d['token'];
        return t is String && t.startsWith('trk_') ? t : null;
      });

  /// Saves this phone's push token for the signed-in person (the server keeps one owner per token).
  Future<void> registerDeviceToken(String token, {required String deviceId, String appVersion = ''}) => _run(() async {
        await _dio.post<dynamic>('/notifications/device-token', data: {'token': token, if (deviceId.isNotEmpty) 'deviceId': deviceId, if (appVersion.isNotEmpty) 'appVersion': appVersion});
      });

  Future<void> removeDeviceToken(String token) => _run(() async {
        await _dio.post<dynamic>('/notifications/device-token/remove', data: {'token': token});
      });

  /// Asks the server for permission to upload these photos later, after End (they were captured while the session was active).
  Future<void> createUploadIntents(String siteId, List<String> clientIds) => _run(() async {
        await _dio.post<dynamic>('/recce/shops/$siteId/upload-intents', data: {'clientIds': clientIds});
      });

  /// The shop's contact state, the hold reasons and the full attempt history.
  Future<ShopContactView> shopContact(String siteId) => _run(() async => ShopContactView.fromJson(_data(await _dio.get<dynamic>('/recce/shops/$siteId/contact'))));

  /// Records one contact attempt. [idempotencyKey] stays the same for every retry of the same answer, so a lost response never
  /// creates a second attempt; [expectedAttemptCount] makes an answer from an out-of-date screen fail (409) instead of overwriting.
  Future<ShopContactView> submitContactAttempt(
    String siteId, {
    required String idempotencyKey,
    required bool attended,
    required int expectedAttemptCount,
    String? reasonCode,
    String remarks = '',
    List<LocalBillFile> voice = const [],
    void Function(double)? onProgress,
  }) =>
      _run(() async {
        final form = FormData();
        form.fields.add(MapEntry('meta', jsonEncode({
          'idempotencyKey': idempotencyKey,
          'attended': attended,
          'expectedAttemptCount': expectedAttemptCount,
          'reasonCode': ?reasonCode,
          'remarks': remarks.trim(),
        })));
        for (final v in voice) {
          form.files.add(MapEntry('voice', await MultipartFile.fromFile(v.path, filename: v.name)));
        }
        return ShopContactView.fromJson(_data(await _dio.post<dynamic>(
          '/recce/shops/$siteId/contact-attempts',
          data: form,
          onSendProgress: (s, t) => onProgress?.call(t <= 0 ? 0 : s / t),
        )));
      });

  /// The audio of one voice note of a contact attempt (authorised download, never a public link).
  Future<Uint8List> contactVoice(String siteId, String attemptId, String fileId) => _run(() async {
        final r = await _dio.get<List<int>>('/recce/shops/$siteId/contact-attempts/$attemptId/voice/$fileId', options: Options(responseType: ResponseType.bytes));
        return Uint8List.fromList(r.data ?? const []);
      });

  /* ---- shop refusal with visit proof (own shops; the server checks contact, session, GPS and photo again) ---- */

  /// The refusal action state, the reasons and every refusal of the shop (no money).
  Future<ShopRefusalView> shopRefusal(String siteId) => _run(() async => ShopRefusalView.fromJson(_data(await _dio.get<dynamic>('/recce/shops/$siteId/refusal'))));

  /// Sends one refusal: the camera photo (`photo`), its own fresh GPS fix and times, the reason and optional voice notes. The same
  /// [idempotencyKey] on a retry returns the first result instead of creating a second refusal.
  Future<ShopRefusalView> submitRefusal(
    String siteId, {
    required String idempotencyKey,
    required String reasonCode,
    String remarks = '',
    required String photoPath,
    required double lat,
    required double lng,
    required double accuracy,
    required DateTime gpsAt,
    required DateTime capturedAt,
    List<LocalBillFile> voice = const [],
    void Function(double)? onProgress,
  }) =>
      _run(() async {
        final form = FormData();
        form.fields.add(MapEntry('meta', jsonEncode({
          'idempotencyKey': idempotencyKey,
          'reasonCode': reasonCode,
          'remarks': remarks.trim(),
          'photo': {
            'lat': lat,
            'lng': lng,
            'accuracy': accuracy,
            'gpsAt': gpsAt.toUtc().toIso8601String(),
            'capturedAt': capturedAt.toUtc().toIso8601String(),
            'source': 'CAMERA',
          },
        })));
        final ext = photoPath.toLowerCase().endsWith('.png') ? 'png' : 'jpg';
        form.files.add(MapEntry('photo', await MultipartFile.fromFile(photoPath, filename: 'refusal.$ext', contentType: DioMediaType('image', ext == 'png' ? 'png' : 'jpeg'))));
        for (final v in voice) {
          form.files.add(MapEntry('voice', await MultipartFile.fromFile(v.path, filename: v.name)));
        }
        return ShopRefusalView.fromJson(_data(await _dio.post<dynamic>(
          '/recce/shops/$siteId/refusal',
          data: form,
          onSendProgress: (s, t) => onProgress?.call(t <= 0 ? 0 : s / t),
        )));
      });

  /// One file (photo / voice note) of an own refusal (authorised download, never a public link).
  Future<Uint8List> refusalFile(String siteId, String refusalId, String fileId) => _run(() async {
        final r = await _dio.get<List<int>>('/recce/shops/$siteId/refusal/$refusalId/files/$fileId', options: Options(responseType: ResponseType.bytes));
        return Uint8List.fromList(r.data ?? const []);
      });

  /* ---- in-house daily bills (RECCE_EXECUTIVE only; the server refuses any other login) ---- */
  String _bills(String projectId) => '/recce/inhouse/projects/${Uri.encodeComponent(projectId)}/bills';

  /// This login's own bills of one project, newest first.
  Future<RecceBillList> bills(String projectId) => _run(() async => RecceBillList.fromJson(_data(await _dio.get<dynamic>(_bills(projectId)))));

  /// Sends several bills at once (one per row). Files go as `file_<rowKey>` / `voice_<rowKey>`; the same [idempotencyKey] on a retry
  /// returns the bills of the first call instead of creating new ones. Times come from the server.
  Future<List<RecceBill>> submitBills(String projectId, {required String idempotencyKey, required List<BillDraftRow> rows, required Map<String, int> paiseByKey}) =>
      _run(() async {
        final form = FormData();
        form.fields.add(MapEntry('meta', jsonEncode({
          'idempotencyKey': idempotencyKey,
          'bills': [
            for (final r in rows) {'key': r.key, 'amount': paiseToRupees(paiseByKey[r.key]!), 'description': r.description.trim()},
          ],
        })));
        for (final r in rows) {
          for (final f in r.files) {
            form.files.add(MapEntry('file_${r.key}', await MultipartFile.fromFile(f.path, filename: f.name)));
          }
          for (final v in r.voice) {
            form.files.add(MapEntry('voice_${r.key}', await MultipartFile.fromFile(v.path, filename: v.name)));
          }
        }
        final d = _data(await _dio.post<dynamic>(_bills(projectId), data: form));
        final list = d['bills'];
        return list is List ? [for (final b in list) if (b is Map) RecceBill.fromJson(Map<String, dynamic>.from(b))] : <RecceBill>[];
      });

  /// Edits / resubmits one bill (allowed while PENDING or REJECTED). Creates a new version on the server; [expectedVersion] makes a
  /// stale edit fail (409) instead of overwriting a newer one.
  Future<RecceBill> editBill(
    String projectId,
    String billId, {
    required int expectedVersion,
    required int paise,
    required String description,
    required List<String> keepFiles,
    required List<String> keepVoice,
    List<LocalBillFile> newFiles = const [],
    List<LocalBillFile> newVoice = const [],
  }) =>
      _run(() async {
        final form = FormData();
        form.fields.add(MapEntry('meta', jsonEncode({
          'expectedVersion': expectedVersion,
          'amount': paiseToRupees(paise),
          'description': description.trim(),
          'keepFiles': keepFiles,
          'keepVoice': keepVoice,
        })));
        for (final f in newFiles) {
          form.files.add(MapEntry('file', await MultipartFile.fromFile(f.path, filename: f.name)));
        }
        for (final v in newVoice) {
          form.files.add(MapEntry('voice', await MultipartFile.fromFile(v.path, filename: v.name)));
        }
        return RecceBill.fromJson(_data(await _dio.put<dynamic>('${_bills(projectId)}/${Uri.encodeComponent(billId)}', data: form)));
      });

  /// Bytes of one of this login's bill files (picture / PDF / voice note).
  Future<Uint8List> billFile(String projectId, String billId, String fileId) => _run(() async {
        final r = await _dio.get<List<int>>(
          '${_bills(projectId)}/${Uri.encodeComponent(billId)}/files/${Uri.encodeComponent(fileId)}',
          options: Options(responseType: ResponseType.bytes),
        );
        return Uint8List.fromList(r.data ?? const []);
      });

  /* ---- in-house cash returns (RECCE_EXECUTIVE only; the server refuses any other login) ---- */
  String _returns(String projectId) => '/recce/inhouse/projects/${Uri.encodeComponent(projectId)}/returns';

  /// This login's own cash returns of one project, newest first, with what can still be returned.
  Future<RecceReturnList> returns(String projectId) => _run(() async => RecceReturnList.fromJson(_data(await _dio.get<dynamic>(_returns(projectId)))));

  /// Sends several returns at once (one per row). Screenshots go as `file_<rowKey>`, voice notes as `voice_<rowKey>`; the same
  /// [idempotencyKey] on a retry returns the first result instead of creating new returns.
  Future<List<RecceReturn>> submitReturns(String projectId, {required String idempotencyKey, required List<BillDraftRow> rows, required Map<String, int> paiseByKey}) =>
      _run(() async {
        final form = FormData();
        form.fields.add(MapEntry('meta', jsonEncode({
          'idempotencyKey': idempotencyKey,
          'returns': [
            for (final r in rows) {'key': r.key, 'amount': paiseToRupees(paiseByKey[r.key]!), 'description': r.description.trim()},
          ],
        })));
        for (final r in rows) {
          for (final f in r.files) {
            form.files.add(MapEntry('file_${r.key}', await MultipartFile.fromFile(f.path, filename: f.name)));
          }
          for (final v in r.voice) {
            form.files.add(MapEntry('voice_${r.key}', await MultipartFile.fromFile(v.path, filename: v.name)));
          }
        }
        final d = _data(await _dio.post<dynamic>(_returns(projectId), data: form));
        final list = d['returns'];
        return list is List ? [for (final b in list) if (b is Map) RecceReturn.fromJson(Map<String, dynamic>.from(b))] : <RecceReturn>[];
      });

  /// Edits / resubmits one return (PENDING or REJECTED only). A new version on the server; a stale [expectedVersion] fails (409).
  Future<RecceReturn> editReturn(
    String projectId,
    String returnId, {
    required int expectedVersion,
    required int paise,
    required String description,
    required List<String> keepFiles,
    required List<String> keepVoice,
    List<LocalBillFile> newFiles = const [],
    List<LocalBillFile> newVoice = const [],
  }) =>
      _run(() async {
        final form = FormData();
        form.fields.add(MapEntry('meta', jsonEncode({
          'expectedVersion': expectedVersion,
          'amount': paiseToRupees(paise),
          'description': description.trim(),
          'keepFiles': keepFiles,
          'keepVoice': keepVoice,
        })));
        for (final f in newFiles) {
          form.files.add(MapEntry('file', await MultipartFile.fromFile(f.path, filename: f.name)));
        }
        for (final v in newVoice) {
          form.files.add(MapEntry('voice', await MultipartFile.fromFile(v.path, filename: v.name)));
        }
        return RecceReturn.fromJson(_data(await _dio.put<dynamic>('${_returns(projectId)}/${Uri.encodeComponent(returnId)}', data: form)));
      });

  /// Bytes of one of this login's return files (screenshot / voice note).
  Future<Uint8List> returnFile(String projectId, String returnId, String fileId) => _run(() async {
        final r = await _dio.get<List<int>>(
          '${_returns(projectId)}/${Uri.encodeComponent(returnId)}/files/${Uri.encodeComponent(fileId)}',
          options: Options(responseType: ResponseType.bytes),
        );
        return Uint8List.fromList(r.data ?? const []);
      });

  /// The bell: the newest notifications and the unread total (`GET /notifications`).
  Future<NotificationFeed> notifications() => _run(() async => NotificationFeed.fromEnvelope((await _dio.get<dynamic>('/notifications')).data));

  Future<void> markNotificationRead(String id) => _run(() async {
        await _dio.post<dynamic>('/notifications/${Uri.encodeComponent(id)}/read', data: <String, dynamic>{});
      });

  Future<void> markAllNotificationsRead() => _run(() async {
        await _dio.post<dynamic>('/notifications/read', data: <String, dynamic>{});
      });

  /// Stores the final report PDF of submitted version [versionNo] (`PUT /recce/shops/:siteId/report`, multipart `file` + fields). The
  /// SERVER decides where it is kept (its storage setting); the phone never names a destination. Repeating it returns the stored record.
  Future<Map<String, dynamic>> uploadReport(String siteId, Uint8List pdf, {required int versionNo, String scope = 'SHOP', String lang = 'en'}) => _run(() async {
        final form = FormData.fromMap({
          'versionNo': '$versionNo',
          'scope': scope,
          'lang': lang,
          'file': MultipartFile.fromBytes(pdf, filename: 'report_v$versionNo.pdf', contentType: DioMediaType('application', 'pdf')),
        });
        return _data(await _dio.put<dynamic>('/recce/shops/$siteId/report', data: form));
      });

  /// The report PDFs the server already holds for this shop (checked before uploading again after a lost answer).
  Future<List<Map<String, dynamic>>> reports(String siteId) => _run(() async {
        final r = await _dio.get<dynamic>('/recce/shops/$siteId/reports');
        final d = r.data is Map ? (r.data as Map)['data'] : null;
        return [for (final e in (d is List ? d : const [])) if (e is Map) Map<String, dynamic>.from(e)];
      });

  /// The shop's optional sales manager details (`GET /recce/shops/:siteId/sales-manager`).
  Future<SalesManager> salesManager(String siteId) => _run(() async => SalesManager.fromJson(_data(await _dio.get<dynamic>('/recce/shops/$siteId/sales-manager'))));

  /// Saves only the given text fields (an omitted field keeps its value, an empty string clears it).
  Future<SalesManager> saveSalesManager(String siteId, {String? name, String? email, String? phone}) => _run(() async {
        final body = <String, dynamic>{'name': ?name, 'email': ?email, 'phone': ?phone};
        return SalesManager.fromJson(_data(await _dio.put<dynamic>('/recce/shops/$siteId/sales-manager', data: body)));
      });

  /// Stores or replaces the visiting card (multipart `file`). The server decides where it is kept.
  Future<SalesManager> uploadSalesCard(String siteId, Uint8List bytes, {String filename = 'card.jpg'}) => _run(() async {
        final png = bytes.length > 3 && bytes[0] == 0x89 && bytes[1] == 0x50;
        final form = FormData.fromMap({'file': MultipartFile.fromBytes(bytes, filename: filename, contentType: DioMediaType('image', png ? 'png' : 'jpeg'))});
        return SalesManager.fromJson(_data(await _dio.put<dynamic>('/recce/shops/$siteId/sales-manager/card', data: form)));
      });

  Future<SalesManager> removeSalesCard(String siteId) => _run(() async => SalesManager.fromJson(_data(await _dio.delete<dynamic>('/recce/shops/$siteId/sales-manager/card'))));

  /// The card picture (authenticated read; never a public link).
  Future<Uint8List> salesCardBytes(String siteId) => _run(() async {
        final r = await _dio.get<List<int>>('/recce/shops/$siteId/sales-manager/card', options: Options(responseType: ResponseType.bytes));
        return Uint8List.fromList(r.data ?? const <int>[]);
      });

  /// Submits a version. The same [idempotencyKey] returns the same version (never a second one).
  /// The server answers the shop detail, or `{duplicate, version, detail}`; both are handled.
  /// Sends only the corrected photos of boards sent back (`POST /recce/shops/:id/correction/submit`). The server refuses anything else.
  /// [unitKey] sends one board only (every rejected item of that board must be answered); null sends every answered board.
  Future<ShopDetail> submitCorrection(String siteId, {String? unitKey}) => _run(() async {
        final r = await _dio.post<dynamic>('/recce/shops/$siteId/correction/submit', data: {'unitKey': ?unitKey});
        return ShopDetail.fromJson(_data(r));
      });

  /// Saves the corrected measurement of one board whose rework asked for it (`PUT /recce/shops/:id/correction/measurement`).
  /// Only the fields the reviewer named are accepted by the server.
  Future<ShopDetail> saveCorrectionMeasurement(String siteId, String unitKey, {double? width, double? height, String? unit}) => _run(() async {
        final r = await _dio.put<dynamic>('/recce/shops/$siteId/correction/measurement', data: {'unitKey': unitKey, 'width': ?width, 'height': ?height, 'unit': ?unit});
        return ShopDetail.fromJson(_data(r));
      });

  Future<ShopDetail> submit(String siteId, String idempotencyKey, {String? notes}) => _run(() async {
        final r = await _dio.post<dynamic>(
          '/recce/shops/$siteId/submit',
          data: {'idempotencyKey': idempotencyKey, if (notes != null && notes.trim().isNotEmpty) 'notes': notes.trim()},
        );
        final data = _data(r);
        return ShopDetail.fromJson(data['detail'] is Map ? Map<String, dynamic>.from(data['detail'] as Map) : data);
      });
}

/// Idempotency key of one submit attempt: stable per shop and version, so a double tap or a retry never makes two versions.
String submitKey(String siteId, int currentVersion) => 'submit-$siteId-${currentVersion + 1}';
