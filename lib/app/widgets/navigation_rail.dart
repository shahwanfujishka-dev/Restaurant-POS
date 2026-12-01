import 'package:flutter/material.dart';
import 'package:get/get_utils/src/extensions/internacionalization.dart';

import '../theme/app_theme.dart';

enum PosDestination {
  dashboard(0, 'dashboard', Icons.dashboard_outlined, Icons.dashboard_rounded),
  tables(1, 'tables', Icons.table_restaurant_outlined, Icons.table_restaurant),
  orders(2, 'orders', Icons.receipt_long_outlined, Icons.receipt_long),
  printers(3, 'printers', Icons.print_outlined, Icons.print),
  settings(4, 'settings', Icons.settings_outlined, Icons.settings);

  const PosDestination(
    this.pageIndex,
    this.labelKey,
    this.icon,
    this.activeIcon,
  );

  final int pageIndex;
  final String labelKey;
  final IconData icon;
  final IconData activeIcon;

  String get label => labelKey.tr;

  static List<PosDestination> visible({required bool showTables}) {
    return [
      for (final destination in values)
        if (showTables || destination != tables) destination,
    ];
  }
}

Color posNavigationAccent(BuildContext context) => AppColors.of(context).isDark
    ? const Color(0xFF8BDABC)
    : const Color(0xFF176747);

class PosSidebar extends StatelessWidget {
  const PosSidebar({
    super.key,
    required this.selectedIndex,
    required this.onItemSelected,
    required this.onLogout,
    required this.workspaceName,
    required this.userName,
    required this.expanded,
    this.onToggleExpanded,
    this.showTables = true,
  });

  final int selectedIndex;
  final ValueChanged<int> onItemSelected;
  final VoidCallback onLogout;
  final String workspaceName;
  final String userName;
  final bool expanded;
  final VoidCallback? onToggleExpanded;
  final bool showTables;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final toggleLabel = (expanded ? 'collapse_sidebar' : 'expand_sidebar').tr;

    return SizedBox(
      width: expanded ? 204 : 76,
      child: Material(
        color: colors.card,
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: BorderDirectional(end: BorderSide(color: colors.border)),
          ),
          child: SafeArea(
            child: CustomScrollView(
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(10, 14, 10, 8),
                  sliver: SliverList.list(
                    children: [
                      _SidebarIdentity(
                        icon: Icons.restaurant_rounded,
                        label: workspaceName,
                        expanded: expanded,
                        accent: true,
                      ),
                      if (onToggleExpanded != null)
                        _SidebarItem(
                          label: toggleLabel,
                          icon: Icons.view_sidebar_outlined,
                          expanded: expanded,
                          onPressed: onToggleExpanded!,
                        ),
                      Divider(height: 24, color: colors.border),
                      for (final destination in PosDestination.visible(
                        showTables: showTables,
                      ))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 5),
                          child: _SidebarItem(
                            key: ValueKey(destination),
                            label: destination.label,
                            icon: selectedIndex == destination.pageIndex
                                ? destination.activeIcon
                                : destination.icon,
                            expanded: expanded,
                            selected: selectedIndex == destination.pageIndex,
                            onPressed: () =>
                                onItemSelected(destination.pageIndex),
                          ),
                        ),
                    ],
                  ),
                ),
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 0, 10, 10),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Divider(height: 18, color: colors.border),
                        if (userName.trim().isNotEmpty) ...[
                          _SidebarIdentity(
                            icon: Icons.person_outline_rounded,
                            label: userName,
                            expanded: expanded,
                          ),
                          const SizedBox(height: 4),
                        ],
                        _SidebarItem(
                          label: 'logout'.tr,
                          icon: Icons.logout_rounded,
                          expanded: expanded,
                          onPressed: onLogout,
                          foreground: Theme.of(context).colorScheme.error,
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SidebarIdentity extends StatelessWidget {
  const _SidebarIdentity({
    required this.icon,
    required this.label,
    required this.expanded,
    this.accent = false,
  });

  final IconData icon;
  final String label;
  final bool expanded;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final foreground = accent ? posNavigationAccent(context) : colors.text;
    final mark = DecoratedBox(
      decoration: BoxDecoration(
        color: accent ? foreground.withValues(alpha: .12) : colors.textField,
        borderRadius: BorderRadius.circular(10),
      ),
      child: SizedBox.square(
        dimension: 36,
        child: Icon(icon, size: 19, color: foreground),
      ),
    );

    return Tooltip(
      message: label,
      excludeFromSemantics: expanded,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        child: expanded
            ? Row(
                children: [
                  mark,
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.text,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              )
            : Center(child: mark),
      ),
    );
  }
}

class _SidebarItem extends StatelessWidget {
  const _SidebarItem({
    super.key,
    required this.label,
    required this.icon,
    required this.expanded,
    required this.onPressed,
    this.selected,
    this.foreground,
  });

  final String label;
  final IconData icon;
  final bool expanded;
  final bool? selected;
  final VoidCallback onPressed;
  final Color? foreground;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    final active = selected ?? false;
    final color = foreground ?? (active ? accent : colors.subtext);
    final radius = BorderRadius.circular(10);
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);

    return Tooltip(
      message: label,
      excludeFromSemantics: true,
      child: Semantics(
        label: expanded ? null : label,
        selected: selected,
        button: true,
        child: AnimatedContainer(
          duration: duration,
          decoration: BoxDecoration(
            color: active ? accent.withValues(alpha: .12) : Colors.transparent,
            borderRadius: radius,
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onPressed,
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 48),
                child: Stack(
                  alignment: AlignmentDirectional.centerStart,
                  children: [
                    AnimatedOpacity(
                      opacity: active ? 1 : 0,
                      duration: duration,
                      child: Container(
                        width: 3,
                        height: 20,
                        decoration: BoxDecoration(
                          color: accent,
                          borderRadius: BorderRadius.circular(4),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 10,
                      ),
                      child: expanded
                          ? Row(
                              children: [
                                Icon(icon, size: 21, color: color),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Text(
                                    label,
                                    style: TextStyle(
                                      color: active
                                          ? accent
                                          : foreground ?? colors.text,
                                      fontSize: 14,
                                      fontWeight: active
                                          ? FontWeight.w700
                                          : FontWeight.w500,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          : SizedBox(
                              width: double.infinity,
                              child: Icon(icon, size: 22, color: color),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
