import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show mapEquals, setEquals;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:restaurant_pos/app/modules/home/controller/dashboard_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/home_controller.dart';
import 'package:restaurant_pos/app/modules/cart/controller/cart_controller.dart';
import '../../../../helper/snackbar_helper.dart';
import '../../../data/Device_Roles/device_roles.dart';
import '../../../data/services/api_endpoints.dart';
import '../../../data/services/api_services.dart';
import '../../../data/services/database_helper.dart';
import '../../../data/services/local_hub_client.dart';
import '../../../data/services/local_hub_order_service.dart';
import '../../../data/utils/AppState.dart';
import '../../../theme/app_theme.dart';
import '../../../widgets/navigation_rail.dart';

enum TableStatus { vacant, partiallyOccupied, fullyOccupied }

class AreaModel {
  final int id;
  final String name;
  final int isDefault;
  final int priceGroupID;
  final List<TableModel> tables;

  AreaModel({
    required this.id,
    required this.name,
    required this.isDefault,
    required this.priceGroupID,
    required this.tables,
  });

  factory AreaModel.fromJson(Map<String, dynamic> json) {
    return AreaModel(
      id: (json['ra_id'] as num? ?? 0).toInt(),
      name: json['ra_name']?.toString() ?? '',
      isDefault: (json['ra_is_default'] as num? ?? 0).toInt(),
      priceGroupID: (json['ra_prcgrp_id'] as num? ?? 0).toInt(),
      tables: (json['pos_tables'] as List? ?? [])
          .map((t) => TableModel.fromJson(t as Map<String, dynamic>))
          .toList(),
    );
  }
}

class TableModel {
  final int id;
  final String name;
  final int chairCount;
  final int availableSeatCount;
  final List<dynamic> processingTable;

  TableModel({
    required this.id,
    required this.name,
    required this.chairCount,
    required this.availableSeatCount,
    required this.processingTable,
  });

  factory TableModel.fromJson(Map<String, dynamic> json) {
    final capacity = (json['rt_seat_count'] as num? ??
            (json['chair_count'] as num? ??
                (json['rt_avl_seat'] as num? ??
                    (json['rt_avl_seat_count'] as num? ??
                        (json['available_seat_count'] as num? ?? 0)))))
        .toInt();
    final availableSeats =
        (json['rt_avl_seat'] as num? ??
                json['rt_avl_seat_count'] as num? ??
                json['available_seat_count'] as num? ??
                capacity)
            .toInt();

    final processing = json['processing_table'];
    final decodedProcessing = processing is String
        ? jsonDecode(processing)
        : processing;

    return TableModel(
      id: (json['rt_id'] as num? ?? (json['id'] as num? ?? 0)).toInt(),
      name: (json['rt_name'] ?? (json['name'] ?? '')).toString(),
      chairCount: capacity,
      availableSeatCount: availableSeats,
      processingTable: decodedProcessing is List ? decodedProcessing : [],
    );
  }

  TableStatus get status {
    if (availableSeatCount <= 0) return TableStatus.fullyOccupied;
    if (availableSeatCount < chairCount) return TableStatus.partiallyOccupied;
    return TableStatus.vacant;
  }
}

class TablesController extends GetxController with WidgetsBindingObserver {
  final DatabaseHelper _dbHelper = DatabaseHelper.instance;
  final ApiService _apiService = Get.find<ApiService>();

  final areas = <AreaModel>[].obs;
  final selectedArea = Rxn<AreaModel>();
  final isLoading = true.obs;

  final selectedChairCount = 0.obs;

  // Track occupancy from local, unsynced orders
  final localOrdersOccupancy = <int, int>{}.obs;
  // Track which orders have a pending local update to avoid double counting with Hub/Cloud data
  final pendingUpdateIds = <String>{}.obs;

  bool _pollingActive = false;
  int _activeFetches = 0;

  Timer? _pollingTimer;

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    fetchTables();
    // Start polling only if the Tables page is already open (index 1).
    // Otherwise HomeController will turn it on when the user navigates there.
    if (Get.isRegistered<HomeController>() &&
        Get.find<HomeController>().selectedIndex.value == 1) {
      setPollingActive(true);
    }
  }


  @override
  void onClose() {
    _pollingTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.onClose();
  }
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only refresh on resume if the user is actually on the Tables page
    if (state == AppLifecycleState.resumed && _pollingActive) {
      _refreshFromPoll();
    }
  }

  /// Called by HomeController when the Tables page becomes visible / hidden.
  void setPollingActive(bool active) {
    if (_pollingActive == active) return;
    _pollingActive = active;
    if (active) {
      _startPolling();
    } else {
      _pollingTimer?.cancel();
      _pollingTimer = null;
    }
  }

  void _startPolling() {
    _pollingTimer?.cancel();
    final duration = DeviceConfig.operationMode == OperationMode.local
        ? const Duration(seconds: 5)
        : const Duration(seconds: 20);
    _pollingTimer = Timer.periodic(duration, (_) => _refreshFromPoll());
  }

  void _refreshFromPoll() {
    if (_activeFetches == 0) unawaited(fetchTables(silent: true));
  }

  int _safeInt(dynamic value) {
    if (value == null) return 0;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? 0;
    return 0;
  }

  Future<List<Map<String, dynamic>>> fetchCloudAreas({
    CancelToken? cancelToken,
  }) async {
    final response = await _apiService.post(
      ApiEndpoints.getTables,
      data: {'usr_id': int.tryParse(AppState.userId) ?? 0},
      cancelToken: cancelToken,
    );
    final body = response.data;
    final areas = body is Map ? body['data'] : body;
    if (response.statusCode != 200 || areas is! List) {
      throw StateError('Live table availability is unavailable.');
    }
    return areas.cast<Map<String, dynamic>>();
  }

  Future<void> refreshTables() async {
    if (DeviceConfig.isLocal && DeviceConfig.isServer) {
      isLoading.value = true;
      try {
        final cloudAreas = await fetchCloudAreas();
        await _dbHelper.insertAreas(cloudAreas);
      } catch (error) {
        debugPrint('Could not refresh cloud tables, using hub data: $error');
      }
    }
    await fetchTables();
  }

  // Dual-Load Strategy: Load from DB first (instant), then API for fresh status
  Future<void> fetchTables({bool silent = false, bool requireFresh = false}) async {
    _activeFetches++;
    try {
      if (DeviceConfig.isLocal && DeviceConfig.isServer && !requireFresh) {
        if (!silent && areas.isEmpty) isLoading.value = true;
        final snapshot = await LocalHubOrderService.instance.fetchMasterTables();
        if (snapshot['success'] == true && snapshot['data'] is List) {
          localOrdersOccupancy.clear();
          pendingUpdateIds.clear();
          _publishAreas(
            (snapshot['data'] as List)
                .cast<Map<String, dynamic>>()
                .map(AreaModel.fromJson)
                .toList(),
          );
        }
        return;
      }

      if (!silent) {
        if (areas.isEmpty) isLoading.value = true;
        await _updateLocalOccupancy();
        await _loadFromLocalDB();
        if (areas.isNotEmpty) isLoading.value = false;
      }

      List<dynamic> dataList = [];
      var hasAuthoritativeResponse = false;

      if (DeviceConfig.operationMode == OperationMode.local &&
          DeviceConfig.role == DeviceRole.client) {
        // LOCAL HUB MODE (Client)
        final hostIp = DeviceConfig.hostIp;
        if (hostIp != null && hostIp.isNotEmpty && DeviceConfig.hasAuthToken) {
          try {
            final hubResult = await LocalHubClient.instance.fetchMasterTables(
              hostIp: hostIp,
              port: DeviceConfig.hostPort,
            );
            if (hubResult['success'] == true && hubResult['data'] is List) {
              dataList = hubResult['data'];
              hasAuthoritativeResponse = true;
            }
          } catch (e) {
            debugPrint("fetchTables: Local Hub failed: $e");
          }
        }
      } else {
        // Online refresh or an explicit live availability check.
        try {
          dataList = await fetchCloudAreas();
          hasAuthoritativeResponse = true;
        } catch (e) {
          if (requireFresh) rethrow;
          debugPrint("fetchTables: Cloud API failed, using local cache: $e");
          return;
        }
      }

      if (requireFresh && !hasAuthoritativeResponse) {
        throw StateError('Live table availability is unavailable.');
      }
      if (hasAuthoritativeResponse) {
        // The API response is a complete snapshot; reconcile removals as well as updates.
        await _dbHelper.insertAreas(dataList.cast<Map<String, dynamic>>());
        await _updateLocalOccupancy();
        await _loadFromLocalDB();
      }
    } catch (e) {
      if (requireFresh) rethrow;
      debugPrint('Error fetching tables: $e');
    } finally {
      _activeFetches--;
      if (!silent) isLoading.value = false;
    }
  }

  Future<void> _updateLocalOccupancy() async {
    try {
      final unsynced = await _dbHelper.getUnsyncedOrders();
      final Map<int, int> occupancy = {};
      final Set<String> skipIds = {};
      final cartController = Get.find<CartController>();

      for (var order in unsynced) {
        final status = order['status']?.toString().toLowerCase();
        if (status == 'paid' || status == 'cancelled' || status == 'deleted')
          continue;

        final tableId = _safeInt(order['table_id']);
        if (tableId <= 0) continue;

        // Mark both UUID and server_id to avoid double counting with Host data
        final uuid = order['uuid']?.toString();
        if (uuid != null) skipIds.add(uuid);

        final serverId = order['server_id']?.toString();
        if (serverId != null && serverId.isNotEmpty) {
          skipIds.add(serverId);
        }

        if (cartController.isEditing &&
            (uuid == cartController.editingOrderId.value ||
                serverId == cartController.editingOrderId.value)) {
          continue;
        }

        int seats = 0;
        final payloadStr = order['payload'] as String?;
        if (payloadStr != null && payloadStr.isNotEmpty) {
          try {
            final payload = jsonDecode(payloadStr);
            seats = _safeInt(
              payload['no_seats'] ?? payload['sales_odr_no_seats'],
            );
          } catch (e) {}
        }
        occupancy[tableId] = (occupancy[tableId] ?? 0) + seats;
      }
      if (!mapEquals(localOrdersOccupancy, occupancy)) {
        localOrdersOccupancy.assignAll(occupancy);
      }
      if (!setEquals(pendingUpdateIds, skipIds)) {
        pendingUpdateIds.assignAll(skipIds);
      }
    } catch (e) {
      debugPrint("Error updating local occupancy: $e");
    }
  }

  Future<void> _loadFromLocalDB() async {
    final layout = await _dbHelper.getTableLayout();
    final tablesByArea = <int, List<TableModel>>{};
    for (final table in layout.tables) {
      final areaId = table['area_id'] as int?;
      if (areaId != null) {
        (tablesByArea[areaId] ??= []).add(TableModel.fromJson(table));
      }
    }

    final fetchedAreas = [
      for (final area in layout.areas)
        AreaModel(
          id: area['id'] as int,
          name: area['name'] as String,
          isDefault: area['is_default'] as int,
          priceGroupID: area['price_group_id'] as int,
          tables: tablesByArea[area['id']] ?? <TableModel>[],
        ),
    ];

    _publishAreas(fetchedAreas);
  }

  void _publishAreas(List<AreaModel> fetchedAreas) {
    areas.assignAll(fetchedAreas);
    if (areas.isEmpty) {
      selectedArea.value = null;
      return;
    }

    final previousAreaId = selectedArea.value?.id;
    selectedArea.value = areas.firstWhereOrNull((area) => area.id == previousAreaId) ?? areas.first;
  }

  void selectArea(AreaModel area) {
    selectedArea.value = area;
    unawaited(fetchTables(silent: true));
  }

  int getOccupiedCountForTable(
    TableModel table, {
    bool includeCurrentSelection = true,
  }) {
    final cartController = Get.find<CartController>();
    final listedSeats = table.processingTable.whereType<Map>().fold<int>(
      0,
      (total, order) =>
          total + _safeInt(order['sales_odr_no_seats'] ?? order['no_seats']),
    );
    // A snapshot can report occupied seats without listing every order.
    int occupied =
        (table.chairCount - table.availableSeatCount - listedSeats)
            .clamp(0, table.chairCount);

    // 1. Count from server-synced processing tables
    for (var order in table.processingTable) {
      if (order is Map) {
        final String? orderInvNo =
            order['sales_odr_inv_no']?.toString() ??
            order['sq_inv_no']?.toString();
        final orderIds = [
          order['sales_odr_id'],
          order['sq_id'],
          order['uuid'],
          order['local_uuid'],
        ].whereType<Object>().map((id) => id.toString());

        // Skip current editing order's seats in occupied calculation
        if (cartController.isEditing &&
            ((orderInvNo != null &&
                    orderInvNo.isNotEmpty &&
                    !const {'0', 'LOCAL', 'OFFLINE'}.contains(orderInvNo) &&
                    orderInvNo == cartController.editingInvNo.value) ||
                orderIds.contains(cartController.editingOrderId.value))) {
          continue;
        }

        // Skip orders that have a pending local update (we use the local count instead)
        if (orderIds.any(pendingUpdateIds.contains)) {
          continue;
        }

        occupied += _safeInt(order['sales_odr_no_seats'] ?? order['no_seats']);
      }
    }

    // 2. Count from local unsynced (offline) orders
    occupied += localOrdersOccupancy[table.id] ?? 0;

    // 3. Count current active selection in Cart
    if (includeCurrentSelection &&
        cartController.selectedTableId.value == table.id.toString()) {
      occupied += cartController.selectedChairCount.value;
    }

    return occupied;
  }

  List<TableModel> get visibleTables => selectedArea.value?.tables ?? [];

  void selectTable(TableModel table) {
    final cartController = Get.find<CartController>();
    final baseOccupiedCount = getOccupiedCountForTable(
      table,
      includeCurrentSelection: false,
    );
    if (baseOccupiedCount < table.chairCount) {
      if (cartController.selectedTableId.value == table.id.toString()) {
        selectedChairCount.value = cartController.selectedChairCount.value
            .clamp(0, table.chairCount - baseOccupiedCount)
            .toInt();
      } else {
        selectedChairCount.value = 0;
      }
      Get.dialog(
        ChairSelectionDialog(table: table, occupiedCount: baseOccupiedCount),
      );
    } else {
      Get.snackbar(
        "table_full".tr,
        "table_full_msg".tr,
        snackPosition: SnackPosition.BOTTOM,
        backgroundColor: Colors.redAccent,
        colorText: Colors.white,
      );
    }
  }

  void confirmSelection(TableModel table) {
    if (selectedChairCount.value == 0) {
      showSafeSnackbar("selection_required".tr, "select_chair_msg".tr);
      return;
    }

    final area = areas.firstWhereOrNull(
      (area) => area.tables.any((current) => current.id == table.id),
    );
    final latest = area?.tables.firstWhereOrNull(
      (current) => current.id == table.id,
    );
    if (latest == null ||
        selectedChairCount.value >
            latest.chairCount -
                getOccupiedCountForTable(latest, includeCurrentSelection: false)) {
      showSafeSnackbar("table_full".tr, "table_full_msg".tr);
      return;
    }

    final cartController = Get.find<CartController>();
    cartController.setTable(
      tableId: table.id.toString(),
      tableName: table.name,
      chairCount: selectedChairCount.value,
      areaId: area?.id ?? 0,
      areaName: area?.name ?? "",
      priceGroupId: area?.priceGroupID ?? 0,
    );

    Get.back();
    Get.find<HomeController>().changeIndex(0);
  }
}

class ChairSelectionDialog extends GetView<TablesController> {
  const ChairSelectionDialog({
    super.key,
    required this.table,
    required this.occupiedCount,
  });

  final TableModel table;
  final int occupiedCount;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final accent = posNavigationAccent(context);
    final available = (table.chairCount - occupiedCount).clamp(0, table.chairCount);

    return Obx(() {
      final selected = controller.selectedChairCount.value;
      return AlertDialog(
        scrollable: true,
        constraints: BoxConstraints.tightFor(
          width: (MediaQuery.sizeOf(context).width - 32).clamp(0.0, 460.0),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
        backgroundColor: colors.card,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: BorderSide(color: colors.border),
        ),
        title: Row(
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                color: accent.withValues(alpha: .12),
                borderRadius: BorderRadius.circular(9),
              ),
              child: SizedBox.square(
                dimension: 38,
                child: Icon(Icons.table_restaurant_outlined, color: accent, size: 21),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                table.name,
                style: TextStyle(color: colors.text, fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('select_chair_count'.tr, style: TextStyle(color: colors.text, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(
              'tables_seats_free'.trParams({
                'available': '$available',
                'total': '${table.chairCount}',
              }),
              style: TextStyle(color: colors.subtext),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                for (var count = 1; count <= available; count++)
                  ChoiceChip(
                    label: Text('$count'),
                    selected: selected == count,
                    showCheckmark: false,
                    selectedColor: accent.withValues(alpha: .16),
                    backgroundColor: colors.textField,
                    labelStyle: TextStyle(
                      color: selected == count ? accent : colors.text,
                      fontWeight: FontWeight.w700,
                    ),
                    onSelected: (_) => controller.selectedChairCount.value = count,
                  ),
              ],
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text('cancel'.tr),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: colors.isDark ? AppTheme.darkBg : Colors.white,
              minimumSize: const Size(0, 44),
            ),
            onPressed: selected < 1 || selected > available
                ? null
                : () => controller.confirmSelection(table),
            child: Text('confirm'.tr),
          ),
        ],
      );
    });
  }
}
