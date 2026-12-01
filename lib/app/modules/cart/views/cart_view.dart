import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../theme/app_theme.dart';
import '../../home/controller/home_controller.dart';
import '../../home/views/dashoard/widgets/cart_panel.dart';
import '../controller/cart_controller.dart';
import 'widgets/mobile_cart_summary.dart';

class CartView extends GetView<CartController> {
  const CartView({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.of(context).card,
      body: SafeArea(
        child: CartPanel(
          leading: const BackButton(),
          onChooseTable: () {
            final home = Get.find<HomeController>();
            Navigator.of(context).pop();
            home.changeIndex(1);
          },
          summary: MobileCartSummary(controller: controller),
        ),
      ),
    );
  }
}
