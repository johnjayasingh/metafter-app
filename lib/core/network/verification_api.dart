import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'api_client.dart';
import 'api_endpoints.dart';

/// Which way the server wants the user to face. Left and right are the user's
/// own left and right.
enum FacePose { center, left, right }

/// The backend's `/v1/verification/*` endpoints.
///
/// The server compares the images in memory and stores none of them; only
/// `{verified, badgeSig}` survives, on the caller's directory row.
class VerificationApi {
  final ApiClient _api = ApiClient();

  /// Opens an attempt: the three poses to capture, in a random order the
  /// server will check. Valid for five minutes, usable once.
  Future<VerificationChallenge> start() async {
    final res = await _api.post(ApiEndpoints.verificationStart, data: const {});
    final d = res.data as Map;
    return VerificationChallenge(
      id: d['challengeId'] as String,
      poses: [
        for (final p in d['poses'] as List) FacePose.values.byName(p as String),
      ],
    );
  }

  /// Submits one JPEG per pose, in the order asked, and the profile photo.
  Future<VerificationResult> complete({
    required String challengeId,
    required List<Uint8List> frames,
    required Uint8List photo,
  }) async {
    final res = await _api.post(
      ApiEndpoints.verificationComplete,
      data: {
        'challengeId': challengeId,
        'frames': [for (final f in frames) base64Encode(f)],
        'photo': base64Encode(photo),
      },
      // Up to 4 MB going up on a phone network.
      options: Options(sendTimeout: const Duration(seconds: 60)),
    );
    final d = res.data as Map;
    return VerificationResult(
      verified: d['verified'] == true,
      badgeSig: d['badgeSig'] as String?,
      reason: d['reason'] as String?,
    );
  }
}

class VerificationChallenge {
  const VerificationChallenge({required this.id, required this.poses});

  final String id;
  final List<FacePose> poses;
}

class VerificationResult {
  const VerificationResult({
    required this.verified,
    this.badgeSig,
    this.reason,
  });

  final bool verified;

  /// Server signature for the badge, present only when [verified].
  final String? badgeSig;

  /// Why not: `bad_image`, `no_face`, `multiple_faces`, `wrong_pose`, `spoof`,
  /// `inconsistent_frames` or `face_mismatch`.
  final String? reason;
}
