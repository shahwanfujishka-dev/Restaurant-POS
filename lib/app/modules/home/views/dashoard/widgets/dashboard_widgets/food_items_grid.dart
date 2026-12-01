import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../../theme/app_theme.dart';
import '../../../../controller/dashboard_controller.dart';
import 'food_item_card.dart';

class FoodItemsGrid extends GetView<DashboardController> {
  const FoodItemsGrid({super.key, this.header});

  final Widget? header;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return LayoutBuilder(
      builder: (context, viewport) {
        final textScaler = MediaQuery.textScalerOf(context);
        final minTileWidth = 140 + (textScaler.scale(14) - 14).clamp(0, 42);
        final columns = ((viewport.maxWidth - 14) / (minTileWidth + 10))
            .floor()
            .clamp(1, 6);
        final tileHeight =
            (columns > 2 ? 202.0 : 190.0) +
            (textScaler.scale(14) - 14).clamp(0, double.infinity) * 3;

        return Obx(() {
          final diet = controller.selectedDiet.value;
          final products = controller.filteredFoodItems;
          final visibleItems = diet == null
              ? products.toList()
              : products.where((item) => item.isVeg == diet.code).toList();
          final loading = controller.isLoadingProducts.value;

          return CustomScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            slivers: [
              if (header != null) SliverToBoxAdapter(child: header),
              if (loading)
                const SliverToBoxAdapter(
                  child: LinearProgressIndicator(minHeight: 2),
                ),
              if (visibleItems.isNotEmpty) ...[
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 14, 12, 10),
                    child: Text(
                      'dashboard_product_count'.trParams({
                        'count': '${visibleItems.length}',
                      }),
                      style: TextStyle(
                        color: colors.subtext,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ),
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 14),
                  sliver: SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      mainAxisExtent: tileHeight,
                      mainAxisSpacing: 10,
                      crossAxisSpacing: 10,
                    ),
                    itemCount: visibleItems.length,
                    itemBuilder: (context, index) {
                      final item = visibleItems[index];
                      return FoodItemCard(
                        key: ValueKey(item.id),
                        item: item,
                        onTap: () => controller.onProductTapped(item),
                      );
                    },
                  ),
                ),
              ] else if (!loading)
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: 36,
                      horizontal: 16,
                    ),
                    child: Column(
                      children: [
                        Icon(
                          Icons.search_off_rounded,
                          color: colors.subtext,
                          size: 34,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'dashboard_no_products'.tr,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: colors.text,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          );
        });
      },
    );
  }
}
