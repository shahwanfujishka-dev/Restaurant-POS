import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../routes/app_pages.dart';
import '../../../../theme/app_theme.dart';
import '../../../../widgets/navigation_rail.dart';
import '../../../../widgets/workspace_panel.dart';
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
          final width = viewport.maxWidth;
          final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
          // Leave enough room for two product columns beside the compact cart.
          final minDockWidth = 680 + 200 * (textScale - 1).clamp(0.0, 1.0);
          final dockCart = width >= minDockWidth && viewport.maxHeight >= 440;
          final cartWidth = width < 980
              ? (width / 3).clamp(272.0, 326.0)
              : (width * .29).clamp(326.0, 416.0);
          if (!dockCart) {
            return Column(
              children: [
                const Expanded(child: MainContent()),
                if (viewport.maxHeight >= 220) const _CartShortcut(),
              ],
            );
          }

          final cart = Get.find<CartController>();
          final catalog = MainContent(
            hideOrderContextWhenCartHasItems: true,
            toolbarLayoutWidth: width - cartWidth - 1,
          );
          return Obx(() {
            final showCart = cart.totalItemsCount > 0;
            return WorkspacePanel(
              visible: showCart,
              axis: Axis.horizontal,
              extent: cartWidth + 1,
              duration: const Duration(milliseconds: 240),
              keepPanelMounted: true,
              panel: DecoratedBox(
                decoration: BoxDecoration(
                  border: BorderDirectional(
                    start: BorderSide(color: colors.border),
                  ),
                ),
                child: const Padding(
                  padding: EdgeInsetsDirectional.only(start: 1),
                  child: CartPanel(showEmptyState: false),
                ),
              ),
              contentBuilder: (inset) => Padding(
                padding: EdgeInsetsDirectional.only(end: inset),
                child: catalog,
              ),
            );
          });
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
