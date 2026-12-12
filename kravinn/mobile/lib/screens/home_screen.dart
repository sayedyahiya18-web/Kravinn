import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import '../theme/typography.dart';
import '../widgets/kravinn_lockup.dart';

/// Home: the brand top-left and what Kravinn is, in one line.
///
/// Spacing on the 8-point grid: a 52 pt brand bar like a navigation bar, a
/// 40 pt pause, then the hero and its supporting line 12 pt apart, all on the
/// 20 pt side margin.
class HomeScreen extends StatelessWidget {
  /// Room left at the bottom for the floating tab bar.
  final double bottomInset;

  const HomeScreen({super.key, this.bottomInset = 0});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          KSpace.margin,
          0,
          KSpace.margin,
          bottomInset + KSpace.xl,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const SizedBox(height: 52, child: Align(alignment: Alignment.centerLeft, child: _Brand())),
            const SizedBox(height: 64),
            // The hero and its second line share one rhythm: a statement in
            // white, then the rest of the thought in grey. Same family, same
            // pattern, one step smaller, so they read as one voice.
            Semantics(
              header: true,
              child: const Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: 'Watch your agents,\n'),
                    TextSpan(
                      text: 'from anywhere.',
                      style: TextStyle(color: KTokens.secondaryLabel),
                    ),
                  ],
                ),
                style: KType.hero,
              ),
            ),
            const SizedBox(height: KSpace.m),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 330),
              child: const Text.rich(
                TextSpan(
                  children: [
                    TextSpan(
                      text: 'Every change they make, ',
                      style: TextStyle(color: KTokens.label),
                    ),
                    TextSpan(
                      text: 'live on your phone, straight from your PC. '
                          'No server in the middle.',
                    ),
                  ],
                ),
                style: KType.heroSubtitle,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Home's brand bar: the original Kravinn lockup.
class _Brand extends StatelessWidget {
  const _Brand();

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Kravinn',
      excludeSemantics: true,
      child: const KravinnLockup(),
    );
  }
}
