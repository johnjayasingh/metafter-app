import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import '../network/verification_api.dart';

/// Frames captured for one verification attempt, waiting to be submitted.
class FaceCapture {
  const FaceCapture({required this.challengeId, required this.frames});

  final String challengeId;

  /// One JPEG per pose, in the order the server asked for.
  final List<Uint8List> frames;
}

/// The two server steps around the face scan.
class FaceVerificationService {
  FaceVerificationService._();
  static final FaceVerificationService instance = FaceVerificationService._();

  /// The server refuses pictures whose base64 is longer than 1.4 million
  /// characters.
  static const int maxImageBytes = 1000 * 1000;
  static const int _maxWidth = 1024;

  final VerificationApi _api = VerificationApi();

  Future<VerificationChallenge> start() => _api.start();

  Future<VerificationResult> resolve(
          FaceCapture capture, String photoPath) async =>
      _api.complete(
        challengeId: capture.challengeId,
        frames: capture.frames,
        photo: await toUploadJpeg(await File(photoPath).readAsBytes()),
      );

  /// The server takes JPEG only, up to [maxImageBytes]. Gallery pictures can
  /// be PNG screenshots or large, so convert what does not fit.
  static Future<Uint8List> toUploadJpeg(Uint8List image) async {
    final isJpeg = image.length > 3 &&
        image[0] == 0xFF &&
        image[1] == 0xD8 &&
        image[2] == 0xFF;
    if (isJpeg && image.length <= maxImageBytes) return image;

    final codec = await ui.instantiateImageCodecWithSize(
      await ui.ImmutableBuffer.fromUint8List(image),
      getTargetSize: (w, h) =>
          ui.TargetImageSize(width: w > _maxWidth ? _maxWidth : null),
    );
    final picture = (await codec.getNextFrame()).image;
    final pixels = await picture.toByteData();
    final (width, height) = (picture.width, picture.height);
    picture.dispose();
    codec.dispose();
    return compute(
      (bytes) => img.encodeJpg(
        img.Image.fromBytes(
            width: width, height: height, bytes: bytes, numChannels: 4),
        quality: 85,
      ),
      pixels!.buffer,
    );
  }
}
