import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:camera/camera.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';

import '../../../../core/face/face_verification_service.dart';
import '../../../../core/face/pose_guide.dart';
import '../../../../core/network/verification_api.dart';
import '../../../../core/theme/app_colors.dart';

/// What [FaceCaptureScreen] pops with; a plain `null` means the user closed it.
class FaceScanOutcome {
  const FaceScanOutcome.captured(FaceCapture this.capture) : problem = null;
  const FaceScanOutcome.failed(String this.problem) : capture = null;

  final FaceCapture? capture;

  /// Why the scan could not run, worded for the user.
  final String? problem;
}

/// Walks the user through the poses the server asked for and takes one photo
/// of each.
///
/// Guidance runs on the phone (ML Kit on the camera stream). It only helps the
/// user get it right: the server repeats every check on the photos and alone
/// decides the result.
class FaceCaptureScreen extends StatefulWidget {
  const FaceCaptureScreen({super.key, required this.challenge});

  final VerificationChallenge challenge;

  @override
  State<FaceCaptureScreen> createState() => _FaceCaptureScreenState();
}

class _FaceCaptureScreenState extends State<FaceCaptureScreen>
    with WidgetsBindingObserver {
  /// The server forgets the challenge after five minutes; leave time to send.
  static const _timeLimit = Duration(minutes: 4);

  final _detector = FaceDetector(
    // Head angles are only reliable in accurate mode.
    options: FaceDetectorOptions(performanceMode: FaceDetectorMode.accurate),
  );
  final _guide = PoseGuide();
  final _frames = <Uint8List>[];

  CameraController? _camera;
  Timer? _timeout;
  PoseHint _hint = PoseHint.noFace;
  bool _busy = false;
  bool _closing = false;

  FacePose get _pose => widget.challenge
      .poses[min(_frames.length, widget.challenge.poses.length - 1)];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
    _timeout = Timer(
        _timeLimit, () => _fail('The face scan took too long. Try again.'));
    _open();
  }

  @override
  void dispose() {
    _closing = true;
    WidgetsBinding.instance.removeObserver(this);
    SystemChrome.setPreferredOrientations([]);
    _timeout?.cancel();
    _camera?.dispose();
    _detector.close();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // The system takes the camera away in the background.
    if (state == AppLifecycleState.paused) _close(null);
  }

  void _close(FaceScanOutcome? outcome) {
    if (_closing || !mounted) return;
    _closing = true;
    Navigator.of(context).pop(outcome);
  }

  void _fail(String problem) => _close(FaceScanOutcome.failed(problem));

  Future<void> _open() async {
    CameraController? camera;
    try {
      final front = (await availableCameras())
          .where((c) => c.lensDirection == CameraLensDirection.front)
          .firstOrNull;
      if (front == null) return _fail('This device has no front camera.');
      camera = CameraController(
        front,
        // About 480p: plenty for the check, and quick to send.
        ResolutionPreset.medium,
        enableAudio: false,
        imageFormatGroup:
            Platform.isIOS ? ImageFormatGroup.bgra8888 : ImageFormatGroup.nv21,
      );
      await camera.initialize();
      if (_closing) return await camera.dispose();
      await camera.lockCaptureOrientation(DeviceOrientation.portraitUp);
      await camera.startImageStream(_onFrame);
      if (!mounted) return await camera.dispose();
      setState(() => _camera = camera);
    } on CameraException catch (e) {
      unawaited(camera?.dispose());
      debugPrint('Face scan: camera failed: ${e.code} ${e.description}');
      _fail(e.code.startsWith('CameraAccess')
          ? 'Camera access is off. Turn it on in Settings to scan your face.'
          : 'The camera could not be started.');
    }
  }

  Future<void> _onFrame(CameraImage image) async {
    final camera = _camera;
    if (_busy || _closing || camera == null) return;
    _busy = true;
    try {
      final faces = await _detector.processImage(InputImage.fromBytes(
        bytes: image.planes.first.bytes,
        metadata: InputImageMetadata(
          size: Size(image.width.toDouble(), image.height.toDouble()),
          rotation: InputImageRotationValue.fromRawValue(
                  camera.description.sensorOrientation) ??
              InputImageRotation.rotation0deg, // Android only
          format:
              Platform.isIOS ? InputImageFormat.bgra8888 : InputImageFormat.nv21,
          bytesPerRow: image.planes.first.bytesPerRow,
        ),
      ));
      if (_closing) return;
      final yaw = faces.firstOrNull?.headEulerAngleY ?? 0;
      final (:hint, :ready) = _guide.add(
        _pose,
        FaceReading(
          faces: faces.length,
          // iOS mirrors the front camera's stream (not its photos).
          turnedLeft: Platform.isIOS ? -yaw : yaw,
          widthRatio: faces.isEmpty
              ? 0
              : faces.first.boundingBox.width / min(image.width, image.height),
        ),
        DateTime.now(),
      );
      if (mounted && hint != _hint) setState(() => _hint = hint);
      if (ready) await _takePhoto(camera);
    } catch (e) {
      debugPrint('Face scan: $e');
      _fail('The face scan stopped unexpectedly. Try again.');
    } finally {
      _busy = false;
    }
  }

  Future<void> _takePhoto(CameraController camera) async {
    // Some Android phones cannot stream and photograph at the same time.
    await camera.stopImageStream();
    final file = File((await camera.takePicture()).path);
    try {
      // The head may have moved since the last reading.
      final faces = await _detector.processImage(InputImage.fromFile(file));
      final hint = PoseGuide.judge(
        _pose,
        FaceReading(
          faces: faces.length,
          turnedLeft: faces.firstOrNull?.headEulerAngleY ?? 0,
          widthRatio: 1,
        ),
      );
      _guide.reset();
      if (hint == PoseHint.hold) {
        _frames.add(await file.readAsBytes());
        unawaited(HapticFeedback.mediumImpact());
      }
    } finally {
      await file.delete();
    }
    if (_frames.length == widget.challenge.poses.length) {
      return _close(FaceScanOutcome.captured(
        FaceCapture(challengeId: widget.challenge.id, frames: _frames),
      ));
    }
    if (_closing || !mounted) return;
    setState(() => _hint = PoseHint.turn);
    await camera.startImageStream(_onFrame);
  }

  String get _instruction => switch (_hint) {
        PoseHint.noFace => 'Fit your face in the oval',
        PoseHint.manyFaces => 'Only you should be in the picture',
        PoseHint.tooFar => 'Come a little closer',
        PoseHint.turnLess => 'Turn back a little',
        PoseHint.hold => 'Hold still',
        PoseHint.turn => switch (_pose) {
            FacePose.center => 'Look straight ahead',
            FacePose.left => 'Slowly turn your head to your left',
            FacePose.right => 'Slowly turn your head to your right',
          },
      };

  @override
  Widget build(BuildContext context) {
    final camera = _camera;
    final width = MediaQuery.sizeOf(context).width * 0.72;
    final size = Size(width, width * 1.3);
    return Scaffold(
      backgroundColor: AppColors.brandBlack,
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close_rounded, color: Colors.white),
                onPressed: () => _close(null),
              ),
            ),
            const Spacer(),
            Container(
              width: size.width,
              height: size.height,
              foregroundDecoration: BoxDecoration(
                borderRadius: BorderRadius.all(
                    Radius.elliptical(size.width / 2, size.height / 2)),
                border: Border.all(
                  width: 4,
                  color: _hint == PoseHint.hold
                      ? const Color(0xFF34C759)
                      : Colors.white,
                ),
              ),
              child: ClipOval(
                child: camera == null
                    ? const Center(
                        child: CircularProgressIndicator(color: Colors.white))
                    : FittedBox(
                        fit: BoxFit.cover,
                        child: SizedBox(
                          width: size.width,
                          height: size.width * camera.value.aspectRatio,
                          child: CameraPreview(camera),
                        ),
                      ),
              ),
            ),
            const SizedBox(height: 32),
            Semantics(
              liveRegion: true,
              child: Text(
                _instruction,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Photo ${min(_frames.length + 1, widget.challenge.poses.length)} '
              'of ${widget.challenge.poses.length}',
              style: const TextStyle(color: Colors.white70, fontSize: 14),
            ),
            const Spacer(flex: 2),
          ],
        ),
      ),
    );
  }
}
