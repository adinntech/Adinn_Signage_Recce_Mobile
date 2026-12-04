import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/data/catalog/signage_catalog.dart';
import 'package:signage_recce/data/mock/mock_seed.dart';
import 'package:signage_recce/data/models/models.dart';
import 'package:signage_recce/data/models/photo_requirement.dart';
import 'package:signage_recce/data/storage/local_store.dart';
import 'package:signage_recce/features/board/media_tabs.dart';
import 'package:signage_recce/features/notes/other_spec_dialog.dart';
import 'package:signage_recce/features/shop/add_media_sheet.dart';
import 'package:signage_recce/features/shop/shop_detail_screen.dart';
import 'package:signage_recce/l10n/l10n.dart';
import 'package:signage_recce/state/app_controller.dart';

import 'support/evidence_fixture.dart';

/// Add Media Type rules: NLB Single Side / Double Side are two subtypes of ONE
/// NLB media (a shop holds one of them), GSB single / double stay independent,
/// a quantity-2 group needs a photo per board, and "+ Other" really adds a
/// custom media group. Offline (local) data only; no backend.

const _shop = 's_lakshmi';

Future<AppController> _vendor() async {
  final c = AppController(store: MemoryLocalStore());
  await c.init();
  c.loginWithPin(DemoAccounts.vendorPin);
  c.shop(_shop)!.boards.clear();
  return c;
}

MediaOption _o(String key) =>
    SignageCatalog.mediaOptions.firstWhere((o) => o.key == key);

MediaGroupPlan _p(String key, [int qty = 1]) => MediaGroupPlan(_o(key), qty);

String _snapshot(Board b) => jsonEncode(b.toJson());

void _phone(WidgetTester t, {double h = 1600, double w = 360}) {
  t.view.physicalSize = Size(w * 3, h * 3);
  t.view.devicePixelRatio = 3;
  addTearDown(t.view.reset);
}

Widget _host(AppController c, Widget child, {Locale? locale}) =>
    ChangeNotifierProvider<AppController>.value(
      value: c,
      child: MaterialApp(
        theme: AppTheme.light(),
        locale: locale,
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        home: child,
      ),
    );

/// Opens the sheet from a button and records what it returns.
Future<List<AddMediaResult?>> _openSheet(
  WidgetTester tester, {
  Set<String> existing = const {},
  Locale? locale,
}) async {
  final results = <AddMediaResult?>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.light(),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Builder(
        builder: (ctx) => Scaffold(
          body: Center(
            child: TextButton(
              key: const Key('open'),
              onPressed: () async =>
                  results.add(await showAddMediaSheet(ctx, existing: existing)),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const Key('open')));
  await tester.pumpAndSettle();
  return results;
}

Future<void> _tap(WidgetTester tester, String key) async {
  final f = find.byKey(Key(key));
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

bool _enabled(WidgetTester tester, String key) {
  final w = tester.widget<InkWell>(
    find.descendant(
      of: find.byKey(Key(key)),
      matching: find.byType(InkWell),
    ),
  );
  return w.onTap != null;
}

Annotation _mark(String id, String unitId) => Annotation(
  id: id,
  type: AnnotationType.rectangle,
  itemId: unitId,
  w: 40,
  h: 30,
);

SitePhoto _photo(String id, String path, {List<Annotation> marks = const [], List<String> units = const []}) =>
    SitePhoto(
      id: id,
      path: path,
      label: 'Front view',
      capturedAt: DateTime(2026),
      width: 1000,
      height: 800,
      annotations: marks,
      unitIds: units,
    );

VoiceNote _voice() => VoiceNote(
  id: 'vn1',
  path: '/tmp/x.m4a',
  durationMs: 2500,
  createdAt: DateTime(2026),
);

void main() {
  group('NLB is one media with one subtype per shop (option state)', () {
    test('NLB single added: only that option is blocked, Double Side and others stay open', () async {
      final c = await _vendor();
      c.addMediaGroups(_shop, [_p('NLB_SINGLE_FRAME')]);
      final keys = existingMediaKeys(c.shop(_shop)!);
      expect(keys, {'NLB_SINGLE_FRAME'});
      final single = mediaOptionBlock(_o('NLB_SINGLE_FRAME'), keys, const []);
      expect(single!.reason, 'already added');
      expect(mediaOptionBlock(_o('NLB_BOX_FRAME'), keys, const []), isNull);
      for (final k in ['GSB_SINGLE', 'GSB_DOUBLE', 'FOAM_VINYL', 'ACRYLIC', 'OWV', 'PLAIN_VINYL', 'MDF']) {
        expect(mediaOptionBlock(_o(k), keys, const []), isNull, reason: k);
      }
    });

    test('NLB double added: only Double Side is blocked, Single Side stays open', () async {
      final c = await _vendor();
      c.addMediaGroups(_shop, [_p('NLB_BOX_FRAME')]);
      final keys = existingMediaKeys(c.shop(_shop)!);
      expect(keys, {'NLB_BOX_FRAME'});
      expect(
        mediaOptionBlock(_o('NLB_BOX_FRAME'), keys, const [])!.reason,
        'already added',
      );
      expect(mediaOptionBlock(_o('NLB_SINGLE_FRAME'), keys, const []), isNull);
    });

    test('an NLB board of quantity 2 (the phone case) does NOT block the other NLB side', () async {
      final c = await _vendor();
      c.addMediaGroups(_shop, [_p('NLB_SINGLE_FRAME', 2), _p('FOAM_VINYL')]);
      final keys = existingMediaKeys(c.shop(_shop)!);
      expect(keys, {'NLB_SINGLE_FRAME', 'FOAM_VINYL'});
      expect(mediaOptionBlock(_o('NLB_SINGLE_FRAME'), keys, const []), isNotNull);
      expect(mediaOptionBlock(_o('NLB_BOX_FRAME'), keys, const []), isNull);
      expect(mediaOptionBlock(_o('FOAM_VINYL'), keys, const []), isNotNull);
    });

    test('an NLB board from the server (no recorded subtype) only blocks its own side', () async {
      final c = await _vendor();
      final s = c.shop(_shop)!;
      // No subtype, sidedness unknown: stands for the single side.
      s.boards.add(Board(id: 'n1', name: 'NLB-01', mediaCode: 'NLB'));
      var keys = existingMediaKeys(s);
      expect(keys, {'NLB_SINGLE_FRAME'});
      expect(mediaOptionBlock(_o('NLB_BOX_FRAME'), keys, const []), isNull);
      // No subtype but double sided: the double side.
      s.boards
        ..clear()
        ..add(Board(id: 'n2', name: 'NLB-01', mediaCode: 'NLB', doubleSided: true));
      keys = existingMediaKeys(s);
      expect(keys, {'NLB_BOX_FRAME'});
      expect(mediaOptionBlock(_o('NLB_SINGLE_FRAME'), keys, const []), isNull);
    });

    test('a legacy shop that already has BOTH NLB subtypes does not crash', () async {
      final c = await _vendor();
      final s = c.shop(_shop)!;
      s.boards.addAll([
        Board(id: 'n1', name: 'NLB 01', mediaCode: 'NLB', nlbSubtype: 'NLB_SINGLE_FRAME', doubleSided: false),
        Board(id: 'n2', name: 'NLB 02', mediaCode: 'NLB', nlbSubtype: 'NLB_BOX_FRAME', doubleSided: true),
      ]);
      final keys = existingMediaKeys(s);
      expect(keys, {'NLB_SINGLE_FRAME', 'NLB_BOX_FRAME'});
      expect(mediaOptionBlock(_o('NLB_SINGLE_FRAME'), keys, const [])!.reason, 'already added');
      expect(mediaOptionBlock(_o('NLB_BOX_FRAME'), keys, const [])!.reason, 'already added');
      expect(() => c.addMediaGroups(_shop, [_p('NLB_SINGLE_FRAME')]), throwsArgumentError);
      expect(s.boards, hasLength(2));
    });

    test('selecting one NLB option blocks the other; unselecting frees it', () {
      const none = <String>{};
      expect(mediaOptionBlock(_o('NLB_BOX_FRAME'), none, const []), isNull);
      final blocked = mediaOptionBlock(_o('NLB_BOX_FRAME'), none, ['NLB_SINGLE_FRAME']);
      expect(blocked!.reason, '{0} is selected');
      expect(blocked.args, ['NLB Single Side']);
      // The selected one itself stays tappable (to unselect).
      expect(mediaOptionBlock(_o('NLB_SINGLE_FRAME'), none, ['NLB_SINGLE_FRAME']), isNull);
      // And the other way round.
      expect(mediaOptionBlock(_o('NLB_SINGLE_FRAME'), none, ['NLB_BOX_FRAME']), isNotNull);
      // Unselected again: both free.
      expect(mediaOptionBlock(_o('NLB_BOX_FRAME'), none, const []), isNull);
      expect(mediaOptionBlock(_o('NLB_SINGLE_FRAME'), none, const []), isNull);
    });

    test('GSB single selected disables GSB double in the sheet (and back); other media never block each other', () async {
      const none = <String>{};
      expect(mediaOptionBlock(_o('GSB_DOUBLE'), none, ['GSB_SINGLE'])!.reason, '{0} is selected');
      expect(mediaOptionBlock(_o('GSB_SINGLE'), none, ['GSB_DOUBLE'])!.reason, '{0} is selected');
      expect(mediaOptionBlock(_o('GSB_SINGLE'), none, ['GSB_SINGLE']), isNull);
      expect(mediaOptionBlock(_o('FOAM_VINYL'), none, ['NLB_SINGLE_FRAME', 'GSB_SINGLE']), isNull);
      // GSB single added: only GSB single is blocked.
      final c = await _vendor();
      c.addMediaGroups(_shop, [_p('GSB_SINGLE')]);
      final keys = existingMediaKeys(c.shop(_shop)!);
      expect(mediaOptionBlock(_o('GSB_SINGLE'), keys, const []), isNotNull);
      expect(mediaOptionBlock(_o('GSB_DOUBLE'), keys, const []), isNull);
      expect(mediaOptionBlock(_o('NLB_SINGLE_FRAME'), keys, const []), isNull);
    });
  });

  group('NLB rule in the data layer', () {
    test('both NLB subtypes in one request are rejected (no partial creation)', () async {
      final c = await _vendor();
      final s = c.shop(_shop)!;
      expect(
        SignageCatalog.validateGroupPlans(2, [_p('NLB_SINGLE_FRAME'), _p('NLB_BOX_FRAME')]),
        SignageCatalog.nlbOnlyOneSubtypeMessage,
      );
      expect(
        () => c.addMediaGroups(_shop, [_p('FOAM_VINYL'), _p('NLB_SINGLE_FRAME'), _p('NLB_BOX_FRAME')]),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            SignageCatalog.nlbOnlyOneSubtypeMessage,
          ),
        ),
      );
      expect(s.boards, isEmpty, reason: 'Foam Vinyl was not created either');
    });

    test('the SAME NLB side cannot be added twice; the other side can join an existing NLB', () async {
      final c = await _vendor();
      final s = c.shop(_shop)!;
      c.addMediaGroups(_shop, [_p('NLB_SINGLE_FRAME', 2)]);
      final before = [for (final b in s.boards) _snapshot(b)];
      expect(
        () => c.addMediaGroups(_shop, [_p('FOAM_VINYL'), _p('NLB_SINGLE_FRAME')]),
        throwsA(
          isA<ArgumentError>().having(
            (e) => e.message,
            'message',
            'NLB is already added to this shop.',
          ),
        ),
      );
      expect([for (final b in s.boards) _snapshot(b)], before, reason: 'existing boards untouched, nothing added');
      final box = c.addMediaGroups(_shop, [_p('NLB_BOX_FRAME')]).single;
      expect(box.nlbSubtype, 'NLB_BOX_FRAME');
      expect(box.doubleSided, true);
      expect(s.boards.where((b) => b.mediaCode == 'NLB'), hasLength(2));
      expect(existingMediaKeys(s), {'NLB_SINGLE_FRAME', 'NLB_BOX_FRAME'});
    });

    test('allowed combinations: GSB single + double, Foam Vinyl + one NLB, NLB again after its boards are removed', () async {
      final c = await _vendor();
      final s = c.shop(_shop)!;
      final made = c.addMediaGroups(_shop, [_p('GSB_SINGLE'), _p('GSB_DOUBLE'), _p('FOAM_VINYL'), _p('NLB_BOX_FRAME')]);
      expect(made.map((b) => b.mediaCode), ['GSB', 'GSB', 'FOAM_VINYL', 'NLB']);
      expect(made[0].doubleSided, false);
      expect(made[1].doubleSided, true);
      expect(made[3].nlbSubtype, 'NLB_BOX_FRAME');
      expect(made[3].doubleSided, true);
      expect(s.boards, hasLength(4));
      expect(SignageCatalog.validateGroupPlans(2, [_p('GSB_SINGLE'), _p('GSB_DOUBLE')]), isNull);
      // Removing the NLB board frees NLB again (the rule is about what the shop HAS).
      s.boards.remove(made[3]);
      expect(mediaOptionBlock(_o('NLB_SINGLE_FRAME'), existingMediaKeys(s), const []), isNull);
      expect(c.addMediaGroups(_shop, [_p('NLB_SINGLE_FRAME')]).single.nlbSubtype, 'NLB_SINGLE_FRAME');
    });

    test('selection order is kept and existing boards are never touched', () async {
      final c = await _vendor();
      final s = c.shop(_shop)!;
      final first = c.addMediaGroups(_shop, [_p('ACRYLIC')]).single;
      final snap = _snapshot(first);
      final made = c.addMediaGroups(_shop, [_p('MDF'), _p('GSB_DOUBLE'), _p('NLB_SINGLE_FRAME')]);
      expect(made.map((b) => b.mediaCode), ['MDF', 'GSB', 'NLB']);
      expect(s.boards.map((b) => b.id), [first.id, ...made.map((b) => b.id)]);
      expect(_snapshot(first), snap);
      expect(made.map((b) => b.id).toSet(), hasLength(3));
    });
  });

  group('a media group of quantity 2 needs a photo for each board', () {
    test('NLB single x2 starts with two boards, none marked', () async {
      final c = await _vendor();
      final b = c.addMediaGroups(_shop, [_p('NLB_SINGLE_FRAME', 2)]).single;
      expect(b.quantity, 2);
      expect(b.activeUnits, hasLength(2));
      final r = b.photoRequirement;
      expect(r.totalUnits, 2);
      expect(r.markedCount, 0);
      expect(r.isComplete, isFalse);
    });

    test('both boards marked on the SAME photo is not enough', () async {
      final c = await _vendor();
      final b = c.addMediaGroups(_shop, [_p('NLB_SINGLE_FRAME', 2)]).single;
      final u1 = b.units[0].id, u2 = b.units[1].id;
      b.photos.addAll([
        _photo('1', 'demo://1', marks: [_mark('m1', u1), _mark('m2', u2)]),
        _photo('2', 'demo://2'),
      ]);
      final r = b.photoRequirement;
      expect(r.isComplete, isFalse);
      expect(r.markedCount, 1);
      expect(r.missingUnitIds, [u2]);
      // The blocking issue names the board that still needs its own marked photo.
      final issue = c.boardIssueDetails(b).where((i) => i.section == IssueSection.photos && i.text.contains('marked photo'));
      expect(issue.map((i) => i.text), ['${b.unitTitle(b.units[1])} requires at least one marked photo.']);
      expect(issue.single.unitId, u2);
      // Completion on the media tab and the report readiness follow.
      expect(mediaTabStatus(c, b), isNot(MediaTabStatus.completed));
    });

    test('each board marked on its own photo is complete', () async {
      final c = await _vendor();
      final b = c.addMediaGroups(_shop, [_p('NLB_SINGLE_FRAME', 2)]).single;
      final u1 = b.units[0].id, u2 = b.units[1].id;
      b.photos.addAll([
        _photo('1', 'demo://1', marks: [_mark('m1', u1)], units: [u1]),
        _photo('2', 'demo://2', marks: [_mark('m2', u2)], units: [u2]),
        _photo('3', 'demo://3', units: [u1]),
        _photo('4', 'demo://4', units: [u2]),
      ]);
      final r = b.photoRequirement;
      expect(r.isComplete, isTrue);
      expect(r.markedCount, 2);
      expect(c.boardIssueDetails(b).where((i) => i.section == IssueSection.photos), isEmpty);
    });

    test('a board marked on any photo but never the same photo as another board', () async {
      final c = await _vendor();
      final b = c.addMediaGroups(_shop, [_p('NLB_BOX_FRAME', 3)]).single;
      final ids = [for (final u in b.units) u.id];
      // Board 1 marked on photos 1 and 2, board 2 only on photo 1, board 3 only on photo 3:
      // an assignment exists (1 -> photo 2, 2 -> photo 1, 3 -> photo 3).
      b.photos.addAll([
        _photo('1', 'demo://1', marks: [_mark('a', ids[0]), _mark('b', ids[1])]),
        _photo('2', 'demo://2', marks: [_mark('c', ids[0])]),
        _photo('3', 'demo://3', marks: [_mark('d', ids[2])]),
      ]);
      expect(b.photoRequirement.markedCount, 3, reason: 'every board can be given a marked photo of its own');
      expect(b.photoRequirement.missingUnitIds, isEmpty);
      // Each board also needs two photos of its own: here each owns one marked photo, so all three are short.
      expect(b.photoRequirement.isComplete, isFalse);
      // Only two photos for three boards: one board is always left over.
      b.photos.removeLast();
      expect(b.photoRequirement.isComplete, isFalse);
      expect(b.photoRequirement.markedCount, 2);
      expect(b.photoRequirement.missingUnitIds, hasLength(1));
    });

    test('the same picture twice counts once: it cannot be two boards photos', () async {
      final c = await _vendor();
      final b = c.addMediaGroups(_shop, [_p('NLB_SINGLE_FRAME', 2)]).single;
      b.photos.addAll([
        _photo('1', 'demo://1', marks: [_mark('m1', b.units[0].id)]),
        _photo('2', 'demo://1', marks: [_mark('m2', b.units[1].id)]),
      ]);
      expect(b.photoRequirement.photoCount, 1, reason: 'same file = one photo');
      expect(b.photoRequirement.isComplete, isFalse);
    });

    test('a single board is unchanged: one marked photo + a second photo', () async {
      final c = await _vendor();
      final b = c.addMediaGroups(_shop, [_p('NLB_SINGLE_FRAME')]).single;
      b.photos.addAll([
        _photo('1', 'demo://1', marks: [_mark('m1', b.units.single.id)]),
        _photo('2', 'demo://2'),
      ]);
      expect(b.photoRequirement.isComplete, isTrue);
    });

    test('the shared evidence fixture gives every board its own photo', () async {
      final c = await _vendor();
      final b = c.addMediaGroups(_shop, [_p('NLB_SINGLE_FRAME', 3)]).single;
      addValidEvidence(c, _shop, b);
      expect(b.photos, hasLength(3));
      expect(b.photoRequirement.isComplete, isTrue);
    });
  });

  group('Other media (data layer)', () {
    test('text creates ONE custom group that shows in the shop; voice-only too; empty is rejected', () async {
      final c = await _vendor();
      final s = c.shop(_shop)!;
      expect(() => c.addOtherMedia(_shop, CustomSpec(text: '   ')), throwsArgumentError);
      expect(s.boards, isEmpty);
      final a = c.addOtherMedia(_shop, CustomSpec(text: 'Hanging neon sign'));
      expect(s.boards, [a]);
      expect(a.mediaCode, SignageCatalog.otherMedia);
      expect(a.customMedia!.text, 'Hanging neon sign');
      expect(a.name, 'Other 01');
      expect(mediaTabLabel(a, s.boards), 'Other');
      final v = c.addOtherMedia(_shop, CustomSpec(voice: _voice()));
      expect(s.boards, [a, v]);
      expect(v.name, 'Other 02');
      expect(v.customMedia!.hasVoice, isTrue);
    });

    test('a read-only recce adds nothing', () async {
      final c = await _vendor();
      final s = c.shop(_shop)!;
      s.status = RecceStatus.approved;
      expect(() => c.addOtherMedia(_shop, CustomSpec(text: 'x')), throwsStateError);
      expect(s.boards, isEmpty);
    });
  });

  group('Add Media sheet', () {
    testWidgets('Continue is disabled until something is selected', (tester) async {
      _phone(tester);
      await _openSheet(tester);
      expect(tester.widget<FilledButton>(find.byKey(const Key('sheet_next'))).onPressed, isNull);
      await _tap(tester, 'opt_FOAM_VINYL');
      expect(tester.widget<FilledButton>(find.byKey(const Key('sheet_next'))).onPressed, isNotNull);
      await _tap(tester, 'opt_FOAM_VINYL');
      expect(tester.widget<FilledButton>(find.byKey(const Key('sheet_next'))).onPressed, isNull);
    });

    testWidgets('NLB Single already in the shop: only that row is disabled, Double Side stays open', (tester) async {
      _phone(tester);
      await _openSheet(tester, existing: const {'NLB_SINGLE_FRAME', 'FOAM_VINYL'});
      expect(_enabled(tester, 'opt_NLB_SINGLE_FRAME'), isFalse);
      expect(_enabled(tester, 'opt_NLB_BOX_FRAME'), isTrue);
      expect(_enabled(tester, 'opt_FOAM_VINYL'), isFalse);
      expect(_enabled(tester, 'opt_GSB_SINGLE'), isTrue);
      expect(find.text('NLB Single Side · already added'), findsOneWidget);
      expect(find.textContaining('already added as'), findsNothing);
      expect(find.text('Foam Vinyl · already added'), findsOneWidget);
      // Tapping a disabled row selects nothing.
      await tester.tap(find.byKey(const Key('opt_NLB_SINGLE_FRAME')), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(tester.widget<FilledButton>(find.byKey(const Key('sheet_next'))).onPressed, isNull);
    });

    testWidgets('NLB Double in the shop: only the Double row is disabled', (tester) async {
      _phone(tester);
      await _openSheet(tester, existing: const {'NLB_BOX_FRAME'});
      expect(_enabled(tester, 'opt_NLB_SINGLE_FRAME'), isTrue);
      expect(_enabled(tester, 'opt_NLB_BOX_FRAME'), isFalse);
      expect(find.text('NLB Double Side · already added'), findsOneWidget);
    });

    testWidgets('selecting one NLB option disables the other; unselecting enables it again', (tester) async {
      _phone(tester);
      final results = await _openSheet(tester);
      expect(_enabled(tester, 'opt_NLB_BOX_FRAME'), isTrue);
      await _tap(tester, 'opt_NLB_SINGLE_FRAME');
      expect(_enabled(tester, 'opt_NLB_SINGLE_FRAME'), isTrue, reason: 'can still be unselected');
      expect(_enabled(tester, 'opt_NLB_BOX_FRAME'), isFalse);
      expect(find.text('NLB Double Side · NLB Single Side is selected'), findsOneWidget);
      // A tap on the disabled one changes nothing.
      await tester.tap(find.byKey(const Key('opt_NLB_BOX_FRAME')), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.check_box), findsOneWidget);
      // Unselect: the other one is free again, and can be chosen instead.
      await _tap(tester, 'opt_NLB_SINGLE_FRAME');
      expect(_enabled(tester, 'opt_NLB_BOX_FRAME'), isTrue);
      expect(find.textContaining('is selected'), findsNothing);
      await _tap(tester, 'opt_NLB_BOX_FRAME');
      expect(_enabled(tester, 'opt_NLB_SINGLE_FRAME'), isFalse);
      expect(find.text('NLB Single Side · NLB Double Side is selected'), findsOneWidget);
      await _tap(tester, 'sheet_next');
      expect(results.single!.plans.map((p) => p.option.key), ['NLB_BOX_FRAME']);
    });

    testWidgets('GSB Single selected disables GSB Double (and back); Foam Vinyl + one NLB combined; tap order kept', (tester) async {
      _phone(tester);
      final results = await _openSheet(tester);
      await _tap(tester, 'opt_GSB_DOUBLE');
      expect(_enabled(tester, 'opt_GSB_DOUBLE'), isTrue, reason: 'can still be unselected');
      expect(_enabled(tester, 'opt_GSB_SINGLE'), isFalse);
      expect(find.text('GSB Single Side · GSB Double Side is selected'), findsOneWidget);
      await _tap(tester, 'opt_GSB_DOUBLE');
      expect(_enabled(tester, 'opt_GSB_SINGLE'), isTrue);
      await _tap(tester, 'opt_GSB_DOUBLE');
      await _tap(tester, 'opt_FOAM_VINYL');
      await _tap(tester, 'opt_NLB_SINGLE_FRAME');
      await _tap(tester, 'sheet_next');
      expect(results, hasLength(1));
      expect(results.single!.plans.map((p) => p.option.key), [
        'GSB_DOUBLE',
        'FOAM_VINYL',
        'NLB_SINGLE_FRAME',
      ]);
      expect(results.single!.plans.every((p) => p.quantity == 1), isTrue);
      expect(results.single!.other, isNull);
    });

    testWidgets('a double tap on Continue returns the result once', (tester) async {
      _phone(tester);
      final results = await _openSheet(tester);
      await _tap(tester, 'opt_ACRYLIC');
      final next = find.byKey(const Key('sheet_next'));
      await tester.tap(next);
      await tester.tap(next, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(results, hasLength(1));
      expect(results.single!.plans, hasLength(1));
    });

    testWidgets('Cancel returns nothing', (tester) async {
      _phone(tester);
      final results = await _openSheet(tester);
      await _tap(tester, 'opt_ACRYLIC');
      await _tap(tester, 'sheet_cancel');
      expect(results, [null]);
    });

    testWidgets('Tamil: labels and the reasons are translated', (tester) async {
      // Wide: the test font is wider than the real one.
      _phone(tester, w: 600);
      await _openSheet(
        tester,
        existing: const {'NLB_SINGLE_FRAME'},
        locale: const Locale('ta'),
      );
      expect(find.textContaining('already added'), findsNothing);
      expect(find.textContaining('ஏற்கனவே சேர்க்கப்பட்டது'), findsNWidgets(1));
      expect(find.textContaining('NLB ஒற்றைச் சட்டகம்'), findsWidgets);
    });
  });

  group('"+ Other" through the real sheet and dialog', () {
    Widget launcher(AppController c, List<List<Board>> out) => _host(
      c,
      Builder(
        builder: (ctx) => Scaffold(
          body: TextButton(
            key: const Key('go'),
            onPressed: () async => out.add(await runAddMedia(ctx, c, _shop)),
            child: const Text('go'),
          ),
        ),
      ),
    );

    Future<void> openOther(WidgetTester tester) async {
      await tester.tap(find.byKey(const Key('go')));
      await tester.pumpAndSettle();
    }

    testWidgets('tap + Other, type, confirm: one custom group in the shop and in the tabs', (tester) async {
      _phone(tester);
      final c = await _vendor();
      final s = c.shop(_shop)!;
      final out = <List<Board>>[];
      await tester.pumpWidget(launcher(c, out));
      await openOther(tester);
      await _tap(tester, 'opt_OTHER');
      await tester.enterText(find.byKey(const Key('other_text')), 'Glass fin sign');
      await tester.tap(find.byKey(const Key('other_save')));
      await tester.pumpAndSettle();
      expect(out.single, hasLength(1));
      expect(s.boards, hasLength(1));
      final b = s.boards.single;
      expect(b.mediaCode, SignageCatalog.otherMedia);
      expect(b.customMedia!.text, 'Glass fin sign');
      expect(identical(out.single.single, b), isTrue);
      expect(mediaTabLabel(b, s.boards), 'Other');
      expect(find.byType(AddMediaSheet), findsNothing, reason: 'sheet closed');
      expect(find.byType(AlertDialog), findsNothing);
    });

    testWidgets('empty text keeps the dialog open and creates nothing', (tester) async {
      _phone(tester);
      final c = await _vendor();
      final s = c.shop(_shop)!;
      await tester.pumpWidget(launcher(c, []));
      await openOther(tester);
      await _tap(tester, 'opt_OTHER');
      await tester.enterText(find.byKey(const Key('other_text')), '    ');
      await tester.tap(find.byKey(const Key('other_save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('other_error')), findsOneWidget);
      expect(s.boards, isEmpty);
      await tester.tap(find.byKey(const Key('other_cancel')));
      await tester.pumpAndSettle();
      expect(find.byType(AddMediaSheet), findsOneWidget, reason: 'cancel returns to the sheet');
      expect(s.boards, isEmpty);
    });

    testWidgets('the description is limited to ${CustomSpec.maxTextLength} characters', (tester) async {
      _phone(tester);
      final c = await _vendor();
      await tester.pumpWidget(launcher(c, []));
      await openOther(tester);
      await _tap(tester, 'opt_OTHER');
      await tester.enterText(find.byKey(const Key('other_text')), 'x' * 400);
      await tester.pump();
      expect(
        tester.widget<TextField>(find.byKey(const Key('other_text'))).controller!.text.length,
        CustomSpec.maxTextLength,
      );
    });

    testWidgets('media types selected in the sheet are created together with Other', (tester) async {
      _phone(tester);
      final c = await _vendor();
      final s = c.shop(_shop)!;
      final out = <List<Board>>[];
      await tester.pumpWidget(launcher(c, out));
      await openOther(tester);
      await _tap(tester, 'opt_FOAM_VINYL');
      await _tap(tester, 'opt_NLB_BOX_FRAME');
      await _tap(tester, 'opt_OTHER');
      await tester.enterText(find.byKey(const Key('other_text')), 'Totem');
      await tester.tap(find.byKey(const Key('other_save')));
      await tester.pumpAndSettle();
      expect(s.boards.map((b) => b.mediaCode), ['FOAM_VINYL', 'NLB', 'OTHER']);
      expect(out.single.map((b) => b.mediaCode), ['FOAM_VINYL', 'NLB', 'OTHER']);
    });

    testWidgets('voice-only Other (recording) creates the group', (tester) async {
      _phone(tester);
      voiceCaptureFactory = () => _FakeCapture(
        take: const VoiceTake('/tmp/v.m4a', Duration(seconds: 3)),
      );
      addTearDown(() => voiceCaptureFactory = DeviceVoiceCapture.new);
      final c = await _vendor();
      final s = c.shop(_shop)!;
      await tester.pumpWidget(launcher(c, []));
      await openOther(tester);
      await _tap(tester, 'opt_OTHER');
      await tester.tap(find.byKey(const Key('other_record')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('other_record'))); // stop
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('other_save')));
      await tester.pumpAndSettle();
      expect(s.boards, hasLength(1));
      expect(s.boards.single.customMedia!.text, isEmpty);
      expect(s.boards.single.customMedia!.hasVoice, isTrue);
    });

    testWidgets('a read-only recce adds nothing and says why', (tester) async {
      _phone(tester);
      final c = await _vendor();
      final s = c.shop(_shop)!;
      final out = <List<Board>>[];
      await tester.pumpWidget(launcher(c, out));
      s.status = RecceStatus.approved;
      await openOther(tester);
      expect(find.byType(AddMediaSheet), findsNothing, reason: 'not editable: the sheet does not open');
      expect(out.single, isEmpty);
      expect(s.boards, isEmpty);
    });

    testWidgets('Shop Details: + Add media type -> Other shows in Signage requirements', (tester) async {
      _phone(tester, h: 2000);
      final c = await _vendor();
      await tester.pumpWidget(_host(c, const ShopDetailScreen(shopId: _shop)));
      await tester.pumpAndSettle();
      expect(find.text('Signage requirements (0)'), findsOneWidget);
      await _tap(tester, 'add_board');
      await _tap(tester, 'opt_OTHER');
      await tester.enterText(find.byKey(const Key('other_text')), 'Banner stand');
      await tester.tap(find.byKey(const Key('other_save')));
      await tester.pumpAndSettle();
      // The new group opens in the editor; going back shows it in the list.
      expect(c.shop(_shop)!.boards, hasLength(1));
      expect(c.shop(_shop)!.boards.single.customMedia!.text, 'Banner stand');
    });
  });
}

class _FakeCapture implements VoiceCapture {
  _FakeCapture({this.take});
  VoiceTake? take;

  @override
  Future<String?> prepare(BuildContext context) async => null;
  @override
  Future<void> start() async {}
  @override
  Future<VoiceTake?> stop() async => take;
  @override
  Future<void> cancel() async {}
  @override
  void dispose() {}
}
