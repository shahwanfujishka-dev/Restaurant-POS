import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../../../data/models/order_type.dart';
import '../../../../../data/utils/AppState.dart';
import '../../../../../theme/app_theme.dart';
import '../../../../../widgets/navigation_rail.dart';
import '../../../../cart/controller/cart_controller.dart';
import '../../../../order_type/controller/order_type_controller.dart';
import '../../../controller/home_controller.dart';
import 'cart/cart_items_list.dart';
import 'cart/cart_summary.dart';

class CartPanel extends GetView<CartController> {
  const CartPanel({super.key, this.leading, this.onChooseTable, this.summary});

  final Widget? leading;
  final VoidCallback? onChooseTable;
  final Widget? summary;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    return ColoredBox(
      color: colors.card,
      child: LayoutBuilder(
        builder: (context, viewport) {
          final duration = MediaQuery.disableAnimationsOf(context)
              ? Duration.zero
              : const Duration(milliseconds: 160);
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 10, 10),
                child: Obx(() {
                  final count = controller.totalItemsCount;
                  return Row(
                    children: [
                      leading ??
                          Icon(
                            Icons.receipt_long_outlined,
                            color: accent,
                            size: 22,
                          ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Semantics(
                          header: true,
                          child: Text(
                            'my_cart'.tr,
                            style: TextStyle(
                              color: colors.text,
                              fontSize: 19,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                      if (count > 0)
                        Chip(
                          label: Text(
                            '$count',
                            style: TextStyle(color: accent),
                          ),
                          backgroundColor: accent.withValues(alpha: .10),
                          side: BorderSide.none,
                        ),
                      if (count > 0)
                        IconButton(
                          tooltip: 'clear_cart'.tr,
                          color: Theme.of(context).colorScheme.error,
                          onPressed: controller.isProcessing.value
                              ? null
                              : () => _clearCart(context),
                          icon: const Icon(Icons.delete_outline, size: 20),
                        ),
                    ],
                  );
                }),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: DashboardOrderContext(onChooseTable: onChooseTable),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 0, 14, 10),
                child: _CaptainPicker(controller),
              ),
              Divider(height: 1, color: colors.border),
              Expanded(
                child: Obx(() {
                  final hasItems = controller.totalItemsCount > 0;
                  return AnimatedSwitcher(
                    duration: duration,
                    child: hasItems
                        ? CartItemList(
                            key: const ValueKey('items'),
                            controller: controller,
                          )
                        : const _EmptyOrder(key: ValueKey('empty')),
                  );
                }),
              ),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: viewport.maxHeight * .50,
                ),
                child: SingleChildScrollView(
                  primary: false,
                  child: summary ?? CartSummary(controller: controller),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _clearCart(BuildContext context) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('clear_cart'.tr),
        content: Text('clear_cart_msg'.tr),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text('cancel'.tr),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(true),
            child: Text('clear_all'.tr),
          ),
        ],
      ),
    );
    if (context.mounted &&
        confirmed == true &&
        !controller.blockIfProcessing()) {
      controller.clearCart();
    }
  }
}

class DashboardOrderContext extends StatelessWidget {
  const DashboardOrderContext({
    super.key,
    this.compact = false,
    this.onChooseTable,
  });

  final bool compact;
  final VoidCallback? onChooseTable;

  @override
  Widget build(BuildContext context) {
    final cart = Get.find<CartController>();
    final order = Get.find<OrderTypeController>();
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);

    return Obx(() {
      final type = order.selectedType.value ?? AppState.orderType;
      final editing = cart.isEditing;
      final processing = cart.isProcessing.value;
      final dineIn = type == OrderType.dineIn;
      final tableId = cart.selectedTableId.value;
      final hasTable = tableId.isNotEmpty && tableId != '0';
      if (!dineIn && !editing && compact) return const SizedBox.shrink();

      final area = cart.selectedAreaName.value.trim();
      final table = cart.selectedTableName.value.trim();
      final tableLabel = [
        area,
        table,
      ].where((value) => value.isNotEmpty).join(' · ');
      final label = dineIn
          ? (hasTable && tableLabel.isNotEmpty
                ? tableLabel
                : 'dashboard_choose_table'.tr)
          : type.displayName;
      final detail = editing
          ? 'editing_order'.trParams({'id': cart.editingInvNo.value})
          : dineIn && hasTable && !compact
          ? '${cart.selectedChairCount.value} ${(cart.selectedChairCount.value == 1 ? 'chair' : 'chairs').tr}'
          : null;

      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: colors.textField,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(color: colors.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: !dineIn || processing
                      ? null
                      : onChooseTable ??
                            () => Get.find<HomeController>().changeIndex(1),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 46),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 6,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            dineIn
                                ? Icons.table_restaurant_outlined
                                : Icons.shopping_bag_outlined,
                            size: 19,
                            color: accent,
                          ),
                          const SizedBox(width: 9),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: colors.text,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                if (detail != null)
                                  Text(
                                    detail,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: colors.subtext,
                                      fontSize: 12,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                          if (dineIn)
                            Icon(
                              Directionality.of(context) == TextDirection.rtl
                                  ? Icons.chevron_left
                                  : Icons.chevron_right,
                              size: 18,
                              color: colors.subtext,
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (editing || (!compact && dineIn && hasTable))
                IconButton(
                  tooltip:
                      (editing ? 'cancel_edit' : 'dashboard_clear_table').tr,
                  onPressed: processing
                      ? null
                      : (editing ? cart.stopEditing : cart.clearTable),
                  color: Theme.of(context).colorScheme.error,
                  icon: const Icon(Icons.close_rounded, size: 19),
                ),
            ],
          ),
        ),
      );
    });
  }
}

class _CaptainPicker extends StatelessWidget {
  const _CaptainPicker(this.controller);

  final CartController controller;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    return Obx(() {
      final names = <int, String>{};
      for (final captain in controller.captainsList) {
        final id = int.tryParse('${captain['ledger_id']}');
        if (id == null) continue;
        final shortName = (captain['ledg_name_only'] as String?)?.trim() ?? '';
        names[id] = shortName.isNotEmpty
            ? shortName
            : (captain['ledger_name'] ?? '').toString();
      }
      final selected = controller.selectedCaptainId.value;
      final enabled = names.isNotEmpty && !controller.isProcessing.value;
      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.textField,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: colors.border),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Icon(Icons.person_outline, color: accent, size: 19),
              const SizedBox(width: 9),
              Expanded(
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<int>(
                    isExpanded: true,
                    dropdownColor: colors.card,
                    itemHeight: null,
                    value: names.containsKey(selected) ? selected : null,
                    style: TextStyle(color: colors.text, fontSize: 14),
                    hint: Text(
                      'select_captain'.tr,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: colors.subtext),
                    ),
                    items: [
                      for (final entry in names.entries)
                        DropdownMenuItem(
                          value: entry.key,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Text(
                              entry.value,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                    ],
                    onChanged: enabled
                        ? (id) {
                            if (id != null) {
                              controller.setCaption(id, names[id]!);
                            }
                          }
                        : null,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    });
  }
}

class _EmptyOrder extends StatelessWidget {
  const _EmptyOrder({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: accent.withValues(alpha: .10),
                borderRadius: BorderRadius.circular(16),
              ),
              child: SizedBox.square(
                dimension: 60,
                child: Icon(
                  Icons.shopping_bag_outlined,
                  color: accent,
                  size: 28,
                ),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              'empty_cart'.tr,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: colors.text,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'dashboard_cart_hint'.tr,
              textAlign: TextAlign.center,
              style: TextStyle(color: colors.subtext, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }
}
