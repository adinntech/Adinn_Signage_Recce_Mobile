import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_bill_models.dart';
import 'package:signage_recce/features/live_recce/data/recce_bills_controller.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/presentation/recce_bills_screen.dart';
import 'package:signage_recce/features/live_recce/presentation/suspense_widgets.dart';
import 'package:signage_recce/l10n/app_localizations.dart';

const _project = 'p0000000000000000000000a';

Map<String, dynamic> _bill(String id, {String status = 'PENDING', num amount = 250, int version = 1, String? reason, bool editable = true, bool resubmitted = false}) => {
      'id': id,
      'billNo': 'RB-$id',
      'batchId': 'b1',
      'projectId': _project,
      'user': {'id': 'u1', 'name': 'Ravi'},
      'status': status,
      'resubmitted': resubmitted,
      'currentVersion': version,
      'amount': amount,
      'description': 'Auto fare',
      'files': [
        {'id': 'f1', 'name': 'bill.jpg', 'mimeType': 'image/jpeg', 'size': 1000, 'kind': 'image'},
      ],
      'voice': <Object>[],
      'submittedAt': '2026-12-08T04:30:00.000Z',
      'lastSubmittedAt': '2026-12-08T04:30:00.000Z',
      'editable': editable,
      'rejection': reason == null ? null : {'by': 'Ops Lead', 'at': '2026-12-08T06:00:00.000Z', 'reason': reason, 'version': version},
      'approval': null,
      'settledAt': null,
      'versions': [
        for (var v = 1; v <= version; v++)
          {'version': v, 'amount': amount, 'description': 'Auto fare', 'files': <Object>[], 'voice': <Object>[], 'submittedAt': '2026-12-08T04:30:00.000Z'},
      ],
      'events': [
        {'at': '2026-12-08T04:30:00.000Z', 'action': 'SUBMITTED', 'version': 1, 'amount': amount, 'reason': null, 'by': 'Ravi'},
        if (reason != null) {'at': '2026-12-08T06:00:00.000Z', 'action': 'REJECTED', 'version': version, 'amount': null, 'reason': reason, 'by': 'Ops Lead'},
      ],
    };

class _Api extends RecceApi {
  _Api() : super(Dio());

  List<Map<String, dynamic>> stored = [];
  String listProject = _project;
  Object? submitError;
  final submitKeys = <String>[];
  final submitRows = <List<String>>[];
  final submitPaise = <Map<String, int>>[];
  final edits = <Map<String, Object?>>[];
  Object? editError;

  @override
  Future<RecceBillList> bills(String projectId) async => RecceBillList.fromJson({
        'projectId': listProject,
        'summary': {
          'total': {'count': stored.length, 'amount': 0},
          'pending': {'count': stored.where((b) => b['status'] == 'PENDING').length, 'amount': 250},
          'rejected': {'count': 0, 'amount': 0},
          'settled': {'count': 0, 'amount': 0},
        },
        'bills': stored,
      });

  @override
  Future<List<RecceBill>> submitBills(String projectId, {required String idempotencyKey, required List<BillDraftRow> rows, required Map<String, int> paiseByKey}) async {
    submitKeys.add(idempotencyKey);
    submitRows.add(rows.map((r) => r.key).toList());
    submitPaise.add(Map.of(paiseByKey));
    if (submitError != null) throw submitError!;
    return const [];
  }

  @override
  Future<RecceBill> editBill(String projectId, String billId,
      {required int expectedVersion,
      required int paise,
      required String description,
      required List<String> keepFiles,
      required List<String> keepVoice,
      List<LocalBillFile> newFiles = const [],
      List<LocalBillFile> newVoice = const []}) async {
    edits.add({'billId': billId, 'expectedVersion': expectedVersion, 'paise': paise, 'keepFiles': keepFiles, 'newFiles': newFiles.length});
    if (editError != null) throw editError!;
    return RecceBill.fromJson(_bill(billId, version: expectedVersion + 1));
  }

  @override
  Future<Uint8List> billFile(String projectId, String billId, String fileId) async => Uint8List(0);
}

const _jpg = LocalBillFile(path: '/tmp/a.jpg', name: 'a.jpg');
const _pdf = LocalBillFile(path: '/tmp/b.pdf', name: 'b.pdf');

final _vertical = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).first;

Widget _wrap(Widget home) => MaterialApp(
      theme: AppTheme.light(),
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: home,
    );

void main() {
  group('amount rules (same as the server)', () {
    test('valid amounts become exact paise', () {
      expect(parseBillAmount('100').paise, 10000);
      expect(parseBillAmount('250').paise, 25000);
      expect(parseBillAmount('350.5').paise, 35050);
      expect(parseBillAmount('350.55').paise, 35055);
      expect(parseBillAmount(' 0.01 ').paise, 1);
      expect(parseBillAmount('1000000').paise, 100000000);
    });
    test('invalid amounts are refused with a reason', () {
      expect(parseBillAmount('').error, 'Enter the bill amount');
      expect(parseBillAmount('0').error, 'The amount must be more than zero');
      expect(parseBillAmount('0.00').error, 'The amount must be more than zero');
      expect(parseBillAmount('350.555').error, 'Use at most 2 decimal places');
      expect(parseBillAmount('1000000.01').error, 'The amount is too large');
      expect(parseBillAmount('abc').error, 'Enter a valid amount');
      expect(parseBillAmount('-5').error, 'Enter a valid amount');
      expect(parseBillAmount('1e3').error, 'Enter a valid amount');
      expect(parseBillAmount('1.2.3').error, isNotNull);
    });
    test('paise go back to the server as exact rupees', () {
      expect(paiseToRupees(10000), 100);
      expect(paiseToRupees(35050), 350.5);
      expect(paiseToRupees(35055), 350.55);
      expect(paiseToRupees(1), 0.01);
    });
  });

  group('models', () {
    test('bill parses status, money in paise, rejection and history', () {
      final b = RecceBill.fromJson(_bill('x1', status: 'REJECTED', amount: 350.5, version: 2, reason: 'Bill is blurred'));
      expect(b.status, RecceBillStatus.rejected);
      expect(b.paise, 35050);
      expect(b.rejectionReason, 'Bill is blurred');
      expect(b.rejectedBy, 'Ops Lead');
      expect(b.versions.length, 2);
      expect(b.events.last.action, 'REJECTED');
      expect(b.files.single.isImage, isTrue);
      expect(billStatusLabel(b), 'Rejected');
    });
    test('resubmitted pending bill is labelled Resubmitted; unknown status stays unknown', () {
      expect(billStatusLabel(RecceBill.fromJson(_bill('a', resubmitted: true))), 'Resubmitted');
      expect(RecceBill.fromJson(_bill('b', status: 'WHATEVER')).status, RecceBillStatus.unknown);
    });
    test('Submitted Bills & Amount: server keys only, absent on older servers', () {
      final s = SuspenseSummary.fromJson({'outstanding': 750, 'projectCount': 0, 'projects': <Object>[], 'submittedBillsAmount': 250, 'submittedBillsCount': 1})!;
      expect(s.submittedBills!.paise, 25000);
      expect(s.submittedBills!.count, 1);
      // outstanding is the server value, never reduced by the waiting bills on the phone
      expect(s.totals.outstanding, 75000);
      final old = SuspenseSummary.fromJson({'outstanding': 750, 'projectCount': 0, 'projects': <Object>[]})!;
      expect(old.submittedBills, isNull);
      final p = ProjectSuspense.fromJson({'projectId': _project, 'outstanding': 1000, 'submittedBillsAmount': 0, 'submittedBillsCount': 0});
      expect(p.submittedBills!.paise, 0);
      expect(p.totals.outstanding, 100000);
      final bad = ProjectSuspense.fromJson({'projectId': _project, 'submittedBillsAmount': '250', 'submittedBillsCount': 1});
      expect(bad.submittedBills!.paise, isNull, reason: 'a string is not a number: Not available, never 0');
    });
  });

  group('controller', () {
    test('starts with three rows; keys are stable and unique when rows are added / removed', () {
      final c = RecceBillsController(_Api(), _project);
      expect(c.rows.length, 3);
      final keys = c.rows.map((r) => r.key).toList();
      expect(keys.toSet().length, 3);
      c.addRow();
      expect(c.rows.length, 4);
      c.removeRow(keys[1]);
      expect(c.rows.map((r) => r.key), [keys[0], keys[2], c.rows.last.key]);
      expect(c.rows.map((r) => r.key).toSet().length, 3);
      for (final r in c.rows) {
        expect(RegExp(r'^[A-Za-z0-9_-]{1,40}$').hasMatch(r.key), isTrue);
      }
    });

    test('the last row is cleared, never removed', () {
      final c = RecceBillsController(_Api(), _project);
      c.removeRow(c.rows[0].key);
      c.removeRow(c.rows[0].key);
      c.setAmount(c.rows[0].key, '10');
      c.removeRow(c.rows[0].key);
      expect(c.rows.length, 1);
      expect(c.rows.single.amount, '');
    });

    test('at most 20 rows', () {
      final c = RecceBillsController(_Api(), _project);
      for (var i = 0; i < 30; i++) {
        c.addRow();
      }
      expect(c.rows.length, maxBillRows);
      expect(c.canAddRow, isFalse);
    });

    test('files: only JPG/PNG/PDF, at most 10, no duplicates', () {
      final c = RecceBillsController(_Api(), _project);
      final k = c.rows.first.key;
      final refused = c.addFiles(k, [_jpg, _pdf, const LocalBillFile(path: '/x.exe', name: 'x.exe'), const LocalBillFile(path: '/y.heic', name: 'y.heic'), _jpg]);
      expect(refused, ['x.exe', 'y.heic', 'a.jpg']);
      expect(c.rows.first.files.length, 2);
      for (var i = 0; i < 12; i++) {
        c.addFiles(k, [LocalBillFile(path: '/p$i.png', name: 'p$i.png')]);
      }
      expect(c.rows.first.files.length, maxFilesPerBill);
    });

    test('live total adds only valid amounts', () {
      final c = RecceBillsController(_Api(), _project);
      c.setAmount(c.rows[0].key, '100');
      c.setAmount(c.rows[1].key, '250.5');
      c.setAmount(c.rows[2].key, '9.999');
      expect(c.draftTotalPaise, 35050);
    });

    test('blank rows are skipped; a filled row needs a file and a valid amount', () async {
      final api = _Api();
      final c = RecceBillsController(api, _project);
      expect(await c.submit(), isFalse);
      expect(c.submitError, 'Add at least one bill');
      c.setDescription(c.rows[0].key, 'Taxi');
      c.setAmount(c.rows[0].key, '0');
      expect(await c.submit(), isFalse);
      expect(c.rowErrors[c.rows[0].key], containsAll(['Attach at least one bill picture or PDF', 'The amount must be more than zero']));
      expect(api.submitKeys, isEmpty, reason: 'nothing is sent while a row is invalid');
    });

    test('100 + 250 + 350.50 are sent as three bills with one idempotency key; form resets and history reloads', () async {
      final api = _Api();
      var changed = 0;
      final c = RecceBillsController(api, _project, onChanged: () => changed++);
      final keys = c.rows.map((r) => r.key).toList();
      for (final (i, amt) in [(0, '100'), (1, '250'), (2, '350.50')]) {
        c.addFiles(keys[i], [_jpg]);
        c.setAmount(keys[i], amt);
      }
      api.stored = [_bill('n1'), _bill('n2'), _bill('n3')];
      expect(await c.submit(), isTrue);
      expect(api.submitKeys.length, 1);
      expect(api.submitKeys.single.length, greaterThanOrEqualTo(8));
      expect(api.submitRows.single, keys);
      expect(api.submitPaise.single.values, [10000, 25000, 35050]);
      expect(changed, 1);
      expect(c.rows.length, 3);
      expect(c.rows.every((r) => r.isBlank), isTrue);
      expect(c.data!.bills.length, 3);
    });

    test('a retry after a network failure reuses the idempotency key; editing makes a new one', () async {
      final api = _Api()..submitError = const ApiException(code: 'NETWORK', message: 'offline');
      final c = RecceBillsController(api, _project, random: Random(1));
      final k = c.rows.first.key;
      c.addFiles(k, [_jpg]);
      c.setAmount(k, '100');
      expect(await c.submit(), isFalse);
      expect(await c.submit(), isFalse);
      expect(api.submitKeys[0], api.submitKeys[1]);
      expect(c.rows.first.amount, '100', reason: 'the typed bills stay after a failure');
      c.setAmount(k, '120');
      await c.submit();
      expect(api.submitKeys[2], isNot(api.submitKeys[0]));
      api.submitError = null;
      expect(await c.submit(), isTrue);
      expect(api.submitKeys[3], api.submitKeys[2]);
    });

    test('a server without the bills module: clear message instead of "Route not found"', () async {
      final api = _Api()..submitError = const ApiException(code: 'NOT_FOUND', message: 'Route not found', statusCode: 404);
      final c = RecceBillsController(api, _project);
      c.addFiles(c.rows.first.key, [_jpg]);
      c.setAmount(c.rows.first.key, '100');
      expect(await c.submit(), isFalse);
      expect(c.submitError, contains('does not have the bills feature'));
      // any other 404 (e.g. project not found) keeps the server message
      expect(RecceBillsController.billErrorText(const ApiException(code: 'NOT_FOUND', message: 'Project not found', statusCode: 404)), 'Project not found');
    });

    test('attachment and amount are required; description alone is not enough, description is optional', () async {
      final api = _Api();
      final c = RecceBillsController(api, _project);
      final k = c.rows.first.key;
      c.setDescription(k, 'Lunch');
      expect(await c.submit(), isFalse);
      expect(c.rowErrors[k], ['Attach at least one bill picture or PDF', 'Enter the bill amount']);
      c.addFiles(k, [_jpg]);
      expect(await c.submit(), isFalse);
      expect(c.rowErrors[k], ['Enter the bill amount']);
      c.setDescription(k, '');
      c.setAmount(k, '45');
      expect(await c.submit(), isTrue, reason: 'no description needed');
      expect(api.submitKeys.length, 1);
    });

    test('a list for another project is refused', () async {
      final api = _Api()..listProject = 'p000000000000000000000ff';
      final c = RecceBillsController(api, _project);
      await c.load();
      expect(c.data, isNull);
      expect(c.error, isNotNull);
    });

    test('edit: blocked for settled bills and invalid input; sends expectedVersion; reloads', () async {
      final api = _Api();
      var changed = 0;
      final c = RecceBillsController(api, _project, onChanged: () => changed++);
      final settled = RecceBill.fromJson(_bill('s', status: 'SETTLED', editable: false));
      expect(await c.edit(settled, amount: '10', description: '', keepFiles: ['f1'], keepVoice: []), 'A settled bill cannot be changed');
      final rejected = RecceBill.fromJson(_bill('r', status: 'REJECTED', version: 2, reason: 'Blurred photo'));
      expect(await c.edit(rejected, amount: '10.123', description: '', keepFiles: ['f1'], keepVoice: []), 'Use at most 2 decimal places');
      expect(await c.edit(rejected, amount: '10', description: '', keepFiles: [], keepVoice: []), 'Attach at least one bill picture or PDF');
      expect(api.edits, isEmpty);
      expect(await c.edit(rejected, amount: '260', description: 'Clear copy', keepFiles: [], keepVoice: [], newFiles: [_pdf]), isNull);
      expect(api.edits.single['expectedVersion'], 2);
      expect(api.edits.single['paise'], 26000);
      expect(changed, 1);
      api.editError = const ApiException(code: 'CONFLICT', message: 'This bill changed meanwhile. Reload and try again', statusCode: 409);
      expect(await c.edit(rejected, amount: '260', description: '', keepFiles: ['f1'], keepVoice: []), contains('changed meanwhile'));
    });
  });

  group('widgets', () {
    testWidgets('Submitted Bills & Amount tile shows the server figure; outstanding untouched', (t) async {
      await t.pumpWidget(_wrap(Scaffold(
        body: SingleChildScrollView(
          child: SuspenseSection(
            title: 'Project Suspense',
            totals: SuspenseTotals.fromJson({'issued': 1000, 'settled': 250, 'outstanding': 750}),
            submittedBills: const SubmittedBills(paise: 0, count: 0),
          ),
        ),
      )));
      expect(find.byKey(const ValueKey('suspense-submitted-bills')), findsOneWidget);
      expect(find.text('₹750.00'), findsOneWidget);
      expect(find.text('₹0.00'), findsWidgets);
      expect(find.text('0 bill(s) waiting for review'), findsOneWidget);
    });

    testWidgets('no tile when the server sends no bill keys', (t) async {
      await t.pumpWidget(_wrap(Scaffold(body: SingleChildScrollView(child: SuspenseSection(title: 'S', totals: SuspenseTotals.fromJson({'outstanding': 1}))))));
      expect(find.byKey(const ValueKey('suspense-submitted-bills')), findsNothing);
    });

    testWidgets('bills screen: three rows, Add Another Bill, history with rejection reason and Edit & Resubmit', (t) async {
      t.view.physicalSize = const Size(1080, 2200);
      t.view.devicePixelRatio = 2.5;
      addTearDown(t.view.reset);
      final api = _Api()..stored = [_bill('r1', status: 'REJECTED', reason: 'Bill copy is blurred'), _bill('s1', status: 'SETTLED', editable: false)];
      final c = RecceBillsController(api, _project);
      await t.pumpWidget(_wrap(RecceBillsScreen(controller: c, projectName: 'P-001')));
      await t.pumpAndSettle();
      expect(find.text('Bill 1'), findsOneWidget);
      expect(find.text('Bill 3'), findsOneWidget);
      await t.scrollUntilVisible(find.byKey(const ValueKey('bill-add-row')), 200, scrollable: _vertical);
      await t.tap(find.byKey(const ValueKey('bill-add-row')));
      await t.scrollUntilVisible(find.byKey(ValueKey('bill-amount-${c.rows.first.key}')), -200, scrollable: _vertical);
      await t.pumpAndSettle();
      expect(c.rows.length, 4);
      await t.enterText(find.byKey(ValueKey('bill-amount-${c.rows.first.key}')), '350.555');
      await t.pump();
      expect(find.text('Use at most 2 decimal places'), findsOneWidget);
      await t.enterText(find.byKey(ValueKey('bill-amount-${c.rows.first.key}')), '350.50');
      await t.pump();
      expect(find.text('₹350.50'), findsOneWidget);

      await t.tap(find.byKey(const ValueKey('bills-tab-history')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('bill-reject-reason-r1')), findsOneWidget);
      expect(find.textContaining('Bill copy is blurred'), findsOneWidget);
      expect(find.byKey(const ValueKey('bill-status-s1')), findsOneWidget);
      await t.tap(find.text('RB-r1'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('bill-edit-r1')), findsOneWidget);
      expect(find.text('Edit & Resubmit'), findsOneWidget);
      await t.tap(find.text('RB-s1'));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('bill-edit-s1')), findsNothing, reason: 'a settled bill cannot be edited');
      c.dispose();
    });

    testWidgets('submit shows required errors on the attachment and amount of the filled row', (t) async {
      t.view.physicalSize = const Size(1080, 2200);
      t.view.devicePixelRatio = 2.5;
      addTearDown(t.view.reset);
      final api = _Api();
      final c = RecceBillsController(api, _project);
      await t.pumpWidget(_wrap(RecceBillsScreen(controller: c, projectName: 'P-001')));
      await t.pumpAndSettle();
      final k = c.rows.first.key;
      expect(find.text('Attachments *'), findsWidgets);
      expect(find.text('Amount (₹) *'), findsWidgets);
      await t.enterText(find.byKey(ValueKey('bill-desc-$k')), 'Auto');
      await t.tap(find.byKey(const ValueKey('bill-submit')));
      await t.pumpAndSettle();
      expect(find.byKey(ValueKey('bill-file-error-$k')), findsOneWidget);
      expect(find.text('Enter the bill amount'), findsOneWidget);
      expect(api.submitKeys, isEmpty);
      c.dispose();
    });

    testWidgets('Tamil: bill screen labels are translated', (t) async {
      final c = RecceBillsController(_Api(), _project);
      await t.pumpWidget(MaterialApp(
        theme: AppTheme.light(),
        locale: const Locale('ta'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: RecceBillsScreen(controller: c, projectName: 'P-001'),
      ));
      await t.pumpAndSettle();
      expect(find.text('பில் வரலாறு'), findsOneWidget);
      expect(find.text('பில் 1'), findsOneWidget);
      expect(find.text('இணைப்புகள் *'), findsWidgets);
      expect(t.takeException(), isNull);
      c.dispose();
    });
  });
}
