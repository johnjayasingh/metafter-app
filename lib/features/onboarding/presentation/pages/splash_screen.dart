import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/auth/otp_auth_service.dart';
import '../../../../core/routes/app_router.dart';
import '../../../../core/services/app_services.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/widgets/metafter_logo.dart';
import '../../../signup/data/signup_draft.dart';

class SplashScreen extends StatefulWidget {
  const SplashScreen({super.key});

  @override
  State<SplashScreen> createState() => _SplashScreenState();
}

class _SplashScreenState extends State<SplashScreen> {
  @override
  void initState() {
    super.initState();
    _decideNext();
  }

  /// Signed-in users with an account on this phone go straight home. If the
  /// data is here but the sign-in is not (it ended, or an update replaced how
  /// sign-in works), ask for the email again; the data stays. The check is
  /// local, so it gives the same answer offline.
  Future<void> _decideNext() async {
    final (signedIn, _) = await (
      OtpAuthService.instance.isSignedIn().catchError((Object _) => false),
      Future<void>.delayed(const Duration(milliseconds: 1800)),
    ).wait;
    if (!mounted) return;

    final hasAccount = SignupDraft.instance.isOnboarded ||
        (AppServices.isReady && AppServices.I.profile.profile.value != null);

    context.go(switch ((hasAccount, signedIn)) {
      (true, true) => AppRouter.home,
      (true, false) => AppRouter.signupBasics,
      (false, _) => AppRouter.onboarding,
    });
  }

  @override
  Widget build(BuildContext context) {
    // The dolphin + ripple mark sits at roughly half the screen width.
    final logoSize = MediaQuery.of(context).size.shortestSide * 0.46;
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: AppColors.brandBlack,
        body: _SplashBackground(
          child: Center(
            child: MetafterLogo(
              variant: MetafterLogoVariant.white,
              height: logoSize,
            ),
          ),
        ),
      ),
    );
  }
}

class _SplashBackground extends StatelessWidget {
  const _SplashBackground({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: const BoxDecoration(gradient: AppColors.brandSunset),
      child: SafeArea(child: child),
    );
  }
}
