import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../l10n/l10n.dart';

/// Asked only when the person presses Start on a project. Live tracking needs the app to run without battery restriction.
/// Returns true when the app is already unrestricted or the person said Yes and allowed it in the system prompt;
/// false on No / refusal (the caller must not start). Android only: web, iOS and tests return true untouched.
Future<bool> ensureBatteryUnrestricted(BuildContext context) async {
  if (kIsWeb || !Platform.isAndroid) return true;
  if (await Permission.ignoreBatteryOptimizations.isGranted) return true;
  if (!context.mounted) return false;
  final yes = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: Text(ctx.ui('Allow unrestricted battery use?')),
      content: Text(ctx.ui(
          'Live tracking needs the app to run without battery restriction. Choose Yes, then Allow. If you choose No the project cannot be started.')),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(ctx.ui('No'))),
        FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(ctx.ui('Yes'))),
      ],
    ),
  );
  if (yes != true) return false;
  return (await Permission.ignoreBatteryOptimizations.request()).isGranted;
}

/// Asked when the person presses Start (Phase 2): the live tracking notification must be visible, so without the Android 13+
/// notification permission the project is not started (never silent tracking). Android only; web, iOS and tests return true.
Future<bool> ensureTrackingNotifications(BuildContext context) async {
  if (kIsWeb || !Platform.isAndroid) return true;
  if (await Permission.notification.isGranted) return true;
  if (!context.mounted) return false;
  final yes = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      title: Text(ctx.ui('Allow notifications?')),
      content: Text(ctx.ui(
          'While a project is started, the app shows a notification that live tracking is ON. Choose Yes, then Allow. If you choose No the project cannot be started.')),
      actions: [
        TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: Text(ctx.ui('No'))),
        FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: Text(ctx.ui('Yes'))),
      ],
    ),
  );
  if (yes != true) return false;
  return requestTrackingNotifications();
}

/// System request; a permanently refused permission opens the app settings instead (the person allows it there).
Future<bool> requestTrackingNotifications() async {
  if (kIsWeb || !Platform.isAndroid) return true;
  try {
    final st = await Permission.notification.request();
    if (st.isGranted) return true;
    if (st.isPermanentlyDenied) await openAppSettings();
    return (await Permission.notification.status).isGranted;
  } catch (_) {
    return false;
  }
}
