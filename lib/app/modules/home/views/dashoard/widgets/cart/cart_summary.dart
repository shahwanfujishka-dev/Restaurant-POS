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

  const CartSummary({super.key, required this.controller});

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

      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.card,
          border: Border(top: BorderSide(color: colors.border)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (label, amount) in totals)
                _totalRow(context, label, amount),
              Divider(height: 16, color: colors.border),
              _totalRow(
                context,
                'grand_total'.tr,
                showTax ? controller.grandTotal : controller.totalAmount,
                grand: true,
              ),
              const SizedBox(height: 10),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 46),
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
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 5,
                children: [
                  _secondary(
                    context,
                    'hold'.tr,
                    processing
                        ? null
                        : () => submitCartOrder(
                            controller: controller,
                            destination: destination,
                            requireCaptain: true,
                            isDraft: true,
                          ),
                  ),
                  _secondary(
                    context,
                    'kot_and_print'.tr,
                    processing
                        ? null
                        : () => submitCartOrder(
                            controller: controller,
                            destination: destination,
                            requireCaptain: true,
                            shouldPrintReceipt: true,
                          ),
                  ),
                  if (!AppState.isCaptain)
                    _secondary(
                      context,
                      'receipt'.tr,
                      processing
                          ? null
                          : () async {
                              if (controller.selectedCaptainId.value == null) {
                                showSafeSnackbar(
                                  'captain_required'.tr,
                                  'captain_required_msg'.tr,
                                );
                                return;
                              }
                              if (DeviceConfig.isOnline &&
                                  !await NetworkHelper.hasInternetConnection()) {
                                showSafeSnackbar(
                                  'no_internet'.tr,
                                  'check_network_msg'.tr,
                                );
                                return;
                              }
                              _navigateToCashier();
                            },
                    ),
                ],
              ),
            ],
          ),
        ),
      );
    });
  }

  Widget _secondary(
    BuildContext context,
    String label,
    VoidCallback? onPressed,
  ) {
    final colors = AppColors.of(context);
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        foregroundColor: colors.text,
        side: BorderSide(color: colors.border),
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      onPressed: onPressed,
      child: Text(label, textAlign: TextAlign.center),
    );
  }

  Widget _totalRow(
    BuildContext context,
    String label,
    double value, {
    bool grand = false,
  }) {
    final colors = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: grand ? colors.text : colors.subtext,
                fontWeight: grand ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              value.toStringAsFixed(2),
              textAlign: TextAlign.end,
              style: TextStyle(
                color: grand ? posNavigationAccent(context) : colors.text,
                fontSize: grand ? 18 : 14,
                fontWeight: grand ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
