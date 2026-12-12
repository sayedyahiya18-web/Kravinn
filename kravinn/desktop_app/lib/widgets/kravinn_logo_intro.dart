import 'package:flutter/material.dart';

/// The Kravinn K assembling itself, shown while the app opens.
///
/// The mark is the real artwork — `assets/brand/kravinn-k.png`, generated from
/// `brand/kravinn-k-source.png` — revealed a stroke at a time rather than
/// redrawn. Redrawing it would mean approximating the logo in code, and an
/// approximation of a logo is a different logo.
///
/// Three strokes, in the order a hand would make them: the stem draws downward
/// from its rounded cap, then the arm sweeps out to the top right, then the leg
/// to the bottom right. Each is a clip over the same image, so what appears is
/// always exactly the artwork.
///
/// Monochrome, no blur filters, no glow. The only motion is the reveal and a
/// small settle at the end.
class KravinnLogoIntro extends StatefulWidget {
  const KravinnLogoIntro({
    super.key,
    required this.onFinished,
    this.size = 132,
  });

  /// Called once the sequence has played and faded.
  final VoidCallback onFinished;

  /// Height of the mark. It is taller than it is wide.
  final double size;

  /// How long the whole sequence takes, before the fade out.
  static const Duration duration = Duration(milliseconds: 1750);

  @override
  State<KravinnLogoIntro> createState() => _KravinnLogoIntroState();
}

class _KravinnLogoIntroState extends State<KravinnLogoIntro>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: KravinnLogoIntro.duration,
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed) _handOver();
      });

    // Started in didChangeDependencies, where the reduced-motion setting can
    // be read.
  }

  bool _started = false;
  bool _handedOver = false;

  /// Tells the parent the sequence is done, once, and never during a build.
  ///
  /// Jumping the controller straight to its end — which is what reduced motion
  /// does — fires the completed listener synchronously, inside
  /// didChangeDependencies. Calling back from there rebuilds an ancestor while
  /// it is still building, which throws.
  void _handOver() {
    if (_handedOver) return;
    _handedOver = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onFinished();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;

    // Somebody who has asked the system to stop animations should see the mark,
    // not a splash they have to wait through.
    if (MediaQuery.maybeOf(context)?.disableAnimations ?? false) {
      // Setting the value fires the completed listener, which hands over.
      _controller.value = 1.0;
      return;
    }

    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  /// Eased progress of one beat within the whole sequence.
  double _beat(double start, double end) {
    final span = (end - start).clamp(0.0001, 1.0);
    final raw = ((_controller.value - start) / span).clamp(0.0, 1.0);
    return Curves.easeOutCubic.transform(raw);
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, _) {
        final stem = _beat(0.00, 0.42);
        final arm = _beat(0.26, 0.68);
        final leg = _beat(0.44, 0.88);

        // A small settle, so it arrives rather than stops.
        final settle = Curves.easeOutCubic.transform(
          (_controller.value / 0.9).clamp(0.0, 1.0),
        );
        final scale = 0.94 + 0.06 * settle;

        // The whole mark fades away at the very end, handing over to the app.
        final fade = 1.0 - Curves.easeIn.transform(
          ((_controller.value - 0.9) / 0.1).clamp(0.0, 1.0),
        );

        return Opacity(
          opacity: fade,
          child: Transform.scale(
            scale: scale,
            child: SizedBox(
              height: widget.size,
              width: widget.size * KravinnMark.aspectRatio,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  _stroke(KravinnMark.stemClip(stem)),
                  _stroke(KravinnMark.armClip(arm)),
                  _stroke(KravinnMark.legClip(leg)),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _stroke(CustomClipper<Rect> clipper) => ClipRect(
        clipper: clipper,
        child: const KravinnMark(),
      );
}

/// The Kravinn K, as supplied.
///
/// A bitmap rather than a painter on purpose: the logo is the logo, and drawing
/// it from geometry copied by eye produced something that was nearly it, which
/// is worse than useless for a brand mark.
class KravinnMark extends StatelessWidget {
  const KravinnMark({super.key, this.height});

  final double? height;

  /// Width divided by height. Measured from the artwork: 445 x 497.
  static const double aspectRatio = 445 / 497;

  /// Where the stem ends, as a fraction of the mark's width. The stem never
  /// reaches further right than this, including its chiselled foot.
  static const double stemRight = 0.288;

  /// The empty wedge between the arm and the leg, as a fraction of height. A
  /// clip boundary drawn here crosses nothing.
  static const double wedge = 0.50;

  static CustomClipper<Rect> stemClip(double progress) =>
      _RevealClipper(Rect.fromLTRB(0, 0, stemRight, progress));

  static CustomClipper<Rect> armClip(double progress) => _RevealClipper(
        Rect.fromLTRB(
          stemRight,
          0,
          stemRight + (1 - stemRight) * progress,
          wedge,
        ),
      );

  static CustomClipper<Rect> legClip(double progress) => _RevealClipper(
        Rect.fromLTRB(
          stemRight,
          wedge,
          stemRight + (1 - stemRight) * progress,
          1,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final image = Image.asset(
      'assets/brand/kravinn-k.png',
      fit: BoxFit.contain,
      filterQuality: FilterQuality.high,
    );

    if (height == null) return image;
    return SizedBox(
      height: height,
      width: height! * aspectRatio,
      child: image,
    );
  }
}

/// Clips to a rectangle given in fractions of the child's size.
class _RevealClipper extends CustomClipper<Rect> {
  const _RevealClipper(this.fraction);

  final Rect fraction;

  @override
  Rect getClip(Size size) => Rect.fromLTRB(
        fraction.left * size.width,
        fraction.top * size.height,
        fraction.right * size.width,
        fraction.bottom * size.height,
      );

  @override
  bool shouldReclip(_RevealClipper oldClipper) =>
      oldClipper.fraction != fraction;
}
