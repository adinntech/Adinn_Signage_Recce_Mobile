import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/features/live_recce/presentation/board_review_banner.dart';
import 'package:signage_recce/l10n/app_localizations.dart';

/// Board-wise review status on Shop Details (2026-12-26). Synthetic data only.
Map<String, dynamic> _rev(String decision, {String? role, String stage = 'Recce Operations', int min = 0}) => {
      'stage': stage == 'Recce Operations' ? 'OPS' : 'CS',
      'stageLabel': stage,
      'decision': decision,
      'reviewer': 'Reviewer',
      'reviewerRole': role,
      'decidedAt': decision == 'PENDING' ? null : DateTime.utc(2026, 12, 20, 10, min).toIso8601String(),
      'comment': '',
    };

/// One physical unit; [versions] maps version number -> its review rows.
Map<String, dynamic> _unit(String id, String status, {String media = 'b1', int cv = 1, Map<int, List<Map<String, dynamic>>>? versions}) => {
      'mediaKey': media,
      'boardName': media,
      'unitId': id,
      'status': status,
      'currentVersion': cv,
      'versions': [
        for (final e in (versions ?? {cv: <Map<String, dynamic>>[]}).entries) {'version': e.key, 'current': e.key == cv, 'photos': [], 'reviews': e.value},
      ],
    };

List<UnitHistory> _units(List<Map<String, dynamic>> l) => UnitHistory.listFrom({'shopVersion': 1, 'units': l});

Map<String, dynamic> _approved(String id, {String media = 'b1', String role = 'OPERATIONS'}) => _unit(id, 'APPROVED', media: media, versions: {1: [_rev('APPROVED', role: role)]});
Map<String, dynamic> _rejected(String id, {String media = 'b1', String? role = 'OPERATIONS'}) =>
    _unit(id, 'REWORK', media: media, versions: {1: [_rev('REJECTED', role: role)]});
Map<String, dynamic> _pending(String id, {String media = 'b1'}) => _unit(id, 'SUBMITTED', media: media, versions: {1: [_rev('PENDING')]});

List<(BoardReviewKind, int, String?)> _flat(List<BoardReviewLine>? l) => [for (final x in l ?? const <BoardReviewLine>[]) (x.kind, x.count, x.team)];

Widget _wrap(Widget child, {Locale? locale}) => MaterialApp(
      theme: AppTheme.light(),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: Scaffold(body: SizedBox(width: 280, child: child)),
    );

class _Api extends RecceApi {
  _Api() : super(Dio());
  final details = <Completer<ShopDetail>>[];
  final unitCalls = <Completer<List<UnitHistory>>>[];

  @override
  Future<ShopDetail> detail(String siteId) {
    final c = Completer<ShopDetail>();
    details.add(c);
    return c.future;
  }

  @override
  Future<List<RecceVersion>> versions(String siteId) async => const [];

  @override
  Future<List<UnitHistory>> unitVersions(String siteId) {
    final c = Completer<List<UnitHistory>>();
    unitCalls.add(c);
    return c.future;
  }
}

void main() {
  group('model', () {
    test('reviewerRole: read when sent; missing, null or older servers give null; an unknown role is kept without a team', () {
      final u = _units([
        _unit('A-01', 'REWORK', versions: {
          1: [
            _rev('REJECTED', role: 'CLIENT_SERVICING'),
            {'stageLabel': 'Recce Operations', 'decision': 'PENDING'}, // older server: no field at all
            _rev('APPROVED', role: null),
            _rev('APPROVED', role: 'VENDOR'),
          ],
        }),
      ]).single.versions.single.reviews;
      expect(u.map((r) => r.reviewerRole), ['CLIENT_SERVICING', null, null, 'VENDOR']);
      expect(refusalTeamOf('VENDOR'), isNull);
    });
  });

  group('aggregation', () {
    test('no decision yet: null, so the normal recce banner stays; empty and draft-only too', () {
      expect(boardReviewSummary(const []), isNull);
      expect(boardReviewSummary(_units([_pending('A-01'), _pending('A-02')])), isNull);
      expect(boardReviewSummary(_units([_unit('A-01', 'DRAFT')])), isNull);
    });

    test('three media types, one rejected: 2 verified, 1 rejected by Operations (Example A)', () {
      final l = boardReviewSummary(_units([_approved('AL-01', media: 'acrylic'), _approved('LED-01', media: 'led'), _rejected('ML-01', media: 'metal')]));
      expect(_flat(l), [(BoardReviewKind.verified, 2, null), (BoardReviewKind.rejected, 1, 'Operations Team')]);
    });

    test('one media line with quantity 3 counts three physical boards', () {
      final l = boardReviewSummary(_units([_approved('GSB-01'), _approved('GSB-02'), _pending('GSB-03')]));
      expect(_flat(l), [(BoardReviewKind.verified, 2, null), (BoardReviewKind.waiting, 1, null)]);
    });

    test('Example B: verified, rejected by Client Servicing, waiting', () {
      final l = boardReviewSummary(_units([_approved('A-01'), _rejected('A-02', role: 'CLIENT_SERVICING'), _pending('A-03')]));
      expect(_flat(l), [(BoardReviewKind.verified, 1, null), (BoardReviewKind.rejected, 1, 'Client Servicing Team'), (BoardReviewKind.waiting, 1, null)]);
    });

    test('Example C: rejections are grouped by the team that decided, never merged', () {
      final l = boardReviewSummary(_units([
        _approved('A-01'), _approved('A-02'), _rejected('A-03', role: 'CLIENT_SERVICING'), _rejected('A-04', role: 'RECCE_COORDINATOR'),
      ]));
      expect(_flat(l), [(BoardReviewKind.verified, 2, null), (BoardReviewKind.rejected, 1, 'Operations Team'), (BoardReviewKind.rejected, 1, 'Client Servicing Team')]);
    });

    test('Example D / revert after approval: the revert row decides, with the reverter\'s team (not the approver\'s)', () {
      final reverted = _unit('A-02', 'REWORK', versions: {
        1: [_rev('APPROVED', role: 'CLIENT_SERVICING', stage: 'Client Servicing', min: 1), _rev('REVERTED', role: 'OPERATIONS', min: 5)],
      });
      final l = boardReviewSummary(_units([_approved('A-01'), reverted, _pending('A-03')]));
      expect(_flat(l), [(BoardReviewKind.verified, 1, null), (BoardReviewKind.reverted, 1, 'Operations Team'), (BoardReviewKind.waiting, 1, null)]);
    });

    test('a duplicated unit record is counted once (the copy on the newest version)', () {
      final old = _rejected('A-01');
      final fixed = _unit('A-01', 'APPROVED', cv: 2, versions: {1: [_rev('REJECTED', role: 'OPERATIONS')], 2: [_rev('APPROVED', role: 'OPERATIONS')]});
      expect(_flat(boardReviewSummary(_units([old, fixed, old]))), [(BoardReviewKind.verified, 1, null)]);
    });

    test('rework then resubmission: the old rejection no longer counts, the board waits again', () {
      final resent = _unit('A-02', 'SUBMITTED', cv: 2, versions: {1: [_rev('REJECTED', role: 'OPERATIONS')], 2: [_rev('PENDING')]});
      expect(_flat(boardReviewSummary(_units([_approved('A-01'), resent]))), [(BoardReviewKind.verified, 1, null), (BoardReviewKind.waiting, 1, null)]);
      // Only the resent board: nothing is decided on the current version -> the normal banner.
      expect(boardReviewSummary(_units([resent])), isNull);
    });

    test('Admin override rejection: Admin Team, even though the row sits on the Operations stage', () {
      final u = _unit('A-01', 'REJECTED', versions: {1: [_rev('REJECTED', role: 'SUPER_ADMIN'), _rev('REJECTED', role: 'SUPER_ADMIN', stage: 'Client Servicing')]});
      expect(_flat(boardReviewSummary(_units([u]))), [(BoardReviewKind.rejected, 1, 'Admin Team')]);
    });

    test('missing reviewerRole: no team, and the stage label is never used to guess one', () {
      expect(_flat(boardReviewSummary(_units([_rejected('A-01', role: null)]))), [(BoardReviewKind.rejected, 1, null)]);
    });

    test('same unit with several decisions on its current version: the latest wins', () {
      final u = _unit('A-01', 'REWORK', versions: {
        1: [_rev('APPROVED', role: 'OPERATIONS', min: 1), _rev('REVERTED', role: 'CLIENT_SERVICING', stage: 'Client Servicing', min: 3), _rev('REJECTED', role: 'OPERATIONS', min: 2)],
      });
      expect(_flat(boardReviewSummary(_units([u]))), [(BoardReviewKind.reverted, 1, 'Client Servicing Team')]);
    });

    test('totals reconcile with the physical units (drafts and unknown states are left out)', () {
      final list = _units([_approved('A-01'), _approved('A-02'), _rejected('A-03'), _pending('A-04'), _unit('A-05', 'DRAFT')]);
      final total = boardReviewSummary(list)!.fold<int>(0, (s, l) => s + l.count);
      expect(total, 4);
    });
  });

  group('banner', () {
    testWidgets('English: counts, singular / plural, teams, colour of the most serious line; no Business Team', (tester) async {
      await tester.pumpWidget(_wrap(BoardReviewBanner(lines: boardReviewSummary(_units([
        _approved('A-01'), _approved('A-02'), _rejected('A-03', role: 'CLIENT_SERVICING'), _pending('A-04'),
      ]))!)));
      expect(find.text('2 Boards Verified'), findsOneWidget);
      expect(find.text('1 Board Rejected by Client Servicing Team'), findsOneWidget);
      expect(find.text('1 Board Waiting for Review'), findsOneWidget);
      expect(find.byKey(const ValueKey('board-review-banner-rejected')), findsOneWidget);
      expect(find.textContaining('Business Team'), findsNothing);
      expect(tester.takeException(), isNull); // no overflow at 280 px
    });

    testWidgets('all verified is green; reverted is amber with the undo icon', (tester) async {
      await tester.pumpWidget(_wrap(BoardReviewBanner(lines: boardReviewSummary(_units([_approved('A-01')]))!)));
      expect(find.text('1 Board Verified'), findsOneWidget);
      expect(find.byKey(const ValueKey('board-review-banner-verified')), findsOneWidget);
      final rv = _unit('A-02', 'REWORK', versions: {1: [_rev('APPROVED', role: 'OPERATIONS', min: 1), _rev('REVERTED', role: 'OPERATIONS', min: 2)]});
      await tester.pumpWidget(_wrap(BoardReviewBanner(lines: boardReviewSummary(_units([rv]))!)));
      expect(find.text('1 Board Reverted by Operations Team'), findsOneWidget);
      expect(find.byIcon(Icons.undo), findsOneWidget);
      expect(find.byKey(const ValueKey('board-review-banner-reverted')), findsOneWidget);
    });

    testWidgets('missing role shows the plain status', (tester) async {
      await tester.pumpWidget(_wrap(BoardReviewBanner(lines: boardReviewSummary(_units([_rejected('A-01', role: null), _rejected('A-02', role: null)]))!)));
      expect(find.text('2 Boards Rejected'), findsOneWidget);
    });

    testWidgets('Tamil', (tester) async {
      await tester.pumpWidget(_wrap(
        BoardReviewBanner(lines: boardReviewSummary(_units([_approved('A-01'), _approved('A-02'), _rejected('A-03')]))!),
        locale: const Locale('ta'),
      ));
      await tester.pumpAndSettle();
      expect(find.text('2 போர்டுகள் சரிபார்க்கப்பட்டன'), findsOneWidget);
      expect(find.text('1 போர்டை ஆபரேஷன்ஸ் குழு நிராகரித்தது'), findsOneWidget);
    });

    test('no lines: no banner', () {
      expect(boardReviewBannerFor(null), isNull);
      expect(boardReviewBannerFor(const []), isNull);
    });
  });

  group('controller', () {
    late _Api api;
    late UploadQueue queue;
    late DateTime now;
    late ShopDetailController c;

    setUp(() async {
      api = _Api();
      queue = UploadQueue(api, autoRetry: false);
      now = DateTime(2026, 12, 26, 12);
      c = ShopDetailController(api, queue, 's1', clock: () => now);
      final l = c.load();
      api.details[0].complete(ShopDetail.fromJson({'siteId': 's1', 'siteCode': 'SC-01', 'project': {'id': 'p1', 'code': 'P', 'name': 'X', 'closed': false}, 'status': 'UNDER_REVIEW', 'version': 1}));
      await l;
    });

    Future<void> flush() async {
      for (var i = 0; i < 3; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    test('two loads at once send one request', () async {
      final a = c.loadUnitHistory();
      final b = c.loadUnitHistory(force: true);
      expect(api.unitCalls, hasLength(1));
      api.unitCalls[0].complete(_units([_approved('A-01')]));
      await Future.wait([a, b]);
      expect(_flat(c.boardReview), [(BoardReviewKind.verified, 1, null)]);
    });

    test('resume: unit history read again after 30 s (not before, once at a time) without reading the shop or its photos', () async {
      final first = c.loadUnitHistory();
      api.unitCalls[0].complete(_units([_pending('A-01'), _approved('A-02')]));
      await first;
      now = now.add(const Duration(seconds: 10));
      await c.refreshIfStale();
      expect(api.unitCalls, hasLength(1));

      now = now.add(const Duration(seconds: 25));
      await c.refreshIfStale();
      await c.refreshIfStale();
      expect(api.unitCalls, hasLength(2));
      api.unitCalls[1].complete(_units([_rejected('A-01', role: 'CLIENT_SERVICING'), _approved('A-02')]));
      await flush();
      expect(_flat(c.boardReview), [(BoardReviewKind.verified, 1, null), (BoardReviewKind.rejected, 1, 'Client Servicing Team')]);
      expect(api.details, hasLength(1)); // the shop (and its photos) was not read again
    });

    test('a failed refresh keeps the last good boards and banner', () async {
      final first = c.loadUnitHistory();
      api.unitCalls[0].complete(_units([_approved('A-01')]));
      await first;
      final again = c.loadUnitHistory(force: true);
      api.unitCalls[1].completeError(DioException(requestOptions: RequestOptions(path: '/x'), type: DioExceptionType.connectionError));
      await again;
      expect(c.unitHistory, hasLength(1));
      expect(_flat(c.boardReview), [(BoardReviewKind.verified, 1, null)]);
    });

    test('an answer that arrives after the screen closed is ignored', () async {
      final a = c.loadUnitHistory();
      c.dispose();
      api.unitCalls[0].complete(_units([_approved('A-01')]));
      await a;
      expect(c.unitHistory, isEmpty);
    });
  });
}
