import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../../core/network/api_exception.dart';
import 'recce_api.dart';
import 'recce_bill_models.dart';
import 'recce_controllers.dart' show errorText;
import 'recce_models.dart';

/// The visit photo of a shop refusal: taken with the rear camera in this flow, with the GPS fix read just before the shutter.
class RefusalPhoto {
  const RefusalPhoto({required this.path, required this.lat, required this.lng, required this.accuracy, required this.capturedAt, required this.gpsAt});
  final String path;
  final double lat;
  final double lng;
  final double accuracy;
  final DateTime capturedAt;
  final DateTime gpsAt;
}

/// Shop Refused (physical visit proof) of one shop: the server state and history plus the proof being prepared. Nothing is decided on
/// the phone: the server checks contact, session, GPS, photo and reason again. A failed send keeps the proof and its request key, so a
/// retry never records a second refusal.
class ShopRefusalController extends ChangeNotifier {
  ShopRefusalController(this._api, this.siteId, {String Function()? newKey}) : _newKey = newKey ?? _randomKey;

  final RecceApi _api;
  final String siteId;
  final String Function() _newKey;

  ShopRefusalView? view;
  bool loading = false;
  String? loadError;
  bool submitting = false;
  double progress = 0;
  String? submitError;

  RefusalPhoto? photo;
  String? reasonCode;
  String remarks = '';
  final List<LocalBillFile> voice = [];

  String? _pendingKey;
  String? _pendingSig;
  bool _disposed = false;

  ShopRefusalState? get refusal => view?.refusal;
  List<RefusalReason> get reasons => view?.refusal.reasons ?? defaultRefusalReasons;
  RefusalReason? get reason => reasons.where((r) => r.code == reasonCode).firstOrNull;
  List<RefusalRecord> get history => view?.history ?? const [];

  Future<void> load({bool silent = false}) async {
    if (!silent) {
      loading = true;
      loadError = null;
      _notify();
    }
    try {
      final v = await _api.shopRefusal(siteId);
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

  void setPhoto(RefusalPhoto? p) {
    if (submitting) return;
    photo = p;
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

  /// The problem with the prepared proof (English, localised by the screen), or null when it can be sent.
  String? validate() {
    if (photo == null) return 'Take the shop photo with the camera';
    if (reasonCode == null) return 'Choose the reason';
    if (reason == null) return 'This reason is no longer available. Choose another reason';
    if (reasonCode == 'OTHER' && remarks.trim().length < 3 && voice.isEmpty) return 'For "Other", explain the reason in the remarks or add a voice note';
    return null;
  }

  bool get ready => validate() == null && !submitting;

  /// Sends the proof. True when the server recorded it (or had already recorded the same request).
  Future<bool> submit() async {
    if (submitting) return false;
    final problem = validate();
    final p = photo;
    if (problem != null || p == null) {
      submitError = problem ?? 'Take the shop photo with the camera';
      _notify();
      return false;
    }
    final sig = [p.path, p.capturedAt.toIso8601String(), reasonCode, remarks.trim(), ...voice.map((v) => v.path)].join('|');
    if (sig != _pendingSig) {
      _pendingSig = sig;
      _pendingKey = _newKey();
    }
    submitting = true;
    submitError = null;
    progress = 0;
    _notify();
    try {
      final v = await _api.submitRefusal(
        siteId,
        idempotencyKey: _pendingKey!,
        reasonCode: reasonCode!,
        remarks: remarks,
        photoPath: p.path,
        lat: p.lat,
        lng: p.lng,
        accuracy: p.accuracy,
        gpsAt: p.gpsAt,
        capturedAt: p.capturedAt,
        voice: List.of(voice),
        onProgress: (x) {
          progress = x;
          _notify();
        },
      );
      if (_disposed) return true;
      view = v;
      photo = null;
      reasonCode = null;
      remarks = '';
      voice.clear();
      _pendingKey = null;
      _pendingSig = null;
      return true;
    } catch (e) {
      if (_disposed) return false;
      submitError = errorText(e);
      // The shop changed meanwhile (already refused, contact reopened, session ended): show the server's state; the proof stays.
      if (e is ApiException && e.statusCode == 409) load(silent: true);
      return false;
    } finally {
      submitting = false;
      _notify();
    }
  }

  Future<Uint8List> fileBytes(String refusalId, String fileId) => _api.refusalFile(siteId, refusalId, fileId);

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
    return 'refusal-${DateTime.now().microsecondsSinceEpoch}-${List.generate(8, (_) => r.nextInt(36).toRadixString(36)).join()}';
  }
}
