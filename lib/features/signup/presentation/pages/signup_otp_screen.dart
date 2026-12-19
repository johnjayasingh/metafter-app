import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/auth/otp_auth_service.dart';
import '../../../../core/network/api_exceptions.dart';
import '../../../../core/routes/app_router.dart';
import '../../../../core/services/bootstrap_services.dart';
import '../../../../core/theme/app_colors.dart';
import '../../data/auth_messages.dart';
import '../../data/signup_draft.dart';
import '../widgets/metafter_primary_button.dart';
import '../widgets/signup_scaffold.dart';

class SignupOtpScreen extends StatefulWidget {
  const SignupOtpScreen({super.key, this.resendAfterSec = 60});

  /// Seconds until another code may be requested, as told by the server.
  final int resendAfterSec;

  @override
  State<SignupOtpScreen> createState() => _SignupOtpScreenState();
}

class _SignupOtpScreenState extends State<SignupOtpScreen> {
  static const int _length = 6;

  final TextEditingController _controller = TextEditingController();
  final FocusNode _focusNode = FocusNode();

  Timer? _cooldownTimer;
  late int _cooldown = widget.resendAfterSec;
  bool _resending = false;

  @override
  void initState() {
    super.initState();
    // Auto-focus so the keyboard opens as soon as the screen mounts.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _focusNode.requestFocus();
    });
    // A code was just sent by the previous screen — start the cooldown.
    _startCooldown(widget.resendAfterSec);
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  bool _verifying = false;

  void _startCooldown(int seconds) {
    _cooldownTimer?.cancel();
    setState(() => _cooldown = seconds);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return t.cancel();
      setState(() {
        if (_cooldown > 0) _cooldown--;
        if (_cooldown == 0) t.cancel();
      });
    });
  }

  Future<void> _onResend() async {
    if (_cooldown > 0 || _resending || _verifying) return;
    final email = SignupDraft.instance.email;
    setState(() => _resending = true);
    try {
      final wait = await OtpAuthService.instance.sendCode(email);
      if (!mounted) return;
      _controller.clear();
      _focusNode.requestFocus();
      _startCooldown(wait);
      _showError('New code sent to $email.');
    } on ApiException catch (e) {
      if (!mounted) return;
      if (e.code == 'otp_cooldown') _startCooldown(e.retryAfterSec ?? 60);
      _showError(authMessage(e));
    } finally {
      if (mounted) setState(() => _resending = false);
    }
  }

  /// Back to the email screen; the draft keeps the typed address so the user
  /// only edits what's wrong.
  void _onChangeEmail() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go(AppRouter.signupBasics);
    }
  }

  String get _code => _controller.text;

  bool get _complete => _code.length == _length;

  Future<void> _onContinue() async {
    if (!_complete || _verifying) return;
    setState(() => _verifying = true);
    try {
      final sub = await OtpAuthService.instance
          .verifyCode(SignupDraft.instance.email, _code);
      if (!mounted) return;
      switch (localAccountFor(sub)) {
        case LocalAccount.none:
          context.push(AppRouter.signupProfile);
        case LocalAccount.same:
          // Signing back in: everything is still on this phone.
          await SignupDraft.instance.save();
          unawaited(connectTransport());
          if (mounted) context.go(AppRouter.home);
        case LocalAccount.other:
          await _replaceOtherAccount();
      }
    } on ApiException catch (e) {
      if (!mounted) return;
      _controller.clear();
      _showError(authMessage(e));
    } finally {
      if (mounted) setState(() => _verifying = false);
    }
  }

  /// This phone still holds someone else's chats, which exist nowhere else.
  /// They must go before a different account moves in, but not silently.
  Future<void> _replaceOtherAccount() async {
    final replace = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('Another account is on this phone'),
        content: const Text(
          'Its messages and connections are stored only here. Continuing '
          'deletes them for good. To keep them, go back and sign in with the '
          'email used before.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Go back'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(foregroundColor: AppColors.brandRed),
            child: const Text('Delete and continue'),
          ),
        ],
      ),
    );
    if (replace != true) {
      await OtpAuthService.instance.signOut();
      if (mounted) _onChangeEmail();
      return;
    }
    final draft = SignupDraft.instance;
    final (name, email) = (draft.name, draft.email);
    await replaceLocalAccount();
    await draft.signOut();
    draft.update(() {
      draft.name = name;
      draft.email = email;
    });
    if (mounted) context.push(AppRouter.signupProfile);
  }

  void _showError(String message) {
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final draft = SignupDraft.instance;

    return SignupScaffold(
      title: 'Almost there...',
      subtitle: RichText(
        text: TextSpan(
          style: const TextStyle(
            fontSize: 15,
            color: AppColors.textSecondary,
            height: 1.4,
          ),
          children: [
            const TextSpan(text: 'We sent a verification code to\n'),
            TextSpan(
              text: '${draft.email}.',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: AppColors.textPrimary,
              ),
            ),
          ],
        ),
      ),
      bottomButton: MetafterPrimaryButton(
        label: _verifying ? 'Verifying…' : 'Continue',
        onPressed: (_complete && !_verifying) ? _onContinue : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _otpField(),
          const SizedBox(height: 22),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Text(
                "Didn't get the code?",
                style: TextStyle(fontSize: 14, color: AppColors.textSecondary),
              ),
              const SizedBox(width: 6),
              GestureDetector(
                onTap: _onResend,
                behavior: HitTestBehavior.opaque,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Text(
                    _resending
                        ? 'Sending…'
                        : (_cooldown > 0
                              ? 'Resend in ${_cooldown}s'
                              : 'Resend code'),
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: (_cooldown == 0 && !_resending)
                          ? AppColors.brandRed
                          : AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          GestureDetector(
            onTap: _onChangeEmail,
            behavior: HitTestBehavior.opaque,
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Text(
                'Change email',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: AppColors.brandRed,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _otpField() {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _focusNode.requestFocus(),
      child: Stack(
        children: [
          // Visible UI: a single grey pill split into 6 cells.
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
            decoration: BoxDecoration(
              color: const Color(0xFFEAEBEC),
              borderRadius: BorderRadius.circular(14),
            ),
            child: AnimatedBuilder(
              animation: Listenable.merge([_controller, _focusNode]),
              builder: (context, _) {
                return Row(
                  children: List.generate(_length, (i) {
                    final digits = _controller.text;
                    final char = i < digits.length ? digits[i] : '';
                    final isCurrent =
                        _focusNode.hasFocus &&
                        i == digits.length.clamp(0, _length - 1) &&
                        digits.length < _length;
                    return Expanded(
                      child: SizedBox(
                        height: 24,
                        child: Center(
                          child: char.isNotEmpty
                              ? Text(
                                  char,
                                  style: const TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w600,
                                    color: AppColors.textPrimary,
                                  ),
                                )
                              : (isCurrent
                                    ? const _BlinkingCursor()
                                    : const SizedBox.shrink()),
                        ),
                      ),
                    );
                  }),
                );
              },
            ),
          ),
          // Invisible TextField captures keyboard input.
          Positioned.fill(
            child: Opacity(
              opacity: 0,
              child: TextField(
                controller: _controller,
                focusNode: _focusNode,
                keyboardType: TextInputType.number,
                maxLength: _length,
                showCursor: false,
                inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                decoration: const InputDecoration(
                  counterText: '',
                  border: InputBorder.none,
                ),
                onChanged: (_) => setState(() {}),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Vertical brand-red bar that blinks at ~1Hz to mark the active OTP cell.
class _BlinkingCursor extends StatefulWidget {
  const _BlinkingCursor();

  @override
  State<_BlinkingCursor> createState() => _BlinkingCursorState();
}

class _BlinkingCursorState extends State<_BlinkingCursor>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
  )..repeat();

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _ctrl,
      builder: (context, _) {
        final visible = _ctrl.value < 0.5;
        return Container(
          width: 2,
          height: 22,
          color: visible ? AppColors.brandRed : Colors.transparent,
        );
      },
    );
  }
}
