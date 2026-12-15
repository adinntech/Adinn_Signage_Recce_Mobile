import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/theme/app_theme.dart';
import '../../core/widgets/app_file_row.dart';
import '../../l10n/l10n.dart';
import 'camera_gps.dart';
import 'rear_camera.dart';

/// What the person decided on the photo preview.
enum PhotoConfirmChoice { ok, retake }

/// Camera → preview → Retake / OK, shared by every site-photo capture that has no preview of its own.
///
/// Opens the existing rear-camera screen ([captureSitePhoto]) and then a preview of the picture just taken.
/// * OK      → returns that picture (the caller then continues its normal saving / angle / upload steps).
/// * Retake  → the unconfirmed picture is deleted and the camera opens again (repeatable).
/// * Back / close, or a cancelled camera → returns null; the unconfirmed picture is deleted.
///
/// Nothing is saved or uploaded here: only the picture the person confirmed leaves this function. The caller owns the
/// target (shop / board / angle) and must read it BEFORE calling, so a slow capture never lands on another board.
/// [shooter] replaces the camera in tests.
///
/// [gps] (2026-12-15): the capture's own location request, started at the shutter and RESET for every retake, so a discarded
/// picture's fix is never reused. After an OK the caller reads it with `gps.resolve(...)`.
Future<XFile?> captureConfirmedSitePhoto(
  BuildContext context, {
  String? boardName,
  int maxWidth = 2048,
  ShutterGps? gps,
  @visibleForTesting Future<XFile?> Function(BuildContext context)? shooter,
}) async {
  while (true) {
    if (!context.mounted) return null;
    gps?.reset();
    final shot = await (shooter != null ? shooter(context) : captureSitePhoto(context, maxWidth: maxWidth, gps: gps));
    if (shot == null) return null; // camera closed
    if (!context.mounted) {
      _discardCandidate(shot.path);
      return null;
    }
    final choice = await Navigator.of(context).push<PhotoConfirmChoice>(
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => PhotoConfirmScreen(path: shot.path, boardName: boardName)),
    );
    if (choice == PhotoConfirmChoice.ok) return shot;
    _discardCandidate(shot.path); // retake, back or close: the candidate is never kept
    if (choice != PhotoConfirmChoice.retake) return null;
  }
}

/// Deletes the camera's temporary file of a rejected candidate (never a file the app keeps).
void _discardCandidate(String path) {
  if (kIsWeb) return;
  try {
    File(path).deleteSync();
  } catch (_) {}
}

/// The preview: the actual picture (original aspect ratio, pinch to zoom), then Retake and OK.
/// Pops with the choice, or null on the close button / Android Back. Only the first tap counts.
class PhotoConfirmScreen extends StatefulWidget {
  const PhotoConfirmScreen({super.key, required this.path, this.boardName});

  final String path;
  final String? boardName;

  @override
  State<PhotoConfirmScreen> createState() => _PhotoConfirmScreenState();
}

class _PhotoConfirmScreenState extends State<PhotoConfirmScreen> {
  var _decided = false;

  /// Retake and OK can never both run, and a double tap never pops a second route.
  void _decide(PhotoConfirmChoice? choice) {
    if (_decided) return;
    _decided = true;
    Navigator.of(context).pop(choice);
  }

  @override
  Widget build(BuildContext context) {
    final board = widget.boardName?.trim() ?? '';
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        leading: IconButton(key: const Key('photo-confirm-close'), icon: const Icon(Icons.close), onPressed: () => _decide(null)),
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(context.ui('Photo Preview')),
          if (board.isNotEmpty) Text(board, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: Colors.white70)),
        ]),
      ),
      body: Column(children: [
        Expanded(child: InteractiveViewer(maxScale: 6, child: Center(child: AppFileRow.image(null, widget.path, fit: BoxFit.contain)))),
        Container(
          width: double.infinity,
          color: Colors.white,
          padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
          child: SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(context.ui('Is this photo clear?'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
              const SizedBox(height: 2),
              Text(context.ui('Review the captured photo before continuing.'), style: const TextStyle(color: AdinnColors.muted, fontSize: 12)),
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('photo-confirm-retake'),
                    onPressed: () => _decide(PhotoConfirmChoice.retake),
                    icon: const Icon(Icons.refresh),
                    label: Text(context.ui('Retake')),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton.icon(
                    key: const Key('photo-confirm-ok'),
                    onPressed: () => _decide(PhotoConfirmChoice.ok),
                    icon: const Icon(Icons.check),
                    label: Text(context.ui('OK')),
                  ),
                ),
              ]),
            ]),
          ),
        ),
      ]),
    );
  }
}
