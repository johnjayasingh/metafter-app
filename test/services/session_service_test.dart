import 'package:flutter_test/flutter_test.dart';
import 'package:metafter/core/services/envelope_router.dart';
import 'package:metafter/core/services/inbound_handler.dart';
import 'package:metafter/core/services/services.dart';
import 'package:metafter/core/services/session_service_impl.dart';

import 'fakes.dart';

void main() {
  late FakeProximityEngine engine;
  late FakeProfileRepository profile;
  late FakeEncounterRepository encounters;
  late FakeSettingsRepository settings;
  late SessionServiceImpl session;

  setUp(() {
    engine = FakeProximityEngine();
    profile = FakeProfileRepository();
    encounters = FakeEncounterRepository();
    settings = FakeSettingsRepository();
    final requests = FakeRequestRepository();
    final connections = FakeConnectionRepository();
    final messages = FakeMessageRepository();
    final handler = InboundHandler(
      requests: requests,
      connections: connections,
      messages: messages,
    );
    session = SessionServiceImpl(
      engine: engine,
      profile: profile,
      encounters: encounters,
      settings: settings,
      inbound: handler,
      router: EnvelopeRouter(
        transport: FakeTransportClient(),
        connections: connections,
        handler: handler,
        opener: (_) async => <String, dynamic>{},
        verifier: (_, _) async => false,
      ),
    );
  });

  tearDown(() => session.dispose());

  test('flipping incognito mid-session hides you without ending it', () async {
    expect(await session.start(), isNull);
    expect(session.state.value, isA<SessionActive>());
    expect(session.advertising.value, isTrue);

    // The switch used to be locked while discoverable, so this did nothing.
    await settings.setIncognitoScan(true);
    expect(session.advertising.value, isFalse);
    expect((session.state.value as SessionActive).incognito, isTrue);
    expect(session.state.value, isA<SessionActive>(),
        reason: 'going hidden must not end the session');

    await settings.setIncognitoScan(false);
    expect(session.advertising.value, isTrue);
    expect((session.state.value as SessionActive).incognito, isFalse);
  });

  test('the BLE card is built with the small photo', () async {
    expect(await session.start(), isNull);
    expect(profile.tinyPhotoRequested, isTrue,
        reason: 'a full-size thumbnail is dropped by the BLE layer, so peers '
            'would render initials instead of a face');
  });

  test('ending the session stops driving the engine', () async {
    await session.start();
    await session.end();
    await settings.setIncognitoScan(true);
    expect(session.state.value, isA<SessionIdle>());
  });
}
