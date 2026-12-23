import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../../theme/app_theme.dart';
import '../../../../../../widgets/navigation_rail.dart';
import '../../../../../cart/controller/cart_controller.dart';
import '../../../../../cart/views/widgets/quantity_dialog.dart';
import '../../../../controller/dashboard_controller.dart';

class CartItemList extends StatefulWidget {
  const CartItemList({super.key, required this.controller, this.dense = false});

  final CartController controller;
  final bool dense;

  @override
  State<CartItemList> createState() => _CartItemListState();
}

class _CartItemListState extends State<CartItemList> {
  final _scroll = ScrollController();
  int? _visibleCount;
  CartItem? _last;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _followAddition(List<CartItem> items) {
    final previous = _visibleCount;
    final last = items.lastOrNull;
    final appended = previous != null && items.length > previous &&
        !identical(last, _last);
    _visibleCount = items.length;
    _last = last;
    if (!appended) return;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || !identical(last, _last)) return;
      final end = _scroll.position.maxScrollExtent;
      if (_scroll.offset >= end) return;
      if (MediaQuery.disableAnimationsOf(context)) {
        _scroll.jumpTo(end);
      } else {
        _scroll.animateTo(end,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = widget.controller;
    final dense = widget.dense;
    return Obx(() {
      final items = controller.cartItems
          .where((item) => !item.isDeleted.value)
          .toList();
      _followAddition(items);
      return ListView.separated(
        controller: _scroll,
        primary: false,
        padding: EdgeInsets.all(dense ? 6 : 12),
        itemCount: items.length,
        separatorBuilder: (_, _) => SizedBox(height: dense ? 4 : 8),
        itemBuilder: (context, index) => _CartLine(
          key: ObjectKey(items[index]),
          item: items[index],
          controller: controller,
          dense: dense,
        ),
      );
    });
  }
}

class _CartLine extends StatelessWidget {
  const _CartLine({
    super.key,
    required this.item,
    required this.controller,
    required this.dense,
  });

  final CartItem item;
  final CartController controller;
  final bool dense;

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

    final quantityStyle = IconButton.styleFrom(
      fixedSize: const Size.square(48),
      minimumSize: const Size.square(48),
      visualDensity: VisualDensity.standard,
      padding: EdgeInsets.zero,
      backgroundColor: accent.withValues(alpha: .12),
      foregroundColor: accent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );

    final compactIconStyle = dense
        ? IconButton.styleFrom(
            minimumSize: const Size(32, 28),
            padding: EdgeInsets.zero,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          )
        : null;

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
                        padding: EdgeInsetsDirectional.fromSTEB(
                          8,
                          dense ? 3 : 10,
                          0,
                          dense ? 0 : 6,
                        ),
                        child: Row(
                          children: [
                            _LineImage(
                              url: item.product.image,
                              size: dense ? 32 : 52,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.product.name,
                                    maxLines: dense ? 1 : null,
                                    overflow: dense ? TextOverflow.ellipsis : null,
                                    style: TextStyle(
                                      color: colors.text,
                                      fontSize: dense ? 14 : 15,
                                      height: dense ? 1.1 : null,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  if (detail.isNotEmpty)
                                    Text(
                                      detail,
                                      maxLines: dense ? 1 : null,
                                      overflow: dense ? TextOverflow.ellipsis : null,
                                      style: TextStyle(
                                        color: colors.subtext,
                                        fontSize: dense ? 12 : 13,
                                        height: dense ? 1.1 : null,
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
                    style: compactIconStyle,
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
                padding: EdgeInsetsDirectional.fromSTEB(
                  5, 0, 12, dense ? 0 : 4,
                ),
                child: Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 12,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          style: quantityStyle,
                          tooltip: 'dashboard_decrease'.tr,
                          onPressed: processing
                              ? null
                              : () => controller.decreaseQuantity(item),
                          icon: const Icon(Icons.remove_rounded, size: 30),
                        ),
                        TextButton(
                          style: TextButton.styleFrom(
                            foregroundColor: colors.text,
                            minimumSize: const Size(44, 48),
                            padding: const EdgeInsets.symmetric(horizontal: 4),
                            tapTargetSize: dense ? MaterialTapTargetSize.shrinkWrap : null,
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
                          style: quantityStyle,
                          tooltip: 'dashboard_increase'.tr,
                          color: accent,
                          onPressed: processing
                              ? null
                              : () => controller.updateQuantity(
                                  item,
                                  item.quantity.value + 1,
                                ),
                          icon: const Icon(Icons.add_rounded, size: 30),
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
  const _LineImage({required this.url, required this.size});

  final String url;
  final double size;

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
        dimension: size,
        child: url.isEmpty
            ? placeholder
            : CachedNetworkImage(
                imageUrl: url,
                fit: BoxFit.cover,
                memCacheWidth: 120,
                fadeInDuration: Duration.zero,
                fadeOutDuration: Duration.zero,
                placeholder: (_, _) => placeholder,
                errorWidget: (_, _, _) => placeholder,
              ),
      ),
    );
  }
}
