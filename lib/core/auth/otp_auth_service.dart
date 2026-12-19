import 'dart:async';

import 'package:dio/dio.dart';

import '../config/environment_config.dart';
import '../network/api_client.dart' show apiExceptionFrom;
import '../network/api_endpoints.dart';
import '../network/api_exceptions.dart';
import '../storage/secure_storage_service.dart';

/// Email-code sign-in and the tokens that come out of it.
///
/// The refresh token lives in secure storage; the access token (15 minutes)
/// only in memory. Every failure is an [ApiException] whose `code` is the
/// server's reason.
///
/// Only the server answering "this sign-in is over" ends a session. A refresh
/// that fails for any other reason (offline, server restarting) leaves the
/// user signed in: nothing on this phone has a copy anywhere else.
class OtpAuthService {
  OtpAuthService({Dio? dio, DateTime Function()? now})
      : _dioOverride = dio,
        _now = now ?? DateTime.now;

  /// Replaced only by tests.
  static OtpAuthService instance = OtpAuthService();

  final Dio? _dioOverride;
  final DateTime Function() _now;
  final SecureStorageService _storage = SecureStorageService();

  // Built on first use: the flavor is chosen at start-up. Separate from
  // ApiClient, whose interceptor asks this class for a token.
  late final Dio _dio = _dioOverride ??
      Dio(BaseOptions(
        baseUrl: EnvironmentConfig.baseUrl,
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 30),
      ));

  String? _accessToken;
  DateTime? _renewAt;
  Future<String?>? _refreshing;

  /// Called when the server ends this session. Local data is still in place.
  void Function()? onSessionEnded;

  /// Mails a code. Returns the seconds to wait before asking for another.
  Future<int> sendCode(String email) async {
    final res = await _post(ApiEndpoints.otpStart, {'email': email});
    return (res['resendAfterSec'] as num?)?.toInt() ?? 60;
  }

  /// Signs in with the mailed code, creating the account on first use.
  /// Returns the account id.
  Future<String> verifyCode(String email, String code) async {
    final res =
        await _post(ApiEndpoints.otpVerify, {'email': email, 'code': code});
    await _store(res);
    return res['sub'] as String;
  }

  /// A valid access token, refreshed when it is about to run out. Null when
  /// signed out. Throws when a refresh is needed but could not be done.
  Future<String?> accessToken({bool forceRefresh = false}) {
    final renewAt = _renewAt;
    if (!forceRefresh &&
        _accessToken != null &&
        renewAt != null &&
        _now().isBefore(renewAt)) {
      return Future.value(_accessToken);
    }
    // One refresh at a time: each one replaces the refresh token.
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  /// The signed-in account's id, without touching the network. Survives the
  /// end of a session, so the next sign-in can be matched to the local data.
  Future<String?> currentSub() => _storage.getUserId();

  Future<bool> isSignedIn() async =>
      (await _storage.getRefreshToken())?.isNotEmpty ?? false;

  /// Ends the session here and, if reachable, on the server.
  Future<void> signOut() async {
    final refreshToken = await _storage.getRefreshToken();
    await _clear();
    if (refreshToken == null) return;
    try {
      await _post(ApiEndpoints.logout, {'refreshToken': refreshToken});
    } on ApiException {
      // Offline: the token is gone from this phone and expires on the server.
    }
  }

  Future<String?> _refresh() async {
    final refreshToken = await _storage.getRefreshToken();
    if (refreshToken == null || refreshToken.isEmpty) return null;
    try {
      final res =
          await _post(ApiEndpoints.refresh, {'refreshToken': refreshToken});
      // Signed out (or in as someone else) while the request was running.
      if (await _storage.getRefreshToken() != refreshToken) return _accessToken;
      await _store(res);
      return _accessToken;
    } on ApiException catch (e) {
      if (e.code != 'refresh_invalid') rethrow;
      if (await _storage.getRefreshToken() != refreshToken) return _accessToken;
      await _clear();
      onSessionEnded?.call();
      return null;
    }
  }

  Future<void> _store(Map<String, dynamic> session) async {
    await _storage.saveRefreshToken(session['refreshToken'] as String);
    await _storage.saveUserId(session['sub'] as String);
    final ttl = (session['expiresInSec'] as num).toInt();
    _accessToken = session['accessToken'] as String;
    _renewAt = _now().add(Duration(seconds: ttl - 60));
  }

  Future<void> _clear() async {
    _accessToken = null;
    _renewAt = null;
    await _storage.clearTokens();
  }

  Future<Map<String, dynamic>> _post(
      String path, Map<String, dynamic> data) async {
    try {
      final res = await _dio.post<Map<String, dynamic>>(path, data: data);
      return res.data ?? const {};
    } on DioException catch (e) {
      throw apiExceptionFrom(e);
    }
  }
}
