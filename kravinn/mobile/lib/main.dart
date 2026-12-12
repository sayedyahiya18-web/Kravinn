import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_shell.dart';
import 'services/first_run_store.dart';
import 'theme/tokens.dart';
import 'widgets/launch_intro.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await FirstRunStore.load();
  // Draw behind the system bars so content runs edge to edge under the glass.
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  runApp(const KravinnApp());
}

class KravinnApp extends StatelessWidget {
  /// The logo animation on open. Tests switch it off to start on Home.
  final bool playIntro;

  const KravinnApp({super.key, this.playIntro = true});

  @override
  Widget build(BuildContext context) {
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: const SystemUiOverlayStyle(
        statusBarColor: Colors.transparent,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: Colors.transparent,
        systemNavigationBarIconBrightness: Brightness.light,
      ),
      child: MaterialApp(
        title: 'Kravinn',
        debugShowCheckedModeBanner: false,
        // Dark only, by decision: the app does not follow the system's light
        // appearance.
        themeMode: ThemeMode.dark,
        darkTheme: ThemeData(
          brightness: Brightness.dark,
          useMaterial3: true,
          fontFamily: 'Inter',
          scaffoldBackgroundColor: KTokens.background,
          colorScheme: ColorScheme.fromSeed(
            seedColor: KTokens.label,
            brightness: Brightness.dark,
            surface: KTokens.background,
            onSurface: KTokens.label,
          ),
          splashFactory: NoSplash.splashFactory,
          highlightColor: Colors.transparent,
        ),
        home: playIntro ? const LaunchIntro(child: AppShell()) : const AppShell(),
      ),
    );
  }
}
