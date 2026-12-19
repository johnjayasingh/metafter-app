import '../network/verification_api.dart';

/// One face reading from the camera.
class FaceReading {
  const FaceReading({
    required this.faces,
    this.turnedLeft = 0,
    this.widthRatio = 0,
  });

  /// How many faces are in view.
  final int faces;

  /// Degrees the head is turned towards the user's own left; right is
  /// negative.
  final double turnedLeft;

  /// Face width as a share of the picture width.
  final double widthRatio;
}

/// What to tell the user about the latest reading.
enum PoseHint { noFace, manyFaces, tooFar, turn, turnLess, hold }

/// Decides when a pose has been held long enough to photograph.
///
/// The limits sit inside the server's own (a straight face within about 13
/// degrees, a turned one beyond about 20) so that what passes here passes
/// there too.
class PoseGuide {
  static const double straightMax = 8;
  static const double turnMin = 25;
  static const double turnMax = 45; // beyond this one eye is hidden
  static const double minWidthRatio = 0.25;
  static const Duration holdFor = Duration(milliseconds: 500);

  DateTime? _since;

  static PoseHint judge(FacePose pose, FaceReading r) {
    if (r.faces == 0) return PoseHint.noFace;
    if (r.faces > 1) return PoseHint.manyFaces;
    if (r.widthRatio < minWidthRatio) return PoseHint.tooFar;
    final towards = switch (pose) {
      FacePose.center => null,
      FacePose.left => r.turnedLeft,
      FacePose.right => -r.turnedLeft,
    };
    if (towards == null) {
      return r.turnedLeft.abs() <= straightMax ? PoseHint.hold : PoseHint.turn;
    }
    if (towards < turnMin) return PoseHint.turn;
    return towards > turnMax ? PoseHint.turnLess : PoseHint.hold;
  }

  /// Feeds a reading. `ready` turns true once the pose was held for [holdFor].
  ({PoseHint hint, bool ready}) add(
      FacePose pose, FaceReading reading, DateTime now) {
    final hint = judge(pose, reading);
    if (hint != PoseHint.hold) {
      _since = null;
      return (hint: hint, ready: false);
    }
    final since = _since ??= now;
    return (hint: hint, ready: now.difference(since) >= holdFor);
  }

  void reset() => _since = null;
}
