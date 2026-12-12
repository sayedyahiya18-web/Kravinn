import 'package:flutter/material.dart';

import 'screens/home_screen.dart';
import 'screens/section_screen.dart';
import 'screens/setup_screen.dart';
import 'services/first_run_store.dart';
import 'theme/tokens.dart';
import 'widgets/glass_tab_bar.dart';
import 'widgets/kravinn_lockup.dart';
import 'widgets/setup_spotlight.dart';

const _tabs = [
  TabItem('Home', Icons.home_outlined, Icons.home_rounded),
  TabItem('Projects', Icons.folder_outlined, Icons.folder_rounded),
  TabItem('Setup', Icons.build_circle_outlined, Icons.build_circle_rounded),
  TabItem('Settings', Icons.settings_outlined, Icons.settings_rounded),
];

const _setupIndex = 2;

/// The four sections behind a floating glass tab bar. Each section keeps its
/// state while another is showing.
class AppShell extends StatefulWidget {
  const AppShell({super.key});

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with SingleTickerProviderStateMixin {
  int _index = 0;
  bool _showSetupTip = !FirstRunStore.setupTipSeen;
  final _stackKey = GlobalKey();
  final _setupTabKey = GlobalKey();
  Rect? _setupRect;
  late final AnimationController _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  static const _barSideMargin = 16.0;
  static const _barHeight = 68.0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // The pulse is decoration; the ring and the card carry the meaning, so
    // with Reduce Motion the ring simply stays still.
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    if (_showSetupTip && !reduceMotion) {
      if (!_pulse.isAnimating) _pulse.repeat(reverse: true);
    } else {
      _pulse.stop();
      _pulse.value = 1;
    }
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  void _select(int index) {
    setState(() => _index = index);
    if (index == _setupIndex && _showSetupTip) _dismissTip();
  }

  void _dismissTip() {
    _pulse.stop();
    setState(() => _showSetupTip = false);
    FirstRunStore.markSetupTipSeen();
  }

  /// Where the Setup tab sits, measured after layout so the spotlight's
  /// cut-out matches it at any text size or screen width.
  void _measureSetupTab() {
    final tab = _setupTabKey.currentContext?.findRenderObject() as RenderBox?;
    final stack = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (tab == null || stack == null || !tab.hasSize) return;
    final rect = tab.localToGlobal(Offset.zero, ancestor: stack) & tab.size;
    if (rect != _setupRect && mounted) setState(() => _setupRect = rect);
  }

  @override
  Widget build(BuildContext context) {
    if (_showSetupTip) WidgetsBinding.instance.addPostFrameCallback((_) => _measureSetupTab());
    final bottomSafe = MediaQuery.paddingOf(context).bottom;
    final barBottom = bottomSafe + 12;
    final contentInset = barBottom + _barHeight;

    return Scaffold(
      backgroundColor: KTokens.background,
      body: LayoutBuilder(
        builder: (context, constraints) {
          return Stack(
            key: _stackKey,
            children: [
              // A faint dot field in the content layer, on every tab, so the
              // glass always has texture to blur.
              const Positioned.fill(
                child: IgnorePointer(child: CustomPaint(painter: _DotField())),
              ),
              IndexedStack(
                index: _index,
                children: [
                  HomeScreen(bottomInset: contentInset),
                  const SectionScreen(title: 'Projects'),
                  SetupScreen(
                    bottomInset: contentInset,
                    isActive: _index == _setupIndex,
                  ),
                  const SectionScreen(title: 'Settings'),
                ],
              ),

              // Scroll edge effect: content fades out where it meets the bar
              // instead of colliding with it.
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                height: contentInset + 28,
                child: IgnorePointer(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [KTokens.background.withOpacity(0), KTokens.background.withOpacity(0.3)],
                      ),
                    ),
                  ),
                ),
              ),

              Positioned(
                left: _barSideMargin,
                right: _barSideMargin,
                bottom: barBottom,
                child: GlassTabBar(
                  items: _tabs,
                  selectedIndex: _index,
                  onSelected: _select,
                  itemKeys: {_setupIndex: _setupTabKey},
                ),
              ),

              // Waits for the launch intro to land, then fades in.
              if (_showSetupTip && _setupRect != null)
                Positioned.fill(
                  child: ValueListenableBuilder<bool>(
                    valueListenable: launchIntroRunning,
                    builder: (context, introRunning, _) {
                      if (introRunning) return const SizedBox.shrink();
                      return TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: 1),
                        duration: MediaQuery.disableAnimationsOf(context)
                            ? Duration.zero
                            : const Duration(milliseconds: 350),
                        curve: Curves.easeOut,
                        builder: (context, fade, child) => Opacity(opacity: fade, child: child),
                        child: AnimatedBuilder(
                          animation: _pulse,
                          builder: (context, _) => SetupSpotlight(
                            target: _setupRect!,
                            pulse: Curves.easeInOut.transform(_pulse.value),
                            onOk: () => _select(_setupIndex),
                          ),
                        ),
                      );
                    },
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _DotField extends CustomPainter {
  const _DotField();

  @override
  void paint(Canvas canvas, Size size) {
    const spacing = 26.0;
    final paint = Paint()..color = const Color(0x14FFFFFF);
    for (var y = spacing / 2; y < size.height; y += spacing) {
      for (var x = spacing / 2; x < size.width; x += spacing) {
        canvas.drawCircle(Offset(x, y), 1, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DotField oldDelegate) => false;
}
