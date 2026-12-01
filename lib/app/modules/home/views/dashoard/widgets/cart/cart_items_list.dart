import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../../theme/app_theme.dart';
import '../../../../../../widgets/navigation_rail.dart';
import '../../../../../cart/controller/cart_controller.dart';
import '../../../../../cart/views/widgets/quantity_dialog.dart';
import '../../../../controller/dashboard_controller.dart';

class CartItemList extends StatelessWidget {
  const CartItemList({super.key, required this.controller});

  final CartController controller;

  @override
  Widget build(BuildContext context) {
    return Obx(() {
      final items = controller.cartItems
          .where((item) => !item.isDeleted.value)
          .toList();
      return ListView.separated(
        primary: false,
        padding: const EdgeInsets.all(12),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(height: 8),
        itemBuilder: (context, index) => _CartLine(
          key: ObjectKey(items[index]),
          item: items[index],
          controller: controller,
        ),
      );
    });
  }
}

class _CartLine extends StatelessWidget {
  const _CartLine({super.key, required this.item, required this.controller});

  final CartItem item;
  final CartController controller;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    final scheme = Theme.of(context).colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: BorderSide(color: colors.border),
    );
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);

    return Dismissible(
      key: ObjectKey(item),
      direction: DismissDirection.endToStart,
      movementDuration: duration,
      resizeDuration: null,
      confirmDismiss: (_) async {
        controller.removeItem(item);
        return false;
      },
      background: DecoratedBox(
        decoration: ShapeDecoration(color: scheme.errorContainer, shape: shape),
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Icon(Icons.delete_outline, color: scheme.onErrorContainer),
          ),
        ),
      ),
      child: Material(
        color: colors.bg,
        shape: shape,
        clipBehavior: Clip.antiAlias,
        child: Obx(() {
          final processing = controller.isProcessing.value;
          final quantity = item.quantity.value;
          final detail = [
            item.unit.unitDisplay,
            for (final addon in item.selectedAddons)
              if (addon.quantity.value > 0)
                '${addon.name} ×${addon.quantity.value}',
            if (item.note.value.isNotEmpty) '${'note'.tr}: ${item.note.value}',
          ].where((value) => value.isNotEmpty).join(' · ');

          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: InkWell(
                      onTap: processing
                          ? null
                          : () =>
                                Get.find<DashboardController>().onProductTapped(
                                  item.product,
                                  existingItem: item,
                                ),
                      child: Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          10,
                          10,
                          0,
                          6,
                        ),
                        child: Row(
                          children: [
                            _LineImage(url: item.product.image),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.product.name,
                                    style: TextStyle(
                                      color: colors.text,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  if (detail.isNotEmpty)
                                    Text(
                                      detail,
                                      style: TextStyle(
                                        color: colors.subtext,
                                        fontSize: 12,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'dashboard_remove_item'.tr,
                    color: scheme.error,
                    onPressed: processing
                        ? null
                        : () => controller.removeItem(item),
                    icon: const Icon(Icons.close, size: 18),
                  ),
                ],
              ),
              Padding(
                padding: const EdgeInsetsDirectional.fromSTEB(5, 0, 12, 4),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: 'dashboard_decrease'.tr,
                          onPressed: processing
                              ? null
                              : () => controller.decreaseQuantity(item),
                          icon: const Icon(Icons.remove, size: 18),
                        ),
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: colors.text,
                          ),
                          onPressed: processing
                              ? null
                              : () => QuantityDialog.show(item, controller),
                          child: Tooltip(
                            message: 'dashboard_quantity'.tr,
                            child: Text('$quantity'),
                          ),
                        ),
                        IconButton(
                          tooltip: 'dashboard_increase'.tr,
                          color: accent,
                          onPressed: processing
                              ? null
                              : () => controller.updateQuantity(
                                  item,
                                  quantity + 1,
                                ),
                          icon: const Icon(Icons.add, size: 18),
                        ),
                      ],
                    ),
                    Text(
                      item.subtotalWithTax.toStringAsFixed(2),
                      style: TextStyle(
                        color: colors.text,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
        }),
      ),
    );
  }
}

class _LineImage extends StatelessWidget {
  const _LineImage({required this.url});

  final String url;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final placeholder = ColoredBox(
      color: colors.textField,
      child: Icon(Icons.restaurant_menu, color: colors.subtext, size: 19),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(7),
      child: SizedBox.square(
        dimension: 40,
        child: url.isEmpty
            ? placeholder
            : CachedNetworkImage(
                imageUrl: url,
                fit: BoxFit.cover,
                memCacheWidth: 120,
                fadeInDuration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 150),
                placeholder: (_, _) => placeholder,
                errorWidget: (_, _, _) => placeholder,
              ),
      ),
    );
  }
}
