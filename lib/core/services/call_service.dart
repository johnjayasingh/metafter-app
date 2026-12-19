import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

import '../repositories/repositories.dart';
import '../transport/envelope.dart';
import '../transport/relay_api.dart';
import '../transport/transport_client.dart';
import 'envelope_codec.dart';

/// One live (or ringing) call's UI-facing state.
enum CallPhase { ringing, incoming, connecting, connected, ended, failed }

/// WebRTC audio/video calling (DESIGN_SPEC §10 call actions).
///
/// Signalling rides the existing E2E envelope relay (offer/answer/ICE as
/// `call.signal` envelopes), so the live MQTT channel makes the callee ring
/// in real time and the store-and-forward mailbox covers brief gaps. Media
/// is peer-to-peer SRTP. Our own server provides STUN, and TURN relays the
/// (still encrypted) media when two networks refuse a direct path.
class CallService {
  CallService({
    required TransportClient transport,
    required ConnectionRepository connections,
    required ProfileRepository profile,
    required SettingsRepository settings,
    EnvelopeCodec? codec,
    Future<List<Map<String, dynamic>>> Function()? iceServers,
  })  : _transport = transport,
        _connections = connections,
        _profile = profile,
        _settings = settings,
        _codec = codec ?? EnvelopeCodec(),
        _fetchIceServers = iceServers ?? RelayApi().fetchIceServers;

  final TransportClient _transport;
  final ConnectionRepository _connections;
  final ProfileRepository _profile;
  final SettingsRepository _settings;
  final EnvelopeCodec _codec;

  final Future<List<Map<String, dynamic>>> Function() _fetchIceServers;

  /// Fetched per call because the credentials expire. Without them a call can
  /// still connect between two phones on the same network, so go on.
  Future<Map<String, dynamic>> _peerConfig() async {
    try {
      final servers =
          await _fetchIceServers().timeout(const Duration(seconds: 5));
      return {'iceServers': servers};
    } catch (e) {
      debugPrint('CallService: no ICE servers, same-network calls only: $e');
      return {'iceServers': <Map<String, dynamic>>[]};
    }
  }

  // -- live call state -------------------------------------------------------

  final ValueNotifier<CallPhase?> phase = ValueNotifier(null);

  /// Peer sub of the active/ringing call (null when idle).
  String? peerSub;
  String? _callId;
  bool _video = false;
  bool get isVideo => _video;

  RTCPeerConnection? _pc;
  MediaStream? _localStream;
  final localRenderer = RTCVideoRenderer();
  final remoteRenderer = RTCVideoRenderer();

  /// Fires when an incoming call should present UI: (peerSub, video).
  ///
  /// Assigned from bootstrap AFTER the transport's first mailbox drain can
  /// already have delivered an offer — so assignment replays a call that is
  /// still ringing instead of losing it to the race.
  void Function(String peerSub, bool video)? get onIncomingCall =>
      _onIncomingCall;
  void Function(String peerSub, bool video)? _onIncomingCall;
  set onIncomingCall(void Function(String peerSub, bool video)? fn) {
    _onIncomingCall = fn;
    final to = peerSub;
    if (fn != null && phase.value == CallPhase.incoming && to != null) {
      fn(to, _video);
    }
  }

  /// Buffered ICE candidates that arrived before the remote description.
  final List<RTCIceCandidate> _pendingRemoteIce = [];
  bool _remoteDescriptionSet = false;

  // -- outgoing ---------------------------------------------------------------

  Future<bool> startCall(String toSub, {required bool video}) async {
    if (phase.value != null && phase.value != CallPhase.ended) return false;
    peerSub = toSub;
    _callId = const Uuid().v4();
    _video = video;
    phase.value = CallPhase.ringing;
    try {
      await _setupMedia(video: video);
      final pc = await _createPeer();
      final offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      final sent = await _signal(toSub, {
        'signal': 'offer',
        'sdp': offer.sdp,
        'video': video,
      });
      if (!sent) {
        await _teardown(CallPhase.failed);
        return false;
      }
      return true;
    } on _CallOver {
      return false;
    } catch (e) {
      debugPrint('CallService: startCall failed: $e');
      await _teardown(CallPhase.failed);
      return false;
    }
  }

  // -- incoming ---------------------------------------------------------------

  String? _pendingOfferSdp;

  /// Router sink — every verified call.signal envelope lands here.
  Future<void> handleSignal(String from, Map<String, dynamic> plain) async {
    final signal = plain['signal'] as String?;
    final callId = plain['callId'] as String?;
    switch (signal) {
      case 'offer':
        // The relay redelivers anything not ACKed in time — a duplicate of
        // the call we're already on must be ignored, not rejected (the
        // reject would tear down the live call).
        if (callId != null && callId == _callId) return;
        final video = plain['video'] as bool? ?? false;
        // Callee toggles (Privacy & Security) auto-reject.
        final allowed =
            video ? _settings.allowVideoCall.value : _settings.allowAudioCall.value;
        if (phase.value != null || !allowed) {
          await _signalTo(from, callId, {'signal': 'reject'});
          return;
        }
        peerSub = from;
        _callId = callId;
        _video = video;
        _pendingOfferSdp = plain['sdp'] as String?;
        phase.value = CallPhase.incoming;
        _onIncomingCall?.call(from, video);
      case 'answer':
        if (from != peerSub || callId != _callId) return;
        // Redelivered duplicate — the description is already set, and
        // resetting it (or downgrading the phase) breaks a connected call.
        if (_remoteDescriptionSet) return;
        final pc = _pc;
        if (pc == null) return;
        await pc.setRemoteDescription(
            RTCSessionDescription(plain['sdp'] as String?, 'answer'));
        await _drainPendingIce();
        if (phase.value != CallPhase.connected) {
          phase.value = CallPhase.connecting;
        }
      case 'ice':
        if (from != peerSub || callId != _callId) return;
        final c = RTCIceCandidate(
          plain['candidate'] as String?,
          plain['sdpMid'] as String?,
          plain['sdpMLineIndex'] as int?,
        );
        if (_remoteDescriptionSet) {
          await _pc?.addCandidate(c);
        } else {
          _pendingRemoteIce.add(c);
        }
      case 'reject':
        if (from != peerSub || callId != _callId) return;
        await _teardown(CallPhase.ended);
      case 'end':
        if (from != peerSub || callId != _callId) return;
        await _teardown(CallPhase.ended);
      default:
        debugPrint('CallService: unknown signal "$signal"');
    }
  }

  /// Accept the ringing incoming call (from the incoming-call UI).
  Future<void> accept() async {
    final sdp = _pendingOfferSdp;
    final to = peerSub;
    if (phase.value != CallPhase.incoming || sdp == null || to == null) return;
    phase.value = CallPhase.connecting;
    try {
      await _setupMedia(video: _video);
      final pc = await _createPeer();
      await pc.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
      await _drainPendingIce();
      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      await _signal(to, {'signal': 'answer', 'sdp': answer.sdp});
    } on _CallOver {
      // Nothing left to clean up.
    } catch (e) {
      debugPrint('CallService: accept failed: $e');
      await _teardown(CallPhase.failed);
    }
  }

  Future<void> reject() async {
    final to = peerSub;
    if (to != null) await _signal(to, {'signal': 'reject'});
    await _teardown(CallPhase.ended);
  }

  Future<void> hangUp() async {
    final to = peerSub;
    if (to != null) await _signal(to, {'signal': 'end'});
    await _teardown(CallPhase.ended);
  }

  // -- controls ---------------------------------------------------------------

  bool _muted = false;
  bool get muted => _muted;
  void toggleMute() {
    _muted = !_muted;
    for (final t in _localStream?.getAudioTracks() ?? <MediaStreamTrack>[]) {
      t.enabled = !_muted;
    }
  }

  Future<void> switchCamera() async {
    final tracks = _localStream?.getVideoTracks();
    if (tracks != null && tracks.isNotEmpty) {
      await Helper.switchCamera(tracks.first);
    }
  }

  // -- internals ---------------------------------------------------------------

  Future<void> _setupMedia({required bool video}) async {
    // Runtime permissions first: getUserMedia hard-fails without them.
    final wanted = [Permission.microphone, if (video) Permission.camera];
    final statuses = await wanted.request();
    if (statuses.values.any((s) => !s.isGranted && !s.isLimited)) {
      throw StateError('microphone/camera permission denied');
    }
    await localRenderer.initialize();
    await remoteRenderer.initialize();
    _localStream = await navigator.mediaDevices.getUserMedia({
      'audio': true,
      'video': video ? {'facingMode': 'user'} : false,
    });
    localRenderer.srcObject = _localStream;
  }

  Future<RTCPeerConnection> _createPeer() async {
    final config = await _peerConfig();
    if (_localStream == null) throw const _CallOver();
    final pc = await createPeerConnection(config);
    _pc = pc;
    _remoteDescriptionSet = false;
    for (final track in _localStream?.getTracks() ?? <MediaStreamTrack>[]) {
      await pc.addTrack(track, _localStream!);
    }
    pc.onIceCandidate = (c) {
      final to = peerSub;
      if (to == null || c.candidate == null) return;
      unawaited(_signal(to, {
        'signal': 'ice',
        'candidate': c.candidate,
        'sdpMid': c.sdpMid,
        'sdpMLineIndex': c.sdpMLineIndex,
      }));
    };
    pc.onTrack = (event) {
      if (event.streams.isNotEmpty) {
        remoteRenderer.srcObject = event.streams.first;
      }
    };
    pc.onConnectionState = (state) {
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          phase.value = CallPhase.connected;
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          unawaited(_teardown(CallPhase.failed));
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
          if (phase.value == CallPhase.connected) {
            unawaited(_teardown(CallPhase.ended));
          }
        default:
          break;
      }
    };
    return pc;
  }

  Future<void> _drainPendingIce() async {
    _remoteDescriptionSet = true;
    for (final c in _pendingRemoteIce) {
      await _pc?.addCandidate(c);
    }
    _pendingRemoteIce.clear();
  }

  Future<bool> _signal(String toSub, Map<String, dynamic> body) =>
      _signalTo(toSub, _callId, body);

  Future<bool> _signalTo(
      String toSub, String? callId, Map<String, dynamic> body) async {
    try {
      final connection = await _connections.byPeer(toSub);
      final xPub = connection?.card.x25519Pub;
      if (xPub == null) return false;
      final me = await _profile.buildCard(tinyPhoto: true);
      final envelope = await _codec.sealSigned(
        to: toSub,
        kind: EnvelopeKind.callSignal,
        plain: {'from': me.sub, 'callId': callId, ...body},
        recipientX25519PubB64: xPub,
      );
      return await _transport.send(envelope);
    } catch (e) {
      debugPrint('CallService: signal ${body['signal']} to $toSub failed: $e');
      return false;
    }
  }

  Future<void> _teardown(CallPhase terminal) async {
    phase.value = terminal;
    _pendingOfferSdp = null;
    _pendingRemoteIce.clear();
    _remoteDescriptionSet = false;
    try {
      await _pc?.close();
    } catch (_) {}
    _pc = null;
    for (final t in _localStream?.getTracks() ?? <MediaStreamTrack>[]) {
      try {
        await t.stop();
      } catch (_) {}
    }
    try {
      await _localStream?.dispose();
    } catch (_) {}
    _localStream = null;
    localRenderer.srcObject = null;
    remoteRenderer.srcObject = null;
    _muted = false;
    // Idle after a short beat so the call screen can show "Call ended".
    Timer(const Duration(seconds: 2), () {
      if (phase.value == terminal) {
        phase.value = null;
        peerSub = null;
        _callId = null;
      }
    });
  }
}

/// The call was hung up while it was still being set up.
class _CallOver implements Exception {
  const _CallOver();
}
