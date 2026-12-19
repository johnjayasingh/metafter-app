import '../../../core/network/api_exceptions.dart';

/// Sign-in problems in words a user can act on.
String authMessage(ApiException e) {
  final wait = e.retryAfterSec;
  return switch (e.code) {
    'invalid_email' => 'Enter a valid email address.',
    'mail_failed' => 'We couldn’t send the code. Try again in a moment.',
    'otp_cooldown' => 'A code was just sent. You can ask for another in '
        '${wait ?? 60} seconds.',
    'otp_locked' => 'Too many wrong codes. Try again in '
        '${_minutes(wait ?? 900)}.',
    'otp_expired' => 'That code has expired. Ask for a new one.',
    'otp_invalid' => switch (e.details['attemptsLeft']) {
        1 => 'That code isn’t right. One try left.',
        final int n when n > 1 => 'That code isn’t right. $n tries left.',
        _ => 'That code isn’t right.',
      },
    _ => e.userFriendlyMessage,
  };
}

String _minutes(int seconds) {
  final m = (seconds / 60).ceil();
  return m == 1 ? '1 minute' : '$m minutes';
}
