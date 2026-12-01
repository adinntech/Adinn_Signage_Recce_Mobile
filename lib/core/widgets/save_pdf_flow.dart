import 'dart:typed_data';

import 'package:flutter/material.dart';

import '../../l10n/l10n.dart';
import '../theme/app_theme.dart';
import '../utils/save_file.dart';
import 'common_widgets.dart';

/// Saves that are running right now (file name + size). A second call for
/// the same file while one is still writing (double tap on Download, on the
/// preview icon or on Retry) returns null instead of saving a "(1)" copy.
final Set<String> _savesInFlight = {};

/// Saves [bytes] as a PDF on the device (Downloads/AdinnRecce on Android,
/// a browser download in Chrome) and tells the user where it went, with
/// Open and Share. A failure shows the real reason with Retry.
/// Returns where it was saved, or null when saving failed or the same file
/// is already being saved.
Future<SavedFile?> savePdfAndNotify(
  BuildContext context,
  Uint8List bytes,
  String fileName,
) async {
  final key = '$fileName#${bytes.length}';
  if (!_savesInFlight.add(key)) return null;
  final SavedFile saved;
  try {
    saved = await savePdfToDevice(bytes, fileName);
  } catch (e) {
    _savesInFlight.remove(key);
    if (context.mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            key: const Key('save_pdf_error'),
            backgroundColor: AdinnColors.redDark,
            content: Text(
              context.uf('Could not save the PDF: {0}', [e]),
            ),
            action: SnackBarAction(
              key: const Key('save_pdf_retry'),
              label: context.ui('Retry'),
              textColor: Colors.white,
              onPressed: () {
                if (context.mounted) savePdfAndNotify(context, bytes, fileName);
              },
            ),
          ),
        );
    }
    return null;
  }
  _savesInFlight.remove(key);
  if (!context.mounted) return saved;
  // Not awaited: the caller's busy state must not wait for the dialog.
  showDialog<void>(
    context: context,
    builder: (_) => SavedPdfDialog(saved: saved, bytes: bytes),
  );
  return saved;
}

/// "PDF saved" dialog: where the file is, Open and Share.
class SavedPdfDialog extends StatelessWidget {
  const SavedPdfDialog({super.key, required this.saved, required this.bytes});

  final SavedFile saved;
  final Uint8List bytes;

  Future<void> _open(BuildContext context) async {
    final ok = await openSavedFile(saved);
    if (!ok && context.mounted) {
      showSnack(
        context,
        context.ui('No app could open the PDF. Find it in the Files app, or '
            'use Share.'),
        error: true,
      );
    }
  }

  Future<void> _share(BuildContext context) async {
    try {
      await sharePdfFile(bytes, saved.name);
    } catch (e) {
      if (context.mounted) {
        showSnack(
          context,
          context.uf('Sharing is not available: {0}', [e]),
          error: true,
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final hint = saved.inBrowser
        ? context.ui("Check your browser's Downloads.")
        : saved.publicDownloads
        ? context.ui('Open the Files app and go to Downloads > AdinnRecce.')
        : null;
    return AlertDialog(
      key: const Key('saved_pdf_dialog'),
      title: Text(
        context.ui(saved.inBrowser ? 'PDF downloaded' : 'PDF saved'),
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w800),
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.uf('Saved to {0}', [saved.displayPath]),
            key: const Key('saved_pdf_path'),
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
          if (hint != null) ...[
            const SizedBox(height: 8),
            Text(
              hint,
              style: const TextStyle(fontSize: 12.5, color: AdinnColors.muted),
            ),
          ],
        ],
      ),
      actions: [
        if (saved.canOpen)
          TextButton.icon(
            key: const Key('saved_pdf_open'),
            onPressed: () => _open(context),
            icon: const Icon(Icons.open_in_new, size: 18),
            label: Text(context.ui('Open')),
          ),
        // In a browser sharing would just download the file again.
        if (!saved.inBrowser)
          TextButton.icon(
            key: const Key('saved_pdf_share'),
            onPressed: () => _share(context),
            icon: const Icon(Icons.share_outlined, size: 18),
            label: Text(context.ui('Share')),
          ),
        FilledButton(
          key: const Key('saved_pdf_close'),
          onPressed: () => Navigator.of(context).pop(),
          child: Text(context.ui('Close')),
        ),
      ],
    );
  }
}
