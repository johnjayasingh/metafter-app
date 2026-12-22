import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metafter/core/auth/otp_auth_service.dart';
import 'package:metafter/core/network/api_exceptions.dart';
import 'package:metafter/features/signup/data/auth_messages.dart';

/// Answers requests from [respond]; records what was asked.
class _Server implements HttpClientAdapter {
  late FutureOr<ResponseBody> Function(String path, Map<String, dynamic> body)
      respond;
  final requests = <String>[];

  @override
  Future<ResponseBody> fetch(RequestOptions options,
      Stream<Uint8List>? requestStream, Future<void>? cancelFuture) async {
    requests.add(options.path);
    return respond(
        options.path, (options.data as Map).cast<String, dynamic>());
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody _json(int status, Object body) => ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );

ResponseBody _error(int status, String code, [Map<String, Object>? details]) =>
    _json(status, {
      'error': {'code': code, 'message': code, 'details': ?details},
    });

ResponseBody _session(int n) => _json(200, {
      'sub': 'me',
      'accessToken': 'access-$n',
      'expiresInSec': 900,
      'refreshToken': 'refresh-$n',
      'isNewUser': false,
    });

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _Server server;
  late OtpAuthService auth;
  late DateTime now;
  late int ended;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    server = _Server();
    now = DateTime(2026, 12, 16, 12);
    ended = 0;
    auth = OtpAuthService(
      dio: Dio(BaseOptions(baseUrl: 'https://server.test/v1'))
        ..httpClientAdapter = server,
      now: () => now,
    )..onSessionEnded = () => ended++;
  });

  Future<void> signIn() async {
    server.respond = (_, _) => _session(1);
    await auth.verifyCode('a@b.co', '123456');
    server.requests.clear();
  }

  test('signs in, then reuses the access token until it is about to expire',
      () async {
    expect(await auth.accessToken(), isNull);
    expect(await auth.isSignedIn(), isFalse);

    await signIn();
    expect(await auth.isSignedIn(), isTrue);
    expect(await auth.currentSub(), 'me');
    expect(await auth.accessToken(), 'access-1');
    now = now.add(const Duration(minutes: 13));
    expect(await auth.accessToken(), 'access-1');
    expect(server.requests, isEmpty);

    now = now.add(const Duration(minutes: 1, seconds: 1));
    server.respond = (_, body) {
      expect(body['refreshToken'], 'refresh-1');
      return _session(2);
    };
    expect(await auth.accessToken(), 'access-2');
  });

  test('parallel callers share one refresh', () async {
    await signIn();
    now = now.add(const Duration(hours: 1));
    server.respond = (_, _) async {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      return _session(2);
    };
    expect(
      await Future.wait([for (var i = 0; i < 5; i++) auth.accessToken()]),
      everyElement('access-2'),
    );
    expect(server.requests, ['/auth/refresh']);
  });

  for (final (name, respond) in <(String, ResponseBody Function())>[
    ('offline', () => throw const _Offline()),
    ('a server error', () => _error(500, 'internal')),
    ('a proxy error page', () => ResponseBody.fromString('Bad gateway', 502)),
    ('a 401 from something else', () => ResponseBody.fromString('no', 401)),
  ]) {
    test('$name during a refresh does not sign the user out', () async {
      await signIn();
      now = now.add(const Duration(hours: 1));
      server.respond = (_, _) => respond();
      await expectLater(auth.accessToken(), throwsA(isA<ApiException>()));
      expect(ended, 0);
      expect(await auth.isSignedIn(), isTrue);

      server.respond = (_, _) => _session(2);
      expect(await auth.accessToken(), 'access-2');
    });
  }

  test('the server ending the session signs out but remembers whose data this is',
      () async {
    await signIn();
    now = now.add(const Duration(hours: 1));
    server.respond = (_, _) => _error(401, 'refresh_invalid');
    expect(await auth.accessToken(), isNull);
    expect(ended, 1);
    expect(await auth.isSignedIn(), isFalse);
    expect(await auth.currentSub(), 'me');
    // Later calls neither ask again nor report it twice.
    server.requests.clear();
    expect(await auth.accessToken(), isNull);
    expect(server.requests, isEmpty);
    expect(ended, 1);
  });

  test('signing out during a refresh stays signed out', () async {
    await signIn();
    now = now.add(const Duration(hours: 1));
    final reply = Completer<ResponseBody>();
    server.respond = (path, _) =>
        path == '/auth/refresh' ? reply.future : _json(200, {'ok': true});
    final pending = auth.accessToken();
    await pumpEventQueue();
    await auth.signOut();
    reply.complete(_session(2));
    expect(await pending, isNull);
    expect(await auth.isSignedIn(), isFalse);
  });

  test('carries the server reason and wait time', () async {
    server.respond =
        (_, _) => _error(429, 'otp_locked', {'retryAfterSec': 840});
    final e = await auth
        .sendCode('a@b.co')
        .then<ApiException?>((_) => null, onError: (Object e) => e as ApiException);
    expect(e!.code, 'otp_locked');
    expect(authMessage(e), 'Too many wrong codes. Try again in 14 minutes.');

    server.respond = (_, _) => _error(401, 'otp_invalid', {'attemptsLeft': 1});
    final wrong = await auth
        .verifyCode('a@b.co', '000000')
        .then<ApiException?>((_) => null, onError: (Object e) => e as ApiException);
    expect(authMessage(wrong!), 'That code isn’t right. One try left.');
    expect(ended, 0);
  });
}

class _Offline implements Exception {
  const _Offline();
}
