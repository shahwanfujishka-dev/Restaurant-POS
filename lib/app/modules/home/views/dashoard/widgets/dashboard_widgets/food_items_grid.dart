import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:get/get_state_manager/src/rx_flutter/rx_obx_widget.dart';
import 'package:get/get_state_manager/src/simple/get_view.dart';
import 'package:restaurant_pos/helper/screen_type.dart';
import '../../../../controller/dashboard_controller.dart';
import 'food_item_card.dart';
import 'food_item_shimmer.dart';

class FoodItemsGrid extends GetView<DashboardController> {
  const FoodItemsGrid({super.key});

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final diet = controller.selectedDiet.value;
      final products = controller.filteredFoodItems;
      final visibleItems = diet == null
          ? products.toList()
          : products.where((item) => item.isVeg == diet.code).toList();

      if (visibleItems.isEmpty) {
        if (controller.isLoadingProducts.value) {
          return const FoodItemShimmer();
        }
        return const Center(child: Text('No matching products.'));
      }

      return Column(
        children: [
          Expanded(
            child: GridView.builder(
              padding: EdgeInsets.all(4.w),
              physics: const BouncingScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                mainAxisExtent: 130.0,
                mainAxisSpacing: 16,
                crossAxisSpacing: 4,
                childAspectRatio: 0.9,
                crossAxisCount: ScreenType.isMobile() ? 3 : 4,
              ),
              itemCount: visibleItems.length,
              itemBuilder: (context, index) {
                final item = visibleItems[index];

                // Optimized animation: reduced duration and staggered delay to make search feel snappy
                return TweenAnimationBuilder(
                  key: ValueKey(
                    item.id,
                  ), // Use key to help Flutter recycle widgets efficiently
                  duration: const Duration(milliseconds: 200),
                  tween: Tween<double>(begin: 0, end: 1),
                  curve: Curves.easeOut,
                  builder: (context, double value, child) {
                    return Opacity(
                      opacity: value,
                      child: Transform.scale(
                        scale: 0.98 + (value * 0.02),
                        child: child,
                      ),
                    );
                  },
                  child: FoodItemCard(
                    item: item,
                    onTap: () {
                      controller.onProductTapped(item);
                    },
                  ),
                );
              },
            ),
          ),
        ],
      );
    });
  }
}
