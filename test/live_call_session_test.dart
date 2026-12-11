import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/features/live_recce/data/call_session_controller.dart';
import 'package:signage_recce/features/live_recce/data/call_session_models.dart';
import 'package:signage_recce/features/live_recce/data/native_recording_finder.dart';
import 'package:signage_recce/features/live_recce/data/native_recording_matcher.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/shop_contact_controller.dart';
import 'package:signage_recce/features/live_recce/presentation/shop_contact_section.dart';
import 'package:signage_recce/features/live_recce/presentation/call_flow.dart';
import 'package:signage_recce/l10n/app_localizations.dart';

class _Api extends RecceApi {
  _Api() : super(Dio());
  final created = <String>[];
  final outcomes = <Map<String, dynamic>>[];
  final uploads = <Map<String, Object?>>[];
  Object? createError;
  Object? outcomeError;
  Object? uploadError;
  int n = 0;

  bool native = false;
  final nativeUploads = <Map<String, Object?>>[];

  @override
  Future<CallConfig> callConfig() async => CallConfig(consentVersion: 'v', consentEn: 'e', consentTa: 't', maxVoiceSeconds: 300, nativeDetectionEnabled: native);

  @override
  Future<void> uploadCallNativeRecording(String sessionId, {required String path, required String name, required String idempotencyKey, required int seconds, required String sha256, required List<String> signals}) async {
    nativeUploads.add({'id': sessionId, 'name': name, 'signals': signals, 'seconds': seconds});
  }

  @override
  Future<CallSessionInfo> createCallSession(String siteId, {required String idempotencyKey, required String consentVersion}) async {
    if (createError != null) throw createError!;
    created.add(siteId);
    return CallSessionInfo(id: 'sess${++n}', siteId: siteId, projectCode: 'P-1', projectName: 'Diwali', shopName: 'Iruvar', siteCode: 'S1', phoneMasked: '98XXXXXX10', startedAt: DateTime(2026, 12, 11, 10));
  }

  @override
  Future<void> saveCallOutcome(String sessionId, Map<String, dynamic> body) async {
    if (outcomeError != null) throw outcomeError!;
    outcomes.add({'id': sessionId, ...body});
  }

  @override
  Future<void> uploadCallVoiceSummary(String sessionId, {required String path, required String name, required String idempotencyKey, required int seconds, required String sha256, void Function(double)? onProgress}) async {
    if (uploadError != null) throw uploadError!;
    uploads.add({'id': sessionId, 'key': idempotencyKey, 'seconds': seconds, 'sha': sha256, 'existedWhenSent': File(path).existsSync()});
  }
}

Widget _wrap(Widget home) => MaterialApp(theme: AppTheme.light(), supportedLocales: AppLocalizations.supportedLocales, localizationsDelegates: AppLocalizations.localizationsDelegates, home: home);

Future<CallSessionController> _calls(_Api api, {String? user = 'u1'}) async {
  SharedPreferences.setMockInitialValues({});
  var k = 0;
  final c = CallSessionController(api, userId: () => user, autoRetry: false, newKey: () => 'key-${++k}', checksum: (p) async => File(p).existsSync() ? 'a' * 64 : null);
  await c.load();
  return c;
}

File _audio() {
  final f = File('${Directory.systemTemp.createTempSync('callvoice').path}/voice-summary-1.m4a');
  f.writeAsBytesSync(List.filled(2048, 1));
  return f;
}

void main() {
  callFlowTests();
  nativeTests();
  group('call session controller', () {
    test('creates the session before dialing, keeps ONE open session per shop on repeated taps, and remembers it', () async {
      final api = _Api();
      final c = await _calls(api);
      final a = await c.beginCall('shop1');
      final b = await c.beginCall('shop1');
      expect(a!.id, 'sess1');
      expect(b!.id, 'sess1');
      expect(api.created, ['shop1']);
      expect(c.activeFor('shop1')?.id, 'sess1');
      expect(c.activeFor('shop2'), isNull);
      // Restart: the unfinished call is restored from the phone.
      final again = CallSessionController(api, prefs: SharedPreferences.getInstance, userId: () => 'u1', autoRetry: false);
      await again.load();
      expect(again.activeFor('shop1')?.id, 'sess1');
      expect(again.activeFor('shop1')?.phoneMasked, '98XXXXXX10'); // only the masked number is ever kept
      // Another login on the same phone never sees it.
      final other = CallSessionController(api, prefs: SharedPreferences.getInstance, userId: () => 'u2', autoRetry: false);
      await other.load();
      expect(other.activeFor('shop1'), isNull);
    });

    test('no network / feature off: no session, the call is still allowed (null, never throws)', () async {
      final api = _Api()..createError = const ApiException(code: ApiException.networkCode, message: 'down');
      final c = await _calls(api);
      expect(await c.beginCall('shop1'), isNull);
      expect(c.activeFor('shop1'), isNull);
    });

    test('answer + voice summary: sent in order, file deleted only after the server confirmed it', () async {
      final api = _Api();
      final c = await _calls(api);
      final s = (await c.beginCall('shop1'))!;
      final f = _audio();
      await c.saveAnswer(s, const CallOutcomeInput(outcome: 'ANSWERED', ownerAvailability: 'Tomorrow', reccePermission: true), voicePath: f.path, voiceSeconds: 42);
      await c.flush();
      expect(api.outcomes.single, containsPair('outcome', 'ANSWERED'));
      expect(api.outcomes.single, containsPair('reccePermission', true));
      expect(api.uploads.single, containsPair('seconds', 42));
      expect(api.uploads.single['existedWhenSent'], isTrue);
      expect(f.existsSync(), isFalse);
      expect(c.pendingFor('shop1'), isEmpty);
      expect(c.activeFor('shop1'), isNull);
    });

    test('offline: the answer waits, keeps the SAME idempotency key on retry, and the file stays until confirmed', () async {
      final api = _Api()..outcomeError = const ApiException(code: ApiException.networkCode, message: 'down');
      final c = await _calls(api);
      final s = (await c.beginCall('shop1'))!;
      final f = _audio();
      await c.saveAnswer(s, const CallOutcomeInput(outcome: 'ANSWERED'), voicePath: f.path, voiceSeconds: 10);
      await c.flush();
      var p = c.pendingFor('shop1').single;
      expect([p.status, p.retryable, f.existsSync()], [CallSyncStatus.failed, true, true]);
      api.outcomeError = null;
      api.uploadError = const ApiException(code: 'X', message: 'server', statusCode: 503);
      await c.retry(s.id);
      p = c.pendingFor('shop1').single;
      expect([p.outcomeSent, p.status, f.existsSync()], [true, CallSyncStatus.failed, true]);
      api.uploadError = null;
      await c.retry(s.id);
      expect(c.pendingFor('shop1'), isEmpty);
      expect(api.outcomes.length, 1); // the outcome is not sent twice
      expect(api.uploads.single['key'], p.voiceKey);
      expect(f.existsSync(), isFalse);
    });

    test('survives a restart: a saved answer is sent by the next session; another login never sends it; a permanent refusal waits for the person', () async {
      final api = _Api()..outcomeError = const ApiException(code: ApiException.networkCode, message: 'down');
      final c = await _calls(api);
      final s = (await c.beginCall('shop1'))!;
      await c.saveAnswer(s, const CallOutcomeInput(outcome: 'NOT_ANSWERED'));
      await c.flush();
      api.outcomeError = null;
      final other = CallSessionController(api, prefs: SharedPreferences.getInstance, userId: () => 'u2', autoRetry: false);
      await other.load();
      await other.flush();
      expect(api.outcomes, isEmpty);
      final again = CallSessionController(api, prefs: SharedPreferences.getInstance, userId: () => 'u1', autoRetry: false);
      await again.load();
      await again.flush();
      expect(api.outcomes.single, containsPair('outcome', 'NOT_ANSWERED'));
      expect(again.pendingFor('shop1'), isEmpty);
      // 404 (assignment removed): not retried by itself.
      final api2 = _Api()..outcomeError = const ApiException(code: 'NOT_FOUND', message: 'gone', statusCode: 404);
      final d = await _calls(api2);
      final s2 = (await d.beginCall('shop9'))!;
      await d.saveAnswer(s2, const CallOutcomeInput(outcome: 'BUSY'));
      await d.flush();
      expect(d.pendingFor('shop9').single.retryable, isFalse);
    });

    test('an empty / missing voice file is refused before anything is queued', () async {
      final api = _Api();
      final c = await _calls(api);
      final s = (await c.beginCall('shop1'))!;
      await expectLater(c.saveAnswer(s, const CallOutcomeInput(outcome: 'ANSWERED'), voicePath: '/no/such/file.m4a', voiceSeconds: 5), throwsA(isA<ApiException>()));
      expect(c.pendingFor('shop1'), isEmpty);
    });

    test('outcome JSON: details only for answered / reschedule; visit date as a plain date', () {
      final a = CallOutcomeInput(outcome: 'BUSY', ownerAvailability: 'x', reccePermission: true, preferredVisitDate: DateTime(2026, 12, 20)).toJson();
      expect(a.keys, ['outcome']);
      final b = CallOutcomeInput(outcome: 'RESCHEDULE_REQUESTED', ownerAvailability: ' Monday ', reccePermission: false, preferredVisitDate: DateTime(2026, 12, 20), preferredVisitTime: '10:30', notes: ' n ').toJson();
      expect(b, {'outcome': 'RESCHEDULE_REQUESTED', 'ownerAvailability': 'Monday', 'reccePermission': false, 'preferredVisitDate': '2026-12-20', 'preferredVisitTime': '10:30', 'notes': 'n'});
    });
  });

  group('call UI', () {
    testWidgets('notice shows the configured wording and Cancel does not continue', (t) async {
      bool? result;
      await t.pumpWidget(_wrap(Builder(builder: (c) => TextButton(onPressed: () async => result = await confirmCallNotice(c, CallConfig.fallback), child: const Text('go')))));
      await t.tap(find.text('go'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('call-notice-text')), findsOneWidget);
      expect(find.textContaining('may be recorded'), findsOneWidget);
      await t.tap(find.text('Cancel'));
      await t.pumpAndSettle();
      expect(result, isFalse);
    });

    testWidgets('post-call sheet: outcome required; details + voice summary only for answered; unanswered saves with no summary', (t) async {
      final api = _Api();
      final c = await _calls(api);
      final s = (await c.beginCall('shop1'))!;
      await t.pumpWidget(_wrap(Builder(builder: (ctx) => TextButton(onPressed: () => showPostCallSheet(ctx, c, s), child: const Text('open')))));
      await t.tap(find.text('open'));
      await t.pumpAndSettle();
      expect(find.text('98XXXXXX10'), findsOneWidget);
      expect(find.text('sess1'), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('call-save'))).onPressed, isNull);
      expect(find.byKey(const ValueKey('voice-start'), skipOffstage: false), findsNothing);
      await t.tap(find.byKey(const ValueKey('call-outcome')));
      await t.pumpAndSettle();
      await t.tap(find.text('Owner answered').last);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('call-summary-note'), skipOffstage: false), findsOneWidget);
      expect(find.byKey(const ValueKey('voice-start'), skipOffstage: false), findsOneWidget);
      expect(find.byKey(const ValueKey('call-perm-yes'), skipOffstage: false), findsOneWidget);
      // An answered call cannot be saved without the voice summary (or, later, the phone's own recording).
      expect(find.byKey(const ValueKey('call-summary-required'), skipOffstage: false), findsOneWidget);
      expect(t.widget<FilledButton>(find.byKey(const ValueKey('call-save'), skipOffstage: false)).onPressed, isNull);
      await t.tap(find.byKey(const ValueKey('call-outcome')));
      await t.pumpAndSettle();
      await t.tap(find.text('Busy').last);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('voice-start'), skipOffstage: false), findsNothing);
      expect(find.byKey(const ValueKey('call-perm-yes'), skipOffstage: false), findsNothing);
      await t.ensureVisible(find.byKey(const ValueKey('call-save')));
      await t.tap(find.byKey(const ValueKey('call-save')));
      await t.pumpAndSettle();
      expect(api.outcomes.single, containsPair('outcome', 'BUSY'));
      expect(find.byKey(const ValueKey('post-call-sheet')), findsNothing);
    });
  });
}

class _ContactApi extends _Api {
  @override
  Future<ShopContactView> shopContact(String siteId) async => ShopContactView.fromJson({
        'contact': {'status': 'CONTACT_PENDING', 'required': true, 'locked': true, 'canRetry': false, 'attemptCount': 0},
        'reasons': [
          {'code': 'NO_ANSWER', 'label': 'Shop owner did not attend the call'}
        ],
        'history': <Object>[],
      });
}

class _Source extends NativeRecordingSource {
  _Source(this.files, {this.folder = true, this.auto = false});
  bool auto;
  String? lastTail;

  @override
  Future<bool> autoGranted() async => auto;
  @override
  Future<bool> requestAuto() async => auto = true;
  @override
  Future<List<NativeCandidate>> autoCandidates(DateTime from, DateTime to, String phoneTail) async {
    lastTail = phoneTail;
    return candidates(from, to);
  }

  final Map<NativeCandidate, int> files; // candidate -> length in seconds
  bool folder;
  final copies = <String>[];

  @override
  Future<bool> hasFolder() async => folder;
  @override
  Future<bool> pickFolder() async => folder = true;
  @override
  Future<List<NativeCandidate>> candidates(DateTime from, DateTime to) async => [for (final c in files.keys) if (!c.modifiedAt.isBefore(from) && !c.modifiedAt.isAfter(to)) c];
  @override
  Future<String?> copyToCache(NativeCandidate c) async {
    final f = File('${Directory.systemTemp.createTempSync('nat').path}/${c.name}')..writeAsBytesSync(List.filled(2048, 2));
    copies.add(f.path);
    return f.path;
  }

  @override
  Future<int?> durationSeconds(String path) async => files.entries.firstWhere((e) => path.endsWith(e.key.name)).value;
}

void nativeTests() {
  group('native call recording detection (server switch)', () {
    final start = DateTime(2026, 12, 11, 10, 0);
    final end = DateTime(2026, 12, 11, 10, 2);
    final session = CallSessionInfo(id: 'sess1', siteId: 's1', projectCode: 'P', projectName: 'N', shopName: 'S', siteCode: 'S1', phoneMasked: '98XX', startedAt: start);
    Future<CallSessionController> make(_Api api, _Source src) async {
      SharedPreferences.setMockInitialValues({});
      final c = CallSessionController(api, userId: () => 'u1', autoRetry: false, native: src, detectDelays: const [Duration.zero], checksum: (p) async => 'b' * 64);
      await c.loadConfig();
      return c;
    }

    test('off by default: nothing is read or uploaded', () async {
      final api = _Api();
      final src = _Source({NativeCandidate(uri: 'u1', name: 'Call.m4a', modifiedAt: end, size: 9): 118});
      final c = await make(api, src);
      expect(await c.detectNative(session, end), NativeDetectResult.off);
      expect(api.nativeUploads, isEmpty);
      expect(src.copies, isEmpty);
    });

    test('no chosen folder: asks for it, reads nothing', () async {
      final api = _Api()..native = true;
      final c = await make(api, _Source({}, folder: false));
      expect(await c.detectNative(session, end), NativeDetectResult.needsFolder);
    });

    test('a matching recording is uploaded once with its signals; personal audio next to it is dropped and its copy deleted', () async {
      final api = _Api()..native = true;
      final mine = NativeCandidate(uri: 'u1', name: 'Call_9876.m4a', modifiedAt: end, size: 9);
      final other = NativeCandidate(uri: 'u2', name: 'memo.m4a', modifiedAt: start.add(const Duration(seconds: 30)), size: 9);
      final src = _Source({mine: 118, other: 12});
      final c = await make(api, src);
      expect(await c.detectNative(session, end), NativeDetectResult.uploaded);
      expect(api.nativeUploads.single['name'], 'Call_9876.m4a');
      expect((api.nativeUploads.single['signals'] as List).length, greaterThanOrEqualTo(3));
      expect(src.copies.where((p) => File(p).existsSync()), isEmpty);
    });

    test('automatic search: no folder needed once the permission is held; the shop number tail is passed; length comes from the media index', () async {
      final api = _Api()..native = true;
      final mine = NativeCandidate(uri: 'u1', name: 'Call_x.m4a', modifiedAt: end, size: 9, durationSeconds: 119, folder: 'Recordings/Call/');
      final src = _Source({mine: 0}, folder: false, auto: true);
      final c = await make(api, src);
      expect(await c.detectNative(session, end, phoneDigits: '+91 98765 43210'), NativeDetectResult.uploaded);
      expect(src.lastTail, '543210');
      expect(api.nativeUploads.single['seconds'], 119);
      // Without the permission and without a folder it asks for one of them.
      final none = await make(api, _Source({}, folder: false));
      expect(await none.detectNative(session, end), NativeDetectResult.needsFolder);
    });

    test('nothing matches: no upload (voice summary stays the fallback); unsupported format is ignored', () async {
      final api = _Api()..native = true;
      final wrongLength = NativeCandidate(uri: 'u1', name: 'x.m4a', modifiedAt: end, size: 9);
      final amr = NativeCandidate(uri: 'u2', name: 'y.amr', modifiedAt: end, size: 9);
      final c = await make(api, _Source({wrongLength: 20, amr: 118}));
      expect(await c.detectNative(session, end), NativeDetectResult.noMatch);
      expect(api.nativeUploads, isEmpty);
      final none = await make(api, _Source({}));
      expect(await none.detectNative(session, end), NativeDetectResult.notFound);
    });
  });
}

void callFlowTests() {
  group('Call Shop Owner button (card)', () {
    testWidgets('notice -> session -> dialer -> back from the dialer opens the post-call sheet by itself', (t) async {
      final api = _ContactApi();
      final calls = await _calls(api);
      final c = ShopContactController(api, 's1');
      await c.load();
      await t.pumpWidget(_wrap(Scaffold(body: SingleChildScrollView(child: ShopContactVerificationCard(phone: '9876543210', contact: c, onConfirmed: () async {}, calls: calls)))));
      await t.tap(find.byKey(const ValueKey('contact-call')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('call-notice')), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('call-notice-continue')));
      await t.pumpAndSettle();
      expect(api.created, ['s1']);
      expect(c.callSessionId, 'sess1');
      // The phone goes to the dialer and the person comes back.
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('post-call-sheet')), findsOneWidget);
      c.dispose();
    });

    testWidgets('after an app restart the unfinished call asks for its details again', (t) async {
      final api = _ContactApi();
      final calls = await _calls(api);
      await calls.beginCall('s1'); // saved on the phone, then the app was closed
      final again = CallSessionController(api, prefs: SharedPreferences.getInstance, userId: () => 'u1', autoRetry: false);
      await again.load();
      final c = ShopContactController(api, 's1');
      await c.load();
      await t.pumpWidget(_wrap(Scaffold(body: SingleChildScrollView(child: ShopContactVerificationCard(phone: '9876543210', contact: c, onConfirmed: () async {}, calls: again)))));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('post-call-sheet')), findsOneWidget);
      expect(c.callSessionId, 'sess1');
      c.dispose();
    });
  });
}
