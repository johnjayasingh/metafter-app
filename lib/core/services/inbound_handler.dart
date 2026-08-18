import 'package:flutter/foundation.dart';

import '../db/seen_message_store.dart';
import '../domain/models.dart';
import '../proximity/proximity_engine.dart';
import '../repositories/repositories.dart';

/// How an inbound protocol event reached this device.
enum InboundVia { ble, relay }

/// Sends a delivery/read receipt back to a peer. Wired to
/// `MessageServiceImpl.sendReceipt` in bootstrap so InboundHandler does not
/// depend on the service directly.
typedef ReceiptSender = Future<void> Function(
    String peerSub, String messageId, String status);

/// Applies inbound protocol events to the local repositories.
///
/// Both arrival paths funnel here — BLE GATT events surfaced by the
/// [ProximityEngine] and relay envelopes decrypted by `EnvelopeRouter` — so a
/// connect request received over Bluetooth behaves exactly like one that
/// arrived through the mailbox hours later.
class InboundHandler {
  InboundHandler({
    required RequestRepository requests,
    required ConnectionRepository connections,
    required MessageRepository messages,
    BlockRepository? blocks,
    ReceiptSender? sendReceipt,
    DateTime Function()? now,
    SeenMessageLedger? seen,
    Duration replayWindow = const Duration(days: 7),
  })  : _requests = requests,
        _connections = connections,
        _messages = messages,
        _blocks = blocks,
        _sendReceipt = sendReceipt,
        _now = now ?? DateTime.now,
        _seen = seen,
        _replayWindow = replayWindow;

  final RequestRepository _requests;
  final ConnectionRepository _connections;
  final MessageRepository _messages;
  final BlockRepository? _blocks;

  bool _isBlocked(String sub) =>
      _blocks?.blockedSubs.value.contains(sub) ?? false;
  final DateTime Function() _now;

  /// Durable replay ledger (finding [0]). Optional so unit tests can exercise
  /// the content-dedupe path in isolation; wired to the sqflite-backed ledger
  /// in bootstrap.
  final SeenMessageLedger? _seen;

  /// Messages whose `sentAt` is older than this are rejected outright, so a
  /// long-retained envelope can't resurrect a long-expired disappearing
  /// message and the ledger stays bounded (finding [0]).
  final Duration _replayWindow;

  ReceiptSender? _sendReceipt;

  /// Late wiring hook for the delivered-receipt path (set once in bootstrap
  /// after MessageService is constructed).
  set sendReceipt(ReceiptSender sender) => _sendReceipt = sender;

  /// An incoming connect request: store it as a pending incoming row.
  /// Deduped by requestId — BLE and relay may both deliver the same request.
  Future<void> handleRequest(
    ConnectRequestPayload payload, {
    InboundVia via = InboundVia.ble,
  }) async {
    if (_isBlocked(payload.senderCard.sub)) {
      debugPrint('InboundHandler: request from blocked '
          '${payload.senderCard.sub} — dropped');
      return;
    }
    final existing = await _requests.byId(payload.requestId);
    if (existing != null) return; // duplicate (e.g. BLE first, relay later)
    await _requests.upsert(ConnectionRequest(
      id: payload.requestId,
      direction: RequestDirection.incoming,
      peerSub: payload.senderCard.sub,
      card: payload.senderCard,
      note: payload.note,
      status: RequestStatus.pending,
      createdAt: _now(),
    ));
  }

  /// A response to a request we sent: update its status, and on accept
  /// persist the new connection using the responder's card.
  Future<void> handleResponse(ConnectResponsePayload payload) async {
    final request = await _requests.byId(payload.requestId);
    if (request == null) {
      debugPrint('InboundHandler: response for unknown request '
          '${payload.requestId} — dropped');
      return;
    }
    await _requests.setStatus(
      payload.requestId,
      payload.accepted ? RequestStatus.accepted : RequestStatus.declined,
    );
    if (payload.accepted) {
      await _connections.upsert(Connection(
        peerSub: payload.responderCard.sub,
        card: payload.responderCard,
        connectedAt: _now(),
      ));
      // Mirror of ConnectionService.accept: the requester's side gets the
      // chat thread the moment the acceptance lands (DESIGN_SPEC §7.2).
      await _messages.ensureThread(
        payload.responderCard.sub,
        payload.responderCard,
      );
    }
  }

  /// An inbound chat message. Appends it to the thread (card resolved from
  /// the connection), honours the disappearing TTL, and fires a delivered
  /// receipt back through the message-service plumbing.
  Future<void> handleMessage({
    required String from,
    required String messageId,
    required String body,
    required DateTime sentAt,
    int? expiresInSec,
  }) async {
    if (_isBlocked(from)) {
      debugPrint('InboundHandler: message from blocked $from — dropped');
      return;
    }
    final connection = await _connections.byPeer(from);
    if (connection == null) {
      debugPrint('InboundHandler: message from non-connection $from — dropped');
      return;
    }

    final now = _now();

    // Durable replay protection (finding [0]). Reject stale envelopes outright
    // (bounds the ledger and stops resurrection of long-expired disappearing
    // messages), then dedupe against the persistent seen-id ledger, which
    // survives the message row being purged — so a re-injected envelope is
    // dropped even once the thread no longer contains its id.
    if (_seen != null) {
      if (now.difference(sentAt) > _replayWindow) {
        debugPrint('InboundHandler: message $messageId from $from is older '
            'than the replay window — dropped');
        return;
      }
      final fresh = await _seen.record(messageId, now);
      if (!fresh) return; // replay/duplicate
    }

    // Content dedupe: the sender may have delivered over BLE and relay both.
    // Retained alongside the ledger so this stays correct when no ledger is
    // wired (unit tests) and as a cheap same-session guard.
    final thread = await _messages.watchThread(from).first;
    if (thread.any((m) => m.id == messageId)) return;

    DateTime? expiresAt;
    if (expiresInSec != null) {
      expiresAt = now.add(Duration(seconds: expiresInSec));
    } else {
      final ttl = await _threadTtl(from);
      if (ttl != null) expiresAt = now.add(ttl);
    }

    await _messages.append(
      ChatMessage(
        id: messageId,
        peerSub: from,
        fromMe: false,
        body: body,
        sentAt: sentAt,
        status: MessageStatus.delivered,
        expiresAt: expiresAt,
      ),
      card: connection.card,
    );

    final send = _sendReceipt;
    if (send != null) {
      try {
        await send(from, messageId, 'delivered');
      } catch (e) {
        debugPrint('InboundHandler: delivered receipt to $from failed: $e');
      }
    }
  }

  /// A receipt (delivered/read) or a reaction for a message we sent.
  /// [hasReaction] distinguishes "reaction key present but null" (clear the
  /// reaction) from a plain status receipt.
  Future<void> handleReceipt({
    required String from,
    required String messageId,
    String? status,
    String? reaction,
    bool hasReaction = false,
  }) async {
    if (hasReaction) {
      await _messages.setReaction(messageId, reaction);
      return;
    }
    switch (status) {
      case 'delivered':
        await _messages.setStatus(messageId, MessageStatus.delivered);
      case 'read':
        await _messages.setStatus(messageId, MessageStatus.read);
      default:
        debugPrint('InboundHandler: unknown receipt status "$status"');
    }
  }

  /// Peer removed the connection: drop our connection row. The thread stays
  /// locally until the user deletes it (DESIGN_SPEC §10).
  Future<void> handleDisconnect(String from) async {
    await _connections.remove(from);
  }

  Future<Duration?> _threadTtl(String peerSub) async {
    for (final archived in const [false, true]) {
      final threads = await _messages.watchThreads(archived: archived).first;
      for (final t in threads) {
        if (t.peerSub == peerSub) return t.disappearingTtl;
      }
    }
    return null;
  }
}
