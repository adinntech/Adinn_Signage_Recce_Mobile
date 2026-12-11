import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../../core/network/api_exception.dart';
import 'recce_api.dart';
import 'recce_bill_models.dart';
import 'recce_controllers.dart' show errorText;
import 'recce_models.dart';

/// The Shop Contact Verification of one shop: the server state and history, plus the answer being prepared (Yes / No, reason, remarks,
/// voice notes). Nothing is unlocked on the phone: only the server's answer changes [view]. A failed send keeps the answer and its
/// request key, so a retry never records a second attempt.
class ShopContactController extends ChangeNotifier {
  ShopContactController(this._api, this.siteId, {String Function()? newKey}) : _newKey = newKey ?? _randomKey;

  final RecceApi _api;
  final String siteId;
  final String Function() _newKey;

  ShopContactView? view;
  bool loading = false;
  String? loadError;
  bool submitting = false;

  /// The call session of the call this answer belongs to (set by the Call button; null when the call had no session).
  String? callSessionId;
  double progress = 0;
  String? submitError;

  /// The answer being prepared. [attended] starts unset: the person must choose.
  bool? attended;
  String? reasonCode;
  String remarks = '';
  final List<LocalBillFile> voice = [];

  /// "Retry Contact / Revisit Shop" was pressed on a held shop: show the question again (nothing is unlocked by this).
  bool retryOpen = false;

  String? _pendingKey;
  String? _pendingSig;
  bool _disposed = false;

  ShopContactState? get contact => view?.contact;
  List<HoldReason> get reasons => (view?.reasons ?? defaultHoldReasons).where((r) => !retiredHoldReasonCodes.contains(r.code)).toList();

  /// The chosen reason, only while it is still offered (a draft may hold a retired one).
  String? get activeReasonCode => reasons.any((r) => r.code == reasonCode) ? reasonCode : null;
  List<ContactAttempt> get history => view?.history ?? const [];

  /// The question is shown for a shop still to be verified, and for a held shop after "Retry Contact / Revisit Shop".
  bool get showQuestion {
    final c = contact;
    if (c == null || !c.required || c.confirmed) return false;
    return c.status == ContactStatus.pending || retryOpen;
  }

  HoldReason? get reason => reasons.where((r) => r.code == reasonCode).firstOrNull;

  Future<void> load({bool silent = false}) async {
    if (!silent) {
      loading = true;
      loadError = null;
      _notify();
    }
    try {
      final v = await _api.shopContact(siteId);
      if (_disposed) return;
      view = v;
      loadError = null;
    } catch (e) {
      if (!_disposed && (!silent || view == null)) loadError = errorText(e);
    } finally {
      loading = false;
      _notify();
    }
  }

  void setAttended(bool v) {
    if (submitting) return;
    attended = v;
    submitError = null;
    _notify();
  }

  void setReason(String? code) {
    if (submitting) return;
    reasonCode = code;
    submitError = null;
    _notify();
  }

  void setRemarks(String v) {
    remarks = v;
    if (submitError != null) {
      submitError = null;
      _notify();
    }
  }

  void addVoice(LocalBillFile f) {
    voice.add(f);
    submitError = null;
    _notify();
  }

  void removeVoice(LocalBillFile f) {
    voice.remove(f);
    _notify();
  }

  void openRetry() {
    retryOpen = true;
    _clearAnswer();
    _notify();
  }

  void cancelRetry() {
    if (submitting) return;
    retryOpen = false;
    _clearAnswer();
    _notify();
  }

  /// The problem with the prepared answer (English text, localised by the screen), or null when it can be sent.
  String? validate() {
    if (attended == null) return 'Choose Yes or No';
    if (attended == true) return null;
    if (reasonCode == null) return 'Choose the reason';
    if (activeReasonCode == null) return 'This reason is no longer available. Choose another reason';
    if (reasonCode == 'OTHER' && remarks.trim().length < 3 && voice.isEmpty) return 'For "Other", explain the reason in the remarks or add a voice note';
    return null;
  }

  /// Sends the answer. True when the server recorded it (or had already recorded the same request).
  Future<bool> submit() async {
    if (submitting) return false;
    final problem = validate();
    final c = contact;
    if (problem != null || c == null) {
      submitError = problem ?? 'Could not load this shop.';
      _notify();
      return false;
    }
    final yes = attended == true;
    final sig = [yes, if (!yes) reasonCode, if (!yes) remarks.trim(), if (!yes) ...voice.map((v) => v.path), c.attemptCount].join('|');
    if (sig != _pendingSig) {
      _pendingSig = sig;
      _pendingKey = _newKey();
    }
    submitting = true;
    submitError = null;
    progress = 0;
    _notify();
    try {
      final v = await _api.submitContactAttempt(
        siteId,
        idempotencyKey: _pendingKey!,
        attended: yes,
        expectedAttemptCount: c.attemptCount,
        reasonCode: yes ? null : reasonCode,
        remarks: yes ? '' : remarks,
        voice: yes ? const [] : List.of(voice),
        callSessionId: callSessionId,
        onProgress: (p) {
          progress = p;
          _notify();
        },
      );
      if (_disposed) return true;
      view = v;
      retryOpen = false;
      _clearAnswer();
      _pendingKey = null;
      _pendingSig = null;
      return true;
    } catch (e) {
      if (_disposed) return false;
      submitError = errorText(e);
      // Someone (or this phone in an earlier request) changed the shop meanwhile: show the server's state; the answer stays typed.
      if (e is ApiException && e.statusCode == 409) unawaitedLoad();
      return false;
    } finally {
      submitting = false;
      _notify();
    }
  }

  void unawaitedLoad() => load(silent: true);

  Future<Uint8List> voiceBytes(String attemptId, String fileId) => _api.contactVoice(siteId, attemptId, fileId);

  void _clearAnswer() {
    attended = null;
    reasonCode = null;
    remarks = '';
    voice.clear();
    submitError = null;
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  static String _randomKey() {
    final r = Random.secure();
    return 'contact-${DateTime.now().microsecondsSinceEpoch}-${List.generate(8, (_) => r.nextInt(36).toRadixString(36)).join()}';
  }
}
