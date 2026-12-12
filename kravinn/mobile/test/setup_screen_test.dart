import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kravinn/screens/setup_screen.dart';
import 'package:kravinn/widgets/walkthrough_player.dart';

void main() {
  testWidgets('Setup shows its title and the walkthrough player', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: Scaffold(body: SetupScreen())));
    await tester.pump();

    expect(find.text('Setup'), findsOneWidget);
    expect(find.byType(WalkthroughPlayer), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('the walkthrough video is bundled, declared, and has a sound track', () {
    final video = File(kWalkthroughAsset);
    expect(video.existsSync(), isTrue);
    expect(File('pubspec.yaml').readAsStringSync(), contains(kWalkthroughAsset));
    // An MP4 with audio carries an "mp4a" sample entry for the AAC track.
    final bytes = video.readAsBytesSync();
    expect(String.fromCharCodes(bytes).contains('mp4a'), isTrue);
  });
}
