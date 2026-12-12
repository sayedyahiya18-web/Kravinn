import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

/// The "How Kravinn Works" sequence: a laptop, a phone, and nothing above them.
///
/// The last beat is the point of the whole thing. Every diagram of a developer
/// tool has a cloud in the middle; this one shows the space where the cloud
/// would be and leaves it empty, because that is the product. The steps before
/// it exist to earn that moment rather than to decorate it.
///
/// Drawn, not an asset, and monochrome: the light in it is white at low opacity
/// rather than colour, and there are no blur filters.
class HowItWorksAnimation extends StatefulWidget {
  /// Which beat to start on.
  final int initialBeat;

  /// Whether to advance on its own.
  ///
  /// Off holds a single beat still. That is what makes the sequence reviewable
  /// a frame at a time, and it is also the honest behaviour for somebody who
  /// has asked their device to reduce motion — the steps are still readable,
  /// they just do not move unless tapped.
  final bool autoPlay;

  const HowItWorksAnimation({
    Key? key,
    this.initialBeat = 0,
    this.autoPlay = true,
  }) : super(key: key);

  @override
  State<HowItWorksAnimation> createState() => _HowItWorksAnimationState();
}

class _HowItWorksAnimationState extends State<HowItWorksAnimation>
    with SingleTickerProviderStateMixin {
  static const List<_Beat> _beats = [
    _Beat(
      'Your project stays on your machine',
      'You point the desktop app at a folder. It never leaves your computer.',
    ),
    _Beat(
      'It measures your files',
      'It opens them to count lines and read imports. The measurements travel; '
          'the code does not.',
    ),
    _Beat(
      'A code appears on your PC',
      'Carrying your computer’s certificate fingerprint inside it.',
    ),
    _Beat(
      'Your phone scans it',
      'Learning, from the camera, exactly which computer to trust.',
    ),
    _Beat(
      'Your PC asks you to approve',
      'The same number on both screens, so you approve the right device.',
    ),
    _Beat(
      'An encrypted channel opens',
      'Directly between the two devices, over your own network.',
    ),
    _Beat(
      'And nothing else can see it',
      'There is no server in the middle. There is nothing in the middle.',
    ),
  ];

  static const Duration _perBeat = Duration(milliseconds: 3000);

  late final AnimationController _controller;
  late int _beat;

  @override
  void initState() {
    super.initState();
    _beat = widget.initialBeat % _beats.length;
    _controller = AnimationController(vsync: this, duration: _perBeat)
      ..addStatusListener(_advance)
      ..forward();
  }

  void _advance(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    if (!mounted) return;
    // Held on one beat: the drawing finishes and stays there.
    if (!widget.autoPlay) return;
    setState(() => _beat = (_beat + 1) % _beats.length);
    _controller
      ..reset()
      ..forward();
  }

  void _jumpTo(int beat) {
    setState(() => _beat = beat);
    _controller
      ..reset()
      ..forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final beat = _beats[_beat];

    return Column(
      children: [
        // Tapping moves on rather than restarting: somebody reading this wants
        // the next step, not the same one again.
        GestureDetector(
          onTap: () => _jumpTo((_beat + 1) % _beats.length),
          child: AspectRatio(
            aspectRatio: 4 / 3,
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, _) => CustomPaint(
                painter: _WorkflowPainter(
                  beat: _beat,
                  progress: _controller.value,
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 22),

        // The caption is keyed so it cross-fades on each beat instead of the
        // text swapping abruptly under the drawing.
        AnimatedSwitcher(
          duration: const Duration(milliseconds: 420),
          child: Column(
            key: ValueKey(_beat),
            children: [
              Text(
                beat.title,
                textAlign: TextAlign.center,
                style: GoogleFonts.plusJakartaSans(
                  color: Colors.white,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                  height: 1.3,
                  letterSpacing: -0.3,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                beat.detail,
                textAlign: TextAlign.center,
                style: GoogleFonts.plusJakartaSans(
                  color: const Color(0x9EFFFFFF),
                  fontSize: 12.5,
                  height: 1.55,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 18),
        _buildBeatDots(),
      ],
    );
  }

  Widget _buildBeatDots() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < _beats.length; i++)
          GestureDetector(
            onTap: () => _jumpTo(i),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 3.5),
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 300),
                width: i == _beat ? 18 : 5,
                height: 5,
                decoration: BoxDecoration(
                  color: i == _beat
                      ? const Color(0xD9FFFFFF)
                      : const Color(0x33FFFFFF),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _Beat {
  final String title;
  final String detail;
  const _Beat(this.title, this.detail);
}

/// Eased 0..1 for the visible part of a beat, so each one settles before the
/// caption changes rather than running right to the edge.
double _settle(double t) => Curves.easeOutCubic.transform(math.min(1.0, t / 0.7));

class _WorkflowPainter extends CustomPainter {
  final int beat;
  final double progress;

  _WorkflowPainter({required this.beat, required this.progress});

  static const double _designWidth = 320;
  static const double _designHeight = 240;

  // The two devices, in design space.
  static const Rect _laptop = Rect.fromLTWH(22, 96, 116, 74);
  static const Rect _phone = Rect.fromLTWH(238, 84, 54, 98);

  @override
  void paint(Canvas canvas, Size size) {
    final scale =
        math.min(size.width / _designWidth, size.height / _designHeight);
    canvas.save();
    canvas.translate(
      (size.width - _designWidth * scale) / 2,
      (size.height - _designHeight * scale) / 2,
    );
    canvas.scale(scale);

    final t = _settle(progress);

    // The empty space above the devices is drawn first and only on the last
    // beat, so it reads as a reveal rather than as decoration.
    if (beat == 6) _paintAbsentCloud(canvas, t);

    _paintLaptop(canvas);
    if (beat >= 3) _paintPhone(canvas, beat == 3 ? t : 1.0);

    switch (beat) {
      case 0:
        _paintFolder(canvas, t);
        break;
      case 1:
        _paintReading(canvas, t);
        break;
      case 2:
        _paintCode(canvas, t);
        break;
      case 3:
        _paintCode(canvas, 1);
        _paintScanBeam(canvas, t);
        break;
      case 4:
        _paintApproval(canvas, t);
        break;
      case 5:
        _paintChannel(canvas, t, showLock: true);
        break;
      case 6:
        _paintChannel(canvas, 1, showLock: true);
        _paintFlowingData(canvas, t);
        break;
    }

    canvas.restore();
  }

  // --- The two devices ------------------------------------------------------

  void _paintLaptop(Canvas canvas) {
    // Screen.
    canvas.drawRRect(
      RRect.fromRectAndRadius(_laptop, const Radius.circular(6)),
      Paint()..color = const Color(0xFF0A0A0D),
    );
    canvas.drawRRect(
      RRect.fromRectAndRadius(_laptop, const Radius.circular(6)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = const Color(0x40FFFFFF),
    );

    // Base, drawn as a shallow trapezoid so it reads as a laptop and not a box.
    final base = Path()
      ..moveTo(_laptop.left - 10, _laptop.bottom + 9)
      ..lineTo(_laptop.right + 10, _laptop.bottom + 9)
      ..lineTo(_laptop.right - 2, _laptop.bottom + 1)
      ..lineTo(_laptop.left + 2, _laptop.bottom + 1)
      ..close();
    canvas.drawPath(base, Paint()..color = const Color(0xFF13141A));
    canvas.drawPath(
      base,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..color = const Color(0x2EFFFFFF),
    );
  }

  void _paintPhone(Canvas canvas, double appear) {
    if (appear <= 0) return;

    canvas.save();
    // Rises into place rather than appearing.
    canvas.translate(0, 18 * (1 - appear));

    final rect = RRect.fromRectAndRadius(_phone, const Radius.circular(9));
    canvas.drawRRect(
      rect,
      Paint()..color = Color.fromRGBO(10, 10, 13, appear),
    );
    canvas.drawRRect(
      rect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = Color.fromRGBO(255, 255, 255, 0.25 * appear),
    );

    // Speaker slot.
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Rect.fromLTWH(_phone.center.dx - 7, _phone.top + 6, 14, 2.4),
        const Radius.circular(2),
      ),
      Paint()..color = Color.fromRGBO(255, 255, 255, 0.20 * appear),
    );
    canvas.restore();
  }

  // --- Beat 0: the folder ---------------------------------------------------

  void _paintFolder(Canvas canvas, double t) {
    // The folder sits low so the files have room to rise out of it. Fanning
    // them sideways crowded the bezel and read as clutter rather than as a
    // folder being opened.
    final centre = Offset(_laptop.center.dx, _laptop.center.dy + 12);

    final folder = Rect.fromCenter(center: centre, width: 32, height: 22);
    canvas.drawRRect(
      RRect.fromRectAndRadius(folder, const Radius.circular(3)),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.3
        ..color = Color.fromRGBO(255, 255, 255, 0.55),
    );
    // Tab.
    canvas.drawLine(
      Offset(folder.left + 3, folder.top),
      Offset(folder.left + 13, folder.top - 4),
      Paint()
        ..strokeWidth = 1.3
        ..color = Color.fromRGBO(255, 255, 255, 0.55),
    );

    // Files rising out of it, in an arc that stays inside the screen.
    for (var i = 0; i < 5; i++) {
      final delay = i * 0.11;
      final local = ((t - delay) / (1 - delay)).clamp(0.0, 1.0);
      if (local <= 0) continue;

      // An upward fan: up-left, up, up-right.
      final angle = -2.36 + i * 0.4;
      final distance = 24 * Curves.easeOut.transform(local);
      final at = centre +
          Offset(math.cos(angle) * distance, math.sin(angle) * distance - 6);

      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: at, width: 8, height: 10),
          const Radius.circular(1.5),
        ),
        Paint()..color = Color.fromRGBO(255, 255, 255, 0.30 * local),
      );
      // A line of "text" on each, so they read as files rather than tiles.
      canvas.drawLine(
        at + const Offset(-2.4, -1),
        at + const Offset(2.4, -1),
        Paint()
          ..strokeWidth = 0.9
          ..color = Color.fromRGBO(0, 0, 0, 0.55 * local),
      );
    }
  }

  // --- Beat 1: reading names, not contents ---------------------------------

  void _paintReading(Canvas canvas, double t) {
    // Rows of "file name" bars filling in, deliberately never showing text —
    // the point being that names and counts travel, not the code.
    const rows = 5;
    for (var i = 0; i < rows; i++) {
      final y = _laptop.top + 16 + i * 10.5;
      final delay = i * 0.13;
      final local = ((t - delay) / (1 - delay)).clamp(0.0, 1.0);

      // The name.
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(_laptop.left + 14, y, 44 * local, 3.4),
          const Radius.circular(2),
        ),
        Paint()..color = Color.fromRGBO(255, 255, 255, 0.34),
      );
      // The count beside it.
      if (local > 0.6) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(_laptop.right - 34, y, 20, 3.4),
            const Radius.circular(2),
          ),
          Paint()..color = Color.fromRGBO(255, 255, 255, 0.18),
        );
      }
    }

    // A scan line sweeping down them.
    final scanY = _laptop.top + 12 + (_laptop.height - 24) * t;
    canvas.drawLine(
      Offset(_laptop.left + 8, scanY),
      Offset(_laptop.right - 8, scanY),
      Paint()
        ..strokeWidth = 1
        ..shader = const LinearGradient(
          colors: [
            Color(0x00FFFFFF),
            Color(0x8AFFFFFF),
            Color(0x00FFFFFF),
          ],
        ).createShader(
          Rect.fromLTWH(_laptop.left, scanY - 1, _laptop.width, 2),
        ),
    );
  }

  // --- Beats 2 and 3: the code, and scanning it ---------------------------

  void _paintCode(Canvas canvas, double t) {
    final centre = _laptop.center;
    const cells = 5;
    const cell = 6.4;
    const gap = 1.6;
    const span = cells * cell + (cells - 1) * gap;
    final origin = Offset(centre.dx - span / 2, centre.dy - span / 2);

    // A fixed pattern rather than a random one: a QR that reshuffles every
    // frame reads as noise, and this is meant to read as a code.
    const pattern = [
      [1, 1, 1, 0, 1],
      [1, 0, 1, 1, 0],
      [1, 1, 0, 1, 1],
      [0, 1, 1, 0, 1],
      [1, 0, 1, 1, 1],
    ];

    var index = 0;
    for (var r = 0; r < cells; r++) {
      for (var c = 0; c < cells; c++) {
        index++;
        if (pattern[r][c] == 0) continue;
        final delay = (index / (cells * cells)) * 0.7;
        final local = ((t - delay) / (1 - delay)).clamp(0.0, 1.0);
        if (local <= 0) continue;

        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(
              origin.dx + c * (cell + gap),
              origin.dy + r * (cell + gap),
              cell,
              cell,
            ),
            const Radius.circular(1.2),
          ),
          Paint()..color = Color.fromRGBO(255, 255, 255, 0.82 * local),
        );
      }
    }
  }

  void _paintScanBeam(Canvas canvas, double t) {
    // From the phone's camera back to the code: the direction trust travels.
    final from = Offset(_phone.left, _phone.center.dy);
    final to = _laptop.center;
    final head = Offset.lerp(from, to, Curves.easeOut.transform(t))!;

    canvas.drawLine(
      from,
      head,
      Paint()
        ..strokeWidth = 1.2
        ..color = Color.fromRGBO(255, 255, 255, 0.30),
    );
    canvas.drawCircle(
      head,
      2.2,
      Paint()..color = Color.fromRGBO(255, 255, 255, 0.75),
    );
  }

  // --- Beat 4: the matching number -----------------------------------------

  void _paintApproval(Canvas canvas, double t) {
    // The same two digits on both screens. Shown as a shape rather than real
    // digits so it is never mistaken for an actual code.
    void badge(Offset centre, double appear) {
      if (appear <= 0) return;
      final rect = Rect.fromCenter(center: centre, width: 30, height: 20);
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(5)),
        Paint()..color = Color.fromRGBO(255, 255, 255, 0.14 * appear),
      );
      canvas.drawRRect(
        RRect.fromRectAndRadius(rect, const Radius.circular(5)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = Color.fromRGBO(255, 255, 255, 0.45 * appear),
      );
      // Real digits. Blocks standing in for a number were too abstract to
      // read as "the same on both screens", which is the entire point of the
      // beat; the same fixed number on each says it instantly.
      final label = TextPainter(
        text: TextSpan(
          text: '47',
          style: TextStyle(
            color: Color.fromRGBO(255, 255, 255, 0.92 * appear),
            fontSize: 13,
            fontWeight: FontWeight.w700,
            letterSpacing: 1.2,
          ),
        ),
        textDirection: TextDirection.ltr,
      )..layout();
      label.paint(
        canvas,
        centre - Offset(label.width / 2, label.height / 2),
      );
    }

    badge(_laptop.center, math.min(1, t / 0.45));
    // The phone's arrives a beat later, which is what makes them read as a pair
    // being compared rather than two unrelated labels.
    badge(_phone.center, ((t - 0.35) / 0.45).clamp(0.0, 1.0));

    if (t > 0.8) {
      // A tie between them once both are up.
      canvas.drawLine(
        Offset(_laptop.right + 6, _laptop.center.dy),
        Offset(_phone.left - 6, _phone.center.dy),
        Paint()
          ..strokeWidth = 1
          ..color = const Color(0x24FFFFFF),
      );
    }
  }

  // --- Beats 5 and 6: the channel ------------------------------------------

  void _paintChannel(Canvas canvas, double t, {bool showLock = false}) {
    final from = Offset(_laptop.right + 8, _laptop.center.dy);
    final to = Offset(_phone.left - 8, _phone.center.dy);
    final head = Offset.lerp(from, to, Curves.easeInOutCubic.transform(t))!;

    // Two lines, close together: one channel, drawn as something built rather
    // than a single stroke.
    for (final offset in const [-2.0, 2.0]) {
      canvas.drawLine(
        from + Offset(0, offset),
        head + Offset(0, offset),
        Paint()
          ..strokeWidth = 1
          ..color = const Color(0x40FFFFFF),
      );
    }

    if (showLock && t > 0.75) {
      final appear = ((t - 0.75) / 0.25).clamp(0.0, 1.0);
      final centre = Offset((from.dx + to.dx) / 2, from.dy);

      // A padlock: body plus shackle.
      final body = Rect.fromCenter(center: centre + const Offset(0, 2), width: 11, height: 9);
      canvas.drawRRect(
        RRect.fromRectAndRadius(body, const Radius.circular(2)),
        Paint()..color = Color.fromRGBO(255, 255, 255, 0.78 * appear),
      );
      canvas.drawArc(
        Rect.fromCenter(center: centre + const Offset(0, -3.5), width: 8, height: 8),
        math.pi,
        math.pi,
        false,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.6
          ..color = Color.fromRGBO(255, 255, 255, 0.78 * appear),
      );
    }
  }

  void _paintFlowingData(Canvas canvas, double t) {
    final from = Offset(_laptop.right + 8, _laptop.center.dy);
    final to = Offset(_phone.left - 8, _phone.center.dy);

    // Packets moving along the channel, offset so it reads as continuous.
    for (var i = 0; i < 4; i++) {
      final phase = (t * 1.6 + i * 0.25) % 1.0;
      final at = Offset.lerp(from, to, phase)!;
      // Fades in and out at the ends rather than popping.
      final alpha = math.sin(phase * math.pi).clamp(0.0, 1.0);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: at, width: 7, height: 3),
          const Radius.circular(1.5),
        ),
        Paint()..color = Color.fromRGBO(255, 255, 255, 0.7 * alpha),
      );
    }
  }

  /// The space where every other product puts a cloud.
  void _paintAbsentCloud(Canvas canvas, double t) {
    final appear = math.min(1.0, t / 0.6);
    if (appear <= 0) return;

    final centre = Offset(_designWidth / 2, 40);

    // A dashed outline of a cloud, crossed out. Drawing the absence is clearer
    // than leaving the space blank and hoping it is noticed.
    // Unioned into one silhouette. Stroking three separate ovals draws every
    // overlap, which read as a Venn diagram rather than a cloud.
    Path lobe(Offset at, double radius) =>
        Path()..addOval(Rect.fromCircle(center: at, radius: radius));

    var cloud = lobe(centre + const Offset(-20, 3), 13);
    cloud = Path.combine(
        PathOperation.union, cloud, lobe(centre + const Offset(0, -6), 17));
    cloud = Path.combine(
        PathOperation.union, cloud, lobe(centre + const Offset(21, 4), 14));
    // A flat base, the way a cloud is drawn rather than the way one looks.
    cloud = Path.combine(
      PathOperation.union,
      cloud,
      Path()
        ..addRRect(RRect.fromRectAndRadius(
          Rect.fromLTWH(centre.dx - 32, centre.dy + 2, 64, 14),
          const Radius.circular(7),
        )),
    );

    canvas.drawPath(
      cloud,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.2
        ..color = Color.fromRGBO(255, 255, 255, 0.20 * appear),
    );

    // The line through it, drawn last so it reads as a refusal.
    if (t > 0.45) {
      final strike = ((t - 0.45) / 0.4).clamp(0.0, 1.0);
      final start = centre + const Offset(-40, 24);
      final end = centre + const Offset(40, -24);
      canvas.drawLine(
        start,
        Offset.lerp(start, end, strike)!,
        Paint()
          ..strokeWidth = 1.6
          ..strokeCap = StrokeCap.round
          ..color = Color.fromRGBO(255, 255, 255, 0.55 * appear),
      );
    }
  }

  @override
  bool shouldRepaint(_WorkflowPainter old) =>
      old.beat != beat || old.progress != progress;
}
