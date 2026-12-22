import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

/// Background push handler.
///
/// Runs in its own isolate with no service graph, so there is nothing useful
/// to do here: the push is content-free and the mailbox drain happens when the
/// app next resumes. Must be top-level and survive tree-shaking, hence the
/// entry-point pragma.
@pragma('vm:entry-point')
Future<void> _onBackgroundMessage(RemoteMessage message) async {
  debugPrint('Push (background): ${message.messageId}');
}

/// Firebase Cloud Messaging wake-up channel.
///
/// The relay fires a *content-free* push whenever an envelope lands in the
/// mailbox (backend `mailbox` handler): the server never sees plaintext and
/// the push must not leak metadata either, so the payload carries no sender,
/// no preview — only a nudge to open the app and drain.
///
/// The FCM token rides the directory publish alongside the public key bundle
/// (see [connectTransport]). It is the only device-identifying value the
/// cloud holds, and `DELETE /v1/account` erases it with the rest of the row.
///
/// Every failure here is swallowed. Push is a convenience: live MQTT delivers
/// to a foregrounded app and the mailbox drain covers everything else, so a
/// broken push channel must never block startup or signup.
class PushService {
  PushService._();

  static final PushService instance = PushService._();

  bool _initialized = false;
  String? _token;

  /// Fired when FCM rotates the token. The listener re-publishes the directory
  /// row — a stale token strands the account on a dead address.
  void Function(String token)? onTokenChanged;

  /// Token from the last successful fetch; null until permission is granted.
  String? get token => _token;

  /// Boot Firebase and install the message handlers. Idempotent.
  Future<void> init() async {
    if (_initialized) return;
    try {
      await Firebase.initializeApp();
      FirebaseMessaging.onBackgroundMessage(_onBackgroundMessage);
      FirebaseMessaging.onMessage.listen(
        (m) => debugPrint('Push (foreground): ${m.messageId}'),
      );
      FirebaseMessaging.instance.onTokenRefresh.listen((t) {
        _token = t;
        onTokenChanged?.call(t);
      });
      _initialized = true;
    } catch (e) {
      debugPrint('PushService.init failed (push disabled this run): $e');
    }
  }

  /// Prompt for notification permission, then fetch the token.
  ///
  /// Called from the signup flow once the account exists. Prompting at cold
  /// start — before the user knows what MetAfter is — gets denied, and an iOS
  /// denial is permanent short of a trip to Settings.
  Future<String?> requestPermissionAndToken() async {
    if (!_initialized) return null;
    try {
      final settings = await FirebaseMessaging.instance.requestPermission();
      if (!_granted(settings.authorizationStatus)) {
        debugPrint('Push permission denied — directory row stays token-less');
        return null;
      }
      return _token = await FirebaseMessaging.instance.getToken();
    } catch (e) {
      debugPrint('Push permission/token fetch failed: $e');
      return null;
    }
  }

  /// Token for an already-authorized install (returning user).
  ///
  /// Never prompts — [getNotificationSettings] is read-only, so a startup
  /// republish cannot surprise the user with a permission dialog.
  Future<String?> currentToken() async {
    if (!_initialized) return _token;
    try {
      final settings =
          await FirebaseMessaging.instance.getNotificationSettings();
      if (!_granted(settings.authorizationStatus)) return null;
      return _token = await FirebaseMessaging.instance.getToken();
    } catch (e) {
      debugPrint('Push token fetch failed: $e');
      return null;
    }
  }

  /// Token for a signed-in account, prompting once if the question was never
  /// asked.
  ///
  /// Accounts that pre-date push never saw the signup prompt, so a pure
  /// read-only [currentToken] would leave them unreachable forever. Only an
  /// undecided status triggers the dialog — a denial stays a denial, and an
  /// authorised install never sees it again.
  Future<String?> registerIfUndecided() async {
    if (!_initialized) return _token;
    try {
      final settings =
          await FirebaseMessaging.instance.getNotificationSettings();
      if (settings.authorizationStatus == AuthorizationStatus.notDetermined) {
        return await requestPermissionAndToken();
      }
      if (!_granted(settings.authorizationStatus)) return null;
      return _token = await FirebaseMessaging.instance.getToken();
    } catch (e) {
      debugPrint('Push registration failed: $e');
      return null;
    }
  }

  /// Drop this install's address, so pushes for the old account stop.
  Future<void> deleteToken() async {
    _token = null;
    if (!_initialized) return;
    try {
      await FirebaseMessaging.instance.deleteToken();
    } catch (e) {
      debugPrint('Push token delete failed: $e');
    }
  }

  /// Provisional counts as granted: iOS quiet notifications still deliver.
  static bool _granted(AuthorizationStatus status) =>
      status == AuthorizationStatus.authorized ||
      status == AuthorizationStatus.provisional;
}
