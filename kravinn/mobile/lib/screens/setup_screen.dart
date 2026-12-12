import 'package:flutter/material.dart';

import '../theme/typography.dart';
import '../widgets/walkthrough_player.dart';

/// Setup: the narrated walkthrough of connecting Kravinn on the PC to this
/// phone.
class SetupScreen extends StatelessWidget {
  /// Room left at the bottom for the floating tab bar.
  final double bottomInset;

  /// False while another tab is showing, so the video pauses.
  final bool isActive;

  const SetupScreen({super.key, this.bottomInset = 0, this.isActive = true});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          KSpace.margin,
          KSpace.s,
          KSpace.margin,
          bottomInset + KSpace.xl,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Semantics(header: true, child: const Text('Setup', style: KType.largeTitle)),
            const SizedBox(height: KSpace.s),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 360),
              child: const Text(
                'Watch this once. It walks you through connecting Kravinn on '
                'your PC to this phone, step by step.',
                style: KType.body,
              ),
            ),
            const SizedBox(height: KSpace.xl),
            WalkthroughPlayer(active: isActive),
          ],
        ),
      ),
    );
  }
}
