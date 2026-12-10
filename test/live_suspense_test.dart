import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:signage_recce/core/network/api_exception.dart';
import 'package:signage_recce/core/network/token_manager.dart';
import 'package:signage_recce/core/storage/session_store.dart';
import 'package:signage_recce/core/theme/app_theme.dart';
import 'package:signage_recce/features/live_auth/data/auth_repository.dart';
import 'package:signage_recce/features/live_auth/domain/auth_models.dart';
import 'package:signage_recce/features/live_auth/presentation/live_auth_controller.dart';
import 'package:signage_recce/features/live_recce/data/chat_controller.dart';
import 'package:signage_recce/features/live_recce/data/dashboard_controller.dart';
import 'package:signage_recce/features/live_recce/data/live_services.dart';
import 'package:signage_recce/features/live_recce/data/notifications_controller.dart';
import 'package:signage_recce/features/live_recce/data/recce_api.dart';
import 'package:signage_recce/features/live_recce/data/recce_controllers.dart';
import 'package:signage_recce/features/live_recce/data/recce_models.dart';
import 'package:signage_recce/features/live_recce/data/upload_queue.dart';
import 'package:signage_recce/features/live_recce/presentation/live_dashboard_screen.dart';
import 'package:signage_recce/features/live_recce/presentation/live_shops_screen.dart';
import 'package:signage_recce/features/live_recce/presentation/suspense_widgets.dart';
import 'package:signage_recce/l10n/app_localizations.dart';

/// Suspense (in-house cash advance) on the Dashboard and the project shop list. Fake JSON in the exact shape of backend
/// `suspense.service.ts` (`summaryFor` via `GET /recce/dashboard`, `myProject` via `GET /recce/inhouse/projects/:id/suspense`).
/// No network, no emulator, no database.

const _pA = '6b165c6f7d753d200f3fd7f9';
const _pB = '6b165c6f7d753d200f3fd7fa';

Map<String, dynamic> _alloc(
  String id,
  String leg,
  int shops,
  num issued, {
  num settled = 0,
  num returned = 0,
  num? outstanding,
  String status = 'ISSUED',
}) => {
  'id': id,
  'legName': leg,
  'shops': shops,
  'status': status,
  'estimated': issued,
  'allocated': issued,
  'issued': issued,
  'settled': settled,
  'returned': returned,
  'outstanding': outstanding ?? issued,
  'pendingIssue': 0,
  'allocatedAt': '2026-12-05T05:00:00.000Z',
  'issuedAt': '2026-12-05T05:00:00.000Z',
};

/// The response supplied in the requirement (condensed shape of `summaryFor`).
Map<String, dynamic> _suppliedSuspense() => {
  'outstanding': 1078.2,
  'pendingIssue': 0,
  'projectCount': 1,
  'shopCount': 6,
  'balanceRevision': 4,
  'projects': [
    {
      'projectId': _pA,
      'code': '87878777',
      'name': 'Madurai Recce',
      'shops': 6,
      'allocations': [
        _alloc('6b168089e18d0945babcabca', 'Othakadai (MADURAI)', 2, 463.2),
        _alloc(
          '6b168088e18d0945babcabc6',
          'Tirumangalam & Madurai City (MADURAI)',
          4,
          615,
        ),
      ],
      'issued': 1078.2,
      'outstanding': 1078.2,
      'pendingIssue': 0,
      'amount': 1078.2,
    },
  ],
};

Map<String, dynamic> _dashJson({Object? suspense}) => {
  'assignedProjects': 1,
  'assignedShops': 6,
  'started': 0,
  'submitted': 0,
  'underReview': 0,
  'approved': 0,
  'rework': 0,
  'completed': 0,
  'pending': 6,
  'avgCompletionHours': null,
  'reworkCount': 0,
  'reworkPercent': 0,
  'projects': [
    {
      'projectId': _pA,
      'projectCode': '87878777',
      'projectName': 'Madurai Recce',
      'assigned': 6,
      'started': 0,
      'submitted': 0,
      'approved': 0,
      'rework': 0,
      'pending': 6,
    },
  ],
  'suspense': ?suspense,
};

/// `myProject` shape: every total of the project, and all its allocations (cancelled ones too).
Map<String, dynamic> _projectJson(
  String id, {
  num? estimated,
  num? allocated,
  num issued = 1078.2,
  num settled = 0,
  num returned = 0,
  num outstanding = 1078.2,
  num pendingIssue = 0,
  Object? amount,
}) => {
  'projectId': id,
  'shops': 6,
  'estimated': estimated ?? issued,
  'allocated': allocated ?? issued,
  'issued': issued,
  'settled': settled,
  'returned': returned,
  'outstanding': outstanding,
  'pendingIssue': pendingIssue,
  'amount': ?amount,
  'allocations': [
    _alloc('a1', 'Othakadai (MADURAI)', 2, 463.2),
    _alloc('a2', 'Tirumangalam & Madurai City (MADURAI)', 4, 615),
  ],
};

Map<String, dynamic> _shopRow(String id, String project) => {
  'siteId': id,
  'projectId': project,
  'projectCode': project == _pA ? '87878777' : '99999999',
  'projectName': 'Recce',
  'client': 'Amul',
  'siteCode': 'SM-$id',
  'shopName': 'Shop $id',
  'address': 'Madurai',
  'mediaTypes': [
    {'name': 'GSB', 'quantity': 1},
  ],
  'assignedAt': '2026-11-20T05:00:00.000Z',
  'status': 'NOT_STARTED',
  'progress': 0,
};

class _Api extends RecceApi {
  _Api() : super(Dio());

  Map<String, dynamic> dash = _dashJson(suspense: _suppliedSuspense());
  Object? dashError;
  final projects = <String, Map<String, dynamic>>{};
  final holds = <String, Completer<void>>{};
  final projectCalls = <String>[];
  Object? projectError;
  List<ShopSummary> rows = [
    ShopSummary.fromJson(_shopRow('s1', _pA)),
    ShopSummary.fromJson(_shopRow('s2', _pB)),
  ];

  @override
  Future<ShopListPage> shops() async => ShopListPage(
    items: rows,
    total: rows.length,
    summary: const {'NOT_STARTED': 2},
  );

  @override
  Future<FieldDashboard> dashboard() async {
    if (dashError != null) throw dashError!;
    return FieldDashboard.fromJson(dash);
  }

  @override
  Future<ProjectSuspense> projectSuspense(String projectId) async {
    projectCalls.add(projectId);
    final h = holds[projectId];
    if (h != null) await h.future;
    if (projectError != null) throw projectError!;
    return ProjectSuspense.fromJson(
      projects[projectId] ?? _projectJson(projectId),
    );
  }

  @override
  Future<NotificationFeed> notifications() async =>
      NotificationFeed.fromEnvelope({
        'success': true,
        'data': {'unread': 0, 'items': <Object>[]},
      });
}

class _MemoryStore implements SessionStore {
  @override
  Future<String?> readRefreshToken() async => null;
  @override
  Future<String?> readUserJson() async => null;
  @override
  Future<void> save({
    required String refreshToken,
    required String userJson,
  }) async {}
  @override
  Future<void> clear() async {}
}

class _AuthRepo extends AuthRepository {
  _AuthRepo(this.user)
    : super(
        plainDio: Dio(),
        tokens: TokenManager(refreshDio: Dio(), store: _MemoryStore()),
        store: _MemoryStore(),
      );
  LiveUser user;

  @override
  Future<LiveUser> login(
    String identifier,
    AuthCredential credential, {
    String? loginRole,
  }) async => user;

  @override
  Future<void> logout() async {}
}

LiveUser _inhouse([String id = 'u1']) => LiveUser(
  id: id,
  name: 'Siva Kumar',
  email: 'siva@x.com',
  role: LiveRole.recceExecutive,
);
LiveUser _vendor() => const LiveUser(
  id: 'v1',
  name: 'Vendor One',
  email: 'v@x.com',
  role: LiveRole.vendor,
);

class _Rig {
  _Rig(LiveUser user, [_Api? fake])
    : api = fake ?? _Api(),
      repo = _AuthRepo(user) {
    auth = LiveAuthController(repo);
    queue = UploadQueue(api, autoRetry: false);
    shops = ShopListController(api, queue);
    services = LiveServices.withParts(
      auth: auth,
      api: api,
      queue: queue,
      shops: shops,
    );
  }

  final _Api api;
  final _AuthRepo repo;
  late final LiveAuthController auth;
  late final UploadQueue queue;
  late final ShopListController shops;
  late final LiveServices services;

  Future<void> signIn() =>
      auth.login('x', const PasswordCredential('secret1'), loginRole: 'RECCE');

  Widget host(Widget home, {Locale? locale}) => MultiProvider(
    providers: [
      Provider<LiveServices>.value(value: services),
      ChangeNotifierProvider<LiveAuthController>.value(value: auth),
      ChangeNotifierProvider<UploadQueue>.value(value: queue),
      ChangeNotifierProvider<ShopListController>.value(value: shops),
      ChangeNotifierProvider<ChatHub>.value(value: services.chat),
      ChangeNotifierProvider<FieldDashboardController>.value(
        value: services.dashboard,
      ),
      ChangeNotifierProvider<NotificationsController>.value(
        value: services.notifications,
      ),
    ],
    child: MaterialApp(
      theme: AppTheme.light(),
      locale: locale,
      supportedLocales: AppLocalizations.supportedLocales,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      home: home,
    ),
  );

  void dispose() {
    services.chat.dispose();
    services.dashboard.dispose();
    services.notifications.dispose();
    shops.dispose();
    queue.dispose();
    auth.dispose();
  }
}

void _phone(WidgetTester tester, {double width = 360, double height = 3000}) {
  tester.view.physicalSize = Size(width * 3, height * 3);
  tester.view.devicePixelRatio = 3;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

/// The amount shown on a tile (main or supporting): the second Text (label first).
String _tile(WidgetTester tester, SuspenseMetric m) {
  final texts = tester
      .widgetList<Text>(
        find.descendant(
          of: find.byKey(ValueKey('suspense-${m.name}')),
          matching: find.byType(Text),
        ),
      )
      .toList();
  return texts[1].data!;
}

List<int?> _all(SuspenseTotals t) => [
  for (final m in SuspenseMetric.values) t.of(m),
];

void main() {
  /* ================================================================ parsing + aggregation */
  group('mapping', () {
    test(
      'case 1, supplied dashboard: seven figures, shop pending stays a count, amount never read',
      () {
        final d = FieldDashboard.fromJson(
          _dashJson(suspense: _suppliedSuspense()),
        );
        expect(d.pending, 6); // Pending SHOPS
        final s = d.suspense!;
        expect([s.projectCount, s.shopCount, s.balanceRevision], [1, 6, 4]);
        final t = s.totals;
        expect(
          t.estimated,
          107820,
        ); // allocation sum (no overall / project key), list proven complete
        expect(t.allocated, 107820);
        expect(t.issued, 107820); // project-level issued
        expect(t.settled, 0);
        expect(t.returned, 0);
        expect(t.outstanding, 107820); // authoritative
        expect(t.pendingIssue, 0); // authoritative
        expect(SuspenseMetric.values.map((m) => m.name), [
          'estimated',
          'allocated',
          'issued',
          'settled',
          'returned',
          'outstanding',
          'pendingIssue',
        ]);
      },
    );

    test(
      'the project row `amount` never replaces outstanding; a missing outstanding is unavailable',
      () {
        final p = ProjectSuspense.fromJson(
          {..._projectJson(_pA, amount: 9999)}..remove('outstanding'),
        );
        final j = _projectJson(_pA)..remove('allocations');
        expect(
          ProjectSuspense.fromJson(
            {...j, 'amount': 5}..remove('outstanding'),
          ).totals.outstanding,
          isNull,
        );
        expect(
          p.totals.outstanding,
          107820,
        ); // from the two allocations (463.20 + 615), not from `amount`
      },
    );

    test('no suspense object (vendor / older server) and null suspense', () {
      expect(FieldDashboard.fromJson(_dashJson()).suspense, isNull);
      expect(
        FieldDashboard.fromJson({..._dashJson(), 'suspense': null}).suspense,
        isNull,
      );
      expect(
        FieldDashboard.fromJson({..._dashJson(), 'suspense': 'x'}).suspense,
        isNull,
      );
    });

    test(
      'authoritative overall totals win over project and allocation sums',
      () {
        final s = SuspenseSummary.fromJson({
          ..._suppliedSuspense(),
          'estimated': 7000,
          'allocated': 6000,
          'issued': 5000,
          'settled': 12.5,
          'returned': 3,
        })!;
        expect(_all(s.totals), [700000, 600000, 500000, 1250, 300, 107820, 0]);
      },
    );

    test(
      'malformed, string and missing amounts are unavailable, never zero',
      () {
        final j = _suppliedSuspense();
        j['outstanding'] = 'abc';
        j['pendingIssue'] = '0';
        final proj = (j['projects'] as List).first as Map;
        proj.remove('outstanding');
        proj['pendingIssue'] = 'x';
        for (final a in proj['allocations'] as List) {
          (a as Map)['outstanding'] = 'bad';
        }
        final s = SuspenseSummary.fromJson(j)!;
        expect(s.direct.outstanding, isNull);
        expect(s.totals.outstanding, isNull);
        expect(s.totals.pendingIssue, 0); // allocations (0 + 0) proven complete
        final j2 = _suppliedSuspense();
        ((j2['projects'] as List).first as Map)['allocations'][0].remove(
          'settled',
        );
        expect(SuspenseSummary.fromJson(j2)!.totals.settled, isNull);
        expect(SuspenseSummary.fromJson(j2)!.totals.returned, 0);
      },
    );

    test(
      'cases 2-6 and 8: every figure is shown as sent, allocated and issued independent, outstanding never recomputed',
      () {
        List<int?> p(Map<String, dynamic> j) =>
            _all(ProjectSuspense.fromJson(j).totals);
        // case 2: allocated, cash not handed over
        expect(
          p(
            _projectJson(
              _pA,
              estimated: 1000,
              allocated: 1000,
              issued: 0,
              outstanding: 0,
              pendingIssue: 1000,
            ),
          ),
          [100000, 100000, 0, 0, 0, 0, 100000],
        );
        // case 3: partial issue
        expect(
          p(
            _projectJson(
              _pA,
              allocated: 2000,
              issued: 1200,
              outstanding: 1200,
              pendingIssue: 800,
            ),
          ).sublist(1),
          [200000, 120000, 0, 0, 120000, 80000],
        );
        // case 4: partial settlement
        expect(
          p(
            _projectJson(_pA, issued: 2000, settled: 750, outstanding: 1250),
          ).sublist(2),
          [200000, 75000, 0, 125000, 0],
        );
        // case 5: cash returned
        expect(
          p(
            _projectJson(
              _pA,
              issued: 2000,
              settled: 1200,
              returned: 300,
              outstanding: 500,
            ),
          ).sublist(2),
          [200000, 120000, 30000, 50000, 0],
        );
        // case 6: fully settled and returned
        expect(
          p(
            _projectJson(
              _pA,
              issued: 2000,
              settled: 1500,
              returned: 500,
              outstanding: 0,
            ),
          ).sublist(2),
          [200000, 150000, 50000, 0, 0],
        );
        // case 8: estimated differs from allocated
        expect(
          p(
            _projectJson(
              _pA,
              estimated: 2000,
              allocated: 1500,
              issued: 1500,
              outstanding: 1500,
            ),
          ).sublist(0, 3),
          [200000, 150000, 150000],
        );
        // case 12: a backend value that does not match issued - settled - returned is shown as sent, not overwritten
        expect(
          ProjectSuspense.fromJson(
            _projectJson(_pA, issued: 2000, settled: 500, outstanding: 1800),
          ).totals.outstanding,
          180000,
        );
      },
    );

    test(
      'backend formula holds for the fixtures (issued - settled - returned = outstanding)',
      () {
        for (final (i, st, r, o) in [
          (2000, 750, 0, 1250),
          (2000, 1200, 300, 500),
          (2000, 1500, 500, 0),
        ]) {
          final t = ProjectSuspense.fromJson(
            _projectJson(
              _pA,
              issued: i,
              settled: st,
              returned: r,
              outstanding: o,
            ),
          ).totals;
          expect(t.issued! - t.settled! - t.returned!, t.outstanding);
        }
      },
    );

    test(
      'case 9, multiple projects: project totals added once each, never with their allocations',
      () {
        Map<String, dynamic> p(
          String id,
          num i,
          num st,
          num o,
          num pi,
          num r,
        ) => {
          'projectId': id,
          'shops': 1,
          'issued': i,
          'outstanding': o,
          'pendingIssue': pi,
          'allocations': [
            _alloc('x$id', 'L', 1, i, settled: st, returned: r, outstanding: o),
          ],
        };
        final s = SuspenseSummary.fromJson({
          'outstanding': 1500,
          'pendingIssue': 0,
          'projectCount': 2,
          'projects': [
            p('A', 1000, 0, 1000, 0, 0),
            p('B', 700, 100, 500, 0, 100),
          ],
        })!;
        expect(_all(s.totals), [
          170000,
          170000,
          170000,
          10000,
          10000,
          150000,
          0,
        ]);
        expect(s.project('A')!.totals.outstanding, 100000);
        expect(s.project('B')!.totals.outstanding, 50000);
      },
    );

    test(
      'case 11, duplicate project rows: identical counted once, conflicting makes sums unavailable',
      () {
        final j = _suppliedSuspense();
        final proj = (j['projects'] as List).first;
        expect(
          SuspenseSummary.fromJson({
            ...j,
            'projects': [proj, proj],
          })!.totals.issued,
          107820,
        );
        final other = Map<String, dynamic>.from(proj as Map)..['issued'] = 1;
        final bad = SuspenseSummary.fromJson({
          ...j,
          'projects': [proj, other],
        })!;
        expect(bad.totals.issued, isNull);
        expect(bad.totals.estimated, isNull);
        expect(
          bad.totals.outstanding,
          107820,
        ); // the authoritative figure is still shown
      },
    );

    test(
      'case 11, duplicate allocations: identical counted once, conflicting gives no sum',
      () {
        final a = _alloc('same', 'L', 6, 1078.2, settled: 10);
        final base = {'projectId': _pA, 'shops': 6, 'issued': 1078.2};
        expect(
          ProjectSuspense.fromJson({
            ...base,
            'allocations': [a, a],
          }).totals.settled,
          1000,
        );
        expect(
          ProjectSuspense.fromJson({
            ...base,
            'allocations': [
              a,
              {...a, 'settled': 20},
            ],
          }).totals.settled,
          isNull,
        );
      },
    );

    test('incomplete collections give no sum', () {
      expect(
        SuspenseSummary.fromJson({
          ..._suppliedSuspense(),
          'projectCount': 2,
        })!.totals.issued,
        isNull,
      );
      final j = _suppliedSuspense();
      ((j['projects'] as List).first as Map)['shops'] = 7;
      expect(SuspenseSummary.fromJson(j)!.totals.settled, isNull);
      final k = _suppliedSuspense();
      ((k['projects'] as List).first as Map)['issued'] = 2000;
      final s = SuspenseSummary.fromJson(k)!;
      expect(s.totals.issued, 200000); // the project figure itself
      expect(
        s.totals.estimated,
        isNull,
      ); // allocations disagree with the project: not added
      expect(
        SuspenseSummary.fromJson(
          {..._suppliedSuspense()}..remove('projectCount'),
        )!.totals.issued,
        isNull,
      );
    });

    test('empty projects with projectCount 0 is a real zero', () {
      final s = SuspenseSummary.fromJson({
        'outstanding': 0,
        'pendingIssue': 0,
        'projectCount': 0,
        'shopCount': 0,
        'balanceRevision': 0,
        'projects': [],
      })!;
      expect(_all(s.totals), [0, 0, 0, 0, 0, 0, 0]);
    });

    test('paise sums have no float drift', () {
      final s = ProjectSuspense.fromJson({
        'projectId': _pA,
        'shops': 2,
        'allocations': [
          _alloc('a', 'L', 1, 100.1, settled: 100.1),
          _alloc('b', 'L', 1, 200.2, settled: 200.2),
        ],
      });
      expect(s.totals.settled, 30030);
      expect(formatInr(s.totals.settled), '₹300.30');
    });

    test('project endpoint: cancelled allocations never added', () {
      final p = ProjectSuspense.fromJson({
        'projectId': _pA,
        'shops': 6,
        'allocations': [
          _alloc(
            'a',
            'L',
            6,
            2000,
            settled: 1500,
            returned: 500,
            outstanding: 0,
            status: 'SETTLED',
          ),
          _alloc('c', 'L', 3, 999, status: 'CANCELLED'),
        ],
      });
      expect(_all(p.totals), [200000, 200000, 200000, 150000, 50000, 0, 0]);
    });
  });

  group('currency', () {
    test('Indian grouping, two decimals, negative kept, null unavailable', () {
      final cases = {
        0: '₹0.00',
        46320: '₹463.20',
        61500: '₹615.00',
        107820: '₹1,078.20',
        150000: '₹1,500.00',
        12345678: '₹1,23,456.78',
        100000000: '₹10,00,000.00',
        -5050: '-₹50.50',
        5: '₹0.05',
      };
      cases.forEach(
        (paise, text) => expect(formatInr(paise), text, reason: '$paise'),
      );
      expect(formatInr(null), isNull);
    });
  });

  /* ================================================================ controller */
  group('controller', () {
    test('vendor: dashboard money dropped, no project request', () async {
      final api = _Api();
      final c = FieldDashboardController(api, canSeeSuspense: () => false);
      await c.load();
      expect(c.data!.suspense, isNull);
      expect(c.data!.pending, 6);
      await c.loadProject(_pA);
      expect(api.projectCalls, isEmpty);
      expect(c.projectSuspense(_pA), isNull);
    });

    test(
      'in-house: project read by canonical id, duplicate call skipped, wrong project refused',
      () async {
        final api = _Api();
        final c = FieldDashboardController(api, canSeeSuspense: () => true);
        api.holds[_pA] = Completer<void>();
        final f1 = c.loadProject(_pA);
        final f2 = c.loadProject(_pA);
        expect(c.projectSuspenseLoading(_pA), isTrue);
        api.holds[_pA]!.complete();
        await Future.wait([f1, f2]);
        expect(api.projectCalls, [_pA]);
        expect(c.projectSuspense(_pA)!.totals.outstanding, 107820);
        api.projects[_pB] = _projectJson(_pA);
        await c.loadProject(_pB);
        expect(c.projectSuspense(_pB), isNull);
        expect(c.projectSuspenseError(_pB), isNotNull);
        expect(c.projectSuspense(_pA), isNotNull);
      },
    );

    test(
      'out-of-order answers stay with their own project; sign out drops a late answer',
      () async {
        final api = _Api()
          ..projects[_pA] = _projectJson(_pA, issued: 1000, outstanding: 1000)
          ..projects[_pB] = _projectJson(_pB, issued: 500, outstanding: 500);
        final c = FieldDashboardController(api, canSeeSuspense: () => true);
        api.holds[_pA] = Completer<void>();
        final fa = c.loadProject(_pA);
        await c.loadProject(_pB);
        api.holds[_pA]!.complete();
        await fa;
        expect(c.projectSuspense(_pA)!.totals.outstanding, 100000);
        expect(c.projectSuspense(_pB)!.totals.outstanding, 50000);
        api.holds[_pA] = Completer<void>();
        final late = c.loadProject(_pA);
        c.reset();
        api.holds[_pA]!.complete();
        await late;
        expect(c.projectSuspense(_pA), isNull);
        expect(c.projectSuspense(_pB), isNull);
      },
    );

    test('failure leaves no figures (no false zero)', () async {
      final api = _Api()
        ..projectError = const ApiException(
          code: 'NETWORK',
          message: 'Network down',
        );
      final c = FieldDashboardController(api, canSeeSuspense: () => true);
      await c.loadProject(_pA);
      expect(c.projectSuspense(_pA), isNull);
      expect(c.projectSuspenseError(_pA), contains('Network down'));
    });
  });

  /* ================================================================ widgets */
  // Estimated / Allocated are no longer tiles (2026-12-08); the server still sends them.
  const supportLabels = [
    'Issued Amount',
    'Settled Amount',
    'Pending Amount',
    'Returned Amount',
  ];

  group('dashboard widget', () {
    Future<_Rig> pump(WidgetTester tester, LiveUser user, {_Api? api}) async {
      _phone(tester);
      final rig = _Rig(user, api);
      await rig.signIn();
      await rig.shops.load();
      await tester.pumpWidget(rig.host(const LiveDashboardScreen()));
      await tester.pump();
      await tester.pump();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        rig.dispose();
      });
      return rig;
    }

    testWidgets(
      'in-house: Outstanding is the main figure, six supporting tiles, Pending Shops kept, the Pending Issue tile is labelled Pending Amount',
      (tester) async {
        await pump(tester, _inhouse());
        expect(find.text('Suspense Summary'), findsOneWidget);
        expect(find.text('Outstanding '), findsOneWidget);
        expect(_tile(tester, SuspenseMetric.outstanding), '₹1,078.20');
        expect(
          find.textContaining('All Projects · 1 project(s) · 6 shop(s)'),
          findsOneWidget,
        );
        for (final l in supportLabels) {
          expect(find.text(l), findsOneWidget, reason: l);
        }
        for (final gone in ['Estimated Amount', 'Allocated Amount']) {
          expect(find.text(gone), findsNothing, reason: gone);
        }
        expect(find.byKey(const ValueKey('suspense-estimated')), findsNothing);
        expect(find.byKey(const ValueKey('suspense-allocated')), findsNothing);
        expect(_tile(tester, SuspenseMetric.issued), '₹1,078.20');
        expect(_tile(tester, SuspenseMetric.settled), '₹0.00');
        expect(_tile(tester, SuspenseMetric.pendingIssue), '₹0.00');
        expect(_tile(tester, SuspenseMetric.returned), '₹0.00');
        // main figure is larger than the supporting ones
        final main = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('suspense-outstanding')),
            matching: find.text('₹1,078.20'),
          ),
        );
        final est = tester.widget<Text>(
          find.descendant(
            of: find.byKey(const ValueKey('suspense-issued')),
            matching: find.text('₹1,078.20'),
          ),
        );
        expect(main.style!.fontSize! > est.style!.fontSize!, isTrue);
        expect(find.text('Pending Amount'), findsOneWidget);
        expect(find.text('₹6.00'), findsNothing);
        for (final l in [
          'Assigned Shops',
          'Started',
          'Submitted',
          'Under Review',
          'Approved',
          'Rework',
          'Completed',
          'Pending',
        ]) {
          expect(find.text(l), findsWidgets, reason: l);
        }
        expect(
          find.text('6'),
          findsWidgets,
        ); // Pending shops count still a number
        for (final b in [
          'Settle',
          'Issue',
          'Return',
          'Approve',
          'Submit bill',
        ]) {
          expect(find.widgetWithText(ElevatedButton, b), findsNothing);
          expect(find.widgetWithText(TextButton, b), findsNothing);
        }
      },
    );

    testWidgets('vendor: no suspense even when the server sends it', (
      tester,
    ) async {
      await pump(tester, _vendor());
      expect(find.byKey(const ValueKey('suspense-section')), findsNothing);
      expect(find.textContaining('₹'), findsNothing);
      expect(find.text('Assigned Shops'), findsOneWidget);
    });

    testWidgets('dashboard failure shows no suspense zero', (tester) async {
      final api = _Api()
        ..dashError = const ApiException(
          code: 'NETWORK',
          message: 'Server down',
        );
      await pump(tester, _inhouse(), api: api);
      expect(find.byKey(const ValueKey('suspense-section')), findsNothing);
      expect(find.text('₹0.00'), findsNothing);
      expect(find.byKey(const ValueKey('dashboard-error')), findsOneWidget);
    });

    testWidgets('missing outstanding shows Not available, not ₹0.00', (
      tester,
    ) async {
      final api = _Api()
        ..dash = _dashJson(
          suspense: {
            ..._suppliedSuspense(),
            'outstanding': null,
            'projects': [],
          },
        );
      await pump(tester, _inhouse(), api: api);
      expect(_tile(tester, SuspenseMetric.outstanding), 'Not available');
      expect(
        _tile(tester, SuspenseMetric.issued),
        'Not available',
      ); // projectCount 1 but no rows: incomplete
    });

    testWidgets('English dashboard has no overflow', (tester) async {
      await pump(tester, _inhouse());
      expect(tester.takeException(), isNull);
    });
  });

  /// The section itself in Tamil / English at 320-430 dp and 1.6x text. (The dashboard's older project-bar legend has its own
  /// Tamil overflow, unrelated to suspense; reported, not changed.)
  group('suspense section layout', () {
    Future<void> pumpSection(
      WidgetTester tester, {
      required double width,
      Locale? locale,
      double scale = 1.0,
      Map<String, dynamic>? json,
    }) async {
      _phone(tester, width: width);
      final s = SuspenseSummary.fromJson(json ?? _suppliedSuspense())!;
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          builder: (ctx, child) => MediaQuery(
            data: MediaQuery.of(
              ctx,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                SuspenseSection(
                  title: 'Suspense Summary',
                  subtitle: 'All Projects · 1 project(s) · 6 shop(s)',
                  totals: s.totals,
                  note:
                      'Open allocations only. Fully settled allocations are not included.',
                  allocations: s.projects.first.allocations,
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
    }

    testWidgets('Tamil labels, amounts untranslated', (tester) async {
      await pumpSection(tester, width: 360, locale: const Locale('ta'));
      for (final t in [
        'முன்பணச் சுருக்கம்',
        'நிலுவையிலுள்ள முன்பணம்',
        'வழங்கப்பட்ட தொகை',
        'கணக்கு முடிக்கப்பட்ட தொகை',
        'நிலுவையில் உள்ள தொகை',
        'திருப்பி வழங்கிய தொகை',
        'பகுதி வாரியான ஒதுக்கீட்டு விவரங்கள்',
      ]) {
        expect(find.text(t), findsOneWidget, reason: t);
      }
      expect(find.text('மதிப்பிடப்பட்ட தொகை'), findsNothing);
      expect(find.text('ஒதுக்கப்பட்ட தொகை'), findsNothing);
      expect(
        find.text('₹1,078.20'),
        findsNWidgets(2),
      ); // outstanding, issued
      expect(tester.takeException(), isNull);
    });

    for (final w in [320.0, 360.0, 400.0, 430.0]) {
      for (final loc in [const Locale('en'), const Locale('ta')]) {
        testWidgets(
          'no overflow at ${w.toInt()} dp, ${loc.languageCode}, 1.6x text, large amounts',
          (tester) async {
            await pumpSection(
              tester,
              width: w,
              locale: loc,
              scale: 1.6,
              json: {
                ..._suppliedSuspense(),
                'outstanding': 9876543.21,
                'pendingIssue': 1234567.89,
              },
            );
            expect(tester.takeException(), isNull);
            expect(find.text('₹98,76,543.21'), findsOneWidget);
            await tester.tap(
              find.byKey(const ValueKey('suspense-allocations')),
            );
            await tester.pumpAndSettle();
            await tester.tap(
              find.byKey(const ValueKey('suspense-allocation-1')),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
          },
        );
      }
    }
  });

  group('project screen widget', () {
    Future<_Rig> pump(
      WidgetTester tester,
      LiveUser user,
      String projectId, {
      _Api? api,
      double height = 3000,
    }) async {
      _phone(tester, height: height);
      final rig = _Rig(user, api);
      await rig.signIn();
      await rig.shops.load();
      await tester.pumpWidget(
        rig.host(LiveShopsScreen(projectId: projectId, title: 'P')),
      );
      await tester.pump();
      await tester.pump();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox());
        rig.dispose();
      });
      return rig;
    }

    testWidgets(
      'in-house: project figures above the shops; area-wise cards collapsed, then expanded',
      (tester) async {
        final api = _Api()
          ..projects[_pA] = _projectJson(
            _pA,
            estimated: 2500,
            allocated: 2000,
            issued: 2000,
            settled: 750,
            outstanding: 1250,
          );
        await pump(tester, _inhouse(), _pA, api: api);
        expect(api.projectCalls, [_pA]);
        expect(find.text('Project Suspense'), findsOneWidget);
        expect(find.text('Excess Suspense'), findsOneWidget);
        expect(_tile(tester, SuspenseMetric.outstanding), '₹1,250.00');
        expect(find.byKey(const ValueKey('suspense-estimated')), findsNothing);
        expect(find.byKey(const ValueKey('suspense-allocated')), findsNothing);
        expect(_tile(tester, SuspenseMetric.issued), '₹2,000.00');
        expect(_tile(tester, SuspenseMetric.settled), '₹750.00');
        expect(_tile(tester, SuspenseMetric.pendingIssue), '₹0.00');
        expect(_tile(tester, SuspenseMetric.returned), '₹0.00');
        expect(find.text('Shop s1'), findsOneWidget);
        expect(find.text('Shop s2'), findsNothing);
        // section collapsed
        expect(find.text('Othakadai (MADURAI)'), findsNothing);
        await tester.tap(find.text('Area-wise Allocation Details'));
        await tester.pumpAndSettle();
        // cards: name, shops | status, outstanding; figures still collapsed
        expect(find.text('Othakadai (MADURAI)'), findsOneWidget);
        expect(
          find.text('Tirumangalam & Madurai City (MADURAI)'),
          findsOneWidget,
        );
        expect(
          find.text('2 shop(s) | Issued\nOutstanding: ₹463.20'),
          findsOneWidget,
        );
        expect(
          find.text('4 shop(s) | Issued\nOutstanding: ₹615.00'),
          findsOneWidget,
        );
        expect(find.text('Estimated'), findsNothing);
        await tester.tap(find.text('Othakadai (MADURAI)'));
        await tester.pumpAndSettle();
        for (final l in [
          'Estimated',
          'Allocated',
          'Issued',
          'Settled',
          'Returned',
          'Pending Amount',
          'Outstanding',
          'Allocated on',
          'Issued on',
        ]) {
          expect(find.text(l), findsWidgets, reason: l);
        }
        expect(
          find.text('₹463.20'),
          findsNWidgets(4),
        ); // estimated, allocated, issued, outstanding
        expect(find.text('5 Dec 2026'), findsNWidgets(2));
        expect(
          find.textContaining('a1'),
          findsNothing,
        ); // internal ids not shown
        // collapse again
        await tester.tap(find.text('Othakadai (MADURAI)'));
        await tester.pumpAndSettle();
        expect(find.text('Allocated on'), findsNothing);
        // filters still work
        await tester.dragUntilVisible(
          find.textContaining('Rework ('),
          find.byType(ListView).first,
          const Offset(-200, 0),
        );
        await tester.tap(find.textContaining('Rework ('));
        await tester.pump();
        expect(find.text('Shop s1'), findsNothing);
      },
    );

    testWidgets(
      'case 9, switching project shows only that project (no leak while loading)',
      (tester) async {
        final api = _Api()
          ..projects[_pA] = _projectJson(_pA, issued: 1000, outstanding: 1000)
          ..projects[_pB] = _projectJson(_pB, issued: 500, outstanding: 500);
        final rig = await pump(tester, _inhouse(), _pA, api: api);
        expect(_tile(tester, SuspenseMetric.outstanding), '₹1,000.00');
        api.holds[_pB] = Completer<void>();
        await tester.pumpWidget(
          rig.host(LiveShopsScreen(projectId: _pB, title: 'P')),
        );
        await tester.pump();
        expect(find.text('₹1,000.00'), findsNothing);
        expect(find.byKey(const ValueKey('suspense-loading')), findsOneWidget);
        api.holds[_pB]!.complete();
        await tester.pump();
        await tester.pump();
        expect(_tile(tester, SuspenseMetric.outstanding), '₹500.00');
      },
    );

    testWidgets('pull-to-refresh reads the balance again', (tester) async {
      final api = _Api()
        ..projects[_pA] = _projectJson(_pA, issued: 1500, outstanding: 1500);
      await pump(tester, _inhouse(), _pA, api: api, height: 640);
      api.projects[_pA] = _projectJson(
        _pA,
        issued: 1500,
        settled: 500,
        outstanding: 1000,
      );
      await tester.fling(
        find.byType(ListView).last,
        const Offset(0, 400),
        1000,
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(api.projectCalls.length, 2);
      expect(_tile(tester, SuspenseMetric.settled), '₹500.00');
      expect(_tile(tester, SuspenseMetric.outstanding), '₹1,000.00');
    });

    testWidgets('failure shows the error and Retry, never ₹0.00', (
      tester,
    ) async {
      final api = _Api()
        ..projectError = const ApiException(
          code: 'NETWORK',
          message: 'Server down',
        );
      await pump(tester, _inhouse(), _pA, api: api);
      expect(find.byKey(const ValueKey('suspense-error')), findsOneWidget);
      expect(find.text('₹0.00'), findsNothing);
      api.projectError = null;
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();
      expect(_tile(tester, SuspenseMetric.outstanding), '₹1,078.20');
    });

    testWidgets('vendor: no project suspense and no request', (tester) async {
      final api = _Api();
      await pump(tester, _vendor(), _pA, api: api);
      expect(api.projectCalls, isEmpty);
      expect(find.text('Project Suspense'), findsNothing);
      expect(find.text('Shop s1'), findsOneWidget);
      expect(find.byKey(const ValueKey('open-return-amount')), findsNothing);
      expect(find.byKey(const ValueKey('open-submit-bills')), findsNothing);
    });

    testWidgets('in-house: Return Amount below Submit Bills; pending note only from the server keys', (tester) async {
      final api = _Api()..projects[_pA] = {..._projectJson(_pA, issued: 500, outstanding: 500), 'pendingReturnAmount': 200, 'pendingReturnCount': 2};
      await pump(tester, _inhouse(), _pA, api: api);
      final bills = tester.getTopLeft(find.byKey(const ValueKey('open-submit-bills')));
      final ret = tester.getTopLeft(find.byKey(const ValueKey('open-return-amount')));
      expect(ret.dy, greaterThan(bills.dy), reason: 'Return Amount sits below Submit Bills');
      expect(find.text('2 return(s) pending review · ₹200.00'), findsOneWidget);
      // the Returned tile is the ledger figure only (a pending return is not counted)
      expect(_tile(tester, SuspenseMetric.returned), '₹0.00');
      expect(_tile(tester, SuspenseMetric.outstanding), '₹500.00');
    });

    testWidgets('in-house: no pending note when nothing is pending (or an older server sends no keys)', (tester) async {
      final api = _Api()..projects[_pA] = _projectJson(_pA, issued: 500, outstanding: 500);
      await pump(tester, _inhouse(), _pA, api: api);
      expect(find.byKey(const ValueKey('open-return-amount')), findsOneWidget);
      expect(find.byKey(const ValueKey('pending-return-note')), findsNothing);
    });

    testWidgets('all-shops list (no project) shows no suspense', (
      tester,
    ) async {
      _phone(tester);
      final rig = _Rig(_inhouse());
      await rig.signIn();
      await rig.shops.load();
      await tester.pumpWidget(rig.host(const LiveShopsScreen()));
      await tester.pump();
      expect(rig.api.projectCalls, isEmpty);
      expect(find.byType(SuspenseSection), findsNothing);
      await tester.pumpWidget(const SizedBox());
      rig.dispose();
    });
  });
}
