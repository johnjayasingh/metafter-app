import '../config/environment_config.dart';

/// API endpoint paths.
///
/// Keep this file as the single source of truth for backend paths.
/// Group endpoints by feature with section comments as you add them.
///
/// NOTE: the backend keeps no personal profile data (DESIGN_SPEC §13) —
/// there are no `/profile*` endpoints. Identity verification is a transient
/// face check; only `{verified, badgeSig}` survives on the
/// directory row.
class ApiEndpoints {
  ApiEndpoints._();

  static String get baseUrl => EnvironmentConfig.baseUrl;

  // --- Server settings ------------------------------------------------------
  static const String config = '/config';

  // --- Sign-in (email code) --------------------------------------------------
  static const String otpStart = '/auth/otp/start';
  static const String otpVerify = '/auth/otp/verify';
  static const String refresh = '/auth/refresh';
  static const String logout = '/auth/logout';

  // --- Calls -----------------------------------------------------------------
  /// Short-lived STUN/TURN servers and credentials.
  static const String iceServers = '/calls/ice';

  // --- Identity verification ------------------------------------------------
  static const String verificationStart = '/verification/start';
  static const String verificationComplete = '/verification/complete';

  // --- Relay transport: key directory + E2E mailbox (ARCHITECTURE.md §4.3) ---
  static const String directory = '/directory';
  static String directoryEntry(String sub) => '$directory/$sub';
  static const String mailbox = '/mailbox';
  static String mailboxEnvelope(String envelopeId) => '$mailbox/$envelopeId';

  // --- Account ---------------------------------------------------------------
  /// DELETE — erase the cloud side of the account (directory row, queued
  /// envelopes, the sign-in itself).
  static const String account = '/account';
}
