// Runs the app's own networking code against a real server. Skipped unless
// told where one is; README.md has the command.
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:metafter/core/auth/otp_auth_service.dart';
import 'package:metafter/core/config/environment_config.dart';
import 'package:metafter/core/network/api_client.dart';
import 'package:metafter/core/network/api_exceptions.dart';
import 'package:metafter/core/network/verification_api.dart';
import 'package:metafter/core/transport/envelope.dart';
import 'package:metafter/core/transport/relay_api.dart';
import 'package:metafter/core/transport/relay_transport_client.dart';
import 'package:uuid/uuid.dart';

/// Web address of the mailpit that catches the server's mail.
const _mailpit = String.fromEnvironment('MAILPIT');

/// Optional folder with center.jpg, left.jpg, right.jpg and photo.jpg of one
/// person, to see a verification succeed.
const _faces = String.fromEnvironment('FACE_SAMPLES');

Future<String> _mailedCode(String email) async {
  final mail = Dio(BaseOptions(baseUrl: '$_mailpit/api/v1'));
  for (var i = 0; i < 50; i++) {
    final res = await mail.get<Map<String, dynamic>>('/search',
        queryParameters: {'query': 'to:"$email"'});
    final found = res.data!['messages'] as List;
    if (found.isNotEmpty) {
      final body = await mail.get<Map<String, dynamic>>(
          '/message/${(found.first as Map)['ID']}');
      return RegExp(r'\b\d{6}\b')
          .firstMatch(body.data!['Text'] as String)![0]!;
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  throw StateError('no mail for $email');
}

Envelope _envelopeTo(String sub) => Envelope(
      id: const Uuid().v4(),
      to: sub,
      kind: EnvelopeKind.message,
      ephPub: base64Encode(List.filled(32, 1)),
      nonce: base64Encode(List.filled(12, 2)),
      ciphertext: base64Encode(List.filled(48, 3)),
    );

Future<void> _until(bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  expect(done(), isTrue);
}

void main() {
  final auth = OtpAuthService.instance;
  final relay = RelayTransportClient();
  final received = <String>[];

  setUpAll(() {
    FlutterSecureStorage.setMockInitialValues({});
    EnvironmentConfig.installExtraCa();
    ApiClient().initialize();
    relay.inbound.listen((e) => received.add(e.id));
  });
  tearDownAll(relay.disconnect);

  test('the app works against a live stack', () async {
    final email = 'app-${DateTime.now().microsecondsSinceEpoch}@example.com';

    // Sign in, including a wrong code first.
    expect(await auth.sendCode(email), 60);
    final code = await _mailedCode(email);
    await expectLater(
      auth.verifyCode(email, code == '000000' ? '111111' : '000000'),
      throwsA(isA<ApiException>()
          .having((e) => e.code, 'code', 'otp_invalid')
          .having((e) => e.details['attemptsLeft'], 'attemptsLeft', 4)),
    );
    final sub = await auth.verifyCode(email, code);
    final first = await auth.accessToken();
    expect(await auth.accessToken(forceRefresh: true), isNot(first));

    // Directory.
    expect(
      await relay.publishDirectory(
        ed25519Pub: base64Encode(List.filled(32, 4)),
        x25519Pub: base64Encode(List.filled(32, 5)),
      ),
      isTrue,
    );
    expect((await relay.fetchDirectory(sub))?.sub, sub);

    // Live delivery, then catching up on what came in while offline.
    await relay.connect();
    expect(relay.isConnected, isTrue);
    final live = _envelopeTo(sub);
    expect(await relay.send(live), isTrue);
    await _until(() => received.contains(live.id));

    await relay.disconnect();
    final queued = _envelopeTo(sub);
    expect(await relay.send(queued), isTrue);
    expect(received, isNot(contains(queued.id)));
    await relay.connect();
    await _until(() => received.contains(queued.id));
    expect(received.toSet().length, received.length, reason: 'no duplicates');

    // Call servers, in the shape WebRTC takes.
    final ice = await RelayApi().fetchIceServers();
    expect(ice.expand((s) => s['urls'] as List),
        contains(startsWith('turn:')));
    expect(ice.last['credential'], isNotEmpty);

    // Face verification.
    final faces = VerificationApi();
    if (_faces.isNotEmpty) {
      final challenge = await faces.start();
      final result = await faces.complete(
        challengeId: challenge.id,
        frames: [
          for (final pose in challenge.poses)
            File('$_faces/${pose.name}.jpg').readAsBytesSync(),
        ],
        photo: File('$_faces/photo.jpg').readAsBytesSync(),
      );
      expect((result.verified, result.reason), (true, null));
      expect(result.badgeSig, isNotEmpty);
    }

    // The account and its sign-in end together.
    var ended = false;
    auth.onSessionEnded = () => ended = true;
    await RelayApi().deleteAccount();
    await expectLater(auth.accessToken(forceRefresh: true), completion(isNull));
    expect(ended, isTrue);
  },
      skip: _mailpit.isEmpty ? 'needs a running server' : false,
      timeout: const Timeout(Duration(minutes: 2)));
}
