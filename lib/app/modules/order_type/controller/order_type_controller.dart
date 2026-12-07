import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../../../data/models/order_type.dart';
import '../../../data/utils/AppState.dart';
import '../../cart/controller/cart_controller.dart';
import '../../home/controller/home_controller.dart';

class OrderTypeController extends GetxController {
  // Global order type state
  final selectedType = Rxn<OrderType>();

  @override
  void onInit() {
    super.onInit();
    selectedType.value = AppState.orderType;
  }

  Future<void> selectOrderType(OrderType type) async {
    if (!AppState.availableOrderTypes.contains(type)) return;
    if (Get.isRegistered<CartController>() &&
        Get.find<CartController>().isEditing) {
      return;
    }

    selectedType.value = type;
    AppState.orderType = type;

    if (Get.isRegistered<CartController>()) {
      Get.find<CartController>().handleOrderTypeChange(type);
    }

    _handleHomeNavigation(type);
  }

  void _handleHomeNavigation(OrderType type) {
    try {
      if (Get.isRegistered<HomeController>() &&
          Get.isRegistered<CartController>()) {
        final homeController = Get.find<HomeController>();
        final cart = Get.find<CartController>();

        // Treat empty or "0" as no table selected
        bool noTableSelected =
            cart.selectedTableId.isEmpty || cart.selectedTableId.value == "0";

        if (type == OrderType.dineIn && noTableSelected) {
          // Force navigate to Tables page (index 1) to pick a table
          homeController.changeIndex(1);
        } else {
          homeController.changeIndex(0);
        }
      }
    } catch (e) {
      debugPrint("Navigation adjustment error: $e");
    }
  }
}
