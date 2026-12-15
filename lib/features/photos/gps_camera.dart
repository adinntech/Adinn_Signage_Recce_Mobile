import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../../core/widgets/common_widgets.dart' show showSnack;
import '../../data/services/location_service.dart';
import '../../l10n/l10n.dart';
import 'camera_gps.dart';
import 'photo_confirm.dart';
import 'rear_camera.dart';

/// A camera picture together with ITS OWN location (never read from EXIF).
class GpsPhoto {
  const GpsPhoto({required this.file, required this.gps});
  final XFile file;
  final CaptureGps gps;
}

/// Replaces the camera in tests. It must start `gps.begin()` itself when it wants to simulate the shutter (otherwise the request
/// starts when the picture comes back).
typedef CameraShooter = Future<XFile?> Function(BuildContext context, ShutterGps gps);

/// Shared camera capture for the flows that keep a picture next to a form (visiting card, bill / return proofs, chat camera):
/// rear-first camera (the app's own, or the phone's camera app with [systemCamera]), fresh one-shot GPS at the shutter, optional
/// Retake / OK preview. The picture is accepted ONLY with a valid fix:
/// when the location cannot be read the person sees why with Retry / Open settings / Cancel, and Cancel throws the picture away.
/// Gallery pictures and PDFs never go through here and carry no location.
Future<GpsPhoto?> captureCameraWithGps(
  BuildContext context, {
  int maxWidth = 2400,
  int imageQuality = 85,
  bool systemCamera = false,
  bool preview = true,
  String? boardName,
  LocationService? service,
  CameraShooter? shooter,
}) async {
  final gps = ShutterGps(service ?? gpsServiceOf(context));
  final XFile? file;
  if (shooter != null) {
    file = await shooter(context, gps);
  } else if (systemCamera) {
    // The phone's own camera app (it has its own Retake / OK and resizes the picture): its shutter cannot be observed, so the one
    // fresh read starts the moment the accepted picture comes back.
    file = await ImagePicker().pickImage(source: ImageSource.camera, preferredCameraDevice: CameraDevice.rear, maxWidth: maxWidth.toDouble(), maxHeight: maxWidth.toDouble(), imageQuality: imageQuality);
    if (file != null) gps.begin();
  } else if (preview) {
    file = await captureConfirmedSitePhoto(context, boardName: boardName, maxWidth: maxWidth, gps: gps);
  } else {
    file = await captureSitePhoto(context, maxWidth: maxWidth, gps: gps);
  }
  if (file == null) return null; // cancelled: nothing is accepted
  if (!context.mounted) {
    discardCameraFile(file.path);
    return null;
  }
  final fix = await gps.resolve(context);
  if (fix == null) {
    discardCameraFile(file.path); // no location: not valid GPS evidence
    if (context.mounted) showSnack(context, context.ui('Photo not added: GPS location is not available. Turn on location, move to an open area and take it again.'), error: true);
    return null;
  }
  return GpsPhoto(file: file, gps: fix);
}

/// Deletes the camera's temporary file of a rejected / cancelled capture.
void discardCameraFile(String path) {
  if (kIsWeb) return;
  try {
    File(path).deleteSync();
  } catch (_) {}
}
