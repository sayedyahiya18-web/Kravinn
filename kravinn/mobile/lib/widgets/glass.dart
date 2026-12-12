import 'dart:ui';

import 'package:flutter/material.dart';

import '../theme/tokens.dart';

/// The glass material for the floating functional layer: the tab bar and the
/// first-run card. Never used in content.
///
/// A light blur with a saturation lift so what is behind stays visible, an
/// almost clear base, a sheen that falls off from the top, and an edge that
/// catches light: brightest along the top, fading down the sides. With
/// Increase Contrast on it becomes an opaque surface with a solid border, the
/// closest Flutter has to Reduce Transparency.
class Glass extends StatelessWidget {
  final Widget child;
  final BorderRadius borderRadius;
  final EdgeInsetsGeometry padding;

  const Glass({
    super.key,
    required this.child,
    required this.borderRadius,
    this.padding = EdgeInsets.zero,
  });

  // Saturation 1.4, so what sits beneath the glass stays alive through the blur.
  static const _saturate = ColorFilter.matrix(<double>[
    1.2848, -0.2571, -0.0277, 0, 0,
    -0.0852, 1.1149, -0.0297, 0, 0,
    -0.0852, -0.2571, 1.3423, 0, 0,
    0, 0, 0, 1, 0,
  ]);

  @override
  Widget build(BuildContext context) {
    final highContrast = MediaQuery.highContrastOf(context);

    if (highContrast) {
      return DecoratedBox(
        decoration: BoxDecoration(
          color: KTokens.opaqueBar,
          borderRadius: borderRadius,
          border: Border.all(color: KTokens.secondaryLabel, width: 1.5),
        ),
        child: Padding(padding: padding, child: child),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: borderRadius,
        boxShadow: const [
          BoxShadow(color: Color(0x59000000), blurRadius: 28, offset: Offset(0, 10)),
        ],
      ),
      child: ClipRRect(
        borderRadius: borderRadius,
        child: BackdropFilter(
          filter: ImageFilter.compose(
            outer: ImageFilter.blur(sigmaX: 12, sigmaY: 12),
            inner: _saturate,
          ),
          child: CustomPaint(
            foregroundPainter: _GlassEdge(borderRadius),
            child: DecoratedBox(
              decoration: const BoxDecoration(
                color: KTokens.glassBase,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [KTokens.glassSheenTop, KTokens.glassSheenBottom],
                  stops: [0.0, 0.6],
                ),
              ),
              child: Padding(padding: padding, child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// The light-catching rim: a hairline brightest at the top, plus a soft inner
/// highlight just under the top edge.
class _GlassEdge extends CustomPainter {
  final BorderRadius radius;

  _GlassEdge(this.radius);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = radius.toRRect(rect).deflate(0.5);

    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [KTokens.glassEdgeTop, KTokens.glassEdgeBottom],
        ).createShader(rect),
    );

    canvas.save();
    canvas.clipRRect(rrect);
    canvas.drawRect(
      Rect.fromLTWH(0, 0, size.width, size.height * 0.5),
      Paint()
        ..shader = const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [KTokens.glassHighlight, Color(0x00FFFFFF)],
        ).createShader(Rect.fromLTWH(0, 0, size.width, size.height * 0.5)),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_GlassEdge old) => old.radius != radius;
}
