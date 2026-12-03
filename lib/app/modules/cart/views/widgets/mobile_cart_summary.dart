import 'package:flutter/material.dart';
import 'package:restaurant_pos/app/widgets/order_follow_up.dart';
import 'package:get/get.dart';

import '../../../../../helper/network_helper.dart';
import '../../../../../helper/snackbar_helper.dart';
import '../../../../data/Device_Roles/device_roles.dart';
import '../../../../data/models/order_model.dart';
import '../../../../data/utils/AppState.dart';
import '../../../../routes/app_pages.dart';
import '../../../../theme/app_theme.dart';
import '../../../../widgets/navigation_rail.dart';
import '../../../home/controller/dashboard_controller.dart';
import '../../controller/cart_controller.dart';

class MobileCartSummary extends StatefulWidget {
  const MobileCartSummary({super.key, required this.controller});

  final CartController controller;

  @override
  State<MobileCartSummary> createState() => _MobileCartSummaryState();
}

class _MobileCartSummaryState extends State<MobileCartSummary> {
  bool _showBreakdown = false;

  CartController get controller => widget.controller;

  Future<void> _navigateToCashier() async {
    if (controller.cartItems.isEmpty || controller.isProcessing.value) return;

    if (AppState.orderType.id == 0 && !controller.hasSelectedTable) {
      showSafeSnackbar("table_required".tr, "select_table_msg".tr);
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

    if (!mounted || controller.isProcessing.value) return;

    final List<OrderItem> items = controller.cartItems
        .where((ci) => !ci.isDeleted.value && ci.quantity.value > 0)
        .map(
          (ci) => OrderItem(
            subId: ci.subId,
            product: ci.product,
            unit: ci.unit,
            selectedAddons: ci.selectedAddons,
            quantity: ci.quantity.value,
            priceAtOrder: ci.unit.rate,
            addonParentPrdId: ci.addonprntId,
            addonParentUnitId: ci.addonuntId,
            unitId: ci.unit.unitId,
            notes: ci.note.value,
          ),
        )
        .toList();

    // Construct a temporary OrderModel to pass to CashierView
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
      totalAmount: controller.grandTotal,
      totalTax: controller.totalTaxAmount,
      sales_odr_order_type: AppState.orderType.id,
      areaId: controller.selectedAreaId.value,
      priceGroupId: controller.selectedPriceGroupId.value,
    );

    Get.toNamed(Routes.CASHIER, arguments: tempOrder);
  }

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    final dashboard = Get.find<DashboardController>();
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 180);

    return Obx(() {
      if (controller.totalItemsCount == 0) return const SizedBox.shrink();
      final showTax = dashboard.vatType.value == 0;
      final total = showTax ? controller.grandTotal : controller.totalAmount;
      final processing = controller.isProcessing.value;

      return DecoratedBox(
        decoration: BoxDecoration(
          color: colors.card,
          border: Border(top: BorderSide(color: colors.border)),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                expanded: _showBreakdown,
                child: Tooltip(
                  message: 'bill_summary'.tr,
                  child: Material(
                    color: colors.textField,
                    borderRadius: BorderRadius.circular(10),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () =>
                          setState(() => _showBreakdown = !_showBreakdown),
                      child: Padding(
                        padding: const EdgeInsetsDirectional.fromSTEB(
                          12,
                          10,
                          8,
                          10,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: _AmountRow(
                                'grand_total'.tr,
                                total,
                                primary: true,
                              ),
                            ),
                            const SizedBox(width: 6),
                            AnimatedRotation(
                              turns: _showBreakdown ? .5 : 0,
                              duration: duration,
                              child: Icon(
                                Icons.keyboard_arrow_down_rounded,
                                color: colors.subtext,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
              AnimatedSize(
                duration: duration,
                alignment: Alignment.topCenter,
                child: !_showBreakdown
                    ? const SizedBox.shrink()
                    : Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        child: Column(
                          children: [
                            _AmountRow('subtotal'.tr, controller.totalAmount),
                            if (showTax)
                              if (AppState.cmpTaxType == 1)
                                _AmountRow('tax'.tr, controller.totalTaxAmount)
                              else ...[
                                _AmountRow(
                                  'cgst'.tr,
                                  controller.totalTaxAmount / 2,
                                ),
                                _AmountRow(
                                  'sgst'.tr,
                                  controller.totalTaxAmount / 2,
                                ),
                              ],
                          ],
                        ),
                      ),
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  minimumSize: const Size(0, 48),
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
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.receipt_long_outlined, size: 19),
                label: Text(
                  (controller.isEditing ? 'update_kot' : 'place_order').tr,
                  textAlign: TextAlign.center,
                ),
                onPressed: processing
                    ? null
                    : () => submitCartOrder(
                        controller: controller,
                        destination: Routes.ORDER_TYPE,
                        validateClient: true,
                      ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  _action(
                    context,
                    'hold'.tr,
                    CartActionColor.hold,
                    processing
                        ? null
                        : () => submitCartOrder(
                            controller: controller,
                            destination: Routes.ORDER_TYPE,
                            isDraft: true,
                            validateClient: true,
                          ),
                  ),
                  _action(
                    context,
                    'kot_and_print'.tr,
                    CartActionColor.print,
                    processing
                        ? null
                        : () => submitCartOrder(
                            controller: controller,
                            destination: Routes.ORDER_TYPE,
                            shouldPrintReceipt: true,
                            validateClient: true,
                          ),
                  ),
                  if (!AppState.isCaptain)
                    _action(
                      context,
                      'receipt'.tr,
                      CartActionColor.receipt,
                      processing ? null : _openReceipt,
                    ),
                  if (controller.isEditing)
                    TextButton(
                      style: TextButton.styleFrom(
                        minimumSize: const Size(0, 44),
                        foregroundColor: Theme.of(context).colorScheme.error,
                      ),
                      onPressed: processing ? null : controller.stopEditing,
                      child: Text('cancel_edit'.tr),
                    ),
                ],
              ),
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
    await _navigateToCashier();
  }

  Widget _action(
    BuildContext context,
    String label,
    CartActionColor tone,
    VoidCallback? onPressed,
  ) {
    final colors = AppColors.of(context);
    return OutlinedButton(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        foregroundColor: tone.foreground(colors),
        backgroundColor: tone.background(colors),
        side: BorderSide(
          color: onPressed == null
              ? colors.border
              : tone.foreground(colors).withValues(alpha: .40),
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
      onPressed: onPressed,
      child: Text(label, textAlign: TextAlign.center),
    );
  }
}

class _AmountRow extends StatelessWidget {
  const _AmountRow(this.label, this.amount, {this.primary = false});

  final String label;
  final double amount;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: primary ? colors.text : colors.subtext,
                fontWeight: primary ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              amount.toStringAsFixed(2),
              textAlign: TextAlign.end,
              style: TextStyle(
                color: primary ? posNavigationAccent(context) : colors.text,
                fontSize: primary ? 18 : 14,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
