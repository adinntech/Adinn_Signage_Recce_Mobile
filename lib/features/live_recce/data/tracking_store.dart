import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:path_provider/path_provider.dart';

/// Encryption at rest of queue lines. [seal] never loses a line (a failure keeps it plain, like the native queue); [open] gives null
/// for a sealed line it cannot open (other key / damaged) and returns plain lines unchanged (files written before encryption).
abstract class TrackingLineCodec {
  Future<List<String>> seal(List<String> lines);
  Future<List<String?>> open(List<String> lines);
  static const sealedPrefix = 'e1|';
}

/// No encryption (tests, non-Android builds).
class PlainLineCodec implements TrackingLineCodec {
  const PlainLineCodec();
  @override
  Future<List<String>> seal(List<String> lines) async => lines;
  @override
  Future<List<String?>> open(List<String> lines) async => [for (final l in lines) l.startsWith(TrackingLineCodec.sealedPrefix) ? null : l];
}

/// Android: AES-GCM with the Android Keystore key of the native tracking queue (`TrackingCrypto` through `adinn/tracking`).
class KeystoreLineCodec implements TrackingLineCodec {
  static const _ch = MethodChannel('adinn/tracking');
  @override
  Future<List<String>> seal(List<String> lines) async {
    if (lines.isEmpty) return lines;
    try {
      final r = await _ch.invokeListMethod<String>('sealLines', {'lines': lines});
      return r != null && r.length == lines.length ? r : lines;
    } catch (_) {
      return lines; // plugin unavailable: stored as before, never lost
    }
  }

  @override
  Future<List<String?>> open(List<String> lines) async {
    if (!lines.any((l) => l.startsWith(TrackingLineCodec.sealedPrefix))) return lines;
    try {
      final r = await _ch.invokeListMethod<String?>('openLines', {'lines': lines});
      if (r != null && r.length == lines.length) return r;
    } catch (_) {}
    return const PlainLineCodec().open(lines);
  }
}

TrackingLineCodec defaultTrackingLineCodec() => !kIsWeb && defaultTargetPlatform == TargetPlatform.android ? KeystoreLineCodec() : const PlainLineCodec();

/// The GPS points, tracking faults and shop interaction events waiting to reach the server: one JSON line per entry (sealed with the
/// Android Keystore key on Android, [TrackingLineCodec]; plain lines from older versions are still read), in a file of
/// its own for EACH signed-in person, inside the app's private support folder (other apps cannot read it; it is removed with the app).
///
/// - Another person signing in never deletes or reads these files: each person's queue waits until that same person signs in again.
/// - Nothing is dropped silently: lines that cannot be read and entries the server refused as a whole are moved to a separate
///   `.held.jsonl` file of the same person (kept, bounded) instead of being deleted.
/// - Every write replaces the file through a temporary copy + rename, one write at a time, so a crash leaves the old or the new file,
///   never a mix, and two quick changes cannot lose an entry.
class TrackingStore {
  TrackingStore({Future<Directory> Function()? directory, this.maxEntries = 20000, this.maxHeld = 5000, TrackingLineCodec? codec})
      : _directory = directory ?? getApplicationSupportDirectory,
        _codec = codec ?? (directory == null ? defaultTrackingLineCodec() : const PlainLineCodec());

  final Future<Directory> Function() _directory;
  final TrackingLineCodec _codec;

  /// Upper bound of the live queue (about 140 days of 10-minute points). Beyond it the OLDEST entries move to the held file.
  final int maxEntries;
  final int maxHeld;

  final _entries = <Map<String, dynamic>>[];
  String? _user;
  Directory? _dir;
  Future<void> _writing = Future<void>.value();

  int get length => _entries.length;
  bool get isEmpty => _entries.isEmpty;
  String? get user => _user;

  static final _safe = RegExp(r'[^A-Za-z0-9_-]');
  static String _name(String userId, [String suffix = '']) => 'tracking_${userId.replaceAll(_safe, '_')}$suffix.jsonl';

  /// Opens this person's queue (and only theirs). Files of other people are left untouched.
  Future<void> bind(String userId) async {
    if (_user == userId) return;
    await _writing; // the previous person's last write finishes into the previous person's file
    _entries.clear();
    _user = userId;
    try {
      final dir = await _directory();
      await dir.create(recursive: true);
      _dir = dir;
      final file = File('${dir.path}${Platform.pathSeparator}${_name(userId)}');
      final tmp = File('${file.path}.tmp');
      // A crash between "write temp" and "rename": the temp copy is complete only when the main file is gone.
      if (!file.existsSync() && tmp.existsSync()) tmp.renameSync(file.path);
      if (file.existsSync()) {
        final bad = <String>[];
        final raw = file.readAsLinesSync().where((l) => l.trim().isNotEmpty).toList();
        final opened = await _codec.open(raw);
        for (var i = 0; i < raw.length; i++) {
          final line = opened[i];
          if (line == null) {
            bad.add(raw[i]); // sealed with a key this install cannot open: kept aside as it is, never deleted
            continue;
          }
          try {
            final m = jsonDecode(line);
            if (m is Map && m['eventId'] != null) {
              _entries.add(Map<String, dynamic>.from(m));
            } else {
              bad.add(line);
            }
          } catch (_) {
            bad.add(line); // a half-written line (old version / killed while writing): kept aside, not lost
          }
        }
        if (bad.isNotEmpty) await _hold(bad.map((l) => {'raw': l, 'heldReason': 'UNREADABLE'}).toList());
      }
    } catch (_) {
      _dir = null; // storage unavailable: the queue still works in memory for this run
    }
  }

  /// Stops using the current person's queue WITHOUT deleting it (sign out, account change, token revoked).
  Future<void> unbind() async {
    await _writing;
    _entries.clear();
    _user = null;
  }

  Future<void> add(Map<String, dynamic> entry) {
    if (_user == null) return Future<void>.value();
    if (_entries.any((e) => e['eventId'] == entry['eventId'])) return _writing;
    _entries.add(entry);
    if (_entries.length > maxEntries) {
      final over = _entries.sublist(0, _entries.length - maxEntries);
      _entries.removeRange(0, _entries.length - maxEntries);
      unawaited(_hold(over.map((e) => {...e, 'heldReason': 'QUEUE_FULL'}).toList()));
    }
    return _save();
  }

  /// The oldest [max] entries (copies).
  List<Map<String, dynamic>> head(int max) => _entries.take(max).map(Map<String, dynamic>.of).toList();

  /// Entries the server answered for (taken, repeated, or refused one by one) leave the queue.
  Future<void> remove(Set<String> eventIds) {
    if (eventIds.isEmpty) return _writing;
    _entries.removeWhere((e) => eventIds.contains(e['eventId']));
    return _save();
  }

  /// Entries the server refused AS A BATCH (it could not even read them): moved to the held file, never deleted.
  Future<void> holdBack(Set<String> eventIds, String reason) async {
    final out = _entries.where((e) => eventIds.contains(e['eventId'])).map((e) => {...e, 'heldReason': reason}).toList();
    _entries.removeWhere((e) => eventIds.contains(e['eventId']));
    await _hold(out);
    await _save();
  }

  /// Explicit removal of one person's queue files (account deletion only). Never called on sign out or on another sign in.
  Future<void> deleteUserData(String userId) async {
    await _writing;
    if (_user == userId) {
      _entries.clear();
      _user = null;
    }
    try {
      final dir = _dir ?? await _directory();
      for (final suffix in ['', '.held']) {
        final f = File('${dir.path}${Platform.pathSeparator}${_name(userId, suffix)}');
        if (f.existsSync()) f.deleteSync();
      }
    } catch (_) {}
  }

  /// Lines of the current person's held file (for support / tests).
  Future<List<String>> heldLines() async {
    await _writing;
    final u = _user;
    final dir = _dir;
    if (u == null || dir == null) return const [];
    final f = File('${dir.path}${Platform.pathSeparator}${_name(u, '.held')}');
    return f.existsSync() ? f.readAsLinesSync().where((l) => l.trim().isNotEmpty).toList() : const [];
  }

  Future<void> _hold(List<Map<String, dynamic>> items) {
    final u = _user;
    final dir = _dir;
    if (items.isEmpty || u == null || dir == null) return _writing;
    return _writing = _writing.then((_) async {
      try {
        final f = File('${dir.path}${Platform.pathSeparator}${_name(u, '.held')}');
        final old = f.existsSync() ? f.readAsLinesSync().where((l) => l.trim().isNotEmpty).toList() : <String>[];
        final all = [...old, ...await _codec.seal(items.map(jsonEncode).toList())];
        final keep = all.length > maxHeld ? all.sublist(all.length - maxHeld) : all;
        await _atomic(f, keep.join('\n') + (keep.isEmpty ? '' : '\n'));
      } catch (_) {}
    });
  }

  /// Snapshot taken NOW (this person, these entries) and written after the writes before it: no interleaving, no lost entry.
  Future<void> _save() {
    final u = _user;
    final dir = _dir;
    if (u == null || dir == null) return _writing;
    final plain = _entries.map(jsonEncode).toList(); // snapshot NOW; sealing happens inside the write chain (order kept)
    return _writing = _writing.then((_) async {
      try {
        final lines = await _codec.seal(plain);
        await _atomic(File('${dir.path}${Platform.pathSeparator}${_name(u)}'), lines.join('\n') + (lines.isEmpty ? '' : '\n'));
      } catch (_) {
        // disk full / unavailable: the memory copy stays and the next change writes again
      }
    });
  }

  static Future<void> _atomic(File target, String text) async {
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    try {
      await tmp.rename(target.path); // atomic replace on Android / Linux
    } on FileSystemException {
      // Platforms that refuse to rename over a file: delete, then rename (bind() recovers the temp copy after a crash here).
      if (target.existsSync()) target.deleteSync();
      await tmp.rename(target.path);
    }
  }
}
