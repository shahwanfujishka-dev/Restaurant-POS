import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../routes/app_pages.dart';
import '../../../../theme/app_theme.dart';
import '../../../../widgets/navigation_rail.dart';
import '../../../cart/controller/cart_controller.dart';
import 'widgets/cart_panel.dart';
import 'widgets/dashboard_widgets/main_content.dart';

class DashboardPage extends StatelessWidget {
  const DashboardPage({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return ColoredBox(
      color: colors.bg,
      child: LayoutBuilder(
        builder: (context, viewport) {
          final dockCart =
              viewport.maxWidth >= 980 && viewport.maxHeight >= 460;
          final cartWidth = (viewport.maxWidth * .29).clamp(326.0, 416.0);
          return Row(
            children: [
              Expanded(
                child: Column(
                  children: [
                    Expanded(child: MainContent(showOrderContext: !dockCart)),
                    if (!dockCart && viewport.maxHeight >= 220)
                      const _CartShortcut(),
                  ],
                ),
              ),
              if (dockCart) ...[
                VerticalDivider(width: 1, thickness: 1, color: colors.border),
                SizedBox(width: cartWidth, child: const CartPanel()),
              ],
            ],
          );
        },
      ),
    );
  }
}

class _CartShortcut extends StatelessWidget {
  const _CartShortcut();

  @override
  Widget build(BuildContext context) {
    final controller = Get.find<CartController>();
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    return Obx(() {
      final count = controller.totalItemsCount;
      if (count == 0) return const SizedBox.shrink();
      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.card,
          border: Border(top: BorderSide(color: colors.border)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: accent,
                foregroundColor: colors.isDark ? AppTheme.darkBg : Colors.white,
                minimumSize: const Size(0, 46),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              icon: const Icon(Icons.shopping_bag_outlined, size: 19),
              label: Text(
                'dashboard_open_cart'.trParams({'count': '$count'}),
                textAlign: TextAlign.center,
              ),
              onPressed: () => Get.toNamed(Routes.CART),
            ),
          ),
        ),
      );
    });
  }
}
