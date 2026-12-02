import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/network/api_exception.dart';
import '../../../data/storage/media_storage.dart';
import '../../../data/storage/web_media.dart';
import '../bridge/board_details_codec.dart' show detailsSignature, maxFreehandPoints, thinPoints;
import 'photo_shrink.dart';
import 'recce_api.dart';
import 'recce_models.dart';
import 'upload_queue.dart' show deleteLocalCopy, uploadErrorRetryable;

/// The largest list of marks the server takes for one photo (256 KB of JSON, see `annotationBody` in the backend).
const markedAnnotationsMaxBytes = 256 * 1024;

/// What the server is sent as the marks of one photo: every mark as the phone writes it, a long freehand line thinned (the picture
/// itself keeps every point). When the list is still over the server's limit the freehand points are left out (the picture has them).
List<Json> markedAnnotationsJson(List<Json> marks) {
  List<Json> thin(bool points) => [
        for (final m in marks)
          {
            for (final e in m.entries)
              if (e.key != 'points' || points) e.key: e.value,
            if (points && m['points'] is List && (m['points'] as List).length > maxFreehandPoints * 2) 'points': thinPoints((m['points'] as List).cast<num>().map((n) => n.toDouble()).toList()),
          },
      ];
  final full = thin(true);
  return jsonEncode(full).length <= markedAnnotationsMaxBytes ? full : thin(false);
}

/// The text that tells whether the marks of a photo changed: the vector marks and the advanced markup, key order does not matter.
String marksSignature(List<Json> annotations, Json markup, {bool empty = false}) => empty ? '' : detailsSignature({'ann': annotations, 'mk': markup});

enum MarkedStatus { waiting, uploading, failed }

/// One marked copy on its way to the server. [serverId] is null while the photo itself is still uploading (the job waits for it).
class MarkedJob {
  MarkedJob({
    required this.siteId,
    required this.photoId,
    required this.signature,
    required this.annotations,
    this.path,
    this.bytes,
    this.serverId,
    this.clear = false,
    this.status = MarkedStatus.waiting,
    this.progress = 0,
    this.error,
    this.retryable = true,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  /// The photo as the screens know it (the phone's own id for a photo taken here).
  final String siteId;
  final String photoId;
  final String signature;
  final List<Json> annotations;

  /// The marked picture: a file of this phone (survives a restart) or, in a browser / without storage, bytes in memory.
  final String? path;
  final Uint8List? bytes;
  String? serverId;

  /// True = remove the marked copy (every mark was removed): no picture is sent.
  final bool clear;
  final DateTime createdAt;
  MarkedStatus status;
  double progress;
  String? error;
  bool retryable;

  String get key => markedKey(siteId, photoId);

  Json toJson() => {'siteId': siteId, 'photoId': photoId, 'sig': signature, 'ann': annotations, 'path': path, 'serverId': serverId, 'clear': clear, 'at': createdAt.toIso8601String()};

  static MarkedJob? fromJson(Json j) {
    try {
      return MarkedJob(
        siteId: j['siteId'] as String,
        photoId: j['photoId'] as String,
        signature: (j['sig'] as String?) ?? '',
        annotations: [for (final a in (j['ann'] as List? ?? const [])) Map<String, dynamic>.from(a as Map)],
        path: j['path'] as String?,
        serverId: j['serverId'] as String?,
        clear: j['clear'] == true,
        createdAt: DateTime.tryParse('${j['at'] ?? ''}'),
      );
    } catch (_) {
      return null;
    }
  }
}

String markedKey(String siteId, String photoId) => '$siteId|$photoId';

/// The state of the marked copy of one photo, for the Photos list.
enum MarkedView { none, waiting, uploading, failed }

/// Outbox for the marked (burned-in) copies of photos: at most [maxParallel] uploads at once, retry, saved on the phone so a copy made
/// without network (or when the app is closed) goes up later. A marked copy is sent ONCE per change: jobs are keyed by photo id and
/// the signature of its marks, so a screen that asks again for the same marks adds nothing. A newer change of the same photo replaces
/// the older waiting job (a running one finishes first, then the newer one goes). The original photo is never touched.
class MarkedCopyOutbox extends ChangeNotifier {
  MarkedCopyOutbox(
    this._api, {
    Future<SharedPreferences> Function()? prefs,
    bool autoRetry = true,
    Future<String?> Function(Uint8List bytes)? keep,
    Future<Uint8List?> Function(String path)? read,
    void Function(String path)? discard,
  })  : _prefs = prefs ?? SharedPreferences.getInstance,
        _keep = keep ?? _keepOnDevice,
        _read = read ?? _readFile,
        _discard = discard ?? _discardFile {
    if (autoRetry) _timer = Timer.periodic(const Duration(seconds: 30), (_) => retryFailedNow());
  }

  static const maxParallel = 2;
  static const _key = 'live_recce_marked_outbox_v1';
  static const _maxDone = 400;

  final RecceApi _api;
  final Future<SharedPreferences> Function() _prefs;
  final Future<String?> Function(Uint8List bytes) _keep;
  final Future<Uint8List?> Function(String path) _read;
  final void Function(String path) _discard;
  final Map<String, CancelToken> _tokens = {};
  final Set<String> _authRetried = {};
  final _saved = StreamController<String>.broadcast();
  Timer? _timer;
  var _jobs = <MarkedJob>[];

  /// Photo key -> signature of the marks the server last stored (an empty signature = the marked copy was removed).
  final Map<String, String> _done = {};
  var _disposed = false;

  /// Emits the siteId whenever the server stored (or removed) a marked copy of a photo of that shop (the screen reads the shop again).
  Stream<String> get saved => _saved.stream;

  List<MarkedJob> get jobs => List.unmodifiable(_jobs);
  List<MarkedJob> forShop(String siteId) => _jobs.where((j) => j.siteId == siteId).toList();
  int pendingCount(String siteId) => _jobs.where((j) => j.siteId == siteId).length;

  /// The last job of a photo that is still on its way (the newest one), or null.
  MarkedJob? jobOf(String siteId, String photoId) => _jobs.where((j) => j.key == markedKey(siteId, photoId)).lastOrNull;

  MarkedView viewOf(String siteId, String photoId) {
    final j = jobOf(siteId, photoId);
    if (j == null) return MarkedView.none;
    return switch (j.status) {
      MarkedStatus.waiting => MarkedView.waiting,
      MarkedStatus.uploading => MarkedView.uploading,
      MarkedStatus.failed => MarkedView.failed,
    };
  }

  /// The marks the server holds for [photoId] (null = nothing recorded on this phone).
  String? doneSignature(String siteId, String photoId) => _done[markedKey(siteId, photoId)];

  /// True when sending [signature] for this photo would change something: not already stored, not already on its way.
  bool needs(String siteId, String photoId, String signature) {
    final k = markedKey(siteId, photoId);
    final last = jobOf(siteId, photoId);
    // The newest job decides: A (running), then B (waiting), then A again must replace B, so it is not "already on its way".
    if (last != null && last.signature == signature) return false;
    final stored = _done[k];
    if (signature.isEmpty) {
      // Only a copy this phone stored before (or has waiting) can be removed.
      return (stored != null && stored.isNotEmpty) || (last != null && !last.clear);
    }
    return last != null || stored != signature;
  }

  /// The server already shows a marked copy of this photo and this phone has no record: take [signature] as stored (nothing is sent).
  void adopt(String siteId, String photoId, String signature) {
    final k = markedKey(siteId, photoId);
    if (_done.containsKey(k) || _jobs.any((j) => j.key == k)) return;
    _remember(k, signature);
    unawaited(_save());
  }

  Future<void> load() async {
    try {
      final raw = (await _prefs()).getString(_key);
      if (raw == null) return;
      final j = jsonDecode(raw) as Map;
      final done = j['done'];
      if (done is Map) {
        for (final e in done.entries) {
          _done.putIfAbsent(e.key.toString(), () => e.value.toString());
        }
      }
      final saved = <MarkedJob>[];
      for (final e in (j['jobs'] as List? ?? const [])) {
        final job = MarkedJob.fromJson(Map<String, dynamic>.from(e as Map));
        if (job == null) continue;
        if (!job.clear && (job.path == null || !await _exists(job.path!))) continue; // the picture is gone: the next change makes a new one
        saved.add(job);
      }
      _jobs = [...saved, ..._jobs.where((n) => !saved.any((s) => s.key == n.key && s.signature == n.signature))];
      _changed();
      _pump();
    } catch (_) {
      // storage unavailable: start with an empty outbox
    }
  }

  Future<bool> _exists(String path) async => isMemPath(path) ? getMem(path) != null : (!kIsWeb && File(path).existsSync());

  Future<void> _save() async {
    if (kIsWeb) return; // a browser keeps nothing between page loads
    try {
      await (await _prefs()).setString(_key, jsonEncode({'jobs': [for (final j in _jobs.where((j) => j.path != null || j.clear)) j.toJson()], 'done': _done}));
    } catch (_) {
      // best effort
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void _remember(String key, String signature) {
    _done.remove(key);
    _done[key] = signature;
    while (_done.length > _maxDone) {
      _done.remove(_done.keys.first);
    }
  }

  /// Puts the marked copy of one photo in the outbox. [bytes] is the finished picture (null when [clear]). Returns false when the
  /// same marks are already stored or on their way (nothing added).
  Future<bool> submit({
    required String siteId,
    required String photoId,
    required String signature,
    required List<Json> annotations,
    Uint8List? bytes,
    String? serverId,
  }) async {
    final clear = bytes == null;
    if (!needs(siteId, photoId, signature)) return false;
    final path = clear ? null : await _keep(bytes);
    final job = MarkedJob(
      siteId: siteId,
      photoId: photoId,
      signature: signature,
      annotations: annotations,
      path: path,
      bytes: path == null ? bytes : null,
      serverId: serverId,
      clear: clear,
    );
    // The newer change replaces every older job of this photo that has not started; a running one finishes first.
    final replaced = _jobs.where((j) => j.key == job.key && j.status != MarkedStatus.uploading).toList();
    for (final r in replaced) {
      if (r.path != null) _discard(r.path!);
    }
    _jobs = [..._jobs.where((j) => !replaced.contains(j)), job];
    unawaited(_save());
    _changed();
    _pump();
    return true;
  }

  /// Tells the outbox the server ids of the photos of [siteId] (local id -> server id) as of the last read of the shop. A job that was
  /// waiting for its photo to be stored can now go.
  void bind(String siteId, Map<String, String> serverIds) {
    var any = false;
    for (final j in _jobs.where((j) => j.siteId == siteId)) {
      final id = serverIds[j.photoId];
      if (id != null && j.serverId != id) {
        j.serverId = id;
        any = true;
      }
    }
    if (any) {
      unawaited(_save());
      _pump();
    }
  }

  /// A photo that is no longer on the shop (removed on the screen) takes its waiting jobs with it. A job younger than [grace] stays: the
  /// moment a photo finishes uploading it is on neither list (the queue forgot it, the shop was not read again yet).
  void retainOnly(String siteId, Set<String> photoIds, {Duration grace = const Duration(minutes: 2)}) {
    final limit = DateTime.now().subtract(grace);
    final gone = _jobs.where((j) => j.siteId == siteId && j.status != MarkedStatus.uploading && !photoIds.contains(j.photoId) && !j.createdAt.isAfter(limit)).toList();
    if (gone.isEmpty) return;
    for (final j in gone) {
      if (j.path != null) _discard(j.path!);
    }
    _jobs = _jobs.where((j) => !gone.contains(j)).toList();
    unawaited(_save());
    _changed();
  }

  /// A person's Retry.
  void retry(String siteId, String photoId) {
    final k = markedKey(siteId, photoId);
    _authRetried.remove(k);
    for (final j in _jobs.where((j) => j.key == k && j.status == MarkedStatus.failed)) {
      j.status = MarkedStatus.waiting;
      j.error = null;
    }
    _changed();
    _pump();
  }

  /// Forgets everything (sign out): running uploads are cancelled and every picture of this outbox is deleted.
  Future<void> clearAll() async {
    for (final t in _tokens.values) {
      t.cancel('signed out');
    }
    _tokens.clear();
    _authRetried.clear();
    final old = _jobs;
    _jobs = [];
    _done.clear();
    for (final j in old) {
      if (j.path != null) _discard(j.path!);
    }
    try {
      await (await _prefs()).remove(_key);
    } catch (_) {
      // best effort
    }
    _changed();
  }

  /// What the 30 s timer does, callable by a test without waiting.
  @visibleForTesting
  void retryFailedNow() {
    var any = false;
    for (final j in _jobs) {
      if (j.status == MarkedStatus.failed && j.retryable) {
        j.status = MarkedStatus.waiting;
        any = true;
      }
    }
    if (any) _changed();
    _pump();
  }

  void _pump() {
    if (_disposed) return;
    final running = _jobs.where((j) => j.status == MarkedStatus.uploading).toList();
    var free = maxParallel - running.length;
    for (final j in _jobs.where((j) => j.status == MarkedStatus.waiting && j.serverId != null).toList()) {
      if (free <= 0) break;
      // One photo is never sent twice at once: its newer job goes after the running one.
      if (_jobs.any((r) => r.key == j.key && r.status == MarkedStatus.uploading)) continue;
      // And always in the order they were made.
      if (_jobs.any((o) => o.key == j.key && _jobs.indexOf(o) < _jobs.indexOf(j) && o.status != MarkedStatus.failed)) continue;
      free--;
      j.status = MarkedStatus.uploading; // taken now, so a second pump in this turn cannot start it again
      unawaited(_run(j));
    }
  }

  void _finish(MarkedJob j, {required bool stored}) {
    _jobs = _jobs.where((x) => !identical(x, j)).toList();
    _authRetried.remove(j.key);
    if (stored) _remember(j.key, j.clear ? '' : j.signature);
    if (j.path != null) _discard(j.path!);
    unawaited(_save());
    _changed();
  }

  Future<void> _run(MarkedJob j) async {
    j.progress = 0;
    _changed();
    final token = CancelToken();
    _tokens[j.key] = token;
    try {
      Uint8List? picture;
      if (!j.clear) {
        picture = j.bytes ?? (j.path == null ? null : await _read(j.path!));
        if (picture == null) {
          _finish(j, stored: false); // the picture is gone from this phone: the next change of the marks makes a new one
          return;
        }
        picture = await shrinkPhoto(picture); // the server keeps at most 3 MB
      }
      await _api.annotatePhoto(
        j.siteId,
        j.serverId!,
        annotations: j.annotations,
        edited: picture,
        filename: picture == null ? 'marked.jpg' : 'marked.${photoExtension(picture)}',
        cancel: token,
        onProgress: (p) {
          j.progress = p;
          _changed();
        },
      );
      _finish(j, stored: true);
      if (!_saved.isClosed) _saved.add(j.siteId);
    } on ApiException catch (e) {
      if (!_jobs.any((x) => identical(x, j))) return; // cancelled meanwhile
      if (e.statusCode == 404 || e.statusCode == 409) {
        // The photo is gone from the server (deleted) or no longer a draft (submitted: its marks are part of the sent version).
        _finish(j, stored: true);
      } else if (e.statusCode == 401 && _authRetried.add(j.key)) {
        j.status = MarkedStatus.waiting; // the token was just refreshed: send once more right away
        j.error = null;
        _changed();
      } else {
        if (e.statusCode != 401) _authRetried.remove(j.key);
        j.status = MarkedStatus.failed;
        j.error = e.message;
        j.retryable = uploadErrorRetryable(e.statusCode);
        _changed();
      }
    } catch (_) {
      if (_jobs.any((x) => identical(x, j))) {
        j.status = MarkedStatus.failed;
        j.error = 'The marked copy could not be sent. Will retry.';
        _changed();
      }
    } finally {
      _tokens.remove(j.key);
      _pump();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _saved.close();
    super.dispose();
  }
}

/* ------------------------------------------------------------------ default file handling (phone / browser) */

Future<String?> _keepOnDevice(Uint8List bytes) async {
  try {
    final path = await MediaStorage().newFilePath('marked', 'jpg');
    if (isMemPath(path)) {
      putMem(path, bytes);
    } else {
      await File(path).writeAsBytes(bytes, flush: true);
    }
    return path;
  } catch (_) {
    return null; // no storage: the picture stays in memory for this run
  }
}

Future<Uint8List?> _readFile(String path) async {
  try {
    if (isMemPath(path)) return getMem(path);
    return await File(path).readAsBytes();
  } catch (_) {
    return null;
  }
}

void _discardFile(String path) {
  if (isMemPath(path)) {
    removeMem(path);
  } else {
    deleteLocalCopy(path);
  }
}
