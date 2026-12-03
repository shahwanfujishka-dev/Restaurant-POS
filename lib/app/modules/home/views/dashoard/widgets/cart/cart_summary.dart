import 'package:flutter/material.dart';
import 'package:restaurant_pos/app/widgets/order_follow_up.dart';
import 'package:get/get.dart' hide ScreenType;
import '../../../../../../../helper/network_helper.dart';
import '../../../../../../../helper/snackbar_helper.dart';
import '../../../../../../data/Device_Roles/device_roles.dart';
import '../../../../../../data/models/order_model.dart';
import '../../../../../../routes/app_pages.dart';
import '../../../../../../theme/app_theme.dart';
import '../../../../../../widgets/navigation_rail.dart';
import '../../../../../cart/controller/cart_controller.dart';
import '../../../../controller/dashboard_controller.dart';
import '../../../../../../data/utils/AppState.dart';
import '../../../../../../../helper/screen_type.dart';

class CartSummary extends StatelessWidget {
  final CartController controller;

  const CartSummary({super.key, required this.controller, this.dense = false});

  final bool dense;

  void _navigateToCashier() async {
    if (controller.cartItems.isEmpty || controller.isProcessing.value) return;

    if (AppState.orderType.id == 0 && !controller.hasSelectedTable) {
      Get.find<DashboardController>().showError(
        'table_required'.tr,
        'select_table_msg'.tr,
      );
      return;
    }

    final hasValidItems = controller.cartItems.any(
      (item) => !item.isDeleted.value && item.quantity.value > 0,
    );

    if (!hasValidItems) {
      showSafeSnackbar('empty_order'.tr, 'empty_order_msg'.tr);
      return;
    }

    if (DeviceConfig.isOnline && !await NetworkHelper.hasInternetConnection()) {
      showSafeSnackbar('no_internet'.tr, 'check_network_msg'.tr);
      return;
    }

    final dashboardController = Get.find<DashboardController>();
    final bool showTax = dashboardController.vatType.value == 0;
    final double totalTax = showTax ? controller.totalTaxAmount : 0.0;
    final double totalWithTax = showTax
        ? controller.grandTotal
        : controller.totalAmount;
    final items = controller.cartItems
        .where((ci) => !ci.isDeleted.value && ci.quantity.value > 0)
        .map(
          (ci) => OrderItem(
            subId: ci.subId,
            product: ci.product,
            unit: ci.unit,
            selectedAddons: List.from(ci.selectedAddons),
            quantity: ci.quantity.value,
            priceAtOrder: ci.unit.rate,
            addonParentPrdId: ci.addonprntId,
            addonParentUnitId: ci.addonuntId,
            unitId: ci.unit.unitId,
            notes: ci.note.value,
          ),
        )
        .toList();

    final tempOrder = OrderModel(
      id: controller.editingOrderId.value.isEmpty
          ? "PENDING"
          : controller.editingOrderId.value,
      invNo: controller.editingInvNo.value.isEmpty
          ? "NEW"
          : controller.editingInvNo.value,
      tableId: controller.selectedTableId.value,
      tableName: controller.selectedTableName.value,
      chairNumber: controller.selectedChairCount.value,
      sales_odr_pos_status: 1,
      items: items,
      status: OrderStatus.pending,
      createdAt: DateTime.now(),
      orderTime: DateTime.now(),
      totalAmount: totalWithTax,
      totalTax: totalTax,
      sales_odr_order_type: AppState.orderType.id,
      areaId: controller.selectedAreaId.value,
      priceGroupId: controller.selectedPriceGroupId.value,
    );

    Get.toNamed(Routes.CASHIER, arguments: tempOrder);
  }

  @override
  Widget build(BuildContext context) {
    final dashboard = Get.find<DashboardController>();
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);

    return Obx(() {
      if (controller.totalItemsCount == 0) return const SizedBox.shrink();

      final showTax = dashboard.vatType.value == 0;
      final grandTotal = (showTax ? controller.grandTotal : controller.totalAmount)
          .toStringAsFixed(2);
      final processing = controller.isProcessing.value;
      final editing = controller.isEditing;
      final destination = ScreenType.isMobile()
          ? Routes.ORDER_TYPE
          : Routes.HOME;
      final totals = [
        ('subtotal'.tr, controller.totalAmount),
        if (showTax)
          if (AppState.cmpTaxType == 1)
            ('tax'.tr, controller.totalTaxAmount)
          else ...[
            ('cgst'.tr, controller.totalTaxAmount / 2),
            ('sgst'.tr, controller.totalTaxAmount / 2),
          ],
      ];

      final holdAction = _secondary(
        context,
        'hold'.tr,
        CartActionColor.hold,
        processing
            ? null
            : () => submitCartOrder(
                controller: controller,
                destination: destination,
                requireCaptain: true,
                isDraft: true,
              ),
      );
      final printAction = _secondary(
        context,
        'kot_and_print'.tr,
        CartActionColor.print,
        processing
            ? null
            : () => submitCartOrder(
                controller: controller,
                destination: destination,
                requireCaptain: true,
                shouldPrintReceipt: true,
              ),
      );
      final receiptAction = AppState.isCaptain
          ? null
          : _secondary(
              context,
              'receipt'.tr,
              CartActionColor.receipt,
              processing ? null : _openReceipt,
            );

      final primaryAction = FilledButton.icon(
        style: FilledButton.styleFrom(
          minimumSize: Size(0, dense ? 40 : 46),
          backgroundColor: accent,
          foregroundColor: colors.isDark
              ? AppTheme.darkBg
              : Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
        icon: processing
            ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : const Icon(Icons.receipt_long_outlined, size: 19),
        label: Text(
          (editing ? 'update_kot' : 'place_order').tr,
          textAlign: TextAlign.center,
        ),
        onPressed: processing
            ? null
            : () => submitCartOrder(
                controller: controller,
                destination: destination,
                requireCaptain: true,
                validateClient: true,
              ),
      );

      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.card,
          border: Border(top: BorderSide(color: colors.border)),
        ),
        child: Padding(
          padding: dense
              ? const EdgeInsets.fromLTRB(10, 4, 10, 4)
              : const EdgeInsets.fromLTRB(14, 10, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: Column(
                      children: [
                        for (final (label, amount) in totals)
                          _totalRow(context, label, amount),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      grandTotal,
                      semanticsLabel:
                          "${'grand_total'.tr} $grandTotal",
                      textAlign: TextAlign.end,
                      style: TextStyle(
                        color: accent,
                        fontSize: dense ? 20 : 24,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              SizedBox(height: dense ? 4 : 10),
              _actionRow(holdAction, primaryAction),
              const SizedBox(height: 4),
              _actionRow(printAction, receiptAction),
              if (editing) ...[
                const SizedBox(height: 4),
                TextButton(
                  style: TextButton.styleFrom(
                    minimumSize: Size(0, dense ? 40 : 46),
                    foregroundColor: Theme.of(context).colorScheme.error,
                  ),
                  onPressed: processing ? null : controller.stopEditing,
                  child: Text('cancel_edit'.tr),
                ),
              ],
            ],
          ),
        ),
      );
    });
  }

  Future<void> _openReceipt() async {
    if (controller.selectedCaptainId.value == null) {
      showSafeSnackbar('captain_required'.tr, 'captain_required_msg'.tr);
      return;
    }
    if (DeviceConfig.isOnline && !await NetworkHelper.hasInternetConnection()) {
      showSafeSnackbar('no_internet'.tr, 'check_network_msg'.tr);
      return;
    }
    _navigateToCashier();
  }

  Widget _actionRow(Widget first, Widget? second) => Row(
    children: [
      Expanded(child: first),
      if (second != null) ...[
        const SizedBox(width: 6),
        Expanded(child: second),
      ],
    ],
  );

  Widget _secondary(
    BuildContext context,
    String label,
    CartActionColor tone,
    VoidCallback? onPressed,
  ) {
    final colors = AppColors.of(context);
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        foregroundColor: tone.foreground(colors),
        backgroundColor: tone.background(colors),
        side: BorderSide(
          color: onPressed == null
              ? colors.border
              : tone.foreground(colors).withValues(alpha: .40),
        ),
        minimumSize: Size(0, dense ? 40 : 46),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      onPressed: onPressed,
      child: Text(label, textAlign: TextAlign.center),
    );
  }

  Widget _totalRow(BuildContext context, String label, double value) {
    final colors = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: colors.subtext,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value.toStringAsFixed(2),
              textAlign: TextAlign.end,
              style: TextStyle(
                color: colors.text,
                fontSize: 14,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
