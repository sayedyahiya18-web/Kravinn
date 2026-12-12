import 'package:flutter/material.dart';

import '../theme/tokens.dart';
import '../theme/typography.dart';
import 'glass.dart';

class TabItem {
  final String label;
  final IconData icon;
  final IconData selectedIcon;

  const TabItem(this.label, this.icon, this.selectedIcon);
}

/// The floating glass tab bar at the bottom of every section.
///
/// Monochrome: the selected tab is marked by a filled icon, a heavier label
/// and a pill behind it, never by color alone. Every tab is at least
/// 56 dp tall and a quarter of the bar wide, above the 48 dp Android minimum.
class GlassTabBar extends StatelessWidget {
  final List<TabItem> items;
  final int selectedIndex;
  final ValueChanged<int> onSelected;

  /// Keys for individual tabs, so something else can find where a tab sits,
  /// such as the first-run spotlight on Setup.
  final Map<int, Key> itemKeys;

  const GlassTabBar({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onSelected,
    this.itemKeys = const {},
  });

  @override
  Widget build(BuildContext context) {
    return Glass(
      borderRadius: BorderRadius.circular(32),
      padding: const EdgeInsets.all(6),
      child: Row(
        children: [
          for (var i = 0; i < items.length; i++)
            Expanded(
              child: _TabButton(
                key: itemKeys[i],
                item: items[i],
                selected: i == selectedIndex,
                onTap: () => onSelected(i),
              ),
            ),
        ],
      ),
    );
  }
}

class _TabButton extends StatelessWidget {
  final TabItem item;
  final bool selected;
  final VoidCallback onTap;

  const _TabButton({
    super.key,
    required this.item,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = selected ? KTokens.label : KTokens.secondaryLabel;

    return Semantics(
      button: true,
      selected: selected,
      label: item.label,
      excludeSemantics: true,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
          constraints: const BoxConstraints(minHeight: 56),
          decoration: BoxDecoration(
            color: selected ? KTokens.glassSelected : Colors.transparent,
            borderRadius: BorderRadius.circular(26),
          ),
          padding: const EdgeInsets.symmetric(vertical: 7),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(selected ? item.selectedIcon : item.icon, size: 24, color: color),
              const SizedBox(height: KSpace.xs),
              Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.fade,
                softWrap: false,
                style: KType.tabLabel.copyWith(
                  color: color,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
