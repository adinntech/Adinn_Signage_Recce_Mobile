import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'recce_models.dart';

/// What the retry journal holds for one shop: the boards of the draft that the server has not acknowledged yet.
class DraftJournal {
  DraftJournal({required this.boards, required this.baseAt, required this.savedAt});

  /// Every board of the draft with its phone-only `details` (a draft save replaces the whole list of boards).
  final List<BoardItem> boards;

  /// The newest `details.updatedAt` the server showed when the journal was written (null = it showed none). A journal is applied
  /// only while the server has nothing newer than this: a newer server copy came from another device or the web and wins.
  final DateTime? baseAt;
  final DateTime savedAt;
}

/// A small on-device retry journal of the draft a person is working on, so a save that did not reach the server (no network, the
/// app closed or killed) is not lost with the screen. It is NOT a second source of truth: it is written before every draft save,
/// deleted as soon as the server acknowledges it, cleared on sign out and after submit, and applied on open only when the server
/// has nothing newer. One entry per person and shop (`live_recce_draft_cache_v1:<userId>:<siteId>`), same storage and failure
/// rule as the upload queue: storage that is not available just means no journal, never an error.
class LiveDraftCache {
  LiveDraftCache({Future<SharedPreferences> Function()? prefs}) : _prefs = prefs ?? SharedPreferences.getInstance;

  static const keyPrefix = 'live_recce_draft_cache_v1:';
  final Future<SharedPreferences> Function() _prefs;

  static String keyOf(String userId, String siteId) => '$keyPrefix$userId:$siteId';

  Future<void> save(String userId, String siteId, List<BoardItem> boards, {required DateTime? baseAt}) async {
    try {
      final body = jsonEncode({
        'baseAt': baseAt?.toUtc().toIso8601String(),
        'savedAt': DateTime.now().toUtc().toIso8601String(),
        'boards': [for (final b in boards) b.toJson()],
      });
      await (await _prefs()).setString(keyOf(userId, siteId), body);
    } catch (_) {
      // best effort
    }
  }

  /// The saved journal, or null (none, or unreadable: an unreadable one is removed).
  Future<DraftJournal?> load(String userId, String siteId) async {
    try {
      final prefs = await _prefs();
      final raw = prefs.getString(keyOf(userId, siteId));
      if (raw == null) return null;
      try {
        final j = jsonDecode(raw);
        if (j is! Map || j['boards'] is! List) throw const FormatException('shape');
        return DraftJournal(
          boards: [for (final b in j['boards'] as List) BoardItem.fromJson(Map<String, dynamic>.from(b as Map))],
          baseAt: DateTime.tryParse('${j['baseAt'] ?? ''}'),
          savedAt: DateTime.tryParse('${j['savedAt'] ?? ''}') ?? DateTime.now(),
        );
      } catch (_) {
        await prefs.remove(keyOf(userId, siteId));
        return null;
      }
    } catch (_) {
      return null;
    }
  }

  Future<void> clear(String userId, String siteId) async {
    try {
      await (await _prefs()).remove(keyOf(userId, siteId));
    } catch (_) {
      // best effort
    }
  }

  /// Sign out: every journal of every person on this phone.
  Future<void> clearAll() async {
    try {
      final prefs = await _prefs();
      for (final k in prefs.getKeys().where((k) => k.startsWith(keyPrefix)).toList()) {
        await prefs.remove(k);
      }
    } catch (_) {
      // best effort
    }
  }
}
