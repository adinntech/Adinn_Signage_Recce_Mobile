import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/features/live_recce/presentation/shop_refusal_section.dart';
import 'package:signage_recce/l10n/app_localizations.dart';

/// Top refusal banner of a live shop (2026-12-26): the refusal, not the recce status, says what the shop is waiting for.
/// Synthetic data only.
Map<String, dynamic> _block(String? status, {String? decidedRole, String? revertRole}) => {
      'status': status,
      'active': status == 'PENDING_REVIEW' || status == 'APPROVED',
      'canRefuse': false,
      'current': status == null
          ? null
          : {
              'id': 'r1',
              'status': status,
              'reasonLabel': 'Shop owner does not need the board',
              'submittedAt': '2026-12-12T05:00:00.000Z',
              'decidedRole': decidedRole,
            },
      'reopened': status == 'REVERTED' ? {'at': '2026-12-12T06:00:00.000Z', 'reason': 'Owner agreed', 'role': revertRole} : null,
    };

Map<String, dynamic> _detail({String? refusal, String? decidedRole, String? revertRole, int version = 0, String status = 'IN_PROGRESS'}) => {
      'siteId': 's1',
      'siteCode': 'SC-01',
      'project': {'id': 'p1', 'code': 'P-01', 'name': 'X', 'closed': false},
      'status': status,
      'version': version,
      if (refusal != null) 'refusal': _block(refusal, decidedRole: decidedRole, revertRole: revertRole),
    };

ShopRefusalState _state(String status, {String? decidedRole, String? revertRole}) =>
    ShopRefusalState.fromJson(_block(status, decidedRole: decidedRole, revertRole: revertRole))!;

Widget _wrap(Widget child, {Locale? locale}) => MaterialApp(
      theme: AppTheme.light(),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Scaffold(body: child),
    );

class _Api extends RecceApi {
  _Api() : super(Dio());
  final answers = <Completer<ShopDetail>>[];

  @override
  Future<ShopDetail> detail(String siteId) {
    final c = Completer<ShopDetail>();
    answers.add(c);
    return c.future;
  }
}

void main() {
  group('model', () {
    test('reopened.role is parsed; an older server without it stays null', () {
      expect(_state('REVERTED', decidedRole: 'CLIENT_SERVICING', revertRole: 'OPERATIONS').reopenedRole, 'OPERATIONS');
      final old = ShopRefusalState.fromJson({'status': 'REVERTED', 'reopened': {'at': '2026-12-12T06:00:00.000Z', 'reason': 'x'}})!;
      expect(old.reopenedRole, isNull);
      expect(old.reopenReason, 'x');
    });

    test('role to team: one team per role, unknown role gives no team', () {
      expect(refusalTeamOf('OPERATIONS'), 'Operations Team');
      expect(refusalTeamOf('RECCE_COORDINATOR'), 'Operations Team');
      expect(refusalTeamOf('CLIENT_SERVICING'), 'Client Servicing Team');
      expect(refusalTeamOf('SUPER_ADMIN'), 'Admin Team');
      expect(refusalTeamOf('VENDOR'), isNull);
      expect(refusalTeamOf(null), isNull);
    });

    test('banner uses the actor of the current decision; a revert never uses the approver', () {
      expect(refusalBannerOf(null, 0), isNull);
      expect(refusalBannerOf(_state('PENDING_REVIEW'), 0), (kind: RefusalBannerKind.pending, team: null));
      expect(refusalBannerOf(_state('APPROVED', decidedRole: 'OPERATIONS'), 0), (kind: RefusalBannerKind.approved, team: 'Operations Team'));
      expect(refusalBannerOf(_state('REJECTED', decidedRole: 'CLIENT_SERVICING'), 0), (kind: RefusalBannerKind.rejected, team: 'Client Servicing Team'));
      expect(
        refusalBannerOf(_state('REVERTED', decidedRole: 'CLIENT_SERVICING', revertRole: 'OPERATIONS'), 0),
        (kind: RefusalBannerKind.reverted, team: 'Operations Team'),
      );
      expect(refusalBannerOf(_state('REVERTED', decidedRole: 'CLIENT_SERVICING'), 0), (kind: RefusalBannerKind.reverted, team: null));
    });

    test('a recce submitted after a revert / rejection brings back the normal banner', () {
      expect(refusalBannerOf(_state('REVERTED', revertRole: 'OPERATIONS'), 1), isNull);
      expect(refusalBannerOf(_state('REJECTED', decidedRole: 'OPERATIONS'), 2), isNull);
      // Pending / approved refusals keep the shop closed: the banner stays whatever the version says.
      expect(refusalBannerOf(_state('APPROVED', decidedRole: 'OPERATIONS'), 1)?.kind, RefusalBannerKind.approved);
    });

    test('refusalTopBannerFor: no refusal = null (normal recce banner)', () {
      expect(refusalTopBannerFor(null), isNull);
      expect(refusalTopBannerFor(ShopDetail.fromJson(_detail())), isNull);
      expect(refusalTopBannerFor(ShopDetail.fromJson(_detail(refusal: 'REVERTED', revertRole: 'OPERATIONS', version: 1))), isNull);
      expect(refusalTopBannerFor(ShopDetail.fromJson(_detail(refusal: 'APPROVED', decidedRole: 'OPERATIONS'))), isA<RefusalTopBanner>());
    });
  });

  group('widget', () {
    testWidgets('English: four states, one team each, no v1 text', (t) async {
      await t.pumpWidget(_wrap(ListView(children: [
        refusalTopBannerFor(ShopDetail.fromJson(_detail(refusal: 'PENDING_REVIEW')))!,
        refusalTopBannerFor(ShopDetail.fromJson(_detail(refusal: 'APPROVED', decidedRole: 'CLIENT_SERVICING')))!,
        refusalTopBannerFor(ShopDetail.fromJson(_detail(refusal: 'REJECTED', decidedRole: 'OPERATIONS')))!,
        refusalTopBannerFor(ShopDetail.fromJson(_detail(refusal: 'REVERTED', decidedRole: 'OPERATIONS', revertRole: 'SUPER_ADMIN')))!,
      ])));
      expect(find.text('Shop Refusal Waiting for Review'), findsOneWidget);
      expect(find.text('Shop Refusal Approved by Client Servicing Team'), findsOneWidget);
      expect(find.text('Shop Refusal Rejected by Operations Team'), findsOneWidget);
      expect(find.text('Shop Refusal Reverted by Admin Team'), findsOneWidget);
      expect(find.textContaining('Business Team'), findsNothing);
      expect(find.textContaining('v1'), findsNothing);
      expect(find.byIcon(Icons.check_circle), findsOneWidget);
      expect(find.byIcon(Icons.cancel), findsOneWidget);
      expect(find.byIcon(Icons.undo), findsOneWidget);
    });

    testWidgets('unknown role: status without a guessed team', (t) async {
      await t.pumpWidget(_wrap(const RefusalTopBanner(kind: RefusalBannerKind.approved)));
      expect(find.text('Shop Refusal Approved'), findsOneWidget);
      expect(find.textContaining(' by '), findsNothing);
    });

    testWidgets('Tamil: status and team are translated', (t) async {
      await t.pumpWidget(_wrap(
        Column(children: [
          const RefusalTopBanner(kind: RefusalBannerKind.pending),
          const RefusalTopBanner(kind: RefusalBannerKind.rejected, team: 'Client Servicing Team'),
        ]),
        locale: const Locale('ta'),
      ));
      await t.pumpAndSettle();
      expect(find.text('கடை மறுப்பு பரிசீலனைக்காகக் காத்திருக்கிறது'), findsOneWidget);
      expect(find.text('கடை மறுப்பு கிளையன்ட் சர்வீசிங் குழு நிராகரித்தது'), findsOneWidget);
      expect(find.textContaining('Shop Refusal'), findsNothing);
    });
  });

  group('controller', () {
    late _Api api;
    late UploadQueue queue;
    late DateTime now;
    late ShopDetailController c;

    setUp(() {
      api = _Api();
      queue = UploadQueue(api, autoRetry: false);
      now = DateTime(2026, 12, 26, 12);
      c = ShopDetailController(api, queue, 's1', clock: () => now);
    });

    Future<void> answer(int i, Map<String, dynamic> json) async {
      api.answers[i].complete(ShopDetail.fromJson(json));
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
    }

    test('an older answer arriving last never replaces a newer one', () async {
      final first = c.load();
      final second = c.refresh();
      await answer(1, _detail(refusal: 'APPROVED', decidedRole: 'OPERATIONS'));
      await answer(0, _detail(refusal: 'PENDING_REVIEW'));
      await Future.wait([first, second]);
      expect(c.detail!.refusal!.approved, isTrue);
    });

    test('resume: a refused shop is read again after 30 s, not before, and only once at a time', () async {
      final l = c.load();
      await answer(0, _detail(refusal: 'PENDING_REVIEW'));
      await l;
      now = now.add(const Duration(seconds: 10));
      await c.refreshIfStale();
      expect(api.answers, hasLength(1)); // throttled

      now = now.add(const Duration(seconds: 25));
      final a = c.refreshIfStale();
      final b = c.refreshIfStale();
      expect(api.answers, hasLength(2)); // one read for both resumes
      await answer(1, _detail(refusal: 'APPROVED', decidedRole: 'CLIENT_SERVICING'));
      await Future.wait([a, b]);
      expect(c.detail!.refusal!.approved, isTrue);
    });

    test('resume: a shop without refusal keeps the photo-link rule only', () async {
      final l = c.load();
      await answer(0, _detail());
      await l;
      now = now.add(const Duration(minutes: 2));
      await c.refreshIfStale();
      expect(api.answers, hasLength(1));
    });

    test('a failed status read keeps the last refusal state', () async {
      final l = c.load();
      await answer(0, _detail(refusal: 'APPROVED', decidedRole: 'OPERATIONS'));
      await l;
      now = now.add(const Duration(minutes: 1));
      final r = c.refreshIfStale();
      api.answers[1].completeError(Exception('offline'));
      await r;
      expect(c.detail!.refusal!.approved, isTrue);
    });
  });
}
