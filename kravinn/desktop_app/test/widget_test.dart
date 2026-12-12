import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/main.dart';
import 'package:desktop_app/widgets/kravinn_logo_intro.dart';

void main() {
  testWidgets('the app opens on the logo, then hands over', (tester) async {
    // Reduced motion is honoured by finishing at once, which is also what makes
    // this testable without waiting out the real sequence.
    await tester.pumpWidget(
      const MediaQuery(
        data: MediaQueryData(disableAnimations: true),
        child: KravinnDesktopApp(),
      ),
    );

    // The mark is what is on screen first.
    expect(find.byType(KravinnLogoIntro), findsOneWidget);

    // And it does not stay: the intro reports finished and the app appears.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.byType(KravinnLogoIntro), findsNothing);
  });

  testWidgets('the intro plays on its own when motion is allowed', (tester) async {
    await tester.pumpWidget(const KravinnDesktopApp());
    expect(find.byType(KravinnLogoIntro), findsOneWidget);

    // Still on screen part way through, rather than skipped.
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(KravinnLogoIntro), findsOneWidget);

    // Let the controller finish so the test does not end with it running.
    await tester.pump(KravinnLogoIntro.duration);
    await tester.pump(const Duration(milliseconds: 50));
  });
}
