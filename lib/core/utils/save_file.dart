import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:url_launcher/url_launcher.dart';

/// Folder (inside the phone's public Downloads) every exported PDF goes to.
const kExportFolder = 'AdinnRecce';

/// Where a saved file ended up.
class SavedFile {
  const SavedFile({
    required this.name,
    required this.displayPath,
    this.uri,
    this.publicDownloads = false,
    this.inBrowser = false,
  });

  /// Final file name (may carry a " (1)" suffix when the name was taken).
  final String name;

  /// What the user is told, e.g. `Downloads/AdinnRecce/<name>`.
  final String displayPath;

  /// Android content URI or desktop file path used to open the file.
  final String? uri;

  /// True when the file sits in the phone's public Downloads folder.
  final bool publicDownloads;

  /// True when a browser download was started (no path is known).
  final bool inBrowser;

  bool get canOpen => !inBrowser && (uri != null && uri!.isNotEmpty);
}

/// A save that failed; [message] is the real, user-readable reason.
class FileSaveException implements Exception {
  const FileSaveException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// The platform side of saving: injectable so tests never touch a device,
/// the disk or the browser.
abstract class FileSink {
  Future<SavedFile> savePdf(Uint8List bytes, String fileName);
  Future<bool> open(SavedFile file);
  Future<void> share(Uint8List bytes, String fileName);
}

/// The sink used by the app (replaced in tests).
class FileSaver {
  static FileSink sink = DeviceFileSink();
}

/// A safe `.pdf` file name: only the last path part, no characters a file
/// system rejects, never empty.
String safePdfFileName(String name) {
  var n = name
      .split(RegExp(r'[\\/]'))
      .lastWhere((e) => e.trim().isNotEmpty, orElse: () => '')
      .replaceAll(RegExp(r'[:*?"<>|\x00-\x1f]+'), '_')
      .trim();
  if (n.toLowerCase().endsWith('.pdf')) n = n.substring(0, n.length - 4);
  n = n.replaceAll(RegExp(r'^\.+'), '').trim();
  if (n.isEmpty) n = 'Recce_report';
  return '$n.pdf';
}

/// First of `name`, `name (1)`, `name (2)` ... that is not [taken] (the
/// extension stays at the end). Used on desktop; the Android bridge applies
/// the same rule natively.
String uniqueFileName(String name, bool Function(String candidate) taken) {
  if (!taken(name)) return name;
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  for (var i = 1; ; i++) {
    final candidate = '$stem ($i)$ext';
    if (!taken(candidate)) return candidate;
  }
}

/// Saves a PDF where the user can find it again and returns where it went.
///
/// * Android: public `Downloads/AdinnRecce/` (MediaStore, no permission).
/// * Browser: starts a normal browser download.
/// * Desktop: the user's Downloads (or Documents) folder / AdinnRecce.
/// An existing name is never overwritten (" (1)", " (2)" ... is added).
Future<SavedFile> savePdfToDevice(Uint8List bytes, String fileName) async {
  if (bytes.isEmpty) {
    throw const FileSaveException('The PDF is empty, nothing to save.');
  }
  return _guard(
    () => FileSaver.sink.savePdf(bytes, safePdfFileName(fileName)),
  );
}

/// Opens a saved file in a viewer app. False when nothing could open it.
Future<bool> openSavedFile(SavedFile file) async {
  try {
    return await FileSaver.sink.open(file);
  } catch (_) {
    return false;
  }
}

/// Opens the system share sheet (sharing never replaces saving).
Future<void> sharePdfFile(Uint8List bytes, String fileName) =>
    FileSaver.sink.share(bytes, safePdfFileName(fileName));

/// Turns platform errors into a [FileSaveException] with a readable reason.
Future<T> _guard<T>(Future<T> Function() body) async {
  try {
    return await body();
  } on FileSaveException {
    rethrow;
  } on PlatformException catch (e) {
    throw FileSaveException(e.message ?? e.code);
  } on MissingPluginException {
    throw const FileSaveException(
      'Saving is not available on this device. Reinstall the app.',
    );
  } on FileSystemException catch (e) {
    final os = e.osError?.message ?? '';
    throw FileSaveException(os.isNotEmpty ? os : e.message);
  }
}

/// Real implementation (Android channel, browser download, desktop file).
class DeviceFileSink implements FileSink {
  static const _channel = MethodChannel('adinn/files');

  @override
  Future<SavedFile> savePdf(Uint8List bytes, String fileName) async {
    if (kIsWeb) {
      // The printing plugin downloads the bytes as a file in the browser.
      await Printing.sharePdf(bytes: bytes, filename: fileName);
      return SavedFile(
        name: fileName,
        displayPath: fileName,
        inBrowser: true,
      );
    }
    if (Platform.isAndroid) {
      final r = await _channel.invokeMapMethod<String, String>(
        'saveToDownloads',
        {'bytes': bytes, 'name': fileName, 'mime': 'application/pdf'},
      );
      if (r == null) {
        throw const FileSaveException('The phone did not confirm the save.');
      }
      final uri = r['uri'] ?? '';
      return SavedFile(
        name: r['name'] ?? fileName,
        displayPath: r['displayPath'] ?? '$kExportFolder/$fileName',
        uri: uri.isEmpty ? null : uri,
        // MediaStore saves (content URI) land in the public Downloads folder.
        publicDownloads: uri.isNotEmpty,
      );
    }
    final base =
        await getDownloadsDirectory() ?? await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}$kExportFolder');
    await dir.create(recursive: true);
    final name = uniqueFileName(
      fileName,
      (n) => File('${dir.path}${Platform.pathSeparator}$n').existsSync(),
    );
    final file = File('${dir.path}${Platform.pathSeparator}$name');
    await file.writeAsBytes(bytes, flush: true);
    return SavedFile(name: name, displayPath: file.path, uri: file.path);
  }

  @override
  Future<bool> open(SavedFile file) async {
    if (!file.canOpen) return false;
    if (!kIsWeb && Platform.isAndroid) {
      return await _channel.invokeMethod<bool>('openFile', {
            'uri': file.uri,
            'mime': 'application/pdf',
          }) ??
          false;
    }
    return launchUrl(Uri.file(file.uri!));
  }

  @override
  Future<void> share(Uint8List bytes, String fileName) =>
      Printing.sharePdf(bytes: bytes, filename: fileName);
}
