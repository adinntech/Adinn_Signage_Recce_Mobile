import 'package:camera/camera.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:signage_recce/features/photos/rear_camera.dart';

CameraDescription cam(String n, CameraLensDirection d) => CameraDescription(name: n, lensDirection: d, sensorOrientation: 90);

void main() {
  test('the rear lens is chosen first even when the front lens is listed first', () {
    final picked = pickStartCamera([cam('front', CameraLensDirection.front), cam('back', CameraLensDirection.back)]);
    expect(picked?.name, 'back');
  });

  test('without a rear lens the first camera is used, and no camera gives null', () {
    expect(pickStartCamera([cam('front', CameraLensDirection.front)])?.name, 'front');
    expect(pickStartCamera(const []), isNull);
  });
}
