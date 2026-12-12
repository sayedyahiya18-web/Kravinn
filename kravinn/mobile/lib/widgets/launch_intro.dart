import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import 'kravinn_lockup.dart';

/// The logo animation that plays as the app opens, over the first screen.
///
/// The K comes into focus at the centre and a highlight crosses the metal. It
/// draws back a touch, then zooms toward the viewer. As it grows the silver
/// gives way to a window in the shape of the K, and the app shows through it
/// until the K is larger than the screen and the app is all that is left.
///
/// About 1.75 seconds. A tap skips to the zoom, and with Reduce Motion the
/// cover simply fades.
class LaunchIntro extends StatefulWidget {
  /// The first screen, drawn underneath from the start.
  final Widget child;

  const LaunchIntro({super.key, required this.child});

  @override
  State<LaunchIntro> createState() => _LaunchIntroState();
}

class _LaunchIntroState extends State<LaunchIntro> with SingleTickerProviderStateMixin {
  static const _total = 1750.0; // ms
  static const _zoomStart = 1150.0;
  static const _asset = 'assets/brand/kravinn-k.png';

  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1750),
  );
  bool _done = false;
  bool _reduceMotion = false;
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    launchIntroRunning.value = true;
    _c.addStatusListener((s) {
      if (s == AnimationStatus.completed) _finish();
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _start());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = MediaQuery.disableAnimationsOf(context);
  }

  Future<void> _start() async {
    if (!mounted) return;
    // The window is cut with the decoded artwork, so it has to be in memory
    // before the first frame. Never wait more than half a second for it.
    // Pre-cache first (the same path Image.asset uses), then read the decoded
    // image from the cache. Give up after a second and just fade.
    _image = await precacheImage(const AssetImage(_asset), context)
        .then((_) => _decode())
        .timeout(const Duration(seconds: 1), onTimeout: () => null);
    if (!mounted) return;
    if (_reduceMotion || _image == null) {
      _c.value = (_total - 300) / _total;
      _c.animateTo(1, duration: const Duration(milliseconds: 300));
      return;
    }
    _c.forward();
  }

  Future<ui.Image?> _decode() {
    final completer = Completer<ui.Image?>();
    final stream = const AssetImage(_asset).resolve(createLocalImageConfiguration(context));
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        if (!completer.isCompleted) completer.complete(info.image);
        stream.removeListener(listener);
      },
      onError: (_, __) {
        if (!completer.isCompleted) completer.complete(null);
        stream.removeListener(listener);
      },
    );
    stream.addListener(listener);
    return completer.future;
  }

  void _skip() {
    const zoom = _zoomStart / _total;
    if (_c.value < zoom) {
      _c.value = zoom;
      _c.forward();
    } else {
      _c.value = 1;
    }
  }

  void _finish() {
    if (_done) return;
    launchIntroRunning.value = false;
    if (mounted) setState(() => _done = true);
  }

  @override
  void dispose() {
    _c.dispose();
    if (!_done) launchIntroRunning.value = false;
    super.dispose();
  }

  static double _seg(double t, double a, double b) => ((t - a) / (b - a)).clamp(0.0, 1.0);

  @override
  Widget build(BuildContext context) {
    if (_done) return widget.child;

    return AnimatedBuilder(
      animation: _c,
      child: widget.child,
      builder: (context, app) {
        final t = _c.value * _total;
        final zoom = _seg(t, _zoomStart, _total);
        // The app settles from slightly forward as the K passes over it.
        final appScale = 1.06 - 0.06 * Curves.easeOutCubic.transform(zoom);

        return Stack(
          children: [
            const Positioned.fill(child: ColoredBox(color: KTokens.background)),
            Transform.scale(scale: appScale, child: app),
            Positioned.fill(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _skip,
                child: Semantics(
                  label: 'Kravinn',
                  child: CustomPaint(painter: _ZoomPainter(image: _image, t: t)),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _ZoomPainter extends CustomPainter {
  final ui.Image? image;
  final double t; // ms

  _ZoomPainter({required this.image, required this.t});

  static const _markHeight = 112.0;

  /// A point inside the stem's metal, as a fraction of the artwork. The zoom
  /// is centred here, so the screen ends up inside solid metal: once the K is
  /// larger than the screen, the window covers everything.
  static const _focus = Offset(0.16, 0.48);

  static double _seg(double t, double a, double b) => ((t - a) / (b - a)).clamp(0.0, 1.0);

  @override
  void paint(Canvas canvas, Size size) {
    final img = image;
    final full = Offset.zero & size;

    // The cover fades in its last moments, in case any edge of it remains.
    final coverAlpha = 1 - _seg(t, 1650, 1750);
    if (img == null) {
      canvas.drawRect(full, Paint()..color = KTokens.background.withOpacity(coverAlpha));
      return;
    }

    // In: fade, a slight grow, the blur clears.
    final markIn = Curves.easeOutCubic.transform(_seg(t, 0, 650));
    final blur = 9 * (1 - markIn);
    // A small draw-back before the zoom, like a breath in.
    final anticipation = 1 - 0.08 * Curves.easeInOutSine.transform(_seg(t, 950, _LaunchIntroState._zoomStart));
    // The zoom itself grows geometrically, so it reads as constant speed
    // toward the viewer rather than a sudden jump at the end.
    final z = Curves.easeInCubic.transform(_seg(t, _LaunchIntroState._zoomStart, 1700));
    final zoomScale = math.pow(90, z).toDouble();
    final scale = (0.9 + 0.1 * markIn) * anticipation * zoomScale;

    final w = _markHeight * img.width / img.height;
    final centre = Offset(size.width / 2, size.height / 2);
    // Before the zoom the K is centred; during it, the focus point slides to
    // the centre of the screen so the zoom heads straight into the stem.
    final restLeft = centre - Offset(w / 2, _markHeight / 2);
    final focusAtRest = restLeft + Offset(_focus.dx * w, _focus.dy * _markHeight);
    final pivot = Offset.lerp(focusAtRest, centre, Curves.easeInOut.transform(z))!;
    final rect = Rect.fromLTWH(
      pivot.dx - (focusAtRest.dx - restLeft.dx) * scale,
      pivot.dy - (focusAtRest.dy - restLeft.dy) * scale,
      w * scale,
      _markHeight * scale,
    );
    final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());

    // The cover, with the K cut out of it once the zoom begins.
    final window = _seg(t, _LaunchIntroState._zoomStart, _LaunchIntroState._zoomStart + 120);
    canvas.saveLayer(full, Paint()..color = Color.fromRGBO(0, 0, 0, coverAlpha));
    canvas.drawRect(full, Paint()..color = KTokens.background);
    if (window > 0) {
      canvas.drawImageRect(
        img,
        src,
        rect,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..blendMode = BlendMode.dstOut
          ..color = Color.fromRGBO(0, 0, 0, window),
      );
    }
    canvas.restore();

    // The silver K on top, giving way to the window as the zoom starts.
    // It stays bright through most of the zoom, so a big silver K visibly
    // rushes toward the viewer before it turns into the window.
    final silver = markIn * (1 - Curves.easeInCubic.transform(_seg(t, _LaunchIntroState._zoomStart, _LaunchIntroState._zoomStart + 420)));
    if (silver > 0) {
      final paint = Paint()
        ..filterQuality = FilterQuality.medium
        ..color = Color.fromRGBO(255, 255, 255, silver);
      if (blur > 0.05) paint.imageFilter = ui.ImageFilter.blur(sigmaX: blur, sigmaY: blur);
      canvas.saveLayer(rect.inflate(30), Paint());
      canvas.drawImageRect(img, src, rect, paint);

      // One highlight across the metal, kept inside the K.
      final sweep = Curves.easeInOutSine.transform(_seg(t, 300, 950));
      if (sweep > 0 && sweep < 1) {
        final x = rect.left - rect.width + rect.width * 3 * sweep;
        canvas.drawRect(
          rect,
          Paint()
            ..blendMode = BlendMode.srcATop
            ..shader = ui.Gradient.linear(
              Offset(x - rect.width * 0.35, rect.top),
              Offset(x + rect.width * 0.35, rect.bottom),
              const [Color(0x00FFFFFF), Color(0xBFFFFFFF), Color(0x00FFFFFF)],
              const [0.0, 0.5, 1.0],
            ),
        );
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_ZoomPainter old) => old.t != t || old.image != image;
}
