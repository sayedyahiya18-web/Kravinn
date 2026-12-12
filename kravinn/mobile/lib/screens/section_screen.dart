import 'package:flutter/material.dart';

import '../theme/typography.dart';

/// A tab with nothing in it yet: its large title only, so people always know
/// which section they are in. The title sits where Home's brand bar sits, so
/// switching tabs does not make the top of the screen jump.
class SectionScreen extends StatelessWidget {
  final String title;

  const SectionScreen({super.key, required this.title});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(KSpace.margin, KSpace.s, KSpace.margin, 0),
        child: Align(
          alignment: Alignment.topLeft,
          child: Semantics(
            header: true,
            child: Text(title, style: KType.largeTitle),
          ),
        ),
      ),
    );
  }
}
