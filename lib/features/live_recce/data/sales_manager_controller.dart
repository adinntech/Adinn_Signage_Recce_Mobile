import 'dart:async';
import 'package:flutter/foundation.dart';

import 'recce_api.dart';
import 'recce_models.dart';

/// Optional sales manager details of ONE shop of ONE project (the server keeps one record per project + shop). Every board and media
/// line of the shop shows this same controller, so nothing is entered twice and nothing is copied per board. All four parts are optional:
/// nothing here is read by the readiness checks or the submit.
///
/// Text edits are sent as the changed fields only, in order, a moment after typing stops. A value not yet confirmed by the server stays
/// visible (it is the field's pending value) and is retried; an older answer never overwrites a newer edit.
class SalesManagerController extends ChangeNotifier {
  SalesManagerController(this._api, this.siteId, {this._debounce = const Duration(milliseconds: 700)});

  final RecceApi _api;
  final String siteId;
  final Duration _debounce;

  SalesManager saved = const SalesManager();
  bool loaded = false;
  bool loading = false;
  String? loadError;

  /// Text typed but not yet confirmed by the server: field ('name' | 'email' | 'phone') -> value.
  final Map<String, String> _pending = {};
  bool saving = false;
  String? saveError;

  Uint8List? cardBytes;
  bool cardBusy = false;
  String? cardError;
  Uint8List? _failedCard;

  Future<void> _tail = Future<void>.value();
  Timer? _timer;
  bool _disposed = false;

  static final _email = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]{2,}$');

  /// null = fine (empty is fine: every field is optional).
  static String? emailError(String v) => v.trim().isEmpty || _email.hasMatch(v.trim()) ? null : 'Enter a valid email address';

  /// The same normalisation as the server: +91 / 91 / 0 prefixes and separators dropped.
  static String normalizePhone(String raw) {
    var d = raw.replaceAll(RegExp(r'[^\d+]'), '').replaceFirst(RegExp(r'^\+'), '');
    if (d.length == 12 && d.startsWith('91')) {
      d = d.substring(2);
    } else if (d.length == 11 && d.startsWith('0')) {
      d = d.substring(1);
    }
    return d;
  }

  static String? phoneError(String v) => v.trim().isEmpty || RegExp(r'^[6-9]\d{9}$').hasMatch(normalizePhone(v)) ? null : 'Enter a valid 10-digit mobile number';

  /// What the field shows: the pending (typed, not yet confirmed) value, else the server's.
  String valueOf(String field) => _pending[field] ?? switch (field) {
        'name' => saved.name,
        'email' => saved.email,
        _ => saved.phone,
      };

  bool get hasPending => _pending.isNotEmpty;
  bool get hasAny => !saved.isEmpty || hasPending;

  void _ping() {
    if (!_disposed) notifyListeners();
  }

  /// Reads the shop's saved details (and, when there is a card, its picture). A newer local edit is never replaced by it.
  Future<void> load() async {
    if (loading || _disposed) return;
    loading = true;
    loadError = null;
    _ping();
    try {
      saved = await _api.salesManager(siteId);
      loaded = true;
    } catch (e) {
      loadError = e.toString();
    } finally {
      loading = false;
    }
    _ping();
    unawaited(_ensureCard());
    if (hasPending) unawaited(flush()); // typed earlier, not confirmed yet
  }

  Future<void> _ensureCard() async {
    final name = saved.cardName;
    if (name == null || cardBytes != null || _disposed) return;
    try {
      final b = await _api.salesCardBytes(siteId);
      if (!_disposed && saved.cardName == name && cardBytes == null) {
        cardBytes = b;
        _ping();
      }
    } catch (_) {
      // the thumbnail is a convenience; the card stays saved on the server
    }
  }

  /// A text field changed to a valid value (or was cleared). Saved shortly after typing stops.
  void edit(String field, String value) {
    assert(const {'name', 'email', 'phone'}.contains(field));
    final v = field == 'phone' ? (value.trim().isEmpty ? '' : normalizePhone(value)) : value.trim();
    final current = switch (field) { 'name' => saved.name, 'email' => saved.email, _ => saved.phone };
    if (v == current && !_pending.containsKey(field)) return;
    if (field == 'email') {
      _pending[field] = v.toLowerCase();
    } else {
      _pending[field] = v;
    }
    saveError = null;
    _timer?.cancel();
    _timer = Timer(_debounce, () => unawaited(flush()));
    _ping();
  }

  /// Sends the pending fields now (the section was left, or the user tapped Retry).
  Future<void> flush() {
    _timer?.cancel();
    if (_pending.isEmpty) return _tail;
    return _tail = _tail.then((_) => _send());
  }

  Future<void> _send() async {
    if (_pending.isEmpty || _disposed) return;
    final snap = Map<String, String>.from(_pending);
    saving = true;
    _ping();
    try {
      final r = await _api.saveSalesManager(siteId, name: snap['name'], email: snap['email'], phone: snap['phone']);
      saved = r;
      snap.forEach((k, v) {
        if (_pending[k] == v) _pending.remove(k); // a newer edit of the same field stays pending
      });
      saveError = null;
    } catch (e) {
      saveError = e.toString();
    } finally {
      saving = false;
    }
    _ping();
  }

  /// Stores or replaces the card. The earlier card stays untouched unless the server confirms the new one.
  Future<void> setCard(Uint8List bytes, {String filename = 'card.jpg'}) => _tail = _tail.then((_) async {
        if (_disposed) return;
        cardBusy = true;
        cardError = null;
        _failedCard = null;
        _ping();
        try {
          saved = await _api.uploadSalesCard(siteId, bytes, filename: filename);
          cardBytes = bytes;
        } catch (e) {
          cardError = e.toString();
          _failedCard = bytes;
        } finally {
          cardBusy = false;
        }
        _ping();
      });

  Future<void> retryCard() => _failedCard == null ? Future<void>.value() : setCard(_failedCard!);

  Future<void> removeCard() => _tail = _tail.then((_) async {
        if (_disposed || !saved.hasCard) return;
        cardBusy = true;
        cardError = null;
        _failedCard = null;
        _ping();
        try {
          saved = await _api.removeSalesCard(siteId);
          cardBytes = null;
        } catch (e) {
          cardError = e.toString();
        } finally {
          cardBusy = false;
        }
        _ping();
      });

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}

/// The controllers of the shops opened in this session, one per shop (so another shop never shows this shop's details and an
/// answer for shop A can never land in shop B). Dropped on sign out.
class SalesManagerHub {
  SalesManagerHub(this._api);
  final RecceApi _api;
  final Map<String, SalesManagerController> _byShop = {};

  SalesManagerController of(String siteId) => _byShop.putIfAbsent(siteId, () => SalesManagerController(_api, siteId));

  void reset() {
    for (final c in _byShop.values) {
      c.dispose();
    }
    _byShop.clear();
  }
}
