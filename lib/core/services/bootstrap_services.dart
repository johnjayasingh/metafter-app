import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

import '../../features/signup/data/signup_draft.dart';
import '../auth/otp_auth_service.dart';
import '../crypto/crypto_service.dart';
// NOTE: the three imports below are provided by the db / proximity /
// transport modules (built in parallel to their contracts). If a path or
// constructor differs at integration time, this file is the only place to
// reconcile.
import '../db/app_database.dart';
import '../db/block_repository_impl.dart';
import '../db/connection_repository_impl.dart';
import '../db/encounter_repository_impl.dart';
import '../db/message_repository_impl.dart';
import '../db/profile_repository_impl.dart';
import '../db/request_repository_impl.dart';
import '../db/seen_message_store.dart';
import '../db/settings_repository_impl.dart';
import '../proximity/ble_proximity_engine.dart';
import '../transport/relay_api.dart';
import '../proximity/proximity_engine.dart';
import '../proximity/simulated_proximity_engine.dart';
import '../proximity/switchable_proximity_engine.dart';
import '../storage/secure_storage_service.dart';
import 'push_service.dart';
import '../transport/relay_transport_client.dart';
import 'app_services.dart';
import 'connection_service_impl.dart';
import 'envelope_router.dart';
import 'inbound_handler.dart';
import 'message_service_impl.dart';
import 'session_service_impl.dart';
import 'purchase_service.dart';
import 'call_service.dart';

EnvelopeRouter? _router;
MessageServiceImpl? _messaging;

// References kept for wipeLocalData() (finding [10]): the open handle to wipe
// every table, and the concrete repositories whose in-memory notifiers/streams
// must be reset so the UI reflects an empty, signed-out state.
Database? _db;
EncounterRepositoryImpl? _encounters;
RequestRepositoryImpl? _requests;
ConnectionRepositoryImpl? _connections;
MessageRepositoryImpl? _messages;

/// Builds the whole service graph and installs it as [AppServices.I].
///
/// Called once from `bootstrap()` in main.dart, after EnvironmentConfig is
/// set. [simulated] is a LIVE flag (the user's "Demo Content" switch): while
/// it is on, proximity is served by [SimulatedProximityEngine]; while it is
/// off, by the real [BleProximityEngine]. Passing null pins the real engine.
///
/// The relay transport is connected lazily: immediately when a profile
/// already exists (returning user), otherwise not until the signup flow
/// calls [connectTransport] after account creation.
Future<void> initAppServices({ValueListenable<bool>? simulated}) async {
  // 1. Identity keys (generate on first run).
  await CryptoService.instance.init();

  // 2. Local database + repositories.
  final db = await AppDatabase.openAppDatabase();
  final settings = SettingsRepositoryImpl(db);
  final profile = ProfileRepositoryImpl(db, settings);
  final encounters = EncounterRepositoryImpl(db);
  final requests = RequestRepositoryImpl(db);
  final connections = ConnectionRepositoryImpl(db);
  // settings passed so new threads inherit "disappearing by default"
  // (finding [13]).
  final messages = MessageRepositoryImpl(db, settings);
  final seen = SqliteSeenMessageLedger(db);
  final blocks = BlockRepositoryImpl(db);
  await settings.load();
  await profile.load();
  await blocks.load();

  // Retained for wipeLocalData() (finding [10]).
  _db = db;
  _encounters = encounters;
  _requests = requests;
  _connections = connections;
  _messages = messages;

  // 3. Channels.
  final ProximityEngine engine = simulated == null
      ? BleProximityEngine()
      : SwitchableProximityEngine(
          real: BleProximityEngine(),
          simulated: SimulatedProximityEngine(),
          useSimulated: simulated,
        );
  final transport = RelayTransportClient();

  // 4. Services. MessageService first so the inbound handler can borrow its
  //    receipt plumbing.
  final messaging = MessageServiceImpl(
    engine: engine,
    transport: transport,
    profile: profile,
    connections: connections,
    messages: messages,
    settings: settings,
  );
  final inbound = InboundHandler(
    requests: requests,
    connections: connections,
    messages: messages,
    blocks: blocks,
    sendReceipt: messaging.sendReceipt,
    seen: seen,
  );
  final router = EnvelopeRouter(
    transport: transport,
    connections: connections,
    handler: inbound,
  );
  final session = SessionServiceImpl(
    engine: engine,
    profile: profile,
    encounters: encounters,
    settings: settings,
    blocks: blocks,
    inbound: inbound,
    router: router,
  );
  final connection = ConnectionServiceImpl(
    engine: engine,
    transport: transport,
    profile: profile,
    requests: requests,
    connections: connections,
    encounters: encounters,
    settings: settings,
    messages: messages,
  );

  final calls = CallService(
    transport: transport,
    connections: connections,
    profile: profile,
    settings: settings,
  );
  // Route verified call.signal envelopes into the call engine.
  router.onCallSignal = (from, plain) => unawaited(calls.handleSignal(from, plain));

  AppServices.install(
    AppServices(
      profile: profile,
      encounters: encounters,
      requests: requests,
      connections: connections,
      messages: messages,
      settings: settings,
      blocks: blocks,
      engine: engine,
      transport: transport,
      session: session,
      connection: connection,
      messaging: messaging,
      calls: calls,
    ),
  );

  _router = router..start();
  _messaging = messaging..start();

  // Store billing (Pro). Best-effort: with no store products configured yet
  // this simply leaves purchases unavailable.
  unawaited(PurchaseService.instance
      .init(settings)
      .catchError((Object e) => debugPrint('Purchase init failed: $e')));

  // 5. Housekeeping + transport.
  unawaited(
    encounters
        .sweepOlderThan(const Duration(days: 30))
        .catchError((Object e) => debugPrint('Encounter sweep failed: $e')),
  );
  // Bound the replay ledger to the freshness window (finding [0]).
  unawaited(
    seen
        .pruneBefore(DateTime.now().subtract(const Duration(days: 7)))
        .catchError((Object e) => debugPrint('Seen-ledger prune failed: $e')),
  );
  // A rotated FCM token strands the directory row on a dead address —
  // re-publish the bundle whenever Firebase issues a new one.
  PushService.instance.onTokenChanged = (_) {
    if (profile.profile.value != null) unawaited(connectTransport());
  };
  if (profile.profile.value != null) {
    // Signed-in user: bring the relay up in the background.
    unawaited(connectTransport());
    // Passive discoverability: unless incognito, the app advertises from the
    // moment it opens — others can find you even while you are not searching.
    unawaited(session.updatePresence().catchError(
        (Object e) => debugPrint('Presence bring-up failed: $e')));
  }
}

/// Connect the relay transport and (re)publish our key bundle to the
/// directory. Safe to call repeatedly; the signup flow calls this right
/// after the account exists.
Future<void> connectTransport() async {
  final services = AppServices.I;
  try {
    await services.transport.connect();
    await services.transport.publishDirectory(
      ed25519Pub: CryptoService.instance.ed25519PubB64,
      x25519Pub: CryptoService.instance.x25519PubB64,
      // Prompts once for accounts that never saw the signup prompt; null when
      // denied — the backend keeps any previously-registered token when the
      // field is absent.
      pushToken: await PushService.instance.registerIfUndecided(),
    );
  } catch (e) {
    debugPrint('connectTransport failed (will rely on reconnect/backoff): $e');
  }
  // The signup flow calls this the moment the profile exists — the natural
  // point to switch passive discoverability on for a brand-new account too.
  try {
    await services.session.updatePresence();
  } catch (e) {
    debugPrint('Presence bring-up failed: $e');
  }
}

/// Whose data this phone holds, compared with the account that just signed in.
enum LocalAccount { none, same, other }

LocalAccount localAccountFor(String sub) {
  final profile =
      AppServices.isReady ? AppServices.I.profile.profile.value : null;
  if (profile == null) return LocalAccount.none;
  return profile.sub == sub ? LocalAccount.same : LocalAccount.other;
}

/// Wipe all on-device state on sign-out, or when the user lets a different
/// account replace the one on this phone (finding [10]). Never call it for an
/// ended session: nothing here can be downloaded again.
///
/// Ends any active discoverable session (so the engine stops advertising a
/// card that is about to vanish), deletes every table, drops the crypto key
/// material, then resets the repositories' in-memory notifiers/streams so the
/// UI immediately reflects an empty, signed-out world. Safe to call before
/// services are installed (no-op).
Future<void> wipeLocalData() async {
  if (!AppServices.isReady) return;
  final services = AppServices.I;

  try {
    await services.session.end();
  } catch (e) {
    debugPrint('wipeLocalData: session.end failed: $e');
  }

  final db = _db;
  if (db != null) {
    await AppDatabase.clearAllData(db);
  }
  await CryptoService.instance.wipe();
  // Immediately mint fresh key material: everything downstream (buildCard,
  // connectTransport, the BLE engine) assumes CryptoService.isInitialized, and
  // a wipe that leaves it uninitialized broke every subsequent signup until
  // the process was killed — the next account silently had no keys.
  await CryptoService.instance.init();

  // Reset in-memory state so existing listeners re-emit an empty world.
  await services.settings
      .load(); // repopulates defaults from the now-empty table
  await services.profile.clear(); // nulls the profile notifier
  // Passive advertising must not outlive the account (profile is now null,
  // so this goes dark).
  try {
    await services.session.updatePresence();
  } catch (e) {
    debugPrint('wipeLocalData: presence teardown failed: $e');
  }
  _encounters?.refresh();
  _requests?.refresh();
  _connections?.refresh();
  _messages?.refresh();
}

/// Make room for a different account after the user agreed to lose the one on
/// this phone. The new account is already signed in.
Future<void> replaceLocalAccount() async {
  final photoPaths = <String>[?SignupDraft.instance.photoPath];
  // The old account's directory row still points at this phone.
  await PushService.instance.deleteToken();
  if (AppServices.isReady) await AppServices.I.transport.disconnect();
  await wipeLocalData();
  await _deleteProfilePhotos(photoPaths);
}

/// Full user-initiated sign-out.
///
/// MetAfter is local-first: the cloud holds auth and blindly relays sealed
/// envelopes, so everything the user can actually read lives on this device
/// and there is no server-side copy to restore from. Signing out is therefore
/// destructive and irreversible — callers MUST confirm with the user first
/// (see `_confirmLogout` in ProfileSettingsScreen).
///
/// Order matters: the cloud copy goes while the session can still authorize it,
/// then the session, then everything on this phone.
///
/// Every step is individually guarded: a failure partway through must not
/// leave the user stuck in a signed-in-looking app with half-deleted data, so
/// we push through to the end and let the caller route to signup regardless.
Future<void> signOutAndWipe() async {
  // Capture the on-disk photo paths before the draft is cleared.
  final photoPaths = <String>[
    ?SignupDraft.instance.photoPath,
    ?SignupDraft.instance.selfiePath,
  ];

  // Cloud erasure FIRST, while the session is still valid: the
  // "delete everything" dialog promises exactly this, and without the call
  // the directory row (public keys, push token), any queued envelopes, and
  // the sign-in itself all lived on after "Delete & Log Out".
  try {
    await RelayApi().deleteAccount();
  } catch (e) {
    // Best-effort: offline deletion still wipes the device; the cloud row
    // expires via the mailbox TTL and the next signup overwrites directory.
    debugPrint('signOutAndWipe: cloud account deletion failed: $e');
  }

  // A fresh token for the next account: this one's must stop working even if
  // the server could not be reached above.
  await PushService.instance.deleteToken();

  try {
    await OtpAuthService.instance.signOut();
  } catch (e) {
    debugPrint('signOutAndWipe: signOut failed: $e');
  }

  // Tear the relay down so the next account in this process cannot inherit
  // this user's MQTT inbox subscription (connect() is idempotent and would
  // otherwise keep the old socket).
  try {
    if (AppServices.isReady) await AppServices.I.transport.disconnect();
  } catch (e) {
    debugPrint('signOutAndWipe: transport disconnect failed: $e');
  }

  try {
    await wipeLocalData();
  } catch (e) {
    debugPrint('signOutAndWipe: wipeLocalData failed: $e');
  }

  try {
    await SignupDraft.instance.signOut();
  } catch (e) {
    debugPrint('signOutAndWipe: draft signOut failed: $e');
  }

  // Belt and braces: drops anything the individual wipes above missed. This
  // also removes the keys wipeLocalData just made, so make them again: an
  // account created before the next restart would otherwise publish keys that
  // are gone after it, and lose every message sent to it.
  try {
    await SecureStorageService().clearAll();
    await CryptoService.instance.wipe();
    await CryptoService.instance.init();
  } catch (e) {
    debugPrint('signOutAndWipe: secure storage clear failed: $e');
  }

  await _deleteProfilePhotos(photoPaths);
}

/// Remove profile imagery copied into the app documents directory.
///
/// The DB row and the draft key both go, but the JPEG itself would otherwise
/// survive a sign-out and be visible to the next account on a shared device.
/// Covers the known stable name as well as whatever the draft was pointing at.
Future<void> _deleteProfilePhotos(List<String> draftPaths) async {
  final targets = {...draftPaths};
  try {
    final dir = await getApplicationDocumentsDirectory();
    targets.add('${dir.path}/profile_photo.jpg');
  } catch (e) {
    debugPrint('signOutAndWipe: documents dir lookup failed: $e');
  }

  for (final path in targets) {
    if (path.isEmpty) continue;
    try {
      final file = File(path);
      if (file.existsSync()) await file.delete();
    } catch (e) {
      debugPrint('signOutAndWipe: could not delete $path: $e');
    }
  }
}

/// Tear down long-lived listeners/timers (tests, sign-out).
Future<void> disposeAppServices() async {
  await _router?.dispose();
  _router = null;
  _messaging?.dispose();
  _messaging = null;
  _db = null;
  _encounters = null;
  _requests = null;
  _connections = null;
  _messages = null;
}
