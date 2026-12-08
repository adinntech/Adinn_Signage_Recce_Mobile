import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/recce_return_models.dart';
import 'package:signage_recce/features/live_recce/data/recce_returns_controller.dart';
import 'package:signage_recce/features/live_recce/presentation/recce_returns_screen.dart';
import 'package:signage_recce/l10n/app_localizations.dart';

const _project = 'p0000000000000000000000a';

Map<String, dynamic> _ret(String id, {String status = 'PENDING', num amount = 120, int version = 1, String? reason, bool editable = true, bool resubmitted = false}) => {
      'id': id,
      'returnNo': 'RR-$id',
      'batchId': 'b1',
      'projectId': _project,
      'user': {'id': 'u1', 'name': 'Ravi'},
      'status': status,
      'resubmitted': resubmitted,
      'currentVersion': version,
      'amount': amount,
      'description': 'GPay to office',
      'files': [
        {'id': 'f1', 'name': 'paid.png', 'mimeType': 'image/png', 'size': 1000, 'kind': 'image'},
      ],
      'voice': <Object>[],
      'submittedAt': '2026-12-08T04:30:00.000Z',
      'lastSubmittedAt': '2026-12-08T04:30:00.000Z',
      'updatedAt': '2026-12-08T05:00:00.000Z',
      'editable': editable,
      'rejection': reason == null ? null : {'by': 'Ops Lead', 'at': '2026-12-08T06:00:00.000Z', 'reason': reason, 'version': version},
      'approval': status == 'RETURNED' ? {'by': 'Ops Lead', 'at': '2026-12-08T07:00:00.000Z', 'version': version} : null,
      'returnedAt': status == 'RETURNED' ? '2026-12-08T07:00:00.000Z' : null,
      'versions': [
        for (var v = 1; v <= version; v++)
          {'version': v, 'amount': amount, 'description': 'GPay to office', 'files': <Object>[], 'voice': <Object>[], 'submittedAt': '2026-12-08T04:30:00.000Z'},
      ],
      'events': [
        {'at': '2026-12-08T04:30:00.000Z', 'action': 'SUBMITTED', 'version': 1, 'amount': amount, 'reason': null, 'by': 'Ravi'},
        if (reason != null) {'at': '2026-12-08T06:00:00.000Z', 'action': 'REJECTED', 'version': version, 'amount': amount, 'reason': reason, 'by': 'Ops Lead'},
        if (status == 'RETURNED') {'at': '2026-12-08T07:00:00.000Z', 'action': 'RETURNED', 'version': version, 'amount': amount, 'reason': null, 'by': 'Ops Lead'},
      ],
    };

class _Api extends RecceApi {
  _Api() : super(Dio());

  List<Map<String, dynamic>> stored = [];
  String listProject = _project;
  num available = 300;
  Object? submitError;
  final submitKeys = <String>[];
  final submitPaise = <Map<String, int>>[];
  final edits = <Map<String, Object?>>[];
  var loads = 0;

  @override
  Future<RecceReturnList> returns(String projectId) async {
    loads++;
    return RecceReturnList.fromJson({
      'projectId': listProject,
      'summary': {
        'total': {'count': stored.length, 'amount': 0},
        'pending': {'count': stored.where((b) => b['status'] == 'PENDING').length, 'amount': 120},
        'returned': {'count': stored.where((b) => b['status'] == 'RETURNED').length, 'amount': 50},
        'rejected': {'count': stored.where((b) => b['status'] == 'REJECTED').length, 'amount': 80},
      },
      'availability': {'outstanding': 463.2, 'pendingBills': 100, 'pendingReturns': 63.2, 'available': available},
      'returns': stored,
    });
  }

  @override
  Future<List<RecceReturn>> submitReturns(String projectId, {required String idempotencyKey, required List<BillDraftRow> rows, required Map<String, int> paiseByKey}) async {
    submitKeys.add(idempotencyKey);
    submitPaise.add(Map.of(paiseByKey));
    if (submitError != null) throw submitError!;
    return const [];
  }

  @override
  Future<RecceReturn> editReturn(String projectId, String returnId,
      {required int expectedVersion,
      required int paise,
      required String description,
      required List<String> keepFiles,
      required List<String> keepVoice,
      List<LocalBillFile> newFiles = const [],
      List<LocalBillFile> newVoice = const []}) async {
    edits.add({'id': returnId, 'expectedVersion': expectedVersion, 'paise': paise, 'keepFiles': keepFiles});
    return RecceReturn.fromJson(_ret(returnId, version: expectedVersion + 1));
  }

  @override
  Future<Uint8List> returnFile(String projectId, String returnId, String fileId) async => Uint8List(0);
}

const _png = LocalBillFile(path: '/tmp/a.png', name: 'a.png');
const _pdf = LocalBillFile(path: '/tmp/b.pdf', name: 'b.pdf');

Widget _wrap(Widget home, {Locale? locale}) => MaterialApp(
      theme: AppTheme.light(),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: home,
    );

void main() {
  group('models', () {
    test('return parses status, paise, rejection, approval, versions and availability', () {
      final r = RecceReturn.fromJson(_ret('a', status: 'REJECTED', amount: 650.75, reason: 'No UTR', version: 2));
      expect(r.status, RecceReturnStatus.rejected);
      expect(r.paise, 65075);
      expect(r.rejectionReason, 'No UTR');
      expect(r.versions.length, 2);
      expect(returnStatusOf('POSTING'), RecceReturnStatus.posting);
      expect(returnStatusOf('X'), RecceReturnStatus.unknown);
      final l = RecceReturnList.fromJson({'projectId': _project, 'availability': {'outstanding': 463.2, 'available': 286.8}});
      expect(l.availability.outstandingPaise, 46320);
      expect(l.availability.availablePaise, 28680);
      expect(RecceReturnList.fromJson({'projectId': _project}).availability.availablePaise, isNull, reason: 'never 0 when not sent');
    });

    test('amount rules: same as bills, return wording', () {
      expect(parseReturnAmount('').error, 'Enter the return amount');
      expect(parseReturnAmount('10.555').error, 'Use at most 2 decimal places');
      expect(parseReturnAmount('0').error, 'The amount must be more than zero');
      expect(parseReturnAmount('186.80').paise, 18680);
    });

    test('project suspense parses the pending-return keys; absent on older servers', () {
      final p = ProjectSuspense.fromJson({'projectId': _project, 'pendingReturnAmount': 200, 'pendingReturnCount': 2});
      expect(p.pendingReturnPaise, 20000);
      expect(p.pendingReturnCount, 2);
      final old = ProjectSuspense.fromJson({'projectId': _project});
      expect(old.pendingReturnPaise, isNull);
      expect(old.pendingReturnCount, isNull);
    });
  });

  group('controller', () {
    test('three stable rows; screenshots are pictures only (no PDF), max 10, no duplicates', () {
      final c = RecceReturnsController(_Api(), _project, random: Random(1));
      expect(c.rows.length, 3);
      expect(c.rows.map((r) => r.key).toSet().length, 3);
      final k = c.rows.first.key;
      expect(c.addFiles(k, [_png, _pdf, _png]), ['b.pdf', 'a.png']);
      expect(c.rows.first.files.length, 1);
      c.addRow();
      expect(c.rows.length, 4);
      c.removeRow(k);
      expect(c.rows.any((r) => r.key == k), isFalse);
      c.dispose();
    });

    test('blank rows skipped; a filled row needs a screenshot and a valid amount', () async {
      final api = _Api();
      final c = RecceReturnsController(api, _project);
      c.setDescription(c.rows.first.key, 'cash');
      expect(await c.submit(), isFalse);
      expect(c.rowErrors[c.rows.first.key], containsAll(['Attach at least one payment screenshot', 'Enter the return amount']));
      expect(api.submitKeys, isEmpty);
      c.dispose();
    });

    test('total above the server available is stopped on the phone; the server value is used as sent', () async {
      final api = _Api()..available = 100;
      final c = RecceReturnsController(api, _project);
      await c.load();
      final k = c.rows.first.key;
      c.addFiles(k, [_png]);
      c.setAmount(k, '100.01');
      expect(c.totalExceedsAvailable, isTrue);
      expect(await c.submit(), isFalse);
      expect(c.submitError, 'The total is more than the amount you can return');
      c.setAmount(k, '100');
      expect(c.totalExceedsAvailable, isFalse);
      expect(await c.submit(), isTrue);
      expect(api.submitPaise.single, {k: 10000});
      c.dispose();
    });

    test('retry after a failure reuses the idempotency key and keeps the rows; a change makes a new key; success resets and refreshes', () async {
      final api = _Api()..submitError = const ApiException(code: 'NETWORK', message: 'Network error');
      var changed = 0;
      final c = RecceReturnsController(api, _project, onChanged: () => changed++);
      final k = c.rows.first.key;
      c.addFiles(k, [_png]);
      c.setAmount(k, '50');
      expect(await c.submit(), isFalse);
      expect(await c.submit(), isFalse);
      expect(api.submitKeys[0], api.submitKeys[1]);
      expect(c.rows.first.amount, '50', reason: 'entered data is kept');
      c.setAmount(k, '60');
      api.submitError = null;
      expect(await c.submit(), isTrue);
      expect(api.submitKeys[2], isNot(api.submitKeys[0]));
      expect(changed, 1);
      expect(c.rows.length, 3);
      expect(c.rows.every((r) => r.isBlank), isTrue);
      c.dispose();
    });

    test('edit: approved refused; sends expectedVersion; older server gets a clear message', () async {
      final api = _Api();
      final c = RecceReturnsController(api, _project);
      final approved = RecceReturn.fromJson(_ret('x', status: 'RETURNED', editable: false));
      expect(await c.edit(approved, amount: '10', description: '', keepFiles: const ['f1'], keepVoice: const []), 'An approved return cannot be changed');
      final rejected = RecceReturn.fromJson(_ret('y', status: 'REJECTED', reason: 'blurred'));
      expect(await c.edit(rejected, amount: '10', description: '', keepFiles: const [], keepVoice: const []), 'Attach at least one payment screenshot');
      expect(await c.edit(rejected, amount: '75', description: 'ok', keepFiles: const ['f1'], keepVoice: const []), isNull);
      expect(api.edits.single, {'id': 'y', 'expectedVersion': 1, 'paise': 7500, 'keepFiles': ['f1']});
      expect(
        RecceReturnsController.returnErrorText(const ApiException(code: 'NOT_FOUND', message: 'Route not found', statusCode: 404)),
        'This server does not have the return amount feature yet. Update the backend and try again.',
      );
      c.dispose();
    });

    test('a list for another project is refused', () async {
      final api = _Api()..listProject = 'other';
      final c = RecceReturnsController(api, _project);
      await c.load();
      expect(c.data, isNull);
      expect(c.error, isNotNull);
      c.dispose();
    });
  });

  group('screen', () {
    testWidgets('header shows the server outstanding / available; three rows; history with summary, rejection, edit only when allowed', (t) async {
      t.view.physicalSize = const Size(1080, 2200);
      t.view.devicePixelRatio = 2.5;
      addTearDown(t.view.reset);
      final api = _Api()..stored = [_ret('r1', status: 'REJECTED', reason: 'UTR not visible'), _ret('s1', status: 'RETURNED', editable: false)];
      final c = RecceReturnsController(api, _project);
      await t.pumpWidget(_wrap(RecceReturnsScreen(controller: c, projectName: 'P-001')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('returns-outstanding')), findsOneWidget);
      expect(find.text('₹463.20'), findsOneWidget);
      expect(find.text('₹300.00'), findsOneWidget);
      expect(find.text('Return 1'), findsOneWidget);
      expect(c.rows.length, 3);
      expect(find.text('Payment Screenshot *'), findsWidgets);
      expect(find.text('Total Return Amount'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('returns-tab-history')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('returns-total-pending')), findsOneWidget);
      expect(find.byKey(const ValueKey('returns-total-returned')), findsOneWidget);
      expect(find.byKey(const ValueKey('returns-total-rejected')), findsOneWidget);
      expect(find.textContaining('UTR not visible'), findsOneWidget);
      await t.tap(find.text('RR-r1'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('return-edit-r1')), findsOneWidget);
      expect(find.text('Edit & Resubmit'), findsOneWidget);
      await t.tap(find.text('RR-s1'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('return-edit-s1')), findsNothing, reason: 'an approved return cannot be edited');
      c.dispose();
    });

    testWidgets('submit shows the required screenshot and amount errors; nothing is sent', (t) async {
      t.view.physicalSize = const Size(1080, 2200);
      t.view.devicePixelRatio = 2.5;
      addTearDown(t.view.reset);
      final api = _Api();
      final c = RecceReturnsController(api, _project);
      await t.pumpWidget(_wrap(RecceReturnsScreen(controller: c, projectName: 'P-001')));
      await t.pumpAndSettle();
      final k = c.rows.first.key;
      await t.enterText(find.byKey(ValueKey('return-desc-$k')), 'Cash');
      await t.tap(find.byKey(const ValueKey('return-submit')));
      await t.pumpAndSettle();
      expect(find.byKey(ValueKey('return-file-error-$k')), findsOneWidget);
      expect(find.text('Enter the return amount'), findsOneWidget);
      expect(api.submitKeys, isEmpty);
      c.dispose();
    });

    testWidgets('Tamil labels, no overflow at 360 dp', (t) async {
      t.view.physicalSize = const Size(900, 1800);
      t.view.devicePixelRatio = 2.5;
      addTearDown(t.view.reset);
      final c = RecceReturnsController(_Api(), _project);
      await t.pumpWidget(_wrap(RecceReturnsScreen(controller: c, projectName: 'P-001'), locale: const Locale('ta')));
      await t.pumpAndSettle();
      expect(find.text('திருப்பி அளிப்பு வரலாறு'), findsOneWidget);
      expect(find.text('திருப்பி அளிப்பு 1'), findsOneWidget);
      expect(find.text('மொத்த திருப்பி அளிக்கும் தொகை'), findsOneWidget);
      expect(t.takeException(), isNull);
      c.dispose();
    });
  });
}
