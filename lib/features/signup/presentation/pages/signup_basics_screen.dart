import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/auth/otp_auth_service.dart';
import '../../../../core/network/api_exceptions.dart';
import '../../../../core/routes/app_router.dart';
import '../../data/auth_messages.dart';
import '../../data/signup_draft.dart';
import '../../data/signup_validators.dart';
import '../widgets/metafter_field.dart';
import '../widgets/metafter_primary_button.dart';
import '../widgets/signup_scaffold.dart';

/// First step for new and returning users alike: a name, and the email that
/// receives the sign-in code.
class SignupBasicsScreen extends StatefulWidget {
  const SignupBasicsScreen({super.key});

  @override
  State<SignupBasicsScreen> createState() => _SignupBasicsScreenState();
}

class _SignupBasicsScreenState extends State<SignupBasicsScreen> {
  final _draft = SignupDraft.instance;
  late final _name = TextEditingController(text: _draft.name);
  late final _email = TextEditingController(text: _draft.email);

  bool _submitting = false;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    super.dispose();
  }

  bool get _isValid =>
      SignupValidators.fullName(_name.text) == null &&
      SignupValidators.email(_email.text) == null;

  Future<void> _onNext() async {
    if (!_isValid || _submitting) return;
    final email = _email.text.trim();
    _draft.update(() {
      _draft.name = _name.text.trim();
      _draft.email = email;
    });

    setState(() => _submitting = true);
    var wait = 60;
    try {
      wait = await OtpAuthService.instance.sendCode(email);
    } on ApiException catch (e) {
      if (!mounted) return;
      // A code is already on its way (say, the user came back to fix a typo
      // and did not change the address): go on and enter it.
      if (e.code != 'otp_cooldown') {
        setState(() => _submitting = false);
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text(authMessage(e))));
        return;
      }
      wait = e.retryAfterSec ?? wait;
    }
    if (!mounted) return;
    setState(() => _submitting = false);
    context.push(AppRouter.signupOtp, extra: wait);
  }

  @override
  Widget build(BuildContext context) {
    return SignupScaffold(
      title: 'What should I call you?',
      bottomButton: MetafterPrimaryButton(
        label: _submitting ? 'Sending code…' : 'Next',
        onPressed: (_isValid && !_submitting) ? _onNext : null,
      ),
      child: Column(
        children: [
          MetafterField(
            label: 'Name',
            controller: _name,
            hint: 'Luna Ray',
            textCapitalization: TextCapitalization.words,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 22),
          MetafterField(
            label: 'Email ID',
            controller: _email,
            hint: 'lunaray@gmail.com',
            keyboardType: TextInputType.emailAddress,
            onChanged: (_) => setState(() {}),
          ),
        ],
      ),
    );
  }
}
