import 'package:flutter_test/flutter_test.dart';
import 'package:metafter/core/domain/models.dart';
import 'package:metafter/core/services/envelope_router.dart';
import 'package:metafter/core/services/inbound_handler.dart';
import 'package:metafter/core/services/services.dart';
import 'package:metafter/core/services/session_service_impl.dart';

import 'fakes.dart';

/// Let listener-triggered async work (updatePresence) settle.
Future<void> pumpMicrotasks() =>
    Future<void>.delayed(const Duration(milliseconds: 1));

void main() {
  late FakeProximityEngine engine;
  late FakeProfileRepository profile;
  late FakeEncounterRepository encounters;
  late FakeSettingsRepository settings;
  late SessionServiceImpl session;

  setUp(() {
    engine = FakeProximityEngine();
    // A signed-in profile: passive presence requires one to exist.
    profile = FakeProfileRepository(me: const MyProfile(sub: 'me', name: 'Me'));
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

  test('the session serves a small photo on the card and a full one apart',
      () async {
    expect(await session.start(), isNull);

    // Small on the card so it arrives with the card (a full-size thumbnail is
    // dropped by the BLE layer and peers render initials); full-size served
    // separately for the background fetch that replaces it.
    expect(profile.buildCardCalls, [true, false]);
    expect(engine.lastConfig?.myCard.photoBase64, 'tiny-photo');
    expect(engine.lastConfig?.fullPhotoBase64, 'full-photo');
  });

  test('passive presence: discoverable while idle unless incognito', () async {
    // Profile exists (FakeProfileRepository default) + incognito off →
    // advertising with NO session running.
    await session.updatePresence();
    expect(session.advertising.value, isTrue);
    expect(engine.presence?.visible, isTrue);
    expect(engine.presence?.card?.photoBase64, 'tiny-photo',
        reason: 'presence card carries the small photo, like sessions');
    expect(engine.presence?.photo, 'full-photo');

    // Incognito is the one and only off switch.
    await settings.setIncognitoScan(true);
    await pumpMicrotasks();
    expect(session.advertising.value, isFalse);

    await settings.setIncognitoScan(false);
    await pumpMicrotasks();
    expect(session.advertising.value, isTrue);
  });

  test('ending a session falls back to passive presence', () async {
    await session.updatePresence();
    expect(await session.start(), isNull);
    await session.end();
    expect(session.state.value, isA<SessionIdle>());
    expect(session.advertising.value, isTrue,
        reason: 'the search ended; being discoverable did not');
  });

  test('presence goes dark when the profile is gone (sign-out)', () async {
    await session.updatePresence();
    expect(session.advertising.value, isTrue);
    await profile.clear();
    await session.updatePresence();
    expect(session.advertising.value, isFalse);
  });

  test('ending the session stops driving the engine', () async {
    await session.start();
    await session.end();
    await settings.setIncognitoScan(true);
    expect(session.state.value, isA<SessionIdle>());
  });
}
