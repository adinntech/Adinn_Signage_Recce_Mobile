import 'dart:typed_data';

import 'package:signage_recce/core/utils/save_file.dart';

/// A [FileSink] for tests: nothing touches the disk, the phone or a browser.
/// Names are made unique exactly like the real saver (" (1)", " (2)").
class FakeFileSink implements FileSink {
  FakeFileSink({this.failWith, this.canOpen = true, this.browser = false});

  /// When set, every save fails with this message.
  String? failWith;
  bool canOpen;
  bool browser;

  final List<({String name, Uint8List bytes})> saved = [];
  final List<SavedFile> opened = [];
  final List<String> shared = [];
  bool openResult = true;
  int saveCalls = 0;

  @override
  Future<SavedFile> savePdf(Uint8List bytes, String fileName) async {
    saveCalls++;
    if (failWith != null) throw FileSaveException(failWith!);
    final taken = {for (final s in saved) s.name};
    final name = uniqueFileName(fileName, taken.contains);
    saved.add((name: name, bytes: bytes));
    return SavedFile(
      name: name,
      displayPath: browser ? name : 'Downloads/$kExportFolder/$name',
      uri: canOpen && !browser ? 'content://fake/$name' : null,
      publicDownloads: !browser,
      inBrowser: browser,
    );
  }

  @override
  Future<bool> open(SavedFile file) async {
    opened.add(file);
    return openResult;
  }

  @override
  Future<void> share(Uint8List bytes, String fileName) async =>
      shared.add(fileName);
}
