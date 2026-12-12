import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:kravinn/screens/home_screen.dart';
import 'package:kravinn/widgets/how_it_works_animation.dart';
import 'package:kravinn/widgets/about_kravinn.dart';

void main() {
  setUp(() => GoogleFonts.config.allowRuntimeFetching = false);

  Future<void> pump(WidgetTester tester, Widget child, {Size? size}) async {
    tester.view.physicalSize = size ?? const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(backgroundColor: Colors.black, body: child),
    ));
    await tester.pump(const Duration(milliseconds: 1200));
  }

  testWidgets('every beat draws without overflowing', (tester) async {
    // Seven beats, each held still and checked on its own. An overflow in one
    // of them would otherwise only appear while the sequence happened to be on
    // that step.
    for (var beat = 0; beat < 7; beat++) {
      await pump(
        tester,
        HowItWorksAnimation(initialBeat: beat, autoPlay: false),
      );
      expect(tester.takeException(), isNull, reason: 'beat $beat overflowed');
    }
  });

  testWidgets('it says the thing the product is about', (tester) async {
    // The last beat carries the whole argument. If this caption goes missing the
    // sequence has become a decoration.
    await pump(
      tester,
      const HowItWorksAnimation(initialBeat: 6, autoPlay: false),
    );

    expect(find.text('And nothing else can see it'), findsOneWidget);
    expect(find.textContaining('no server in the middle'), findsOneWidget);
  });

  testWidgets('tapping moves to the next beat', (tester) async {
    await pump(
      tester,
      const HowItWorksAnimation(initialBeat: 0, autoPlay: false),
    );
    expect(find.text('Your project stays on your machine'), findsOneWidget);

    // The drawing, specifically. CustomPaint appears elsewhere in a Scaffold,
    // so tapping the first one hit something that was not this widget.
    await tester.tap(find.descendant(
      of: find.byType(HowItWorksAnimation),
      matching: find.byType(AspectRatio),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 900));

    expect(find.text('Your project stays on your machine'), findsNothing);
    expect(find.text('It measures your files'), findsOneWidget);
  });

  testWidgets('held still, it does not advance on its own', (tester) async {
    // What somebody who has asked for reduced motion should get.
    await pump(
      tester,
      const HowItWorksAnimation(initialBeat: 3, autoPlay: false),
    );
    await tester.pump(const Duration(seconds: 12));

    expect(find.text('Your phone scans it'), findsOneWidget);
  });

  testWidgets('the home screen shows it under its own heading', (tester) async {
    // The heading sat above nothing until now, so this pins the two together.
    await pump(tester, const HomeScreen());

    expect(find.text('About Kravinn'), findsOneWidget);
    expect(find.byType(AboutKravinn), findsOneWidget);
    // The animation is still there, as the middle chapter.
    expect(find.byType(HowItWorksAnimation), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
