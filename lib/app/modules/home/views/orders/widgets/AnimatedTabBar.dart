import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart';

import '../../../../../theme/app_theme.dart';
import '../../../../../theme/app_typography.dart';

class AnimatedTabBar extends StatefulWidget {
  final TabController tabController;
  const AnimatedTabBar({required this.tabController, super.key});

  @override
  State<AnimatedTabBar> createState() => _AnimatedTabBarState();
}

class _AnimatedTabBarState extends State<AnimatedTabBar> {
  static const _tabs = [
    _TabItem(
      icon: Icons.restaurant_outlined,
      label: 'dine_in',
      color: Colors.orange,
    ),
    _TabItem(
      icon: Icons.delivery_dining_outlined,
      label: 'delivery',
      color: Colors.blue,
    ),
    _TabItem(
      icon: Icons.shopping_bag_outlined,
      label: 'pickup',
      color: AppTheme.primaryGreen,
    ),
    _TabItem(
      icon: Icons.check_circle_outline,
      label: 'paid',
      color: Colors.teal,
    ),
  ];

  @override
  void initState() {
    super.initState();
    widget.tabController.addListener(_onTabChanged);
  }

  void _onTabChanged() {
    if (!widget.tabController.indexIsChanging && mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    widget.tabController.removeListener(_onTabChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final selected = widget.tabController.index;

    return Container(
      height: AppTypography.foodIcon,
      padding: EdgeInsets.symmetric(horizontal: 2.w, vertical: 5.h),
      decoration: BoxDecoration(
        color: AppColors.of(context).bg,
        borderRadius: BorderRadius.circular(14.r),
        border: Border.all(
          color: AppColors.of(context).border.withOpacity(0.15),
          width: 0.5,
        ),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          children: List.generate(widget.tabController.length, (i) {
            final isActive = selected == i;
            final tabColor = _tabs[i].color;

            return Padding(
              padding: EdgeInsets.symmetric(horizontal: 4.w),
              child: GestureDetector(
                onTap: () => widget.tabController.animateTo(i),
                child: AnimatedContainer(
                  padding: EdgeInsets.symmetric(horizontal: 10.w),
                  height: AppTypography.foodIcon,
                  duration: const Duration(milliseconds: 50),
                  curve: Curves.easeInOut,
                  decoration: BoxDecoration(
                    color: isActive ? tabColor : Colors.transparent,
                    borderRadius: BorderRadius.circular(5.r),
                    boxShadow: isActive
                        ? [
                            BoxShadow(
                              color: tabColor.withOpacity(0.35),
                              blurRadius: 8,
                              offset: const Offset(0, 2),
                            ),
                          ]
                        : [],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min, // important
                    children: [
                      Icon(
                        _tabs[i].icon,
                        size: AppTypography.sizeCategory,
                        color: isActive
                            ? Colors.white
                            : AppColors.of(context).subtext,
                      ),
                      SizedBox(width: 4.w),
                      Text(
                        _tabs[i].label.tr,
                        style: AppTypography.button.copyWith(
                          fontWeight: FontWeight.w600,
                          color: isActive
                              ? Colors.white
                              : AppColors.of(context).subtext,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            );
          }),
        ),
      ),
    );
  }
}

class _TabItem {
  final IconData icon;
  final String label;
  final Color color;
  const _TabItem({
    required this.icon,
    required this.label,
    required this.color,
  });
}
