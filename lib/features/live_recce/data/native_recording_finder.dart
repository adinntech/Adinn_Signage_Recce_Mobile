import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import 'native_recording_matcher.dart';

/// The folder picker / folder reader of the phone (Android Storage Access Framework). Only the one folder the person chose is readable.
abstract class NativeRecordingSource {
  Future<bool> hasFolder();
  Future<bool> pickFolder();

  /// Automatic search (no folder choice) through the phone's media index. Needs the audio-read permission; only audio made during the
  /// call whose folder / name says "call" (or holds the shop number) is returned.
  Future<bool> autoGranted() async => false;
  Future<bool> requestAuto() async => false;
  Future<List<NativeCandidate>> autoCandidates(DateTime from, DateTime to, String phoneTail) async => const [];
  Future<List<NativeCandidate>> candidates(DateTime from, DateTime to);

  /// A private copy of one candidate (the original is never touched), or null.
  Future<String?> copyToCache(NativeCandidate c);
  Future<int?> durationSeconds(String path);
}

/// Formats the server accepts for a call recording.
const nativeAcceptedExt = {'m4a', 'mp3', 'ogg', 'wav', 'webm'};

class ChannelNativeRecordingSource implements NativeRecordingSource {
  static const _ch = MethodChannel('adinn/call_recording');

  @override
  Future<bool> hasFolder() async => (await _ch.invokeMethod<bool>('hasFolder')) == true;

  @override
  Future<bool> pickFolder() async => (await _ch.invokeMethod<bool>('pickFolder')) == true;

  @override
  Future<bool> autoGranted() async => (await _ch.invokeMethod<bool>('autoGranted')) == true;

  @override
  Future<bool> requestAuto() async {
    final s = await Permission.audio.request();
    return s.isGranted && await autoGranted();
  }

  @override
  Future<List<NativeCandidate>> autoCandidates(DateTime from, DateTime to, String phoneTail) async => _map(await _ch.invokeMethod<List<dynamic>>('autoCandidates', {'fromMs': from.millisecondsSinceEpoch, 'toMs': to.millisecondsSinceEpoch, 'phoneTail': phoneTail}) ?? const []);

  List<NativeCandidate> _map(List<dynamic> r) => [
        for (final e in r)
          if (e is Map)
            NativeCandidate(
              uri: '${e['uri']}',
              name: '${e['name']}',
              modifiedAt: DateTime.fromMillisecondsSinceEpoch((e['modifiedMs'] as num).toInt()),
              size: (e['size'] as num?)?.toInt() ?? 0,
              durationSeconds: (e['durationSec'] as num?)?.toInt(),
              folder: e['folder'] as String?,
            ),
      ];

  @override
  Future<List<NativeCandidate>> candidates(DateTime from, DateTime to) async {
    return _map(await _ch.invokeMethod<List<dynamic>>('candidates', {'fromMs': from.millisecondsSinceEpoch, 'toMs': to.millisecondsSinceEpoch}) ?? const []);
  }

  @override
  Future<String?> copyToCache(NativeCandidate c) => _ch.invokeMethod<String>('copyToCache', {'uri': c.uri, 'name': c.name});

  @override
  Future<int?> durationSeconds(String path) async {
    final p = AudioPlayer();
    try {
      await p.setSource(DeviceFileSource(path));
      return (await p.getDuration())?.inSeconds;
    } catch (_) {
      return null;
    } finally {
      await p.dispose();
    }
  }
}

Future<String?> fileSha256(String path) async {
  try {
    return (await sha256.bind(File(path).openRead()).first).toString();
  } catch (_) {
    return null;
  }
}
