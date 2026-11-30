import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get.dart' hide ScreenType;

import '../../../../../../../helper/screen_type.dart';
import '../../../../../../data/models/order_type.dart';
import '../../../../../../data/utils/AppState.dart';
import '../../../../../../theme/app_theme.dart';
import '../../../../../../theme/app_typography.dart';
import '../../../../../cart/controller/cart_controller.dart';
import '../../../../../order_type/controller/order_type_controller.dart';
import '../../../../controller/dashboard_controller.dart';
import '../../../../controller/home_controller.dart';
import '../../models/dashboard_models.dart';
import 'category_chip.dart';
import 'category_shimmer.dart';
import 'food_items_grid.dart';

class MainContent extends GetView<DashboardController> {
  const MainContent({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Scaffold(
      backgroundColor: colors.bg,
      body: Stack(
        children: [
          ScreenType.isMobile()
              ? _buildMobileLayout(context)
              : _buildTabletLayout(context),

          Obx(
            () => controller.showLocalError.value
                ? Positioned(
                    bottom: AppTypography.sizeText,
                    left: AppTypography.sizeText,
                    right: AppTypography.sizeText,
                    child: Material(
                      color: Colors.transparent,
                      child: TweenAnimationBuilder<double>(
                        duration: const Duration(milliseconds: 300),
                        tween: Tween(begin: 0.0, end: 1.0),
                        builder: (context, value, child) {
                          return Opacity(
                            opacity: value,
                            child: Transform.translate(
                              offset: Offset(0, 20 * (1 - value)),
                              child: child,
                            ),
                          );
                        },
                        child: Container(
                          padding: EdgeInsets.symmetric(
                            horizontal: 8.w,
                            vertical: 6.h,
                          ),
                          decoration: BoxDecoration(
                            color: colors.isDark
                                ? Colors.red.shade900
                                : Colors.red.shade700,
                            borderRadius: BorderRadius.circular(12.r),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.3),
                                blurRadius: 10,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Row(
                            children: [
                              Icon(
                                Icons.warning_amber_rounded,
                                color: Colors.white,
                                size: AppTypography.sizeText,
                              ),
                              SizedBox(width: 6.w),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      controller.localErrorTitle.value.tr,
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold,
                                        fontSize: AppTypography.sizeText,
                                      ),
                                    ),
                                    Text(
                                      controller.localErrorMessage.value.tr,
                                      style: TextStyle(
                                        color: Colors.white.withValues(alpha: 0.9),
                                        fontSize: AppTypography.sizeText,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              IconButton(
                                icon: Icon(
                                  Icons.close,
                                  color: Colors.white,
                                  size: AppTypography.sizeText,
                                ),
                                onPressed: () =>
                                    controller.showLocalError.value = false,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),

          Obx(
            () => controller.isLoadingDetails.value
                ? Container(
                    color: Colors.black.withValues(alpha: 0.3),
                    child: const Center(child: CircularProgressIndicator()),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }

  Widget _buildMobileLayout(BuildContext context) {
    final cartController = Get.find<CartController>();
    final orderTypeController = Get.find<OrderTypeController>();
    final colors = AppColors.of(context);
    return Column(
      children: [
        Obx(() {
          final currentType =
              orderTypeController.selectedType.value ?? AppState.orderType;
          final isDineIn = currentType == OrderType.dineIn;
          final isEditing = cartController.isEditing;

          // Only show this bar if it's Dine In (and a table is selected) or if we are Editing an order
          if (!isDineIn && !isEditing) return const SizedBox.shrink();
          if (isDineIn && !cartController.hasSelectedTable && !isEditing)
            return const SizedBox.shrink();

          return GestureDetector(
            onTap: () {
              if (isDineIn) {
                Get.find<HomeController>().changeIndex(1);
              }
            },
            child: Container(
              width: double.infinity,
              padding: EdgeInsets.symmetric(vertical: 8.h, horizontal: 16.w),
              decoration: BoxDecoration(
                color: isEditing
                    ? Colors.blue.withValues(alpha: 0.1)
                    : AppTheme.primaryGreen.withValues(alpha: 0.1),
                border: Border(
                  bottom: BorderSide(
                    color: isEditing
                        ? Colors.blue.withValues(alpha: 0.2)
                        : AppTheme.primaryGreen.withValues(alpha: 0.2),
                  ),
                ),
              ),
              child: Row(
                children: [
                  Icon(
                    isDineIn
                        ? Icons.table_restaurant
                        : Icons.shopping_bag_outlined,
                    color: isEditing ? Colors.blue : AppTheme.primaryGreen,
                    size: 22.sp,
                  ),
                  SizedBox(width: 12.w),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            if (isEditing)
                              Container(
                                padding: EdgeInsets.symmetric(
                                  horizontal: 6.w,
                                  vertical: 2.h,
                                ),
                                margin: EdgeInsets.only(right: 8.w),
                                decoration: BoxDecoration(
                                  color: Colors.blue,
                                  borderRadius: BorderRadius.circular(4.r),
                                ),
                                child: Text(
                                  'editing_order'.trParams({
                                    'id': cartController.editingInvNo.value,
                                  }),
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontSize: 8.sp,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            if (isDineIn) ...[
                              if (cartController.selectedAreaName.value.trim().isNotEmpty)
                                Text(
                                  "(${cartController.selectedAreaName.value})",
                                  style: AppTypography.cardSubtitle.copyWith(
                                    fontWeight: FontWeight.bold,
                                    color: isEditing
                                        ? Colors.blue
                                        : AppTheme.primaryGreen,
                                    fontSize: 10.sp,
                                  ),
                                ),
                              Text(
                                ' - ${cartController.selectedTableName.value}',
                                style: AppTypography.cardSubtitle.copyWith(
                                  fontWeight: FontWeight.bold,
                                  color: isEditing
                                      ? Colors.blue
                                      : AppTheme.primaryGreen,
                                ),
                              ),
                            ] else if (!isEditing)
                              Text(
                                currentType.displayName.toUpperCase(),
                                style: AppTypography.cardSubtitle.copyWith(
                                  fontWeight: FontWeight.bold,
                                  color: AppTheme.primaryGreen,
                                  fontSize: 10.sp,
                                ),
                              ),
                          ],
                        ),
                        if (isDineIn)
                          Text(
                            '${'chair'.tr} ${cartController.selectedChairCount.value}',
                            style: AppTypography.cardSubtitle.copyWith(
                              fontSize: 11.sp,
                              color: colors.subtext,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (isEditing)
                    TextButton(
                      onPressed: () => cartController.stopEditing(),
                      child: Text(
                        'cancel'.tr,
                        style: const TextStyle(color: Colors.red),
                      ),
                    )
                  else if (isDineIn) ...[
                    Text(
                      'change'.tr,
                      style: TextStyle(
                        color: AppTheme.primaryGreen,
                        fontSize: 12.sp,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Icon(
                      Icons.chevron_right,
                      color: AppTheme.primaryGreen,
                      size: 18.sp,
                    ),
                  ],
                ],
              ),
            ),
          );
        }),
        _buildSearchBar(context),
        _buildDietFilters(),
        _buildCategoryList(Axis.horizontal, context),
        const Expanded(child: FoodItemsGrid()),
      ],
    );
  }

  Widget _buildTabletLayout(BuildContext context) {
    return Column(
      children: [
        _buildSearchBar(context),
        _buildDietFilters(),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildCategoryList(Axis.vertical, context),
              const Expanded(child: FoodItemsGrid()),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildDietFilters() {
    return Padding(
      padding: EdgeInsets.zero,
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Obx(() {
          final selectedDiet = controller.selectedDiet.value;
          return Wrap(
            spacing: AppTypography.smallText,
            children: [
              ChoiceChip(
                padding: EdgeInsets.symmetric(horizontal: 20),
                label: Text('Veg'.tr),
                selected: selectedDiet == FoodDiet.veg,
                onSelected: (selected) {
                  controller.selectedDiet.value = selected ? FoodDiet.veg : null;
                },
              ),
              ChoiceChip(
                padding: EdgeInsets.symmetric(horizontal: 20),
                label: Text('Non-Veg'.tr),
                selected: selectedDiet == FoodDiet.nonVeg,
                onSelected: (selected) {
                  controller.selectedDiet.value =
                      selected ? FoodDiet.nonVeg : null;
                },
              ),
            ],
          );
        }),
      ),
    );
  }

  Widget _buildSearchBar(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 8.w, vertical: 8.h),
      decoration: BoxDecoration(
        color: colors.card,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(colors.isDark ? 0.2 : 0.02),
            blurRadius: 10,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: TextField(
              controller: controller.searchController,
              onChanged: (value) => controller.updateSearch(value),
              style: TextStyle(color: colors.text),
              decoration: InputDecoration(
                hintText: 'search_products'.tr,
                hintStyle: TextStyle(
                  color: colors.subtext,
                  fontSize: AppTypography.smallText,
                ),
                prefixIcon: Icon(
                  Icons.search,
                  color: AppTheme.primaryGreen,
                  size: AppTypography.sizeTable,
                ),
                suffixIcon: Obx(
                  () => controller.searchKeyword.value.isNotEmpty
                      ? IconButton(
                          icon: Icon(Icons.clear, color: colors.subtext),
                          onPressed: () {
                            controller.searchController.clear();
                            controller.updateSearch('');
                          },
                        )
                      : const SizedBox.shrink(),
                ),
                filled: true,
                fillColor: colors.textField,
                contentPadding: EdgeInsets.symmetric(
                  vertical: 0,
                  horizontal: 16.w,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12.r),
                  borderSide: BorderSide.none,
                ),
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12.r),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12.r),
                  borderSide: BorderSide(
                    color: AppTheme.primaryGreen,
                    width: 1,
                  ),
                ),
              ),
            ),
          ),
          SizedBox(width: 8.w),
          _buildFavoriteDropdown(context),
          SizedBox(width: 8.w),
          _buildRefreshButton(context),
        ],
      ),
    );
  }

  Widget _buildRefreshButton(BuildContext context) {
    final colors = AppColors.of(context);
    return Container(
      height: 40.h,
      width: 40.w,
      decoration: BoxDecoration(
        color: AppTheme.primaryGreen.withOpacity(0.05),
        borderRadius: BorderRadius.circular(12.r),
        border: Border.all(color: AppTheme.primaryGreen.withOpacity(0.1)),
      ),
      child: IconButton(
        icon: Icon(
          Icons.refresh,
          color: AppTheme.primaryGreen,
          size: AppTypography.sizeTable,
        ),
        onPressed: () => controller.refreshDashboard(),
        padding: EdgeInsets.zero,
      ),
    );
  }

  Widget _buildFavoriteDropdown(BuildContext context) {
    final colors = AppColors.of(context);
    return Obx(() {
      if (controller.isLoadingFavorites.value) {
        return Container(
          width: 40.w,
          height: ScreenType.isMobile() ? 40.h : 12.h,
          padding: EdgeInsets.all(10.r),
          child: const CircularProgressIndicator(strokeWidth: 2),
        );
      }

      if (controller.favorites.isEmpty &&
          !controller.isLoadingFavorites.value) {
        return const SizedBox.shrink();
      }

      return Container(
        padding: EdgeInsets.symmetric(horizontal: 2.w),
        height: 40.h,
        decoration: BoxDecoration(
          color: AppTheme.primaryGreen.withOpacity(0.05),
          borderRadius: BorderRadius.circular(12.r),
          border: Border.all(
            color: controller.selectedFavoriteId.value != null
                ? AppTheme.primaryGreen
                : AppTheme.primaryGreen.withOpacity(0.1),
          ),
        ),
        child: DropdownButtonHideUnderline(
          child: DropdownButton<int?>(
            padding: EdgeInsets.symmetric(horizontal: 5.w),
            dropdownColor: colors.card,
            value: controller.selectedFavoriteId.value,
            icon: Icon(
              Icons.favorite_rounded,
              color: controller.selectedFavoriteId.value != null
                  ? AppTheme.primaryGreen
                  : colors.subtext,
              size: AppTypography.sizeText,
            ),
            hint: Text(
              'fav'.tr,
              style: TextStyle(
                color: colors.subtext,
                fontSize: AppTypography.smallText,
                fontWeight: FontWeight.bold,
              ),
            ),
            style: AppTypography.cardSubtitle.copyWith(
              color: AppTheme.primaryGreen,
              fontWeight: FontWeight.bold,
            ),
            onChanged: (int? newValue) {
              controller.setFavorite(newValue);
            },
            items: [
              DropdownMenuItem<int?>(
                value: null,
                child: Text('all'.tr, style: TextStyle(color: colors.text)),
              ),
              ...controller.favorites.map<DropdownMenuItem<int?>>((
                FavoriteModel fav,
              ) {
                return DropdownMenuItem<int?>(
                  value: fav.id,
                  child: Text(
                    fav.name.toUpperCase(),
                    style: TextStyle(color: colors.text),
                  ),
                );
              }),
            ],
          ),
        ),
      );
    });
  }

  Widget _buildCategoryList(Axis direction, BuildContext context) {
    bool isHorizontal = direction == Axis.horizontal;
    final colors = AppColors.of(context);

    return Obx(() {
      // Hide categories when a Favorite filter is active
      if (controller.selectedFavoriteId.value != null) {
        return const SizedBox.shrink();
      }

      if (controller.isLoadingCategories.value &&
          controller.categories.isEmpty) {
        return CategoryShimmer(direction: direction);
      }

      if (controller.categories.isEmpty) {
        return Container(
          width: isHorizontal ? double.infinity : 40.w,
          height: isHorizontal ? 45.h : double.infinity,
          color: colors.bg,
          child: Center(
            child: Text(
              'no_categories'.tr,
              style: TextStyle(color: colors.subtext),
            ),
          ),
        );
      }

      return Container(
        color: colors.bg,
        padding: EdgeInsets.symmetric(
          vertical: 1.h,
          horizontal: isHorizontal ? 10.w : 1.w,
        ),
        width: isHorizontal ? null : 40.w,
        height: isHorizontal ? 45.h : null,
        child: ListView.separated(
          key: ValueKey(direction), // Add key to prevent layout issues
          controller: controller.categoryScrollController,
          scrollDirection: direction,
          itemCount:
              controller.categories.length +
              (controller.isMoreLoadingCategories.value ? 1 : 0),
          separatorBuilder: (_, __) =>
              isHorizontal ? SizedBox(width: 5.w) : SizedBox(height: 5.h),
          itemBuilder: (context, index) {
            if (index == controller.categories.length) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(8.0),
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              );
            }
            final category = controller.categories[index];

            return Obx(
              () => CategoryChip(
                label: category.name.tr,
                isSelected: controller.selectedCategoryId.value == category.id,
                onTap: () => controller.selectCategory(category.id),
              ),
            );
          },
        ),
      );
    });
  }
}
