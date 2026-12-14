part of 'recce_models.dart';

/// Suspense (cash advance) of an IN-HOUSE recce login, read-only on the phone.
///
/// Sources (backend `suspense.service.ts`, money stored as integer paise, sent as rupees):
/// * overall: `GET /recce/dashboard` -> `data.suspense` (`summaryFor`, OPEN allocations only = PENDING_ISSUE / ISSUED; absent for vendors).
/// * one project: `GET /recce/inhouse/projects/:projectId/suspense` (`myProject`, every non-cancelled allocation of this login).
///
/// The seven figures (confirmed business meaning):
/// * estimated   - plan cost estimate, reference only (never money held).
/// * allocated   - amount planned / allocated to the person.
/// * issued      - cash actually handed over (independent of allocated, never copied from it).
/// * settled     - expense verified by Finance against bills.
/// * returned    - unused cash given back.
/// * outstanding - still with the person; backend `issued - settled - returned` (ISSUED records). MAIN figure, shown as sent.
/// * pendingIssue - allocated but not yet handed over.
/// Every amount is kept as integer paise; `null` means "not available" and is never shown as zero. The dashboard's top-level
/// `pending` (a SHOP count) and the project row's `amount` (outstanding + pendingIssue) are never read here.

/// Rupees from the API -> paise. Only a finite JSON number is accepted (the contract sends numbers); anything else is unavailable.
int? _paise(dynamic v) {
  if (v is! num || !v.isFinite) return null;
  return (v * 100).round();
}

int? _countOrNull(dynamic v) => v is num && v.isFinite ? v.toInt() : null;

/// "Submitted Bills & Amount": bills of this login still waiting for Recce Operations (backend `submittedBillsAmount` rupees,
/// `submittedBillsCount`). Separate from the seven figures: an approved bill moves into `settled` on the server and leaves this
/// figure; the phone never adds or subtracts it. Null fields = not sent (older server), shown as "Not available".
class SubmittedBills {
  const SubmittedBills({this.paise, this.count});
  final int? paise;
  final int? count;

  /// Null when the server sent neither key.
  static SubmittedBills? fromJson(Json j) {
    if (!j.containsKey('submittedBillsAmount') && !j.containsKey('submittedBillsCount')) return null;
    return SubmittedBills(paise: _paise(j['submittedBillsAmount']), count: _countOrNull(j['submittedBillsCount']));
  }
}

/// The seven figures of a suspense summary. Each one is resolved on its own.
enum SuspenseMetric {
  estimated,
  allocated,
  issued,
  settled,
  returned,
  outstanding,
  pendingIssue,
}

/// The seven amounts in paise; null = not available.
class SuspenseTotals {
  const SuspenseTotals({
    this.estimated,
    this.allocated,
    this.issued,
    this.settled,
    this.returned,
    this.outstanding,
    this.pendingIssue,
  });

  final int? estimated;
  final int? allocated;
  final int? issued;
  final int? settled;
  final int? returned;
  final int? outstanding;
  final int? pendingIssue;

  int? of(SuspenseMetric m) => switch (m) {
    SuspenseMetric.estimated => estimated,
    SuspenseMetric.allocated => allocated,
    SuspenseMetric.issued => issued,
    SuspenseMetric.settled => settled,
    SuspenseMetric.returned => returned,
    SuspenseMetric.outstanding => outstanding,
    SuspenseMetric.pendingIssue => pendingIssue,
  };

  static SuspenseTotals build(int? Function(SuspenseMetric m) f) =>
      SuspenseTotals(
        estimated: f(SuspenseMetric.estimated),
        allocated: f(SuspenseMetric.allocated),
        issued: f(SuspenseMetric.issued),
        settled: f(SuspenseMetric.settled),
        returned: f(SuspenseMetric.returned),
        outstanding: f(SuspenseMetric.outstanding),
        pendingIssue: f(SuspenseMetric.pendingIssue),
      );

  factory SuspenseTotals.fromJson(Json j) =>
      SuspenseTotals.build((m) => _paise(j[m.name]));

  bool sameAs(SuspenseTotals o) =>
      SuspenseMetric.values.every((m) => of(m) == o.of(m));
}

/// One allocation record (one area / leg given to this login).
class SuspenseAllocation {
  const SuspenseAllocation({
    required this.id,
    this.legName,
    this.shops,
    this.status = '',
    this.amounts = const SuspenseTotals(),
    this.allocatedAt,
    this.issuedAt,
  });

  final String id;
  final String? legName;
  final int? shops;
  final String status;
  final SuspenseTotals amounts;
  final DateTime? allocatedAt;
  final DateTime? issuedAt;

  /// The backend says a cancelled allocation carries no money (`myProject` leaves it out of every total).
  bool get cancelled => status == 'CANCELLED';

  factory SuspenseAllocation.fromJson(Json j) => SuspenseAllocation(
    id: _s(j['id']) ?? '',
    legName: _s(j['legName']),
    shops: _countOrNull(j['shops']),
    status: _s(j['status']) ?? '',
    amounts: SuspenseTotals.fromJson(j),
    allocatedAt: _dt(j['allocatedAt']),
    issuedAt: _dt(j['issuedAt']),
  );

  bool sameAs(SuspenseAllocation o) =>
      shops == o.shops && status == o.status && amounts.sameAs(o.amounts);
}

/// The suspense of one project: a row of the overall summary, or the answer of the project endpoint.
class ProjectSuspense {
  const ProjectSuspense({
    required this.projectId,
    this.code,
    this.name,
    this.shops,
    this.direct = const SuspenseTotals(),
    this.allocations = const [],
    this.allocationsValid = true,
    this.submittedBills,
    this.excessPaise,
    this.recognizedPaise,
    this.pendingReturnPaise,
    this.pendingReturnCount,
  });

  final String projectId;

  /// Server `pendingReturnAmount` / `pendingReturnCount`: cash returns waiting for Recce Operations (not yet in `returned`).
  /// Null = not sent (older server). Display only; never added to any figure on the phone.
  final int? pendingReturnPaise;
  final int? pendingReturnCount;

  /// Server `excessAmount` (expense above the net issued cash of this project); null = not sent (older server).
  final int? excessPaise;

  /// Server `recognizedExpense` (settled + open bills); null when not sent.
  final int? recognizedPaise;

  /// Bills waiting for review in this project (server value only, never summed on the phone).
  final SubmittedBills? submittedBills;
  final String? code;
  final String? name;
  final int? shops;

  /// The totals the server sent for this project (null where it sent none).
  final SuspenseTotals direct;

  /// Distinct allocations (by id). Empty when the server sent none.
  final List<SuspenseAllocation> allocations;

  /// False when the allocation list had a record without id or two different records with one id: nothing is added up then.
  final bool allocationsValid;

  /// Each figure: the server's total, else the sum of the allocations when that list is proven complete, else null.
  SuspenseTotals get totals =>
      SuspenseTotals.build((m) => direct.of(m) ?? _fromAllocations(m));

  int? _fromAllocations(SuspenseMetric m) {
    if (!allocationsValid) return null;
    final open = allocations.where((a) => !a.cancelled).toList();
    // Complete = the allocation shops add up to the project shops, and (when the server gave both) the issued amounts agree.
    final s = shops;
    if (s == null) return null;
    var shopSum = 0;
    for (final a in open) {
      if (a.shops == null) return null;
      shopSum += a.shops!;
    }
    if (shopSum != s) return null;
    if (open.isEmpty) return s == 0 ? 0 : null;
    final di = direct.issued;
    if (di != null) {
      var issued = 0;
      for (final a in open) {
        if (a.amounts.issued == null) return null;
        issued += a.amounts.issued!;
      }
      if (issued != di) return null;
    }
    var sum = 0;
    for (final a in open) {
      final v = a.amounts.of(m);
      // One missing value makes the total unknown, never a smaller number.
      if (v == null) return null;
      sum += v;
    }
    return sum;
  }

  factory ProjectSuspense.fromJson(Json j) {
    final seen = <String, SuspenseAllocation>{};
    var valid = true;
    for (final a in _ml(j['allocations']).map(SuspenseAllocation.fromJson)) {
      final prev = seen[a.id];
      if (a.id.isEmpty || (prev != null && !prev.sameAs(a))) {
        valid = false;
      } else {
        seen[a.id] = a;
      }
    }
    return ProjectSuspense(
      projectId: _s(j['projectId']) ?? '',
      code: _s(j['code']),
      name: _s(j['name']),
      shops: _countOrNull(j['shops']),
      direct: SuspenseTotals.fromJson(j),
      allocations: seen.values.toList(),
      allocationsValid: valid,
      submittedBills: SubmittedBills.fromJson(j),
      excessPaise: _paise(j['excessAmount']),
      recognizedPaise: _paise(j['recognizedExpense']),
      pendingReturnPaise: _paise(j['pendingReturnAmount']),
      pendingReturnCount: _countOrNull(j['pendingReturnCount']),
    );
  }

  bool sameAs(ProjectSuspense o) =>
      shops == o.shops &&
      direct.sameAs(o.direct) &&
      allocations.length == o.allocations.length &&
      allocationsValid == o.allocationsValid;
}

/// `data.suspense` of the field dashboard: overall figures of the OPEN allocations of this login, project by project.
class SuspenseSummary {
  const SuspenseSummary({
    this.direct = const SuspenseTotals(),
    this.projectCount,
    this.shopCount,
    this.balanceRevision,
    this.projects = const [],
    this.projectsValid = true,
    this.submittedBills,
    this.excessPaise,
    this.excessProjectCount,
  });

  final SuspenseTotals direct;

  /// Server `excessAmount`: the sum of every project's own excess (no cross-project offset). Null = not sent.
  final int? excessPaise;
  final int? excessProjectCount;

  /// Bills waiting for review across every project of this login (server value only).
  final SubmittedBills? submittedBills;
  final int? projectCount;
  final int? shopCount;
  final int? balanceRevision;
  final List<ProjectSuspense> projects;

  /// False when two different rows had one project id (or a row had none): no overall figure is added up then.
  final bool projectsValid;

  /// Null when the dashboard has no suspense object (vendors, older servers).
  static SuspenseSummary? fromJson(dynamic v) {
    if (v is! Map) return null;
    final j = Map<String, dynamic>.from(v);
    final seen = <String, ProjectSuspense>{};
    var valid = true;
    for (final p in _ml(j['projects']).map(ProjectSuspense.fromJson)) {
      final prev = seen[p.projectId];
      if (p.projectId.isEmpty || (prev != null && !prev.sameAs(p))) {
        valid = false;
      } else {
        seen[p.projectId] = p;
      }
    }
    return SuspenseSummary(
      direct: SuspenseTotals.fromJson(j),
      projectCount: _countOrNull(j['projectCount']),
      shopCount: _countOrNull(j['shopCount']),
      balanceRevision: _countOrNull(j['balanceRevision']),
      projects: seen.values.toList(),
      projectsValid: valid,
      submittedBills: SubmittedBills.fromJson(j),
      excessPaise: _paise(j['excessAmount']),
      excessProjectCount: _countOrNull(j['excessProjectCount']),
    );
  }

  /// Each figure: the server's overall total, else the sum of the project figures (each project: its own total, else its
  /// allocations) when the project list is proven complete (`projectCount` rows), else null. Parent and child amounts are never
  /// added together: a project contributes exactly one number.
  SuspenseTotals get totals =>
      SuspenseTotals.build((m) => direct.of(m) ?? _fromProjects(m));

  int? _fromProjects(SuspenseMetric m) {
    if (!projectsValid ||
        projectCount == null ||
        projectCount != projects.length) {
      return null;
    }
    if (projects.isEmpty) return 0;
    var sum = 0;
    for (final p in projects) {
      final v = p.totals.of(m);
      if (v == null) return null;
      sum += v;
    }
    return sum;
  }

  ProjectSuspense? project(String projectId) {
    for (final p in projects) {
      if (p.projectId == projectId) return p;
    }
    return null;
  }
}

/// ₹ with Indian grouping and two decimals, from paise: 10000000 -> ₹1,00,000.00, -5050 -> -₹50.50. Null -> null (caller shows
/// "Not available").
String? formatInr(int? paise) {
  if (paise == null) return null;
  final neg = paise < 0;
  final abs = paise.abs();
  final rupees = (abs ~/ 100).toString();
  final fraction = (abs % 100).toString().padLeft(2, '0');
  String grouped;
  if (rupees.length <= 3) {
    grouped = rupees;
  } else {
    final last3 = rupees.substring(rupees.length - 3);
    var rest = rupees.substring(0, rupees.length - 3);
    final parts = <String>[];
    while (rest.length > 2) {
      parts.insert(0, rest.substring(rest.length - 2));
      rest = rest.substring(0, rest.length - 2);
    }
    if (rest.isNotEmpty) parts.insert(0, rest);
    grouped = '${parts.join(',')},$last3';
  }
  return '${neg ? '-' : ''}₹$grouped.$fraction';
}

/// One project of `GET /recce/inhouse/suspense/excess` (only projects with an excess). Every amount is the server value.
class ExcessProject {
  const ExcessProject({
    required this.projectId,
    this.code,
    this.name,
    this.issued,
    this.outstanding,
    this.settled,
    this.returned,
    this.submittedBills,
    this.billCount,
    this.recognized,
    this.excess,
    this.pendingBills = 0,
    this.settlingBills = 0,
    this.lastUpdatedAt,
  });

  final String projectId;
  final String? code;
  final String? name;
  final int? issued;
  final int? outstanding;
  final int? settled;
  final int? returned;
  final int? submittedBills;
  final int? billCount;
  final int? recognized;
  final int? excess;
  final int pendingBills;
  final int settlingBills;
  final DateTime? lastUpdatedAt;

  factory ExcessProject.fromJson(Json j) {
    final st = j['billStatus'] is Map ? Map<String, dynamic>.from(j['billStatus'] as Map) : const <String, dynamic>{};
    final at = j['lastUpdatedAt'];
    return ExcessProject(
      projectId: _s(j['projectId']) ?? '',
      code: _s(j['code']),
      name: _s(j['name']),
      issued: _paise(j['issued']),
      outstanding: _paise(j['outstanding']),
      settled: _paise(j['settled']),
      returned: _paise(j['returned']),
      submittedBills: _paise(j['submittedBillsAmount']),
      billCount: _countOrNull(j['submittedBillsCount']),
      recognized: _paise(j['recognizedExpense']),
      excess: _paise(j['excessAmount']),
      pendingBills: _countOrNull(st['pending']) ?? 0,
      settlingBills: _countOrNull(st['settling']) ?? 0,
      lastUpdatedAt: at is String ? DateTime.tryParse(at)?.toLocal() : null,
    );
  }
}

class ExcessSummary {
  const ExcessSummary({this.excess, this.projectCount, this.projects = const []});
  final int? excess;
  final int? projectCount;
  final List<ExcessProject> projects;

  factory ExcessSummary.fromJson(Json j) {
    final seen = <String, ExcessProject>{};
    for (final p in _ml(j['projects']).map(ExcessProject.fromJson)) {
      if (p.projectId.isNotEmpty) seen.putIfAbsent(p.projectId, () => p);
    }
    return ExcessSummary(excess: _paise(j['excessAmount']), projectCount: _countOrNull(j['excessProjectCount']), projects: seen.values.toList());
  }
}
