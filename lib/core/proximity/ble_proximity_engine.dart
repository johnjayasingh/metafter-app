import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:bluetooth_low_energy/bluetooth_low_energy.dart' as ble;
import 'package:flutter/foundation.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart' as fbp;
import 'package:permission_handler/permission_handler.dart';

import '../domain/models.dart';
import 'direction_estimator.dart';
import 'distance_estimator.dart';
import 'proximity_engine.dart';

/// Real-BLE [ProximityEngine] (ARCHITECTURE.md §2).
///
/// Dual role:
///  * **Peripheral** (`bluetooth_low_energy`): advertises *only* the MetAfter
///    service UUID — no service data, manufacturer data or local name — and
///    runs the GATT server (ProfileCard read + the three write
///    characteristics). Service-UUID-only is the single advertisement shape
///    that succeeds on both CoreBluetooth (iOS) and Android's 31-byte legacy
///    packet, so every MetAfter device looks identical over the air (strictly
///    more private than a rotating-EID payload). Skipped in incognito mode and
///    degraded to scan-only when the platform lacks peripheral support
///    (e.g. iOS simulator).
///  * **Central** (`flutter_blue_plus`): scans filtered by the service UUID,
///    estimates distance from the scan RSSI using a *fixed* assumed 1 m TX
///    power ([txPowerAt1m]) — TX power is no longer advertised — and reads
///    peer profile cards over GATT on first sighting (≤2 concurrent connects),
///    then delivers requests/responses/frames as chunked GATT writes.
///
/// Identity and mood are *not* carried in the advertisement: a peer is
/// anonymous until its ProfileCard is read over GATT. Mood-over-BLE is not
/// implemented this phase — [NearbyPeer.mood] stays [MoodRing.networking].
/// [CryptoService.currentEid] is left in place but is now unused by the BLE
/// layer.
///
/// Every platform call is guarded — BLE stacks fail in creative ways and the
/// engine must never take the app down with it.
class BleProximityEngine implements ProximityEngine {
  BleProximityEngine();

  // -- UUIDs (ARCHITECTURE.md §2.2/§2.3) ----------------------------------

  /// "META…" service UUID — the only thing carried in the advertisement.
  static const serviceUuid = '4D455441-0001-4653-5445-524D45544146';

  /// ProfileCard — read (length-prefixed, chunked); also accepts a 1-byte
  /// chunk-index write (see [_chunkSize] protocol below).
  static const profileCardUuid = '4D455441-0002-4653-5445-524D45544146';

  /// ConnectRequest — write, JSON [ConnectRequestPayload].
  static const connectRequestUuid = '4D455441-0003-4653-5445-524D45544146';

  /// ConnectResponse — write, JSON [ConnectResponsePayload].
  static const connectResponseUuid = '4D455441-0004-4653-5445-524D45544146';

  /// Frame — write, JSON `{senderSub, frame: base64}`.
  static const frameUuid = '4D455441-0005-4653-5445-524D45544146';

  /// ProfilePhoto — read (length-prefixed, chunked), same 1-byte chunk-index
  /// protocol as [profileCardUuid]. Carries the full-size photo thumbnail,
  /// which is far too big to hold up the card read: peers fetch it in the
  /// background *after* the card has already put a small face on the radar.
  static const profilePhotoUuid = '4D455441-0006-4653-5445-524D45544146';

  /// Assumed calibrated RSSI at 1 m used to turn scan RSSI into meters. Because
  /// TX power is no longer advertised (service-UUID-only), this is a fixed
  /// reference rather than a per-device value: real TX power varies by ±6 dB,
  /// so absolute distance is coarser, but the estimate is still smoothed by the
  /// per-peer EMA and only used to gate the distance budget.
  static const int txPowerAt1m = -59;

  /// Chunk size of the length-prefixed chunked read/serve protocol: the central
  /// writes a single byte `i` to the ProfileCard characteristic and the next
  /// read is served from offset `i * _chunkSize` of the length-prefixed value.
  static const int _chunkSize = 180;

  /// Absolute ceiling for a single GATT write chunk (BLE spec attribute max).
  static const int _maxWriteChunk = 512;

  static const _peerTtl = Duration(seconds: 10);
  static const int _maxConcurrentCardReads = 2;

  /// A peer whose ProfileCard never arrives stays an anonymous dashed bubble
  /// that cannot be tapped to connect, so a GATT read that loses the race with
  /// the peer's own connect attempt used to strand it for the whole session:
  /// there were only ever two tries. Keep retrying, spaced out, while it is in
  /// range.
  static const int _maxCardReadAttempts = 8;
  static const _cardReadRetryGap = Duration(seconds: 4);

  /// Ceiling on the background photo fetch. Every 180-byte window costs a
  /// write + read round trip, so 64 KB of base64 is already ~360 of them —
  /// beyond that the radio time stops being worth the sharper face.
  static const int _maxFullPhotoB64Bytes = 64 * 1024;

  /// One background photo fetch at a time, and only two tries per peer: it is
  /// a nicety, and it must never crowd out card reads, connect writes or chat
  /// frames on the same radio.
  static const int _maxPhotoReadAttempts = 2;

  // -- state ---------------------------------------------------------------

  final _nearbyCtrl = StreamController<List<NearbyPeer>>.broadcast();
  final _eventCtrl = StreamController<PeerEvent>.broadcast();

  SessionConfig? _config;
  bool _running = false;
  bool _disposed = false;
  int _generation = 0;

  ble.PeripheralManager? _peripheral;

  /// Peripheral-role state, observable so the UI can say "others can't see
  /// you" instead of counting down over a radio that is only listening.
  final ValueNotifier<bool> _advertising = ValueNotifier<bool>(false);

  bool get _peripheralAvailable => _advertising.value;
  set _peripheralAvailable(bool value) => _advertising.value = value;

  /// The GATT request listeners are attached once per [PeripheralManager];
  /// [_startPeripheral] is retried, and re-subscribing on every attempt would
  /// respond to each read/write request as many times as it has run.
  bool _gattListenersAttached = false;

  /// True while a [_startPeripheral] attempt is running (retries are periodic
  /// and an attempt can outlive one tick).
  bool _peripheralStartInFlight = false;

  /// Retry counter within this session, used to decide when to rebuild the
  /// [ble.PeripheralManager] rather than retry against a wedged one.
  int _peripheralAttempts = 0;

  // -- passive presence ------------------------------------------------------
  // Discoverability is no longer tied to a running session: unless incognito,
  // the app advertises (and serves its card over GATT) the whole time it is
  // alive, so others can find you even while you are not searching yourself.
  // A session only adds the central leg (scanning + radar).

  ProfileCard? _presenceCard;
  String? _presencePhoto;
  bool _presenceVisible = false;

  /// Permanent reconcile loop: enforces the desired peripheral state and
  /// sweeps stale write buffers. Runs from the first presence/session call
  /// until dispose — deliberately NOT generation-gated.
  Timer? _presenceTimer;

  /// GATT request listeners live for the lifetime of the PeripheralManager,
  /// not the session — presence-only mode must keep serving reads/writes.
  final List<StreamSubscription<Object?>> _gattSubs = [];

  /// Whether the peripheral role should currently be up.
  bool get _shouldAdvertise {
    if (_disposed) return false;
    if (_running) return !(_config?.incognito ?? true);
    return _presenceVisible && _presenceCard != null;
  }

  ble.GATTService? _gattService;

  /// Peers keyed by the scan result's device remote id.
  final Map<String, _BlePeer> _peers = {};

  /// sub → device remote id of the device that presented that card (routing
  /// for send*).
  final Map<String, String> _subToEid = {};

  /// Cards cached per device remote id within the engine lifetime.
  final Map<String, ProfileCard> _cardByEid = {};

  int _cardReadsInFlight = 0;
  final List<String> _cardReadQueue = [];

  /// Background full-photo fetches: at most one at a time, and only while the
  /// card queue is empty (see [_pumpPhotoReads]).
  bool _photoReadInFlight = false;
  final List<String> _photoReadQueue = [];

  /// Reassembly buffers for inbound GATT writes, keyed by
  /// `centralUuid:charUuid`.
  final Map<String, _WriteBuffer> _writeBuffers = {};

  /// Chunked-read protocol: chunk index per central for ProfileCard reads.
  final Map<String, int> _readChunkIndex = {};

  final Set<Timer> _timers = {};
  final List<StreamSubscription<Object?>> _subs = [];

  // -------------------------------------------------------------------------
  // ProximityEngine
  // -------------------------------------------------------------------------

  @override
  Stream<List<NearbyPeer>> get nearbyPeers => _nearbyCtrl.stream;

  @override
  Stream<PeerEvent> get events => _eventCtrl.stream;

  @override
  bool get isRunning => _running;

  @override
  ValueListenable<bool> get advertising => _advertising;

  @override
  Future<void> startSession(SessionConfig config) async {
    if (_disposed) return;
    if (_running) await stopSession();

    _config = config;
    _running = true;
    final gen = ++_generation;
    // Fresh generation: clear the concurrency budget so any card read still
    // draining from a previous session (whose whenComplete decrement is now
    // generation-gated) can't corrupt this session's counter.
    _cardReadsInFlight = 0;

    final ready = await _ensureBluetoothReady();
    if (!ready) {
      _running = false;
      // Throw rather than return quietly: SessionService catches this and maps
      // it to a visible message. Returning normally let it move to
      // SessionActive and start the countdown with the radio never started —
      // the UI said "You are discoverable" while nothing was advertising or
      // scanning, which is what made this so hard to spot.
      throw StateError('Bluetooth permission or adapter unavailable');
    }
    // Session was cancelled (or superseded) while we awaited — that is a
    // normal race, not an error, so unwind silently.
    if (!_running || gen != _generation) {
      _running = false;
      return;
    }

    if (!config.incognito) {
      // Passive presence may already have the radio up. The GATT service is
      // identical either way (the served card switches to the session card
      // through _config alone), and tearing the advertiser down just to
      // rebuild it wedges some vendor stacks — so reuse it.
      if (_peripheralAvailable) {
        _ensurePresenceTimer();
        await _startScanning(gen);
        _periodic(const Duration(seconds: 1), gen, _sweepExpired);
        _periodic(
            const Duration(seconds: 15), gen, () => _retryPeripheral(gen));
        return;
      }
      // Bounded on purpose. _startPeripheral's own awaits are individually
      // capped, but the vendor BLE stack can wedge *inside* a single call —
      // observed on Android 16, where the GATT server registers and then
      // addService/startAdvertising never returns. Unbounded, that leaves
      // startSession() hung forever: the UI sits on "Starting…" and, worse,
      // _startScanning() below is never reached, so the radio stays deaf even
      // though this class already supports scan-only degradation. Cap it and
      // fall through — advertising is best-effort, scanning is not.
      await _startPeripheral(gen).timeout(
        const Duration(seconds: 12),
        onTimeout: () {
          debugPrint('BLE: peripheral start timed out — continuing scan-only');
          _peripheralAvailable = false;
        },
      );
      if (!_running || gen != _generation) return;

      // The very first bring-up in a process routinely wedges while the
      // manager is still settling (both test devices reproduced it); a later
      // attempt succeeds. Without a retry the device silently spends the whole
      // session scan-only — it can see peers but no peer can see it, which
      // presents to users as one-way discovery.
      if (!_peripheralAvailable) {
        unawaited(Future<void>.delayed(
            const Duration(seconds: 3), () => _retryPeripheral(gen)));
      }
      // Keeps re-attempting for as long as the session runs — a 4-hour session
      // is far too long to give up on being discoverable after two tries.
      // (This tracks our own attempts only: a stack that stops advertising
      // without telling us still reads as up.) _retryPeripheral no-ops while
      // advertising is up or an attempt is already in flight.
      _periodic(const Duration(seconds: 15), gen, () => _retryPeripheral(gen));
    }
    await _startScanning(gen);

    // Expire peers not seen for a while.
    _periodic(const Duration(seconds: 1), gen, _sweepExpired);
  }

  @override
  Future<void> stopSession() async {
    _generation++;
    _running = false;

    for (final t in _timers) {
      t.cancel();
    }
    _timers.clear();
    for (final s in _subs) {
      await s.cancel();
    }
    _subs.clear();
    _peripheralAttempts = 0;

    try {
      await fbp.FlutterBluePlus.stopScan();
    } catch (_) {}
    // Ending a session no longer tears the peripheral down when passive
    // presence wants it up — being discoverable outlives the search. The
    // served card falls back from the session card to the presence card
    // automatically (see _servedCardBytes).
    if (!_shouldAdvertise) {
      final peripheral = _peripheral;
      if (peripheral != null) {
        try {
          await peripheral.stopAdvertising();
        } catch (_) {}
        try {
          await peripheral.removeAllServices();
        } catch (_) {}
      }
      _gattService = null;
      _peripheralAvailable = false;
    }

    _peers.clear();
    _writeBuffers.clear();
    _readChunkIndex.clear();
    _cardReadQueue.clear();
    _photoReadQueue.clear();
    _photoReadInFlight = false;
    // NOTE: do not reset _cardReadsInFlight here — reads still in flight will
    // run their (generation-gated) whenComplete after this returns. The
    // counter is instead reset at the start of the next session.
    if (!_nearbyCtrl.isClosed) _nearbyCtrl.add(const []);
  }

  @override
  Future<void> updatePresence({
    ProfileCard? card,
    String? fullPhotoBase64,
    required bool visible,
  }) async {
    _presenceCard = card;
    _presencePhoto = fullPhotoBase64;
    _presenceVisible = visible && card != null;
    _ensurePresenceTimer();
    await _reconcilePeripheral();
  }

  /// Brings the peripheral in line with [_shouldAdvertise]. Safe to call from
  /// anywhere; heavy work is delegated to the guarded start/stop paths.
  Future<void> _reconcilePeripheral() async {
    if (_shouldAdvertise) {
      if (!_peripheralAvailable && !_peripheralStartInFlight) {
        // Presence-only bring-up needs Bluetooth readiness too; sessions have
        // already run _ensureBluetoothReady by this point and repeat calls
        // are cheap (permissions already granted).
        if (!_running) {
          final ready = await _ensureBluetoothReady();
          if (!ready || !_shouldAdvertise) return;
        }
        _retryPeripheral(_generation);
      }
    } else if (_peripheralAvailable) {
      final peripheral = _peripheral;
      if (peripheral != null) {
        try {
          await peripheral.stopAdvertising();
        } catch (_) {}
        try {
          await peripheral.removeAllServices();
        } catch (_) {}
      }
      _gattService = null;
      _peripheralAvailable = false;
      debugPrint('BLE: advertising stopped (hidden)');
    }
  }

  void _ensurePresenceTimer() {
    _presenceTimer ??=
        Timer.periodic(const Duration(seconds: 15), (_) {
      if (_disposed) return;
      _sweepWriteBuffers();
      unawaited(_reconcilePeripheral());
    });
  }

  @override
  Future<void> setIncognito(bool value) async {
    final config = _config;
    if (config == null || !_running || config.incognito == value) return;
    _config = config.copyWith(incognito: value);
    // Reconcile applies the flip immediately in both directions (the periodic
    // retry would only pick it up within 15 s).
    await _reconcilePeripheral();
  }

  @override
  Future<bool> sendRequest(String peerSub, ConnectRequestPayload payload) {
    final json = payload.toJson();
    _stripCardPhoto(json);
    return _writeJsonTo(peerSub, connectRequestUuid, json);
  }

  @override
  Future<bool> sendResponse(String peerSub, ConnectResponsePayload payload) {
    final json = payload.toJson();
    _stripCardPhoto(json);
    return _writeJsonTo(peerSub, connectResponseUuid, json);
  }

  @override
  Future<bool> sendFrame(String peerSub, Uint8List frame) =>
      _writeJsonTo(peerSub, frameUuid, {
        'senderSub': _config?.myCard.sub ?? '',
        'frame': base64Encode(frame),
      });

  @override
  bool isNearby(String peerSub) {
    final eid = _subToEid[peerSub];
    if (eid == null) return false;
    final peer = _peers[eid];
    if (peer == null) return false;
    return DateTime.now().difference(peer.lastSeen) < _peerTtl;
  }

  @override
  Stream<RangeSample> range(String peerSub) {
    // Per-sighting meters for this peer. The stream must actually END when
    // the peer is gone: Find Person's "Signal lost / Retry" state triggers on
    // stream completion, and the old filter simply went quiet forever — the
    // arrow froze at the last bearing and the retry UI was unreachable.
    final meters = StreamController<double>();
    var sawPeer = false;
    Timer? silence;
    late final StreamSubscription<List<NearbyPeer>> sub;

    void lost() {
      if (!meters.isClosed) meters.close();
      sub.cancel();
    }

    void arm() {
      silence?.cancel();
      // No sighting for 2× the peer TTL — the sweep has evicted them and
      // nothing new is arriving. Declare the signal lost.
      silence = Timer(_peerTtl * 2, lost);
    }

    sub = _nearbyCtrl.stream.listen((peers) {
      double? m;
      for (final p in peers) {
        if (p.card?.sub == peerSub) m = p.meters;
      }
      if (m != null) {
        sawPeer = true;
        arm();
        if (!meters.isClosed) meters.add(m);
      } else if (sawPeer) {
        // Present a moment ago, evicted now (TTL sweep emits the shrunken
        // list) — end immediately rather than waiting out the timer.
        lost();
      }
    }, onDone: lost);
    arm();
    meters.onCancel = () {
      silence?.cancel();
      sub.cancel();
    };
    return DirectionEstimator(meters: meters.stream).stream;
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _presenceVisible = false;
    _presenceTimer?.cancel();
    _presenceTimer = null;
    for (final sub in _gattSubs) {
      await sub.cancel();
    }
    _gattSubs.clear();
    await stopSession();
    await _nearbyCtrl.close();
    await _eventCtrl.close();
    _advertising.dispose();
  }

  // -------------------------------------------------------------------------
  // Permissions / adapter readiness
  // -------------------------------------------------------------------------

  /// Mirrors the app's existing Bluetooth bootstrap (home_shell.dart):
  /// permission_handler runtime permissions on Android, system prompts on
  /// iOS, then wait for the adapter to be on.
  Future<bool> _ensureBluetoothReady() async {
    try {
      if (!await fbp.FlutterBluePlus.isSupported) return false;
    } catch (_) {
      // isSupported can throw on the iOS Simulator — continue.
    }

    if (Platform.isAndroid) {
      try {
        // ONLY the BLE trio may gate the session. ACCESS_FINE_LOCATION is
        // declared `maxSdkVersion="30"` in the manifest (BLUETOOTH_SCAN
        // carries `neverForLocation`), so from API 31 on it is not part of the
        // merged manifest at all — requesting it can only ever come back
        // denied. Including it here meant `granted` was false on every modern
        // Android device, so _startScanning() was never reached and discovery
        // was dead while the UI still counted down "You are discoverable".
        final statuses = await [
          Permission.bluetoothScan,
          Permission.bluetoothConnect,
          Permission.bluetoothAdvertise,
        ].request();
        final granted =
            statuses.values.every((s) => s.isGranted || s.isLimited);
        if (!granted) return false;
      } catch (_) {
        return false;
      }

      // API ≤30 still needs location to see scan results (there the trio is
      // auto-granted by permission_handler and this is the permission that
      // actually matters). Best-effort: it must never gate a modern session.
      try {
        await Permission.locationWhenInUse.request();
      } catch (_) {
        // Irrelevant on API 31+, where the permission no longer exists.
      }

      try {
        await fbp.FlutterBluePlus.turnOn();
      } catch (_) {
        // user may decline; the adapter check below will surface that.
      }

      return _waitForAdapterOn();
    }

    // iOS/macOS: CBCentralManager is created lazily on the first fbp call and
    // reports .unknown for a short window — and until the first-run Bluetooth
    // permission dialog is answered. fbp's darwin startScan hard-errors unless
    // the adapter is poweredOn, so wait for it here (bounded) exactly like the
    // Android branch, otherwise a cold start / permission-prompt race leaves
    // scanning silently dead for the whole session.
    return _waitForAdapterOn();
  }

  /// Waits (bounded) for the fbp adapter to report [fbp.BluetoothAdapterState.on].
  Future<bool> _waitForAdapterOn() async {
    try {
      final state = await fbp.FlutterBluePlus.adapterState
          .where((s) => s == fbp.BluetoothAdapterState.on)
          .first
          .timeout(const Duration(seconds: 6),
              onTimeout: () => fbp.BluetoothAdapterState.unknown);
      return state == fbp.BluetoothAdapterState.on;
    } catch (_) {
      return false;
    }
  }

  // -------------------------------------------------------------------------
  // Peripheral role — advertise + GATT server
  // -------------------------------------------------------------------------

  /// Re-attempts the peripheral role mid-session. No-op once it is up, or
  /// while an attempt is still in flight (attempts can take up to 12 s, which
  /// straddles the 15 s retry tick).
  void _retryPeripheral(int gen) {
    // _shouldAdvertise folds in every reason to stay dark: disposed, session
    // incognito, presence hidden, no card to serve.
    if (!_shouldAdvertise) return;
    if (_running && gen != _generation) return;
    if (_peripheralAvailable || _peripheralStartInFlight) return;
    _peripheralStartInFlight = true;
    _peripheralAttempts++;
    // Every few failed attempts, throw the PeripheralManager away and build a
    // fresh one. Retrying against a manager the vendor stack has already
    // wedged just fails the same way forever, and the device spends the whole
    // session able to see others but invisible to them — the one-way
    // discovery users report.
    if (_peripheralAttempts % 4 == 0) {
      debugPrint('BLE: peripheral wedged — rebuilding the manager');
      _peripheral = null;
      // The old manager's request listeners die with it.
      for (final sub in _gattSubs) {
        unawaited(sub.cancel());
      }
      _gattSubs.clear();
      _gattListenersAttached = false;
    }
    debugPrint('BLE: retrying peripheral start (#$_peripheralAttempts)');
    unawaited(_startPeripheral(gen)
        .timeout(const Duration(seconds: 12),
            onTimeout: () => _peripheralAvailable = false)
        .whenComplete(() => _peripheralStartInFlight = false));
  }

  Future<void> _startPeripheral(int gen) async {
    _peripheralAvailable = false;
    try {
      final peripheral = _peripheral ??= ble.PeripheralManager();

      // Wait for the peripheral stack to power on BEFORE authorizing.
      //
      // Order matters and used to be the other way round. A freshly built
      // PeripheralManager reports `unknown` for a moment, and calling
      // authorize() inside that window never returns on Android 16 (observed
      // on both a vivo V2515 and a Samsung SM-M176B) — the future simply never
      // completes, wedging the whole peripheral role. The device then scans
      // happily while advertising nothing, so it is undiscoverable and two
      // phones sitting next to each other never see one another.
      //
      // (unavailable on iOS simulators — we degrade to scan-only below.)
      if (peripheral.state != ble.BluetoothLowEnergyState.poweredOn) {
        try {
          await peripheral.stateChanged
              .map((e) => e.state)
              .where((s) => s == ble.BluetoothLowEnergyState.poweredOn)
              .first
              .timeout(const Duration(seconds: 5));
        } catch (_) {
          if (peripheral.state != ble.BluetoothLowEnergyState.poweredOn) {
            return; // scan-only degradation
          }
        }
      }

      // Android needs its own runtime authorization path for the plugin. Still
      // bounded as a backstop — _ensureBluetoothReady() has already secured
      // BLUETOOTH_ADVERTISE/CONNECT, so continuing on timeout is safe.
      if (Platform.isAndroid) {
        try {
          await peripheral.authorize().timeout(const Duration(seconds: 3));
        } catch (_) {}
      }
      // Presence-only bring-up has no session generation to respect — only
      // "should we still be on the air at all".
      if (!_shouldAdvertise) return;
      if (_running && gen != _generation) return;

      if (!_gattListenersAttached) {
        _gattSubs.add(peripheral.characteristicReadRequested
            .listen(_onCharacteristicRead, onError: (Object _) {}));
        _gattSubs.add(peripheral.characteristicWriteRequested
            .listen(_onCharacteristicWrite, onError: (Object _) {}));
        _gattListenersAttached = true;
      }

      await peripheral.removeAllServices();
      _gattService = _buildGattService();
      await peripheral.addService(_gattService!);
      await _advertise(peripheral);
      debugPrint('BLE: advertising up');
      _peripheralAvailable = true;

      // Sweep stale half-assembled writes (sessions sweep faster; the
      // permanent presence timer covers presence-only mode).
      if (_running) {
        _periodic(const Duration(seconds: 5), gen, _sweepWriteBuffers);
      }
      _ensurePresenceTimer();
    } catch (e) {
      // Peripheral role unavailable — keep the engine alive, scan-only.
      // Never silent: an invisible-but-scanning device is the hardest field
      // failure to diagnose (it looks like the OTHER device is broken).
      debugPrint('BLE: peripheral start failed ($e) — scan-only');
      _peripheralAvailable = false;
    }
  }

  ble.GATTService _buildGattService() {
    ble.GATTCharacteristic writable(String uuid) =>
        ble.GATTCharacteristic.mutable(
          uuid: ble.UUID.fromString(uuid),
          properties: const [
            ble.GATTCharacteristicProperty.write,
            ble.GATTCharacteristicProperty.writeWithoutResponse,
          ],
          permissions: const [ble.GATTCharacteristicPermission.write],
          descriptors: const [],
        );

    return ble.GATTService(
      uuid: ble.UUID.fromString(serviceUuid),
      isPrimary: true,
      includedServices: const [],
      characteristics: [
        // ProfileCard: read (offset-aware) + 1-byte chunk-index write.
        ble.GATTCharacteristic.mutable(
          uuid: ble.UUID.fromString(profileCardUuid),
          properties: const [
            ble.GATTCharacteristicProperty.read,
            ble.GATTCharacteristicProperty.write,
          ],
          permissions: const [
            ble.GATTCharacteristicPermission.read,
            ble.GATTCharacteristicPermission.write,
          ],
          descriptors: const [],
        ),
        // ProfilePhoto: same read + chunk-index-write shape as the card.
        ble.GATTCharacteristic.mutable(
          uuid: ble.UUID.fromString(profilePhotoUuid),
          properties: const [
            ble.GATTCharacteristicProperty.read,
            ble.GATTCharacteristicProperty.write,
          ],
          permissions: const [
            ble.GATTCharacteristicPermission.read,
            ble.GATTCharacteristicPermission.write,
          ],
          descriptors: const [],
        ),
        writable(connectRequestUuid),
        writable(connectResponseUuid),
        writable(frameUuid),
      ],
    );
  }

  /// Advertises the service UUID only. This is the one advertisement shape that
  /// succeeds on both CoreBluetooth and Android's 31-byte legacy packet; no
  /// service data / manufacturer data / local name is included (a local name
  /// on Android would persistently rename the system Bluetooth adapter).
  Future<void> _advertise(ble.PeripheralManager peripheral) async {
    final svc = ble.UUID.fromString(serviceUuid);
    await peripheral.startAdvertising(ble.Advertisement(
      serviceUUIDs: [svc],
    ));
  }

  void _onCharacteristicRead(ble.GATTCharacteristicReadRequestedEventArgs e) {
    final peripheral = _peripheral;
    if (peripheral == null) return;
    unawaited(() async {
      try {
        final charUuid = e.characteristic.uuid.toString().toUpperCase();
        final isCard = charUuid == profileCardUuid.toUpperCase();
        final isPhoto = charUuid == profilePhotoUuid.toUpperCase();
        if (!isCard && !isPhoto) {
          await peripheral.respondReadRequestWithError(
            e.request,
            error: ble.GATTError.readNotPermitted,
          );
          return;
        }
        final bytes = isCard ? _servedCardBytes() : _servedPhotoBytes();
        // Keyed per characteristic: the card and the photo are walked with
        // independent chunk indexes, and a shared key would let one read's
        // cursor corrupt the other's.
        final cursorKey = '${e.central.uuid}:$charUuid';
        final base = (_readChunkIndex[cursorKey] ?? 0) * _chunkSize;
        final start = math.min(base + e.request.offset, bytes.length);
        // Serve at most one fallback chunk per read; platform long reads walk
        // the value with increasing offsets from the same base.
        final end = math.min(start + _chunkSize, bytes.length);
        await peripheral.respondReadRequestWithValue(
          e.request,
          value: Uint8List.fromList(bytes.sublist(start, end)),
        );
      } catch (_) {}
    }());
  }

  /// The full-size photo served over GATT, length-prefixed like the card:
  /// 4-byte big-endian length, then the base64 thumbnail. Empty when the user
  /// has no photo — a zero length tells the reader to stop immediately and
  /// keep the small photo it already has from the card.
  Uint8List _servedPhotoBytes() {
    final photo = (_running ? _config?.fullPhotoBase64 : null) ??
        _presencePhoto ??
        '';
    final payload = utf8.encode(photo.length > _maxFullPhotoB64Bytes ? '' : photo);
    final out = Uint8List(4 + payload.length);
    final len = payload.length;
    out[0] = (len >> 24) & 0xff;
    out[1] = (len >> 16) & 0xff;
    out[2] = (len >> 8) & 0xff;
    out[3] = len & 0xff;
    out.setRange(4, out.length, payload);
    return out;
  }

  /// The ProfileCard value served over GATT: a 4-byte big-endian length header
  /// followed by the JSON card, carrying the photo only when it is small
  /// enough for the chunked read ([_maxPhotoB64Bytes] — SessionService builds
  /// this card with a 40px thumbnail for exactly that reason). The length
  /// prefix lets the reader know the exact size and stop correctly.
  Uint8List _servedCardBytes() {
    final card = (_running ? _config?.myCard : null) ?? _presenceCard;
    final jsonStr = card == null ? '{}' : _cardJsonWithSmallPhoto(card);
    final payload = utf8.encode(jsonStr);
    final out = Uint8List(4 + payload.length);
    final len = payload.length;
    out[0] = (len >> 24) & 0xff;
    out[1] = (len >> 16) & 0xff;
    out[2] = (len >> 8) & 0xff;
    out[3] = len & 0xff;
    out.setRange(4, out.length, payload);
    return out;
  }

  void _onCharacteristicWrite(
      ble.GATTCharacteristicWriteRequestedEventArgs e) {
    final peripheral = _peripheral;
    if (peripheral == null) return;
    unawaited(() async {
      try {
        final charUuid = e.characteristic.uuid.toString().toUpperCase();
        final centralKey = e.central.uuid.toString();

        // Chunk-index write for either chunked read (card or photo).
        if (charUuid == profileCardUuid.toUpperCase() ||
            charUuid == profilePhotoUuid.toUpperCase()) {
          if (e.request.value.length == 1) {
            _readChunkIndex['$centralKey:$charUuid'] = e.request.value[0];
          }
          await peripheral.respondWriteRequest(e.request);
          return;
        }

        final key = '$centralKey:$charUuid';
        final buffer = _writeBuffers.putIfAbsent(key, _WriteBuffer.new);
        // Outbound writes are length-prefixed and chunked into mtu-3 pieces
        // written sequentially, so append in arrival order (offset is 0 for
        // each application-level chunk).
        buffer.add(e.request.value);
        await peripheral.respondWriteRequest(e.request);

        final json = buffer.takeComplete();
        if (json != null) {
          _writeBuffers.remove(key);
          debugPrint('BLE-recv: complete write on $charUuid '
              '(${json.keys.join(",")})');
          _dispatchInboundWrite(charUuid, json);
        }
      } catch (e) {
        debugPrint('BLE-recv: write handling failed: $e');
      }
    }());
  }

  void _dispatchInboundWrite(String charUuid, Map<String, dynamic> json) {
    if (_eventCtrl.isClosed) return;
    try {
      if (charUuid == connectRequestUuid.toUpperCase()) {
        _eventCtrl.add(PeerRequestReceived(ConnectRequestPayload.fromJson(json)));
      } else if (charUuid == connectResponseUuid.toUpperCase()) {
        _eventCtrl
            .add(PeerResponseReceived(ConnectResponsePayload.fromJson(json)));
      } else if (charUuid == frameUuid.toUpperCase()) {
        final sub = json['senderSub'] as String? ?? '';
        final b64 = json['frame'] as String? ?? '';
        if (sub.isNotEmpty && b64.isNotEmpty) {
          _eventCtrl.add(PeerFrameReceived(sub, base64Decode(b64)));
        }
      }
    } catch (_) {
      // Malformed payload from a misbehaving peer — drop it.
    }
  }

  void _sweepWriteBuffers() {
    final now = DateTime.now();
    _writeBuffers.removeWhere(
        (_, b) => now.difference(b.lastWrite) > const Duration(seconds: 15));
  }

  // -------------------------------------------------------------------------
  // Central role — scan / distance / card reads
  // -------------------------------------------------------------------------

  Future<void> _startScanning(int gen) async {
    try {
      _subs.add(fbp.FlutterBluePlus.scanResults.listen(
        (results) => _onScanResults(gen, results),
        onError: (Object _) {},
      ));
      await fbp.FlutterBluePlus.startScan(
        withServices: [fbp.Guid(serviceUuid)],
        continuousUpdates: true,
        androidScanMode: fbp.AndroidScanMode.lowLatency,
      );
    } catch (e) {
      // Scan failure leaves the engine running; the peripheral side may
      // still make us discoverable to others.
      debugPrint('BLE: scan start failed: $e');
    }
  }

  void _onScanResults(int gen, List<fbp.ScanResult> results) {
    if (!_running || gen != _generation) return;
    final budget = _config?.maxMeters ?? 10.0;
    final svcGuid = fbp.Guid(serviceUuid);
    var changed = false;

    for (final r in results) {
      // The scan filter already restricts to our service UUID, but some
      // Android stacks surface unrelated devices — drop anything that lists
      // service UUIDs without ours.
      final advUuids = r.advertisementData.serviceUuids;
      if (advUuids.isNotEmpty && !advUuids.contains(svcGuid)) continue;

      final id = r.device.remoteId.str;
      if (id.isEmpty) continue;

      final peer = _peers.putIfAbsent(
        id,
        () => _BlePeer(eid: id, device: r.device, card: _cardByEid[id]),
      );

      // fbp re-emits its whole cumulative scan list on every advertisement, so
      // skip entries whose sighting time hasn't advanced — otherwise a
      // departed peer's stale result would keep getting its lastSeen refreshed
      // and its stale RSSI re-fed into the estimator, pinning ghosts forever.
      if (peer.lastResultAt != null &&
          !r.timeStamp.isAfter(peer.lastResultAt!)) {
        continue;
      }
      peer.lastResultAt = r.timeStamp;
      peer.device = r.device;
      peer.rssi = r.rssi;
      peer.meters = peer.estimator.update(r.rssi, txPowerAt1m);
      peer.lastSeen = r.timeStamp;
      if (peer.card != null) peer.verified = peer.card!.verified;
      changed = true;

      if (peer.card == null &&
          !peer.cardReadInFlight &&
          peer.cardReadAttempts < _maxCardReadAttempts &&
          peer.canRetryCardRead(r.timeStamp) &&
          peer.meters <= budget * _budgetExitFactor) {
        // Pre-fetch out to the exit threshold so the card is already loaded by
        // the time the peer is admitted — the bubble appears as a person, not
        // a dashed ring.
        _enqueueCardRead(id, gen);
      }
    }

    if (changed) _emitNearby();
  }

  void _sweepExpired() {
    final now = DateTime.now();
    final before = _peers.length;
    _peers.removeWhere((_, p) => now.difference(p.lastSeen) > _peerTtl);
    if (_peers.length != before) _emitNearby();
  }

  /// Hysteresis width of the distance budget: a peer is admitted at
  /// `<= budget` and only evicted again beyond `budget × this`. RSSI is noisy
  /// (±10 dB swings at a fixed half-meter are routine — a hand or torso in the
  /// path doubles the log-distance estimate), so a hard cutoff at the budget
  /// made peers standing still at 1–2 ft flicker in and out of the radar
  /// whenever a dip pushed the estimate past the (tight, 2 m default) budget.
  static const double _budgetExitFactor = 1.6;

  void _emitNearby() {
    if (_nearbyCtrl.isClosed) return;
    final budget = _config?.maxMeters ?? 10.0;
    final exit = budget * _budgetExitFactor;
    final list = <NearbyPeer>[
      for (final p in _peers.values)
        if (_gateInRange(p, budget, exit))
          NearbyPeer(
            eid: p.eid,
            meters: double.parse(p.meters.toStringAsFixed(2)),
            mood: p.mood,
            lastSeen: p.lastSeen,
            card: p.card,
            rssi: p.rssi,
          ),
    ]..sort((a, b) => a.meters.compareTo(b.meters));
    _nearbyCtrl.add(list);
  }

  /// Enter/exit gating for one peer (see [_budgetExitFactor]).
  static bool _gateInRange(_BlePeer p, double budget, double exit) {
    if (p.inRange) {
      if (p.meters > exit) p.inRange = false;
    } else {
      if (p.meters <= budget) p.inRange = true;
    }
    return p.inRange;
  }

  void _enqueueCardRead(String eid, int gen) {
    final peer = _peers[eid];
    if (peer == null || peer.cardReadInFlight) return;
    peer.cardReadInFlight = true;
    _cardReadQueue.add(eid);
    _pumpCardReads(gen);
  }

  void _pumpCardReads(int gen) {
    while (_cardReadsInFlight < _maxConcurrentCardReads &&
        _cardReadQueue.isNotEmpty) {
      final eid = _cardReadQueue.removeAt(0);
      final peer = _peers[eid];
      if (peer == null) continue;
      _cardReadsInFlight++;
      unawaited(_readCard(peer, gen).whenComplete(() {
        // Guard the decrement with the same generation check the rest of the
        // callback uses: a read that outlived its session must not touch this
        // session's counter (the counter was reset at session start instead).
        if (gen != _generation) return;
        _cardReadsInFlight--;
        peer.cardReadInFlight = false;
        if (!_running) return;
        _pumpCardReads(gen);
        // Card work has drained — now the photos may have the radio.
        _pumpPhotoReads(gen);
      }));
    }
  }

  /// Queue a background full-photo fetch for a peer whose card has landed.
  void _enqueuePhotoRead(String eid, int gen) {
    final peer = _peers[eid];
    if (peer == null ||
        peer.photoReadInFlight ||
        peer.hasFullPhoto ||
        peer.photoReadAttempts >= _maxPhotoReadAttempts ||
        _photoReadQueue.contains(eid)) {
      return;
    }
    _photoReadQueue.add(eid);
    _pumpPhotoReads(gen);
  }

  /// Photo fetches run one at a time and only while nothing more important is
  /// using the radio — a sharper avatar must never delay a card read (which
  /// gates tapping a peer at all) or a connect write.
  void _pumpPhotoReads(int gen) {
    if (!_running || gen != _generation) return;
    if (_photoReadInFlight || _photoReadQueue.isEmpty) return;
    if (_cardReadsInFlight > 0 || _cardReadQueue.isNotEmpty) return;

    final eid = _photoReadQueue.removeAt(0);
    final peer = _peers[eid];
    if (peer == null) return _pumpPhotoReads(gen);
    _photoReadInFlight = true;
    peer.photoReadInFlight = true;
    unawaited(_readPhoto(peer, gen).whenComplete(() {
      peer.photoReadInFlight = false;
      if (gen != _generation) return;
      _photoReadInFlight = false;
      if (_running) _pumpPhotoReads(gen);
    }));
  }

  /// Reads the peer's full-size photo and swaps it into the card already on
  /// the radar. Failure is silent — the small photo from the card stays.
  Future<void> _readPhoto(_BlePeer peer, int gen) async {
    peer.photoReadAttempts++;
    try {
      final chr = await _connectAndFind(peer.device, profilePhotoUuid);
      // Older builds have no photo characteristic at all; not an error.
      if (chr == null) {
        peer.photoReadAttempts = _maxPhotoReadAttempts;
        return;
      }

      final payload = await _chunkedRead(chr);
      // Zero-length = the peer has no photo to serve. Don't ask again.
      if (payload == null || payload.isEmpty) {
        peer.photoReadAttempts = _maxPhotoReadAttempts;
        return;
      }

      final b64 = utf8.decode(payload);
      // Decode once here rather than letting a corrupt payload reach the
      // widget tree, where it would throw on every rebuild.
      try {
        base64Decode(b64);
      } catch (_) {
        return;
      }

      final card = peer.card;
      if (card == null) return;
      final updated = card.copyWith(photoBase64: b64);
      peer.card = updated;
      peer.hasFullPhoto = true;
      _cardByEid[peer.eid] = updated;
      debugPrint('BLE: full photo for ${peer.eid} (${b64.length}B)');
      if (_running && gen == _generation) _emitNearby();
    } catch (_) {
      // connect/read failed — one more attempt, then leave the small photo.
    } finally {
      try {
        await peer.device.disconnect();
      } catch (_) {}
    }
  }

  Future<void> _readCard(_BlePeer peer, int gen) async {
    peer.cardReadAttempts++;
    peer.lastCardReadAt = DateTime.now();
    try {
      final chr = await _connectAndFind(peer.device, profileCardUuid);
      if (chr == null) return;

      final payload = await _chunkedRead(chr);
      final card =
          payload == null || payload.isEmpty ? null : _tryDecodeCard(payload);

      if (card != null) {
        peer.card = card;
        peer.verified = card.verified;
        // Mood rides in the card now — peers stop defaulting to networking
        // red the moment the read lands.
        peer.mood = card.mood ?? MoodRing.networking;
        _cardByEid[peer.eid] = card;
        if (card.sub.isNotEmpty) _subToEid[card.sub] = peer.eid;
        if (_running && gen == _generation) {
          _emitNearby();
          // The face on the radar is a 40px thumbnail; fetch the full-size one
          // behind it now that the peer is already on screen.
          _enqueuePhotoRead(peer.eid, gen);
        }
      }
    } catch (_) {
      // connect/read failed — the scan handler retries once (attempts ≤ 1).
    } finally {
      try {
        await peer.device.disconnect();
      } catch (_) {}
    }
  }

  /// Walks one length-prefixed chunked-read characteristic and returns its
  /// payload (header stripped), or null when the value never completed.
  ///
  /// The central writes chunk index `i`, reads the window the server serves
  /// from `i * _chunkSize`, appends, and repeats until the declared length is
  /// satisfied. The 1-byte index caps the walk at 255 windows (~45 KB).
  Future<List<int>?> _chunkedRead(fbp.BluetoothCharacteristic chr) async {
    // Reset the server-side chunk index in case a previous chunked read by
    // this central left it non-zero (best-effort — a plain read still works
    // against servers that ignore the write).
    try {
      await chr.write(const [0], withoutResponse: false);
    } catch (_) {}

    final buf = <int>[...await chr.read()];
    int? total = _framedTotal(buf);

    var chunk = 1;
    while ((total == null || buf.length < total) && chunk <= 255) {
      try {
        await chr.write([chunk], withoutResponse: false);
      } catch (_) {
        break;
      }
      final part = await chr.read();
      if (part.isEmpty) break;
      buf.addAll(part);
      total ??= _framedTotal(buf);
      chunk++;
    }
    if (total == null || buf.length < total) return null;
    return buf.sublist(4, total);
  }

  /// Total framed length (4-byte header + declared payload) once the header has
  /// arrived, else null.
  int? _framedTotal(List<int> bytes) {
    if (bytes.length < 4) return null;
    final len =
        (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
    if (len < 0) return null;
    return 4 + len;
  }

  ProfileCard? _tryDecodeCard(List<int> bytes) {
    try {
      final card = ProfileCard.decode(utf8.decode(bytes));
      return card.name.isEmpty && card.sub.isEmpty ? null : card;
    } catch (_) {
      return null;
    }
  }

  // -------------------------------------------------------------------------
  // Outbound writes
  // -------------------------------------------------------------------------

  /// Largest base64 photo allowed through BLE. A 40px "tiny" thumbnail
  /// (SessionService asks for one) lands well under this and rides along, so
  /// peers render a face; anything bigger — a full 128px thumbnail that
  /// reached here by another path — is still dropped rather than spending
  /// tens of seconds of chunked GATT traffic on it.
  static const int _maxPhotoB64Bytes = 8 * 1024;

  /// JSON of [card] with an oversized photo thumbnail removed.
  static String _cardJsonWithSmallPhoto(ProfileCard card) {
    final map = card.toJson();
    _dropOversizePhoto(map);
    return jsonEncode(map);
  }

  /// Drops the embedded card's photo thumbnail from a request/response payload
  /// in place when it is too big for BLE (the card lives under `'card'`).
  static void _stripCardPhoto(Map<String, dynamic> json) {
    final card = json['card'];
    if (card is Map<String, dynamic>) _dropOversizePhoto(card);
  }

  static void _dropOversizePhoto(Map<String, dynamic> card) {
    final photo = card['photo'];
    if (photo is! String || photo.length > _maxPhotoB64Bytes) {
      card.remove('photo');
    }
  }

  Future<bool> _writeJsonTo(
      String peerSub, String charUuid, Map<String, dynamic> json) async {
    final eid = _subToEid[peerSub];
    final peer = eid == null ? null : _peers[eid];
    if (peer == null) return false;

    // Length-prefixed frame so the receiver's reassembly knows the exact size.
    final payload = utf8.encode(jsonEncode(json));
    final framed = Uint8List(4 + payload.length);
    final len = payload.length;
    framed[0] = (len >> 24) & 0xff;
    framed[1] = (len >> 16) & 0xff;
    framed[2] = (len >> 8) & 0xff;
    framed[3] = len & 0xff;
    framed.setRange(4, framed.length, payload);

    for (var attempt = 0; attempt < 2; attempt++) {
      try {
        final chr = await _connectAndFind(peer.device, charUuid);
        if (chr == null) continue;

        // Base the chunk size on the negotiated MTU (request a larger one on
        // Android where the API allows) so payloads over the iOS ~185-byte MTU
        // are split into sequential mtu-3 writes instead of failing.
        var mtu = peer.device.mtuNow;
        if (Platform.isAndroid) {
          try {
            mtu = await peer.device.requestMtu(_maxWriteChunk);
          } catch (_) {}
        }
        final chunkSize =
            math.max(20, math.min(mtu - 3, _maxWriteChunk));

        for (var off = 0; off < framed.length; off += chunkSize) {
          final end = math.min(off + chunkSize, framed.length);
          await chr.write(
            framed.sublist(off, end),
            withoutResponse: false,
          );
        }
        debugPrint('BLE-write: ${framed.length}B to $charUuid OK '
            '(chunk=$chunkSize)');
        return true;
      } catch (e) {
        debugPrint('BLE-write: attempt $attempt to $charUuid failed: $e');
        // retry once
      } finally {
        try {
          await peer.device.disconnect();
        } catch (_) {}
      }
    }
    return false;
  }

  /// Connect to [device], discover services and return the characteristic
  /// with [charUuid] under our service, or null when absent.
  Future<fbp.BluetoothCharacteristic?> _connectAndFind(
      fbp.BluetoothDevice device, String charUuid) async {
    if (device.isDisconnected) {
      await device.connect(
        license: fbp.License.free,
        timeout: const Duration(seconds: 10),
      );
    }
    final services = await device.discoverServices();
    final svcGuid = fbp.Guid(serviceUuid);
    final chrGuid = fbp.Guid(charUuid);
    for (final s in services) {
      if (s.serviceUuid != svcGuid) continue;
      for (final c in s.characteristics) {
        if (c.characteristicUuid == chrGuid) return c;
      }
    }
    return null;
  }

  // -------------------------------------------------------------------------
  // Helpers
  // -------------------------------------------------------------------------

  void _periodic(Duration d, int gen, void Function() fn) {
    late final Timer t;
    t = Timer.periodic(d, (_) {
      if (!_running || gen != _generation) {
        t.cancel();
        _timers.remove(t);
        return;
      }
      fn();
    });
    _timers.add(t);
  }
}

class _BlePeer {
  _BlePeer({required this.eid, required this.device, this.card});

  final String eid;
  fbp.BluetoothDevice device;
  final DistanceEstimator estimator = DistanceEstimator();
  double meters = double.infinity;
  int? rssi;

  /// Mood-over-BLE is not implemented this phase — peers default to networking
  /// and the ProfileCard read does not carry mood.
  MoodRing mood = MoodRing.networking;
  bool verified = false;
  DateTime lastSeen = DateTime.now();

  /// Sighting time of the last scan result actually processed for this peer,
  /// used to ignore fbp's cumulative re-emissions of unchanged results.
  DateTime? lastResultAt;
  ProfileCard? card;
  bool cardReadInFlight = false;
  int cardReadAttempts = 0;

  /// Background full-size photo fetch, which runs after the card has already
  /// put the small photo on screen.
  bool photoReadInFlight = false;
  int photoReadAttempts = 0;
  bool hasFullPhoto = false;

  /// Sighting time of the last card-read attempt, so retries are paced instead
  /// of firing on every advertisement.
  DateTime? lastCardReadAt;

  bool canRetryCardRead(DateTime now) {
    final last = lastCardReadAt;
    return last == null ||
        now.difference(last) >= BleProximityEngine._cardReadRetryGap;
  }

  /// Distance-budget hysteresis state (see [_emitNearby]). Admitted when the
  /// smoothed estimate first dips inside the budget; only evicted again once
  /// it exceeds the wider exit threshold.
  bool inRange = false;
}

/// Accumulates length-prefixed, chunked GATT writes (4-byte big-endian length
/// header + JSON payload) until the full frame has arrived.
class _WriteBuffer {
  final List<int> _bytes = [];
  DateTime lastWrite = DateTime.now();

  void add(List<int> value) {
    lastWrite = DateTime.now();
    _bytes.addAll(value);
  }

  /// Returns the decoded JSON object once the declared length has fully
  /// arrived, otherwise null (more chunks still expected).
  Map<String, dynamic>? takeComplete() {
    if (_bytes.length < 4) return null;
    final len =
        (_bytes[0] << 24) | (_bytes[1] << 16) | (_bytes[2] << 8) | _bytes[3];
    if (len < 0 || _bytes.length < 4 + len) return null;
    try {
      final decoded = jsonDecode(utf8.decode(_bytes.sublist(4, 4 + len)));
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    }
  }
}
