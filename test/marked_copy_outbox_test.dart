import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/features/live_recce/data/marked_copy_outbox.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart' show Json;

/// The outbox of marked (burned-in) photo copies: one upload per change of the marks, retry, wait for the photo's server id, clear,
/// at most two at once, and it survives an app restart. Fake API only.

class _Call {
  _Call(this.siteId, this.photoId, this.annotations, this.edited, this.filename);
  final String siteId;
  final String photoId;
  final List<Map<String, dynamic>> annotations;
  final Uint8List? edited;
  final String filename;
}

class _FakeApi extends RecceApi {
  _FakeApi() : super(Dio());

  final calls = <_Call>[];

  /// Decides the answer of the n-th call (null = success). A test can also hold a call open with a [Completer].
  Future<void> Function(_Call call, int n)? script;

  @override
  Future<void> annotatePhoto(
    String siteId,
    String photoId, {
    required List<Json> annotations,
    Uint8List? edited,
    String filename = 'marked.jpg',
    void Function(double)? onProgress,
    CancelToken? cancel,
  }) async {
    final c = _Call(siteId, photoId, annotations, edited, filename);
    calls.add(c);
    await script?.call(c, calls.length);
  }
}

final _jpeg = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0, 1, 2, 3, 4]);
final _png = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 1, 2, 3, 4, 5]);
final _marks = [
  {'id': 'a1', 'type': 'rectangle', 'x': 1.0, 'y': 2.0, 'color': 4294901760}
];

MarkedCopyOutbox _outbox(_FakeApi api, {Future<String?> Function(Uint8List)? keep}) =>
    MarkedCopyOutbox(api, autoRetry: false, keep: keep ?? (_) async => null, discard: (_) {});

Future<void> _settle() => Future<void>.delayed(Duration.zero);

/// Real file reads take more than a turn: waits (at most 5 s) until [done].
Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 500 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<bool> _send(MarkedCopyOutbox o, String photo, String sig, {String site = 's1', String? serverId = 'srv', Uint8List? bytes, List<Map<String, dynamic>>? marks}) =>
    o.submit(siteId: site, photoId: photo, signature: sig, annotations: marks ?? _marks, bytes: bytes ?? _jpeg, serverId: serverId);

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  group('upload', () {
    test('sends the marked picture and the marks to the photo, then forgets the job and tells the shop', () async {
      final api = _FakeApi();
      final o = _outbox(api);
      final saved = <String>[];
      o.saved.listen(saved.add);
      expect(await _send(o, 'p1', 'sig-1', serverId: 'srv-1'), isTrue);
      await _settle();
      expect(api.calls, hasLength(1));
      expect(api.calls.single.siteId, 's1');
      expect(api.calls.single.photoId, 'srv-1');
      expect(api.calls.single.annotations, _marks);
      expect(api.calls.single.edited, _jpeg);
      expect(api.calls.single.filename, 'marked.jpg');
      expect(o.jobs, isEmpty);
      expect(o.doneSignature('s1', 'p1'), 'sig-1');
      expect(saved, ['s1']);
      o.dispose();
    });

    test('the file name follows what the picture really is', () async {
      final api = _FakeApi();
      final o = _outbox(api);
      await _send(o, 'p1', 'x', bytes: _png);
      await _settle();
      expect(api.calls.single.filename, 'marked.png');
      o.dispose();
    });

    test('the same marks are uploaded once: not again while on their way, not after they are stored', () async {
      final gate = Completer<void>();
      final api = _FakeApi()..script = (_, _) => gate.future;
      final o = _outbox(api);
      expect(await _send(o, 'p1', 'A'), isTrue);
      await _settle();
      expect(await _send(o, 'p1', 'A'), isFalse); // running
      gate.complete();
      await _settle();
      expect(await _send(o, 'p1', 'A'), isFalse); // stored
      expect(api.calls, hasLength(1));
      expect(await _send(o, 'p1', 'B'), isTrue); // a new change goes
      await _settle();
      expect(api.calls, hasLength(2));
      o.dispose();
    });

    test('a photo that is still uploading waits for its server id, then goes', () async {
      final api = _FakeApi();
      final o = _outbox(api);
      await _send(o, 'local-1', 'A', serverId: null);
      await _settle();
      expect(api.calls, isEmpty);
      expect(o.viewOf('s1', 'local-1'), MarkedView.waiting);
      o.bind('s1', {'other': 'x'}); // another photo: nothing happens
      await _settle();
      expect(api.calls, isEmpty);
      o.bind('s1', {'local-1': 'srv-9'});
      await _settle();
      expect(api.calls.single.photoId, 'srv-9');
      expect(o.jobs, isEmpty);
      o.dispose();
    });

    test('a newer change replaces the waiting one; a running one finishes first, then the newer goes (never two at once for a photo)', () async {
      final gate = Completer<void>();
      final api = _FakeApi()..script = (c, n) => n == 1 ? gate.future : Future<void>.value();
      final o = _outbox(api);
      await _send(o, 'p1', 'A', marks: [
        {'type': 'text', 'x': 1.0}
      ]);
      await _settle();
      await _send(o, 'p1', 'B');
      await _send(o, 'p1', 'C'); // replaces B before it ever started
      await _settle();
      expect(api.calls, hasLength(1), reason: 'the second change waits for the first');
      expect(o.jobs.map((j) => j.signature), ['A', 'C']);
      gate.complete();
      await _settle();
      await _settle();
      expect(api.calls.map((c) => c.annotations.first['type']), ['text', 'rectangle']);
      expect(o.doneSignature('s1', 'p1'), 'C');
      o.dispose();
    });

    test('A running, B waiting, then A again: the newest job decides, so A replaces B', () async {
      final gate = Completer<void>();
      final api = _FakeApi()..script = (_, n) => n == 1 ? gate.future : Future<void>.value();
      final o = _outbox(api);
      await _send(o, 'p1', 'A');
      await _settle();
      await _send(o, 'p1', 'B');
      expect(await _send(o, 'p1', 'A'), isTrue);
      expect(o.jobs.map((j) => j.signature), ['A', 'A']);
      gate.complete();
      await _settle();
      await _settle();
      expect(o.doneSignature('s1', 'p1'), 'A');
      o.dispose();
    });

    test('at most two uploads run at once', () async {
      final gates = <Completer<void>>[];
      final api = _FakeApi()
        ..script = (_, _) {
          final g = Completer<void>();
          gates.add(g);
          return g.future;
        };
      final o = _outbox(api);
      for (var i = 0; i < 5; i++) {
        await _send(o, 'p$i', 'A');
      }
      await _settle();
      expect(MarkedCopyOutbox.maxParallel, 2);
      expect(api.calls, hasLength(2));
      gates[0].complete();
      await _settle();
      await _settle();
      expect(api.calls, hasLength(3));
      for (final g in gates) {
        if (!g.isCompleted) g.complete();
      }
      for (var i = 0; i < 6; i++) {
        await _settle();
        for (final g in gates) {
          if (!g.isCompleted) g.complete();
        }
      }
      expect(api.calls, hasLength(5));
      expect(o.jobs, isEmpty);
      o.dispose();
    });
  });

  group('clear', () {
    test('removing every mark of a photo whose marked copy is stored sends a clear (no picture, no marks)', () async {
      final api = _FakeApi();
      final o = _outbox(api);
      await _send(o, 'p1', 'A');
      await _settle();
      expect(o.needs('s1', 'p1', ''), isTrue);
      expect(await o.submit(siteId: 's1', photoId: 'p1', signature: '', annotations: const [], serverId: 'srv'), isTrue);
      await _settle();
      expect(api.calls.last.edited, isNull);
      expect(api.calls.last.annotations, isEmpty);
      expect(o.doneSignature('s1', 'p1'), '');
      expect(o.needs('s1', 'p1', ''), isFalse, reason: 'cleared once is cleared');
      o.dispose();
    });

    test('a photo that never had a marked copy sends nothing when it has no marks', () async {
      final o = _outbox(_FakeApi());
      expect(o.needs('s1', 'fresh', ''), isFalse);
      expect(await o.submit(siteId: 's1', photoId: 'fresh', signature: '', annotations: const [], serverId: 'srv'), isFalse);
      o.dispose();
    });

    test('marks drawn and removed before anything was sent: the waiting copy is dropped and the server is told to hold none', () async {
      final api = _FakeApi();
      final o = _outbox(api);
      await _send(o, 'local-1', 'A', serverId: null); // waits for the photo
      expect(o.needs('s1', 'local-1', ''), isTrue);
      await o.submit(siteId: 's1', photoId: 'local-1', signature: '', annotations: const [], serverId: null);
      expect(o.jobs.single.clear, isTrue); // the stale picture is gone, only the clear is left
      o.bind('s1', {'local-1': 'srv'});
      await _settle();
      expect(api.calls.single.edited, isNull);
      o.dispose();
    });
  });

  group('failure and retry', () {
    test('a network failure stays listed, retries by itself and then goes', () async {
      final api = _FakeApi()..script = (_, n) async => n == 1 ? throw const ApiException(code: 'NETWORK', message: 'No connection') : null;
      final o = _outbox(api);
      await _send(o, 'p1', 'A');
      await _settle();
      expect(o.viewOf('s1', 'p1'), MarkedView.failed);
      expect(o.jobOf('s1', 'p1')!.error, 'No connection');
      expect(o.jobOf('s1', 'p1')!.retryable, isTrue);
      o.retryFailedNow(); // what the 30 s timer does
      await _settle();
      await _settle();
      expect(api.calls, hasLength(2));
      expect(o.jobs, isEmpty);
      expect(o.doneSignature('s1', 'p1'), 'A');
      o.dispose();
    });

    test('a refused picture (422) waits for the person; Retry sends it again', () async {
      final api = _FakeApi()..script = (_, n) async => n == 1 ? throw const ApiException(code: 'VALIDATION', message: 'Bad marks', statusCode: 422) : null;
      final o = _outbox(api);
      await _send(o, 'p1', 'A');
      await _settle();
      expect(o.jobOf('s1', 'p1')!.retryable, isFalse);
      o.retryFailedNow();
      await _settle();
      expect(api.calls, hasLength(1), reason: 'the timer does not repeat a refusal');
      o.retry('s1', 'p1');
      await _settle();
      await _settle();
      expect(api.calls, hasLength(2));
      expect(o.jobs, isEmpty);
      o.dispose();
    });

    test('a 5xx retries by itself', () async {
      final api = _FakeApi()..script = (_, n) async => n == 1 ? throw const ApiException(code: 'SERVER', message: 'Down', statusCode: 503) : null;
      final o = _outbox(api);
      await _send(o, 'p1', 'A');
      await _settle();
      expect(o.jobOf('s1', 'p1')!.retryable, isTrue);
      o.retryFailedNow();
      await _settle();
      await _settle();
      expect(o.jobs, isEmpty);
      o.dispose();
    });

    test('401: sent once more at once; a deleted photo (404) and a submitted one (409) are dropped quietly', () async {
      final api = _FakeApi()..script = (_, n) async => n == 1 ? throw const ApiException(code: 'AUTH', message: 'Expired', statusCode: 401) : null;
      final o = _outbox(api);
      await _send(o, 'p1', 'A');
      await _settle();
      await _settle();
      expect(api.calls, hasLength(2));
      expect(o.jobs, isEmpty);

      final gone = _FakeApi()..script = (_, _) async => throw const ApiException(code: 'NOT_FOUND', message: 'Photo not found', statusCode: 404);
      final o2 = _outbox(gone);
      await _send(o2, 'p1', 'A');
      await _settle();
      expect(o2.jobs, isEmpty);

      final locked = _FakeApi()..script = (_, _) async => throw const ApiException(code: 'CONFLICT', message: 'A submitted photo cannot be edited', statusCode: 409);
      final o3 = _outbox(locked);
      await _send(o3, 'p1', 'A');
      await _settle();
      expect(o3.jobs, isEmpty);
      expect(o3.needs('s1', 'p1', 'A'), isFalse, reason: 'it is not tried again and again');
      o.dispose();
      o2.dispose();
      o3.dispose();
    });
  });

  group('housekeeping', () {
    test('a photo taken off the shop takes its waiting job with it', () async {
      final api = _FakeApi();
      final o = _outbox(api);
      await _send(o, 'p1', 'A', serverId: null);
      await _send(o, 'p2', 'A', serverId: null);
      o.retainOnly('s1', {'p2'}); // both are younger than the grace time: a photo that just finished uploading is on no list for a moment
      expect(o.jobs, hasLength(2));
      o.retainOnly('s1', {'p2'}, grace: Duration.zero);
      expect(o.jobs.map((j) => j.photoId), ['p2']);
      o.dispose();
    });

    test('the server already holds a marked copy and this phone has no record: it is adopted, nothing is sent', () async {
      final o = _outbox(_FakeApi());
      o.adopt('s1', 'p1', 'A');
      expect(o.needs('s1', 'p1', 'A'), isFalse);
      expect(o.needs('s1', 'p1', 'B'), isTrue);
      o.dispose();
    });

    test('clearAll forgets jobs and records (sign out)', () async {
      final api = _FakeApi();
      final o = _outbox(api);
      await _send(o, 'p1', 'A', serverId: null);
      o.adopt('s1', 'p2', 'Z');
      await o.clearAll();
      expect(o.jobs, isEmpty);
      expect(o.doneSignature('s1', 'p2'), isNull);
      o.dispose();
    });

    test('marks JSON: a long freehand line is thinned, the rest is kept; over the limit the points are left out', () {
      final line = {'id': 'f', 'type': 'freehand', 'color': 1, 'points': [for (var i = 0; i < 1000; i++) i.toDouble()]};
      final out = markedAnnotationsJson([line]).single;
      expect((out['points'] as List).length, lessThan(1000));
      expect(out['id'], 'f');
      final huge = [
        for (var i = 0; i < 150; i++) {'id': 'f$i', 'type': 'freehand', 'points': [for (var k = 0; k < 600; k++) k * 1.123456789]},
      ];
      final capped = markedAnnotationsJson(huge);
      expect(capped.every((m) => !m.containsKey('points')), isTrue);
      expect(capped.first['id'], 'f0');
    });

    test('signature ignores key order and 4 vs 4.0, and changes with the marks', () {
      expect(marksSignature([{'a': 1, 'b': 2.0}], {}), marksSignature([{'b': 2, 'a': 1.0}], {}));
      expect(marksSignature([{'a': 1}], {}), isNot(marksSignature([{'a': 2}], {})));
      expect(marksSignature([{'a': 1}], {'p': 1}), isNot(marksSignature([{'a': 1}], {})));
      expect(marksSignature(const [], const {}, empty: true), '');
    });
  });

  group('survives an app restart', () {
    test('a waiting copy on the phone goes up after the app is opened again; the record of stored marks stays', () async {
      final dir = await Directory.systemTemp.createTemp('marked_outbox_');
      addTearDown(() => dir.delete(recursive: true));
      var n = 0;
      Future<String?> keep(Uint8List b) async {
        final f = File('${dir.path}${Platform.pathSeparator}m${n++}.jpg');
        await f.writeAsBytes(b);
        return f.path;
      }

      final api1 = _FakeApi();
      final o1 = MarkedCopyOutbox(api1, autoRetry: false, keep: keep);
      await _send(o1, 'p-done', 'D');
      await _until(() => o1.jobs.isEmpty);
      await _send(o1, 'local-1', 'A', serverId: null); // the photo is not stored yet
      await _settle();
      expect(dir.listSync(), hasLength(1), reason: 'the stored one was deleted, the waiting one is kept');
      o1.dispose(); // the app is closed

      final api2 = _FakeApi();
      final o2 = MarkedCopyOutbox(api2, autoRetry: false, keep: keep);
      await o2.load();
      expect(o2.jobs.single.photoId, 'local-1');
      expect(o2.doneSignature('s1', 'p-done'), 'D');
      expect(o2.needs('s1', 'p-done', 'D'), isFalse);
      o2.bind('s1', {'local-1': 'srv-1'});
      await _until(() => o2.jobs.isEmpty);
      expect(api2.calls.single.photoId, 'srv-1');
      expect(api2.calls.single.edited, _jpeg);
      expect(o2.jobs, isEmpty);
      expect(dir.listSync(), isEmpty, reason: 'the phone copy is deleted once the server has it');
      o2.dispose();
    });

    test('a job whose picture is gone from the phone is not restored', () async {
      final dir = await Directory.systemTemp.createTemp('marked_outbox_');
      addTearDown(() => dir.delete(recursive: true));
      final api = _FakeApi();
      final o1 = MarkedCopyOutbox(api, autoRetry: false, keep: (b) async {
        final f = File('${dir.path}${Platform.pathSeparator}x.jpg');
        await f.writeAsBytes(b);
        return f.path;
      });
      await _send(o1, 'local-1', 'A', serverId: null);
      o1.dispose();
      for (final f in dir.listSync()) {
        f.deleteSync();
      }
      final o2 = MarkedCopyOutbox(_FakeApi(), autoRetry: false);
      await o2.load();
      expect(o2.jobs, isEmpty);
      o2.dispose();
    });
  });
}
