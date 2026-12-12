import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:video_player/video_player.dart';

import '../theme/tokens.dart';
import '../theme/typography.dart';
import 'glass.dart';

/// The narrated setup walkthrough, bundled with the app and never streamed.
const kWalkthroughAsset = 'assets/video/kravinn_setup.mp4';

/// Plays the setup walkthrough inline, with full screen one tap away.
///
/// The video is content; only the controls floating over it use glass. Tap
/// the video to show or hide the controls; they hide on their own while
/// playing. [active] is false while Setup is not the visible tab, and the
/// video pauses then, because the shell keeps every tab alive.
class WalkthroughPlayer extends StatefulWidget {
  final bool active;

  const WalkthroughPlayer({super.key, this.active = true});

  @override
  State<WalkthroughPlayer> createState() => _WalkthroughPlayerState();
}

class _WalkthroughPlayerState extends State<WalkthroughPlayer> {
  VideoPlayerController? _controller;
  bool _failed = false;
  bool _controlsVisible = true;
  Timer? _hideTimer;

  @override
  void initState() {
    super.initState();
    try {
      final controller = VideoPlayerController.asset(kWalkthroughAsset);
      _controller = controller;
      controller.initialize().then((_) {
        if (!mounted) return;
        controller.addListener(_onTick);
        setState(() {});
      }).catchError((Object e) {
        debugPrint('Kravinn: the setup video could not be loaded: $e');
        if (mounted) setState(() => _failed = true);
      });
    } catch (e) {
      debugPrint('Kravinn: the setup video could not be loaded: $e');
      _failed = true;
    }
  }

  @override
  void didUpdateWidget(WalkthroughPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active && (_controller?.value.isPlaying ?? false)) {
      _controller!.pause();
      setState(() => _controlsVisible = true);
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _controller?.removeListener(_onTick);
    _controller?.dispose();
    super.dispose();
  }

  void _onTick() {
    if (!mounted) return;
    final v = _controller!.value;
    // Show the controls again when the video reaches its end.
    if (!v.isPlaying && v.position >= v.duration && !_controlsVisible) {
      _controlsVisible = true;
    }
    setState(() {});
  }

  bool get _ready => !_failed && (_controller?.value.isInitialized ?? false);

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted && (_controller?.value.isPlaying ?? false)) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _togglePlay() {
    if (!_ready) return;
    final c = _controller!;
    if (c.value.isPlaying) {
      c.pause();
      _hideTimer?.cancel();
      setState(() => _controlsVisible = true);
    } else {
      if (c.value.position >= c.value.duration) c.seekTo(Duration.zero);
      c.play();
      _scheduleHide();
    }
  }

  void _toggleControls() {
    if (!_ready) return;
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleHide();
  }

  void _toggleMute() {
    final c = _controller!;
    c.setVolume(c.value.volume > 0 ? 0 : 1);
    _scheduleHide();
  }

  Future<void> _openFullscreen() async {
    if (!_ready) return;
    _hideTimer?.cancel();
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => _FullscreenWalkthrough(controller: _controller!)),
    );
    if (mounted) setState(() => _controlsVisible = true);
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Setup walkthrough video',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: ColoredBox(
          color: const Color(0xFF050506),
          child: AspectRatio(
            aspectRatio: 16 / 9,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (_ready) VideoPlayer(_controller!),
                if (_failed)
                  const Center(
                    child: Padding(
                      padding: EdgeInsets.all(KSpace.xl),
                      child: Text(
                        'The video could not be played on this device.',
                        textAlign: TextAlign.center,
                        style: KType.subheadline,
                      ),
                    ),
                  ),
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _toggleControls,
                ),
                if (_ready)
                  IgnorePointer(
                    ignoring: !_controlsVisible,
                    child: AnimatedOpacity(
                      opacity: _controlsVisible ? 1 : 0,
                      duration: const Duration(milliseconds: 220),
                      child: _Controls(
                        controller: _controller!,
                        onPlay: _togglePlay,
                        onMute: _toggleMute,
                        onFullscreen: _openFullscreen,
                        onScrubStart: () => _hideTimer?.cancel(),
                        onScrubEnd: _scheduleHide,
                      ),
                    ),
                  ),
                // A hairline so the video's edge holds against the background.
                IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(22),
                      border: Border.all(color: const Color(0x1FFFFFFF)),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Play in the middle; progress, time, mute and full screen along the bottom.
class _Controls extends StatelessWidget {
  final VideoPlayerController controller;
  final VoidCallback onPlay;
  final VoidCallback onMute;
  final VoidCallback onFullscreen;
  final VoidCallback onScrubStart;
  final VoidCallback onScrubEnd;

  const _Controls({
    required this.controller,
    required this.onPlay,
    required this.onMute,
    required this.onFullscreen,
    required this.onScrubStart,
    required this.onScrubEnd,
  });

  @override
  Widget build(BuildContext context) {
    final v = controller.value;
    final total = v.duration.inMilliseconds;
    final progress = total == 0 ? 0.0 : (v.position.inMilliseconds / total).clamp(0.0, 1.0);

    return Stack(
      fit: StackFit.expand,
      children: [
        // A soft dark fade at the bottom keeps the controls legible over any frame.
        const IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0x00000000), Color(0x00000000), Color(0x99000000)],
                stops: [0, 0.5, 1],
              ),
            ),
          ),
        ),
        Center(
          child: Semantics(
            button: true,
            label: v.isPlaying ? 'Pause' : 'Play',
            child: GestureDetector(
              onTap: onPlay,
              child: Glass(
                borderRadius: BorderRadius.circular(32),
                child: SizedBox(
                  width: 64,
                  height: 64,
                  child: Icon(
                    v.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    size: 34,
                    color: KTokens.label,
                  ),
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: KSpace.s,
          right: KSpace.xs,
          bottom: KSpace.xs,
          child: Row(
            children: [
              Expanded(
                child: SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 3,
                    activeTrackColor: KTokens.label,
                    inactiveTrackColor: const Color(0x40FFFFFF),
                    thumbColor: KTokens.label,
                    overlayColor: const Color(0x22FFFFFF),
                    thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
                    overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
                  ),
                  child: Slider(
                    value: progress,
                    semanticFormatterCallback: (_) =>
                        '${_format(v.position)} of ${_format(v.duration)}',
                    onChangeStart: (_) => onScrubStart(),
                    onChanged: (x) => controller.seekTo(
                      Duration(milliseconds: (x * total).round()),
                    ),
                    onChangeEnd: (_) => onScrubEnd(),
                  ),
                ),
              ),
              Text(
                '${_format(v.position)} / ${_format(v.duration)}',
                style: KType.tabLabel.copyWith(
                  color: KTokens.label,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              _IconControl(
                icon: v.volume > 0 ? Icons.volume_up_rounded : Icons.volume_off_rounded,
                label: v.volume > 0 ? 'Mute' : 'Unmute',
                onTap: onMute,
              ),
              _IconControl(
                icon: Icons.fullscreen_rounded,
                label: 'Full screen',
                onTap: onFullscreen,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _IconControl extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _IconControl({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 44,
      height: 44,
      child: IconButton(
        onPressed: onTap,
        tooltip: label,
        icon: Icon(icon, size: 22, color: KTokens.label),
      ),
    );
  }
}

String _format(Duration d) {
  final s = d.inSeconds;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// The same controller, landscape and edge to edge.
class _FullscreenWalkthrough extends StatefulWidget {
  final VideoPlayerController controller;

  const _FullscreenWalkthrough({required this.controller});

  @override
  State<_FullscreenWalkthrough> createState() => _FullscreenWalkthroughState();
}

class _FullscreenWalkthroughState extends State<_FullscreenWalkthrough> {
  @override
  void initState() {
    super.initState();
    SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    widget.controller.addListener(_onTick);
    widget.controller.play();
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTick);
    SystemChrome.setPreferredOrientations(DeviceOrientation.values);
    SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    super.dispose();
  }

  void _onTick() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.controller;
    return Scaffold(
      backgroundColor: Colors.black,
      body: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => c.value.isPlaying ? c.pause() : c.play(),
        child: Stack(
          children: [
            Center(
              child: AspectRatio(
                aspectRatio: c.value.aspectRatio,
                child: VideoPlayer(c),
              ),
            ),
            if (!c.value.isPlaying)
              Center(
                child: Glass(
                  borderRadius: BorderRadius.circular(36),
                  child: const SizedBox(
                    width: 72,
                    height: 72,
                    child: Icon(Icons.play_arrow_rounded, size: 38, color: KTokens.label),
                  ),
                ),
              ),
            Positioned(
              top: KSpace.l,
              right: KSpace.l,
              child: _IconControl(
                icon: Icons.fullscreen_exit_rounded,
                label: 'Exit full screen',
                onTap: () => Navigator.of(context).pop(),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
