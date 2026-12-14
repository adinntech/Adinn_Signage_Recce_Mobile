import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../../core/network/api_exception.dart';
import 'recce_api.dart';
import 'recce_bill_models.dart';
import 'recce_controllers.dart' show errorText;

/// Submit Bills + Bill History of ONE project for the signed-in in-house login. Lives as long as the bills screen.
///
/// * Rows have stable keys (never the list index), start as three blank rows and are added / removed freely.
/// * Completely blank rows are ignored on submit; every other row needs at least one picture / PDF and a valid amount.
/// * One idempotency key per submit attempt: a retry after a network failure reuses it (the server returns the first result, no
///   duplicate bills); any change to the rows makes a new key.
/// * The phone never settles or recalculates suspense: after a submit / edit it only re-reads the server ([onChanged]).
class RecceBillsController extends ChangeNotifier {
  RecceBillsController(this._api, this.projectId, {this.onChanged, Random? random}) : _random = random ?? Random.secure() {
    for (var i = 0; i < defaultRows; i++) {
      rows.add(BillDraftRow(_newKey()));
    }
  }

  static const defaultRows = 3;

  final RecceApi _api;
  final String projectId;

  /// Called after a successful submit / edit (the screen refreshes the dashboard and project suspense).
  final VoidCallback? onChanged;
  final Random _random;

  /* ------------------------------------------------------------------ history */
  RecceBillList? data;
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
      final d = await _api.bills(projectId);
      if (gen != _gen || _disposed) return;
      // An answer for another project is never shown.
      if (d.projectId.isNotEmpty && d.projectId != projectId) {
        error = 'The server answered for another project.';
      } else {
        data = d;
      }
    } catch (e) {
      if (gen == _gen) error = billErrorText(e);
    } finally {
      if (gen == _gen) {
        loading = false;
        _notify();
      }
    }
  }

  /* ------------------------------------------------------------------ submit form */
  final List<BillDraftRow> rows = [];
  var _seq = 0;
  String? _attemptKey;
  bool submitting = false;
  String? submitError;

  /// Row key -> problems shown under the row after a submit attempt.
  Map<String, List<String>> rowErrors = const {};

  String _newKey() => 'r${DateTime.now().microsecondsSinceEpoch.toRadixString(36)}${(_seq++).toRadixString(36)}';

  void _changed() {
    _attemptKey = null; // different content -> a new submission
    submitError = null;
    _notify();
  }

  BillDraftRow? row(String key) {
    for (final r in rows) {
      if (r.key == key) return r;
    }
    return null;
  }

  bool get canAddRow => rows.length < maxBillRows;

  void addRow() {
    if (!canAddRow) return;
    rows.add(BillDraftRow(_newKey()));
    _changed();
  }

  /// Removes a row. The last remaining row is cleared instead, so the form never becomes empty.
  void removeRow(String key) {
    if (rows.length <= 1) {
      final r = row(key);
      if (r == null) return;
      rows[0] = BillDraftRow(_newKey());
    } else {
      rows.removeWhere((r) => r.key == key);
    }
    rowErrors = {...rowErrors}..remove(key);
    _changed();
  }

  /// Adds picked files; returns the names refused (wrong type or over the per-bill limit).
  List<String> addFiles(String key, List<LocalBillFile> files) {
    final r = row(key);
    if (r == null) return files.map((f) => f.name).toList();
    final refused = <String>[];
    for (final f in files) {
      if (!billFileExtensions.contains(f.extension) || r.files.length >= maxFilesPerBill || r.files.any((x) => x.path == f.path)) {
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
    if (r == null || r.voice.length >= maxVoicePerBill) return false;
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

  /// Dropdown choice of one bill (null clears it). Only this row changes; hidden custom text is never sent.
  void setDescriptionChoice(String key, String? choice) {
    final r = row(key);
    if (r == null || r.descChoice == choice) return;
    r.descChoice = choice;
    _syncDescription(r);
    _changed();
  }

  void setCustomDescription(String key, String text) {
    final r = row(key);
    if (r == null || r.customText == text) return;
    r.customText = text;
    _syncDescription(r);
    _changed();
  }

  void _syncDescription(BillDraftRow r) {
    r.description = switch (r.descChoice) {
      null => '',
      billDescriptionCustom => r.customText,
      final preset => preset,
    };
  }

  void setAmount(String key, String text) {
    final r = row(key);
    if (r == null || r.amount == text) return;
    r.amount = text;
    _changed();
  }

  /// Rows that will be sent (blank ones are skipped).
  List<BillDraftRow> get filledRows => rows.where((r) => !r.isBlank).toList();

  /// Live total of the valid amounts typed so far (paise). Display only; the server keeps its own totals.
  int get draftTotalPaise => rows.fold(0, (n, r) => n + (parseBillAmount(r.amount).paise ?? 0));

  /// Problems per row key, empty when the form can be sent.
  Map<String, List<String>> validate() {
    final out = <String, List<String>>{};
    for (final r in filledRows) {
      final p = <String>[];
      if (r.files.isEmpty) p.add('Attach at least one bill picture or PDF');
      final a = parseBillAmount(r.amount);
      if (a.error != null) p.add(a.error!);
      if (r.descChoice == billDescriptionCustom && r.customText.trim().isEmpty) p.add('Enter the custom description');
      if (r.description.trim().length > 1000) p.add('Description is too long');
      if (p.isNotEmpty) out[r.key] = p;
    }
    return out;
  }

  /// Sends every filled row. Returns true when the server stored them.
  Future<bool> submit() async {
    if (submitting) return false;
    final filled = filledRows;
    if (filled.isEmpty) {
      submitError = 'Add at least one bill';
      _notify();
      return false;
    }
    final problems = validate();
    rowErrors = problems;
    if (problems.isNotEmpty) {
      submitError = 'Fix the highlighted bills';
      _notify();
      return false;
    }
    final paise = {for (final r in filled) r.key: parseBillAmount(r.amount).paise!};
    _attemptKey ??= 'bills-${DateTime.now().millisecondsSinceEpoch}-${_random.nextInt(1 << 32).toRadixString(36)}';
    submitting = true;
    submitError = null;
    _notify();
    try {
      await _api.submitBills(projectId, idempotencyKey: _attemptKey!, rows: filled, paiseByKey: paise);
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
      // The key is kept: a retry of the same rows cannot create the bills twice.
      submitError = billErrorText(e);
      return false;
    } finally {
      submitting = false;
      _notify();
    }
  }

  /* ------------------------------------------------------------------ edit / resubmit */
  bool editing = false;

  /// Edits a PENDING or REJECTED bill. Returns null on success, else the message to show.
  Future<String?> edit(
    RecceBill bill, {
    required String amount,
    required String description,
    required List<String> keepFiles,
    required List<String> keepVoice,
    List<LocalBillFile> newFiles = const [],
    List<LocalBillFile> newVoice = const [],
  }) async {
    if (editing) return 'Please wait';
    if (!bill.editable) return 'A settled bill cannot be changed';
    final a = parseBillAmount(amount);
    if (a.error != null) return a.error;
    if (keepFiles.length + newFiles.length == 0) return 'Attach at least one bill picture or PDF';
    if (keepFiles.length + newFiles.length > maxFilesPerBill) return 'At most $maxFilesPerBill files per bill';
    if (keepVoice.length + newVoice.length > maxVoicePerBill) return 'At most $maxVoicePerBill voice notes per bill';
    if (newFiles.any((f) => !billFileExtensions.contains(f.extension))) return 'Only JPG, PNG or PDF bills are accepted';
    editing = true;
    _notify();
    try {
      await _api.editBill(projectId, bill.id,
          expectedVersion: bill.currentVersion,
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
      return billErrorText(e);
    } finally {
      editing = false;
      _notify();
    }
  }

  /// A server without the bills module answers the global 404 "Route not found": say so plainly instead.
  static String billErrorText(Object e) {
    if (e is ApiException && e.statusCode == 404 && e.code == 'NOT_FOUND' && e.message == 'Route not found') {
      return 'This server does not have the bills feature yet. Update the backend and try again.';
    }
    return errorText(e);
  }

  Future<Uint8List> fileBytes(String billId, String fileId) => _api.billFile(projectId, billId, fileId);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
