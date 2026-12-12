import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import '../theme/typography.dart';
import 'glass.dart';

/// First-run spotlight on the Setup tab.
///
/// Everything dims except the Setup tab, which stays lit inside a ring, and a
/// card above it asks to start with Setup. OK opens Setup, and the spotlight
/// is not shown again.
class SetupSpotlight extends StatelessWidget {
  /// The Setup tab's rectangle, in this widget's coordinates.
  final Rect target;

  /// 0 to 1, the ring's gentle pulse.
  final double pulse;

  final VoidCallback onOk;

  const SetupSpotlight({
    super.key,
    required this.target,
    required this.pulse,
    required this.onOk,
  });

  @override
  Widget build(BuildContext context) {
    final hole = target.inflate(5);
    final screen = MediaQuery.sizeOf(context);

    return Semantics(
      scopesRoute: true,
      namesRoute: true,
      explicitChildNodes: true,
      label: 'Setup',
      child: Stack(
        children: [
          // The dim layer. It swallows taps so the screen behind waits for an
          // answer; the lit Setup tab itself still works.
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {},
              child: CustomPaint(painter: _ScrimPainter(hole: hole, pulse: pulse)),
            ),
          ),
          Positioned.fromRect(
            rect: hole,
            child: Semantics(
              button: true,
              label: 'Open Setup',
              child: GestureDetector(behavior: HitTestBehavior.opaque, onTap: onOk),
            ),
          ),
          Positioned(
            left: 16,
            right: 16,
            bottom: screen.height - hole.top + 18,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: _Card(onOk: onOk),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  final VoidCallback onOk;

  const _Card({required this.onOk});

  @override
  Widget build(BuildContext context) {
    return Glass(
      borderRadius: BorderRadius.circular(28),
      padding: const EdgeInsets.fromLTRB(KSpace.margin, KSpace.margin, KSpace.margin, KSpace.l),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            header: true,
            liveRegion: true,
            child: const Text(
              'Hey, first can we look into the setup of Kravinn?',
              style: KType.title3,
            ),
          ),
          const SizedBox(height: KSpace.l),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: onOk,
              style: FilledButton.styleFrom(
                backgroundColor: KTokens.label,
                foregroundColor: KTokens.background,
                minimumSize: const Size.fromHeight(50),
                shape: const StadiumBorder(),
                textStyle: KType.headline,
              ),
              child: const Text('OK'),
            ),
          ),
        ],
      ),
    );
  }
}

class _ScrimPainter extends CustomPainter {
  final Rect hole;
  final double pulse;

  _ScrimPainter({required this.hole, required this.pulse});

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(hole, const Radius.circular(28));
    final dim = Path.combine(
      PathOperation.difference,
      Path()..addRect(Offset.zero & size),
      Path()..addRRect(rrect),
    );
    canvas.drawPath(dim, Paint()..color = const Color(0xB3000000));
    canvas.drawRRect(
      rrect,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..color = KTokens.label.withOpacity(0.6 + 0.4 * pulse),
    );
  }

  @override
  bool shouldRepaint(_ScrimPainter old) => old.hole != hole || old.pulse != pulse;
}
