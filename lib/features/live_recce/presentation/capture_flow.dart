import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/theme/app_theme.dart';
import '../../../core/utils/formatters.dart';
import '../../../core/widgets/app_file_row.dart';
import '../../../core/widgets/common_widgets.dart' show showSnack;
import '../../../data/models/models.dart' show GeoFix;
import '../../../data/services/location_service.dart';
import '../../../l10n/l10n.dart';
import '../../location/gps_widgets.dart' show locationServiceOf;
import '../../photos/rear_camera.dart';
import '../data/recce_models.dart';

/// A photo taken with the camera together with the GPS fix read just before the shutter.
class CapturedPhoto {
  const CapturedPhoto({required this.path, required this.lat, required this.lng, required this.accuracy, required this.capturedAt, this.width, this.height, this.alsoFor = const [], this.gpsAt});

  final String path;
  final double lat;
  final double lng;
  final double accuracy;
  final DateTime capturedAt;

  /// When the GPS fix was read (null = not known: older callers). The shop refusal sends it as the proof's GPS time.
  final DateTime? gpsAt;
  final int? width;
  final int? height;

  /// Photo categories (of the same board) the person chose to use this same picture for as well. Empty = this angle only.
  final List<String> alsoFor;

  CapturedPhoto withAlsoFor(List<String> categories) => CapturedPhoto(path: path, lat: lat, lng: lng, accuracy: accuracy, capturedAt: capturedAt, width: width, height: height, alsoFor: categories, gpsAt: gpsAt);

  /// Accuracy worse than 50 m: shown as "location unverified" (still uploaded; the server flags it too).
  bool get unverified => accuracy > gpsAccuracyLimitM;
}

/// Gets a FRESH GPS fix first (clear message + Retry when permission is denied, location is off or no fresh fix arrives),
/// then opens the camera, then shows a preview with lat/lng/accuracy/time. Returns null when the person cancels.
/// A camera error (permission denied) is explained with Try again / Open settings, never thrown at the caller.
///
/// [otherAngles] are the other photo places of the same board that are still empty. The preview then offers "Use this photo for
/// other angles too": the person ticks the angles and they come back in [CapturedPhoto.alsoFor] (one good view often serves more
/// than one angle, so the same picture is allowed for them).
Future<CapturedPhoto?> captureGeoPhoto(BuildContext context, {required String label, List<PhotoCategoryDef> otherAngles = const []}) async {
  var recovered = await _recoverLostShot();
  while (true) {
    if (!context.mounted) {
      if (recovered != null) _discard(recovered.path);
      return null;
    }
    final fix = await _fixWithRetry(context);
    if (fix == null || !context.mounted) {
      if (recovered != null) {
        // A picture can only carry a location read now; without one it is not kept.
        _discard(recovered.path);
        if (context.mounted) showSnack(context, 'The photo taken before the app closed was not kept: no GPS location.', error: true);
      }
      return null;
    }

    final bool wasRecovered;
    final XFile? shot;
    if (recovered != null) {
      shot = recovered;
      recovered = null;
      wasRecovered = true;
    } else {
      final taken = await _takeShot(context);
      if (taken.retry) continue; // read the GPS again: the dialogs may have taken a while
      shot = taken.shot;
      wasRecovered = false;
    }
    if (shot == null || !context.mounted) return null;

    final takenAt = wasRecovered ? await _shotTime(shot) : DateTime.now().toUtc();
    final path = await keepPhotoCopy(shot.path);
    final size = await _imageSize(path);
    final photo = CapturedPhoto(
      path: path,
      lat: fix.latitude,
      lng: fix.longitude,
      accuracy: fix.accuracyM,
      capturedAt: takenAt,
      width: size?.$1,
      height: size?.$2,
      gpsAt: fix.capturedAt.toUtc(),
    );
    if (!context.mounted) return null;
    final pick = await Navigator.of(context).push<_PreviewPick>(
      MaterialPageRoute(fullscreenDialog: true, builder: (_) => _PhotoPreview(photo: photo, label: label, recovered: wasRecovered, otherAngles: otherAngles)),
    );
    if (pick?.choice == _PreviewChoice.use) return photo.withAlsoFor(pick!.alsoFor);
    _discard(path);
    if (pick?.choice != _PreviewChoice.retake) return null;
  }
}

bool _lostDataChecked = false;

/// Android can kill the app while the camera is open; the picture is then waiting in the picker. It is collected once per
/// app start (the first capture), and only used when a fresh GPS fix can still be read for it.
Future<XFile?> _recoverLostShot() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android || _lostDataChecked) return null;
  _lostDataChecked = true;
  try {
    final lost = await ImagePicker().retrieveLostData();
    if (lost.isEmpty || lost.file == null) return null;
    if (lost.type != null && lost.type != RetrieveType.image) return null;
    return lost.file;
  } catch (_) {
    return null; // never block a new capture because of an old one
  }
}

/// When a recovered picture was really taken (its file time), so the preview and the server do not show "just now".
Future<DateTime> _shotTime(XFile shot) async {
  final now = DateTime.now();
  try {
    final at = await shot.lastModified();
    return (at.isAfter(now) ? now : at).toUtc();
  } catch (_) {
    return now.toUtc();
  }
}

/// Opens the camera. `shot` is null when the person cancels. When the camera cannot open (permission denied, no camera) the
/// reason is shown and the person can try again (`retry: true`), open the app settings, or cancel.
Future<({XFile? shot, bool retry})> _takeShot(BuildContext context) async {
  try {
    final shot = await captureSitePhoto(context, maxWidth: 2400);
    return (shot: shot, retry: false);
  } catch (e) {
    if (!context.mounted) return (shot: null, retry: false);
    final denied = e is PlatformException && e.code.startsWith('camera_access');
    final service = locationServiceOf(context);
    var action = await _askCameraAction(context, denied: denied);
    while (action == _CameraAction.settings) {
      await _openSettingsSafely(service, appSettings: true);
      if (!context.mounted) return (shot: null, retry: false);
      action = await _askCameraAction(context, denied: denied); // shown again for when the person comes back
    }
    return (shot: null, retry: action == _CameraAction.retry);
  }
}

enum _CameraAction { retry, settings, cancel }

Future<_CameraAction?> _askCameraAction(BuildContext context, {required bool denied}) {
  return showDialog<_CameraAction>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.no_photography_outlined, color: AdinnColors.red, size: 32),
      title: Text(denied ? 'Camera permission needed' : 'Camera could not open'),
      content: Text(
        denied
            ? 'Allow camera access to take recce photos.${kIsWeb ? '' : ' Open settings, allow Camera, then come back and try again.'}'
            : 'The camera could not be opened. Close other camera apps and try again.',
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, _CameraAction.cancel), child: const Text('Cancel')),
        if (denied && !kIsWeb) TextButton(onPressed: () => Navigator.pop(ctx, _CameraAction.settings), child: const Text('Open settings')),
        FilledButton(onPressed: () => Navigator.pop(ctx, _CameraAction.retry), child: const Text('Try again')),
      ],
    ),
  );
}

/// Opens the system or app settings. A browser cannot (geolocator_web throws UnsupportedError) and a phone may refuse:
/// either way nothing escapes, the person simply stays in the flow.
Future<void> _openSettingsSafely(LocationService service, {required bool appSettings}) async {
  if (kIsWeb) return;
  try {
    await service.openSettings(appSettings: appSettings);
  } on UnsupportedError {
    // not supported on this platform
  } catch (_) {
    // settings page could not be opened
  }
}

/// Reads the GPS fix. On failure the person sees the reason and can retry, open settings, or cancel (null).
Future<GeoFix?> _fixWithRetry(BuildContext context) async {
  final service = locationServiceOf(context);
  while (true) {
    if (!context.mounted) return null;
    final navigator = Navigator.of(context, rootNavigator: true);
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => const PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(children: [
            SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3)),
            SizedBox(width: 16),
            Expanded(child: Text('Getting your location...')),
          ]),
        ),
      ),
    );
    try {
      // Strict: this position becomes the photo's own, so a fresh reading or nothing (never a stale cached one).
      final fix = await freshFixOf(service);
      navigator.pop();
      return fix;
    } on LocationException catch (e) {
      navigator.pop();
      if (!context.mounted) return null;
      final action = await _askLocationAction(context, e);
      if (action == _LocationAction.cancel || action == null) return null;
      if (action == _LocationAction.settings) {
        await _openSettingsSafely(service, appSettings: e.issue == LocationIssue.permissionDeniedForever);
      }
    } catch (_) {
      navigator.pop();
      if (!context.mounted) return null;
      final again = await _askLocationAction(context, const LocationException(LocationIssue.unavailable, 'Could not read your location.'));
      if (again != _LocationAction.retry) return null;
    }
  }
}

enum _LocationAction { retry, settings, cancel }

Future<_LocationAction?> _askLocationAction(BuildContext context, LocationException e) {
  // A browser cannot open the phone's settings, so it only offers Retry.
  final canOpen = !kIsWeb &&
      (e.issue == LocationIssue.serviceDisabled ||
          e.issue == LocationIssue.permissionDenied ||
          e.issue == LocationIssue.permissionDeniedForever);
  return showDialog<_LocationAction>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.location_off_outlined, color: AdinnColors.red, size: 32),
      title: const Text('Location is needed'),
      content: Text('${e.message}\n\nEvery recce photo must carry the GPS location where it was taken.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, _LocationAction.cancel), child: const Text('Cancel')),
        if (canOpen) TextButton(onPressed: () => Navigator.pop(ctx, _LocationAction.settings), child: const Text('Open settings')),
        FilledButton(onPressed: () => Navigator.pop(ctx, _LocationAction.retry), child: const Text('Retry')),
      ],
    ),
  );
}

/// The camera file lives in a temp folder; keep our own copy until the server has stored the photo. Also gives each extra
/// copy of a picture (the testing switch on the Photos tab) a file of its own.
Future<String> keepPhotoCopy(String source) async {
  if (kIsWeb) return source; // a browser has no app folder; the picked file address stays valid for this session
  try {
    final base = await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}/live_recce_media');
    if (!await dir.exists()) await dir.create(recursive: true);
    final dest = File('${dir.path}/shot_${DateTime.now().microsecondsSinceEpoch}.jpg');
    await File(source).copy(dest.path);
    return dest.path;
  } catch (_) {
    return source;
  }
}

void _discard(String path) {
  if (kIsWeb) return;
  try {
    File(path).deleteSync();
  } catch (_) {}
}

Future<(int, int)?> _imageSize(String path) async {
  try {
    final codec = await ui.instantiateImageCodec(await XFile(path).readAsBytes());
    final frame = (await codec.getNextFrame()).image;
    final r = (frame.width, frame.height);
    frame.dispose();
    return r;
  } catch (_) {
    return null;
  }
}

/// The preview screen on its own: tests cannot run the camera. It pops with what the person decided (`choice`, `alsoFor`), or null.
@visibleForTesting
Widget capturePreviewForTest({required CapturedPhoto photo, required String label, List<PhotoCategoryDef> otherAngles = const []}) =>
    _PhotoPreview(photo: photo, label: label, otherAngles: otherAngles);

enum _PreviewChoice { use, retake }

/// What the person decided on the preview: use or retake, and which other angles get the same picture.
class _PreviewPick {
  const _PreviewPick(this.choice, [this.alsoFor = const []]);
  final _PreviewChoice choice;
  final List<String> alsoFor;
}

class _PhotoPreview extends StatefulWidget {
  const _PhotoPreview({required this.photo, required this.label, this.recovered = false, this.otherAngles = const []});

  final CapturedPhoto photo;
  final String label;

  /// The picture was taken before the app was closed by the phone; the location was read just now.
  final bool recovered;

  /// Empty photo places of the same board this picture may also be used for.
  final List<PhotoCategoryDef> otherAngles;

  @override
  State<_PhotoPreview> createState() => _PhotoPreviewState();
}

class _PhotoPreviewState extends State<_PhotoPreview> {
  var _showAngles = false;
  final _also = <String>{};
  var _decided = false;

  /// Retake and OK can never both run, and a double tap never pops a second route (the screen behind).
  void _decide(_PreviewPick? pick) {
    if (_decided) return;
    _decided = true;
    Navigator.pop(context, pick);
  }

  CapturedPhoto get photo => widget.photo;
  String get label => widget.label;
  bool get recovered => widget.recovered;

  /// "Use this photo for other angles too": a switch row, then one chip per empty angle. Optional; nothing is ticked by default.
  Widget _otherAnglesBox() {
    final angles = widget.otherAngles;
    final all = _also.length == angles.length;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      TextButton.icon(
        key: const Key('also-toggle'),
        style: TextButton.styleFrom(padding: EdgeInsets.zero, alignment: Alignment.centerLeft),
        onPressed: () => setState(() => _showAngles = !_showAngles),
        icon: Icon(_showAngles ? Icons.expand_less : Icons.copy_all_outlined),
        label: Text(_also.isEmpty ? 'Use this photo for other angles too' : 'Also used for ${_also.length} other angle${_also.length == 1 ? '' : 's'}'),
      ),
      if (_showAngles) ...[
        Wrap(spacing: 8, runSpacing: 4, children: [
          for (final c in angles)
            FilterChip(
              key: Key('also-${c.key}'),
              label: Text(c.label),
              selected: _also.contains(c.key),
              onSelected: (on) => setState(() => on ? _also.add(c.key) : _also.remove(c.key)),
            ),
          ActionChip(
            key: const Key('also-all'),
            avatar: Icon(all ? Icons.deselect : Icons.select_all, size: 18),
            label: Text(all ? 'Clear' : 'Select all'),
            onPressed: () => setState(() => all ? _also.clear() : _also.addAll(angles.map((c) => c.key))),
          ),
        ]),
        const Padding(
          padding: EdgeInsets.only(top: 4),
          child: Text('The same picture is saved for each angle you tick, with this location and time.', style: TextStyle(color: AdinnColors.muted, fontSize: 12)),
        ),
      ],
    ]);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(context.ui('Photo Preview')),
          Text(label, style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: Colors.white70)),
        ]),
        leading: IconButton(icon: const Icon(Icons.close), onPressed: () => _decide(null)),
      ),
      body: Column(
        children: [
          Expanded(child: InteractiveViewer(child: Center(child: AppFileRow.image(null, photo.path, fit: BoxFit.contain)))),
          // At most 60% of the screen: the picture keeps the rest even with the angle chips open.
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.6),
            child: Container(
            width: double.infinity,
            color: Colors.white,
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            child: SafeArea(
              top: false,
              // The details scroll when the angle chips are open on a small phone; Retake / OK stay in view.
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                  Row(children: [
                    Icon(photo.unverified ? Icons.wrong_location_outlined : Icons.location_on, color: photo.unverified ? AdinnColors.warning : AdinnColors.success),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        photo.unverified ? 'Location unverified (accuracy ${photo.accuracy.toStringAsFixed(0)} m)' : 'Location captured',
                        style: TextStyle(fontWeight: FontWeight.w800, color: photo.unverified ? AdinnColors.warning : AdinnColors.success),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  Text('Latitude ${photo.lat.toStringAsFixed(6)}    Longitude ${photo.lng.toStringAsFixed(6)}'),
                  Text('Accuracy ${photo.accuracy.toStringAsFixed(1)} m    Time ${fmtDateTime(photo.capturedAt)}'),
                  if (recovered)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        'Recovered: this photo was taken before the app closed. The location above was read just now. Use it only if it is the $label photo, otherwise tap Retake.',
                        style: const TextStyle(color: AdinnColors.warning, fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                  if (photo.unverified)
                    const Padding(
                      padding: EdgeInsets.only(top: 6),
                      child: Text('You can still use this photo, but the reviewer will see the weak location. Retake in an open area for a better fix.', style: TextStyle(color: AdinnColors.muted, fontSize: 12)),
                    ),
                  if (widget.otherAngles.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    _otherAnglesBox(),
                  ],
                  const SizedBox(height: 8),
                  Text(context.ui('Is this photo clear?'), style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16)),
                  Text(context.ui('Review the captured photo before continuing.'), style: const TextStyle(color: AdinnColors.muted, fontSize: 12)),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(children: [
                    Expanded(child: OutlinedButton.icon(key: const Key('preview-retake'), onPressed: () => _decide(const _PreviewPick(_PreviewChoice.retake)), icon: const Icon(Icons.refresh), label: Text(context.ui('Retake')))),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        key: const Key('preview-use'),
                        onPressed: () => _decide(_PreviewPick(_PreviewChoice.use, [for (final c in widget.otherAngles) if (_also.contains(c.key)) c.key])),
                        icon: const Icon(Icons.check),
                        label: Text(_also.isEmpty ? context.ui('OK') : 'Use for ${_also.length + 1} angles'),
                      ),
                    ),
                  ]),
                ],
              ),
            ),
          ),
          ),
        ],
      ),
    );
  }
}
