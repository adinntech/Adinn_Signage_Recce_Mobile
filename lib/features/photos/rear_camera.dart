import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';

import 'camera_gps.dart';

/// Site-photo capture that always STARTS on the rear camera. The system camera app that `image_picker` opens ignores the
/// "rear" hint on many phones and reopens the last used (front) lens, so this screen opens the rear lens itself. The person can
/// still flip to the front lens with the button.
///
/// Returns the photo, or null when the person closes the screen. When this camera cannot start (no camera, permission, web)
/// it falls back to the system camera app, so capture never stops working because of this screen.
///
/// [gps] (2026-12-15): the capture's own location request. This screen starts it AT the shutter tap, in parallel with the exposure
/// (one fresh one-shot read, never while the preview is only open). The system-camera fallback cannot report its shutter, so the
/// request starts the moment the picture comes back. The caller then reads it with `gps.resolve(...)`.
Future<XFile?> captureSitePhoto(BuildContext context, {int maxWidth = 2048, int imageQuality = 85, ShutterGps? gps}) async {
  if (!kIsWeb) {
    final result = await Navigator.of(context).push<Object?>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => RearCameraScreen(gps: gps)));
    if (result is XFile) return result;
    if (result is! _CameraUnavailable) return null; // closed by the person
  }
  final shot = await ImagePicker().pickImage(source: ImageSource.camera, preferredCameraDevice: CameraDevice.rear, maxWidth: maxWidth.toDouble(), maxHeight: maxWidth.toDouble(), imageQuality: imageQuality);
  if (shot != null) gps?.begin(); // the system camera has no shutter callback: the fix is read as it returns
  return shot;
}

class _CameraUnavailable {
  const _CameraUnavailable();
}

/// Picks the rear lens first, then any other lens. Null when the phone reports no camera.
@visibleForTesting
CameraDescription? pickStartCamera(List<CameraDescription> all) {
  if (all.isEmpty) return null;
  for (final c in all) {
    if (c.lensDirection == CameraLensDirection.back) return c;
  }
  return all.first;
}

class RearCameraScreen extends StatefulWidget {
  const RearCameraScreen({super.key, this.gps});

  /// Started at the shutter tap (see [captureSitePhoto]).
  final ShutterGps? gps;

  @override
  State<RearCameraScreen> createState() => _RearCameraScreenState();
}

class _RearCameraScreenState extends State<RearCameraScreen> with WidgetsBindingObserver {
  List<CameraDescription> _cameras = const [];
  CameraController? _controller;
  CameraDescription? _current;
  bool _taking = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _start();
  }

  Future<void> _start() async {
    try {
      _cameras = await availableCameras();
      final first = pickStartCamera(_cameras);
      if (first == null) return _giveUp();
      await _open(first);
    } catch (_) {
      _giveUp();
    }
  }

  Future<void> _open(CameraDescription camera) async {
    final old = _controller;
    final next = CameraController(camera, ResolutionPreset.veryHigh, enableAudio: false, imageFormatGroup: ImageFormatGroup.jpeg);
    if (mounted) setState(() { _controller = null; _current = camera; });
    await old?.dispose();
    try {
      await next.initialize();
    } catch (_) {
      await next.dispose();
      return _giveUp();
    }
    if (!mounted) {
      await next.dispose();
      return;
    }
    setState(() => _controller = next);
  }

  void _giveUp() {
    if (_failed || !mounted) return;
    _failed = true;
    Navigator.of(context).pop(const _CameraUnavailable());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    if (state == AppLifecycleState.inactive) {
      _controller = null;
      c.dispose();
      if (mounted) setState(() {});
    } else if (state == AppLifecycleState.resumed && _current != null) {
      _open(_current!);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _flip() async {
    final cur = _current;
    if (cur == null || _taking) return;
    final want = cur.lensDirection == CameraLensDirection.back ? CameraLensDirection.front : CameraLensDirection.back;
    final other = _cameras.where((c) => c.lensDirection == want).firstOrNull;
    if (other != null) await _open(other);
  }

  Future<void> _shoot() async {
    final c = _controller;
    if (c == null || !c.value.isInitialized || _taking) return;
    setState(() => _taking = true);
    try {
      HapticFeedback.selectionClick();
      widget.gps?.reset(); // every shutter press is a new capture: a failed earlier press leaves nothing behind
      widget.gps?.begin(); // the capture's own fresh fix, requested at the shutter and read in parallel with the exposure
      final shot = await c.takePicture();
      if (mounted) Navigator.of(context).pop(shot);
    } catch (_) {
      if (mounted) {
        setState(() => _taking = false);
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not take the photo. Try again.')));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    final ready = c != null && c.value.isInitialized;
    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(children: [
          Center(child: ready ? CameraPreview(c) : const CircularProgressIndicator(color: Colors.white)),
          Positioned(
            top: 4,
            left: 4,
            child: IconButton(tooltip: 'Close', icon: const Icon(Icons.close, color: Colors.white, size: 28), onPressed: () => Navigator.of(context).pop()),
          ),
          Positioned(
            left: 0,
            right: 0,
            bottom: 24,
            child: Row(mainAxisAlignment: MainAxisAlignment.center, children: [
              const SizedBox(width: 72),
              GestureDetector(
                onTap: ready ? _shoot : null,
                child: Container(
                  key: const Key('rear_camera_shutter'),
                  width: 72,
                  height: 72,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: _taking ? Colors.white54 : Colors.white, border: Border.all(color: Colors.white70, width: 4)),
                ),
              ),
              SizedBox(
                width: 72,
                child: _cameras.length > 1
                    ? IconButton(tooltip: 'Switch camera', icon: const Icon(Icons.cameraswitch_outlined, color: Colors.white, size: 30), onPressed: ready ? _flip : null)
                    : null,
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}
