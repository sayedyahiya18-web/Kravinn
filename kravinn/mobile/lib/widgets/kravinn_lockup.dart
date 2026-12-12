import 'package:flutter/material.dart';

import '../theme/tokens.dart';

/// True while the launch intro is on screen. The first-run Setup spotlight
/// waits for it to finish.
final launchIntroRunning = ValueNotifier<bool>(false);

/// The original Kravinn logo: the K artwork and the lowercase "kravinn"
/// wordmark in Space Grotesk, shaded silver from top to bottom.
class KravinnLockup extends StatelessWidget {
  /// 0 to 1: how much of the wordmark is shown, revealed left to right.
  final double wordmark;

  const KravinnLockup({super.key, this.wordmark = 1});

  static const markHeight = 26.0;
  static const gap = 6.0;

  /// The K artwork is 915 by 1024.
  static const markWidth = markHeight * 915 / 1024;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Image.asset('assets/brand/kravinn-k.png', height: markHeight),
        const SizedBox(width: gap),
        ClipRect(
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: wordmark,
            child: Opacity(
              opacity: wordmark,
              child: ShaderMask(
                blendMode: BlendMode.srcIn,
                shaderCallback: (bounds) => const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFFFFFFFF), Color(0xFFE2E8F0), Color(0xFF94A3B8)],
                  stops: [0.0, 0.5, 1.0],
                ).createShader(bounds),
                child: const Text(
                  'kravinn',
                  style: TextStyle(
                    fontFamily: kWordmarkFont,
                    fontSize: 21,
                    height: 1,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -0.04 * 21,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
