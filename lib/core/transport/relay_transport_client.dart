import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:mqtt_client/mqtt_client.dart';
import 'package:mqtt_client/mqtt_server_client.dart';

import '../auth/otp_auth_service.dart';
import '../network/api_exceptions.dart';
import 'envelope.dart';
import 'relay_api.dart';
import 'transport_client.dart';

/// Production [TransportClient] (ARCHITECTURE.md §4).
///
/// * **Live channel** — MQTT over WSS at the address from `GET /v1/config`.
///   The user name is my account id, the password a fresh access token; the
///   server only lets me subscribe to `metafter/<stage>/u/<mySub>/inbox`.
/// * **Durable channel** — the REST mailbox via [RelayApi]. Every inbound
///   envelope (live or drained) is deduped by id and best-effort ACKed after
///   emission so the server copy is deleted.
///
/// Reconnects with exponential backoff (2 s → 60 s, jittered); the token is
/// fetched on every attempt because it expires.
class RelayTransportClient implements TransportClient {
  /// The parameters are injectable for tests only; production code uses the
  /// defaults.
  RelayTransportClient({RelayApi? api, OtpAuthService? auth, Random? random})
      : _api = api ?? RelayApi(),
        _auth = auth ?? OtpAuthService.instance,
        _random = random ?? Random();

  final RelayApi _api;
  final OtpAuthService _auth;
  final Random _random;
  final LruIdSet _seen = LruIdSet();
  final StreamController<Envelope> _inbound =
      StreamController<Envelope>.broadcast();

  MqttServerClient? _mqtt;
  Timer? _reconnectTimer;
  int _reconnectAttempt = 0;

  /// True between [connect] and [disconnect] — the reconnect machinery only
  /// runs while set.
  bool _wantConnected = false;

  /// Fetched once; a server does not change its address while we run.
  ServerConfig? _config;

  @override
  Stream<Envelope> get inbound => _inbound.stream;

  @override
  bool get isConnected =>
      _mqtt?.connectionStatus?.state == MqttConnectionState.connected;

  @override
  Future<void> connect() async {
    if (_wantConnected) return; // idempotent
    _wantConnected = true;

    final ok = await _connectMqtt();
    if (!_wantConnected) return _teardownMqtt(); // signed out meanwhile
    if (ok) {
      _reconnectAttempt = 0;
    } else {
      _scheduleReconnect();
    }
    await drainMailbox();
  }

  @override
  Future<void> disconnect() async {
    _wantConnected = false;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _reconnectAttempt = 0;
    _teardownMqtt();
  }

  @override
  Future<bool> send(Envelope envelope) async {
    try {
      await _api.mailboxDeposit(envelope);
      return true;
    } on ApiException {
      return false; // caller queues and retries
    }
  }

  @override
  Future<void> drainMailbox() async {
    List<Envelope> envelopes;
    try {
      envelopes = await _api.mailboxDrain();
    } on ApiException {
      // Best-effort: the next foreground/reconnect drain retries.
      return;
    }
    for (final envelope in envelopes) {
      _emit(envelope);
    }
  }

  @override
  Future<bool> publishDirectory({
    required String ed25519Pub,
    required String x25519Pub,
    String? pushToken,
  }) async {
    try {
      await _api.publishDirectory(
        edPub: ed25519Pub,
        xPub: x25519Pub,
        pushToken: pushToken,
      );
      return true;
    } on ApiException {
      return false;
    }
  }

  @override
  Future<DirectoryEntry?> fetchDirectory(String sub) => _api.fetchDirectory(sub);

  // --- inbound path --------------------------------------------------------

  /// Single funnel for every inbound envelope (MQTT and mailbox drains):
  /// emit once per id, then best-effort ACK. Duplicates are ACKed too —
  /// their earlier ACK may not have reached the server (QoS 1 redelivery,
  /// drain racing a live delivery).
  void _emit(Envelope envelope) {
    if (_seen.add(envelope.id)) {
      _inbound.add(envelope);
    }
    unawaited(_api.mailboxAck(envelope.id).catchError((Object _) {}));
  }

  void _onMqttMessages(List<MqttReceivedMessage<MqttMessage>> messages) {
    for (final m in messages) {
      final msg = m.payload;
      if (msg is! MqttPublishMessage) continue;
      final text =
          MqttPublishPayload.bytesToStringAsString(msg.payload.message);
      try {
        _emit(Envelope.decode(text));
      } catch (_) {
        // Malformed payload — drop it; nothing decryptable was lost.
      }
    }
  }

  // --- live channel (MQTT over WSS) ----------------------------------------

  /// One connection attempt, subscribing to my inbox topic at QoS 1. Returns
  /// false on any failure; nothing may escape, because an exception here would
  /// end the retry chain for the rest of the session.
  Future<bool> _connectMqtt() async {
    final ServerConfig config;
    final String? sub;
    final String? token;
    try {
      config = _config ??= await _api.fetchConfig();
      sub = await _auth.currentSub();
      token = await _auth.accessToken();
    } catch (e) {
      debugPrint('RelayTransport: could not prepare the connection: $e');
      return false;
    }
    if (sub == null || token == null) return false; // signed out

    final url = Uri.parse(config.mqttUrl);
    final clientId = '$sub-${_random.nextInt(1 << 32)}';
    final client = MqttServerClient.withPort(
        config.mqttUrl, clientId, url.hasPort ? url.port : 443)
      ..useWebSocket = true
      ..secure = false // TLS is carried by the wss:// scheme in the URL
      ..websocketProtocols = ['mqtt']
      ..keepAlivePeriod = 30
      ..setProtocolV311()
      ..connectionMessage =
          (MqttConnectMessage().withClientIdentifier(clientId).startClean())
      ..onDisconnected = _onMqttDisconnected;

    _mqtt = client;
    try {
      await client.connect(sub, token);
    } catch (_) {
      client.disconnect();
      if (identical(_mqtt, client)) _mqtt = null;
      return false;
    }
    if (client.connectionStatus?.state != MqttConnectionState.connected) {
      if (identical(_mqtt, client)) _mqtt = null;
      return false;
    }

    client.updates?.listen(_onMqttMessages);
    client.subscribe(
        'metafter/${config.stage}/u/$sub/inbox', MqttQos.atLeastOnce);
    return true;
  }

  void _onMqttDisconnected() {
    if (!_wantConnected) return; // deliberate disconnect()
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (!_wantConnected || _reconnectTimer != null) return;
    final delay = reconnectDelay(_reconnectAttempt++, _random.nextDouble());
    _reconnectTimer = Timer(delay, () async {
      _reconnectTimer = null;
      if (!_wantConnected) return;
      // Nothing thrown here may escape: an unhandled exception ends the timer
      // chain and the relay never reconnects for the rest of the session.
      bool ok;
      try {
        ok = await _connectMqtt();
      } catch (e) {
        debugPrint('RelayTransport: reconnect attempt failed: $e');
        ok = false;
      }
      if (!_wantConnected) {
        _teardownMqtt();
        return;
      }
      if (ok) {
        _reconnectAttempt = 0;
        // Catch up on envelopes deposited while the live channel was down.
        try {
          await drainMailbox();
        } catch (e) {
          debugPrint('RelayTransport: mailbox drain failed: $e');
        }
      } else {
        _scheduleReconnect();
      }
    });
  }

  void _teardownMqtt() {
    final client = _mqtt;
    _mqtt = null;
    client?.disconnect();
  }

  /// Delay before reconnect attempt [attempt] (0-based).
  ///
  /// Exponential base `2s * 2^attempt` capped at 60 s, scaled by a jitter
  /// factor in `[0.5, 1.0]` ([jitter] ∈ [0, 1]) and clamped back into the
  /// 2 s … 60 s window, so concurrent clients don't reconnect in lockstep.
  static Duration reconnectDelay(int attempt, double jitter) {
    assert(attempt >= 0 && jitter >= 0 && jitter <= 1);
    final baseMs = min(2000 * (1 << min(attempt, 10)), 60000);
    final jitteredMs = (baseMs * (0.5 + 0.5 * jitter)).round();
    return Duration(milliseconds: jitteredMs.clamp(2000, 60000));
  }
}

/// Fixed-capacity set of recently-seen envelope ids, used to emit each
/// envelope exactly once when the live channel and a mailbox drain deliver
/// the same copy (or QoS 1 redelivers).
///
/// Backed by a [LinkedHashSet] in insertion order; a re-seen id is refreshed
/// to most-recent, and the least-recently-seen id is evicted past [capacity].
class LruIdSet {
  LruIdSet({this.capacity = 500}) : assert(capacity > 0);

  /// Maximum number of ids retained.
  final int capacity;

  // Dart's default Set literal is a LinkedHashSet (insertion-ordered).
  final Set<String> _ids = <String>{};

  /// Records [id]. Returns true if it was NOT seen before (i.e. the caller
  /// should emit), false for a duplicate.
  bool add(String id) {
    if (_ids.remove(id)) {
      _ids.add(id); // refresh recency
      return false;
    }
    _ids.add(id);
    if (_ids.length > capacity) {
      _ids.remove(_ids.first);
    }
    return true;
  }

  /// Whether [id] is currently tracked (does not refresh recency).
  bool contains(String id) => _ids.contains(id);

  int get length => _ids.length;
}
