import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:developer';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:http/http.dart' show ClientException;
import 'package:intl/intl.dart';
import '../../../../helper/snackbar_helper.dart';
import '../../../data/Device_Roles/device_roles.dart';
import '../../../data/models/order_model.dart';
import '../../../data/models/order_type.dart';
import '../../../data/services/api_endpoints.dart';
import '../../../data/services/api_services.dart';
import '../../../data/services/database_helper.dart';
import '../../../data/services/local_hub_client.dart';
import '../../../data/services/local_hub_order_service.dart';
import '../../../data/utils/AppState.dart';
import 'package:get_storage/get_storage.dart';
import '../../home/controller/dashboard_controller.dart';
import '../../home/controller/order_controller.dart';
import '../../home/controller/printer_controller.dart';
import '../../home/controller/settings_controller.dart';
import '../../home/controller/table_controller.dart';
import '../../home/views/dashoard/models/dashboard_models.dart';

class CartItem {
  final int? subId;
  final int? addonprntId;
  final int? addonuntId;
  final int? originalUnitId;
  final double? originalBaseQty;
  FoodItemModel product;
  ProductUnit unit;
  List<AddonModel> selectedAddons;
  List<AddonModel>? originalAddons;
  final RxInt quantity;
  final int initialQty;
  final RxDouble priceAtAdd = 0.0.obs;
  final RxBool isDeleted = false.obs;
  final RxString note = ''.obs;

  CartItem({
    this.subId,
    this.addonprntId,
    this.addonuntId,
    this.originalUnitId,
    this.originalBaseQty,
    required this.product,
    required this.unit,
    this.selectedAddons = const [],
    this.originalAddons,
    int qty = 1,
    int? initialQty,
    double? priceAtAdd,
    bool deleted = false,
    String note = '',
  }) : quantity = qty.obs,
       initialQty = initialQty ?? qty {
    this.priceAtAdd.value = priceAtAdd ?? unit.rate;
    isDeleted.value = deleted;
    this.note.value = note;
  }

  double _catalogPrice(AddonModel addon) {
    final ea = unit.existAddOns.firstWhereOrNull((e) => e.prdId == addon.prdId);
    return ea?.price ?? addon.price;
  }

  int _resolvedFreeQty(AddonModel addon) {
    final ea = unit.existAddOns.firstWhereOrNull((e) => e.prdId == addon.prdId);
    return ea?.freeQty ?? addon.freeQty;
  }

  int _chargeableQty(AddonModel addon) {
    final int freeThreshold = _resolvedFreeQty(addon) * quantity.value;
    return (addon.quantity.value - freeThreshold).clamp(0, 99999);
  }

  double get totalAddonsPrice => selectedAddons.fold(0.0, (sum, addon) {
    final double price = _catalogPrice(addon);
    return sum + price * _chargeableQty(addon);
  });

  double get unitPrice => priceAtAdd.value;
  double get subtotal => (unitPrice * quantity.value) + totalAddonsPrice;

  double get unitPriceWithTax =>
      unitPrice + (unitPrice * product.prd_tax / 100);
  double get cgstPer => product.prd_tax / 2;
  double get sgstPer => product.prd_tax / 2;
  double get totalTax {
    final double itemTax = (unitPrice * product.prd_tax / 100) * quantity.value;
    final double addonsTax = selectedAddons.fold(0.0, (sum, addon) {
      final double price = _catalogPrice(addon);
      final int chargeable = _chargeableQty(addon);
      return sum + (price * addon.taxPer / 100) * chargeable;
    });
    return itemTax + addonsTax;
  }

  double get subtotalWithTax {
    try {
      final dc = Get.find<DashboardController>();
      return dc.vatType.value == 0 ? subtotal + totalTax : subtotal;
    } catch (_) {
      return subtotal + totalTax;
    }
  }

  bool get isEdited => subId != null && quantity.value != initialQty;

  bool get hasUnitChanged =>
      originalUnitId != null && originalUnitId != unit.unitId;

  bool hasAddonChanges() {
    if (originalAddons == null) return selectedAddons.isNotEmpty;
    final orig = <int, int>{};
    for (final a in originalAddons!) {
      orig[a.prdId] = (orig[a.prdId] ?? 0) + a.initialQty;
    }
    final cur = {for (final a in selectedAddons) a.prdId: a.quantity.value};
    if (orig.length != cur.length) return true;
    for (final e in orig.entries) {
      if (cur[e.key] != e.value) return true;
    }
    return false;
  }

  // Helper to create a deep copy for original state
  CartItem copyWithOriginalAddons() {
    return CartItem(
      subId: subId,
      addonprntId: addonprntId,
      addonuntId: addonuntId,
      originalUnitId: originalUnitId,
      originalBaseQty: originalBaseQty,
      product: product,
      unit: unit,
      selectedAddons: selectedAddons.map((a) => a.copyWith()).toList(),
      originalAddons: originalAddons?.map((a) => a.copyWith()).toList(),
      qty: quantity.value,
      initialQty: initialQty,
      priceAtAdd: priceAtAdd.value,
      deleted: isDeleted.value,
      note: note.value,
    );
  }
}

class CartController extends GetxController {
  final ApiService _apiService = Get.find<ApiService>();
  final DatabaseHelper _dbHelper = DatabaseHelper.instance;
  final cartItems = <CartItem>[].obs;
  final originalItems = <OrderItem>[].obs;
  final selectedTableId = "".obs;
  final selectedTableName = "".obs;
  final selectedChairCount = 0.obs;
  final selectedAreaId = 0.obs;
  final selectedAreaName = "".obs;
  final selectedPriceGroupId = 0.obs;
  final editingOrderId = "".obs;
  final editingInvNo = "".obs;
  bool clearEditingOnCashierClose = false;
  final editingBranchInv = "".obs;
  final wasDraft = false.obs;
  final originalTableId = "".obs;
  final originalChairCount = 0.obs;
  final originalOrderType = 0.obs;
  bool get isEditing => editingOrderId.value.isNotEmpty;
  List<Map<String, dynamic>> originalRawSubItems = [];
  final isProcessing = false.obs;
  final selectedCaptainId = Rxn<int>();
  final selectedCaptainName = "".obs;
  final captainsList = <Map<String, dynamic>>[].obs;
  bool get isLocalHubClient =>
      DeviceConfig.operationMode == OperationMode.local &&
      DeviceConfig.role == DeviceRole.client;
  bool get isLocalHubHost =>
      DeviceConfig.operationMode == OperationMode.local &&
      DeviceConfig.role == DeviceRole.server;
  final editingTokenNo = "".obs;
  String? _editingHubRevision;
  DateTime? _lastBlockMsgAt;

  String _generateUuid() {
    final random = math.Random();
    final timestamp = DateTime.now().millisecondsSinceEpoch;
    return 'ORD-$timestamp-${random.nextInt(10000)}';
  }

  @override
  void onInit() {
    super.onInit();
    loadCaptains();
  }

  void _clearDashboardSearch() {
    if (Get.isRegistered<DashboardController>()) {
      final dashboard = Get.find<DashboardController>();
      if (dashboard.isDisposed) return;
      dashboard.searchKeyword.value = "";
      dashboard.searchController.clear();
      dashboard.fetchProducts();
    }
  }

  bool blockIfProcessing() {
    if (!isProcessing.value) return false;
    final now = DateTime.now();
    if (_lastBlockMsgAt == null ||
        now.difference(_lastBlockMsgAt!) > const Duration(seconds: 2)) {
      _lastBlockMsgAt = now;
      showSafeSnackbar(
        "Please wait",
        "Your order is being placed. You can add or change items once it finishes.",
      );
    }
    return true;
  }

  Future<void> loadCaptains() async {
    final sessionVersion = AppState.sessionVersion;
    final list = await _dbHelper.getCaptains();
    if (isClosed || sessionVersion != AppState.sessionVersion) return;

    final sortedList = List<Map<String, dynamic>>.from(list);
    if (!AppState.isCaptain) {
      final ledgerId = int.tryParse(
        GetStorage().read('ledger_id')?.toString() ?? '',
      );
      final index = sortedList.indexWhere((c) => c['ledger_id'] == ledgerId);
      if (index > 0) sortedList.insert(0, sortedList.removeAt(index));
    }
    captainsList.assignAll(sortedList);
    _ensureCaptainSelected();
  }

  void _ensureCaptainSelected() {
    final current = selectedCaptainId.value;
    final selected = captainsList.firstWhereOrNull(
      (captain) => captain['ledger_id'] == current,
    );
    if (isEditing && selected == null) {
      final name = selectedCaptainName.value.trim().toLowerCase();
      final matches = captainsList.where((captain) =>
          name.isNotEmpty &&
          [captain['ledg_name_only'], captain['ledger_name']].any(
            (value) => value?.toString().trim().toLowerCase() == name,
          ));
      if (current == null && matches.length == 1) {
        setCaption(matches.single['ledger_id'] as int, selectedCaptainName.value);
      }
      return;
    }
    final userId = int.tryParse(AppState.userId);
    final defaultCaptain = AppState.isCaptain
        ? captainsList.firstWhereOrNull(
            (captain) => userId != null && captain['ledger_pos_usr_id'] == userId,
          )
        : captainsList.firstOrNull;
    final captain = selected ?? defaultCaptain;
    if (captain == null) {
      setCaption(null, '');
      return;
    }

    final shortName = captain['ledg_name_only'] as String?;
    setCaption(
      captain['ledger_id'] as int,
      shortName?.isNotEmpty == true
          ? shortName!
          : captain['ledger_name'] as String? ?? '',
    );
  }

  void clearCaptain() {
    selectedCaptainId.value = null;
    selectedCaptainName.value = "";
    if (captainsList.isEmpty) {
      loadCaptains(); // list was empty/stale, reload then default
    } else {
      _ensureCaptainSelected(); // reset to default immediately
    }
  }

  void setCaption(int? ledgerId, String name) {
    selectedCaptainId.value = ledgerId;
    selectedCaptainName.value = name;
  }

  String _nextOfflineToken() {
    final box = GetStorage();
    final int openMins = (box.read('opening_time_minutes') as int?) ?? 0;

    // Shift "now" back by the opening time so the business day rolls over at opening time.
    final String businessDay = DateFormat(
      'yyyy-MM-dd',
    ).format(DateTime.now().subtract(Duration(minutes: openMins)));

    int seq = (box.read('offline_token_seq') as int?) ?? 0;
    if (box.read('offline_token_date') != businessDay) {
      seq = 0;
      box.write('offline_token_date', businessDay);
    }
    seq++;
    box.write('offline_token_seq', seq);
    return 'o-$seq';
  }

  void setTable({
    required String tableId,
    required String tableName,
    required int chairCount,
    required int areaId,
    required String areaName,
    required int priceGroupId,
  }) {
    selectedTableId.value = tableId;
    selectedTableName.value = tableName;
    selectedChairCount.value = chairCount;

    int resolvedAreaId = areaId;
    String resolvedAreaName = areaName;
    int resolvedPriceGroupId = priceGroupId;

    if ((resolvedAreaName.isEmpty || resolvedAreaId == 0) &&
        Get.isRegistered<TablesController>()) {
      final tablesCtrl = Get.find<TablesController>();
      AreaModel? area;
      if (resolvedAreaId > 0) {
        area = tablesCtrl.areas.firstWhereOrNull((a) => a.id == resolvedAreaId);
      }
      if (area == null && tableId.isNotEmpty) {
        final tId = int.tryParse(tableId) ?? 0;
        if (tId > 0) {
          area = tablesCtrl.areas.firstWhereOrNull(
            (a) => a.tables.any((t) => t.id == tId),
          );
        }
      }
      if (area != null) {
        resolvedAreaName = area.name;
        resolvedAreaId = area.id;
        if (resolvedPriceGroupId == 0) {
          resolvedPriceGroupId = area.priceGroupID;
        }
      }
    }

    final int previousPriceGroupId = selectedPriceGroupId.value;
    selectedAreaId.value = resolvedAreaId;
    selectedAreaName.value = resolvedAreaName;
    selectedPriceGroupId.value = resolvedPriceGroupId;
    _clearDashboardSearch();
    print(selectedPriceGroupId);

    if (previousPriceGroupId != resolvedPriceGroupId && cartItems.isNotEmpty) {
      recalculateCartRatesForPriceGroup(resolvedPriceGroupId);
    }
  }

  void clearTable() {
    selectedTableId.value = "";
    selectedTableName.value = "";
    selectedChairCount.value = 0;
    selectedAreaId.value = 0;
    selectedAreaName.value = "";
    selectedPriceGroupId.value = 0;

    try {
      if (Get.isRegistered<TablesController>()) {
        Get.find<TablesController>().fetchTables();
      }
    } catch (e) {
      debugPrint("Error refreshing tables: $e");
    }
    _clearDashboardSearch();
  }

  void handleOrderTypeChange(OrderType newType) {
    if (newType != OrderType.dineIn) {
      if (selectedTableId.isNotEmpty || selectedPriceGroupId.value != 0) {
        final int oldPriceGroupId = selectedPriceGroupId.value;
        clearTable();
        if (oldPriceGroupId != 0 && cartItems.isNotEmpty) {
          recalculateCartRatesForPriceGroup(0);
        }
      }
    }
  }

  Map<String, dynamic> _buildProcessingTable(OrderModel order) {
    return {
      "rt_id": int.tryParse(order.tableId),
      "rt_area_id": order.areaId,
      "rt_name": order.tableName,
      "rt_seat_count": order.chairNumber,
      "rt_status": 1,
      "prcgrp_id": order.priceGroupId,

      /// 🔥 IMPORTANT → existing order identity
      "sq_id": int.tryParse(order.id),
      "sq_inv_no": int.tryParse(order.invNo),
      "sales_odr_branch_inv": order.branchInv, // ✅ Added
      /// Optional but safe
      "created_at": order.createdAt.toIso8601String(),
      "total_amount": order.totalAmount,
      "cust_name": order.customerName,
      "sale_agent": selectedCaptainId.value,
    };
  }

  void startEditingOrder(
    OrderModel order, {
    bool clearWhenCashierCloses = false,
  }) {
    clearEditingOnCashierClose = clearWhenCashierCloses;
    editingOrderId.value = order.id;
    editingInvNo.value = order.invNo;
    editingBranchInv.value = order.branchInv ?? ""; // ✅ Added
    editingTokenNo.value = order.tokenNo ?? "";
    _editingHubRevision = order.hubRevision;
    wasDraft.value = order.sales_odr_pos_status == 0;
    setCaption(order.captainId, order.captainName ?? '');
    _ensureCaptainSelected();
    final originalItemsForKot = <OrderItem>[];
    editingOrderFullData = _buildProcessingTable(order);

    assert(() {
      final live = order.items.where((i) => !i.isRemoved);
      final keys = live.map((i) => '${i.product.id}_${i.unit.unitId}_${i.notes}');
      if (keys.toSet().length != keys.length) {
        log('⚠️ Duplicate live rows in order ${order.invNo}: check flags filtering');
      }
      return true;
    }());

    // Store original metadata
    originalTableId.value = order.tableId;
    originalChairCount.value = order.chairNumber;
    originalOrderType.value = order.sales_odr_order_type;

    setTable(
      tableId: order.tableId,
      tableName: order.tableName,
      chairCount: order.chairNumber,
      areaId: order.areaId ?? 0,
      areaName: order.areaName ?? "",
      priceGroupId: order.priceGroupId ?? 0,
    );

    clearCart();

    for (var item in order.items) {
      if (item.isRemoved) continue;
      // Clone addons with their original state
      // In startEditingOrder, replace the cloning block:
      log(
        "EDIT LOAD → ${item.product.name} qty=${item.quantity} "
        "priceAtOrder=${item.priceAtOrder} unit.rate=${item.unit.rate} "
        "unit.base=${item.unit.unitBaseQty} product.price=${item.product.price} "
        "unitId=${item.unitId ?? item.unit.unitId}",
      );
      final Map<int, List<AddonModel>> grouped = {};
      for (final a in item.selectedAddons) {
        grouped.putIfAbsent(a.prdId, () => []).add(a);
      }

      final clonedAddons = grouped.values.map((rows) {
        final paid = rows.firstWhereOrNull((r) => r.price > 0) ?? rows.first;
        final totalQty = rows.fold<int>(0, (s, r) => s + r.quantity.value);
        return AddonModel(
          id: paid.id,
          subId: paid.subId, // paid row's subId
          prdId: paid.prdId,
          prdaddon_flags: paid.prdaddon_flags,
          name: paid.name,
          price: paid.price,
          unitDisplay: paid.unitDisplay,
          unitId: paid.unitId,
          taxCatId: paid.taxCatId,
          taxPer: paid.taxPer,
          unitBaseQty: paid.unitBaseQty,
          initialQty: totalQty, // 1 free + 2 paid = 3
          isDefault: paid.isDefault,
          freeQty: paid.freeQty,
        );
      }).toList();

      // raw rows, NOT grouped: each keeps its own subId and qty
      final rawOriginals = item.selectedAddons
          .map(
            (r) => AddonModel(
              id: r.id,
              subId: r.subId,
              prdId: r.prdId,
              prdaddon_flags: r.prdaddon_flags,
              name: r.name,
              price: r.price,
              unitDisplay: r.unitDisplay,
              unitId: r.unitId,
              taxCatId: r.taxCatId,
              taxPer: r.taxPer,
              unitBaseQty: r.unitBaseQty,
              initialQty: r.initialQty,
              isDefault: r.isDefault,
              freeQty: r.freeQty,
            ),
          )
          .toList();

      final freeAddonOriginals = item.unit.existAddOns
          .where((ea) => ea.prdaddon_flags == 1 && ea.subId != null)
          .where(
            (ea) =>
                !rawOriginals.any((r) => r.prdId == ea.prdId && r.price == 0),
          )
          .map(
            (ea) => AddonModel(
              id: ea.id,
              subId: ea.subId,
              prdId: ea.prdId,
              prdaddon_flags: ea.prdaddon_flags,
              name: ea.name,
              price: 0,
              unitDisplay: ea.unitDisplay,
              unitId: ea.unitId,
              taxCatId: ea.taxCatId,
              taxPer: ea.taxPer,
              unitBaseQty: ea.unitBaseQty,
              initialQty: ea.freeQty > 0
                  ? item.quantity * ea.freeQty
                  : item.quantity,
              isDefault: 1,
              freeQty: ea.freeQty,
            ),
          )
          .toList();

      final originalAddonCopy = [...rawOriginals, ...freeAddonOriginals];

      // Some orders store an existing free add-on on the unit.
      // Use the same saved add-on quantities for the KOT and order update.
      originalItemsForKot.add(
        OrderItem(
          subId: item.subId,
          product: item.product,
          unit: item.unit,
          selectedAddons: originalAddonCopy.map((addon) => addon.copyWith()).toList(),
          addonParentPrdId: item.addonParentPrdId,
          addonParentUnitId: item.addonParentUnitId,
          unitId: item.unitId,
          tokenPrinterId: item.tokenPrinterId,
          addonSubIdMap: item.addonSubIdMap,
          quantity: item.quantity,
          priceAtOrder: item.priceAtOrder,
          isKotModified: item.isKotModified,
          cgstRate: item.cgstRate,
          sgstRate: item.sgstRate,
          notes: item.notes,
        ),
      );

      cartItems.add(
        CartItem(
          subId: item.subId,
          addonprntId: item.addonParentPrdId,
          addonuntId: item.addonParentUnitId,
          originalUnitId: item.unitId, // Store original unit ID
          originalBaseQty: item.unit.unitBaseQty, // Store original base_qty
          product: item.product,
          unit: item.unit,
          selectedAddons: clonedAddons,
          originalAddons: originalAddonCopy,
          qty: item.quantity,
          initialQty: item.quantity,
          priceAtAdd: item.unit.rate,
          note: item.notes,
        ),
      );
    }
    originalItems.assignAll(originalItemsForKot);
    cartItems.refresh();
    _rehydrateUnits();
  }

  void stopEditingPaidOrder(String orderId) {
    if (orderId.isEmpty || editingOrderId.value != orderId) return;
    stopEditing();
  }

  void stopEditing() {
    clearEditingOnCashierClose = false;
    editingOrderId.value = "";
    editingTokenNo.value = "";
    _editingHubRevision = null;
    originalRawSubItems = [];
    editingInvNo.value = "";
    editingBranchInv.value = ""; // ✅ Added
    wasDraft.value = false;
    originalItems.clear();
    originalTableId.value = "";
    originalChairCount.value = 0;
    originalOrderType.value = 0;
    clearCart();
    clearTable();
    clearCaptain();
  }

  bool get hasSelectedTable => selectedTableId.value.isNotEmpty;

  void addItem(FoodItemModel product) {}

  void addItemWithDetails(
    FoodItemModel product,
    ProductUnit unit,
    List<AddonModel> addons, {
    String note = '',
  }) {
    if (blockIfProcessing()) return;
    // 1) match deleted row WITHOUT comparing addons/note
    final existingDeletedIndex = cartItems.indexWhere((item) =>
    item.isDeleted.value &&
        item.subId != null &&
        item.product.id == product.id &&
        item.unit.unitId == unit.unitId);

    if (existingDeletedIndex != -1) {
      final existingItem = cartItems[existingDeletedIndex];
      existingItem.isDeleted.value = false;
      existingItem.quantity.value = 1;
      existingItem.priceAtAdd.value = unit.rate;
      existingItem.unit = unit;
      existingItem.note.value = note;

      existingItem.selectedAddons
        ..clear()
        ..addAll(addons.map((a) => AddonModel(
          id: a.id,
          prdId: a.prdId,
          prdaddon_flags: a.prdaddon_flags,
          name: a.name,
          price: a.price,
          unitDisplay: a.unitDisplay,
          unitId: a.unitId,
          taxCatId: a.taxCatId,
          taxPer: a.taxPer,
          unitBaseQty: a.unitBaseQty,
          initialQty: a.quantity.value,
          freeQty: a.freeQty,
        )));

      // ❌ REMOVE this: it wipes the original subIds
      // existingItem.originalAddons = existingItem.selectedAddons.map((a) => a.copyWith()).toList();

      cartItems.refresh();
      showSafeSnackbar("Added to Cart",
          "${product.name} (${unit.unitDisplay}) added back successfully");
      return;
    }

    final existingIndex = cartItems.indexWhere((item) {
      bool sameProduct = item.product.id == product.id;
      bool sameUnit = item.unit.unitId == unit.unitId;
      bool sameAddons = _areAddonsEqual(item.selectedAddons, addons);
      bool sameNote = item.note.value == note;
      return sameProduct &&
          sameUnit &&
          sameAddons &&
          sameNote &&
          !item.isDeleted.value;
    });

    if (existingIndex != -1) {
      updateQuantity(
        cartItems[existingIndex],
        cartItems[existingIndex].quantity.value + 1,
      );
    } else {
      cartItems.add(
        CartItem(
          product: product,
          unit: unit,
          note: note, // ← new
          selectedAddons: List.from(
            addons.map(
              (a) => AddonModel(
                id: a.id,
                prdId: a.prdId,
                prdaddon_flags: a.prdaddon_flags,
                name: a.name,
                price: a.price,
                unitDisplay: a.unitDisplay,
                unitId: a.unitId,
                taxCatId: a.taxCatId,
                taxPer: a.taxPer,
                unitBaseQty: a.unitBaseQty,
                initialQty: a.quantity.value,
                freeQty: a.freeQty,
              ),
            ),
          ),
        ),
      );
    }
  }

  // Helper method to compare addons
  bool _areAddonsEqual(List<AddonModel> addons1, List<AddonModel> addons2) {
    if (addons1.length != addons2.length) return false;

    final sorted1 = List<AddonModel>.from(addons1)
      ..sort((a, b) => a.prdId.compareTo(b.prdId));
    final sorted2 = List<AddonModel>.from(addons2)
      ..sort((a, b) => a.prdId.compareTo(b.prdId));

    for (int i = 0; i < sorted1.length; i++) {
      if (sorted1[i].prdId != sorted2[i].prdId) return false;
      if (sorted1[i].quantity.value != sorted2[i].quantity.value) return false;
    }
    return true;
  }

  Future<void> recalculateCartRatesForPriceGroup(int newPriceGroupId) async {
    for (final item in cartItems.toList()) {
      if (item.isDeleted.value) continue;
      final int productId = int.tryParse(item.product.id) ?? 0;
      if (productId == 0) continue;

      try {
        final productMap = await _dbHelper.getProductById(
          item.product.id,
          priceGroupId: newPriceGroupId,
        );
        if (productMap != null) {
          item.product = FoodItemModel.fromJson(productMap);
        }

        final Map<String, double>? rateMap = await _dbHelper.getStockUnitRate(
          productId,
          item.unit.unitId,
          newPriceGroupId,
        );

        double customRate = 0.0;
        if (rateMap != null) {
          customRate = rateMap['sur_unit_rate'] ?? 0.0;
          if (customRate <= 0) {
            customRate = rateMap['sur_unit_rate2'] ?? 0.0;
          }
        }

        if (customRate <= 0) {
          final rows = await _dbHelper.getBulkProductUnits(productId);
          final row = rows.firstWhereOrNull(
            (r) => (r['produnit_unit_id'] as num?)?.toInt() == item.unit.unitId,
          );
          if (row != null) {
            final cat = ProductUnit.fromJson(Map<String, dynamic>.from(row));
            customRate = cat.rate > 0
                ? cat.rate
                : item.product.price * cat.unitBaseQty;
            item.unit = cat.copyWith(rate: customRate);
          } else {
            customRate = item.product.price * item.unit.unitBaseQty;
            item.unit = item.unit.copyWith(rate: customRate);
          }
        } else {
          item.unit = item.unit.copyWith(rate: customRate);
        }

        item.priceAtAdd.value = item.unit.rate;
      } catch (e) {
        debugPrint("Error recalculating rate for ${item.product.name}: $e");
      }
    }
    cartItems.refresh();
  }

  Future<void> _rehydrateUnits() async {
    for (final ci in cartItems.toList()) {
      final prdId = int.tryParse(ci.product.id) ?? 0;
      if (prdId == 0) continue;
      final rows = await _dbHelper.getBulkProductUnits(prdId);
      final row = rows.firstWhereOrNull(
        (r) => (r['produnit_unit_id'] as num?)?.toInt() == ci.unit.unitId,
      );
      if (row == null) continue;
      final cat = ProductUnit.fromJson(Map<String, dynamic>.from(row));
      // keep the rate that was actually charged; take everything else from the catalog
      ci.unit = cat.copyWith(rate: ci.priceAtAdd.value);
    }
    cartItems.refresh();
  }

  void updateItemDetails(
    CartItem item,
    ProductUnit unit,
    List<AddonModel> addons, {
    String note = '',
  }) {
    if (blockIfProcessing()) return;
    item.unit = unit;
    item.priceAtAdd.value = unit.rate;
    item.note.value = note;
    // Build a set of prdIds that are still selected (qty > 0)
    final selectedPrdIds = addons.map((a) => a.prdId).toSet();

    // Remove addons that are no longer selected
    item.selectedAddons.removeWhere(
      (existing) => !selectedPrdIds.contains(existing.prdId),
    );

    // Update or add remaining addons
    for (var newAddon in addons) {
      final index = item.selectedAddons.indexWhere(
        (a) => a.prdId == newAddon.prdId,
      );

      if (index != -1) {
        // Update quantity
        item.selectedAddons[index].quantity.value = newAddon.quantity.value;
      } else {
        // Add new addon
        item.selectedAddons.add(
          AddonModel(
            id: newAddon.id,
            prdId: newAddon.prdId,
            prdaddon_flags: newAddon.prdaddon_flags,
            name: newAddon.name,
            price: newAddon.price,
            unitDisplay: newAddon.unitDisplay,
            unitId: newAddon.unitId,
            taxCatId: newAddon.taxCatId,
            taxPer: newAddon.taxPer,
            unitBaseQty: newAddon.unitBaseQty,
            initialQty: newAddon.quantity.value,
            freeQty: newAddon.freeQty,
          ),
        );
      }
    }

    cartItems.refresh();
    showSafeSnackbar("Item Updated", "${item.product.name} details updated");
  }

  Future<bool> ensureHubReachable() async {
    if (!isLocalHubClient) return true;

    final ip = DeviceConfig.hostIp?.trim();
    if (ip != null && ip.isNotEmpty && DeviceConfig.hasAuthToken) {
      try {
        final status = await LocalHubClient.instance
            .testConnection(hostIp: ip, port: DeviceConfig.hostPort)
            .timeout(const Duration(seconds: 3));
        final hostId = status['hostDeviceId']?.toString();
        final expectedHostId = DeviceConfig.hostDeviceId;
        if (hostId != null &&
            hostId.isNotEmpty &&
            (expectedHostId == null || hostId == expectedHostId)) {
          if (expectedHostId == null) {
            await DeviceConfig.setHostDeviceId(hostId);
          }
          if (Get.isRegistered<DashboardController>()) {
            await Get.find<DashboardController>().applyHostVat(status, ip);
          }
          return true;
        }
      } catch (_) {
        // Let the cashier reconnect from the order screen.
      }
    }
    return _showHubReconnectDialog();
  }

  bool _isHubConnectionError(Object error) =>
      error is TimeoutException ||
      error is SocketException ||
      error is ClientException;

  Future<bool> _showHubReconnectDialog({bool checkOrder = false}) async {
    final form = GlobalKey<FormState>();
    var ip = DeviceConfig.hostIp ?? '';
    var connecting = false;
    String? error;
    final result = await Get.dialog<bool>(
      StatefulBuilder(
        builder: (context, setState) {
          Future<void> connect() async {
            if (connecting || !form.currentState!.validate()) return;
            setState(() {
              connecting = true;
              error = null;
            });
            try {
              await Get.find<SettingsController>().reconnectToHub(ip.trim());
              if (context.mounted) Navigator.of(context).pop(true);
            } catch (e) {
              if (!context.mounted) return;
              setState(() {
                connecting = false;
                error = e is HubIdentityMismatch
                    ? 'This IP does not match the saved Main Cashier.'
                    : 'Could not connect to the Main Cashier. '
                          'Check the IP and make sure both devices are on the same network.';
              });
            }
          }

          return PopScope(
            canPop: !connecting,
            child: AlertDialog(
              title: const Text('Reconnect to host'),
              content: SingleChildScrollView(
                child: Form(
                  key: form,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        checkOrder
                            ? 'The Main Cashier did not confirm the update. '
                                  'Reconnect and check the order list before retrying.'
                            : 'Enter the Main Cashier IP to continue with this order.',
                      ),
                      const SizedBox(height: 12),
                      TextFormField(
                        initialValue: ip,
                        enabled: !connecting,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(
                          labelText: 'Host IP address',
                          hintText: '192.168.1.10',
                        ),
                        onChanged: (value) => ip = value,
                        onFieldSubmitted: (_) => connect(),
                        validator: (value) {
                          final address = InternetAddress.tryParse(
                            value?.trim() ?? '',
                          );
                          return address?.type == InternetAddressType.IPv4
                              ? null
                              : 'Enter a valid IPv4 address.';
                        },
                      ),
                      if (error != null) ...[
                        const SizedBox(height: 8),
                        Text(
                          error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              actions: [
                TextButton(
                  onPressed: connecting
                      ? null
                      : () => Navigator.of(context).pop(false),
                  child: const Text('Cancel'),
                ),
                FilledButton(
                  onPressed: connecting ? null : connect,
                  child: Text(connecting ? 'Connecting…' : 'Connect'),
                ),
              ],
            ),
          );
        },
      ),
      barrierDismissible: false,
    );
    return result == true;
  }

  void updateQuantity(CartItem item, int newQty) {
    if (blockIfProcessing()) return;
    final int oldQty = item.quantity.value;
    if (newQty <= 0) {
      newQty =
          0; // Allow 0 to handle deletion logic if needed, but usually clamped to 1
    }

    if (newQty != oldQty && oldQty > 0) {
      for (var addon in item.selectedAddons) {
        if (newQty == 0) {
          addon.quantity.value = 0;
          continue;
        }
        final int free = item._resolvedFreeQty(addon);
        if (free > 0) {
          // keep any paid overflow the user added above the free limit
          final int overflow = (addon.quantity.value - free * oldQty).clamp(
            0,
            99999,
          );
          addon.quantity.value = free * newQty + overflow;
        } else if (addon.price == 0 || addon.isDefault == 1) {
          final int scaled = (addon.quantity.value * newQty / oldQty).round();
          addon.quantity.value = scaled < 1 ? 1 : scaled;
        }
      }
    }

    item.quantity.value = newQty;

    // If quantity reaches 0, mark as deleted if editing, or remove if new
    if (newQty == 0) {
      removeItem(item);
    }

    cartItems.refresh();
  }

  void removeItem(CartItem item) {
    if (blockIfProcessing()) return;
    if (isEditing && item.subId != null) {
      // Mark the parent item as deleted
      item.isDeleted.value = true;
      item.quantity.value = 0; // Ensure quantity is 0

      // Also mark all addons for deletion by setting their quantity to 0
      for (var addon in item.selectedAddons) {
        addon.quantity.value = 0;
      }

      cartItems.refresh();
    } else {
      cartItems.remove(item);
    }
  }

  void decreaseQuantity(CartItem item) {
    if (blockIfProcessing()) return;
    if (item.quantity.value > 1) {
      updateQuantity(item, item.quantity.value - 1);
    } else {
      // Validation message instead of removal
      showSafeSnackbar(
        "Quantity Warning",
        "Minimum quantity is 1. Tap the delete icon to remove the item.",
      );
    }
  }

  void removeAddon(CartItem item, AddonModel addon) {
    if (blockIfProcessing()) return;
    item.selectedAddons.remove(addon);
    cartItems.refresh();
  }

  void decreaseAddonQuantity(CartItem item, AddonModel addon) {
    if (blockIfProcessing()) return;
    if (addon.quantity.value > 1) {
      addon.quantity.value--;
    } else {
      // Validation message instead of removal for addons if desired,
      // but usually addons can be removed via decrease if they are optional.
      // Keeping it consistent with parent item:
      showSafeSnackbar(
        "Quantity Warning",
        "Minimum quantity is 1. Tap the remove icon if you want to delete this addon.",
      );
    }
    cartItems.refresh();
  }

  void discardCart() {
    if (blockIfProcessing()) return;
    if (isEditing) {
      stopEditing();
    } else {
      clearCart();
    }
  }

  void clearCart() {
    cartItems.clear();
    _pendingOrderUuid = null;
  }

  double get totalAmount => cartItems
      .where((i) => !i.isDeleted.value)
      .fold(0.0, (sum, item) => sum + item.subtotal);
  double get totalTaxAmount => cartItems
      .where((i) => !i.isDeleted.value)
      .fold(0.0, (sum, item) => sum + item.totalTax);
  double get grandTotal => totalAmount + totalTaxAmount;
  int get totalItemsCount => cartItems
      .where((i) => !i.isDeleted.value)
      .fold(0, (sum, item) => sum + item.quantity.value);

  // Add as a private method in CartController
  Future<int> _resolveRealUnitId(String prdId, int currentUnitId) async {
    if (currentUnitId != 0) return currentUnitId;
    final int prdIdInt = int.tryParse(prdId) ?? 0;
    if (prdIdInt == 0) return currentUnitId;

    final rows = await _dbHelper.getBulkProductUnits(prdIdInt);
    final validRow = rows.firstWhereOrNull(
      (r) =>
          (r['produnit_unit_id'] as num?)?.toInt() != null &&
          (r['produnit_unit_id'] as num).toInt() != 0,
    );
    if (validRow != null) {
      return (validRow['produnit_unit_id'] as num).toInt();
    }
    return currentUnitId;
  }


  Future<bool?> _isNeverSynced(String id) async {
    // Hub device: its own DB is the source of truth
    if (!isLocalHubClient) {
      final db = await _dbHelper.database;
      final rows = await db.query(
        'orders',
        columns: ['server_id'],
        where: 'uuid = ? OR server_id = ?',
        whereArgs: [id, id],
        limit: 1,
      );
      if (rows.isEmpty && DeviceConfig.isOnline) {
        // A cache miss is not proof that a live order needs creating.
        if ((int.tryParse(editingInvNo.value) ?? 0) > 0) return false;
        showSafeSnackbar('error'.tr, HubOrderConflict.message);
        return null;
      }
      if (rows.isEmpty) return true;
      final sid = rows.first['server_id']?.toString() ?? '';
      return sid.isEmpty || sid.startsWith('ORD-');
    }

    // Client device: this read can safely be retried after reconnecting.
    Future<Map<String, dynamic>> fetch() =>
        LocalHubClient.instance.fetchOrderDetails(
          hostIp: DeviceConfig.hostIp!,
          port: DeviceConfig.hostPort,
          orderId: id,
        );
    Map<String, dynamic> res;
    try {
      res = await fetch();
    } catch (e) {
      if (!_isHubConnectionError(e)) rethrow;
      if (!await _showHubReconnectDialog()) return null;
      res = await fetch();
    }
    final data = res['data'];
    if (res['success'] != true || data is! Map)
      return true; // hub doesn't have it yet
    final sid = data['server_id']?.toString() ?? '';
    return sid.isEmpty || sid.startsWith('ORD-');
  }

  Future<({
      List<Map<String, dynamic>> saleItems,
      List<Map<String, dynamic>> localItems,
      double totalTax,
      double totalWithTax,
    })> _buildCreateItems(bool isVatDisabled, String orderUuid) async {
    final List<Map<String, dynamic>> saleItems = [];
    final List<Map<String, dynamic>> localItems = [];
    double totalTax = 0;
    double totalWithTax = 0;

    for (var item in cartItems.where((i) => !i.isDeleted.value)) {
      final int resolvedUnitId = await _resolveRealUnitId(
        item.product.id,
        item.unit.unitId,
      );
      if (resolvedUnitId != item.unit.unitId) {
        log("⚠️ Resolved unit_id 0 → $resolvedUnitId for ${item.product.name}");
        item.unit = item.unit.copyWith(unitId: resolvedUnitId);
      }
      double itemRate = item.priceAtAdd.value;
      double itemTaxPer = isVatDisabled ? 0 : item.product.prd_tax;
      int itemQty = item.quantity.value;
      double itemSubtotal = itemRate * itemQty;
      double itemTaxAmount = isVatDisabled ? 0 : (itemRate * itemTaxPer) / 100;
      double itemTotalWithTax = isVatDisabled
          ? itemSubtotal
          : (itemRate + itemTaxAmount) * itemQty;
      totalTax += isVatDisabled ? 0 : itemTaxAmount * itemQty;
      totalWithTax += itemTotalWithTax;

      saleItems.add({
        "sales_ord_sub_id": "",
        "prd_name": item.product.name,
        "salesub_prd_id": int.tryParse(item.product.id),
        "salesub_rate": itemRate,
        "salesub_rate_tmp": itemRate,
        "salesub_price": itemRate,
        "salesub_tax": itemTaxAmount,
        "salesub_tax_per": isVatDisabled ? 0 : itemTaxPer,
        if (AppState.cmpTaxType != 1)
          "salesub_cgst_tax_per": isVatDisabled ? 0 : itemTaxPer / 2,
        if (AppState.cmpTaxType != 1)
          "salesub_sgst_tax_per": isVatDisabled ? 0 : itemTaxPer / 2,
        "salesub_qty": itemQty,
        "count": itemQty,
        "sale_total_amount": itemTotalWithTax,
        "salesub_tax_amnt": itemTaxAmount * itemQty,
        "base_qty": item.unit.unitBaseQty,
        "item_disc": 0,
        "salesub_unit_id": item.unit.unitId,
        "prd_tax_cat_id": item.product.taxCatId,
        "salesub_gd_id": 0,
        "salesub_unit_display": item.unit.unitDisplay,
        "taxvalperqty": itemTaxAmount,
        "salesub_amnt": itemSubtotal,
        "is_addon": 0,
        "addon_parent_prd_id": null,
        "addon_parent_unit_id": null,
        "cat_token_printer": item.product.tokenPrinterId,
        "item_desc": item.note.value,
      });

      localItems.add({
        "order_uuid": orderUuid,
        "product_id": item.product.id,
        "name": item.product.name,
        "quantity": itemQty,
        "price": itemRate,
        "tax": itemTaxAmount * itemQty,
        "subtotal": itemTotalWithTax,
        "is_printed": 0,
        "notes": item.note.value,
      });

      final Map<int, AddonModel> allAddons = {};
      for (var ea in item.unit.existAddOns) {
        if (ea.prdaddon_flags == 1) {
          allAddons[ea.prdId] = ea;
        }
      }
      for (var sa in item.selectedAddons) {
        allAddons[sa.prdId] = sa;
      }

      for (var addon in allAddons.values) {
        final existSource = item.unit.existAddOns.firstWhereOrNull(
          (ea) => ea.prdId == addon.prdId,
        );
        final int resolvedFreeQty = existSource?.freeQty ?? addon.freeQty;
        final bool isUserSelected = item.selectedAddons.any(
          (sa) => sa.prdId == addon.prdId,
        );

        int totalQty = addon.quantity.value;
        if (!isUserSelected && resolvedFreeQty > 0) {
          totalQty =
              item.quantity.value * resolvedFreeQty; // always mirror parent qty
        }

        if (totalQty <= 0) continue;
        int freeQtyLimit;
        if (resolvedFreeQty > 0) {
          freeQtyLimit = resolvedFreeQty * item.quantity.value;
        } else if (addon.price == 0) {
          freeQtyLimit = totalQty; // pure free addon: everything is free
        } else {
          freeQtyLimit = 0;
        }
        int freePart = totalQty < freeQtyLimit ? totalQty : freeQtyLimit;
        int paidPart = totalQty - freePart;
        // final existSource = item.unit.existAddOns.firstWhereOrNull((ea) => ea.prdId == addon.prdId);
        final double catalogPrice =
            (existSource != null && existSource.price > 0)
            ? existSource.price
            : addon.price;
        // final bool isUserSelected = item.selectedAddons.any((sa) => sa.prdId == addon.prdId,);
        double paidRate = catalogPrice;
        if (paidPart > 0) {
          if (addon.price == 0 && addon.freeQty > 0 && freePart < totalQty) {
            paidRate = catalogPrice;
            log(
              "ADDON ${addon.name} total=$totalQty free=$freePart paid=$paidPart "
              "paidRate=$paidRate catalog=$catalogPrice addon.price=${addon.price} freeQty=$resolvedFreeQty",
            );
          } else if (isUserSelected && addon.price > 0) {
            paidRate = addon.price;
          } else if (paidRate == 0 && catalogPrice > 0) {
            paidRate = catalogPrice;
          }
        }

        // Free portion entry (rate 0)
        if (freePart > 0) {
          double rate = 0;
          double taxPer = isVatDisabled ? 0 : addon.taxPer;
          double taxAmntPerUnit = 0; // rate is 0

          saleItems.add({
            "sales_ord_sub_id": "",
            "prd_name": addon.name,
            "salesub_prd_id": addon.prdId,
            "salesub_rate": rate,
            "salesub_rate_tmp": rate,
            "salesub_price": rate,
            "salesub_tax": taxAmntPerUnit,
            "salesub_tax_per": isVatDisabled ? 0 : taxPer,
            if (AppState.cmpTaxType != 1)
              "salesub_cgst_tax_per": isVatDisabled ? 0 : taxPer / 2,
            if (AppState.cmpTaxType != 1)
              "salesub_sgst_tax_per": isVatDisabled ? 0 : taxPer / 2,
            "salesub_qty": freePart,
            "count": freePart,
            "sale_total_amount": 0,
            "salesub_tax_amnt": 0,
            "base_qty": addon.unitBaseQty,
            "item_disc": 0,
            "salesub_unit_id": addon.unitId,
            "prd_tax_cat_id": addon.taxCatId,
            "salesub_gd_id": 0,
            "salesub_unit_display": addon.unitDisplay,
            "taxvalperqty": 0,
            "salesub_amnt": 0,
            "is_addon": 1,
            "addon_parent_prd_id": int.tryParse(item.product.id),
            "addon_parent_unit_id": item.unit.unitId,
            "is_default": 1,
            "item_desc": "",
          });

          localItems.add({
            "order_uuid": orderUuid,
            "product_id": addon.prdId.toString(),
            "name": addon.name,
            "quantity": freePart,
            "price": 0.0,
            "tax": 0.0,
            "subtotal": 0.0,
            "is_printed": 0,
            "notes": item.note.value,
          });
        }

        if (paidPart > 0) {
          double rate = addon.price;
          double taxPer = isVatDisabled ? 0 : addon.taxPer;
          double taxAmntPerUnit = (rate * taxPer) / 100;
          double subtotal = rate * paidPart;
          double totalWithTaxLine = (rate + taxAmntPerUnit) * paidPart;

          saleItems.add({
            "sales_ord_sub_id": "",
            "prd_name": addon.name,
            "salesub_prd_id": addon.prdId,
            "salesub_rate": rate,
            "salesub_rate_tmp": rate,
            "salesub_price": rate,
            "salesub_tax": taxAmntPerUnit,
            "salesub_tax_per": isVatDisabled ? 0 : taxPer,
            if (AppState.cmpTaxType != 1)
              "salesub_cgst_tax_per": isVatDisabled ? 0 : taxPer / 2,
            if (AppState.cmpTaxType != 1)
              "salesub_sgst_tax_per": isVatDisabled ? 0 : taxPer / 2,
            "salesub_qty": paidPart,
            "count": paidPart,
            "sale_total_amount": totalWithTaxLine,
            "salesub_tax_amnt": taxAmntPerUnit * paidPart,
            "base_qty": addon.unitBaseQty,
            "item_disc": 0,
            "salesub_unit_id": addon.unitId,
            "prd_tax_cat_id": addon.taxCatId,
            "salesub_gd_id": 0,
            "salesub_unit_display": addon.unitDisplay,
            "taxvalperqty": taxAmntPerUnit,
            "salesub_amnt": subtotal,
            "is_addon": 1,
            "addon_parent_prd_id": int.tryParse(item.product.id),
            "addon_parent_unit_id": item.unit.unitId,
            "item_desc": "",
          });

          localItems.add({
            "order_uuid": orderUuid,
            "product_id": addon.prdId.toString(),
            "name": addon.name,
            "quantity": paidPart,
            "price": rate,
            "tax": taxAmntPerUnit * paidPart,
            "subtotal": totalWithTaxLine,
            "is_printed": 0,
            "notes": item.note.value,
          });
          totalTax += taxAmntPerUnit * paidPart;
          totalWithTax += totalWithTaxLine;
        }
      }
    }
    return (
      saleItems: saleItems,
      localItems: localItems,
      totalTax: totalTax,
      totalWithTax: totalWithTax,
    );
  }

  List<Map<String, dynamic>> _customerArray(Map<String, dynamic>? c) {
    if (c == null) return [];
    return [
      {
        "cust_id": c['cust_id'],
        "ledger_id": c['ledger_id'],
        "name": c['name'],
        "mobile": c['mobile'],
        "address": c['address'] ?? c['cust_home_addr'] ?? c['dflt_delvry_addr'],
        "vat_no": c['vat_no'],
        "email": c['email'],
      },
    ];
  }

  String? _pendingOrderUuid;

  Map<String, dynamic> _attachOrderRequestFallbacks(
    Map<String, dynamic> response,
    Map<String, dynamic> request,
  ) {
    final dynamic message = response['message'];
    final bool previewInMessage =
        message is Map && message['preview'] is Map;
    final bool previewAtRoot = response['preview'] is Map;
    final dynamic rawPreview = previewInMessage
        ? message['preview']
        : previewAtRoot
        ? response['preview']
        : response;
    final preview = Map<String, dynamic>.from(rawPreview as Map);
    final rawTable = request['res_table'];
    final table = rawTable is Map ? rawTable : const <String, dynamic>{};

    preview['sales_odr_pos_status'] ??= request['res_status'];
    preview['sales_odr_total'] ??= request['sq_total'];
    preview['sales_odr_tax'] ??= request['sq_tax'];
    preview['sales_odr_order_type'] ??= request['pos_odr_type'];
    preview['sales_odr_no_seats'] ??= request['no_seats'];
    preview['sales_odr_table_id'] ??= table['rt_id'];
    preview['sales_odr_table_name'] ??=
        request['table_name'] ?? table['rt_name'];
    preview['sales_odr_date'] ??= request['saleqt_date'];
    preview['sale_agent'] ??= request['sale_agent'];
    preview['vat_no'] ??= request['vat_no'];
    if ((preview['agent_name']?.toString().trim() ?? '').isEmpty &&
        selectedCaptainName.value.isNotEmpty) {
      preview['agent_name'] = selectedCaptainName.value;
    }

    if (previewInMessage) {
      response['message'] = {
        ...Map<String, dynamic>.from(message as Map),
        'preview': preview,
      };
    }
    response['preview'] = preview;
    return response;
  }

  bool _showOnlineOrderRejection(Map<String, dynamic> response) {
    final message = response['message'];
    final preview = response['preview'];
    final previewMessage = preview is Map ? preview['message'] : null;
    for (final result in [message, previewMessage]) {
      if (result is Map && (result['status']?.toString() == '0' ||
          result['status'] == false)) {
        _showOrderRejection(result['msg']?.toString() ?? 'The server rejected the order.');
        return true;
      }
    }
    return false;
  }

  void _showOrderRejection(String message) {
    showSafeSnackbar("Order Not Saved", message);
    if (Get.isRegistered<TablesController>()) {
      unawaited(Get.find<TablesController>().fetchTables(silent: true));
    }
  }

  Future<bool> _prepareRequiredPrinting(
    Map<String, dynamic> preview, {
    required bool printBill,
    required bool online,
    Future<bool> Function(Map<String, dynamic>)? printPayment,
  }) async {
    String? missingAssignment;
    try {
      final printer = Get.find<PrinterController>();
      bool printed;
      if (printPayment != null) {
        printed = online
            ? await printer.checkReceiptPrinterForOrder()
            : await printPayment(preview);
      } else {
        final order = Get.find<OrdersController>().parseOrderResponse(preview);
        printed = order.items.isNotEmpty && await printer.printKOT(
          order,
          oldItems: isEditing && !wasDraft.value ? originalItems : null,
          suppressDuplicates: false,
          checkConnections: online,
          includeReceipt: online && printBill,
          onMissingAssignment: (message) => missingAssignment = message,
        );
        if (printed && printBill && !online) {
          printed = await printer.printReceipt(order, 0, 0, isBill: true);
        }
      }
      if (printed) return true;
    } catch (e) {
      log('Required printing preparation failed: $e');
    }
    await Get.dialog<void>(
      AlertDialog(
        title: const Text('Printing required'),
        content: Text(
          missingAssignment == null
              ? 'The order was not saved. Make sure the printer is switched on, '
                'nearby, and has paper, then try the order again.'
              : 'The order was not saved.\n\n$missingAssignment',
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back<void>(),
            child: Text('close'.tr),
          ),
        ],
      ),
    );
    return false;
  }

  Future<Map<String, dynamic>?> placeOrder({
    bool isDraft = false,
    int? payType,
    double? cashAmt,
    double? cardAmt,
    int? cashLedgerId,
    int? bankLedgerId,
    bool isCompliment = false,
    double discountAmount = 0,
    double roundOffAmount = 0,
    int? customerId,
    bool? registerCustEnabled = false,
    Map<String, dynamic>? customerData,
    String? customerName,
    String? customerMobile,
    String? customerAddress,
    String? customerVat,
    bool isSplit = false,
    bool isBill = false,
    int? splitCount,
    List<double> splitAmounts = const [],
    bool printBill = false,
    Future<bool> Function(Map<String, dynamic>)? printPayment,
  }) async {
    final requiresPrinting = DeviceConfig.requireOrderPrinting;
    final operationMode = DeviceConfig.operationMode;
    try {
      final orderType = AppState.orderType;
      if (orderType == OrderType.dineIn && selectedTableId.value.isEmpty) {
        showSafeSnackbar("Error", "Please select a table and chair first.");
        return null;
      }
      if (!await ensureHubReachable()) return null;
      final now = DateTime.now();
      final dateStr = DateFormat('yyyy-MM-dd').format(now);
      final syncTime = "${DateFormat('yyMMddHHmmssSSS').format(now)}000";
      final orderUuid = _pendingOrderUuid ??= _generateUuid();
      final DashboardController dashboardController =
          Get.find<DashboardController>();
      final bool isVatDisabled = dashboardController.vatType.value == 1;

      final built = await _buildCreateItems(isVatDisabled, orderUuid);
      final List<Map<String, dynamic>> saleItems = built.saleItems;
      final List<Map<String, dynamic>> localItems = built.localItems;
      final double totalTax = built.totalTax;
      final double totalWithTax = built.totalWithTax;

      final double finalTotal = isCompliment
          ? 0
          : (totalWithTax - discountAmount + roundOffAmount).clamp(
              0,
              double.infinity,
            );
      final double finalDiscount = isCompliment ? totalWithTax : discountAmount;
      String? offlineToken;
      // final String? offlineToken = DeviceConfig.operationMode == OperationMode.local ? _nextOfflineToken() : null;

      final body = {
        "usr_id": int.tryParse(AppState.userId) ?? 0,
        "client_uuid": orderUuid,
        "is_mob_restaurant": 1,
        "is_online": DeviceConfig.operationMode == OperationMode.online ? 1 : 0,
        "cust_type": customerData != null ? "0" : "1",
        "cust_id": customerData,
        "cust_name": customerData?['name'] ?? customerName ?? "Cash Customer",
        "saleqt_date": dateStr,
        "sale_items": saleItems,
        "sq_total": finalTotal,
        "sales_cust_type": (registerCustEnabled == true) ? 1 : 0,
        "advance_amount": 0,
        "sale_pay_type": payType ?? 0,
        "balance_amount": 0,
        "sales_odr_token_no": ?offlineToken,
        // "sale_acc_ledger_id": cashLedgerId ?? 0,
        "sq_tax": totalTax,
        "cmp_tax": AppState.cmpTaxType,
        if (AppState.cmpTaxType != 1) "sq_cgst_tax": totalTax / 2,
        if (AppState.cmpTaxType != 1) "sq_sgst_tax": totalTax / 2,
        "inv_type": 2,
        "pos_odr_type": orderType.id,
        "address": customerAddress,
        "phone_no": customerMobile,
        "vat_no": customerVat,
        "no_seats": selectedChairCount.value,
        "sale_agent": selectedCaptainId.value ?? GetStorage().read('ledger_id'),
        "is_pos": true,
        "salesub_gd_id": 0,
        "res_table": {
          "rt_id": int.tryParse(selectedTableId.value),
          "rt_area_id": selectedAreaId.value,
          "rt_name": selectedTableName.value,
          "rt_seat_count": selectedChairCount.value,
          "rt_image": null,
          "rt_is_default": 0,
          "rt_avl_seat": selectedChairCount.value,
          "rt_status": 1,
          "prcgrp_id": selectedPriceGroupId.value,
        },
        "res_status": isDraft
            ? 0
            : isBill
            ? 2
            : (isCompliment || (payType != null && payType != 0))
            ? 3
            : 1,
        "sq_inv_no": isEditing ? int.tryParse(editingOrderId.value) ?? 0 : 0,
        "sq_disc": finalDiscount,
        "sale_acc_ledger_id": bankLedgerId ?? cashLedgerId,
        // ?? cashLedgerId ?? 0,
        "sale_acc_ledger_id_bank": bankLedgerId,
        "sale_acc_ledger_id_cash": cashLedgerId,
        "card_amnt": (payType == 3 || payType == 5)
            ? (cardAmt ?? finalTotal)
            : cardAmt,
        "cash_amnt": (payType == 2) ? (cashAmt ?? finalTotal) : cashAmt,
        "sales_roundoff": roundOffAmount,
        "table_name": selectedTableName.value,
        "sales_is_rest_pos": 1,
        "is_compliment": isCompliment ? 1 : 0,
        "is_pos_edit": isEditing,
        "is_split": isSplit,
        "split_amnt": isSplit
            ? splitAmounts.map((amount) => {"amount": amount}).toList()
            : [],
        "split_count": isSplit ? splitCount : null,
        "server_sync_time": syncTime,
      };

      if (kDebugMode) {
        final formattedBody = const JsonEncoder.withIndent('  ').convert(body);
        debugPrint('placeOrder body:\n$formattedBody');
      }

      if (requiresPrinting && !isDraft &&
          !await _prepareRequiredPrinting(
            _buildOfflineResponse(
              orderUuid: orderUuid,
              branchInv: '',
              tokenNo: offlineToken,
              body: body,
              totalWithTax: finalTotal,
              totalTax: totalTax,
              saleItems: saleItems,
              isDraft: false,
              now: now,
              isCompliment: isCompliment,
            ),
            printBill: printBill,
            online: operationMode == OperationMode.online || isLocalHubClient,
            printPayment: printPayment,
          )) {
        return {'print_blocked': true};
      }

      final deviceRole = DeviceConfig.role;

      if (operationMode == OperationMode.local) {
        final hubPayload = {
          ...body,
          "uuid": orderUuid,
          "created_by_device_id": DeviceConfig.deviceId,
          "agent_name": selectedCaptainName.value,
          "items": localItems,
          "created_at": now.toIso8601String(),
        };

        String resolvedBranchInv = '';
        try {
          if (deviceRole == DeviceRole.server) {
            // This device IS the hub — persist straight to the local DB.
            final result = await LocalHubOrderService.instance.createOrder(
              payload: hubPayload,
            );
            debugPrint("✅ LOCAL HOST ORDER SAVED: $result");
            final hostOrder = result['order'] as Map<String, dynamic>?;
            resolvedBranchInv = hostOrder?['branch_inv']?.toString() ?? '';
            offlineToken = hostOrder?['token_no']?.toString();
            body['hub_revision'] = hostOrder?['updated_at'] ?? hostOrder?['created_at'];
          } else {
            final hostIp = DeviceConfig.hostIp;
            if (hostIp == null || hostIp.trim().isEmpty) {
              showSafeSnackbar(
                "Local Hub Error",
                "Main Cashier IP is not configured.",
              );
              return null;
            }
            if (!DeviceConfig.hasAuthToken) {
              showSafeSnackbar(
                "Device Not Registered",
                "Please register this device with the Main Cashier.",
              );
              return null;
            }
            Future<Map<String, dynamic>> send(String ip) =>
                LocalHubClient.instance.createOrder(
                  order: hubPayload,
                  hostIp: ip,
                  port: DeviceConfig.hostPort,
                );

            Map<String, dynamic> hubResponse;
            try {
              hubResponse = await send(hostIp);
            } catch (e) {
              if (!_isHubConnectionError(e)) rethrow;
              if (!await _showHubReconnectDialog()) return null;
              // The host deduplicates creates by UUID, so reuse this payload.
              hubResponse = await send(DeviceConfig.hostIp!);
            }
            debugPrint("✅ LOCAL CLIENT ORDER SENT: $hubResponse");
            final hostOrder = hubResponse['order'] as Map<String, dynamic>?;
            resolvedBranchInv = hostOrder?['branch_inv']?.toString() ?? '';
            offlineToken = hostOrder?['token_no']?.toString();
            body['hub_revision'] = hostOrder?['updated_at'] ?? hostOrder?['created_at'];
          }
        } on HubSeatUnavailable catch (error) {
          _showOrderRejection(error.toString());
          return null;
        } catch (e) {
          log("❌ LOCAL ORDER SAVE FAILED: $e");
          showSafeSnackbar(
            "Order Not Placed",
            deviceRole == DeviceRole.client
                ? "Main Cashier did not confirm the order. Reconnect and check the order list before retrying."
                : "Could not save order.",
          );
          return null;
        }
        final syntheticResponse = _buildOfflineResponse(
          orderUuid: orderUuid,
          branchInv: resolvedBranchInv,
          tokenNo: offlineToken,
          body: body,
          totalWithTax: totalWithTax,
          totalTax: totalTax,
          saleItems: saleItems,
          isDraft: isDraft,
          now: now,
          isCompliment: isCompliment,
          isSplit: isSplit,
          splitCount: splitCount,
          splitAmounts: splitAmounts,
          isBill: isBill,
        );

        _clearDashboardSearch();
        return syntheticResponse;
      }

      // ============================================================
      // ONLINE MODE
      // ============================================================
      debugPrint('======================================');
      debugPrint('ONLINE ORDER');

      debugPrint('======================================');
      debugPrint('ONLINE ORDER');
      debugPrint('Cloud API');
      debugPrint('Order UUID : $orderUuid');
      debugPrint('======================================');

      try {
        final response = await _apiService.post(
          ApiEndpoints.createSalesOrder,
          data: body,
        );
        if (response.statusCode == 200) {
          final raw = response.data is Map
              ? Map<String, dynamic>.from(response.data)
              : Map<String, dynamic>.from(jsonDecode(response.data) as Map);
          if (_showOnlineOrderRejection(raw)) return null;
          final responseData = _attachOrderRequestFallbacks(raw, body);

          debugPrint('======================================');
          debugPrint('✅ ORDER API SUCCESS');
          debugPrint('Order UUID : $orderUuid');
          debugPrint('Status Code: ${response.statusCode}');

          try {
            final message = responseData['message'];
            final preview =
                (message is Map ? message['preview'] : null) ??
                responseData['preview'] ??
                responseData;
            if (preview is Map) {
              await _dbHelper.cacheServerOrders([preview]);
            }
          } catch (e) {
            debugPrint("Error caching online order locally: $e");
          }

          debugPrint('========== FULL RESPONSE ==========');

          final String fullResponse = const JsonEncoder.withIndent(
            '  ',
          ).convert(responseData);

          _debugPrintLong(fullResponse);

          debugPrint('======== END FULL RESPONSE ========');
          debugPrint('======================================');
          _pendingOrderUuid = null;
          _clearDashboardSearch();

          return responseData;
        } else {
          showSafeSnackbar("Error", "Failed to place order. Please try again.");

          return null;
        }
      } catch (e) {
        log("❌ Error placing order online: $e");

        showSafeSnackbar("Error", "No internet connection or server error.");

        return null;
      }
    } catch (e) {
      log("Error in placeOrder: $e");
      if (Get.isDialogOpen == true) Get.back();
      return null;
    }
  }

  Map<String, dynamic>? editingOrderFullData;
  void _debugPrintLong(String text, {int chunkSize = 800}) {
    for (int i = 0; i < text.length; i += chunkSize) {
      final end = math.min(i + chunkSize, text.length);
      debugPrint(text.substring(i, end));
    }
  }

  Future<Map<String, dynamic>?> updateOrder({
    bool isDraft = false,
    int? payType,
    double? cashAmt,
    double? cardAmt,
    int? cashLedgerId,
    int? bankLedgerId,
    bool isCompliment = false,
    double discountAmount = 0,
    double roundOffAmount = 0,
    Map<String, dynamic>? customerData,
    String? customerName,
    String? customerMobile,
    String? customerAddress,
    bool? registerCustEnabled = false,
    String? customerVat,
    bool isSplit = false,
    int? splitCount,
    bool isBill = false,
    List<double> splitAmounts = const [],
    bool printBill = false,
    Future<bool> Function(Map<String, dynamic>)? printPayment,
  }) async {
    final requiresPrinting = DeviceConfig.requireOrderPrinting;
    final operationMode = DeviceConfig.operationMode;
    try {
      if (await _dbHelper.isRecoveredOrderHeld(editingOrderId.value)) {
        showSafeSnackbar(
          'Recovered sale needs review',
          'Review this sale in Settings before changing it.',
        );
        return null;
      }
      final orderTypeId = originalOrderType.value;
      if (orderTypeId == OrderType.dineIn.id && selectedTableId.value.isEmpty) {
        showSafeSnackbar("Error", "Please select a table and chair first.");
        return null;
      }

      if (isEditing && editingOrderId.value.trim().isEmpty) {
        showSafeSnackbar(
          "Error",
          "This order has an invalid ID and cannot be updated. Please remove it and recreate it.",
        );
        return null;
      }
      if (!await ensureHubReachable()) return null;
      final now = DateTime.now();
      final dateStr = DateFormat('yyyy-MM-dd').format(now);
      final syncTime = "${DateFormat('yyMMddHHmmssSSS').format(now)}000";
      List<Map<String, dynamic>> saleItems = [];
      final DashboardController dashboardController =
          Get.find<DashboardController>();
      final bool isVatDisabled = dashboardController.vatType.value == 1;
      double totalTax = 0;
      double totalWithTax = 0;
      bool hasAnyChange =
          selectedCaptainId.value != editingOrderFullData?['sale_agent'];
      if (wasDraft.value != isDraft) {
        hasAnyChange = true;
        log("║ Status changed: wasDraft ${wasDraft.value} -> isDraft $isDraft");
      }
      if (payType != null && payType != 0) {
        hasAnyChange = true;
        log("║ Payment settlement detected: payType=$payType → forcing update");
      }
      if (selectedTableId.value != originalTableId.value ||
          selectedChairCount.value != originalChairCount.value) {
        hasAnyChange = true;
        log(
          "║ Metadata changed: Table ${originalTableId.value} -> ${selectedTableId.value}, Seats ${originalChairCount.value} -> ${selectedChairCount.value}",
        );
      }
      log("╔══════════════════════════════════════════");
      log("║ updateOrder() START");
      log("║ isVatDisabled: $isVatDisabled");
      log("║ editingInvNo: ${editingInvNo.value}");
      log("║ totalCartItems: ${cartItems.length}");
      log("╚══════════════════════════════════════════");
      final editingId = editingOrderId.value;
      final neverSynced = await _isNeverSynced(editingId);
      if (neverSynced == null) return null;

      Map<String, dynamic>? uploadSnapshot;
      if (neverSynced && operationMode == OperationMode.online) {
        final db = await _dbHelper.database;
        final rows = await db.query(
          'orders',
          where: 'uuid = ? AND is_synced = 0',
          whereArgs: [editingId],
        );
        final checkpoint = await _dbHelper.getSetting('sync_step1_$editingId');
        final sid = rows.isEmpty ? '' : rows.single['server_id']?.toString() ?? '';
        if (rows.isEmpty || (sid.isNotEmpty && !sid.startsWith('ORD-')) ||
            checkpoint?.isNotEmpty == true ||
            const {'paid', 'cancelled'}.contains(rows.single['status'])) {
          return {'order_conflict': true};
        }
        uploadSnapshot = rows.single;
      }

      if (neverSynced) {
        final built = await _buildCreateItems(
          isVatDisabled,
          editingOrderId.value,
        );
        saleItems = built.saleItems;
        totalTax = built.totalTax;
        totalWithTax = built.totalWithTax;
        hasAnyChange =
            true; // settle or edit of an unsynced order must always be saved
        log(
          "║ Order never synced -> rebuilt create-style sale_items (${saleItems.length})",
        );
      }
      for (var item in neverSynced ? <CartItem>[] : cartItems) {
        final int resolvedUnitId = await _resolveRealUnitId(
          item.product.id,
          item.unit.unitId,
        );
        if (resolvedUnitId != item.unit.unitId) {
          log(
            "⚠️ Resolved unit_id 0 → $resolvedUnitId for ${item.product.name} (updateOrder)",
          );
          item.unit = item.unit.copyWith(unitId: resolvedUnitId);
        }
        log("┌─ ITEM: ${item.product.name}");
        log("│  subId: ${item.subId}");
        log("│  originalUnitId: ${item.originalUnitId}");
        log("│  originalBaseQty: ${item.originalBaseQty}");
        log("│  current unitId: ${item.unit.unitId}");
        log("│  current unitDisplay: ${item.unit.unitDisplay}");
        log("│  current unitBaseQty: ${item.unit.unitBaseQty}");
        log("│  current rate: ${item.unit.rate}");
        log("│  qty: ${item.quantity.value}  initialQty: ${item.initialQty}");
        log("│  isDeleted: ${item.isDeleted.value}");
        log("│  hasUnitChanged: ${item.hasUnitChanged}");
        log(
          "│  selectedAddons: ${item.selectedAddons.length}  originalAddons: ${item.originalAddons?.length ?? 'null'}",
        );
        log("│  existAddOns (free): ${item.unit.existAddOns.length}");

        // ── Deleted item handling ────────────────────────────────────────────────
        if (item.isDeleted.value || item.quantity.value == 0) {
          hasAnyChange = true;
          log("│  ITEM IS DELETED - marking for deletion");

          final double deletedRate = item.unit.rate;
          final double deletedTaxPer = item.product.prd_tax;
          final double deletedTaxAmount = isVatDisabled
              ? 0
              : (deletedRate * deletedTaxPer) / 100;
          final double deletedSubtotal = deletedRate * item.initialQty;
          final double deletedTotalWithTax = isVatDisabled
              ? deletedSubtotal
              : (deletedRate + deletedTaxAmount) * item.initialQty;

          saleItems.add({
            "sales_ord_sub_id": item.subId,
            "prd_name": item.product.name,
            "salesub_prd_id": int.tryParse(item.product.id),
            "salesub_rate": deletedRate,
            "salesub_rate_tmp": deletedRate,
            "salesub_price": deletedRate,
            "salesub_tax": deletedTaxAmount,
            "salesub_tax_per": deletedTaxPer,
            if (AppState.cmpTaxType != 1)
              "salesub_cgst_tax_per": deletedTaxPer / 2,
            if (AppState.cmpTaxType != 1)
              "salesub_sgst_tax_per": deletedTaxPer / 2,
            "salesub_qty": item.initialQty,
            "count": item.initialQty,
            "sale_total_amount": deletedTotalWithTax,
            "salesub_tax_amnt": deletedTaxAmount * item.initialQty,
            "base_qty": item.originalBaseQty ?? 1.0,
            "item_disc": 0,
            "salesub_unit_id": item.originalUnitId ?? 1,
            "prd_tax_cat_id": item.product.taxCatId,
            "salesub_gd_id": 0,
            "salesub_unit_display": item.unit.unitDisplay,
            "taxvalperqty": deletedTaxAmount,
            "salesub_amnt": deletedSubtotal,
            "is_addon": 0,
            "addon_parent_prd_id": item.addonprntId,
            "addon_parent_unit_id": item.addonuntId,
            "is_edited": false,
            "oldqty": item.initialQty,
            "item_desc": "",
            "is_deleted": 1,
          });

          if (item.originalAddons != null) {
            for (var originalAddon in item.originalAddons!) {
              if (originalAddon.subId == null) {
                log("│  SKIP addon ${originalAddon.name} - no subId");
                continue;
              }

              final bool isFreeAddon =
                  originalAddon.price == 0 ||
                  item.unit.existAddOns.any(
                    (ea) => ea.id == originalAddon.id && ea.prdaddon_flags == 1,
                  );

              final int addonQty = originalAddon.quantity.value > 0
                  ? originalAddon.quantity.value
                  : 1;

              log(
                "│  >>> DELETING ADDON WITH PARENT: ${originalAddon.name}  subId: ${originalAddon.subId}  isFree: $isFreeAddon  qty: $addonQty",
              );

              saleItems.add({
                "sales_ord_sub_id": originalAddon.subId,
                "prd_name": originalAddon.name,
                "salesub_prd_id": originalAddon.prdId,
                "salesub_rate": 0,
                "salesub_rate_tmp": 0,
                "salesub_price": 0,
                "salesub_tax": 0,
                "salesub_tax_per": 0,
                if (AppState.cmpTaxType != 1) "salesub_cgst_tax_per": 0,
                if (AppState.cmpTaxType != 1) "salesub_sgst_tax_per": 0,
                "salesub_qty": addonQty,
                "count": addonQty,
                "sale_total_amount": 0,
                "salesub_tax_amnt": 0,
                "base_qty": originalAddon.unitBaseQty,
                "item_disc": 0,
                "salesub_unit_id": originalAddon.unitId,
                "prd_tax_catId": originalAddon.taxCatId,
                "salesub_gd_id": 0,
                "salesub_unit_display": originalAddon.unitDisplay,
                "taxvalperqty": 0,
                "salesub_amnt": 0,
                "is_addon": isFreeAddon ? 1 : 0,
                "addon_parent_prd_id": int.tryParse(item.product.id),
                "addon_parent_unit_id": item.originalUnitId ?? 1,
                "is_edited": false,
                "oldqty": addonQty,
                "item_desc": "",
                "is_deleted": 1,
              });
            }
          }

          log("└─ ITEM MARKED FOR DELETION");
          continue;
        }

        // ── Active item — quantities & rates ─────────────────────────────────────
        final bool unitChanged = item.hasUnitChanged;
        final int newQty = item.quantity.value;
        final int oldQty = item.initialQty;
        final double rate = item.unit.rate;
        final double baseQty = item.unit.unitBaseQty;
        final double itemTaxPer = isVatDisabled ? 0 : item.product.prd_tax;
        final double itemTaxAmountPerUnit = isVatDisabled
            ? 0
            : (rate * itemTaxPer) / 100;
        final double itemSubtotal = rate * newQty;
        final double itemTotalWithTax = isVatDisabled
            ? itemSubtotal
            : (rate + itemTaxAmountPerUnit) * newQty;

        totalTax += itemTaxAmountPerUnit * newQty;
        totalWithTax += itemTotalWithTax;

        final parentPrdId = item.addonprntId;
        final parentUnitId = item.addonuntId;

        bool parentChanged = false;
        String changeReason = "NO_CHANGE";

        if (item.subId == null) {
          parentChanged = true;
          hasAnyChange = true;
          changeReason = "NEW_ITEM";
        } else if (unitChanged) {
          parentChanged = true;
          hasAnyChange = true;
          changeReason =
              "UNIT_CHANGED (${item.originalUnitId} → ${item.unit.unitId})";
        } else if (newQty != oldQty) {
          parentChanged = true;
          hasAnyChange = true;
          changeReason = "QTY_CHANGED ($oldQty → $newQty)";
        } else if (item.hasAddonChanges()) {
          hasAnyChange = true;
        } else if (item.note.value !=
            (originalItems
                    .firstWhereOrNull((oi) => oi.subId == item.subId)
                    ?.notes ??
                "")) {
          parentChanged = true;
          hasAnyChange = true;
          changeReason = "NOTE_CHANGED";
        }

        log("│  parentChanged: $parentChanged  reason: $changeReason");
        log("│  newQty: $newQty  oldQty: $oldQty  baseQty: $baseQty");
        log("│  rate: $rate  itemTaxPer: $itemTaxPer");

        saleItems.add({
          "sales_ord_sub_id": item.subId,
          "prd_name": item.product.name,
          "salesub_prd_id": int.tryParse(item.product.id),
          "salesub_rate": rate,
          "salesub_rate_tmp": rate,
          "salesub_price": rate,
          "salesub_tax": itemTaxAmountPerUnit,
          "salesub_tax_per": itemTaxPer,
          if (AppState.cmpTaxType != 1) "salesub_cgst_tax_per": itemTaxPer / 2,
          if (AppState.cmpTaxType != 1) "salesub_sgst_tax_per": itemTaxPer / 2,
          "salesub_qty": newQty,
          "count": oldQty,
          "sale_total_amount": itemTotalWithTax,
          "salesub_tax_amnt": itemTaxAmountPerUnit * newQty,
          "base_qty": baseQty,
          "item_disc": 0,
          "salesub_unit_id": item.unit.unitId,
          "prd_tax_cat_id": item.product.taxCatId,
          "salesub_gd_id": 0,
          "salesub_unit_display": item.unit.unitDisplay,
          "taxvalperqty": itemTaxAmountPerUnit,
          "salesub_amnt": itemSubtotal,
          "is_addon": 0,
          "addon_parent_prd_id": parentPrdId,
          "addon_parent_unit_id": parentUnitId,
          "is_edited":
              item.subId != null &&
              (unitChanged ||
                  newQty != oldQty ||
                  changeReason == "NOTE_CHANGED"),
          "oldqty": oldQty,
          "item_desc": item.note.value,
          "is_deleted": 0,
          "cat_token_printer": item.product.tokenPrinterId,
        });

        if (parentChanged) {
          log("│  >>> Added PARENT (CHANGED) to saleItems");
        } else {
          log("│  >>> Added PARENT (unchanged - context) to saleItems");
        }

        // ── Build original addon map ─────────────────────────────────────────────
        final Map<int, AddonModel> originalByPrdId = {};
        if (item.originalAddons != null) {
          for (var oa in item.originalAddons!) {
            originalByPrdId[oa.prdId] = oa;
          }
        }

        // ── existAddOns lookup map (source of truth for freeQty & paid price) ────
        // When a user touches a free addon and increments it beyond the free threshold,
        // the selectedAddon copy may have price=0 and freeQty=0 (lost during cloning).
        // Always resolve freeQty and the addon's actual catalog price from existAddOns.
        final Map<int, AddonModel> existAddOnMap = {};
        for (var ea in item.unit.existAddOns) {
          existAddOnMap[ea.prdId] = ea;
        }

        // ── Current addon map: selectedAddons override existAddOns ───────────────
        final Map<int, AddonModel> currentAddonMap = {};
        for (var ea in item.unit.existAddOns) {
          if (ea.prdaddon_flags == 1) currentAddonMap[ea.prdId] = ea;
        }
        for (var sa in item.selectedAddons) {
          currentAddonMap[sa.prdId] = sa; // user selection wins
        }

        bool anyAddonChanged = false;
        final Set<int> processedPrdIds = {};

        for (var addon in currentAddonMap.values) {
          if (processedPrdIds.contains(addon.prdId)) continue;
          processedPrdIds.add(addon.prdId);

          final AddonModel? originalAddon = originalByPrdId[addon.prdId];

          final bool userTouched = item.selectedAddons.any(
            (sa) => sa.prdId == addon.prdId,
          );

          final AddonModel? selectedVersion = item.selectedAddons
              .firstWhereOrNull((sa) => sa.prdId == addon.prdId);
          final AddonModel? existSource = existAddOnMap[addon.prdId];
          final int resolvedFreeQty = existSource?.freeQty ?? addon.freeQty;
          final double catalogPrice = existSource?.price ?? addon.price;
          final bool isFreeAddonType = resolvedFreeQty > 0;

          final double effectivePrice = (userTouched && !isFreeAddonType)
              ? (selectedVersion?.price ?? addon.price)
              : (isFreeAddonType ? 0.0 : addon.price);
          int currentQty;
          final bool shouldMirrorParentQty =
              resolvedFreeQty > 0 && !userTouched;
          if (shouldMirrorParentQty) {
            currentQty = newQty * resolvedFreeQty;
          } else {
            currentQty = addon.quantity.value;
          }
          final bool hasFreeThreshold = resolvedFreeQty > 0;
          final int freeLimit = hasFreeThreshold
              ? (newQty * resolvedFreeQty)
              : 0;

          final int currentFreePart = (effectivePrice == 0 && hasFreeThreshold)
              ? currentQty.clamp(0, freeLimit)
              : (effectivePrice == 0 && !hasFreeThreshold)
              ? currentQty // purely free, no cap
              : 0; // paid addon: no free portion

          final int currentPaidPart = (effectivePrice > 0)
              ? currentQty // explicitly paid: all qty is paid
              : (hasFreeThreshold
                    ? (currentQty - currentFreePart).clamp(0, 99999) // overflow
                    : 0); // purely free: no paid portion

          // Old split (same logic against oldQtySnapshot)
          final int oldFreeLimit = hasFreeThreshold
              ? (oldQty * resolvedFreeQty)
              : 0;
          final origRows =
              item.originalAddons
                  ?.where((a) => a.prdId == addon.prdId)
                  .toList() ??
              const <AddonModel>[];
          final AddonModel? origFree = origRows.firstWhereOrNull(
            (a) => a.price == 0,
          );
          final AddonModel? origPaid = origRows.firstWhereOrNull(
            (a) => a.price > 0,
          );

          final int oldFreePart = unitChanged ? 0 : (origFree?.initialQty ?? 0);
          final int oldPaidPart = unitChanged ? 0 : (origPaid?.initialQty ?? 0);
          final int oldQtySnapshot = oldFreePart + oldPaidPart;
          final String addonSubId = unitChanged
              ? ""
              : (origFree?.subId?.toString() ?? "");

          log(
            "│  ADDON: ${addon.name}  userTouched: $userTouched"
            "  effectivePrice: $effectivePrice  catalogPrice: $catalogPrice"
            "  resolvedFreeQty: $resolvedFreeQty  currentQty: $currentQty  oldQty: $oldQtySnapshot",
          );
          log(
            "│         freeLimit: $freeLimit  currentFree: $currentFreePart  currentPaid: $currentPaidPart",
          );
          log(
            "│         oldFreeLimit: $oldFreeLimit  oldFree: $oldFreePart  oldPaid: $oldPaidPart  subId: $addonSubId",
          );

          final bool freeChanged =
              currentFreePart != oldFreePart || unitChanged;
          if (currentFreePart > 0 || oldFreePart > 0) {
            if (freeChanged) {
              anyAddonChanged = true;
              hasAnyChange = true;
            }
            if (currentFreePart > 0) {
              log(
                "│  >>> FREE PART: ${addon.name}  qty: $currentFreePart  oldQty: $oldFreePart  subId: $addonSubId",
              );
              saleItems.add({
                "sales_ord_sub_id": addonSubId,
                "prd_name": addon.name,
                "salesub_prd_id": addon.prdId,
                "salesub_rate": 0,
                "salesub_rate_tmp": 0,
                "salesub_price": 0,
                "salesub_tax": 0,
                "salesub_tax_per": isVatDisabled ? 0 : addon.taxPer,
                if (AppState.cmpTaxType != 1)
                  "salesub_cgst_tax_per": isVatDisabled ? 0 : addon.taxPer / 2,
                if (AppState.cmpTaxType != 1)
                  "salesub_sgst_tax_per": isVatDisabled ? 0 : addon.taxPer / 2,
                "salesub_qty": currentFreePart,
                "count": oldFreePart,
                "sale_total_amount": 0,
                "salesub_tax_amnt": 0,
                "base_qty": addon.unitBaseQty,
                "item_disc": 0,
                "salesub_unit_id": addon.unitId,
                "prd_tax_cat_id": addon.taxCatId,
                "salesub_gd_id": 0,
                "salesub_unit_display": addon.unitDisplay,
                "taxvalperqty": 0,
                "salesub_amnt": 0,
                "is_addon": 1,
                "addon_parent_prd_id": int.tryParse(item.product.id),
                "addon_parent_unit_id": item.unit.unitId,
                "is_default": 1,
                "is_edited":
                    addonSubId.isNotEmpty && currentFreePart != oldFreePart,
                "oldqty": oldFreePart,
                "item_desc": "",
                "is_deleted": 0,
              });
            } else if (currentFreePart == 0 &&
                oldFreePart > 0 &&
                addonSubId.isNotEmpty) {
              log(
                "│  >>> DELETE FREE PART: ${addon.name}  subId: $addonSubId  oldQty: $oldFreePart",
              );
              anyAddonChanged = true;
              hasAnyChange = true;
              saleItems.add({
                "sales_ord_sub_id": addonSubId,
                "prd_name": addon.name,
                "salesub_prd_id": addon.prdId,
                "salesub_rate": 0,
                "salesub_rate_tmp": 0,
                "salesub_price": 0,
                "salesub_tax": 0,
                "salesub_tax_per": 0,
                "salesub_qty": oldFreePart,
                if (AppState.cmpTaxType != 1) "salesub_cgst_tax_per": 0,
                if (AppState.cmpTaxType != 1) "salesub_sgst_tax_per": 0,
                "count": oldFreePart,
                "sale_total_amount": 0,
                "salesub_tax_amnt": 0,
                "base_qty": addon.unitBaseQty,
                "item_disc": 0,
                "salesub_unit_id": addon.unitId,
                "prd_tax_cat_id": addon.taxCatId,
                "salesub_gd_id": 0,
                "salesub_unit_display": addon.unitDisplay,
                "taxvalperqty": 0,
                "salesub_amnt": 0,
                "is_addon": 1,
                "addon_parent_prd_id": int.tryParse(item.product.id),
                "addon_parent_unit_id": item.unit.unitId,
                "is_default": 1,
                "is_edited": false,
                "oldqty": oldFreePart,
                "item_desc": "",
                "is_deleted": 1,
              });
            } else if (!freeChanged && !parentChanged) {
              log("│  SKIP free part ${addon.name} - no change");
            }
          }

          // ── Paid portion ──────────────────────────────────────────────────────
          // paidRate:
          //   • Explicitly paid addon (effectivePrice > 0) → use effectivePrice.
          //   • Free addon overflow (effectivePrice == 0, qty > freeLimit)
          //     → use catalogPrice from existAddOns (the real per-unit charge).
          final bool paidChanged =
              currentPaidPart != oldPaidPart || unitChanged;

          if (currentPaidPart > 0 || oldPaidPart > 0) {
            final double paidRate = effectivePrice > 0
                ? effectivePrice
                : catalogPrice;
            final double addonTaxPerUnit = isVatDisabled
                ? 0
                : (paidRate * addon.taxPer) / 100;

            final String paidSubId = unitChanged
                ? ""
                : (origPaid?.subId?.toString() ?? "");
            if (paidChanged) {
              anyAddonChanged = true;
              hasAnyChange = true;
            }

            if (currentPaidPart > 0) {
              log(
                "│  >>> PAID PART: ${addon.name}  qty: $currentPaidPart  oldQty: $oldPaidPart"
                "  paidRate: $paidRate  subId: $paidSubId"
                "  (overflow: ${effectivePrice == 0 && hasFreeThreshold})",
              );
              saleItems.add({
                "sales_ord_sub_id": paidSubId,
                "prd_name": addon.name,
                "salesub_prd_id": addon.prdId,
                "salesub_rate": paidRate,
                "salesub_rate_tmp": paidRate,
                "salesub_price": paidRate,
                "salesub_tax": addonTaxPerUnit,
                "salesub_tax_per": isVatDisabled ? 0 : addon.taxPer,
                "salesub_qty": currentPaidPart,
                "count": oldPaidPart,
                "sale_total_amount":
                    (paidRate + addonTaxPerUnit) * currentPaidPart,
                "salesub_tax_amnt": addonTaxPerUnit * currentPaidPart,
                "base_qty": addon.unitBaseQty,
                "item_disc": 0,
                "salesub_unit_id": addon.unitId,
                "prd_tax_cat_id": addon.taxCatId,
                "salesub_gd_id": 0,
                "salesub_unit_display": addon.unitDisplay,
                "taxvalperqty": addonTaxPerUnit,
                "salesub_amnt": paidRate * currentPaidPart,
                "is_addon": 1, // paid portion is never free
                "addon_parent_prd_id": int.tryParse(item.product.id),
                "addon_parent_unit_id": item.unit.unitId,
                "is_default": 0,
                "is_edited":
                    paidSubId.isNotEmpty && currentPaidPart != oldPaidPart,
                "oldqty": oldPaidPart,
                "item_desc": "",
                "is_deleted": 0,
              });
              totalTax += addonTaxPerUnit * currentPaidPart;
              totalWithTax += (paidRate + addonTaxPerUnit) * currentPaidPart;
            } else if (currentPaidPart == 0 &&
                oldPaidPart > 0 &&
                paidSubId.isNotEmpty) {
              log(
                "│  >>> DELETE PAID PART: ${addon.name}  subId: $paidSubId  oldQty: $oldPaidPart",
              );
              anyAddonChanged = true;
              hasAnyChange = true;
              saleItems.add({
                "sales_ord_sub_id": paidSubId,
                "prd_name": addon.name,
                "salesub_prd_id": addon.prdId,
                "salesub_rate": 0,
                "salesub_rate_tmp": 0,
                "salesub_price": 0,
                "salesub_tax": 0,
                "salesub_tax_per": 0,
                if (AppState.cmpTaxType != 1) "salesub_cgst_tax_per": 0,
                if (AppState.cmpTaxType != 1) "salesub_sgst_tax_per": 0,
                "salesub_qty": oldPaidPart,
                "count": oldPaidPart,
                "sale_total_amount": 0,
                "salesub_tax_amnt": 0,
                "base_qty": addon.unitBaseQty,
                "item_disc": 0,
                "salesub_unit_id": addon.unitId,
                "prd_tax_cat_id": addon.taxCatId,
                "salesub_gd_id": 0,
                "salesub_unit_display": addon.unitDisplay,
                "taxvalperqty": 0,
                "salesub_amnt": 0,
                "is_addon": 1,
                "addon_parent_prd_id": int.tryParse(item.product.id),
                "addon_parent_unit_id": item.unit.unitId,
                "is_default": 0,
                "is_edited": false,
                "oldqty": oldPaidPart,
                "item_desc": "",
                "is_deleted": 1,
              });
            } else if (!paidChanged && !parentChanged) {
              log("│  SKIP paid part ${addon.name} - no change");
              totalTax += addonTaxPerUnit * currentPaidPart;
              totalWithTax += (paidRate + addonTaxPerUnit) * currentPaidPart;
            }
          }
        }

        // ── Addons removed entirely (in originalAddons but not in currentAddonMap) ─
        if (item.originalAddons != null && !unitChanged) {
          for (var oa in item.originalAddons!) {
            if (oa.subId == null) continue;
            if (!currentAddonMap.containsKey(oa.prdId) && oa.initialQty > 0) {
              hasAnyChange = true;
              anyAddonChanged = true;
              final bool wasFree = oa.price == 0;
              log(
                "│  >>> REMOVED ADDON: ${oa.name}  subId: ${oa.subId}  oldQty: ${oa.initialQty}",
              );
              saleItems.add({
                "sales_ord_sub_id": oa.subId,
                "prd_name": oa.name,
                "salesub_prd_id": oa.prdId,
                "salesub_rate": 0,
                "salesub_rate_tmp": 0,
                "salesub_price": 0,
                "salesub_tax": 0,
                "salesub_tax_per": oa.taxPer,
                if (AppState.cmpTaxType != 1)
                  "salesub_cgst_tax_per": oa.taxPer / 2,
                if (AppState.cmpTaxType != 1)
                  "salesub_sgst_tax_per": oa.taxPer / 2,
                "salesub_qty": oa.initialQty,
                "count": oa.initialQty,
                "sale_total_amount": 0,
                "salesub_tax_amnt": 0,
                "base_qty": oa.unitBaseQty,
                "item_disc": 0,
                "salesub_unit_id": oa.unitId,
                "prd_tax_cat_id": oa.taxCatId,
                "salesub_gd_id": 0,
                "salesub_unit_display": oa.unitDisplay,
                "taxvalperqty": 0,
                "salesub_amnt": 0,
                "is_addon": 1,
                "addon_parent_prd_id": int.tryParse(item.product.id),
                "addon_parent_unit_id": item.originalUnitId ?? item.unit.unitId,
                "is_default": wasFree ? 1 : 0,
                "is_edited": false,
                "oldqty": oa.initialQty,
                "item_desc": "",
                "is_deleted": 1,
              });
            }
          }
        }

        if (!parentChanged && anyAddonChanged && item.subId != null) {
          log(
            "│  >>> ADDONS CHANGED - parent already included above as context ✅",
          );
        }
        log("└─ END ITEM: ${item.product.name}");
      }
      log("╔══════════════════════════════════════════");
      log("║ FINAL SUMMARY");
      log("║ saleItems count: ${saleItems.length}");
      log("║ totalTax: $totalTax");
      log("║ totalWithTax: $totalWithTax");
      log("╠══════════════════════════════════════════");
      for (var si in saleItems) {
        log("║ → ${si['prd_name']}");
        log(
          "║     qty: ${si['salesub_qty']}  count: ${si['count']}  base_qty: ${si['base_qty']}",
        );
        log(
          "║     unitId: ${si['salesub_unit_id']}  unitDisplay: ${si['salesub_unit_display']}",
        );
        log("║     addonParentUnit: ${si['addon_parent_unit_id']}");
        log(
          "║     deleted: ${si['is_deleted']}  isAddon: ${si['is_addon']}  subId: ${si['sales_ord_sub_id']}",
        );
      }
      log("╚══════════════════════════════════════════");

      if (!hasAnyChange) {
        log("No changes detected");
        _clearDashboardSearch();
        return {"no_change": true};
      }
      final double finalTotal = isCompliment
          ? 0
          : (totalWithTax - discountAmount + roundOffAmount).clamp(
              0,
              double.infinity,
            );
      final double finalDiscount = isCompliment ? totalWithTax : discountAmount;
      final body = {
        "usr_id": int.tryParse(AppState.userId) ?? 0,
        if (neverSynced) "client_uuid": editingId,
        "sales_cust_type": (registerCustEnabled == true) ? 1 : 0,
        "cust_type": customerData != null ? "0" : "1",
        "cust_id": customerData,
        "cust_name": customerData?['name'] ??
            customerName ??
            editingOrderFullData?['cust_name'] ??
            "Cash Customer",
        "saleqt_date": dateStr,
        "sale_items": saleItems,
        "sq_total": finalTotal,
        "advance_amount": 0,
        "sale_pay_type": payType ?? 2,
        "balance_amount": 0,
        "sq_tax": totalTax,
        "cmp_tax": AppState.cmpTaxType,
        if (AppState.cmpTaxType != 1)
          "sq_cgst_tax": isVatDisabled ? 0 : (totalTax / 2),
        if (AppState.cmpTaxType != 1)
          "sq_sgst_tax": isVatDisabled ? 0 : (totalTax / 2),
        "inv_type": 2,
        "pos_odr_type": orderTypeId,
        "address": customerAddress,
        "phone_no": customerMobile,
        "vat_no": customerVat,
        "no_seats": selectedChairCount.value,
        if (selectedCaptainId.value != null)
          "sale_agent": selectedCaptainId.value,
        "is_pos": true,
        "salesub_gd_id": 0,
        "res_table": {
          "rt_id": int.tryParse(selectedTableId.value),
          "rt_area_id": selectedAreaId.value,
          "rt_name": selectedTableName.value,
          "rt_seat_count": selectedChairCount.value,
          "rt_image": null,
          "rt_is_default": 0,
          "rt_avl_seat": selectedChairCount.value,
          "rt_status": 1,
          "processing_table": (!neverSynced && editingOrderFullData != null)
              ? [editingOrderFullData]
              : [],
          "prcgrp_id": selectedPriceGroupId.value,
        },
        "res_status": isDraft
            ? 0
            : isBill
            ? 2
            : (isCompliment || (payType != null && payType != 0))
            ? 3
            : 1,
        "sq_inv_no": neverSynced ? 0 : (int.tryParse(editingInvNo.value) ?? 0),
        "sq_disc": finalDiscount,
        "sale_acc_ledger_id": bankLedgerId ?? cashLedgerId ?? 0,
        "sale_acc_ledger_id_bank": bankLedgerId,
        "sale_acc_ledger_id_cash": cashLedgerId,
        "card_amnt": (payType == 3 || payType == 5)
            ? (cardAmt ?? finalTotal)
            : cardAmt,
        "cash_amnt": (payType == 2) ? (cashAmt ?? finalTotal) : cashAmt,
        "sales_roundoff": roundOffAmount,
        "table_name": selectedTableName.value,
        "sales_is_rest_pos": 1,
        "is_compliment": isCompliment ? 1 : 0,
        "is_pos_edit": !neverSynced,
        "is_split": isSplit,
        "split_amnt": isSplit
            ? splitAmounts.map((amount) => {"amount": amount}).toList()
            : [],
        "split_count": isSplit ? splitCount : null,
        "server_sync_time": syncTime,
        "is_mob_restaurant": 1,
        "is_online": DeviceConfig.operationMode == OperationMode.online ? 1 : 0,
        if (editingBranchInv.value.isNotEmpty)
          "branch_ref_no": editingBranchInv.value,
        if (editingTokenNo.value.isNotEmpty)
          "sales_odr_token_no": editingTokenNo.value,
      };
      if (requiresPrinting && !isDraft && !isBill &&
          !await _prepareRequiredPrinting(
            _buildOfflineUpdateResponse(
              body: body,
              saleItems: saleItems,
              totalWithTax: finalTotal,
              totalTax: totalTax,
              isDraft: false,
              now: now,
              isCompliment: isCompliment,
            ),
            printBill: printBill,
            online: operationMode == OperationMode.online || isLocalHubClient,
            printPayment: printPayment,
          )) {
        return {'print_blocked': true};
      }

      log('Order update prepared with ${saleItems.length} items');
      if (operationMode == OperationMode.local) {
        final hubItems = saleItems
            .where(
              (si) =>
                  (si['is_deleted'] as num? ?? 0) != 1 &&
                  (si['salesub_qty'] as num? ?? 0) > 0,
            )
            .map(
              (si) => {
                "order_uuid": editingOrderId.value,
                "product_id": si['salesub_prd_id']?.toString() ?? '',
                "name": si['prd_name'],
                "quantity": si['salesub_qty'],
                "price": si['salesub_rate'],
                "tax": si['salesub_tax_amnt'],
                "subtotal": si['sale_total_amount'],
                "is_printed": 0,
                "notes": si['item_desc'] ?? '',
              },
            )
            .toList();
        final hubPayload = {
          ...body,
          "uuid": editingOrderId.value,
          if (_editingHubRevision != null) 'expected_hub_revision': _editingHubRevision,
          "branch_inv": editingBranchInv.value,
          "agent_name": selectedCaptainName.value,
          "items": hubItems,
        };
        String resolvedBranchInv = editingBranchInv.value;

        try {
          if (kDebugMode) {
            final json = const JsonEncoder.withIndent('  ').convert(hubPayload);
            _debugPrintLong('updateOrder body (local hub):\n$json');
          }
          if (DeviceConfig.role == DeviceRole.server) {
            final res = await LocalHubOrderService.instance.updateOrder(
              payload: hubPayload,
            );
            body['hub_revision'] = res['hub_revision'];
            resolvedBranchInv =
                res['branch_inv']?.toString() ?? resolvedBranchInv;
          } else {
            final hostIp = DeviceConfig.hostIp;
            if (hostIp == null || hostIp.trim().isEmpty) {
              showSafeSnackbar(
                "Local Hub Error",
                "Main Cashier IP is not configured.",
              );
              return null;
            }
            final res = await LocalHubClient.instance.updateOrder(
              order: hubPayload,
              hostIp: hostIp,
              port: DeviceConfig.hostPort,
            );
            body['hub_revision'] = res['hub_revision'];
            resolvedBranchInv =
                res['branch_inv']?.toString() ?? resolvedBranchInv;
          }
        } on HubSeatUnavailable catch (error) {
          _showOrderRejection(error.toString());
          return null;
        } on HubOrderConflict catch (error) {
          final settling = payType != null && payType != 0;
          final submittedId = hubPayload['uuid'].toString();
          if (error.alreadyPaid) stopEditingPaidOrder(submittedId);
          if (!settling) _showOrderRejection(error.toString());
          if (Get.isRegistered<OrdersController>()) {
            final controller = Get.find<OrdersController>();
            if (error.alreadyPaid) {
              controller.markOrderAsPaidLocally(submittedId);
            }
            unawaited(controller.fetchOrders());
          }
          if (settling) {
            return {
              'status': false,
              'order_conflict': true,
              'already_paid': error.alreadyPaid,
            };
          }
          return null;
        } catch (e) {
          log("❌ LOCAL updateOrder FAILED: $e");
          if (isLocalHubClient && _isHubConnectionError(e)) {
            await _showHubReconnectDialog(checkOrder: true);
            return null;
          }
          showSafeSnackbar(
            "Error",
            "Could not update order on the local network.",
          );
          return null;
        }

        final syntheticResponse = _buildOfflineUpdateResponse(
          body: body,
          saleItems: saleItems,
          totalWithTax: totalWithTax,
          totalTax: totalTax,
          isDraft: isDraft,
          now: now,
          isCompliment: isCompliment,
          isSplit: isSplit,
          isBill: isBill,
          splitCount: splitCount,
          splitAmounts: splitAmounts,
          branchInv: resolvedBranchInv, // new
        );

        if (Get.isRegistered<OrdersController>()) {
          final ordersController = Get.find<OrdersController>();
          ordersController.updateExistingOrder(
            ordersController.parseOrderResponse(syntheticResponse),
          );
        }

        _clearDashboardSearch();
        return syntheticResponse;
      }

      // ONLINE

      try {
        if (kDebugMode) {
          final json = const JsonEncoder.withIndent('  ').convert(body);
          _debugPrintLong('updateOrder body (online):\n$json');
        }
        final endpoint = neverSynced
            ? ApiEndpoints.createSalesOrder
            : ApiEndpoints.updateSalesOrder;
        if (neverSynced) {
          body['is_pos_edit'] = false;
          body['sq_inv_no'] = 0;
        }
        if (editingOrderId.value != editingId || !DeviceConfig.isOnline) {
          return {'order_conflict': true};
        }
        final response = await _apiService.post(endpoint, data: body);

        if (response.statusCode == 200) {
          final raw = response.data is Map
              ? Map<String, dynamic>.from(response.data)
              : Map<String, dynamic>.from(jsonDecode(response.data) as Map);
          if (_showOnlineOrderRejection(raw) || raw['success'] == false) return null;
          final realResponse = _attachOrderRequestFallbacks(raw, body);
          debugPrint(
            neverSynced
                ? "✅ Local order created online: ${editingOrderId.value}"
                : "✅ Order updated online: ${editingOrderId.value}",
          );

          try {
            final message = realResponse['message'];
            final preview =
                (message is Map ? message['preview'] : null) ??
                realResponse['preview'] ??
                realResponse;
            if (neverSynced && preview is! Map) return null;
            if (preview is Map) {
              if (neverSynced) {
                final serverId =
                    (preview['sq_id'] ?? preview['sales_odr_id'] ?? '').toString().trim();
                final invNo =
                    (preview['sq_inv_no'] ?? preview['sales_odr_inv_no'])?.toString();
                final branchInv =
                    (preview['sales_odr_sales_branch_inv'] ??
                            preview['sales_odr_branch_inv'] ??
                            preview['sq_branch_qt_no'])
                        ?.toString();
                if ((int.tryParse(serverId) ?? 0) <= 0) {
                  showSafeSnackbar(
                    'Order needs reconciliation',
                    'No order ID was returned. Check Paid Orders before taking payment again.',
                  );
                  return null;
                }
                final acknowledged = await _dbHelper.acknowledgeOrderUpload(
                  uploadSnapshot!,
                  serverId: serverId,
                  invNo: invNo,
                  branchInv: branchInv,
                  includesPayment: (payType ?? 0) != 0,
                );
                if (!acknowledged) {
                  return {'order_conflict': true};
                }
              }
              await _dbHelper.cacheServerOrders([preview]);
            }
          } catch (e) {
            debugPrint("Error caching/reconciling online order locally: $e");
            if (neverSynced) return null;
          }

          if (Get.isRegistered<OrdersController>()) {
            final ordersController = Get.find<OrdersController>();
            final parsedOrder = ordersController.parseOrderResponse(
              realResponse,
            );
            ordersController.updateExistingOrder(parsedOrder);
          }

          _clearDashboardSearch();
          return realResponse;
        } else {
          showSafeSnackbar(
            "Error",
            "Failed to update order. Please try again.",
          );
          return null;
        }
      } catch (e) {
        log("❌ Error updating order online: $e");
        showSafeSnackbar("Error", "No internet connection or server error.");
        return null;
      }
    } catch (e) {
      log("❌ Error in updateOrder: $e");
      return null;
    }
  }

  Future<bool> cancelOrder(String invNo, {bool clearEditing = true}) async {
    try {
      final invoice = int.tryParse(invNo);
      if (invoice == null || invoice <= 0) return false;

      final response = await _apiService.post(
        ApiEndpoints.cancelSalesOrder,
        data: {
          "usr_id": int.tryParse(AppState.userId) ?? 0,
          "sales_odr_inv_no": invoice,
        },
      );
      if (response.statusCode != 200) return false;

      final data = response.data is String
          ? jsonDecode(response.data as String)
          : response.data;
      if (data is! Map || data['success'] == false) return false;

      final message = data['message'];
      final status = (message is Map ? message['status'] : null) ??
          data['status'];
      final acknowledged = status == null
          ? data['success'] == true
          : status.toString() == '1' || status.toString() == '200';
      if (!acknowledged) return false;

      if (clearEditing && editingInvNo.value == invNo) {
        stopEditing();
      }
      return true;
    } catch (e) {
      log("❌ Error in cancelOrder: $e");
      return false;
    }
  }

  Map<String, dynamic> _buildOfflineResponse({
    required String orderUuid,
    required Map<String, dynamic> body,
    required double totalWithTax,
    required double totalTax,
    required List<Map<String, dynamic>> saleItems,
    required bool isDraft,
    required DateTime now,
    required String branchInv,
    required String? tokenNo,
    bool isSplit = false,
    int? splitCount,
    List<double> splitAmounts = const [],
    bool isCompliment = false, // ✅ ADD
    bool isBill = false,
  }) {
    final dateStr = DateFormat('yyyy-MM-dd').format(now);
    final timeStr = DateFormat('HH:mm:ss').format(now);

    // Build sales_order_sub from saleItems so the printer has full item data
    final List<Map<String, dynamic>> orderSub = [];
    int fakeSubId = 1;
    for (final item in saleItems) {
      orderSub.add({
        "sales_ord_sub_id": fakeSubId++,
        "sales_ord_sub_ord_id": 0, // unknown until synced
        "sales_ord_sub_sales_inv_no": 0, // unknown until synced
        "sales_ord_sub_prod_id": item["salesub_prd_id"],
        "sales_ord_sub_rate": item["salesub_rate"],
        "sales_ord_sub_qty": item["salesub_qty"],
        "sales_ord_sub_rem_qty": item["salesub_qty"],
        "sales_ord_sub_discount": 0,
        "sales_ord_sub_date": dateStr,
        "sales_ord_sub_flags": 1,
        "sales_ord_sub_unit_id": item["salesub_unit_id"],
        "sales_ord_sub_tax_per": item["salesub_tax_per"],
        "sales_ord_sub_taxcat_id": item["prd_tax_cat_id"],
        "sales_ord_sub_tax_rate": item["salesub_tax"],
        "sales_odr_sub_is_addon": item["addon_parent_prd_id"] != null ? 1 : 0,
        "sales_odr_sub_is_compliment": 0,
        "sales_ord_sub_is_kot_printed": 0,
        "sales_odr_sub_addon_parent_prd_id": item["addon_parent_prd_id"] ?? 0,
        "sales_odr_sub_addon_parent_unit_id": item["addon_parent_unit_id"] ?? 0,
        "prd_name": item["prd_name"],
        "unit_display": item["salesub_unit_display"],
        "unit_base_qty": item["base_qty"],
        "cat_token_printer": _getTokenPrinterForItem(item),
        "sales_ord_sub_cgst_rate":
            (item["salesub_cgst_tax_per"] as num?)?.toDouble() ??
            ((item["salesub_tax_per"] as num? ?? 0) / 2),
        "sales_ord_sub_sgst_rate":
            (item["salesub_sgst_tax_per"] as num?)?.toDouble() ??
            ((item["salesub_tax_per"] as num? ?? 0) / 2),
        "is_split": isSplit,
        "split_count": splitCount,
        "split_amnt": splitAmounts,
        "item_desc": item["item_desc"],
      });
    }

    final resTable = body["res_table"] as Map<String, dynamic>? ?? {};

    return {
      "status": 200,
      "message": "Sales Order Added successfully (offline)",
      "id": null,
      "offline": true, // flag so callers can show "pending sync" if needed
      "is_compliment": isCompliment ? 1 : 0,
      "preview": {
        "sales_odr_id": null, // filled after SyncService pushes it
        "sales_odr_inv_no": null,
        "sales_odr_branch_inv": branchInv, // ✅ Added
        "sales_odr_token_no": tokenNo,
        'hub_revision': body['hub_revision'],
        "sales_odr_date": dateStr,
        "agent_name": selectedCaptainName.value,
        "sale_agent": body["sale_agent"],
        "sales_odr_time": timeStr,
        "sales_odr_total": isCompliment ? 0 : totalWithTax,
        "sales_odr_tax": totalTax,
        "cust_name": body["cust_name"],
        "vat_no": body["vat_no"],
        "tot_disc": body["sq_disc"],
        "sales_odr_roundoff": body["sales_roundoff"],
        "sales_odr_pos_status": isDraft
            ? 0
            : isBill
            ? 2
            : (isCompliment ? 3 : 1),
        "sales_odr_table_id": resTable["rt_id"],
        "sales_odr_table_name": body["table_name"],
        "sales_odr_no_seats": body["no_seats"],
        "sales_odr_order_type": AppState.orderType.id,
        // store uuid so callers can identify the local record
        "local_uuid": orderUuid,
        "sales_order_sub": orderSub,
      },
    };
  }

  Map<String, dynamic> _buildOfflineUpdateResponse({
    required Map<String, dynamic> body,
    required List<Map<String, dynamic>> saleItems,
    required double totalWithTax,
    required double totalTax,
    required bool isDraft,
    required DateTime now,
    bool isCompliment = false,
    bool isSplit = false,
    bool isBill = false,
    int? splitCount,
    List<double> splitAmounts = const [],
    String? branchInv,
  }) {
    final dateStr = DateFormat('yyyy-MM-dd').format(now);
    final timeStr = DateFormat('HH:mm:ss').format(now);

    final existingSubIds = saleItems
        .map((item) => int.tryParse(item['sales_ord_sub_id'].toString()))
        .whereType<int>()
        .toSet();
    int fakeSubId = 1;
    final List<Map<String, dynamic>> orderSub = [];

    for (final si in saleItems) {
      // Skip items marked for deletion — they shouldn't appear on the KOT
      final int isDeleted = (si['is_deleted'] as num? ?? 0).toInt();
      if (isDeleted == 1) continue;

      final int qty = (si['salesub_qty'] as num? ?? 0).toInt();
      if (qty <= 0) continue;

      final int isAddon = (si['is_addon'] as num? ?? 0).toInt();
      final String prdId = si['salesub_prd_id']?.toString() ?? '';
      final int unitId = (si['salesub_unit_id'] as num? ?? 0).toInt();

      // Keep saved row IDs and avoid reusing them for new preview rows.
      final existingSubId = int.tryParse(si['sales_ord_sub_id'].toString()) ?? 0;
      while (existingSubIds.contains(fakeSubId)) {
        fakeSubId++;
      }
      final resolvedSubId = existingSubId > 0 ? existingSubId : fakeSubId++;

      // Find matching cart item for token printer routing
      final cartItem = cartItems.firstWhereOrNull(
        (c) =>
            c.product.id == prdId &&
            c.unit.unitId == unitId &&
            !c.isDeleted.value,
      );

      orderSub.add({
        // Server response field names (what parseOrderResponse reads)
        "sales_ord_sub_id": resolvedSubId,
        "sales_ord_sub_ord_id": 0,
        "sales_ord_sub_sales_inv_no": 0,
        "sales_ord_sub_prod_id": si['salesub_prd_id'],
        "sales_ord_sub_rate": si['salesub_rate'],
        "sales_ord_sub_qty": qty,
        "sales_ord_sub_rem_qty": qty,
        "sales_ord_sub_discount": 0,
        "sales_ord_sub_date": dateStr,
        // is_edited items get flags==2 on server; we use 1 for offline display
        "sales_ord_sub_flags": 1,
        "sales_ord_sub_unit_id": si['salesub_unit_id'],
        "sales_ord_sub_tax_per": si['salesub_tax_per'],
        "sales_ord_sub_taxcat_id": si['prd_tax_cat_id'],
        "sales_ord_sub_tax_rate": si['salesub_tax'],
        "sales_odr_sub_is_addon": si['addon_parent_prd_id'] != null ? 1 : 0,
        "sales_odr_sub_is_compliment": 0,
        "sales_ord_sub_is_kot_printed": 0,
        "sales_odr_sub_addon_parent_prd_id": si['addon_parent_prd_id'] ?? 0,
        "sales_odr_sub_addon_parent_unit_id": si['addon_parent_unit_id'] ?? 0,
        "sales_ord_sub_cgst_rate":
            (si["salesub_cgst_tax_per"] as num?)?.toDouble() ??
            ((si["salesub_tax_per"] as num? ?? 0) / 2),
        "sales_ord_sub_sgst_rate":
            (si["salesub_sgst_tax_per"] as num?)?.toDouble() ??
            ((si["salesub_tax_per"] as num? ?? 0) / 2),
        // Display fields
        "prd_name": si['prd_name'],
        "unit_display": si['salesub_unit_display'],
        "baseUnitDis": si['salesub_unit_display'],
        "unit_base_qty": si['base_qty'] ?? 1.0,
        "prd_img_url": cartItem?.product.image ?? '',
        "prd_cat_id": cartItem?.product.categoryId ?? '',
        "cat_token_printer":
            si['cat_token_printer'] ??
            (cartItem != null ? _getTokenPrinterForItem(si) : null),
        // Aliases parseOrderResponse also reads
        "rate": si['salesub_rate'],
        "sales_ord_sub_amnt": si['salesub_amnt'],
        "salesub_qty": qty,
        "salesub_unit_id": si['salesub_unit_id'],
        "item_desc": si['item_desc'],
      });
    }

    final resTable = body["res_table"] as Map<String, dynamic>? ?? {};
    final processingTableList =
        resTable["processing_table"] as List<dynamic>? ?? [];
    final processingTable = processingTableList.isNotEmpty
        ? processingTableList.first as Map<String, dynamic>?
        : null;

    // For edits, the real server ID is in processing_table.sq_id
    final String? realServerId =
        processingTable?['sq_id']?.toString() ??
        processingTable?['sales_odr_id']?.toString();
    final String? realInvNo =
        processingTable?['sq_inv_no']?.toString() ??
        processingTable?['sales_odr_inv_no']?.toString();
    final String? realBranchInv = processingTable?['sales_odr_branch_inv']
        ?.toString(); // ✅ Added

    return {
      "status": 200,
      "offline": true,
      "is_compliment": isCompliment ? 1 : 0,
      "message": {"status": 1, "msg": "Update saved locally (Offline)"},
      "id": realServerId,
      "preview": {
        "sales_odr_id": realServerId,
        "sales_odr_inv_no": realInvNo ?? editingInvNo.value,
        "sales_odr_branch_inv":
            branchInv ?? realBranchInv ?? editingBranchInv.value,
        'hub_revision': body['hub_revision'],
        "sales_odr_token_no": editingTokenNo.value.isEmpty
            ? null
            : editingTokenNo.value,
        "sales_odr_date": dateStr,
        "sales_odr_time": timeStr,
        "agent_name": selectedCaptainName.value,
        "sale_agent": body["sale_agent"],
        "sales_odr_total": totalWithTax,
        "sales_odr_tax": totalTax,
        "cust_name": body["cust_name"],
        "vat_no": body["vat_no"],
        "tot_disc": body["sq_disc"],
        "sales_odr_roundoff": body["sales_roundoff"],
        "sales_odr_pos_status": isDraft
            ? 0
            : isBill
            ? 2
            : ((body['res_status'] as num?)?.toInt() ?? 1),
        "sales_odr_table_id": resTable["rt_id"],
        "sales_odr_table_name": body["table_name"],
        "sales_odr_no_seats": body["no_seats"],
        "sales_odr_order_type": body["pos_odr_type"],
        "local_uuid": editingOrderId.value,
        "sales_order_sub": orderSub,
        "is_split": isSplit,
        "split_count": splitCount,
        "split_amnt": splitAmounts,
      },
    };
  }

  int? _getTokenPrinterForItem(Map<String, dynamic> item) {
    final prdId = item["salesub_prd_id"]?.toString();
    if (prdId == null) return null;
    final cartItem = cartItems.firstWhereOrNull(
      (c) => c.product.id == prdId && !c.isDeleted.value,
    );
    return cartItem?.product.tokenPrinterId;
  }

}