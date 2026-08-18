import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../../../core/domain/models.dart';
import '../../../../core/services/app_services.dart';
import '../../../../core/services/call_service.dart';
import '../../../../core/widgets/peer_avatar.dart';

/// Voice or video call screen — REAL WebRTC (DESIGN_SPEC §10).
///
/// Media flows peer-to-peer (SRTP, STUN-assisted); signalling rides the E2E
/// envelope relay, so the peer rings live over MQTT. Outgoing calls start in
/// [initState]; incoming ones present Accept / Decline until answered.
class CallScreen extends StatefulWidget {
  const CallScreen({
    super.key,
    required this.name,
    required this.peerSub,
    this.card,
    required this.isVideo,
    this.incoming = false,
  });

  final String name;
  final String peerSub;
  final ProfileCard? card;
  final bool isVideo;

  /// True when this screen presents a ringing incoming call.
  final bool incoming;

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  CallService get _calls => AppServices.I.calls;

  bool _speakerOn = false;
  Duration _elapsed = Duration.zero;
  Timer? _timer;
  bool _popped = false;

  @override
  void initState() {
    super.initState();
    _calls.phase.addListener(_onPhase);
    if (!widget.incoming) {
      unawaited(() async {
        final ok =
            await _calls.startCall(widget.peerSub, video: widget.isVideo);
        if (!ok && mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text("Couldn't reach them — try again in a moment."),
          ));
          _popOnce();
        }
      }());
    }
    // Video calls default to speaker.
    if (widget.isVideo) {
      _speakerOn = true;
      Helper.setSpeakerphoneOn(true);
    }
  }

  void _onPhase() {
    final phase = _calls.phase.value;
    if (!mounted) return;
    setState(() {});
    switch (phase) {
      case CallPhase.connected:
        _timer ??= Timer.periodic(const Duration(seconds: 1), (_) {
          if (mounted) setState(() => _elapsed += const Duration(seconds: 1));
        });
      case CallPhase.ended:
      case CallPhase.failed:
      case null:
        _timer?.cancel();
        _timer = null;
        // Give "Call ended" a beat, then leave.
        Timer(const Duration(milliseconds: 900), _popOnce);
      default:
        break;
    }
  }

  void _popOnce() {
    if (_popped || !mounted) return;
    _popped = true;
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _calls.phase.removeListener(_onPhase);
    _timer?.cancel();
    super.dispose();
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  String get _statusLine => switch (_calls.phase.value) {
        CallPhase.ringing => 'Calling…',
        CallPhase.incoming =>
          widget.isVideo ? 'Incoming video call' : 'Incoming call',
        CallPhase.connecting => 'Connecting…',
        CallPhase.connected => _fmt(_elapsed),
        CallPhase.failed => "Couldn't connect",
        CallPhase.ended || null => 'Call ended',
      };

  @override
  Widget build(BuildContext context) {
    final phase = _calls.phase.value;
    final live = phase == CallPhase.connected;
    final showVideo = widget.isVideo && live;

    return Scaffold(
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          children: [
            // Stage: remote video full-bleed when live, else the voice
            // gradient with the peer avatar.
            Positioned.fill(
              child: showVideo
                  ? RTCVideoView(
                      _calls.remoteRenderer,
                      objectFit:
                          RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    )
                  : Container(
                      decoration: const BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Color(0xFF2A0A0B),
                            Color(0xFF7A1417),
                            Color(0xFFB81B20),
                          ],
                        ),
                      ),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (widget.card != null)
                              PeerAvatar(card: widget.card!, size: 120)
                            else
                              CircleAvatar(
                                radius: 60,
                                backgroundColor: Colors.white24,
                                child: Text(
                                  widget.name.isEmpty
                                      ? '?'
                                      : widget.name[0].toUpperCase(),
                                  style: const TextStyle(
                                      fontSize: 42, color: Colors.white),
                                ),
                              ),
                            const SizedBox(height: 20),
                            Text(widget.name,
                                style: const TextStyle(
                                    fontSize: 26,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white)),
                          ],
                        ),
                      ),
                    ),
            ),

            // Self-preview PIP while video is live.
            if (showVideo)
              Positioned(
                right: 16,
                top: 16,
                width: 110,
                height: 160,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(14),
                  child: RTCVideoView(
                    _calls.localRenderer,
                    mirror: true,
                    objectFit:
                        RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  ),
                ),
              ),

            // Status line.
            Positioned(
              top: 12,
              left: 0,
              right: 0,
              child: Column(
                children: [
                  if (showVideo)
                    Text(widget.name,
                        style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.w700,
                            color: Colors.white)),
                  Text(
                    _statusLine,
                    style: TextStyle(
                      fontSize: 14,
                      color: Colors.white.withValues(alpha: 0.85),
                    ),
                  ),
                ],
              ),
            ),

            // Controls.
            Positioned(
              left: 0,
              right: 0,
              bottom: 28,
              child: phase == CallPhase.incoming
                  ? _IncomingControls(
                      onAccept: () => _calls.accept(),
                      onDecline: () async {
                        await _calls.reject();
                      },
                    )
                  : _LiveControls(
                      muted: _calls.muted,
                      speakerOn: _speakerOn,
                      isVideo: widget.isVideo,
                      onMute: () => setState(_calls.toggleMute),
                      onSpeaker: () {
                        setState(() => _speakerOn = !_speakerOn);
                        Helper.setSpeakerphoneOn(_speakerOn);
                      },
                      onFlipCamera: () => _calls.switchCamera(),
                      onEnd: () async {
                        await _calls.hangUp();
                        _popOnce();
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

class _IncomingControls extends StatelessWidget {
  const _IncomingControls({required this.onAccept, required this.onDecline});

  final VoidCallback onAccept;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _RoundButton(
          color: const Color(0xFFB81B20),
          icon: Icons.call_end_rounded,
          label: 'Decline',
          onTap: onDecline,
        ),
        _RoundButton(
          color: const Color(0xFF1D6E4A),
          icon: Icons.call_rounded,
          label: 'Accept',
          onTap: onAccept,
        ),
      ],
    );
  }
}

class _LiveControls extends StatelessWidget {
  const _LiveControls({
    required this.muted,
    required this.speakerOn,
    required this.isVideo,
    required this.onMute,
    required this.onSpeaker,
    required this.onFlipCamera,
    required this.onEnd,
  });

  final bool muted;
  final bool speakerOn;
  final bool isVideo;
  final VoidCallback onMute;
  final VoidCallback onSpeaker;
  final VoidCallback onFlipCamera;
  final VoidCallback onEnd;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        _RoundButton(
          color: Colors.white.withValues(alpha: muted ? 0.9 : 0.25),
          iconColor: muted ? Colors.black : Colors.white,
          icon: muted ? Icons.mic_off_rounded : Icons.mic_rounded,
          label: 'Mute',
          onTap: onMute,
        ),
        if (isVideo)
          _RoundButton(
            color: Colors.white.withValues(alpha: 0.25),
            icon: Icons.cameraswitch_rounded,
            label: 'Flip',
            onTap: onFlipCamera,
          )
        else
          _RoundButton(
            color: Colors.white.withValues(alpha: speakerOn ? 0.9 : 0.25),
            iconColor: speakerOn ? Colors.black : Colors.white,
            icon: Icons.volume_up_rounded,
            label: 'Speaker',
            onTap: onSpeaker,
          ),
        _RoundButton(
          color: const Color(0xFFB81B20),
          icon: Icons.call_end_rounded,
          label: 'End',
          onTap: onEnd,
        ),
      ],
    );
  }
}

class _RoundButton extends StatelessWidget {
  const _RoundButton({
    required this.color,
    required this.icon,
    required this.label,
    required this.onTap,
    this.iconColor = Colors.white,
  });

  final Color color;
  final IconData icon;
  final Color iconColor;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Material(
          color: color,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 66,
              height: 66,
              child: Icon(icon, color: iconColor, size: 30),
            ),
          ),
        ),
        const SizedBox(height: 6),
        Text(label,
            style: TextStyle(
                fontSize: 12, color: Colors.white.withValues(alpha: 0.85))),
      ],
    );
  }
}
