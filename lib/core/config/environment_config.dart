import 'dart:convert';
import 'dart:io';

enum Environment { local, dev, uat, production }

/// Where this build finds its server.
///
/// One host serves everything (REST, live messages, TURN discovery); the app
/// learns the rest from `GET /v1/config`. Set the host for a flavor in
/// [_hosts], or override it for one build:
///
///     flutter run --dart-define=API_HOST=metafter.example.com
///     flutter run --dart-define=API_HOST=192.168.1.20:8443
class EnvironmentConfig {
  static const String _hostOverride = String.fromEnvironment('API_HOST');

  /// Base64 of an extra root certificate (PEM) to trust, for intranet servers
  /// without a public certificate. Dart does not read certificates that users
  /// install on Android, so the app has to carry it:
  ///
  ///     --dart-define=EXTRA_CA_B64=$(base64 < root.crt | tr -d '\n')
  static const String _extraCa = String.fromEnvironment('EXTRA_CA_B64');

  /// Server host (and port, if not 443) per flavor.
  // TODO: fill in once each server has a name.
  static const Map<Environment, String> _hosts = {
    Environment.local: '',
    Environment.dev: '',
    Environment.uat: '',
    Environment.production: '',
  };

  static Environment _environment = Environment.production;
  static Environment get environment => _environment;
  static void setEnvironment(Environment env) => _environment = env;

  static String get apiHost =>
      _hostOverride.isNotEmpty ? _hostOverride : _hosts[_environment]!;

  /// `.invalid` never resolves, so a build without a host fails like an
  /// unreachable server instead of crashing.
  static String get baseUrl =>
      'https://${apiHost.isEmpty ? 'no-api-host.invalid' : apiHost}/v1';

  /// Trust the bundled certificate, if any. Call before the first connection.
  static void installExtraCa() {
    if (_extraCa.isEmpty) return;
    SecurityContext.defaultContext
        .setTrustedCertificatesBytes(base64Decode(_extraCa));
  }

  static bool get isProduction => _environment == Environment.production;
  static bool get isDev => _environment == Environment.dev;
  static bool get isUat => _environment == Environment.uat;
  static bool get isLocal => _environment == Environment.local;

  /// Pre-fills forms with test data; local flavor only.
  static bool _debugPrefillOverride = true;
  static bool get useDebugPrefill => isLocal && _debugPrefillOverride;
  static void setDebugPrefill(bool enabled) {
    if (isLocal) _debugPrefillOverride = enabled;
  }
}
