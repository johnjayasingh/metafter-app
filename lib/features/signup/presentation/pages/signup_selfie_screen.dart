import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/face/face_verification_service.dart';
import '../../../../core/network/api_exceptions.dart';
import '../../../../core/routes/app_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../data/signup_draft.dart';
import '../widgets/metafter_primary_button.dart';
import '../widgets/signup_scaffold.dart';
import 'face_capture_screen.dart';

/// Briefs the user, runs the face scan, then hands the photos to the verifying
/// screen, which asks the server whether they match the profile photo.
class SignupSelfieScreen extends StatefulWidget {
  const SignupSelfieScreen({super.key});

  @override
  State<SignupSelfieScreen> createState() => _SignupSelfieScreenState();
}

class _SignupSelfieScreenState extends State<SignupSelfieScreen> {
  final _draft = SignupDraft.instance;
  bool _running = false;

  /// Set once a scan did not complete, whatever the reason. Reveals the skip
  /// path: verification gates the badge, never entry (DESIGN_SPEC §3.8).
  bool _canSkip = false;

  /// The verifying screen shows its `skipped` state when there is no capture.
  void _skip() {
    _draft.update(() => _draft.faceCapture = null);
    context.push(AppRouter.signupVerifying);
  }

  Future<void> _startScan() async {
    if (_running) return;
    setState(() => _running = true);
    FaceScanOutcome? outcome;
    try {
      final challenge = await FaceVerificationService.instance.start();
      if (!mounted) return;
      outcome = await Navigator.of(context).push<FaceScanOutcome>(
        MaterialPageRoute(
          builder: (_) => FaceCaptureScreen(challenge: challenge),
        ),
      );
    } on ApiException catch (e) {
      outcome = FaceScanOutcome.failed(e.code == 'too_many_attempts'
          ? 'Too many tries for now. Try again in an hour.'
          : e.userFriendlyMessage);
    }
    if (!mounted) return;
    final capture = outcome?.capture;
    setState(() {
      _running = false;
      if (capture == null) _canSkip = true;
    });
    if (capture != null) {
      _draft.update(() => _draft.faceCapture = capture);
      context.push(AppRouter.signupVerifying);
    } else if (outcome != null) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(outcome.problem!)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return SignupScaffold(
      showBack: true,
      title: 'Verify it’s really you',
      subtitle: const Text(
        'We’ll run a quick face scan and match it with your profile photo to '
        'confirm your identity.',
      ),
      bottomButton: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          MetafterPrimaryButton(
            label: _running ? 'Starting…' : 'Start face scan',
            onPressed: _running ? null : _startScan,
          ),
          if (_canSkip)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: TextButton(
                onPressed: _skip,
                child: const Text(
                  'Skip for now — verify later',
                  style: TextStyle(color: AppColors.textSecondary),
                ),
              ),
            ),
        ],
      ),
      child: Column(
        children: [
          const SizedBox(height: 8),
          // The scan stage, in the app's own radar language: concentric
          // rings around a red-ringed face oval on the Meet gradient —
          // replacing the flat grey circle that read as a placeholder.
          const Center(child: _ScanStage()),
          const SizedBox(height: 24),
          // Worth saying out loud for photosensitive users: many face scans
          // flash colours, this one only asks for head turns.
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: const Color(0xFFE8F3EC),
              borderRadius: BorderRadius.circular(12),
            ),
            child: const Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.remove_red_eye_outlined,
                    size: 18, color: Color(0xFF1D6E4A)),
                SizedBox(width: 8),
                Flexible(
                  child: Text(
                    'No flashing lights — just turn your head slowly.',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF1D6E4A),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 18),
          const _ScanHint(
            icon: Icons.light_mode_outlined,
            text: 'Find a well-lit spot and take off hats or sunglasses.',
          ),
          const SizedBox(height: 12),
          const _ScanHint(
            icon: Icons.center_focus_weak_rounded,
            text: 'Keep your face in the oval and follow the prompts.',
          ),
        ],
      ),
    );
  }
}

/// The pre-scan stage: MetAfter's radar aesthetic — a dark→red gradient disc,
/// faint concentric rings, and a brand-red face oval with a soft glow. Echoes
/// the Meet radar so verification feels like part of the same world.
class _ScanStage extends StatelessWidget {
  const _ScanStage();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 230,
      height: 230,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF1A0A0B), Color(0xFF6B1114), Color(0xFFB81B20)],
        ),
      ),
      child: Stack(
        alignment: Alignment.center,
        children: [
          // Radar rings.
          const Positioned.fill(
            child: CustomPaint(painter: _StageRingsPainter()),
          ),
          // Face oval: brand ring + soft glow, like the centre avatar on Meet.
          Container(
            width: 108,
            height: 138,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.all(Radius.elliptical(54, 69)),
              border: Border.all(color: Colors.white, width: 3),
              boxShadow: [
                BoxShadow(
                  color: AppColors.brandRed.withValues(alpha: 0.55),
                  blurRadius: 26,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: const Center(
              child: Icon(Icons.face_6_rounded, color: Colors.white70, size: 56),
            ),
          ),
        ],
      ),
    );
  }
}

class _StageRingsPainter extends CustomPainter {
  const _StageRingsPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final maxR = size.shortestSide * 0.48;
    for (var i = 4; i >= 1; i--) {
      final paint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Colors.white.withValues(alpha: 0.10 + (4 - i) * 0.05);
      canvas.drawCircle(center, maxR * (i / 4), paint);
    }
  }

  @override
  bool shouldRepaint(covariant _StageRingsPainter oldDelegate) => false;
}

/// One line of pre-scan guidance — icon plus copy, in the app's own styling.
class _ScanHint extends StatelessWidget {
  const _ScanHint({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: AppColors.brandRed),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                fontSize: 14,
                color: AppColors.textSecondary,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
