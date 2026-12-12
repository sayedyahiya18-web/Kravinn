import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kravinn/main.dart';
import 'package:kravinn/services/first_run_store.dart';
import 'package:kravinn/widgets/kravinn_lockup.dart';

const _question = 'Hey, first can we look into the setup of Kravinn?';

void main() {
  Future<void> pumpApp(WidgetTester tester, {bool tipSeen = false}) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    FirstRunStore.setupTipSeen = tipSeen;
    await tester.pumpWidget(const KravinnApp(playIntro: false));
    // One frame to lay out the tab bar, one for the spotlight measured from it.
    await tester.pump();
    await tester.pump();
  }

  testWidgets('home shows the brand and the tagline, with four tabs', (tester) async {
    await pumpApp(tester, tipSeen: true);

    expect(find.text('kravinn'), findsOneWidget);
    expect(find.textContaining('Watch your agents'), findsOneWidget);
    for (final tab in ['Home', 'Projects', 'Setup', 'Settings']) {
      expect(find.text(tab), findsOneWidget);
    }
    expect(find.text(_question), findsNothing);
  });

  testWidgets('first run spotlights Setup, and OK opens it', (tester) async {
    await pumpApp(tester);
    expect(find.text(_question), findsOneWidget);
    expect(find.text('OK'), findsOneWidget);
    expect(find.text('Not now'), findsNothing);

    await tester.tap(find.text('OK'));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text(_question), findsNothing);
    // The tab label and the Setup section's large title.
    expect(find.text('Setup'), findsNWidgets(2));
    expect(FirstRunStore.setupTipSeen, isTrue);
  });

  testWidgets('the dimmed screen waits for an answer', (tester) async {
    await pumpApp(tester);

    await tester.tap(find.text('Projects'), warnIfMissed: false);
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text(_question), findsOneWidget);
    expect(find.text('Projects'), findsOneWidget, reason: 'Projects did not open');
  });

  testWidgets('tabs switch sections', (tester) async {
    await pumpApp(tester, tipSeen: true);

    await tester.tap(find.text('Projects'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Projects'), findsNWidgets(2));
  });

  testWidgets('the logo animates on open, then opens onto Home', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    FirstRunStore.setupTipSeen = true;
    await tester.pumpWidget(const KravinnApp());
    await tester.pump();

    // Mid-animation the K is on screen and the intro is running.
    await tester.pump(const Duration(milliseconds: 600));
    expect(launchIntroRunning.value, isTrue);
    expect(find.byType(CustomPaint), findsWidgets);

    // The K zooms past and the intro steps aside, leaving Home.
    await tester.pump(const Duration(milliseconds: 1400));
    expect(launchIntroRunning.value, isFalse);
    expect(find.textContaining('Watch your agents'), findsOneWidget);
  });

  testWidgets('a tap skips the logo animation', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    FirstRunStore.setupTipSeen = true;
    await tester.pumpWidget(const KravinnApp());
    await tester.pump(const Duration(milliseconds: 200));

    // A tap jumps straight to the zoom, which takes 0.6 s.
    await tester.tapAt(const Offset(195, 422));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 400));
    expect(launchIntroRunning.value, isFalse);
  });

  testWidgets('the Setup spotlight waits for the logo to land', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    FirstRunStore.setupTipSeen = false;
    await tester.pumpWidget(const KravinnApp());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(find.text(_question), findsNothing);

    await tester.pump(const Duration(milliseconds: 1500));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text(_question), findsOneWidget);
  });
}
