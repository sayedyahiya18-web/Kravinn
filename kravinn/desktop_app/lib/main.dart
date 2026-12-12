import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'theme/app_theme.dart';
import 'screens/desktop_home_screen.dart';
import 'widgets/kravinn_logo_intro.dart';

void main() {
  // Everything runs inside one guarded zone so that no error anywhere can end
  // the process.
  //
  // Microsoft Store certification failed the package under 10.1.2.10 with "the
  // product crashes in response to user input", reproduced by selecting a
  // folder. The app had no error handling of any kind above the widget tree:
  // an exception thrown from a timer, an unawaited future or a build ended the
  // run with nothing written down. The three handlers below mean a failure
  // shows up as a line in the log and, at worst, one screen that explains
  // itself — never a window that disappears.
  runZonedGuarded(() {
    WidgetsFlutterBinding.ensureInitialized();

    // Errors Flutter catches itself: build, layout, paint, gesture callbacks.
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      _report('widget', details.exception, details.stack);
    };

    // Errors that reach the engine from outside the framework, which is where
    // an unawaited future or a timer callback lands.
    PlatformDispatcher.instance.onError = (error, stack) {
      _report('platform', error, stack);
      return true;
    };

    // A widget that fails to build shows this instead of the red diagnostic
    // panel. A tester who sees a red screen files the same report as one who
    // sees the window vanish.
    ErrorWidget.builder = (details) {
      _report('build', details.exception, details.stack);
      return const _RecoveredScreen();
    };

    // The fonts are bundled in assets/google_fonts, so there is nothing to
    // fetch. Turning fetching off is what makes that a guarantee rather than an
    // optimisation: with it on, a missing or misnamed file would silently send a
    // request to Google, which is the one thing this app must never do.
    GoogleFonts.config.allowRuntimeFetching = false;

    runApp(const KravinnDesktopApp());
  }, (error, stack) {
    _report('zone', error, stack);
  });
}

/// Writes a failure down without ending the run.
///
/// Nothing is sent anywhere and nothing is written to the project: the same
/// rule that governs the rest of the app governs its crash reporting.
void _report(String source, Object error, StackTrace? stack) {
  debugPrint('[KRAVINN] unhandled error ($source): $error');
  if (stack != null) debugPrint(stack.toString());
}

class KravinnDesktopApp extends StatelessWidget {
  const KravinnDesktopApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Kravinn',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.darkTheme,
      home: const _LaunchGate(),
    );
  }
}

/// Shown in place of a widget that could not build.
///
/// It says what happened and what to do, in the app's own colours, rather than
/// leaving a tester looking at a red panel of stack frames.
class _RecoveredScreen extends StatelessWidget {
  const _RecoveredScreen();

  @override
  Widget build(BuildContext context) {
    return const ColoredBox(
      color: Color(0xFF09090C),
      child: Center(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Text(
            'Something on this screen could not be drawn.\n'
            'The app is still running — reopen the folder to try again.',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Color(0xC4FFFFFF),
              fontSize: 13,
              height: 1.6,
            ),
          ),
        ),
      ),
    );
  }
}

/// Plays the logo once, then shows the app.
///
/// The desktop app starts a TLS server and scans a project on launch, so there
/// is real work happening behind this rather than a delay added for effect.
class _LaunchGate extends StatefulWidget {
  const _LaunchGate();

  @override
  State<_LaunchGate> createState() => _LaunchGateState();
}

class _LaunchGateState extends State<_LaunchGate> {
  bool _introDone = false;

  @override
  Widget build(BuildContext context) {
    if (_introDone) return const DesktopHomeScreen();

    return Scaffold(
      backgroundColor: const Color(0xFF09090C),
      body: Center(
        child: KravinnLogoIntro(
          size: 168,
          onFinished: () {
            if (mounted) setState(() => _introDone = true);
          },
        ),
      ),
    );
  }
}
