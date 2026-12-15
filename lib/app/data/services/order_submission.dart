import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../../../helper/network_helper.dart';
import '../../../helper/snackbar_helper.dart';
import '../../modules/cart/controller/cart_controller.dart';
import '../Device_Roles/device_roles.dart';
import 'sync_service.dart';

typedef SaveOrder =
    Future<Map<String, dynamic>?> Function({
      bool isDraft,
      int? payType,
      double? cashAmt,
      double? cardAmt,
      int? cashLedgerId,
      int? bankLedgerId,
      bool isCompliment,
      double discountAmount,
      double roundOffAmount,
      Map<String, dynamic>? customerData,
      String? customerName,
      String? customerMobile,
      String? customerAddress,
      bool? registerCustEnabled,
      String? customerVat,
      bool isSplit,
      int? splitCount,
      bool isBill,
      List<double> splitAmounts,
      bool printBill,
      Future<bool> Function(Map<String, dynamic>)? printPayment,
    });

class OrderSubmission {
  const OrderSubmission(this.cart);

  final CartController cart;

  Future<void> showSettlementFailure({
    required bool conflict,
    bool alreadyPaid = false,
  }) async {
    final title = conflict ? 'Payment rejected' : 'Payment not confirmed';
    final message = alreadyPaid
        ? 'This order has already been paid. No additional payment was recorded.'
        : conflict
        ? 'This order was changed, cancelled, or already paid. '
            'Return to Orders and refresh before taking payment.'
        : 'Check the order in Orders and Paid Orders before trying again '
            'to avoid collecting payment twice.';
    final context = Get.overlayContext;
    if (context == null || !context.mounted) {
      showSafeSnackbar(title, message);
      return;
    }
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('OK'),
          ),
        ],
      ),
    );
  }

  bool tryBegin() {
    if (cart.isProcessing.value) return false;
    if (Get.isRegistered<SyncService>()) {
      final sync = Get.find<SyncService>();
      if (sync.switchingOnline ||
          (cart.isEditing && (sync.isSyncing.value || sync.isHubSyncing.value))) {
        showSafeSnackbar('sync_in_progress'.tr, 'settings_orders_syncing_wait'.tr);
        return false;
      }
    }
    cart.isProcessing.value = true;
    return true;
  }

  void finish() => cart.isProcessing.value = false;

  SaveOrder get save => cart.isEditing ? cart.updateOrder : cart.placeOrder;

  Future<bool> checkReady({bool validateClient = false}) async {
    if (DeviceConfig.isOnline && !await NetworkHelper.hasInternetConnection()) {
      showSafeSnackbar('no_internet'.tr, 'check_network_msg'.tr);
      return false;
    }
    return !validateClient || await cart.ensureHubReachable();
  }
}
