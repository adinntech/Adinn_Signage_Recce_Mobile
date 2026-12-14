import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../../core/network/api_exception.dart';
import 'recce_api.dart';
import 'recce_controllers.dart' show errorText;
import 'recce_return_models.dart';

/// Submit Return + Return History of ONE project for the signed-in in-house login. Lives as long as the returns screen.
///
/// * Rows have stable keys (never the list index), start as three blank rows and are added / removed freely.
/// * Completely blank rows are ignored; every other row needs at least one payment screenshot and a valid amount.
/// * One idempotency key per submit attempt: a retry after a failure reuses it (no duplicate returns); any change makes a new key.
/// * The phone never posts or recalculates suspense: the server decides what can be returned and moves the money on approval.
class RecceReturnsController extends ChangeNotifier {
  RecceReturnsController(this._api, this.projectId, {this.onChanged, Random? random}) : _random = random ?? Random.secure() {
    for (var i = 0; i < defaultRows; i++) {
      rows.add(BillDraftRow(_newKey()));
    }
  }

  static const defaultRows = 3;

  final RecceApi _api;
  final String projectId;

  /// Called after a successful submit / edit (the screen's caller refreshes the dashboard and the project suspense).
  final VoidCallback? onChanged;
  final Random _random;

  /* ------------------------------------------------------------------ history */
  RecceReturnList? data;
  bool loading = false;
  String? error;
  var _gen = 0;
  var _disposed = false;

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    final gen = ++_gen;
    loading = true;
    error = null;
    _notify();
    try {
      final d = await _api.returns(projectId);
      if (gen != _gen || _disposed) return;
      if (d.projectId.isNotEmpty && d.projectId != projectId) {
        error = 'The server answered for another project.';
      } else {
        data = d;
      }
    } catch (e) {
      if (gen == _gen) error = returnErrorText(e);
    } finally {
      if (gen == _gen) {
        loading = false;
        _notify();
      }
    }
  }

  /// Server figure: what can still be returned (null until loaded or when not sent).
  int? get availablePaise => data?.availability.availablePaise;

  /* ------------------------------------------------------------------ submit form */
  final List<BillDraftRow> rows = [];
  var _seq = 0;
  String? _attemptKey;
  bool submitting = false;
  String? submitError;
  Map<String, List<String>> rowErrors = const {};

  String _newKey() => 'r${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${(_seq++).toRadixString(36)}';

  void _changed() {
    _attemptKey = null;
    submitError = null;
    _notify();
  }

  BillDraftRow? row(String key) {
    for (final r in rows) {
      if (r.key == key) return r;
    }
    return null;
  }

  bool get canAddRow => rows.length < maxReturnRows;

  void addRow() {
    if (!canAddRow) return;
    rows.add(BillDraftRow(_newKey()));
    _changed();
  }

  /// Removes a row. The last remaining row is cleared instead, so the form never becomes empty.
  void removeRow(String key) {
    if (rows.length <= 1) {
      if (row(key) == null) return;
      rows[0] = BillDraftRow(_newKey());
    } else {
      rows.removeWhere((r) => r.key == key);
    }
    rowErrors = {...rowErrors}..remove(key);
    _changed();
  }

  /// Adds picked screenshots; returns the names refused (not a picture, duplicate, or over the per-return limit).
  List<String> addFiles(String key, List<LocalBillFile> files) {
    final r = row(key);
    if (r == null) return files.map((f) => f.name).toList();
    final refused = <String>[];
    for (final f in files) {
      if (!returnFileExtensions.contains(f.extension) || r.files.length >= maxFilesPerReturn || r.files.any((x) => x.path == f.path)) {
        refused.add(f.name);
      } else {
        r.files.add(f);
      }
    }
    _changed();
    return refused;
  }

  void removeFile(String key, LocalBillFile f) {
    row(key)?.files.remove(f);
    _changed();
  }

  bool addVoice(String key, LocalBillFile f) {
    final r = row(key);
    if (r == null || r.voice.length >= maxVoicePerReturn) return false;
    r.voice.add(f);
    _changed();
    return true;
  }

  void removeVoice(String key, LocalBillFile f) {
    row(key)?.voice.remove(f);
    _changed();
  }

  void setDescription(String key, String text) {
    final r = row(key);
    if (r == null || r.description == text) return;
    r.description = text;
    _changed();
  }

  void setAmount(String key, String text) {
    final r = row(key);
    if (r == null || r.amount == text) return;
    r.amount = text;
    _changed();
  }

  List<BillDraftRow> get filledRows => rows.where((r) => !r.isBlank).toList();

  /// Live total of the valid amounts typed so far (paise). Display only.
  int get draftTotalPaise => rows.fold(0, (n, r) => n + (parseReturnAmount(r.amount).paise ?? 0));

  Map<String, List<String>> validate() {
    final out = <String, List<String>>{};
    for (final r in filledRows) {
      final p = <String>[];
      if (r.files.isEmpty) p.add('Attach at least one payment screenshot');
      final a = parseReturnAmount(r.amount);
      if (a.error != null) p.add(a.error!);
      if (r.description.trim().length > 1000) p.add('Description is too long');
      if (p.isNotEmpty) out[r.key] = p;
    }
    return out;
  }

  /// True when the typed total is above what the server said can be returned (the server checks again on submit).
  bool get totalExceedsAvailable {
    final a = availablePaise;
    return a != null && draftTotalPaise > a;
  }

  Future<bool> submit() async {
    if (submitting) return false;
    final filled = filledRows;
    if (filled.isEmpty) {
      submitError = 'Add at least one return';
      _notify();
      return false;
    }
    final problems = validate();
    rowErrors = problems;
    if (problems.isNotEmpty) {
      submitError = 'Fix the highlighted returns';
      _notify();
      return false;
    }
    if (totalExceedsAvailable) {
      submitError = 'The total is more than the amount you can return';
      _notify();
      return false;
    }
    final paise = {for (final r in filled) r.key: parseReturnAmount(r.amount).paise!};
    _attemptKey ??= 'returns-${DateTime.now().millisecondsSinceEpoch}-${_random.nextInt(1 << 32).toRadixString(36)}';
    submitting = true;
    submitError = null;
    _notify();
    try {
      await _api.submitReturns(projectId, idempotencyKey: _attemptKey!, rows: filled, paiseByKey: paise);
      if (_disposed) return true;
      rows
        ..clear()
        ..addAll([for (var i = 0; i < defaultRows; i++) BillDraftRow(_newKey())]);
      rowErrors = const {};
      _attemptKey = null;
      onChanged?.call();
      await load();
      return true;
    } catch (e) {
      // Rows and the key are kept: a retry of the same rows cannot create the returns twice.
      submitError = returnErrorText(e);
      return false;
    } finally {
      submitting = false;
      _notify();
    }
  }

  /* ------------------------------------------------------------------ edit / resubmit */
  bool editing = false;

  /// Edits a PENDING or REJECTED return. Returns null on success, else the message to show.
  Future<String?> edit(
    RecceReturn ret, {
    required String amount,
    required String description,
    required List<String> keepFiles,
    required List<String> keepVoice,
    List<LocalBillFile> newFiles = const [],
    List<LocalBillFile> newVoice = const [],
  }) async {
    if (editing) return 'Please wait';
    if (!ret.editable) return 'An approved return cannot be changed';
    final a = parseReturnAmount(amount);
    if (a.error != null) return a.error;
    if (keepFiles.length + newFiles.length == 0) return 'Attach at least one payment screenshot';
    if (keepFiles.length + newFiles.length > maxFilesPerReturn) return 'At most $maxFilesPerReturn screenshots per return';
    if (keepVoice.length + newVoice.length > maxVoicePerReturn) return 'At most $maxVoicePerReturn voice notes per return';
    if (newFiles.any((f) => !returnFileExtensions.contains(f.extension))) return 'Only JPG or PNG screenshots are accepted';
    editing = true;
    _notify();
    try {
      await _api.editReturn(projectId, ret.id,
          expectedVersion: ret.currentVersion,
          paise: a.paise!,
          description: description,
          keepFiles: keepFiles,
          keepVoice: keepVoice,
          newFiles: newFiles,
          newVoice: newVoice);
      onChanged?.call();
      await load();
      return null;
    } catch (e) {
      return returnErrorText(e);
    } finally {
      editing = false;
      _notify();
    }
  }

  static String returnErrorText(Object e) {
    if (e is ApiException && e.statusCode == 404 && e.code == 'NOT_FOUND' && e.message == 'Route not found') {
      return 'This server does not have the return amount feature yet. Update the backend and try again.';
    }
    return errorText(e);
  }

  Future<Uint8List> fileBytes(String returnId, String fileId) => _api.returnFile(projectId, returnId, fileId);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
