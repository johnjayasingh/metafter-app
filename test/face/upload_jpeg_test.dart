import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:metafter/core/face/face_verification_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a small JPEG is sent as it is', () async {
    final jpeg = img.encodeJpg(img.Image(width: 40, height: 40));
    expect(await FaceVerificationService.toUploadJpeg(jpeg), same(jpeg));
  });

  test('a PNG becomes a JPEG with the same picture', () async {
    final red = img.Image(width: 60, height: 90)
      ..clear(img.ColorRgb8(220, 20, 30));
    final out =
        await FaceVerificationService.toUploadJpeg(img.encodePng(red));
    final decoded = img.decodeJpg(out)!;
    expect((decoded.width, decoded.height), (60, 90));
    expect(decoded.getPixel(30, 45).r, closeTo(220, 6));
    expect(decoded.getPixel(30, 45).b, closeTo(30, 6));
  });

  test('an oversized photo is brought under the limit', () async {
    final random = Random(1);
    final noisy = img.Image(width: 1600, height: 1200);
    for (final p in noisy) {
      p.setRgb(random.nextInt(256), random.nextInt(256), random.nextInt(256));
    }
    final big = img.encodeJpg(noisy, quality: 95);
    expect(big.length, greaterThan(FaceVerificationService.maxImageBytes));
    final out = await FaceVerificationService.toUploadJpeg(big);
    expect(img.decodeJpg(out)!.width, 1024);
    expect(out.length, lessThan(FaceVerificationService.maxImageBytes));
  });
}
