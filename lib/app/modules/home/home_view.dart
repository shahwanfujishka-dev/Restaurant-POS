import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../data/Device_Roles/device_roles.dart';
import '../../data/models/order_type.dart';
import '../../data/utils/AppState.dart';
import '../../routes/app_pages.dart';
import '../../theme/app_theme.dart';
import '../../theme/theme_controller.dart';
import '../../widgets/custom_drawer.dart';
import '../../widgets/navigation_rail.dart';
import '../cart/controller/cart_controller.dart';
import '../order_type/controller/order_type_controller.dart';
import 'controller/home_controller.dart';
import 'controller/settings_controller.dart';
import 'views/dashoard/widgets/dashboard_widgets/main_content.dart';

class HomeView extends StatefulWidget {
  const HomeView({super.key});

  @override
  State<HomeView> createState() => _HomeViewState();
}

class _HomeViewState extends State<HomeView> {
  final controller = Get.find<HomeController>();
  bool _railCollapsed = false;
  bool? _mobileOrientation;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final mobile = MediaQuery.sizeOf(context).width < 450;
    if (mobile != _mobileOrientation) {
      _mobileOrientation = mobile;
      controller.setOrientation(isMobile: mobile);
    }
  }

  void _toggleLanguage() {
    if (Get.locale?.languageCode == 'ar') {
      Get.updateLocale(const Locale('en', 'US'));
      AppState.setAppLanguage('en');
    } else {
      Get.updateLocale(const Locale('ar', 'AR'));
      AppState.setAppLanguage('ar');
    }
  }

  Future<bool> _onWillPop() async {
    if (controller.selectedIndex.value != 0) {
      controller.changeIndex(0);
      return false;
    }

    final shouldExit = await Get.dialog<bool>(
      AlertDialog(
        title: Text('exit_app'.tr),
        content: Text('exit_confirm_msg'.tr),
        actions: [
          TextButton(
            onPressed: () => Get.back(result: false),
            child: Text('cancel'.tr),
          ),
          ElevatedButton(
            onPressed: () => Get.back(result: true),
            child: Text('exit'.tr),
          ),
        ],
      ),
    );

    return shouldExit ?? false;
  }

  @override
  Widget build(BuildContext context) {
    final orderTypeController = Get.find<OrderTypeController>();
    final colors = AppColors.of(context);

    return LayoutBuilder(
      builder: (context, viewport) {
        final compact = viewport.maxWidth < 600;
        final canExpandRail = viewport.maxWidth >= 1120;
        final expandedRail = canExpandRail && !_railCollapsed;
        final textScaler = MediaQuery.textScalerOf(context);
        final tablet = !compact && viewport.maxWidth < 1120;
        final titleSize = compact || tablet ? 20.0 : 24.0;
        const roleSize = 12.0;
        final toolbarHeight = math.max(
          tablet ? 56.0 : 64.0,
          textScaler.scale(titleSize) + textScaler.scale(roleSize) + 24,
        );
        final statusHeight = math.max(52.0, textScaler.scale(13) + 22);
        final showStatusLabel =
            viewport.maxWidth >= 950 && textScaler.scale(14) <= 19;
        final workspace = AppState.branchName.trim();
        final username = AppState.username;

        return Obx(() {
          final currentType =
              orderTypeController.selectedType.value ?? AppState.orderType;
          final showTables = currentType == OrderType.dineIn;
          final destinations = PosDestination.visible(showTables: showTables);
          final requestedIndex = controller.selectedIndex.value;
          final activeIndex =
              !showTables && requestedIndex == PosDestination.tables.pageIndex
              ? PosDestination.dashboard.pageIndex
              : requestedIndex;
          final activeDestination = PosDestination.values.firstWhere(
            (destination) => destination.pageIndex == activeIndex,
            orElse: () => PosDestination.dashboard,
          );
          final title = activeDestination.label;
          final showCatalog = activeDestination == PosDestination.dashboard;
          final isEditing = Get.find<CartController>().isEditing;
          final mode = _OrderModeControl(
            type: currentType,
            available: AppState.availableOrderTypes,
            onSelected: isEditing
                ? null
                : orderTypeController.selectOrderType,
          );

          final appBar = AppBar(
            toolbarHeight: toolbarHeight,
            backgroundColor: colors.card,
            foregroundColor: colors.text,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            centerTitle: false,
            titleSpacing: compact ? 4 : 22,
            title: Row(
              children: [
                Flexible(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(
                        header: true,
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.titleLarge?.copyWith(
                            color: colors.text,
                            fontSize: titleSize,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      Text(
                        (AppState.isCaptain ? 'role_captain' : 'role_user').tr,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.text,
                          fontSize: roleSize,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
                if (!compact) ...[
                  const SizedBox(width: 14),
                  Flexible(
                    child: _OperationStatus(showLabel: showStatusLabel),
                  ),
                ],
              ],
            ),
            actions: [
              if (compact && activeDestination == PosDestination.dashboard)
                const Padding(
                  padding: EdgeInsetsDirectional.only(end: 8),
                  child: _CartAction(),
                ),
              if (!compact) ...[
                Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(maxWidth: math.min(360.0, viewport.maxWidth * .48)),
                      child: mode,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: (colors.isDark ? 'light_mode' : 'dark_mode').tr,
                  icon: Icon(
                    colors.isDark
                        ? Icons.light_mode_outlined
                        : Icons.dark_mode_outlined,
                  ),
                  onPressed: ThemeController.to.toggleTheme,
                ),
                if (AppState.cmpTaxType == 1)
                  IconButton(
                    tooltip: Get.locale?.languageCode == 'ar'
                        ? 'English'
                        : 'العربية',
                    onPressed: _toggleLanguage,
                    icon: const Icon(Icons.translate_rounded),
                  ),
                const SizedBox(width: 10),
              ],
            ],
            bottom: PreferredSize(
              preferredSize: Size.fromHeight(
                (compact ? statusHeight : 0) +
                    (showCatalog ? CatalogAppBar.height : 0) + 1,
              ),
              child: Column(
                children: [
                  if (compact)
                    SizedBox(
                      height: statusHeight,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Row(
                          children: [
                            const _OperationStatus(showLabel: false),
                            const SizedBox(width: 8),
                            Expanded(child: mode),
                          ],
                        ),
                      ),
                    ),
                  if (showCatalog) const CatalogAppBar(),
                  Divider(height: 1, color: colors.border),
                ],
              ),
            ),
          );

          final scaffold = Scaffold(
            backgroundColor: colors.bg,
            appBar: appBar,
            drawer: compact
                ? AppDrawer(
                    userName: username,
                    onLogout: controller.logout,
                    onSettings: () => Get.toNamed(Routes.SETTINGS),
                    onToggleLanguage: _toggleLanguage,
                    isArabic: Get.locale?.languageCode == 'ar',
                  )
                : null,
            body: IndexedStack(
              index: activeIndex,
              children: [
                for (var index = 0; index < controller.pages.length; index++)
                  TickerMode(
                    enabled: index == activeIndex,
                    child: controller.pages[index],
                  ),
              ],
            ),
            bottomNavigationBar: compact
                ? _PhoneNavigation(
                    destinations: destinations,
                    active: activeDestination,
                    onSelected: controller.changeIndex,
                  )
                : null,
          );
          return WillPopScope(
            onWillPop: _onWillPop,
            child: Row(
              children: [
                if (!compact)
                  PosSidebar(
                    selectedIndex: activeIndex,
                    onItemSelected: controller.changeIndex,
                    onLogout: controller.logout,
                    showTables: showTables,
                    workspaceName: workspace.isEmpty
                        ? 'sync_workspace'.tr
                        : workspace,
                    userName: username,
                    expanded: expandedRail,
                    onToggleExpanded: canExpandRail
                        ? () => setState(() => _railCollapsed = !_railCollapsed)
                        : null,
                  ),
                Expanded(key: const ValueKey('pos-workspace'), child: scaffold),
              ],
            ),
          );
        });
      },
    );
  }
}

class _PhoneNavigation extends StatelessWidget {
  const _PhoneNavigation({
    required this.destinations,
    required this.active,
    required this.onSelected,
  });

  final List<PosDestination> destinations;
  final PosDestination active;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    final width = MediaQuery.sizeOf(context).width;
    final labelOnlyOnSelection =
        width < 380 || MediaQuery.textScalerOf(context).scale(12) > 15;
    final selected = destinations.indexOf(active);

    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: colors.border)),
      ),
      child: NavigationBarTheme(
        data: NavigationBarThemeData(
          labelTextStyle: WidgetStateProperty.resolveWith((states) {
            final selected = states.contains(WidgetState.selected);
            return TextStyle(
              color: selected ? accent : colors.text,
              fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
              fontSize: 11,
            );
          }),
          iconTheme: WidgetStateProperty.resolveWith(
            (states) => IconThemeData(
              color: states.contains(WidgetState.selected)
                  ? accent
                  : colors.subtext,
              size: 22,
            ),
          ),
        ),
        child: NavigationBar(
          height: 67,
          backgroundColor: colors.card,
          surfaceTintColor: Colors.transparent,
          indicatorColor: accent.withValues(alpha: .15),
          animationDuration: _motion(context),
          labelBehavior: labelOnlyOnSelection
              ? NavigationDestinationLabelBehavior.onlyShowSelected
              : NavigationDestinationLabelBehavior.alwaysShow,
          selectedIndex: selected < 0 ? 0 : selected,
          onDestinationSelected: (index) =>
              onSelected(destinations[index].pageIndex),
          destinations: [
            for (final destination in destinations)
              NavigationDestination(
                key: ValueKey(destination),
                icon: Icon(destination.icon),
                selectedIcon: Icon(destination.activeIcon),
                label: destination.label,
                tooltip: destination.label,
              ),
          ],
        ),
      ),
    );
  }
}

class _OrderModeControl extends StatelessWidget {
  const _OrderModeControl({
    required this.type,
    required this.available,
    required this.onSelected,
  });

  final OrderType type;
  final List<OrderType> available;
  final ValueChanged<OrderType>? onSelected;

  @override
  Widget build(BuildContext context) {
    final accent = posNavigationAccent(context);
    final canChange = onSelected != null && available.length > 1;
    if (available.length == 1) {
      return _ToolbarPill(label: type.displayName, icon: _orderIcon(type), color: accent);
    }
    final colors = AppColors.of(context);
    return Material(
      color: colors.bg,
      borderRadius: BorderRadius.circular(12),
      child: Row(
        children: [
          for (final option in available)
            Expanded(
              child: Semantics(
                selected: option == type,
                button: true,
                child: InkWell(
                  key: ValueKey(option),
                  borderRadius: BorderRadius.circular(10),
                  onTap: canChange && option != type
                      ? () => onSelected!(option)
                      : null,
                  child: Ink(
                    height: 48,
                    padding: const EdgeInsets.symmetric(horizontal: 6),
                    decoration: BoxDecoration(
                      color: option == type ? accent.withValues(alpha: .18) : null,
                      borderRadius: BorderRadius.circular(10),
                      border: option == type ? Border.all(color: accent) : null,
                    ),
                    child: Center(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(option.displayName,
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: option == type ? accent : canChange ? colors.text : colors.subtext,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  IconData _orderIcon(OrderType type) => switch (type) {
    OrderType.dineIn => Icons.table_restaurant_outlined,
    OrderType.delivery => Icons.delivery_dining,
    OrderType.pickUp => Icons.shopping_bag_outlined,
  };
}

class _OperationStatus extends StatelessWidget {
  const _OperationStatus({required this.showLabel});

  final bool showLabel;

  @override
  Widget build(BuildContext context) {
    if (!Get.isRegistered<SettingsController>()) return const SizedBox.shrink();

    final settings = Get.find<SettingsController>();
    final theme = Theme.of(context).colorScheme;
    return Obx(() {
      final (key, icon, color) = switch (settings.operationMode.value) {
        OperationMode.online => (
          'online_mode',
          Icons.cloud_outlined,
          posNavigationAccent(context),
        ),
        OperationMode.local
            when settings.isHost && settings.isHubServerRunning.value =>
          ('hub_host', Icons.hub_outlined, posNavigationAccent(context)),
        OperationMode.local
            when !settings.isHost && settings.isHubConnected.value =>
          ('connected', Icons.lan_outlined, posNavigationAccent(context)),
        OperationMode.local => ('offline', Icons.lan_outlined, theme.error),
      };
      final label = key.tr;
      return Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: Semantics(
          liveRegion: true,
          label: label,
          excludeSemantics: true,
          child: AnimatedSwitcher(
            duration: _motion(context),
            child: _ToolbarPill(
              key: ValueKey(key),
              label: label,
              icon: icon,
              color: color,
              iconOnly: !showLabel,
            ),
          ),
        ),
      );
    });
  }
}

class _ToolbarPill extends StatelessWidget {
  const _ToolbarPill({
    super.key,
    required this.label,
    required this.icon,
    required this.color,
    this.iconOnly = false,
  });

  final String label;
  final IconData icon;
  final Color color;
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 34),
      padding: EdgeInsets.symmetric(horizontal: iconOnly ? 8 : 10, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .09),
        border: Border.all(color: color.withValues(alpha: .22)),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 17, color: color),
          if (!iconOnly) ...[
            const SizedBox(width: 7),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _CartAction extends StatelessWidget {
  const _CartAction();

  @override
  Widget build(BuildContext context) {
    final cart = Get.find<CartController>();
    final scheme = Theme.of(context).colorScheme;
    return Obx(() {
      final count = cart.totalItemsCount;
      return IconButton(
        tooltip: count == 0 ? 'cart'.tr : '${'cart'.tr} ($count)',
        onPressed: () => Get.toNamed(Routes.CART),
        icon: Badge(
          isLabelVisible: count > 0,
          backgroundColor: scheme.error,
          textColor: scheme.onError,
          label: Text(count > 99 ? '99+' : '$count'),
          child: const Icon(Icons.shopping_cart_outlined),
        ),
      );
    });
  }
}

Duration _motion(BuildContext context) =>
    MediaQuery.disableAnimationsOf(context)
    ? Duration.zero
    : const Duration(milliseconds: 180);
