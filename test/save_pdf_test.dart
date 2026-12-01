import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/core/utils/save_file.dart';
import 'package:signage_recce/core/widgets/save_pdf_flow.dart';
import 'package:signage_recce/data/storage/web_media.dart';
import 'package:signage_recce/features/preview_live/preview_gallery.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/l10n/app_localizations.dart';
import 'package:signage_recce/data/mock/mock_seed.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/report/recce_pdf_card.dart';
import 'package:signage_recce/features/report/reports_screen.dart';
import 'package:signage_recce/features/report/report_service.dart';
import 'package:signage_recce/state/app_controller.dart';

import 'helpers.dart';
import 'model_viewer_pdf_test.dart' show FakeModels;
import 'report_test.dart' show FakeImages, Rig;
import 'support/evidence_fixture.dart';
import 'support/fake_file_sink.dart';

const _shop = 's_lakshmi';
final _when = DateTime(2026, 12, 1, 9);

Uint8List _pdf([int n = 12]) =>
    Uint8List.fromList([...'%PDF-1.4\n'.codeUnits, ...List.filled(n, 32)]);

/// A complete media group (GSB Single, 1 board) with valid evidence.
Board _addComplete(AppController c, String key) {
  final b = c.addMediaGroups(_shop, [
    MediaGroupPlan(
      SignageCatalog.mediaOptions.firstWhere((o) => o.key == key),
      1,
    ),
  ]).single
    ..width = 3
    ..height = 2
    ..installationCode = 'wall_mount';
  completeAnswers(b);
  addValidEvidence(c, _shop, b);
  return b;
}

Future<AppController> _controller() async {
  final c = AppController(store: MemoryLocalStore());
  await c.init();
  c.loginWithPin(DemoAccounts.vendorPin);
  final s = c.shop(_shop)!..boards.clear();
  c.setShopLocation(s, gpsAt(10.8627, 78.6897));
  return c;
}

ReportService _svc(Map<String, Uint8List> files) => ReportService(
  images: FakeImages(),
  models: FakeModels(),
  writer: (b) async {
    final path = '/r${files.length}.pdf';
    files[path] = b;
    return path;
  },
  reader: (p) async => files[p],
  // each report is one minute newer (newest-first order is then certain)
  clock: () => _when.add(Duration(minutes: files.length)),
  useIsolate: false,
);

void main() {
  late FakeFileSink sink;
  setUp(() {
    sink = FakeFileSink();
    FileSaver.sink = sink;
  });

  group('file names', () {
    test('safePdfFileName keeps a clean .pdf name', () {
      expect(safePdfFileName('Recce_Shop_All_Media_20261201.pdf'),
          'Recce_Shop_All_Media_20261201.pdf');
      expect(safePdfFileName('Report'), 'Report.pdf');
      expect(safePdfFileName('REPORT.PDF'), 'REPORT.pdf');
      expect(safePdfFileName('a.pdf.pdf'), 'a.pdf.pdf');
    });

    test('safePdfFileName removes folders and forbidden characters', () {
      expect(safePdfFileName('../../etc/passwd'), 'passwd.pdf');
      expect(safePdfFileName(r'C:\x\y:z*?.pdf'), 'y_z_.pdf');
      expect(safePdfFileName('a<b>c|d"e.pdf'), 'a_b_c_d_e.pdf');
      expect(safePdfFileName('  .hidden  '), 'hidden.pdf');
    });

    test('safePdfFileName never returns an empty name', () {
      expect(safePdfFileName(''), 'Recce_report.pdf');
      expect(safePdfFileName('   '), 'Recce_report.pdf');
      expect(safePdfFileName('.pdf'), 'Recce_report.pdf');
      expect(safePdfFileName('///'), 'Recce_report.pdf');
    });

    test('uniqueFileName: free name stays, taken names get (1), (2) ...', () {
      expect(uniqueFileName('a.pdf', (n) => false), 'a.pdf');
      expect(uniqueFileName('a.pdf', {'a.pdf'}.contains), 'a (1).pdf');
      expect(uniqueFileName('a.pdf', {'a.pdf', 'a (1).pdf'}.contains),
          'a (2).pdf');
      // a gap is filled first
      expect(uniqueFileName('a.pdf', {'a.pdf', 'a (2).pdf'}.contains),
          'a (1).pdf');
    });

    test('uniqueFileName: no extension, dotted names, extension kept last', () {
      expect(uniqueFileName('report', {'report'}.contains), 'report (1)');
      expect(uniqueFileName('a.b.pdf', {'a.b.pdf'}.contains), 'a.b (1).pdf');
      expect(uniqueFileName('.pdf', {'.pdf'}.contains), '.pdf (1)');
    });

    test('recceReportFileName differs per scope (combined vs media)', () async {
      final c = await _controller();
      final gsb = _addComplete(c, 'GSB_SINGLE');
      final acr = _addComplete(c, 'ACRYLIC');
      final shop = c.shop(_shop)!;
      String name(Set<String>? ids) =>
          recceReportFileName(shop, recceReportPart(shop, ids), _when);
      final all = name(null);
      final g = name({gsb.id});
      final a = name({acr.id});
      expect({all, g, a}, hasLength(3), reason: 'three different files');
      expect(all, contains('_All_Media_'));
      expect(g, contains('GSB_Single'));
      expect(a, contains('Acrylic'));
      for (final n in [all, g, a]) {
        expect(n, endsWith('_20261201.pdf'));
        expect(n, startsWith('Recce_'));
        expect(n, isNot(contains(' ')));
      }
    });

    test('two groups of the same media get their own board names', () async {
      final c = await _controller();
      final one = _addComplete(c, 'ACRYLIC');
      final two = _addComplete(c, 'ACRYLIC');
      final shop = c.shop(_shop)!;
      final a = recceReportPart(shop, {one.id});
      final b = recceReportPart(shop, {two.id});
      expect(a, isNot(b));
      expect(recceReportPart(shop, {one.id, two.id}), '${a}_$b');
    });
  });

  group('savePdfToDevice', () {
    test('hands the bytes and a safe .pdf name to the platform sink', () async {
      final bytes = _pdf();
      final saved = await savePdfToDevice(bytes, 'My Report');
      expect(sink.saved.single.name, 'My Report.pdf');
      expect(sink.saved.single.bytes, bytes);
      expect(saved.name, 'My Report.pdf');
      expect(saved.displayPath, 'Downloads/AdinnRecce/My Report.pdf');
      expect(saved.publicDownloads, isTrue);
      expect(saved.canOpen, isTrue);
    });

    test('the same name twice never overwrites (suffix)', () async {
      final a = await savePdfToDevice(_pdf(), 'x.pdf');
      final b = await savePdfToDevice(_pdf(20), 'x.pdf');
      final c = await savePdfToDevice(_pdf(30), 'x.pdf');
      expect([a.name, b.name, c.name], ['x.pdf', 'x (1).pdf', 'x (2).pdf']);
      expect(sink.saved.map((s) => s.bytes.length).toSet(), hasLength(3));
    });

    test('empty bytes are refused with a clear reason', () async {
      await expectLater(
        savePdfToDevice(Uint8List(0), 'x.pdf'),
        throwsA(
          isA<FileSaveException>().having(
            (e) => e.message,
            'message',
            contains('empty'),
          ),
        ),
      );
      expect(sink.saveCalls, 0);
    });

    test('a failing platform surfaces its real reason', () async {
      sink.failWith = 'No space left on device';
      await expectLater(
        savePdfToDevice(_pdf(), 'x.pdf'),
        throwsA(
          isA<FileSaveException>().having(
            (e) => '$e',
            'toString',
            'No space left on device',
          ),
        ),
      );
    });

    test('a browser download has no path and cannot be opened', () async {
      sink.browser = true;
      final s = await savePdfToDevice(_pdf(), 'x.pdf');
      expect(s.inBrowser, isTrue);
      expect(s.canOpen, isFalse);
      expect(s.displayPath, 'x.pdf');
    });

    test('openSavedFile reports false instead of throwing', () async {
      final s = await savePdfToDevice(_pdf(), 'x.pdf');
      expect(await openSavedFile(s), isTrue);
      sink.openResult = false;
      expect(await openSavedFile(s), isFalse);
      expect(sink.opened, hasLength(2));
      expect(await openSavedFile(const SavedFile(name: 'n', displayPath: 'p')),
          isFalse, reason: 'no uri: nothing to open');
    });

    test('sharePdfFile uses the same safe name', () async {
      await sharePdfFile(_pdf(), 'a/b.pdf');
      expect(sink.shared, ['b.pdf']);
    });
  });

  group('Recce Report card: Download PDF saves the file', () {
    Future<void> pump(WidgetTester t, AppController c, ReportService s) async {
      t.view.physicalSize = const Size(1080, 2400);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        ChangeNotifierProvider<AppController>.value(
          value: c,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: SingleChildScrollView(
                child: RecceReportCard(shopId: _shop, service: s),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<void> waitWork(WidgetTester t) async {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 900)),
      );
      await t.pumpAndSettle();
    }

    testWidgets('one media group: saved as .pdf, path + Open + Share shown', (
      tester,
    ) async {
      final c = await _controller();
      _addComplete(c, 'GSB_SINGLE');
      final files = <String, Uint8List>{};
      await pump(tester, c, _svc(files));
      await tester.tap(find.byKey(const Key('recce_pdf_download')));
      await waitWork(tester);

      expect(sink.saved, hasLength(1));
      final saved = sink.saved.single;
      expect(saved.name, startsWith('Recce_'));
      expect(saved.name, endsWith('_GSB_Single_20261201.pdf'));
      expect(String.fromCharCodes(saved.bytes.take(5)), '%PDF-');
      expect(saved.bytes, files.values.single,
          reason: 'the saved file is the generated report');

      // Clear success message with the real location.
      expect(find.byKey(const Key('saved_pdf_dialog')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const Key('saved_pdf_path'))).data,
        'Saved to Downloads/AdinnRecce/${saved.name}',
      );
      expect(find.byKey(const Key('saved_pdf_open')), findsOneWidget);
      expect(find.byKey(const Key('saved_pdf_share')), findsOneWidget);
      expect(find.textContaining('Files app'), findsOneWidget);

      await tester.tap(find.byKey(const Key('saved_pdf_open')));
      await tester.pumpAndSettle();
      expect(sink.opened.single.name, saved.name);
      expect(find.byKey(const Key('saved_pdf_dialog')), findsOneWidget,
          reason: 'dialog stays after Open');

      await tester.tap(find.byKey(const Key('saved_pdf_share')));
      await tester.pumpAndSettle();
      expect(sink.shared, [saved.name]);

      await tester.tap(find.byKey(const Key('saved_pdf_close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('saved_pdf_dialog')), findsNothing);
      // Buttons usable again (loading state reset).
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('recce_pdf_download')))
            .onPressed,
        isNotNull,
      );
    });

    testWidgets('Open that finds no viewer app explains where the file is', (
      tester,
    ) async {
      final c = await _controller();
      _addComplete(c, 'GSB_SINGLE');
      sink.openResult = false;
      await pump(tester, c, _svc({}));
      await tester.tap(find.byKey(const Key('recce_pdf_download')));
      await waitWork(tester);
      await tester.tap(find.byKey(const Key('saved_pdf_open')));
      await tester.pumpAndSettle();
      expect(find.textContaining('No app could open the PDF'), findsOneWidget);
    });

    testWidgets('a save failure shows the real reason, Retry saves it', (
      tester,
    ) async {
      final c = await _controller();
      _addComplete(c, 'GSB_SINGLE');
      sink.failWith = 'No space left on device';
      await pump(tester, c, _svc({}));
      await tester.tap(find.byKey(const Key('recce_pdf_download')));
      await waitWork(tester);

      expect(find.byKey(const Key('saved_pdf_dialog')), findsNothing);
      expect(find.byKey(const Key('save_pdf_error')), findsOneWidget);
      expect(find.textContaining('No space left on device'), findsOneWidget);
      expect(sink.saved, isEmpty);

      sink.failWith = null;
      await tester.tap(find.byKey(const Key('save_pdf_retry')));
      await tester.pumpAndSettle();
      expect(sink.saved, hasLength(1), reason: 'retry reuses the same PDF');
      expect(find.byKey(const Key('saved_pdf_dialog')), findsOneWidget);
    });

    testWidgets('downloading the same report twice keeps both files', (
      tester,
    ) async {
      final c = await _controller();
      _addComplete(c, 'GSB_SINGLE');
      await pump(tester, c, _svc({}));
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byKey(const Key('recce_pdf_download')));
        await waitWork(tester);
        await tester.tap(find.byKey(const Key('saved_pdf_close')));
        await tester.pumpAndSettle();
      }
      final names = sink.saved.map((s) => s.name).toList();
      expect(names, hasLength(2));
      expect(names.toSet(), hasLength(2), reason: 'second one is renamed');
      expect(names.last, contains(' (1).pdf'));
    });

    testWidgets('browser: download dialog without Open / Share', (
      tester,
    ) async {
      final c = await _controller();
      _addComplete(c, 'GSB_SINGLE');
      sink.browser = true;
      await pump(tester, c, _svc({}));
      await tester.tap(find.byKey(const Key('recce_pdf_download')));
      await waitWork(tester);
      expect(find.text('PDF downloaded'), findsOneWidget);
      expect(find.byKey(const Key('saved_pdf_open')), findsNothing);
      expect(find.byKey(const Key('saved_pdf_share')), findsNothing);
      expect(find.textContaining("browser's Downloads"), findsOneWidget);
    });

    testWidgets('testShare adapter still replaces the save (old hook)', (
      tester,
    ) async {
      final c = await _controller();
      _addComplete(c, 'GSB_SINGLE');
      Uint8List? got;
      String? gotName;
      RecceReportCard.testShare = (b, n) async {
        got = b;
        gotName = n;
      };
      addTearDown(() => RecceReportCard.testShare = null);
      await pump(tester, c, _svc({}));
      await tester.tap(find.byKey(const Key('recce_pdf_download')));
      await waitWork(tester);
      expect(got, isNotNull);
      expect(gotName, endsWith('.pdf'));
      expect(sink.saved, isEmpty);
    });

    testWidgets('Preview never saves a file', (tester) async {
      final c = await _controller();
      _addComplete(c, 'GSB_SINGLE');
      var viewed = 0;
      RecceReportCard.testViewer = (b, n) async => viewed++;
      addTearDown(() => RecceReportCard.testViewer = null);
      await pump(tester, c, _svc({}));
      await tester.tap(find.byKey(const Key('recce_pdf_preview')));
      await waitWork(tester);
      expect(viewed, 1);
      expect(sink.saved, isEmpty);
    });

    testWidgets('nothing complete: Preview and Download are disabled', (
      tester,
    ) async {
      final c = await _controller();
      c.addMediaGroups(_shop, [
        MediaGroupPlan(
          SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'ACRYLIC'),
          1,
        ),
      ]);
      c.addMediaGroups(_shop, [
        MediaGroupPlan(
          SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'GSB_SINGLE'),
          1,
        ),
      ]);
      await pump(tester, c, _svc({}));
      for (final k in ['recce_pdf_download', 'recce_pdf_preview']) {
        final btn = tester.widget<ButtonStyleButton>(find.byKey(Key(k)));
        expect(btn.onPressed, isNull, reason: k);
      }
      expect(sink.saved, isEmpty);
    });
  });

  group('Combined / Separate sheet', () {
    Future<void> pump(WidgetTester t, AppController c, ReportService s) async {
      t.view.physicalSize = const Size(1080, 2600);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        ChangeNotifierProvider<AppController>.value(
          value: c,
          child: MaterialApp(
            theme: AppTheme.light(),
            home: Scaffold(
              body: SingleChildScrollView(
                child: RecceReportCard(shopId: _shop, service: s),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
    }

    Future<void> work(WidgetTester t) async {
      await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 900)),
      );
      await t.pumpAndSettle();
    }

    RadioListTile<String> tile(WidgetTester t, String id) =>
        t.widget<RadioListTile<String>>(find.byKey(Key('scope_$id')));

    bool goEnabled(WidgetTester t) =>
        t.widget<FilledButton>(find.byKey(const Key('scope_go'))).onPressed !=
        null;

    Set<String> groupsOf(AppController c) => {
      for (final g in c.reportsForShop(_shop).first.snapshot['groups'] as List)
        '${(g as Map)['groupId']}',
    };

    testWidgets(
      'one group incomplete: Combined disabled, complete one preselected, '
      'its PDF holds exactly that group',
      (tester) async {
        final c = await _controller();
        final done = _addComplete(c, 'GSB_SINGLE');
        final open = c.addMediaGroups(_shop, [
          MediaGroupPlan(
            SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'ACRYLIC'),
            1,
          ),
        ]).single;
        await pump(tester, c, _svc({}));
        await tester.tap(find.byKey(const Key('recce_pdf_download')));
        await tester.pumpAndSettle();

        expect(tile(tester, 'all').enabled, isFalse);
        expect(tile(tester, done.id).enabled, isTrue);
        expect(tile(tester, open.id).enabled, isFalse);
        expect(find.textContaining('Disabled'), findsOneWidget);
        // First allowed option is preselected, Continue is enabled.
        expect(goEnabled(tester), isTrue);
        final group = tester
            .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
            .groupValue;
        expect(group, done.id);

        // Tapping a disabled option changes nothing.
        await tester.tap(find.byKey(const Key('scope_all')));
        await tester.pump();
        await tester.tap(find.byKey(Key('scope_${open.id}')));
        await tester.pump();
        expect(
          tester
              .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
              .groupValue,
          done.id,
        );
        expect(goEnabled(tester), isTrue);

        await tester.tap(find.byKey(const Key('scope_go')));
        await work(tester);
        expect(find.text('Download Recce Report'), findsNothing);
        expect(groupsOf(c), {done.id},
            reason: 'only the chosen media group is in the PDF');
        expect(sink.saved.single.name, contains('GSB_Single'));
        expect(sink.saved.single.name, isNot(contains('All_Media')));
      },
    );

    testWidgets(
      'both groups complete: Combined preselected; Combined and Separate '
      'PDFs hold the right groups and get different file names',
      (tester) async {
        final c = await _controller();
        final gsb = _addComplete(c, 'GSB_SINGLE');
        final acr = _addComplete(c, 'ACRYLIC');
        expect(c.boardIssues(acr), isEmpty);
        final files = <String, Uint8List>{};
        await pump(tester, c, _svc(files));

        // Combined (preselected).
        await tester.tap(find.byKey(const Key('recce_pdf_download')));
        await tester.pumpAndSettle();
        expect(tile(tester, 'all').enabled, isTrue);
        expect(tile(tester, gsb.id).enabled, isTrue);
        expect(tile(tester, acr.id).enabled, isTrue);
        expect(
          tester
              .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
              .groupValue,
          'all',
        );
        await tester.tap(find.byKey(const Key('scope_go')));
        await work(tester);
        expect(groupsOf(c), {gsb.id, acr.id});
        await tester.tap(find.byKey(const Key('saved_pdf_close')));
        await tester.pumpAndSettle();

        // Separate (Acrylic only).
        await tester.tap(find.byKey(const Key('recce_pdf_download')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('scope_${acr.id}')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('scope_go')));
        await work(tester);
        expect(groupsOf(c), {acr.id}, reason: 'newest report = Acrylic only');
        await tester.tap(find.byKey(const Key('saved_pdf_close')));
        await tester.pumpAndSettle();

        // Separate (GSB only).
        await tester.tap(find.byKey(const Key('recce_pdf_download')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('scope_${gsb.id}')));
        await tester.pump();
        await tester.tap(find.byKey(const Key('scope_go')));
        await work(tester);
        expect(groupsOf(c), {gsb.id});

        final names = sink.saved.map((s) => s.name).toList();
        expect(names, hasLength(3));
        expect(names.toSet(), hasLength(3), reason: 'no file overwrites another');
        expect(names[0], contains('All_Media'));
        expect(names[1], contains('Acrylic'));
        expect(names[2], contains('GSB_Single'));
        // Names are distinct on their own, not only through the (1) suffix.
        expect(names.any((n) => n.contains('(')), isFalse);
      },
    );

    testWidgets(
      'only the second group complete: it is the preselected one',
      (tester) async {
        final c = await _controller();
        final open = c.addMediaGroups(_shop, [
          MediaGroupPlan(
            SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'GSB_SINGLE'),
            1,
          ),
        ]).single;
        final done = _addComplete(c, 'ACRYLIC');
        await pump(tester, c, _svc({}));
        await tester.tap(find.byKey(const Key('recce_pdf_download')));
        await tester.pumpAndSettle();
        expect(tile(tester, open.id).enabled, isFalse);
        expect(tile(tester, done.id).enabled, isTrue);
        expect(
          tester
              .widget<RadioGroup<String>>(find.byType(RadioGroup<String>))
              .groupValue,
          done.id,
        );
        expect(goEnabled(tester), isTrue);
      },
    );

    testWidgets('closing the sheet generates and saves nothing', (
      tester,
    ) async {
      final c = await _controller();
      _addComplete(c, 'GSB_SINGLE');
      _addComplete(c, 'ACRYLIC');
      await pump(tester, c, _svc({}));
      await tester.tap(find.byKey(const Key('recce_pdf_download')));
      await tester.pumpAndSettle();
      expect(find.text('Download Recce Report'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10)); // barrier
      await tester.pumpAndSettle();
      expect(find.text('Download Recce Report'), findsNothing);
      await work(tester);
      expect(sink.saved, isEmpty);
      expect(c.reportsForShop(_shop), isEmpty);
    });

    testWidgets('double tap on Download opens only one sheet', (tester) async {
      final c = await _controller();
      _addComplete(c, 'GSB_SINGLE');
      _addComplete(c, 'ACRYLIC');
      await pump(tester, c, _svc({}));
      final btn = find.byKey(const Key('recce_pdf_download'));
      await tester.tap(btn);
      await tester.tap(btn, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('Download Recce Report'), findsOneWidget);
    });
  });

  group('Reports screen and preview', () {
    testWidgets('Download button saves a copy; Share uses the share sheet', (
      tester,
    ) async {
      late Rig r;
      await tester.runAsync(() async {
        r = await Rig.create();
      });
      r.login(DemoAccounts.vendorPin);
      await tester.pumpWidget(
        ChangeNotifierProvider<AppController>.value(
          value: r.c,
          child: MaterialApp(
            home: ReportsScreen(shopId: 's_sriranga', service: r.service),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('report_generate')));
      await tester.runAsync(() async {
        for (var i = 0; i < 50 && r.c.reportsForShop('s_sriranga').isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();
      final rep = r.c.reportsForShop('s_sriranga').single;

      await tester.tap(find.byKey(Key('report_download_${rep.id}')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(sink.saved, hasLength(1));
      expect(sink.saved.single.name, startsWith('Recce_'));
      expect(sink.saved.single.name, endsWith('_DRAFT.pdf'));
      expect(String.fromCharCodes(sink.saved.single.bytes.take(5)), '%PDF-');
      expect(find.byKey(const Key('saved_pdf_dialog')), findsOneWidget);
      await tester.tap(find.byKey(const Key('saved_pdf_close')));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(Key('report_share_${rep.id}')));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(sink.shared, hasLength(1));
      expect(sink.saved, hasLength(1), reason: 'Share does not save');
    });

    testWidgets('a missing report file is explained, nothing is saved', (
      tester,
    ) async {
      late Rig r;
      await tester.runAsync(() async {
        r = await Rig.create();
        r.login(DemoAccounts.vendorPin);
        final rep = await r.service.generate(r.c, 's_sriranga');
        r.files.remove(rep.path);
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<AppController>.value(
          value: r.c,
          child: MaterialApp(
            home: ReportsScreen(shopId: 's_sriranga', service: r.service),
          ),
        ),
      );
      final rep = r.c.reportsForShop('s_sriranga').single;
      await tester.tap(find.byKey(Key('report_download_${rep.id}')));
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('PDF file not found'), findsOneWidget);
      expect(sink.saved, isEmpty);
    });

    testWidgets('preview screen has a save button that saves what is shown', (
      tester,
    ) async {
      final bytes = _pdf(40);
      await tester.pumpWidget(
        MaterialApp(
          home: ReportPreviewScreen(
            bytes: bytes,
            title: 'Recce report',
            fileName: 'Recce_Shop_All_Media_20261201.pdf',
          ),
        ),
      );
      await tester.pump();
      final save = find.byKey(const Key('report_preview_save'));
      expect(save, findsOneWidget);
      await tester.tap(save);
      // The PDF viewer keeps animating without the device plugin: no settle.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(sink.saved.single.name, 'Recce_Shop_All_Media_20261201.pdf');
      expect(sink.saved.single.bytes, bytes);
      expect(find.byKey(const Key('saved_pdf_dialog')), findsOneWidget);
    });
  });

  group('Double taps never save twice', () {
    Future<Rig> rig(WidgetTester tester) async {
      late Rig r;
      await tester.runAsync(() async {
        r = await Rig.create();
      });
      r.login(DemoAccounts.vendorPin);
      return r;
    }

    Future<void> runAsyncMs(WidgetTester t, [int ms = 100]) async {
      await t.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));
      await t.pumpAndSettle();
    }

    testWidgets('Measurement PDF list: double tap on Download saves once', (
      tester,
    ) async {
      final slow = _SlowSink();
      FileSaver.sink = slow;
      final r = await rig(tester);
      await tester.runAsync(() => r.service.generate(r.c, 's_sriranga'));
      await tester.pumpWidget(
        ChangeNotifierProvider<AppController>.value(
          value: r.c,
          child: MaterialApp(
            home: ReportsScreen(shopId: 's_sriranga', service: r.service),
          ),
        ),
      );
      final rep = r.c.reportsForShop('s_sriranga').single;
      final dl = find.byKey(Key('report_download_${rep.id}'));
      await tester.tap(dl);
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      // The first save is still writing: no dialog yet, button is disabled.
      expect(find.byKey(const Key('saved_pdf_dialog')), findsNothing);
      expect(
        tester.widget<TextButton>(dl).onPressed,
        isNull,
        reason: 'disabled while saving',
      );
      await tester.tap(dl, warnIfMissed: false);
      await tester.pump();

      slow.gate.complete();
      await runAsyncMs(tester);
      expect(slow.saved, hasLength(1), reason: 'exactly one file');
      expect(slow.saveCalls, 1);
      expect(find.byKey(const Key('saved_pdf_dialog')), findsOneWidget);

      // Usable again afterwards: a later save of the same report is a copy.
      await tester.tap(find.byKey(const Key('saved_pdf_close')));
      await tester.pumpAndSettle();
      expect(tester.widget<TextButton>(dl).onPressed, isNotNull);
      await tester.tap(dl);
      await runAsyncMs(tester);
      expect(slow.saved, hasLength(2));
      expect(slow.saved.last.name, endsWith(' (1).pdf'));
    });

    testWidgets('a missing file does not leave Download disabled', (
      tester,
    ) async {
      final r = await rig(tester);
      late RecceReport rep;
      await tester.runAsync(() async {
        rep = await r.service.generate(r.c, 's_sriranga');
        r.files.remove(rep.path);
      });
      await tester.pumpWidget(
        ChangeNotifierProvider<AppController>.value(
          value: r.c,
          child: MaterialApp(
            home: ReportsScreen(shopId: 's_sriranga', service: r.service),
          ),
        ),
      );
      final dl = find.byKey(Key('report_download_${rep.id}'));
      await tester.tap(dl);
      await tester.pump();
      await tester.pump();
      expect(find.textContaining('PDF file not found'), findsOneWidget);
      expect(tester.widget<TextButton>(dl).onPressed, isNotNull);
      expect(sink.saved, isEmpty);
    });

    testWidgets('Preview screen: save icon is disabled while saving', (
      tester,
    ) async {
      final slow = _SlowSink();
      FileSaver.sink = slow;
      await tester.pumpWidget(
        MaterialApp(
          home: ReportPreviewScreen(
            bytes: _pdf(40),
            title: 'Recce report',
            fileName: 'Recce_Shop_All_Media_20261201.pdf',
          ),
        ),
      );
      await tester.pump();
      final save = find.byKey(const Key('report_preview_save'));
      await tester.tap(save);
      await tester.pump();
      expect(tester.widget<IconButton>(save).onPressed, isNull);
      await tester.tap(save, warnIfMissed: false);
      await tester.pump();
      slow.gate.complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(slow.saved, hasLength(1));
      expect(find.byKey(const Key('saved_pdf_dialog')), findsOneWidget);
      await tester.tap(find.byKey(const Key('saved_pdf_close')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(tester.widget<IconButton>(save).onPressed, isNotNull);
    });

    testWidgets(
      'savePdfAndNotify: same file twice at once = one save; different '
      'files and later repeats are fine; a failure frees the file for Retry',
      (tester) async {
        final slow = _SlowSink();
        FileSaver.sink = slow;
        late BuildContext ctx;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (c) {
                  ctx = c;
                  return const SizedBox();
                },
              ),
            ),
          ),
        );
        final a = _pdf(10);
        final first = savePdfAndNotify(ctx, a, 'A.pdf');
        final dup = await savePdfAndNotify(ctx, _pdf(10), 'A.pdf');
        expect(dup, isNull, reason: 'second call while saving is ignored');
        final other = savePdfAndNotify(ctx, _pdf(10), 'B.pdf');
        slow.gate.complete();
        expect(await first, isNotNull);
        expect(await other, isNotNull);
        expect(
          slow.saved.map((s) => s.name),
          unorderedEquals(['A.pdf', 'B.pdf']),
        );
        await tester.pumpAndSettle();
        // two dialogs are stacked (one per file): close both
        for (var i = 0; i < 2; i++) {
          await tester.tap(find.byKey(const Key('saved_pdf_close')).last);
          await tester.pumpAndSettle();
        }
        expect(find.byKey(const Key('saved_pdf_dialog')), findsNothing);

        // Finished: the same file can be saved again (gets " (1)").
        expect(await savePdfAndNotify(ctx, a, 'A.pdf'), isNotNull);
        expect(slow.saved.last.name, 'A (1).pdf');
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('saved_pdf_close')));
        await tester.pumpAndSettle();

        // A failed save frees the file so Retry can run.
        slow.failWith = 'Disk full';
        expect(await savePdfAndNotify(ctx, a, 'C.pdf'), isNull);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 800));
        expect(find.byKey(const Key('save_pdf_error')), findsOneWidget);
        slow.failWith = null;
        await tester.tap(find.byKey(const Key('save_pdf_retry')));
        await tester.pumpAndSettle();
        expect(slow.saved.last.name, 'C.pdf');
        expect(find.byKey(const Key('saved_pdf_dialog')), findsOneWidget);
      },
    );
  });

  group('Day / Night comparison PDF', () {
    test('file name tells shop, board and capture time apart', () {
      final t = DateTime(2026, 12, 1, 9, 5);
      expect(
        comparisonPdfFileName('Sri Lakshmi Stores', 'GSB-01', t),
        'GSB_Day_Night_Sri_Lakshmi_Stores_GSB_01_20261201_0905.pdf',
      );
      final names = {
        comparisonPdfFileName('Shop', 'GSB-01', t),
        comparisonPdfFileName('Shop', 'GSB-02', t),
        comparisonPdfFileName(
          'Shop',
          'GSB-01',
          t.add(const Duration(minutes: 1)),
        ),
      };
      expect(names, hasLength(3), reason: 'board and time both matter');
    });

    test('file name is always a safe, non-empty .pdf name', () {
      final t = DateTime(2026, 1, 2, 3, 4);
      expect(
        comparisonPdfFileName('', '', t),
        'GSB_Day_Night_Shop_20260102_0304.pdf',
      );
      expect(
        comparisonPdfFileName('கடை', '', t),
        'GSB_Day_Night_Shop_20260102_0304.pdf',
      );
      expect(
        comparisonPdfFileName('A/B', 'C*D', t),
        'GSB_Day_Night_A_B_C_D_20260102_0304.pdf',
      );
      final n = comparisonPdfFileName('x:y', '..\\z', t);
      expect(safePdfFileName(n), n);
    });

    Future<BuildContext> host(WidgetTester tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (c) {
                ctx = c;
                return const SizedBox();
              },
            ),
          ),
        ),
      );
      return ctx;
    }

    testWidgets('saves a stored PDF under the board/time name, with dialog', (
      tester,
    ) async {
      final bytes = _pdf(30);
      putMem('mem://cmp1.pdf', bytes);
      final ctx = await host(tester);
      await saveComparisonPdf(
        ctx,
        'mem://cmp1.pdf',
        'Lakshmi Stores',
        boardName: 'GSB-02',
        capturedAt: DateTime(2026, 12, 1, 14, 30),
      );
      await tester.pumpAndSettle();
      expect(
        sink.saved.single.name,
        'GSB_Day_Night_Lakshmi_Stores_GSB_02_20261201_1430.pdf',
      );
      expect(sink.saved.single.bytes, bytes);
      expect(find.byKey(const Key('saved_pdf_dialog')), findsOneWidget);
    });

    testWidgets('two boards of one shop give two different files', (
      tester,
    ) async {
      putMem('mem://cmp2.pdf', _pdf(30));
      final ctx = await host(tester);
      final at = DateTime(2026, 12, 1, 14, 30);
      await saveComparisonPdf(
        ctx,
        'mem://cmp2.pdf',
        'Shop',
        boardName: 'GSB-01',
        capturedAt: at,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('saved_pdf_close')));
      await tester.pumpAndSettle();
      await saveComparisonPdf(
        ctx,
        'mem://cmp2.pdf',
        'Shop',
        boardName: 'GSB-02',
        capturedAt: at,
      );
      await tester.pumpAndSettle();
      expect(sink.saved.map((s) => s.name).toSet(), hasLength(2));
      expect(sink.saved.any((s) => s.name.contains(' (1)')), isFalse);
    });

    testWidgets('a missing stored PDF saves nothing and does not crash', (
      tester,
    ) async {
      final ctx = await host(tester);
      await saveComparisonPdf(
        ctx,
        'mem://gone.pdf',
        'Shop',
        capturedAt: DateTime(2026, 12, 1),
      );
      await tester.pumpAndSettle();
      expect(sink.saved, isEmpty);
      expect(find.byKey(const Key('saved_pdf_dialog')), findsNothing);
    });

    testWidgets('viewer icon is labelled Download; double tap saves once', (
      tester,
    ) async {
      final slow = _SlowSink();
      FileSaver.sink = slow;
      final c = await _controller();
      final b = _addComplete(c, 'GSB_SINGLE');
      final shop = c.shop(_shop)!;
      final cap = PreviewCapture(
        id: 'cap1',
        kind: CaptureKind.live,
        projectId: shop.projectId,
        taskId: shop.taskId,
        shopId: _shop,
        groupId: b.id,
        unitId: b.units.first.id,
        path: '/no/such/cap1.png',
        createdAt: DateTime(2026, 12, 1, 14, 30),
        info: {'comparisonPdf': 'mem://cmp3.pdf'},
      );
      putMem('mem://cmp3.pdf', _pdf(30));
      await tester.pumpWidget(
        ChangeNotifierProvider<AppController>.value(
          value: c,
          child: MaterialApp(
            home: PreviewViewerScreen(board: b, capture: cap),
          ),
        ),
      );
      await tester.pump();
      final icon = find.byKey(const ValueKey('open-comparison-pdf'));
      expect(
        tester.widget<IconButton>(icon).tooltip,
        'Download Day / Night comparison PDF',
      );
      await tester.tap(icon);
      await tester.pump();
      await tester.tap(icon, warnIfMissed: false);
      await tester.pump();
      slow.gate.complete();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(slow.saved, hasLength(1));
      expect(slow.saved.single.name, contains('GSB_Day_Night_'));
      expect(slow.saved.single.name, endsWith('_20261201_1430.pdf'));
    });
  });

  group('Combined / Separate sheet text in Tamil and English', () {
    Future<void> openSheet(
      WidgetTester t,
      AppController c, {
      required bool tamil,
    }) async {
      t.view.physicalSize = const Size(1080, 2600);
      t.view.devicePixelRatio = 3;
      addTearDown(t.view.reset);
      await t.pumpWidget(
        ChangeNotifierProvider<AppController>.value(
          value: c,
          child: MaterialApp(
            locale: Locale(tamil ? 'ta' : 'en'),
            supportedLocales: AppLocalizations.supportedLocales,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            theme: AppTheme.light(),
            home: Scaffold(
              body: SingleChildScrollView(
                child: RecceReportCard(
                  shopId: _shop,
                  service: _svc(<String, Uint8List>{}),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      await t.tap(find.byKey(const Key('recce_pdf_download')));
      await t.pumpAndSettle();
    }

    String subtitleOf(WidgetTester t, String id) {
      final w = t
          .widget<RadioListTile<String>>(find.byKey(Key('scope_$id')))
          .subtitle!;
      return (w as Text).data!;
    }

    String titleOf(WidgetTester t, String id) {
      final w = t
          .widget<RadioListTile<String>>(find.byKey(Key('scope_$id')))
          .title!;
      return (w as Text).data!;
    }

    Future<(Board, Board)> twoGroups(AppController c) async {
      final done = _addComplete(c, 'GSB_SINGLE');
      final open = c.addMediaGroups(_shop, [
        MediaGroupPlan(
          SignageCatalog.mediaOptions.firstWhere((o) => o.key == 'ACRYLIC'),
          1,
        ),
      ]).single;
      return (done, open);
    }

    testWidgets('Tamil: sheet strings and the card text are Tamil', (
      tester,
    ) async {
      final c = await _controller();
      final (done, open) = await twoGroups(c);
      await openSheet(tester, c, tamil: true);
      expect(titleOf(tester, done.id), startsWith('தனி PDF – '));
      expect(titleOf(tester, open.id), startsWith('தனி PDF – '));
      final ok = subtitleOf(tester, done.id);
      expect(ok, contains('நிறைவடைந்தது'));
      expect(ok, contains('பலகை'));
      expect(ok, isNot(contains('Completed')));
      expect(ok, isNot(contains('board')));
      final blocked = subtitleOf(tester, open.id);
      expect(blocked, contains('நடைபெறுகிறது'), reason: 'status is Tamil');
      expect(blocked, isNot(contains('In progress')));
      expect(find.textContaining('Separate PDF'), findsNothing);

      Navigator.of(tester.element(find.byKey(const Key('scope_go')))).pop();
      await tester.pumpAndSettle();
      final reason = tester
          .widget<Text>(find.byKey(const Key('recce_report_reason')))
          .data!;
      expect(reason, contains('மீடியா வகைகளில்'));
      expect(reason, isNot(contains('media type(s)')));
    });

    for (final tamil in [false, true]) {
      testWidgets('quantity above one uses the plural line (${tamil ? 'Tamil' : 'English'})', (
        tester,
      ) async {
        final c = await _controller();
        final (b, _) = await twoGroups(c);
        b.quantity = 2;
        completeAnswers(b);
        addValidEvidence(c, _shop, b);
        expect(c.boardIssues(b), isEmpty);
        await openSheet(tester, c, tamil: tamil);
        final sub = subtitleOf(tester, b.id);
        if (tamil) {
          expect(sub, startsWith('${b.name} · 2 '));
          expect(sub, contains('பலகைகள்'));
        } else {
          expect(sub, '${b.name} · 2 boards · Completed');
        }
      });
    }

    testWidgets('English text is unchanged', (tester) async {
      final c = await _controller();
      final (done, open) = await twoGroups(c);
      await openSheet(tester, c, tamil: false);
      expect(titleOf(tester, done.id), startsWith('Separate PDF – '));
      expect(subtitleOf(tester, done.id), '${done.name} · 1 board · Completed');
      expect(subtitleOf(tester, open.id), startsWith('In progress – '));
      Navigator.of(tester.element(find.byKey(const Key('scope_go')))).pop();
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(find.byKey(const Key('recce_report_reason'))).data,
        '1 of 2 media type(s) complete – their separate PDF is available. '
        'The combined PDF needs every media type completed.',
      );
    });
  });
}

/// A sink whose save waits until [gate] is completed (a slow disk write).
class _SlowSink extends FakeFileSink {
  Completer<void> gate = Completer<void>();

  @override
  Future<SavedFile> savePdf(Uint8List bytes, String fileName) async {
    await gate.future;
    return super.savePdf(bytes, fileName);
  }
}
