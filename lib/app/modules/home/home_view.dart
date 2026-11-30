import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart' hide ScreenType;
import '../../../helper/screen_type.dart';
import '../../data/Device_Roles/device_roles.dart';
import '../../data/models/order_type.dart';
import '../../data/services/sync_service.dart';
import '../../data/utils/AppState.dart';
import '../../routes/app_pages.dart';
import '../../theme/app_theme.dart';
import '../../theme/app_typography.dart';
import '../../theme/theme_controller.dart';
import '../../widgets/custom_drawer.dart';
import '../../widgets/navigation_rail.dart';
import '../cart/controller/cart_controller.dart';
import '../order_type/controller/order_type_controller.dart';
import 'controller/home_controller.dart';
import 'controller/settings_controller.dart';

class HomeView extends GetView<HomeController> {
  const HomeView({super.key});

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
    final cartController = Get.find<CartController>();
    final syncService = Get.find<SyncService>();
    final orderTypeController = Get.find<OrderTypeController>();
    final colors = AppColors.of(context);

    if (ScreenType.isMobile()) {
      controller.setOrientation(isMobile: true);
    } else {
      controller.setOrientation(isMobile: false);
    }
    return Obx(() {
      final currentType =
          orderTypeController.selectedType.value ?? AppState.orderType;
      final showTables = currentType == OrderType.dineIn;

      return WillPopScope(
        onWillPop: _onWillPop,
        child: Scaffold(
          appBar: AppBar(
            backgroundColor: colors.card,
            elevation: 0,
            iconTheme: IconThemeData(color: colors.text),
            title: Row(
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          controller.pageTitle.tr,
                          style: AppTypography.appBarTitle.copyWith(
                            color: colors.text,
                            fontSize: ScreenType.isMobile() ? 16.sp : null,
                          ),
                        ),
                        SizedBox(width: 8.w),
                        _buildStatusBadge(context),
                      ],
                    ),
                    if (ScreenType.isMobile())
                      Container(
                        margin: EdgeInsets.only(top: 2.h),
                        padding: EdgeInsets.symmetric(
                          horizontal: 6.w,
                          vertical: 2.h,
                        ),
                        decoration: BoxDecoration(
                          color: AppTheme.primaryGreen.withOpacity(0.1),
                          borderRadius: BorderRadius.circular(4.r),
                        ),
                        child: Text(
                          currentType.displayName.toUpperCase(),
                          style: TextStyle(
                            fontSize: 9.sp,
                            color: AppTheme.primaryGreen,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
            actions: [
              if (ScreenType.isTabletOrDesktop())
                Padding(
                  padding: EdgeInsets.only(right: 12.w),
                  child: Row(
                    children: [
                      ...AppState.availableOrderTypes.map((type) {
                        final isSelected = currentType == type;
                        return Padding(
                          padding: EdgeInsets.symmetric(horizontal: 2.w),
                          child: InkWell(
                            onTap: () => orderTypeController.selectOrderType(
                              type,
                              navigate: false,
                            ),
                            borderRadius: BorderRadius.circular(4.r),
                            child: Container(
                              padding: EdgeInsets.symmetric(
                                horizontal: 6.w,
                                vertical: 7.h,
                              ),
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? AppTheme.primaryGreen
                                    : AppTheme.primaryGreen.withOpacity(0.1),
                                borderRadius: BorderRadius.circular(4.r),
                              ),
                              child: Text(
                                type.displayName.toUpperCase(),
                                style: TextStyle(
                                  fontSize: 5.sp,
                                  fontWeight: FontWeight.bold,
                                  color: isSelected
                                      ? Colors.white
                                      : AppTheme.primaryGreen,
                                ),
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                      SizedBox(width: 4.w),
                      _buildUsernameDisplay(context, colors),

                      SizedBox(width: 2.w),
                      _buildThemeToggle(context),
                      if (AppState.cmpTaxType == 1)
                        _buildLanguageToggle(context),
                    ],
                  ),
                ),
              if (ScreenType.isMobile() && controller.selectedIndex.value == 0)
                Padding(
                  padding: EdgeInsets.only(right: 8.w),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      IconButton(
                        icon: Icon(Icons.shopping_cart, color: colors.text),
                        onPressed: () {
                          Get.toNamed(Routes.CART);
                        },
                      ),
                      Obx(() {
                        int count = cartController.totalItemsCount;
                        if (count == 0) return const SizedBox.shrink();
                        return Positioned(
                          right: 8,
                          top: 8,
                          child: Container(
                            padding: const EdgeInsets.all(2),
                            decoration: BoxDecoration(
                              color: Colors.red,
                              borderRadius: BorderRadius.circular(10),
                            ),
                            constraints: BoxConstraints(
                              minWidth: 16.w,
                              minHeight: 16.w,
                            ),
                            child: Text(
                              '$count',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 10.sp,
                                fontWeight: FontWeight.bold,
                              ),
                              textAlign: TextAlign.center,
                            ),
                          ),
                        );
                      }),
                    ],
                  ),
                ),
            ],
          ),
          drawer: ScreenType.isMobile()
              ? AppDrawer(
                  userName: AppState.username,
                  onLogout: controller.logout,
                  onSettings: () => Get.toNamed(Routes.SETTINGS),
                  onChangeOrderType: () {
                    Get.toNamed(Routes.ORDER_TYPE);
                  },
                  onToggleLanguage: _toggleLanguage,
                  isArabic: Get.locale?.languageCode == 'ar',
                )
              : null,
          body: Row(
            children: [
              if (ScreenType.isTabletOrDesktop())
                PosSidebar(
                  selectedIndex: controller.selectedIndex.value,
                  onItemSelected: controller.changeIndex,
                  onLogout: controller.logout,
                  showTables: showTables,
                ),
              Expanded(
                child: Container(
                  color: colors.bg,
                  child: IndexedStack(
                    index: controller.selectedIndex.value,
                    children: [
                      for (var index = 0; index < controller.pages.length; index++)
                        TickerMode(
                          enabled: index == controller.selectedIndex.value,
                          child: controller.pages[index],
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          bottomNavigationBar: ScreenType.isMobile()
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(24),
                    child: BackdropFilter(
                      filter: ImageFilter.blur(sigmaX: 20, sigmaY: 20),
                      child: Container(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        decoration: BoxDecoration(
                          color: colors.card.withOpacity(0.6),
                          borderRadius: BorderRadius.circular(24),
                          border: Border.all(
                            color: Colors.white.withOpacity(0.05),
                          ),
                        ),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceAround,
                          children: [
                            _proNavItem(
                              Icons.dashboard,
                              'dashboard'.tr,
                              0,
                              showTables,
                            ),
                            if (showTables)
                              _proNavItem(
                                Icons.table_restaurant,
                                'tables'.tr,
                                1,
                                showTables,
                              ),
                            _proNavItem(
                              Icons.receipt,
                              'orders'.tr,
                              showTables ? 2 : 1,
                              showTables,
                            ),
                            _proNavItem(
                              Icons.print,
                              'printers'.tr,
                              showTables ? 3 : 2,
                              showTables,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                )
              : null,
        ),
      );
    });
  }

  Widget _buildUsernameDisplay(BuildContext context, AppColors colors) {
    final username = AppState.username.toUpperCase();
    final style = TextStyle(
      fontSize: 4.sp,
      fontWeight: FontWeight.w600,
      color: colors.text,
    );

    if (username.length <= 18) {
      return Text(username, style: style);
    }

    return _DigitalUsername(
      username: username,
      style: style.copyWith(
        color: AppTheme.primaryGreen,
        fontFamily: 'monospace',
        letterSpacing: 0.8,
      ),
      width: AppTypography.sizeArea,
    );
  }

  Widget _buildStatusBadge(BuildContext context) {
    if (!Get.isRegistered<SettingsController>()) return const SizedBox.shrink();
    final settings = Get.find<SettingsController>();

    return Obx(() {
      final isOnline = settings.operationMode.value == OperationMode.online;
      final isLocal = settings.operationMode.value == OperationMode.local;

      String key = isOnline ? 'online' : 'local';
      Color badgeColor = isOnline ? AppTheme.primaryGreen : Colors.orange;
      IconData icon = isOnline ? Icons.cloud_done : Icons.lan;
      bool isError = false;

      if (isLocal) {
        if (settings.isHost) {
          key = 'hub_host';
          icon = Icons.hub;
        } else {
          final connected = settings.isHubConnected.value;
          key = connected ? 'connected' : 'offline';
          badgeColor = connected ? AppTheme.primaryGreen : Colors.red;
          icon = connected ? Icons.lan : Icons.lan_outlined;
          isError = !connected;
        }
      }

      return AnimatedContainer(
        duration: const Duration(milliseconds: 400),
        padding: EdgeInsets.symmetric(horizontal: 10.w, vertical: 4.h),
        decoration: BoxDecoration(
          color: badgeColor.withOpacity(0.12),
          borderRadius: BorderRadius.circular(20.r),
          border: Border.all(color: badgeColor.withOpacity(0.4), width: 1.2),
          boxShadow: [
            if (isError || key == 'hub_host')
              BoxShadow(
                color: badgeColor.withOpacity(0.2),
                blurRadius: 8,
                spreadRadius: 1,
              ),
          ],
        ),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 300),
          transitionBuilder: (child, animation) => FadeTransition(
            opacity: animation,
            child: ScaleTransition(scale: animation, child: child),
          ),
          child: Row(
            key: ValueKey(key),
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: ScreenType.isMobile() ? 12.sp : 5.sp,
                color: badgeColor,
              ),
              SizedBox(width: 4.w),
              Text(
                key.tr,
                style: TextStyle(
                  fontSize: ScreenType.isMobile() ? 9.sp : 4.sp,
                  color: badgeColor,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 0.8,
                ),
              ),
            ],
          ),
        ),
      );
    });
  }

  Widget _proNavItem(IconData icon, String label, int index, bool showTables) {
    int getVisibleIndex() {
      int realIndex = controller.selectedIndex.value;
      if (showTables) {
        return realIndex < 4 ? realIndex : 0;
      } else {
        if (realIndex == 0) return 0;
        if (realIndex == 2) return 1;
        if (realIndex == 3) return 2;
        return 0;
      }
    }

    void handleTap(int visibleIndex) {
      if (showTables) {
        controller.changeIndex(visibleIndex);
      } else {
        if (visibleIndex == 0) controller.changeIndex(0);
        if (visibleIndex == 1) controller.changeIndex(2);
        if (visibleIndex == 2) controller.changeIndex(3);
      }
    }

    final isSelected = getVisibleIndex() == index;

    return GestureDetector(
      onTap: () => handleTap(index),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          gradient: isSelected
              ? LinearGradient(
                  colors: [
                    AppTheme.primaryGreen.withOpacity(0.25),
                    AppTheme.primaryGreen.withOpacity(0.1),
                  ],
                )
              : null,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AnimatedScale(
              scale: isSelected ? 1.15 : 1.0,
              duration: const Duration(milliseconds: 200),
              child: Icon(
                icon,
                color: isSelected
                    ? AppTheme.primaryGreen
                    : Colors.grey.shade400,
              ),
            ),
            const SizedBox(height: 4),
            AnimatedOpacity(
              opacity: isSelected ? 1 : 0.6,
              duration: const Duration(milliseconds: 200),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 11,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                  color: isSelected ? AppTheme.primaryGreen : Colors.grey,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildThemeToggle(BuildContext context) {
    return Obx(() {
      final isDark = ThemeController.to.isDark.value;
      final colors = AppColors.of(context);
      return Padding(
        padding: EdgeInsets.symmetric(horizontal: 4.w),
        child: ActionChip(
          avatar: Icon(
            isDark ? Icons.nightlight_round : Icons.wb_sunny_rounded,
            size: 4.sp,
            color: isDark ? Colors.white : Colors.orange,
          ),
          label: Text(isDark ? 'dark_mode'.tr : 'light_mode'.tr),
          backgroundColor: isDark ? AppTheme.accentPurple : colors.textField,
          labelStyle: TextStyle(
            color: isDark ? Colors.white : colors.text,
            fontSize: 3.5.sp,
          ),
          onPressed: ThemeController.to.toggleTheme,
        ),
      );
    });
  }

  Widget _buildLanguageToggle(BuildContext context) {
    bool isArabic = Get.locale?.languageCode == 'ar';
    final colors = AppColors.of(context);
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 2.w),
      child: ActionChip(
        avatar: Icon(
          Icons.translate,
          size: 4.sp,
          color: isArabic ? Colors.white : colors.text,
        ),
        label: Text(isArabic ? 'English' : 'العربية'),
        backgroundColor: isArabic ? AppTheme.primaryGreen : colors.textField,
        labelStyle: TextStyle(
          color: isArabic ? Colors.white : colors.text,
          fontSize: 3.5.sp,
        ),
        onPressed: _toggleLanguage,
      ),
    );
  }
}

class _DigitalUsername extends StatefulWidget {
  const _DigitalUsername({
    required this.username,
    required this.style,
    required this.width,
  });

  final String username;
  final TextStyle style;
  final double width;

  @override
  State<_DigitalUsername> createState() => _DigitalUsernameState();
}

class _DigitalUsernameState extends State<_DigitalUsername> {
  final ScrollController _scrollController = ScrollController();
  bool _isActive = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollUsername());
  }

  Future<void> _scrollUsername() async {
    while (_isActive) {
      await Future<void>.delayed(const Duration(milliseconds: 700));
      if (!_isActive || !_scrollController.hasClients) continue;

      final maxExtent = _scrollController.position.maxScrollExtent;
      if (maxExtent <= 0) continue;

      await _scrollController.animateTo(
        maxExtent,
        duration: Duration(
          milliseconds: (maxExtent * 35).round().clamp(500, 4000).toInt(),
        ),
        curve: Curves.linear,
      );
      if (!_isActive || !_scrollController.hasClients) continue;

      await Future<void>.delayed(const Duration(milliseconds: 500));
      if (_isActive && _scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    }
  }

  @override
  void dispose() {
    _isActive = false;
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: widget.width,
      padding: EdgeInsets.symmetric(horizontal: 5.w, vertical: 3.h),
      decoration: BoxDecoration(
        // color: Colors.black.withOpacity(0.88),
        borderRadius: BorderRadius.circular(4.r),
        border: Border.all(color: AppTheme.primaryGreen.withOpacity(0.55)),
        boxShadow: [
          BoxShadow(
            color: AppTheme.primaryGreen.withOpacity(0.12),
            blurRadius: 5,
          ),
        ],
      ),
      child: ClipRect(
        child: SingleChildScrollView(
          controller: _scrollController,
          scrollDirection: Axis.horizontal,
          physics: const NeverScrollableScrollPhysics(),
          child: Text(
            widget.username,
            maxLines: 1,
            softWrap: false,
            style: widget.style,
          ),
        ),
      ),
    );
  }
}
