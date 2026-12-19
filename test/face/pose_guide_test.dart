import 'package:flutter_test/flutter_test.dart';
import 'package:metafter/core/face/pose_guide.dart';
import 'package:metafter/core/network/verification_api.dart';

void main() {
  FaceReading at(double left) =>
      FaceReading(faces: 1, turnedLeft: left, widthRatio: 0.4);

  test('judges each pose from the user’s own point of view', () {
    expect(PoseGuide.judge(FacePose.center, at(0)), PoseHint.hold);
    expect(PoseGuide.judge(FacePose.center, at(-15)), PoseHint.turn);
    expect(PoseGuide.judge(FacePose.left, at(30)), PoseHint.hold);
    expect(PoseGuide.judge(FacePose.left, at(-30)), PoseHint.turn);
    expect(PoseGuide.judge(FacePose.left, at(60)), PoseHint.turnLess);
    expect(PoseGuide.judge(FacePose.right, at(-30)), PoseHint.hold);
    expect(PoseGuide.judge(FacePose.right, at(30)), PoseHint.turn);
  });

  test('asks for exactly one face, close enough', () {
    expect(PoseGuide.judge(FacePose.center, const FaceReading(faces: 0)),
        PoseHint.noFace);
    expect(
        PoseGuide.judge(
            FacePose.center, const FaceReading(faces: 2, widthRatio: 0.4)),
        PoseHint.manyFaces);
    expect(
        PoseGuide.judge(
            FacePose.center, const FaceReading(faces: 1, widthRatio: 0.1)),
        PoseHint.tooFar);
  });

  test('is ready only after the pose was held without a break', () {
    final guide = PoseGuide();
    final t = DateTime(2026);
    DateTime ms(int n) => t.add(Duration(milliseconds: n));
    expect(guide.add(FacePose.left, at(30), ms(0)).ready, isFalse);
    expect(guide.add(FacePose.left, at(30), ms(400)).ready, isFalse);
    expect(guide.add(FacePose.left, at(5), ms(450)).ready, isFalse);
    expect(guide.add(FacePose.left, at(30), ms(600)).ready, isFalse);
    expect(guide.add(FacePose.left, at(30), ms(1100)).ready, isTrue);
  });
}
