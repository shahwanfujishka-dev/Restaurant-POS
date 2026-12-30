import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:math' as math;
import 'package:collection/collection.dart';
import 'package:dio/dio.dart' show CancelToken, DioException;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:restaurant_pos/app/modules/home/controller/printer_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/table_controller.dart';
import '../../../../helper/snackbar_helper.dart';
import '../../../data/Device_Roles/device_roles.dart';
import '../../../data/models/order_model.dart';
import '../../../data/models/order_type.dart';
import '../../../data/services/api_endpoints.dart';
import '../../../data/services/api_services.dart';
import '../../../data/services/database_helper.dart';
import '../../../data/services/local_hub_client.dart';
import '../../../data/services/local_hub_order_service.dart';
import '../../../data/services/sync_service.dart';
import '../../../data/utils/AppState.dart';
import '../../../routes/app_pages.dart';
import '../../cart/controller/cart_controller.dart';
import '../../order_type/controller/order_type_controller.dart';
import '../views/dashoard/models/dashboard_models.dart';
import 'dashboard_controller.dart';
import 'home_controller.dart';
enum OrderDetailsState { loading, loaded, failed }
class OrdersController extends GetxController {
  final ApiService _apiService = Get.find<ApiService>();
  final DatabaseHelper _dbHelper = DatabaseHelper.instance;
  final orders = <OrderModel>[].obs;
  final soldOrders = <OrderModel>[].obs;
  final isLoading = false.obs;
  final isLoadingPaidOrders = false.obs;
  final _detailRequests = <String, Future<void>>{};
  final loadingOrderDetailsIds = <String>{}.obs;
  final printingOrderIds = <String>{}.obs;
  final detailsFailedIds = <String>{}.obs;
  final Map<String, OrderModel> _detailsCache = {};
  final selectedSoldDate = DateTime
      .now()
      .obs;

  Timer? _timer;
  int _activeOrdersRevision = 0;
  final _missingActiveOrders = <String>{};
  (int, OperationMode, DeviceRole, String?)? _activeListSource;
  bool _hasActiveRemoteSnapshot = false;
  int _soldOrdersRevision = 0;
  final currentTime = DateTime
      .now()
      .obs;

  @override
  void onInit() {
    super.onInit();
    fetchOrders();
    _startTimer();
  }

  @override
  void onClose() {
    _timer?.cancel();
    super.onClose();
  }

  void _startTimer() {
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      currentTime.value = DateTime.now();
    });
  }

  bool _sameOrder(OrderModel a, OrderModel b) =>
      a.id == b.id ||
          (_isRealInvNo(a.invNo) && _isRealInvNo(b.invNo) && a.invNo == b.invNo);

  String _orderKey(OrderModel o) =>
      _isRealInvNo(o.invNo) ? 'inv:${o.invNo}' : 'id:${o.id}';

  void _rememberItems(OrderModel o) {
    if (o.items.isEmpty) return;
    _detailsCache[_orderKey(o)] = o.copyWith(items: List.of(o.items));
  }

  String? _serverSyncTime(Map? row) {
    final value = row?['server_sync_time']?.toString();
    return value == null || value.isEmpty || value == '0' ? null : value;
  }

  bool _matchesDetails(OrderModel summary, OrderModel details) =>
      (summary.serverSyncTime == null ||
          summary.serverSyncTime == details.serverSyncTime) &&
      (summary.totalAmount - details.totalAmount).abs() < 0.01 &&
      (summary.totalTax - details.totalTax).abs() < 0.01 &&
      summary.status.value == details.status.value &&
      summary.chairNumber == details.chairNumber &&
      summary.tableId == details.tableId &&
      (summary.captainId == null || summary.captainId == details.captainId);

  List<OrderItem>? _cachedItemsFor(OrderModel o) {
    final details = _detailsCache[_orderKey(o)];
    return details != null && _matchesDetails(o, details)
        ? List.of(details.items)
        : null;
  }

  /// Single source of truth for "the best version of this order we have".
  /// Safe to call inside Obx.
  OrderModel resolveOrder(OrderModel ref) {
    final matches = [...orders, ...soldOrders].where((o) => _sameOrder(o, ref));
    final withItems = matches.firstWhereOrNull((o) => o.items.isNotEmpty);
    if (withItems != null) return withItems;

    final base = matches.isNotEmpty ? matches.first : ref;
    if (base.items.isNotEmpty) return base;

    final cached = _cachedItemsFor(base);
    return cached != null ? base.copyWith(items: cached) : base;
  }

  /// loading / loaded / failed, derived, never guessed from items.isEmpty alone.
  OrderDetailsState detailsState(OrderModel ref) {
    final o = resolveOrder(ref);
    if (loadingOrderDetailsIds.contains(o.id) ||
        (_isRealInvNo(o.invNo) && loadingOrderDetailsIds.contains(o.invNo))) {
      return OrderDetailsState.loading;
    }
    if (o.items.isNotEmpty) return OrderDetailsState.loaded;
    if (detailsFailedIds.contains(o.id)) return OrderDetailsState.failed;
    return OrderDetailsState.loading; // not started yet, so no flash of the error
  }

  String getElapsedTime(DateTime createdAt) {
    final diff = currentTime.value.difference(createdAt);
    if (diff.isNegative) return "00:00";

    final hours = diff.inHours;
    final minutes = diff.inMinutes.remainder(60);
    final seconds = diff.inSeconds.remainder(60);

    if (hours > 0) {
      return "${hours.toString().padLeft(2, '0')}:${minutes.toString().padLeft(
          2, '0')}:${seconds.toString().padLeft(2, '0')}";
    }
    return "${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(
        2, '0')}";
  }

  bool _isRefreshingInBackground = false;

  Future<void> fetchOrders() => _refreshOrders(silent: false);

  String? _hostCancellationRevision;

  Future<void> checkHostCancellations(String revision) async {
    if (revision.isEmpty || revision == _hostCancellationRevision ||
        !DeviceConfig.isLocal || !DeviceConfig.isClient ||
        AppState.isChangingUser) {
      return;
    }
    await refreshOrdersInBackground();
  }

  Future<void> refreshOrdersInBackground() async {
    if (isClosed || _isRefreshingInBackground ||
        isLoading.value || isLoadingPaidOrders.value) {
      return;
    }

    _isRefreshingInBackground = true;
    try {
      await _refreshOrders(silent: true);
    } finally {
      _isRefreshingInBackground = false;
    }
  }

  Future<void> _refreshOrders({required bool silent}) async {
    try {
      if (!silent) isLoading.value = true;
      final soldRefresh = _fetchSoldOrders(silent: silent);
      await Future.wait([
        _fetchActiveOrders(
          silent: silent,
          soldRefresh: DeviceConfig.isOnline || DeviceConfig.isClient
              ? soldRefresh
              : null,
        ),
        soldRefresh,
      ]);
    } catch (e) {
      debugPrint("Error fetching orders: $e");
    } finally {
      if (!silent) isLoading.value = false;
    }
  }

  Future<void> fetchOrdersSafely() async {
    await fetchOrders();
  }

  DateTime _parseOrderTime(Map<String, dynamic> map) {
    final dateStr = map['sales_odr_date']?.toString() ??
        map['sales_odr_datetime']?.toString().split(' ')[0] ??
        map['created_at']?.toString().split(' ')[0] ??
        DateFormat('yyyy-MM-dd').format(DateTime.now());
    final timeStr = map['sales_odr_time']?.toString() ??
        map['sales_odr_datetime']?.toString().split(' ').last ??
        map['created_at']?.toString().split(' ').last ??
        '00:00:00';

    final dateTimeStr = '$dateStr $timeStr';
    return DateTime.tryParse(dateTimeStr) ?? DateTime.now();
  }

  String _firstNonEmptyValue(List<dynamic> values) {
    for (final v in values) {
      if (v != null && v
          .toString()
          .isNotEmpty && v.toString() != 'null') {
        return v.toString();
      }
    }
    return '';
  }

  String? _customerTaxId(Map? data) {
    final customer = data?['cust_id'];
    return (data?['vat_no'] ??
            (customer is Map ? customer['vat_no'] : null))
        ?.toString()
        .trim();
  }

  /// Server keeps edit history: superseded rows have sales_ord_sub_flags == 0.
  bool _isSupersededRow(dynamic r) {
    if (r is! Map) return false;
    final f = r['sales_ord_sub_flags'];
    if (f == null) return false; // local/hub payloads (sale_items) have no flag
    return (int.tryParse(f.toString()) ?? 1) == 0;
  }

  Map<dynamic, dynamic> _resolveAddonOwners(List<dynamic> rows) {
    final owners = Map<dynamic, dynamic>.identity();
    for (var index = 0; index < rows.length; index++) {
      final addon = rows[index];
      if (!_isAddonRow(addon)) continue;

      final productId = (addon['addon_parent_prd_id'] ??
              addon['sales_odr_sub_addon_parent_prd_id'])
          ?.toString();
      final unitId = (addon['addon_parent_unit_id'] ??
              addon['sales_odr_sub_addon_parent_unit_id'] ??
              0)
          .toString();
      final superseded = _isSupersededRow(addon);

      bool matches(dynamic row) {
        if (_isAddonRow(row)) return false;
        final product = (row['salesub_prd_id'] ??
                row['sales_ord_sub_prod_id'] ??
                row['salesub_prd'])
            ?.toString();
        final unit = (row['salesub_unit_id'] ??
                row['sales_ord_sub_unit_id'] ??
                0)
            .toString();
        return productId != null &&
            product == productId &&
            (unitId == '0' || unit == '0' || unit == unitId);
      }

      final previous = rows
          .take(index)
          .lastWhereOrNull((row) => matches(row) &&
              (!superseded || _isSupersededRow(row)));
      if (previous != null && _isSupersededRow(previous) == superseded) {
        owners[addon] = previous;
        continue;
      }

      // Edits append replacement parent rows, but unchanged add-ons keep
      // their original IDs and can still precede the replacement.
      final replacement = rows.skip(index + 1).firstWhereOrNull(
        (row) => matches(row) && _isSupersededRow(row) == superseded,
      );
      if (replacement != null) owners[addon] = replacement;
    }
    return owners;
  }

  Future<void> _fetchActiveOrders({
    required bool silent,
    Future<void>? soldRefresh,
  }) async {
    final revision = ++_activeOrdersRevision;
    final source = (
      AppState.sessionVersion,
      DeviceConfig.operationMode,
      DeviceConfig.role,
      DeviceConfig.isLocal && DeviceConfig.isClient ? DeviceConfig.hostIp : null,
    );
    try {
      final isHubClient = DeviceConfig.isLocal && DeviceConfig.isClient;
      final ordersData = isHubClient
          ? await _dbHelper.getOrdersPendingHubSync()
          : await _dbHelper.getActiveLocalOrders();

      final List<OrderModel> finalOrders = ordersData
          .map((json) => _mapJsonToOrderModel(json))
          .where(
            (o) =>
        o.status.value != OrderStatus.paid &&
            o.status.value != OrderStatus.cancelled,
      ).toList();
      List<OrderModel> allProcessingOrders = [];
      try {
        final tablesController = Get.find<TablesController>();
        await tablesController.fetchTables(
          silent: silent,
          requireFresh: DeviceConfig.isOnline,
        );

        for (var area in tablesController.areas) {
          for (var table in area.tables) {
            for (var processing in table.processingTable) {
              if (processing is Map<String, dynamic> &&
                  _isActiveServerOrder(processing)) {
                final orderType =
                (processing['sales_odr_order_type'] as num? ?? 0).toInt();
                int posStatus =
                    (processing['sales_odr_pos_status'] as num? ??
                            processing['res_status'] as num? ??
                            0)
                        .toInt();

                OrderStatus status;
                if (posStatus == 1) {
                  status = OrderStatus.pending;
                } else if (posStatus == 2) {
                  status = OrderStatus.billed;
                } else {
                  status = OrderStatus.draft;
                }

                allProcessingOrders.add(
                  OrderModel(
                    id: (processing['sales_odr_id'] ?? '').toString(),
                    serverSyncTime: _serverSyncTime(processing),
                    tableId: (processing['sales_odr_table_id'] ?? table.id)
                        .toString(),
                    invNo: (processing['sales_odr_inv_no'] ?? '').toString(),
                    branchInv: _firstNonEmptyValue([
                      processing['sales_odr_sales_branch_inv'],
                      processing['sales_odr_branch_inv'],
                      processing['sales_branch_inv'],
                    ]),
                    tableName: _resolveName(processing, orderType, table.name),
                    captainName: _captainName(processing),
                    captainId: _captainId(processing),
                    customerName:
                    (processing['sq_cust_name'] ??
                        processing['customer_name'] ??
                        processing['cust_name'] ??
                        '')
                        ?.toString(),
                    tokenNo: OrderModel.tokenFrom(processing),
                    chairNumber: (processing['sales_odr_no_seats'] as num? ?? 0)
                        .toInt(),
                    sales_odr_pos_status: posStatus,
                    items: [],
                    status: status,
                    createdAt: DateTime.tryParse(processing['sales_odr_datetime'] ?? '',) ?? DateTime.now(),
                    orderTime: _parseOrderTime(processing),
                    subTotal:
                    (processing['tot_rate'] as num? ??
                        processing['sub_total'] as num? ??
                        0.0)
                        .toDouble(),
                    totalAmount:
                    (processing['sales_odr_total'] ??
                        processing['tot_amount'] ??
                        processing['total_amount'] ??
                        processing['sq_total'] as num? ??
                        0.0)
                        .toDouble(),
                    areaId: area.id,
                    areaName: area.name,
                    priceGroupId: area.priceGroupID,
                    totalTax:
                    (processing['sales_odr_tax'] ??
                        processing['tot_tax'] ??
                        processing['total_tax'] as num? ??
                        0.0)
                        .toDouble(),
                    totalCgst: (processing['tot_cgst_tax'] as num? ?? 0.0)
                        .toDouble(),
                    totalSgst: (processing['tot_sgst_tax'] as num? ?? 0.0)
                        .toDouble(),
                    sales_odr_order_type: orderType,
                    discount:
                    (processing['tot_disc'] ??
                        processing['discount'] as num? ??
                        0.0)
                        .toDouble(),
                    roundOff: (processing['sales_odr_roundoff'] as num? ?? 0.0)
                        .toDouble(),
                    qrLink:
                    (processing['qr_link'] ?? processing['zatca_qr'] ?? '')
                        .toString(),
                  ),
                );
              }
            }
          }
        }
      } catch (e) {
        debugPrint("fetchOrders: Could not load tables (offline?): $e");
      }

      List<OrderModel> fetchedOrders = [];
      var loadedRemoteOrders = false;
      String? cancellationRevision;

      if (DeviceConfig.operationMode == OperationMode.local) {
        if (DeviceConfig.role == DeviceRole.client) {
          final hostIp = DeviceConfig.hostIp;
          if (hostIp != null &&
              hostIp
                  .trim()
                  .isNotEmpty &&
              DeviceConfig.hasAuthToken) {
            try {
              final hubResult = await LocalHubClient.instance.fetchActiveOrders(
                hostIp: hostIp,
                port: DeviceConfig.hostPort,
              );
              final rows = _readOrderList(hubResult, idField: 'uuid');
              cancellationRevision = hubResult['cancellation_revision']?.toString();
              fetchedOrders = rows.map(_mapJsonToOrderModel).toList();
              loadedRemoteOrders = true;
            } catch (e) {
              debugPrint("fetchOrders: Local Hub fetch failed (client): $e");
            }
          }
        }
      } else {
        try {
          final response = await _apiService.post(
            ApiEndpoints.listOrders,
            data: {"usr_id": int.tryParse(AppState.userId) ?? 0},
          );

          if (response.statusCode == 200) {
            final data = _readOrderList(response.data)
                .where(_isActiveServerOrder)
                .toList();
            try {
              await _dbHelper.cacheServerOrders(data);
            } catch (e) {
              debugPrint("Error caching fetched online orders: $e");
            }
            fetchedOrders = data.map((json) {
              final orderType = (json['sales_odr_order_type'] as num? ?? 0)
                  .toInt();
              int posStatus =
                  (json['sales_odr_pos_status'] as num? ??
                          json['res_status'] as num? ??
                          0)
                      .toInt();

              OrderStatus status;
              if (posStatus == 1) {
                status = OrderStatus.pending;
              } else if (posStatus == 2) {
                status = OrderStatus.billed;
              } else {
                status = OrderStatus.draft;
              }

              final processingOrder = allProcessingOrders.firstWhereOrNull(
                    (o) =>
                o.invNo == (json['sales_odr_inv_no'] ?? '').toString(),
              );

              return OrderModel(
                id: (json['sales_odr_id'] ?? '').toString(),
                serverSyncTime: _serverSyncTime(json) ??
                    processingOrder?.serverSyncTime,
                tableId:
                (json['sales_odr_table_id'] ??
                    processingOrder?.tableId ??
                    '')
                    .toString(),
                invNo: (json['sales_odr_inv_no'] ?? '').toString(),
                branchInv: _firstNonEmptyValue([
                  json['sales_odr_sales_branch_inv'],
                  json['sales_odr_branch_inv'],
                  json['sales_branch_inv'],
                  processingOrder?.branchInv,
                ]),
                tableName: _resolveName(
                  json,
                  orderType,
                  processingOrder?.tableName ?? 'unknown_table'.tr,
                ),
                customerName:
                (json['sq_cust_name'] ??
                    json['customer_name'] ??
                    json['cust_name'] ??
                    processingOrder?.customerName)
                    ?.toString(),
                tokenNo: OrderModel.tokenFrom(json) ?? processingOrder?.tokenNo,
                chairNumber:
                (json['sales_odr_no_seats'] as num? ??
                    processingOrder?.chairNumber ??
                    0)
                    .toInt(),
                captainName: _captainName(json) ?? processingOrder?.captainName,
                captainId: _captainId(json) ?? processingOrder?.captainId,
                sales_odr_pos_status: posStatus,
                items: [],
                status: status,
                createdAt:
                DateTime.tryParse(json['sales_odr_datetime'] ?? '') ??
                    processingOrder?.createdAt ??
                    DateTime.now(),
                orderTime: _parseOrderTime(json),
                subTotal:
                (json['tot_rate'] as num? ??
                    json['sub_total'] as num? ??
                    processingOrder?.subTotal ??
                    0.0)
                    .toDouble(),
                totalAmount:
                (json['sales_odr_total'] ??
                    json['tot_amount'] ??
                    json['total_amount'] ??
                    json['sq_total'] as num? ??
                    processingOrder?.totalAmount ??
                    0.0)
                    .toDouble(),
                areaId: processingOrder?.areaId,
                areaName: processingOrder?.areaName,
                priceGroupId: processingOrder?.priceGroupId,
                totalTax:
                (json['sales_odr_tax'] ??
                    json['tot_tax'] ??
                    json['total_tax'] as num? ??
                    0.0)
                    .toDouble(),
                totalCgst:
                (json['tot_cgst_tax'] as num? ??
                    processingOrder?.totalCgst ??
                    0.0)
                    .toDouble(),
                totalSgst:
                (json['tot_sgst_tax'] as num? ??
                    processingOrder?.totalSgst ??
                    0.0)
                    .toDouble(),
                sales_odr_order_type: orderType,
                discount:
                (json['tot_disc'] ??
                    json['discount'] ??
                    processingOrder?.discount ??
                    0.0)
                    .toDouble(),
                roundOff:
                (json['sales_odr_roundoff'] ??
                    processingOrder?.roundOff ??
                    0.0)
                    .toDouble(),
                qrLink:
                (json['qr_link'] ??
                    json['zatca_qr'] ??
                    processingOrder?.qrLink ??
                    '')
                    .toString(),
              );
            }).toList();
            loadedRemoteOrders = true;
          }
        } catch (e) {
          debugPrint("fetchOrders: Could not load order list (offline?): $e");
        }
      }

      // Host payments may only appear in the client's Paid Orders list.
      await soldRefresh;
      final paidRows = await _dbHelper.paidIdentities([
        for (final candidate in [
          ...orders, ...finalOrders, ...fetchedOrders, ...allProcessingOrders,
        ]) ...[candidate.id, if (_isRealInvNo(candidate.invNo)) candidate.invNo],
      ]);
      final paidIds = {
        if (isHubClient && _activeListSource == source)
          for (final order in _remotePaid)
            if (order.id != '0') order.id,
        for (final row in paidRows) ...[
          row['uuid']?.toString(),
          row['server_id']?.toString(),
        ],
      }..removeAll({null, ''});
      final paidInvoices = paidRows
          .map((row) => row['inv_no']?.toString() ?? '')
          .where(_isRealInvNo)
          .toSet();
      bool isPaid(OrderModel order) =>
          paidIds.contains(order.id) || paidInvoices.contains(order.invNo);

      // A refresh started before a submitted order can have an older snapshot.
      if (revision != _activeOrdersRevision || isClosed ||
          AppState.sessionVersion != source.$1) {
        return;
      }

      final sameSource = _activeListSource == source;
      if (!sameSource) {
        _activeListSource = source;
        _hasActiveRemoteSnapshot = false;
        _missingActiveOrders.clear();
      }
      final previousOrders = sameSource
          ? orders.where((order) => _isVisibleOrder(order) && !isPaid(order))
          : const <OrderModel>[];
      finalOrders.removeWhere(isPaid);

      if (DeviceConfig.isOnline || isHubClient) {
        final liveOrders = [
          ...fetchedOrders,
          if (!isHubClient) ...allProcessingOrders,
        ];
        if (!isHubClient && (loadedRemoteOrders || _hasActiveRemoteSnapshot)) {
          finalOrders.removeWhere(
            (order) => !order.isUnsynced &&
                !liveOrders.any((live) => _sameOrder(order, live)),
          );
        }

        // A single incomplete response should not remove an order already on screen.
        final missing = <String>{};
        for (final order in previousOrders) {
          if (liveOrders.any((live) => _sameOrder(order, live)) ||
              finalOrders.any((local) => _sameOrder(order, local))) {
            continue;
          }
          final key = _orderKey(order);
          if (!loadedRemoteOrders || !_missingActiveOrders.contains(key)) {
            finalOrders.add(order);
          }
          if (loadedRemoteOrders) missing.add(key);
        }
        _missingActiveOrders
          ..clear()
          ..addAll(missing);
        _hasActiveRemoteSnapshot = _hasActiveRemoteSnapshot || loadedRemoteOrders;
      }

      final detailsToRefresh = <OrderModel>[];

      void reconcileOrder(OrderModel serverOrder) {
        if (!_isVisibleOrder(serverOrder) || isPaid(serverOrder)) return;
        final existingIndex = finalOrders.indexWhere(
          (order) => _sameOrder(order, serverOrder),
        );

        final localOrder = existingIndex < 0 ? null : finalOrders[existingIndex];
        if (localOrder != null && (isHubClient || localOrder.isUnsynced)) {
          return;
        }

        if (serverOrder.items.isNotEmpty) {
          _rememberItems(serverOrder);
          if (existingIndex < 0) {
            finalOrders.add(serverOrder);
          } else {
            finalOrders[existingIndex] = serverOrder;
          }
          return;
        }

        final previous = orders.firstWhereOrNull(
          (order) => _sameOrder(order, serverOrder) && order.items.isNotEmpty,
        );
        final details = localOrder != null && localOrder.items.isNotEmpty
            ? localOrder
            : previous ?? _detailsCache[_orderKey(serverOrder)];
        if (DeviceConfig.isOnline &&
            details != null &&
            _isRealInvNo(serverOrder.invNo) &&
            (!_matchesDetails(serverOrder, details) ||
                (!silent && serverOrder.serverSyncTime == null))) {
          _rememberItems(details);
          detailsToRefresh.add(serverOrder);
          if (existingIndex < 0) {
            finalOrders.add(serverOrder);
          } else {
            finalOrders[existingIndex] = serverOrder;
          }
          return;
        }

        if (localOrder != null) {
          localOrder.discount = serverOrder.discount;
          localOrder.roundOff = serverOrder.roundOff;
          localOrder.subTotal = serverOrder.subTotal;
          localOrder.qrLink = serverOrder.qrLink;
          localOrder.totalCgst = serverOrder.totalCgst;
          localOrder.totalSgst = serverOrder.totalSgst;
          localOrder.status.value = serverOrder.status.value;
          finalOrders[existingIndex] = localOrder.copyWith(
            captainName: serverOrder.captainName,
            captainId: serverOrder.captainId,
            tokenNo: serverOrder.tokenNo,
            totalAmount: serverOrder.totalAmount,
            totalTax: serverOrder.totalTax,
            sales_odr_pos_status: DeviceConfig.isOnline
                ? serverOrder.sales_odr_pos_status
                : null,
          );

          if (DeviceConfig.isLocal) return;
          _dbHelper.updateOrderStatusByUuid(
            localOrder.id,
            localOrder.status.value.name,
            isSynced: 1,
            refreshingCache: true,
            serverId: serverOrder.id,
            invNo: serverOrder.invNo,
            branchInv: serverOrder.branchInv,
            total: serverOrder.totalAmount,
            tax: serverOrder.totalTax,
          );
        } else {
          finalOrders.add(serverOrder);
        }
      }

      for (var fOrder in fetchedOrders) {
        reconcileOrder(fOrder);
      }

      if (!isHubClient) {
        for (final order in allProcessingOrders) {
          if ((DeviceConfig.isLocal &&
                  finalOrders.any((local) => _sameOrder(local, order))) ||
              fetchedOrders.any((cloud) => _sameOrder(cloud, order))) {
            continue;
          }
          reconcileOrder(order);
        }
      }

      finalOrders.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      List<OrderModel> visibleOrders = finalOrders;
      if (DeviceConfig.operationMode == OperationMode.local &&
          DeviceConfig.showMyOrdersOnly) {
        visibleOrders = finalOrders
            .where((o) => o.createdByDeviceId == DeviceConfig.deviceId)
            .toList();
      }
      for (final o in visibleOrders) {
        if (o.items.isEmpty) {
          if (detailsToRefresh.contains(o)) continue;
          final cached = _cachedItemsFor(o);
          if (cached != null) o.items.addAll(cached);
        }
      }
      orders.assignAll(visibleOrders.where(_isVisibleOrder));
      if (isHubClient && loadedRemoteOrders) {
        // Keep polling until a second snapshot confirms any missing orders.
        final needsConfirmation = orders.any(
          (order) => _missingActiveOrders.contains(_orderKey(order)),
        );
        _hostCancellationRevision = needsConfirmation ? null : cancellationRevision;
      }
      final pending = detailsToRefresh.where(orders.contains).iterator;
      Future<void> refreshDetails() async {
        while (revision == _activeOrdersRevision && pending.moveNext()) {
          await fetchOrderDetails(pending.current);
        }
      }

      await Future.wait(List.generate(
        math.min(4, detailsToRefresh.length),
        (_) => refreshDetails(),
      ));
    } catch (e) {
      debugPrint("Error fetching active orders: $e");
    }
  }

  void _traceDownload(OrderModel order, String message) {
    if (!kDebugMode) return;
    String safe(String value) => value.isEmpty
        ? '<empty>'
        : value.replaceAll(RegExp(r'[^a-zA-Z0-9_./-]'), '?').split('').take(64).join();
    debugPrint('[OrderDownload] id=${safe(order.id)} '
        'invoice=${safe(order.invNo)} $message');
  }

  Future<int> cacheActiveOrdersForHost({
    required CancelToken cancelToken,
    required void Function(int checked, int total) onProgress,
  }) async {
    final response = await _apiService.post(
      ApiEndpoints.listOrders,
      data: {'usr_id': int.tryParse(AppState.userId) ?? 0},
      cancelToken: cancelToken,
    );
    if (cancelToken.isCancelled) return 0;
    final body = response.data;
    final data = body is Map ? body['data'] : null;
    if (response.statusCode != 200 || data is! List) {
      throw StateError('Could not fetch active online orders');
    }

    final serverOrders = data
        .whereType<Map<String, dynamic>>()
        .where(_isVisibleServerOrder)
        .toList();
    final listedIds = serverOrders
        .map((order) => order['sales_odr_id']?.toString())
        .toSet();
    final listedInvoices = serverOrders
        .map((order) => order['sales_odr_inv_no']?.toString() ?? '')
        .where(_isRealInvNo)
        .toSet();
    var tableOrdersAvailable = true;
    try {
      final cloudAreas = await Get.find<TablesController>().fetchCloudAreas(
        cancelToken: cancelToken,
      );
      if (cancelToken.isCancelled) return 0;
      await _dbHelper.insertAreas(cloudAreas);
      for (final area in cloudAreas.map(AreaModel.fromJson)) {
        for (final table in area.tables) {
          final processing = table.processingTable.whereType<Map<String, dynamic>>();
          for (final row in processing) {
            final id = row['sales_odr_id']?.toString();
            final invoice =
                (row['sales_odr_inv_no'] ?? row['sq_inv_no'])?.toString() ?? '';
            if (id == null ||
                id.isEmpty ||
                listedIds.contains(id) ||
                listedInvoices.contains(invoice) ||
                !_isVisibleServerOrder(row)) {
              continue;
            }
            listedIds.add(id);
            if (_isRealInvNo(invoice)) listedInvoices.add(invoice);
            serverOrders.add({
              ...row,
              'sales_odr_inv_no': invoice,
              'sales_odr_order_type':
                  row['sales_odr_order_type'] ?? OrderType.dineIn.id,
              'sales_odr_table_id': row['sales_odr_table_id'] ?? table.id,
              'sales_odr_table_name': row['sales_odr_table_name'] ?? table.name,
              'sales_odr_pos_status':
                  row['sales_odr_pos_status'] ?? row['res_status'] ?? 0,
            });
          }
        }
      }
    } catch (error) {
      if (cancelToken.isCancelled) return 0;
      tableOrdersAvailable = false;
      debugPrint('Could not download active table orders: $error');
    }

    await _dbHelper.cacheServerOrders(serverOrders);
    final rows = await _dbHelper.ordersForDetailDownload(activeOnly: true);
    // Only the current order and table responses define this download.
    // A cached invoice can be reused, so match the persisted server ID.
    bool isListed(Map<String, dynamic> row) {
      final id = row['server_id']?.toString();
      return id != null && id.isNotEmpty && listedIds.contains(id);
    }

    final missingDetails = rows
        .where(isListed)
        .map(_mapJsonToOrderModel)
        .where((order) => !order.isUnsynced && order.items.isEmpty)
        .toList();
    bool canRequest(OrderModel order) =>
        _isRealInvNo(order.invNo) && (int.tryParse(order.invNo) ?? 0) > 0;
    final downloadable = missingDetails.where(canRequest).toList();

    if (kDebugMode) {
      debugPrint('[OrderDownload] cloud=${serverOrders.length} '
          'eligibleActive=${rows.length} missing=${missingDetails.length} '
          'downloadable=${downloadable.length}');
      for (final order in missingDetails) {
        final action = canRequest(order)
            ? 'request invoice=${order.invNo}'
            : 'skipped: missing or invalid invoice';
        _traceDownload(order, 'listedByCloud=true $action');
      }
    }
    onProgress(0, downloadable.length);
    for (var index = 0; index < downloadable.length; index++) {
      if (cancelToken.isCancelled) return 0;
      await _fetchOrderDetails(
        downloadable[index],
        cancelToken: cancelToken,
        downloadFromCloud: true,
      );
      onProgress(index + 1, downloadable.length);
    }
    if (cancelToken.isCancelled) return 0;
    if (!tableOrdersAvailable) {
      throw StateError('Could not check all active table orders');
    }
    if (missingDetails.isEmpty) return 0;

    // A payment or edit during the request takes priority over the download.
    final cachedRows = await _dbHelper.ordersForDetailDownload(activeOnly: true);
    final stillMissing = cachedRows
        .where(isListed)
        .map(_mapJsonToOrderModel)
        .where((order) => order.items.isEmpty)
        .map((order) => order.id)
        .toSet();
    final unresolved = missingDetails
        .where((order) => stillMissing.contains(order.id))
        .toList();
    if (kDebugMode) {
      for (final order in unresolved) {
        _traceDownload(order, 'UNRESOLVED: no matching active order with items after retry');
      }
      debugPrint('[OrderDownload] unresolved=${unresolved.length}');
    }
    return unresolved.length;
  }

  Future<void> downloadAllOrders({int soldDays = 1}) async {
    if (DeviceConfig.operationMode == OperationMode.local) return;
    try {
      final res = await _apiService.post(
        ApiEndpoints.listOrders,
        data: {"usr_id": int.tryParse(AppState.userId) ?? 0},
      );
      if (res.statusCode == 200) {
        final List<dynamic> data = res.data['data'] ?? [];
        await _dbHelper.cacheServerOrders(data);
        await _dbHelper.pruneSyncedActiveOrders(
          data.map((o) => (o['sales_odr_id'] ?? '').toString()).toSet(),
        );
      }

      for (int i = 0; i < soldDays; i++) {
        final d = DateFormat(
          'yyyy-MM-dd',
        ).format(DateTime.now().subtract(Duration(days: i)));
        final r = await _apiService.post(
          ApiEndpoints.listSoldOrders,
          data: {"usr_id": int.tryParse(AppState.userId) ?? 0, "date": d},
        );
        if (r.statusCode == 200)
          await _dbHelper.cacheSoldOrders(r.data['data'] ?? [],
              historyStart: DatabaseHelper.currentPaidHistoryStart);
      }

      final rows = await _dbHelper.ordersForDetailDownload(activeOnly: false);
      for (final row in rows) {
        await fetchOrderDetails(_mapJsonToOrderModel(row));
      }
    } catch (e) {
      debugPrint("downloadAllOrders failed (offline?): $e");
    }
  }

  bool _isAddonRow(dynamic i) {
    final flag =
        int.tryParse(
          (i['is_addon'] ?? i['sales_odr_sub_is_addon'] ?? 0).toString(),
        ) ??
            0;
    final parent =
        int.tryParse(
          (i['addon_parent_prd_id'] ??
              i['sales_odr_sub_addon_parent_prd_id'] ??
              0)
              .toString(),
        ) ??
            0;
    return flag == 1 || parent > 0;
  }

  List<Map<String, dynamic>> _readOrderList(
    dynamic response, {
    String idField = 'sales_odr_id',
  }) {
    final rows = response is Map ? response['data'] : null;
    if (rows is! List || response['success'] == false) {
      throw const FormatException('Invalid order list response');
    }
    return rows.map((row) {
      if (row is! Map || (row[idField]?.toString().trim() ?? '').isEmpty) {
        throw const FormatException('Order list contains a row without an ID');
      }
      return Map<String, dynamic>.from(row);
    }).toList();
  }

  List<OrderModel> _remotePaid = [];
  bool _history = false;
  String _paidQuery = '';
  int _pageRevision = 0;
  bool _readingPage = false;
  final hasMorePaid = false.obs;
  String? _beforeTime;
  int? _beforeId;
  bool _moreLocal = true;
  int _remoteIndex = 0;
  List<OrderModel> _matchingRemote = [];
  final _localBuffer = <OrderModel>[];
  final _seenPaidIds = <String>{};
  final _seenPaidInvoices = <String>{};
  late DateTime _paidStart;
  late DateTime _paidEnd;

  bool _matchesPaid(OrderModel order) {
    if (!_isVisibleOrder(order)) return false;
    final q = _paidQuery;
    if (q.isEmpty) return true;
    return order.invNo.toLowerCase().contains(q) ||
        (order.displayInvNo.isEmpty ? order.id : order.displayInvNo).toLowerCase().contains(q) ||
        (OrderModel.validToken(order.tokenNo)?.toLowerCase().contains(q) ?? false) ||
        (order.sales_odr_order_type == OrderType.dineIn.id &&
            order.tableName.toLowerCase().contains(q));
  }

  Future<void> filterPaid({required bool history, required String query}) async {
    _history = history;
    _paidQuery = query.trim().toLowerCase();
    hasMorePaid.value = false;
    await _resetPaidPages();
  }

  Future<void> _resetPaidPages({int? keepCount}) async {
    final date = _history ? DateTime.now() : selectedSoldDate.value;
    _paidStart = _history ? DatabaseHelper.currentPaidHistoryStart : DateUtils.dateOnly(date);
    _paidEnd = DateTime(date.year, date.month, date.day + 1);
    _matchingRemote = _remotePaid.where((order) =>
        !order.createdAt.isBefore(_paidStart) && order.createdAt.isBefore(_paidEnd) &&
        _matchesPaid(order)).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    _remoteIndex = 0;
    _beforeTime = null;
    _beforeId = null;
    _moreLocal = true;
    _localBuffer.clear();
    _seenPaidIds.clear();
    _seenPaidInvoices.clear();
    _pageRevision++;
    _readingPage = false;
    await _readPaidPage(replace: true, limit: math.max(
        DatabaseHelper.paidPageSize, keepCount ?? 0));
  }

  Future<void> loadMorePaid() async {
    if (hasMorePaid.value) await _readPaidPage();
  }

  Future<void> _readPaidPage({
    bool replace = false,
    int limit = DatabaseHelper.paidPageSize,
  }) async {
    if (_readingPage || isClosed) return;
    _readingPage = true;
    final generation = _pageRevision;
    final session = AppState.sessionVersion;
    bool current() => !isClosed && generation == _pageRevision &&
        session == AppState.sessionVersion;
    final page = <OrderModel>[];
    try {
      while (page.length < limit && current()) {
        if (_localBuffer.isEmpty && _moreLocal) {
          final rows = await _dbHelper.paidPage(
            start: _paidStart, end: _paidEnd, search: _paidQuery,
            beforeTime: _beforeTime, beforeId: _beforeId,
          );
          if (!current()) return;
          _moreLocal = rows.length == DatabaseHelper.paidPageSize;
          if (rows.isNotEmpty) {
            _beforeTime = rows.last['paid_time'] as String;
            _beforeId = rows.last['local_id'] as int;
            _localBuffer.addAll(rows.map(_mapJsonToOrderModel).where(_matchesPaid));
          }
          if (_localBuffer.isEmpty && _moreLocal) continue;
        }
        final remote = _remoteIndex < _matchingRemote.length
            ? _matchingRemote[_remoteIndex] : null;
        if (remote == null && _localBuffer.isEmpty) break;
        final order = remote != null && (_localBuffer.isEmpty ||
                !remote.createdAt.isBefore(_localBuffer.first.createdAt))
            ? _matchingRemote[_remoteIndex++]
            : _localBuffer.removeAt(0);
        if (_seenPaidIds.contains(order.id) ||
            (_isRealInvNo(order.invNo) && _seenPaidInvoices.contains(order.invNo))) continue;
        _seenPaidIds.add(order.id);
        if (_isRealInvNo(order.invNo)) _seenPaidInvoices.add(order.invNo);
        page.add(order);
      }
      if (!current()) return;
      hasMorePaid.value = _moreLocal || _localBuffer.isNotEmpty ||
          _remoteIndex < _matchingRemote.length;
      if (replace) {
        soldOrders.assignAll(page);
      } else {
        soldOrders.addAll(page);
      }
    } catch (error, stack) {
      if (current()) hasMorePaid.value = false;
      log('Paid history page unavailable', error: error, stackTrace: stack);
    } finally {
      if (generation == _pageRevision) _readingPage = false;
    }
  }

  Future<void> _fetchSoldOrders({bool silent = false}) async {
    final revision = ++_soldOrdersRevision;
    if (!silent) isLoadingPaidOrders.value = true;
    final dateStr = DateFormat('yyyy-MM-dd').format(selectedSoldDate.value);
    final session = AppState.sessionVersion;

    Future<void> publish(
      List<OrderModel> remoteOrders, {
      bool keepPrevious = false,
    }) async {
      if (revision != _soldOrdersRevision || isClosed ||
          AppState.sessionVersion != session) return;
      if (!keepPrevious) _remotePaid = remoteOrders;
      await _resetPaidPages(keepCount: silent ? soldOrders.length : null);
    }

    try {
      if (soldOrders.isEmpty && (DeviceConfig.isOnline || DeviceConfig.isClient)) {
        await publish([]);
      }

      if (DeviceConfig.operationMode == OperationMode.local) {
        final hostIp = DeviceConfig.hostIp;
        if (DeviceConfig.role == DeviceRole.client &&
            hostIp != null &&
            hostIp.trim().isNotEmpty &&
            DeviceConfig.hasAuthToken) {
          try {
            final hubResult = await LocalHubClient.instance.fetchSoldOrders(
              hostIp: hostIp,
              port: DeviceConfig.hostPort,
              date: dateStr,
            );
            final rows = _readOrderList(hubResult, idField: 'uuid');
            await publish(rows.map(_mapJsonToOrderModel).toList());
          } catch (e) {
            log("OrdersController: Local Hub sold fetch failed: $e");
            await publish([], keepPrevious: true);
          }
        } else {
          await publish([]);
        }
        return;
      }

      try {
        final response = await _apiService.post(
          ApiEndpoints.listSoldOrders,
          data: {
            "usr_id": int.tryParse(AppState.userId) ?? 0,
            "date": dateStr,
          },
        );

        if (response.statusCode == 200) {
          final data = _readOrderList(response.data)
              .where(_isVisibleServerOrder)
              .toList();

          final List<OrderModel> apiSoldOrders = data.map((json) {
            final int type = (json['sales_odr_order_type'] as num? ?? 0)
                .toInt();
            return OrderModel(
              id: (json['sales_odr_id'] ?? '').toString(),
              invNo: (json['sales_odr_inv_no'] ?? '').toString(),
              branchInv:
              (json['sales_odr_branch_inv'] ??
                  json['sales_branch_inv'] ??
                  json['sales_odr_sales_branch_inv'] ??
                  '')
                  .toString(),
              tableId: (json['sales_odr_table_id'] ?? '').toString(),
              tableName: _resolveName(json, type, 'cash_customer'.tr),
              customerName:
              (json['sq_cust_name'] ??
                  json['customer_name'] ??
                  json['cust_name'] ??
                  '')
                  ?.toString(),
              tokenNo: OrderModel.tokenFrom(json),
              chairNumber: 0,
              sales_odr_pos_status: (json['sales_odr_pos_status'] as num? ?? 3)
                  .toInt(),
              items: [],
              status: OrderStatus.paid,
              createdAt:
              DateTime.tryParse(
                json['sales_odr_datetime'] ?? json['created_at'] ?? '',
              ) ??
                  DateTime.now(),
              orderTime: _parseOrderTime(json),
              subTotal:
              (json['tot_rate'] as num? ?? json['sub_total'] as num? ?? 0.0)
                  .toDouble(),
              totalAmount:
              (json['sales_odr_total'] ??
                  json['tot_amount'] ??
                  json['total_amount'] as num? ??
                  0.0)
                  .toDouble(),
              totalTax:
              (json['sales_odr_tax'] ??
                  json['tot_tax'] ??
                  json['total_tax'] as num? ??
                  0.0)
                  .toDouble(),
              totalCgst: (json['tot_cgst_tax'] as num? ?? 0.0).toDouble(),
              totalSgst: (json['tot_sgst_tax'] as num? ?? 0.0).toDouble(),
              discount: (json['tot_disc'] ?? json['discount'] as num? ?? 0.0)
                  .toDouble(),
              roundOff: (json['sales_odr_roundoff'] as num? ?? 0.0).toDouble(),
              qrLink: (json['qr_link'] ?? json['zatca_qr'] ?? '').toString(),
              areaId: null,
              areaName: null,
              priceGroupId: null,
              sales_odr_order_type: type,
              isUnsynced: false,
            );
          }).toList();

          if (revision != _soldOrdersRevision || isClosed) return;
          await _dbHelper.cacheSoldOrders(data, historyStart: DatabaseHelper.currentPaidHistoryStart);
          await publish(apiSoldOrders);
          if (revision == _soldOrdersRevision && !isClosed) {
            unawaited(_backgroundFetchSoldOrderDetails(soldOrders.toList()));
          }
        } else {
          await publish([], keepPrevious: true);
        }
      } catch (e) {
        log("OrderController: API fetch failed (Sold), using cache: $e");
        await publish([], keepPrevious: true);
      }
    } catch (e) {
      debugPrint("Error fetching sold orders: $e");
    } finally {
      if (!silent && revision == _soldOrdersRevision) {
        isLoadingPaidOrders.value = false;
      }
    }
  }

  Future<void> _backgroundFetchSoldOrderDetails(
      List<OrderModel> apiSoldOrders,) async {
    for (var order in apiSoldOrders) {
      final db = await _dbHelper.database;
      final rows = await db.query(
        'orders',
        columns: ['payload'],
        where: 'uuid = ?',
        whereArgs: [order.id],
      );

      if (rows.isNotEmpty &&
          (rows.first['payload'] == null ||
              (rows.first['payload'] as String).isEmpty)) {
        await fetchOrderDetails(order);
      }
    }
  }


  String _fullImageUrl(dynamic raw, String base) {
    final img = raw?.toString() ?? '';
    if (img.isEmpty || img == 'null') return '';
    if (img.startsWith('http') || base.isEmpty) return img;
    return base + img;
  }

  OrderModel _mapJsonToOrderModel(Map<String, dynamic> json) {
    List<OrderItem> localItems = [];
    String tableName = json['customer_name'] ?? 'offline_order'.tr;
    String? customerName;
    String? tokenNo = OrderModel.tokenFrom(json);
    int chairNumber = 0;
    int? areaId;
    String? areaName;
    int? priceGroupId;
    int orderType = (json['order_type_id'] as num? ?? 0).toInt();
    String invNo = json['inv_no']?.toString() ?? "LOCAL";
    String branchInv = json['branch_inv']?.toString() ?? "";
    String? createdByDeviceId = json['created_by_device_id']?.toString();
    String orderId =
        json['server_id']?.toString() ?? json['uuid']?.toString() ?? "";
    String tableId = json['table_id']?.toString() ?? "";
    double discount = (json['discount_amount'] as num? ?? 0.0).toDouble();
    double roundOff = (json['roundoff_amount'] as num? ?? 0.0).toDouble();
    double subTotal =
    (json['sub_total'] as num? ?? json['tot_rate'] as num? ?? 0.0)
        .toDouble();
    double totalAmount =
    (json['total_amount'] as num? ??
        json['tot_amount'] as num? ??
        json['sales_odr_total'] as num? ??
        0.0)
        .toDouble();
    double totalTax =
    (json['total_tax'] as num? ??
        json['tot_tax'] as num? ??
        json['sales_odr_tax'] as num? ??
        0.0)
        .toDouble();
    double totalCgst = (json['tot_cgst_tax'] as num? ?? 0.0).toDouble();
    double totalSgst = (json['tot_sgst_tax'] as num? ?? 0.0).toDouble();
    String? qrLink;
    String? captainName;
    int? captainId;
    int? offlineSeq = json['offline_seq'] != null
        ? (json['offline_seq'] as num).toInt()
        : null;
    int? payloadPosStatus;
    Map<String, dynamic>? payloadMap;
    try {
      final payloadStr = json['payload'] as String?;
      if (payloadStr != null && payloadStr.isNotEmpty) {
        final dynamic decoded = jsonDecode(payloadStr);
        if (decoded is Map<String, dynamic>) {
          payloadMap = decoded;
          tokenNo = OrderModel.tokenFrom(decoded) ?? tokenNo;
          final Map<String, dynamic> payload = decoded;
          final String imageBaseUrl = payload['image_url']?.toString() ?? '';
          payloadPosStatus =
              (payload['sales_odr_pos_status'] as num? ??
                      payload['res_status'] as num?)
                  ?.toInt();
          final resolvedBranchInv = _firstNonEmptyValue([
            payload['sales_odr_sales_branch_inv'],
            payload['sales_odr_branch_inv'],
            payload['sales_branch_inv'],
          ]);
          chairNumber =
              (payload['no_seats'] ??
                  payload['sales_odr_no_seats'] as num? ??
                  0)
                  .toInt();
          orderType =
              (payload['pos_odr_type'] ??
                  payload['sales_odr_order_type'] as num? ??
                  orderType)
                  .toInt();
          discount = (payload['tot_disc'] ??
                  payload['sales_odr_discount'] ??
                  payload['discount'] ??
                  discount)
              .toDouble();
          roundOff = (payload['sales_odr_roundoff'] ?? roundOff).toDouble();
          subTotal = (payload['tot_rate'] ?? payload['sub_total'] ?? subTotal)
              .toDouble();
          totalAmount =
              (payload['tot_amount'] ??
                  payload['sales_odr_total'] ??
                  payload['total_amount'] ??
                  payload['sq_total'] ??
                  totalAmount)
                  .toDouble();
          totalTax =
              (payload['tot_tax'] ??
                  payload['sales_odr_tax'] ??
                  payload['total_tax'] ??
                  totalTax)
                  .toDouble();
          totalCgst = (payload['tot_cgst_tax'] ?? totalCgst).toDouble();
          totalSgst = (payload['tot_sgst_tax'] ?? totalSgst).toDouble();
          qrLink = (payload['qr_link'] ?? payload['zatca_qr'])?.toString();
          customerName =
              (payload['sq_cust_name'] ??
                  payload['customer_name'] ??
                  payload['sales_odr_cust_name'] ??
                  payload['cust_name'] ??
                  '')
                  ?.toString();
          captainName = _captainName(payload);
          captainId = _captainId(payload);
          tableName = _resolveName(payload, orderType, tableName);

          if (payload['sq_inv_no'] != null &&
              payload['sq_inv_no'].toString() != '0') {
            invNo = payload['sq_inv_no'].toString();
          }

          if (resolvedBranchInv.isNotEmpty) {
            branchInv = resolvedBranchInv;
          }
          if (branchInv.isEmpty) {
            branchInv = _firstNonEmptyValue([
              payload['branch_inv'],
              payload['branch_ref_no'],
            ]);
          }

          final dynamic rawResTable = payload['res_table'];
          if (rawResTable is Map<String, dynamic>) {
            final Map<String, dynamic> resTable = rawResTable;
            tableId = (resTable['rt_id'] ?? tableId).toString();
            areaId = (resTable['rt_area_id'] as num?)?.toInt();
            priceGroupId = (resTable['prcgrp_id'] as num?)?.toInt();
          } else if (payload['sales_odr_table_id'] != null) {
            tableId = payload['sales_odr_table_id'].toString();
          }

          if (Get.isRegistered<TablesController>()) {
            final tablesCtrl = Get.find<TablesController>();
            AreaModel? area;
            if (areaId != null && areaId > 0) {
              area = tablesCtrl.areas.firstWhereOrNull((a) => a.id == areaId);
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
              areaName = area.name;
              areaId ??= area.id;
              priceGroupId ??= area.priceGroupID;
            }
          }

          final List<dynamic> ordered =
              [...(payload['sale_items'] ?? payload['sales_order_sub'] ?? [])];

          int subIdOf(dynamic row) => int.tryParse(
                (row['sales_ord_sub_id'] ?? row['salesub_id']).toString(),
              ) ?? 0;
          final ids = ordered.map(subIdOf).toList();
          if (ids.every((id) => id > 0) && ids.toSet().length == ids.length) {
            ordered.sort((a, b) => subIdOf(a).compareTo(subIdOf(b)));
          }

          final ownerOf = _resolveAddonOwners(ordered);
          final liveRows = ordered.where((row) => !_isSupersededRow(row));
          // Some sold/reprint payloads flag every parent as superseded.
          final saleItems =
              liveRows.any((row) => !_isAddonRow(row)) ? liveRows : ordered;
          final mainItems = saleItems.where((row) => !_isAddonRow(row));
          final addonItems = saleItems.where(_isAddonRow);

          for (final si in mainItems) {
            final prdId =
                (si['salesub_prd_id'] ?? si['sales_ord_sub_prod_id'])
                    ?.toString() ??
                    '';
            final dynamic rawUnitId =
                si['salesub_unit_id'] ?? si['sales_ord_sub_unit_id'];
            final int unitId = rawUnitId is num
                ? rawUnitId.toInt()
                : int.tryParse(rawUnitId?.toString() ?? '') ?? 0;
            final dynamic rawSubId = si['sales_ord_sub_id'] ?? si['salesub_id'];
            final int subId = rawSubId is num
                ? rawSubId.toInt()
                : int.tryParse(rawSubId?.toString() ?? '') ?? 0;
            int? tokenPrinterId = si['cat_token_printer'] is num
                ? (si['cat_token_printer'] as num).toInt()
                : int.tryParse(si['cat_token_printer']?.toString() ?? '');
            final bool isDeleted = (si['is_deleted'] ?? 0) == 1;

            if (isDeleted) {
              if (tokenPrinterId == null || tokenPrinterId == 0) {
                if (Get.isRegistered<CartController>()) {
                  final cartCtrl = Get.find<CartController>();
                  final cartItem = cartCtrl.cartItems.firstWhereOrNull(
                    (ci) => ci.product.id.toString() == prdId.toString(),
                  );
                  if (cartItem != null) {
                    tokenPrinterId = cartItem.product.tokenPrinterId;
                  }
                }
                if ((tokenPrinterId == null || tokenPrinterId == 0) &&
                    Get.isRegistered<DashboardController>()) {
                  final dashCtrl = Get.find<DashboardController>();
                  final match = dashCtrl.filteredFoodItems.firstWhereOrNull(
                    (p) => p.id.toString() == prdId.toString(),
                  );
                  if (match != null) {
                    tokenPrinterId = (match.tokenPrinterId ?? 0) > 0
                        ? match.tokenPrinterId
                        : int.tryParse(match.categoryId.toString()) ?? 0;
                  }
                }
              }
            }
            final double baseRate =
            (si['salesub_rate'] ??
                si['sales_ord_sub_rate'] ??
                si['rate'] as num? ??
                0.0)
                .toDouble();
            final double taxAmt =
            (si['salesub_tax'] ??
                si['sales_ord_sub_tax'] ??
                si['sales_ord_sub_tax_rate'] as num? ??
                0.0)
                .toDouble();
            final double cgstRate =
            (si['sales_ord_sub_cgst_rate'] as num? ?? 0.0).toDouble();
            final double sgstRate =
            (si['sales_ord_sub_sgst_rate'] as num? ?? 0.0).toDouble();

            final bool isServerRows = payload['sale_items'] == null;
            final double unitBase =
            ((si['base_qty'] ?? si['unit_base_qty'] ?? 1.0) as num)
                .toDouble();
            final bool derived = unitBase > 1.0;

            final double rawQty =
            ((si['salesub_qty'] ?? si['sales_ord_sub_qty'] ?? 1) as num)
                .toDouble();
            final double rawRate =
            ((si['salesub_rate'] ??
                si['sales_ord_sub_rate'] ??
                si['rate'] ??
                0.0)
            as num)
                .toDouble();

            // Order details return salesub_qty and rate in the selected unit.
            // Save previews return sales_ord_sub_qty and rate in base units.
            final bool hasSelectedUnitQty = si['salesub_qty'] is num;
            final bool convertBaseQty =
                isServerRows && derived && !hasSelectedUnitQty;
            final double quantity = convertBaseQty
                ? (rawQty / unitBase).roundToDouble().clamp(1.0, 1e9)
                : rawQty;
            final double? selectedUnitRate = isServerRows && hasSelectedUnitQty
                ? (si['rate'] as num?)?.toDouble()
                : null;
            final double price =
                selectedUnitRate ??
                ((isServerRows && derived) ? rawRate * unitBase : rawRate);

            final double productBaseRate = derived ? price / unitBase : price;
            final addons = addonItems
                .where((a) => identical(ownerOf[a], si))
                .map((a) {
              final addonBaseRate =
              (a['salesub_rate'] ??
                  a['sales_ord_sub_rate'] ??
                  a['rate'] as num? ??
                  0.0)
                  .toDouble();

              final dynamic rawAddonSubId =
                  a['sales_ord_sub_id'] ?? a['salesub_id'];
              final int addonSubId = rawAddonSubId is num
                  ? rawAddonSubId.toInt()
                  : int.tryParse(rawAddonSubId?.toString() ?? '') ?? 0;

              final dynamic rawAddonPrdId =
                  a['salesub_prd_id'] ?? a['sales_ord_sub_prod_id'] ?? a['salesub_prd'];
              final int addonPrdId = rawAddonPrdId is num
                  ? rawAddonPrdId.toInt()
                  : int.tryParse(rawAddonPrdId?.toString() ?? '') ?? 0;

              final dynamic rawTaxCatId =
                  a['prd_tax_cat_id'] ?? a['sales_ord_sub_taxcat_id'];
              final int taxCatId = rawTaxCatId is num
                  ? rawTaxCatId.toInt()
                  : int.tryParse(rawTaxCatId?.toString() ?? '') ?? 0;

              final int addonQty = (a['salesub_qty'] ?? a['sales_ord_sub_qty'] as num? ?? 1).toInt();

              return AddonModel(
                id: addonPrdId,
                subId: addonSubId == 0 ? null : addonSubId,
                prdId: addonPrdId,
                prdaddon_flags: (a['is_addon'] is num)
                    ? (a['is_addon'] as num).toInt()
                    : int.tryParse(a['is_addon']?.toString() ?? '') ?? 1,
                name: a['prd_name']?.toString() ?? '',
                price: addonBaseRate,
                unitDisplay:
                (a['salesub_unit_display'] ??
                    a['prd_unit_name'] ??
                    a['unit_display'] ??
                    '')
                    .toString(),
                unitId: () {
                  final v = a['salesub_unit_id'] ?? a['sales_ord_sub_unit_id'];
                  return v is num ? v.toInt() : int.tryParse(v?.toString() ?? '') ?? 0;
                }(),
                initialQty: addonQty,
                freeQty: addonBaseRate == 0 ? addonQty : 0,
                taxPer:
                (a['salesub_tax_per'] ??
                    a['sales_ord_sub_tax_per'] as num? ??
                    0.0)
                    .toDouble(),
                taxCatId: taxCatId,
              );
            })
                .toList();
            localItems.add(
              OrderItem(
                subId: subId == 0 ? null : subId,
                tokenPrinterId: tokenPrinterId,
                isRemoved: isDeleted,
                notes:
                si['item_desc']?.toString() ??
                    si['sales_ord_sub_notes'] ??
                    '',
                product: FoodItemModel(
                  id: prdId,
                  name: si['prd_name']?.toString() ?? 'unknown'.tr,
                  categoryId: (si['prd_cat_id'] ?? '').toString(),
                  price: productBaseRate,
                  prd_tax:
                  (si['salesub_tax_per'] ??
                      si['sales_ord_sub_tax_per'] as num? ??
                      0.0)
                      .toDouble(),
                  image: _fullImageUrl(si['prd_img_url'], imageBaseUrl),
                  unitDisplay:
                  (si['salesub_unit_display'] ??
                      si['prd_unit_name'] ??
                      si['unit_display'] ??
                      '')
                      .toString(),
                  taxPer:
                  (si['salesub_tax_per'] ??
                      si['sales_ord_sub_tax_per'] as num? ??
                      0.0)
                      .toDouble(),
                  taxCatId:
                  (si['prd_tax_cat_id'] ??
                      si['sales_ord_sub_taxcat_id'] as num? ??
                      0)
                      .toInt(),
                  tokenPrinterId:
                  (tokenPrinterId == null || tokenPrinterId == 0)
                      ? null
                      : tokenPrinterId,
                ),
                unit: ProductUnit(
                  unitId: unitId,
                  unitName:
                  (si['salesub_unit_display'] ??
                      si['prd_unit_name'] ??
                      si['unit_display'] ??
                      '')
                      .toString(),
                  unitDisplay:
                  (si['salesub_unit_display'] ??
                      si['prd_unit_name'] ??
                      si['unit_display'] ??
                      '')
                      .toString(),
                  rate: price,
                  unitBaseQty: unitBase,
                  existAddOns: [],
                ),
                selectedAddons: addons,
                quantity: quantity.toInt(),
                priceAtOrder: price,
                cgstRate: cgstRate,
                sgstRate: sgstRate,
              ),
            );
          }
        }
      }
    } catch (e) {
      debugPrint("Error mapping json to order model: $e");
    }

    String statusStr = json['status'] ?? 'pending';
    OrderStatus status = OrderStatus.pending;
    if (statusStr == 'draft') status = OrderStatus.draft;
    if (statusStr == 'paid') status = OrderStatus.paid;
    if (statusStr == 'cancelled') status = OrderStatus.cancelled;
    if (statusStr == 'billed') status = OrderStatus.billed;

    final int? posStatusFromDb =
        (json['sales_odr_pos_status'] as num? ?? payloadPosStatus)?.toInt();
    if (posStatusFromDb == 0) status = OrderStatus.draft;
    if (posStatusFromDb == 2) status = OrderStatus.billed;
    if (posStatusFromDb == 3) status = OrderStatus.paid;
    if (posStatusFromDb == 4) status = OrderStatus.cancelled;

    return OrderModel(
      id: orderId,
      invNo: invNo,
      branchInv: branchInv,
      createdByDeviceId: createdByDeviceId,
      tableId: tableId,
      tableName: tableName,
      customerName: customerName,
      customerTaxId: _customerTaxId(payloadMap) ?? _customerTaxId(json),
      tokenNo: tokenNo,
      chairNumber: chairNumber,
      sales_odr_pos_status: (status == OrderStatus.billed)
          ? 2
          : ((status == OrderStatus.draft)
          ? 0
          : (status == OrderStatus.paid ? 3 : 1)),
      items: localItems,
      status: status,
      createdAt: (status == OrderStatus.paid
              ? DateTime.tryParse(json['paid_at']?.toString() ?? '')?.toLocal()
              : null) ??
          DateTime.tryParse(json['created_at'] ?? '')?.toLocal() ?? DateTime.now(),
      orderTime: _parseOrderTime({...json, ...(payloadMap ?? {})}),
      subTotal: subTotal,
      totalAmount: totalAmount,
      totalTax: totalTax,
      totalCgst: totalCgst,
      totalSgst: totalSgst,
      discount: discount,
      captainName: captainName,
      captainId: captainId,
      roundOff: roundOff,
      isUnsynced: (json['is_synced'] == 0),
      qrLink: qrLink ?? json['qr_link'] ?? json['zatca_qr'],
      areaId: areaId,
      areaName: areaName,
      priceGroupId: priceGroupId,
      sales_odr_order_type: orderType,
      offlineSeq: offlineSeq,
      serverSyncTime: _serverSyncTime(payloadMap) ?? _serverSyncTime(json),
      hubRevision: (json['updated_at'] ?? json['created_at'])?.toString(),
    );
  }

  void markOrderAsPaidLocally(String orderId) {
    _activeOrdersRevision++;
    final today = DateTime.now();
    if (!DateUtils.isSameDay(selectedSoldDate.value, today)) {
      selectedSoldDate.value = today;
      _remotePaid = [];
      soldOrders.clear();
    }
    final idx = orders.indexWhere((o) => o.id == orderId || o.invNo == orderId);
    if (idx != -1) {
      orders.removeAt(idx);
      orders.refresh();
    }
  }

  Future<void> _printBill(OrderModel order, VoidCallback onRetry) async {
    try {
      if (await _dbHelper.isRecoveredOrderHeld(order.id)) {
        showSafeSnackbar('Recovered sale needs review', 'Review this sale in Settings first.');
        return;
      }
      final printerController = Get.find<PrinterController>();
      final printSuccess = await printerController.printReceipt(
        order,
        0,
        0,
        isBill: true,
      );

      if (!printSuccess) {
        // Printer failed! Preserve the pending state and notify user.
        await _showPrintFailureDialog(
          title: "Bill Print Failed",
          message:
              "Printer is unavailable, disconnected, or out of paper. The order remains in pending state until printing succeeds.",
          onRetry: onRetry,
        );
        return;
      }

      if (!order.isUnsynced) {
        final cartController = Get.find<CartController>();
        if (cartController.isEditing &&
            cartController.editingOrderId.value == order.id) {
          final result = await cartController.updateOrder(isBill: true);
          if (result == null) return;
        } else {
          try {
            final body = {
              "usr_id": int.tryParse(AppState.userId) ?? 0,
              "cust_type": "1",
              "sale_items": [],
              "sq_inv_no": int.tryParse(order.invNo) ?? 0,
              "res_status": 2,
              "is_pos_edit": true,
              "sq_total": order.totalAmount,
              "sq_tax": order.totalTax,
              "sq_disc": order.discount,
              "sales_roundoff": order.roundOff,
              "no_seats": order.chairNumber,
              "pos_odr_type": order.sales_odr_order_type,
              "sale_pay_type": 0,
              "is_pos": true,
              "sales_is_rest_pos": 1,
              "table_name": order.tableName,
              "server_sync_time":
              "${DateFormat('yyMMddHHmmssSSS').format(DateTime.now())}000",
              "res_table": {
                "rt_id": int.tryParse(order.tableId),
                "rt_name": order.tableName,
                "rt_seat_count": order.chairNumber,
                "rt_status": 1,
                "processing_table": [
                  {
                    "sq_id": int.tryParse(order.id),
                    "sq_inv_no": int.tryParse(order.invNo),
                  },
                ],
              },
            };
            final response = await _apiService.post(
              ApiEndpoints.updateSalesOrder,
              data: body,
            );
            if (response.statusCode != 200) {
              throw StateError(
                'Order update returned HTTP ${response.statusCode}',
              );
            }
          } catch (e) {
            debugPrint("printBill: status update failed: $e");
            showSafeSnackbar(
              "Bill status update failed",
              "The bill was sent to the printer, but the server did not confirm "
                  "the order update.",
            );
            return;
          }
        }
      }
      final idx = orders.indexWhere((o) => o.id == order.id);
      if (idx != -1) {
        orders[idx] = orders[idx].copyWith(
          sales_odr_pos_status: 2,
          status: OrderStatus.billed,
        );
        orders.refresh();
        await _dbHelper.updateOrderStatusByUuid(order.id, 'billed');
      }
    } catch (e) {
      debugPrint("Error in printBill: $e");
    }
  }

  String? _captainName(Map data) {
    final agent = data['agent'];
    final name = _firstNonEmptyValue([
      if (agent is Map) agent['ledger_name'],
      data['agent_name'],
      data['sale_agent_name'],
      data['captain_name'],
    ]);
    if (name.isNotEmpty) return name;

    final id = _captainId(data);
    if (id != null && Get.isRegistered<CartController>()) {
      final captain = Get.find<CartController>().captainsList.firstWhereOrNull(
        (entry) => entry['ledger_id'] == id,
      );
      final savedName = _firstNonEmptyValue([
        captain?['ledg_name_only'],
        captain?['ledger_name'],
      ]);
      if (savedName.isNotEmpty) return savedName;
    }

    final userName = _firstNonEmptyValue([data['usr_name']]);
    return userName.isEmpty ? null : userName;
  }

  int? _captainId(Map data) {
    final agent = data['agent'];
    for (final value in [
      if (agent is Map) agent['ledger_id'],
      data['sales_odr_agent_ledger_id'],
      data['sale_agent'],
      data['sales_odr_sale_agent'],
    ]) {
      final id = int.tryParse(value?.toString() ?? '');
      if (id != null && id > 0) return id;
    }
    return null;
  }

  String _resolveName(Map<String, dynamic> data, int type, String fallback) {
    final table = data['sales_odr_table_name']?.toString();
    final ledger = data['ledger_name']?.toString();
    final customer =
        data['sq_cust_name']?.toString() ??
            data['customer_name']?.toString() ??
            data['cust_name']?.toString();
    final tableNameField = data['table_name']?.toString();

    final List<String> dummyNames = [
      'pickup_tab'.tr,
      'delivery'.tr,
      "Pickup Table",
      "Delivery Table",
      "Pickup",
      "Delivery",
    ];

    if (type == 0) {
      if (table != null && table.isNotEmpty) return table;
      if (tableNameField != null && tableNameField.isNotEmpty) {
        return tableNameField;
      }
      if (ledger != null && ledger.isNotEmpty) return ledger;
      if (customer != null && customer.isNotEmpty) return customer;
    } else {
      for (final name in [table, tableNameField]) {
        if (name != null && name.isNotEmpty && !dummyNames.contains(name)) {
          return name;
        }
      }
      if (ledger != null && ledger.isNotEmpty && !dummyNames.contains(ledger)) {
        return ledger;
      }
      if (customer != null &&
          customer.isNotEmpty &&
          !dummyNames.contains(customer)) {
        return customer;
      }

      if (fallback.isNotEmpty && !dummyNames.contains(fallback)) {
        return fallback;
      }

      if (table != null && table.isNotEmpty) return table;
      if (tableNameField != null && tableNameField.isNotEmpty) {
        return tableNameField;
      }
    }
    return (fallback.isNotEmpty) ? fallback : 'cash_customer'.tr;
  }

  bool _isRealInvNo(String invNo) =>
      invNo.isNotEmpty &&
          invNo != "LOCAL" &&
          invNo != "OFFLINE" &&
          invNo != "0";

  void updateExistingOrder(OrderModel updatedOrder) {
    _activeOrdersRevision++;
    _rememberItems(updatedOrder);
    final activeIndex = orders.indexWhere(
          (o) =>
      o.id == updatedOrder.id ||
          (_isRealInvNo(o.invNo) &&
              _isRealInvNo(updatedOrder.invNo) &&
              o.invNo == updatedOrder.invNo),
    );

    if (activeIndex != -1) {
      final existingOrder = orders[activeIndex];

      if (updatedOrder.status.value == OrderStatus.paid ||
          updatedOrder.status.value == OrderStatus.cancelled) {
        orders.removeAt(activeIndex);
        orders.refresh();

        if (updatedOrder.status.value == OrderStatus.paid) {
          updateExistingOrderInList(soldOrders, updatedOrder);
        }
        return;
      }

      orders[activeIndex] = existingOrder.copyWith(
        tableName: updatedOrder.tableName,
        customerName: updatedOrder.customerName,
        customerTaxId: updatedOrder.customerTaxId,
        captainName: updatedOrder.captainName,
        captainId: updatedOrder.captainId,
        tokenNo: updatedOrder.tokenNo,
        subTotal: updatedOrder.subTotal,
        totalAmount: updatedOrder.totalAmount,
        totalTax: updatedOrder.totalTax,
        totalCgst: updatedOrder.totalCgst,
        totalSgst: updatedOrder.totalSgst,
        discount: updatedOrder.discount,
        roundOff: updatedOrder.roundOff,
        sales_odr_order_type: updatedOrder.sales_odr_order_type,
        sales_odr_pos_status: updatedOrder.sales_odr_pos_status,
        isUnsynced: updatedOrder.isUnsynced,
        items: updatedOrder.items.isNotEmpty
            ? updatedOrder.items
            : existingOrder.items,
        status: updatedOrder.status.value,
        qrLink: updatedOrder.qrLink,
        offlineSeq: updatedOrder.offlineSeq,
        serverSyncTime: updatedOrder.serverSyncTime,
        hubRevision: updatedOrder.hubRevision,
        branchInv: updatedOrder.branchInv?.isNotEmpty == true
            ? updatedOrder.branchInv
            : existingOrder.branchInv,
      );

      orders.refresh();
      return;
    }

    updateExistingOrderInList(soldOrders, updatedOrder);

    if (activeIndex == -1 &&
        updatedOrder.status.value != OrderStatus.paid &&
        updatedOrder.status.value != OrderStatus.cancelled) {
      orders.insert(0, updatedOrder);
    }
  }

  void updateExistingOrderInList(RxList<OrderModel> list,
      OrderModel updatedOrder,) {
    _rememberItems(updatedOrder);
    final index = list.indexWhere(
          (o) =>
      o.id == updatedOrder.id ||
          (_isRealInvNo(o.invNo) &&
              _isRealInvNo(updatedOrder.invNo) &&
              o.invNo == updatedOrder.invNo),
    );

    if (index != -1) {
      final existingOrder = list[index];
      list[index] = existingOrder.copyWith(
        tableName: updatedOrder.tableName,
        customerName: updatedOrder.customerName,
        customerTaxId: updatedOrder.customerTaxId,
        captainName: updatedOrder.captainName,
        captainId: updatedOrder.captainId,
        tokenNo: updatedOrder.tokenNo,
        subTotal: updatedOrder.subTotal,
        totalAmount: updatedOrder.totalAmount,
        totalTax: updatedOrder.totalTax,
        totalCgst: updatedOrder.totalCgst,
        totalSgst: updatedOrder.totalSgst,
        discount: updatedOrder.discount,
        roundOff: updatedOrder.roundOff,
        sales_odr_order_type: updatedOrder.sales_odr_order_type,
        sales_odr_pos_status: updatedOrder.sales_odr_pos_status,
        isUnsynced: updatedOrder.isUnsynced,
        items: updatedOrder.items.isNotEmpty
            ? updatedOrder.items
            : existingOrder.items,
        status: updatedOrder.status.value,
        qrLink: updatedOrder.qrLink,
        offlineSeq: updatedOrder.offlineSeq,
        serverSyncTime: updatedOrder.serverSyncTime,
        hubRevision: updatedOrder.hubRevision,
        branchInv: updatedOrder.branchInv?.isNotEmpty == true
            ? updatedOrder.branchInv
            : existingOrder.branchInv,
      );
      list.refresh();
    } else if (updatedOrder.status.value == OrderStatus.paid) {
      list.insert(0, updatedOrder);
      list.refresh();
    }
  }

  Future<void> syncOrders() async {
    final syncService = Get.find<SyncService>();
    await syncService.syncPendingOrders();
    await fetchOrders();
  }

  Future<void> fetchOrderDetails(OrderModel order) {
    final activeSnapshot = DeviceConfig.isOnline
        ? orders.firstWhereOrNull((active) => _sameOrder(active, order))
        : null;
    final current = activeSnapshot ?? order;
    final key = _orderKey(current);
    return _detailRequests.putIfAbsent(
      key,
      () => _fetchOrderDetails(current, activeSnapshot: activeSnapshot)
          .whenComplete(() {
            _detailRequests.remove(key);
          }),
    );
  }

  Future<void> _fetchOrderDetails(
    OrderModel order, {
    CancelToken? cancelToken,
    bool downloadFromCloud = false,
    OrderModel? activeSnapshot,
  }) async {
    bool isCurrent() =>
        activeSnapshot == null || orders.contains(activeSnapshot);
    var fetchedCloudDetails = false;
    var stage = 'request';
    final loadingKeys = {order.id, if (_isRealInvNo(order.invNo)) order.invNo};
    detailsFailedIds.remove(order.id);
    loadingOrderDetailsIds.addAll(loadingKeys);

    try {
      final isHubClient =
          !downloadFromCloud && DeviceConfig.isLocal && DeviceConfig.isClient;
      if (order.isUnsynced && !isHubClient) {
        await _loadOrderDetailsFromLocal(order);
        return;
      }

      Map<String, dynamic>? hostRow;

      // 1. Try Local Hub Client if in local hub mode (client)
      if (isHubClient) {
        final hostIp = DeviceConfig.hostIp;
        if (hostIp != null && hostIp.isNotEmpty && DeviceConfig.hasAuthToken) {
          try {
            final hubResult = await LocalHubClient.instance.fetchOrderDetails(
              hostIp: hostIp,
              port: DeviceConfig.hostPort,
              orderId: order.id,
            );
            final data = hubResult['data'];
            if (hubResult['success'] == true && data is Map) {
              hostRow = Map<String, dynamic>.from(data);
              final hostOrder = _mapJsonToOrderModel(hostRow);
              if (hostOrder.items.isNotEmpty) {
                updateExistingOrder(hostOrder);
                return;
              }
            }
          } catch (e) {
            debugPrint("fetchOrderDetails: Local Hub fetch failed (client): $e");
          }
        }
      }

      if (DeviceConfig.isLocal &&
          !isHubClient &&
          !downloadFromCloud &&
          await _loadOrderDetailsFromLocal(order)) {
        return;
      }

      // Try the cloud when the requested details were not available locally.
      if (!order.isUnsynced &&
          _isRealInvNo(order.invNo) &&
          (!isHubClient || hostRow != null)) {
        try {
          final bool isPaid = order.status.value == OrderStatus.paid;
          final String endpoint = isPaid
              ? ApiEndpoints.getSoldOrderDetails
              : ApiEndpoints.getOrderDetails;

          final Map<String, dynamic> requestData = {
            "usr_id": int.tryParse(AppState.userId) ?? 0,
            "sales_odr_inv_no": int.tryParse(order.invNo) ?? 0,
            "cmp_tax": AppState.cmpTaxType,
          };

          if (isPaid) {
            requestData["is_reprint"] = 1;
          }

          final response = await _apiService.post(
            endpoint,
            data: requestData,
            cancelToken: cancelToken,
          );
          if (cancelToken?.isCancelled == true || !isCurrent()) return;

          stage = 'decode';
          if (kDebugMode && downloadFromCloud) {
            final body = response.data;
            final data = body is Map ? body['data'] : null;
            final preview = data is Map && data['preview'] is Map ? data['preview'] : data;
            String count(dynamic value) => value is List ? '${value.length}' : '${value.runtimeType}';
            _traceDownload(order, 'HTTP=${response.statusCode} data=${data.runtimeType} '
                'preview=${preview.runtimeType} '
                'sale_items=${count(preview is Map ? preview['sale_items'] : null)} '
                'sales_order_sub=${count(preview is Map ? preview['sales_order_sub'] : null)}');
          }
          if (response.statusCode == 200) {
            final data = response.data['data'];
            if (data != null) {
              final preview = data is Map && data['preview'] is Map
                  ? data['preview']
                  : data;
              if (preview is Map) {
                final expectedVersion = int.tryParse(order.serverSyncTime ?? '');
                final receivedVersion = int.tryParse(
                  _serverSyncTime(preview) ?? '',
                );
                if (activeSnapshot != null &&
                    expectedVersion != null &&
                    receivedVersion != null &&
                    receivedVersion < expectedVersion) {
                  return;
                }
                final detail = {
                  ...preview,
                  if (_serverSyncTime(preview) == null &&
                      order.serverSyncTime != null)
                    'server_sync_time': order.serverSyncTime,
                  if (preview['no_seats'] == null &&
                      preview['sales_odr_no_seats'] == null &&
                      order.chairNumber > 0)
                    'no_seats': order.chairNumber,
                  if (_captainName(preview) == null) 'agent_name': order.captainName,
                  if (_captainId(preview) == null) 'sale_agent': order.captainId,
                  if (OrderModel.tokenFrom(preview) == null &&
                      order.tokenNo != null)
                    'sales_odr_token_no': order.tokenNo,
                };
                if (hostRow != null) {
                  final detailedOrder = _mapJsonToOrderModel({
                    ...hostRow,
                    'payload': jsonEncode(detail),
                  });
                  if (detailedOrder.items.isNotEmpty) {
                    updateExistingOrder(detailedOrder);
                    return;
                  }
                }
                final double authoritativeTotal =
                    (preview['tot_amount'] ??
                            preview['sales_odr_total'] ??
                            preview['total_amount'] as num? ??
                            0.0)
                        .toDouble();
                final double authoritativeTax =
                    (preview['tot_tax'] ??
                            preview['sales_odr_tax'] ??
                            preview['total_tax'] as num? ??
                            0.0)
                        .toDouble();

                stage = 'cache';
                final updated = await _dbHelper.updateOrderStatusByUuid(
                  order.id,
                  order.status.value.name,
                  payload: jsonEncode(detail),
                  isSynced: 1,
                  refreshingCache: true,
                  invNo: order.invNo,
                  branchInv: _firstNonEmptyValue([
                    preview['sales_odr_sales_branch_inv'],
                    preview['sales_odr_branch_inv'],
                    preview['sales_branch_inv'],
                  ]),
                  serverId: order.id,
                  total: authoritativeTotal,
                  tax: authoritativeTax,
                );

                if (!isCurrent()) return;
                if (kDebugMode && downloadFromCloud) {
                  _traceDownload(order, 'updatedRows=$updated fallback=${updated == 0 && !isPaid}');
                }
                if (updated == 0 && !isPaid) {
                  await _dbHelper.cacheServerOrders([detail]);
                }
                fetchedCloudDetails = true;
              }
            }
          }
        } catch (e) {
          if (cancelToken?.isCancelled == true) return;
          if (downloadFromCloud) {
            if (kDebugMode) {
              final http = e is DioException ? ' type=${e.type.name} HTTP=${e.response?.statusCode}' : '';
              _traceDownload(order, 'failed stage=$stage error=${e.runtimeType}$http');
            }
          } else {
            debugPrint("fetchOrderDetails: Online API fetch fallback failed: $e");
          }
        }
      }

      await _loadOrderDetailsFromLocal(
        order,
        canApply: isCurrent,
        requireMatchingDetails: activeSnapshot != null && !fetchedCloudDetails,
      );
    } catch (e) {
      debugPrint("Error in fetchOrderDetails: $e");
      await _loadOrderDetailsFromLocal(
        order,
        canApply: isCurrent,
        requireMatchingDetails: activeSnapshot != null,
      );
    } finally {
      if (isCurrent() && cancelToken?.isCancelled != true &&
          resolveOrder(order).items.isEmpty) {
        detailsFailedIds.add(order.id);
      }
      loadingOrderDetailsIds.removeAll(loadingKeys);
    }
  }
  //   } catch (e) {
  //     debugPrint("Error fetching order details: $e");
  //     await _loadOrderDetailsFromLocal(order);
  //   } finally {
  //     loadingOrderDetailsIds.remove(order.id);
  //     if (order.invNo.isNotEmpty) loadingOrderDetailsIds.remove(order.invNo);
  //   }
  // }

  Future<bool> _loadOrderDetailsFromLocal(
    OrderModel order, {
    bool Function()? canApply,
    bool requireMatchingDetails = false,
  }) async {
    try {
      final db = await _dbHelper.database;
      final rows = await db.query(
        'orders',
        where: 'uuid = ? OR server_id = ?',
        whereArgs: [order.id, order.id],
        limit: 1,
      );
      if (rows.isEmpty) return false;

      final Map<String, dynamic> row = rows.first;
      final payloadStr = row['payload'] as String?;
      if (payloadStr == null || payloadStr.isEmpty) return false;

      final mappedOrder = _mapJsonToOrderModel(row);
      if (canApply?.call() == false ||
          (requireMatchingDetails && !_matchesDetails(order, mappedOrder))) {
        return false;
      }

      if (mappedOrder.items.isNotEmpty) {
        _rememberItems(mappedOrder);
        final activeIndex = orders.indexWhere((o) => _sameOrder(o, order));
        if (activeIndex != -1) {
          orders[activeIndex] = mappedOrder;
          orders.refresh();
        } else {
          final soldIndex = soldOrders.indexWhere((o) => _sameOrder(o, order));
          if (soldIndex != -1) {
            soldOrders[soldIndex] = mappedOrder;
            soldOrders.refresh();
          }
        }
        return true;
      }
    } catch (e) {
      debugPrint("_loadOrderDetailsFromLocal error: $e");
    }
    return false;
  }

  OrderModel parseOrderResponse(
      Map<String, dynamic> responseJson, {
        String fallbackTableName = "",
        int fallbackChairCount = 0,
      }) {
    final bool isOffline = responseJson['offline'] == true;
    final preview = (responseJson['preview'] is Map)
        ? responseJson['preview']
        : responseJson;
    final seenSubIds = <String>{};
    final List<dynamic> subItemsJson = (() {
      final list = (preview['sales_order_sub'] as List? ?? []).where((s) {
        final id = (s['sales_ord_sub_id'] ?? '').toString();
        if (id.isEmpty || id == '0' || id == 'null') return true;
        return seenSubIds.add(id);
      }).toList();
      if (!isOffline) {
        int sid(dynamic r) => (r['sales_ord_sub_id'] as num?)?.toInt() ?? 0;
        if (list.every((r) => sid(r) > 0)) {
          list.sort((a, b) => sid(a).compareTo(sid(b)));
        }
      }
      return list;
    })();

    final String imageBaseUrl =
        responseJson['image_url']?.toString() ??
            preview['image_url']?.toString() ??
            "";

    final cartController = Get.find<CartController>();
    List<OrderItem> items = [];

    final mainItemsJson = subItemsJson.where((i) => !_isAddonRow(i)).toList();
    final addonItemsJson = subItemsJson.where((i) => _isAddonRow(i)).toList();
    int _toInt(dynamic v) =>
        v is num ? v.toInt() : int.tryParse(v?.toString() ?? '') ?? 0;

    String _mainPrdId(dynamic m) =>
        (m['sales_ord_sub_prod_id'] ?? m['salesub_prd_id'] ?? m['salesub_prd'] ?? 0)
            .toString();
    int _mainUnitId(dynamic m) =>
        _toInt(m['sales_ord_sub_unit_id'] ?? m['salesub_unit_id']);
    int _flagOf(dynamic r) => _toInt(r['sales_ord_sub_flags'] ?? 1);

    final ownerOf = _resolveAddonOwners(subItemsJson);

    for (var sub in mainItemsJson) {
      final String prdId = _mainPrdId(sub);
      final int unitId = _mainUnitId(sub);

      String unitDisplay =
          sub['salesub_unit_display']?.toString() ??
              sub['unit_display']?.toString() ??
              '';
      double rawQty =
      (sub['sales_ord_sub_qty'] as num? ?? sub['salesub_qty'] as num? ?? 1)
          .toDouble();
      double rawRate =
      (sub['sales_ord_sub_rate'] as num? ??
          sub['salesub_rate'] as num? ??
          sub['rate'] as num? ??
          0.0)
          .toDouble();
      double baseQty = (sub['unit_base_qty'] as num? ?? 1.0).toDouble();
      double cgstRate =
      (sub['sales_ord_sub_cgst_rate'] as num? ?? 0.0).toDouble();
      double sgstRate =
      (sub['sales_ord_sub_sgst_rate'] as num? ?? 0.0).toDouble();

      int displayQty;
      double displayRate = rawRate;

      if (!isOffline && baseQty > 1.0) {
        displayQty = (rawQty / baseQty).round();
        if (displayQty < 1 && rawQty > 0) displayQty = 1;
        displayRate = rawRate * baseQty;
      } else {
        displayQty = rawQty.toInt();
      }

      final cartItem = cartController.cartItems.firstWhereOrNull(
            (item) =>
        item.product.id == prdId &&
            item.unit.unitId == unitId &&
            !item.isDeleted.value,
      );

      final int flag = _flagOf(sub);
      final bool isRemoved = flag == 0;
      int? tokenPrinterId = (sub['cat_token_printer'] as num?)?.toInt();
      if (tokenPrinterId == null || tokenPrinterId == 0) {
        final ci = cartController.cartItems.firstWhereOrNull(
              (ci) => ci.product.id == prdId,
        );
        tokenPrinterId = ci?.product.tokenPrinterId;
      }
      final String prdImgUrl = sub['prd_img_url']?.toString() ?? "";
      String fullImgPath = prdImgUrl;
      if (prdImgUrl.isNotEmpty &&
          imageBaseUrl.isNotEmpty &&
          !prdImgUrl.startsWith('http')) {
        fullImgPath = imageBaseUrl + prdImgUrl;
      }

      // Only the addon rows that belong to THIS parent row
      final List<dynamic> matchingAddonsForSub = addonItemsJson
          .where((a) => identical(ownerOf[a], sub))
          .toList();

      final List<AddonModel> rawSelectedAddons = matchingAddonsForSub.map((
          addonJson,
          ) {
        final int addonSubId = _toInt(
          addonJson['sales_ord_sub_id'] ?? addonJson['salesub_id'],
        );
        final int addonPrdId = _toInt(
          addonJson['sales_ord_sub_prod_id'] ??
              addonJson['salesub_prd_id'] ??
              addonJson['salesub_prd'],
        );
        final int addonUnitId = _toInt(
          addonJson['sales_ord_sub_unit_id'] ?? addonJson['salesub_unit_id'],
        );
        final int addonQty = _toInt(
          addonJson['sales_ord_sub_qty'] ?? addonJson['salesub_qty'] ?? 1,
        );
        final double addonRate =
        (addonJson['sales_ord_sub_rate'] ??
            addonJson['salesub_rate'] ??
            addonJson['rate'] ??
            0.0 as num)
            .toDouble();

        return AddonModel(
          id: (addonSubId > 0) ? addonSubId : addonPrdId,
          subId: addonSubId == 0 ? null : addonSubId,
          prdId: addonPrdId,
          prdaddon_flags: 1,
          name: addonJson['prd_name']?.toString() ?? '',
          price: addonRate,
          unitDisplay:
          (addonJson['unit_display'] ??
              addonJson['salesub_unit_display'] ??
              addonJson['prd_unit_name'] ??
              '')
              .toString(),
          unitId: addonUnitId,
          initialQty: addonQty,
          freeQty: addonRate == 0 ? addonQty : 0,
          taxPer:
          (addonJson['sales_ord_sub_tax_per'] ??
              addonJson['salesub_tax_per'] as num? ??
              0.0)
              .toDouble(),
          taxCatId: _toInt(
            addonJson['sales_ord_sub_taxcat_id'] ??
                addonJson['prd_tax_cat_id'],
          ),
        );
      }).toList();

      // Preserve the saved prices and row IDs for receipts and order edits.

      items.add(
        OrderItem(
          subId: (sub['sales_ord_sub_id'] as num? ?? 0).toInt(),
          quantity: displayQty,
          priceAtOrder: displayRate,
          tokenPrinterId: tokenPrinterId,
          selectedAddons: rawSelectedAddons,
          isRemoved: isRemoved,
          cgstRate: cgstRate,
          sgstRate: sgstRate,
          notes:
          sub['item_desc']?.toString() ?? sub['sales_ord_sub_notes'] ?? '',
          product: FoodItemModel(
            id: prdId,
            name:
            sub['prd_name']?.toString() ??
                cartItem?.product.name ??
                'unknown'.tr,
            categoryId:
            (sub['prd_cat_id'] ?? cartItem?.product.categoryId ?? '')
                .toString(),
            price: (baseQty > 1.0)
                ? (isOffline ? rawRate / baseQty : rawRate)
                : rawRate,
            prd_tax:
            (sub['sales_ord_sub_tax_per'] as num?)?.toDouble() ??
                cartItem?.product.prd_tax ??
                0.0,
            image: fullImgPath.isNotEmpty
                ? fullImgPath
                : (cartItem?.product.image ?? ''),
            unitDisplay: unitDisplay,
            taxPer:
            (sub['sales_ord_sub_tax_per'] as num? ??
                cartItem?.product.taxPer ??
                0.0)
                .toDouble(),
            taxCatId:
            (sub['sales_ord_sub_taxcat_id'] as num? ??
                cartController.cartItems
                    .firstWhereOrNull((i) => i.product.id == prdId)
                    ?.product
                    .taxCatId ??
                0)
                .toInt(),
            tokenPrinterId: tokenPrinterId ?? cartItem?.product.tokenPrinterId,
          ),
          unit:
          cartItem?.unit ??
              ProductUnit(
                unitId: unitId,
                unitName: unitDisplay,
                unitDisplay: unitDisplay,
                rate: displayRate,
                unitBaseQty: cartItem?.unit.unitBaseQty ?? 1.0,
                existAddOns: [],
              ),
        ),
      );
    }

    final settlementDate = preview['sq_date']?.toString().trim();
    final settlementTime = preview['sq_time']?.toString().trim();
    final settlementTimestamp = settlementDate != null && settlementTime != null
        ? DateTime.tryParse('${settlementDate}T$settlementTime')
        : null;

    final String dateStr =
        preview['sq_date']?.toString() ??
            preview['sales_odr_date']?.toString() ??
            '';
    final String timeStr =
        preview['sq_time']?.toString() ??
            preview['sales_odr_time']?.toString() ??
            '';
    DateTime createdAt = DateTime.now();
    try {
      if (dateStr.isNotEmpty && timeStr.isNotEmpty) {
        createdAt = DateTime.parse("${dateStr}T$timeStr");
      }
    } catch (_) {}

    final String orderId = (preview['sales_odr_id'] ?? '').toString();
    final String invNo =
    (preview['sales_odr_inv_no'] ?? preview['sq_inv_no'] ?? '').toString();
    final String branchInv = _firstNonEmptyValue([
      preview['sales_odr_sales_branch_inv'],
      preview['sales_odr_branch_inv'],
      preview['sales_branch_inv'],
    ]);
    final String? createdByDeviceId = preview['created_by_device_id']
        ?.toString();
    final String localUuid = (preview['local_uuid'] ?? '').toString();

    final int orderType = (preview['sales_odr_order_type'] as num? ?? 0)
        .toInt();
    final int posStatus =
    (preview['sales_odr_pos_status'] as num? ??
        preview['res_status'] as num? ??
        responseJson['res_status'] as num? ??
        0)
        .toInt();
    final String cartTableFallback = fallbackTableName.isNotEmpty
        ? fallbackTableName
        : cartController.selectedTableName.value;
    final String tableName = _resolveName(
      preview,
      orderType,
      cartTableFallback,
    );
    final String? customerName =
    (preview['sq_cust_name'] ??
        preview['customer_name'] ??
        preview['cust_name'] ??
        '')
        ?.toString();
    final String? captainName = _captainName(preview);
    final tokenNo = OrderModel.tokenFrom(preview) ??
        OrderModel.tokenFrom(responseJson);

    final int cartChairFallback = fallbackChairCount > 0
        ? fallbackChairCount
        : cartController.selectedChairCount.value;
    final int chairNumber =
    (preview['sales_odr_no_seats'] as num? ??
        preview['no_seats'] as num? ??
        preview['res_table']?['rt_seat_count'] as num? ??
        cartChairFallback)
        .toInt();

    final int? areaIdFromPreview =
    (preview['rt_area_id'] ?? preview['res_table']?['rt_area_id'] as num?)
        ?.toInt();
    final String? areaNameFromPreview =
        preview['rt_area_name']?.toString() ?? preview['area_name']?.toString();
    int resolvedAreaId =
        areaIdFromPreview ?? cartController.selectedAreaId.value;
    String resolvedAreaName = areaNameFromPreview ?? '';
    final String tableIdFromPreview =
    (preview['sales_odr_table_id'] ?? preview['res_table']?['rt_id'] ?? '')
        .toString();

    if ((resolvedAreaName.isEmpty || resolvedAreaId == 0) &&
        Get.isRegistered<TablesController>()) {
      final tablesCtrl = Get.find<TablesController>();
      AreaModel? area;
      if (resolvedAreaId > 0) {
        area = tablesCtrl.areas.firstWhereOrNull((a) => a.id == resolvedAreaId);
      }
      if (area == null && tableIdFromPreview.isNotEmpty) {
        final tId = int.tryParse(tableIdFromPreview) ?? 0;
        if (tId > 0) {
          area = tablesCtrl.areas.firstWhereOrNull(
                (a) => a.tables.any((t) => t.id == tId),
          );
        }
      }
      if (area != null) {
        resolvedAreaName = area.name;
        resolvedAreaId = area.id;
      }
    }
    if (resolvedAreaName.isEmpty) {
      resolvedAreaName = cartController.selectedAreaName.value;
    }

    return OrderModel(
      id: orderId.isEmpty ? localUuid : orderId,
      invNo: invNo.isEmpty ? "OFFLINE" : invNo,
      branchInv: branchInv,
      createdByDeviceId: createdByDeviceId,
      tableId:
      (preview['sales_odr_table_id'] ??
          cartController.selectedTableId.value)
          .toString(),
      tableName: tableName,
      customerName: customerName,
      customerTaxId: _customerTaxId(preview) ?? _customerTaxId(responseJson),
      tokenNo: tokenNo,
      chairNumber: chairNumber,
      sales_odr_pos_status: posStatus,
      items: items,
      status: posStatus == 2
          ? OrderStatus.billed
          : posStatus == 3
          ? OrderStatus.paid
          : posStatus == 0
          ? OrderStatus.draft
          : OrderStatus.pending,
      createdAt: createdAt,
      subTotal:
      (preview['tot_rate'] as num? ??
          preview['sub_total'] as num? ??
          preview['tot_subtotal'] as num? ??
          preview['sales_odr_subtotal'] as num? ??
          0.0)
          .toDouble(),
      totalAmount:
      (preview['tot_amount'] ??
          preview['sales_odr_total'] ??
          preview['total_amount'] ??
          preview['sq_total'] as num? ??
          0.0)
          .toDouble(),
      totalTax:
      (preview['tot_tax'] ??
          preview['sales_odr_tax'] ??
          preview['total_tax'] as num? ??
          0.0)
          .toDouble(),
      totalCgst: (preview['tot_cgst_tax'] as num? ?? 0.0).toDouble(),
      totalSgst: (preview['tot_sgst_tax'] as num? ?? 0.0).toDouble(),
      discount: (preview['tot_disc'] ?? preview['discount'] ?? 0.0).toDouble(),
      roundOff: (preview['sales_odr_roundoff'] ?? 0.0).toDouble(),
      qrLink:
      (preview['qr_link'] ??
          preview['zatca_qr'] ??
          responseJson['qr_link'] ??
          responseJson['zatca_qr'])
          ?.toString(),
      branchTin: preview['branch_tin']?.toString(),
      branchName: preview['branch_name']?.toString(),
      branchPhone: preview['branch_phone']?.toString(),
      branchMob: preview['branch_mob']?.toString(),
      branchAddress: preview['branch_address']?.toString(),
      Taxpercentage:
      ((preview['gst'] is List && (preview['gst'] as List).isNotEmpty)
          ? (preview['gst'][0]['Taxpercentage'] as num? ?? 0.0)
          : 0.0)
          .toDouble(),
      captainName: captainName,
      captainId: _captainId(preview),
      orderTime: settlementTimestamp ??
          _parseOrderTime(preview.isNotEmpty ? preview : responseJson),
      areaId: resolvedAreaId,
      areaName: resolvedAreaName,
      priceGroupId:
      (preview['prcgrp_id'] as num? ??
          cartController.selectedPriceGroupId.value)
          .toInt(),
      isUnsynced: isOffline,
      sales_odr_order_type: orderType,
      serverSyncTime: _serverSyncTime(preview),
      hubRevision: preview['hub_revision']?.toString(),
    );
  }

  Future<void> openSyncIssue(OrderSyncIssue issue) async {
    try {
      final db = await _dbHelper.database;
      final rows = await db.query(
        'orders',
        columns: [
          'orders.*',
          'EXISTS (SELECT 1 FROM payments '
              'WHERE order_uuid IN (orders.uuid, orders.server_id)) AS has_payment',
        ],
        where: 'uuid = ? AND is_synced = 0',
        whereArgs: [issue.uuid],
        limit: 1,
      );
      if (rows.isEmpty) {
        showSafeSnackbar('settings_order_reference'.trParams({'ref': issue.reference}), 'settings_order_no_longer_pending'.tr);
        return;
      }

      final row = rows.single;
      final order = _mapJsonToOrderModel(row);
      final hasPayment = row['has_payment'] == 1 ||
          row['status'] == 'paid' ||
          order.status.value == OrderStatus.paid;
      final cart = Get.isRegistered<CartController>()
          ? Get.find<CartController>()
          : null;
      final canEdit = !hasPayment &&
          row['status'] != 'cancelled' &&
          order.status.value != OrderStatus.cancelled &&
          order.items.isNotEmpty &&
          cart != null &&
          Get.isRegistered<HomeController>();
      final cartInUse = cart != null && (cart.cartItems.isNotEmpty || cart.isEditing);

      if (canEdit && !cartInUse) {
        if (Get.currentRoute == Routes.SETTINGS) Get.back();
        await editOrder(order, useLoadedOrder: true);
        if (cart?.editingOrderId.value == order.id &&
            issue.reason.toLowerCase().contains('seat')) {
          showSafeSnackbar(
            'settings_order_reference'.trParams({'ref': issue.reference}),
            'settings_order_edit_seats'.tr,
            duration: const Duration(seconds: 6),
          );
        }
        return;
      }

      final canChangeTable = hasPayment && issue.canChangeTable &&
          Get.isRegistered<TablesController>();
      final action = await Get.dialog<String>(
        AlertDialog(
          title: Text('settings_order_reference'.trParams({'ref': issue.reference})),
          content: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (issue.table.isNotEmpty) Text('settings_order_table'.trParams({'table': issue.table})),
                if (issue.seats > 0) Text('settings_order_requested_seats'.trParams({'count': '${issue.seats}'})),
                Text('settings_order_status'.trParams({'status': order.status.value.name.tr})),
                Text('settings_order_total'.trParams({'total': order.totalAmount.toStringAsFixed(2)})),
                const SizedBox(height: 8),
                Text(issue.localizedReason),
                if (hasPayment) ...[
                   Text('settings_order_paid_read_only'.tr),
                  if (canChangeTable)
                     Text('settings_pick_available_sync_table'.tr)
                  else if (RegExp(r'\bseats?\b', caseSensitive: false).hasMatch(issue.reason))
                     Text('settings_check_sync_reservation'.tr),
                ] else if (canEdit && cartInUse)
                   Text('settings_finish_cart_to_edit'.tr),
                const SizedBox(height: 8),
                for (final item in order.items)
                  Text('${item.quantity} × ${item.product.name}'),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Get.back(),
              child: Text('close'.tr),
            ),
            if (hasPayment)
              TextButton(
                onPressed: () => Get.back(result: 'retry'),
                child:  Text('settings_retry_order_sync'.tr),
              ),
            if (canChangeTable)
              FilledButton(
                onPressed: () => Get.back(result: 'table'),
                child: Text('dashboard_choose_table'.tr),
              ),
          ],
        ),
      );
      if (action != null) await _recoverPaidOrder(issue, row, changeTable: action == 'table');
    } catch (error, stackTrace) {
      log('Failed to open sync issue for ${issue.uuid}', error: error, stackTrace: stackTrace);
      showSafeSnackbar('settings_order_reference'.trParams({'ref': issue.reference}), 'settings_open_order_failed'.tr);
    }
  }

  Future<void> _recoverPaidOrder(
    OrderSyncIssue issue,
    Map<String, dynamic> row, {
    required bool changeTable,
  }) async {
    final sync = Get.find<SyncService>();
    final title = 'settings_order_reference'.trParams({'ref': issue.reference});
    if (sync.isSyncing.value) {
      showSafeSnackbar(title, 'settings_order_sync_busy'.tr);
      return;
    }
    try {
      if (changeTable) {
        final tables = Get.find<TablesController>();
        final payload = jsonDecode(row['payload'] as String) as Map;
        final original = payload['res_table'] as Map;
        final tableId = int.tryParse(original['rt_id'].toString());
        final priceGroupId = int.tryParse(original['prcgrp_id'].toString()) ?? 0;
        Future<List<({AreaModel area, TableModel table, int seats})>>
            loadChoices() async {
          await tables.fetchTables(silent: true, requireFresh: true);
          final choices = <({AreaModel area, TableModel table, int seats})>[];
          for (final area in tables.areas) {
            if (area.priceGroupID != priceGroupId) continue;
            for (final table in area.tables) {
              final seats = table.availableSeatCount -
                  (tables.localOrdersOccupancy[table.id] ?? 0);
              if (table.id != tableId && seats >= issue.seats) {
                choices.add((area: area, table: table, seats: seats));
              }
            }
          }
          return choices;
        }

        Future<List<({AreaModel area, TableModel table, int seats})>>? choicesFuture;
        ({AreaModel area, TableModel table, int seats})? selected;
        final choice = await Get.dialog<
            ({AreaModel area, TableModel table, int seats})>(
          StatefulBuilder(
            builder: (context, setDialogState) => FutureBuilder(
              future: choicesFuture ??= loadChoices(),
              builder: (context, snapshot) {
                final choices = snapshot.data ?? [];
                final loading = snapshot.connectionState != ConnectionState.done;
                return AlertDialog(
                  scrollable: true,
                  title: Text('dashboard_choose_table'.tr),
                  content: SizedBox(
                    width: 440,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'settings_order_needs_seats'.trParams({'ref': issue.reference, 'count': '${issue.seats}'}),
                        ),
                        const SizedBox(height: 12),
                        if (loading) ...[
                          const LinearProgressIndicator(),
                          const SizedBox(height: 8),
                           Text('settings_checking_tables'.tr),
                        ] else if (snapshot.hasError)
                           Text('settings_checking_tables_failed'.tr)
                        else if (choices.isEmpty)
                          Text('settings_no_alternate_tables'.tr)
                        else
                          for (final option in choices)
                            ListTile(
                              contentPadding: EdgeInsets.zero,
                              selected: selected == option,
                              leading: Icon(
                                selected == option
                                    ? Icons.radio_button_checked
                                    : Icons.radio_button_unchecked,
                              ),
                              title: Text(option.table.name),
                              subtitle: Text(
                                'settings_order_table_available_seats'.trParams({'area': option.area.name, 'count': '${option.seats}'}),
                              ),
                              onTap: () => setDialogState(() => selected = option),
                            ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: Text('cancel'.tr),
                    ),
                    if (!loading && choices.isEmpty)
                      TextButton(
                        onPressed: () => setDialogState(() {
                          choicesFuture = loadChoices();
                        }),
                        child:  Text('settings_refresh_tables'.tr),
                      ),
                    FilledButton(
                      onPressed: loading || selected == null
                          ? null
                          : () => Navigator.of(context).pop(selected),
                      child:  Text('settings_use_table_sync'.tr),
                    ),
                  ],
                );
              },
            ),
          ),
        );
        if (choice == null) return;
        await sync.changePaidOrderSyncTable(issue, row, choice.area, choice.table);
      } else if (issue.canReviewAttempt) {
        final confirmed = await Get.dialog<bool>(AlertDialog(
          title: Text(title),
          content: Text('settings_confirm_no_sale'.trParams({'invoice': '${row['inv_no']}'})),
          actions: [
            TextButton(onPressed: () => Get.back(result: false), child: Text('close'.tr)),
            FilledButton(onPressed: () => Get.back(result: true),
                child: Text('settings_confirm_retry'.tr)),
          ],
        ));
        if (confirmed != true) return;
        await sync.retryReviewedAttempt(issue, row);
      } else {
        await sync.syncPendingOrders();
      }

      final db = await _dbHelper.database;
      final rows = await db.rawQuery(
        'SELECT o.is_synced, EXISTS (SELECT 1 FROM payments p '
        'WHERE p.is_synced = 0 AND p.order_uuid IN (o.uuid, o.server_id)) '
        'AS payment_pending FROM orders o WHERE o.uuid = ?',
        [issue.uuid],
      );
      final synced = rows.isNotEmpty && rows.single['is_synced'] == 1 &&
          rows.single['payment_pending'] == 0;
      showSafeSnackbar(
        title,
        synced
            ? 'settings_order_payment_synced'.tr
            : sync.orderSyncIssues[issue.uuid]?.localizedReason ??
                'settings_order_upload_pending'.tr,
      );
    } catch (error, stackTrace) {
      log('Paid order recovery failed for ${issue.uuid}', error: error, stackTrace: stackTrace);
      showSafeSnackbar(
        title,
        Get.locale?.languageCode != 'ar' && error is StateError
            ? error.message
            : 'settings_order_retry_failed'.tr,
      );
    }
  }

  Future<void> editOrder(OrderModel order, {bool useLoadedOrder = false}) async {
    if (order.isUnsynced && order.items.isEmpty) {
      await _loadOrderDetailsFromLocal(order);
    }

    try {
      isLoading.value = true;
      if (!order.isUnsynced && order.items.isEmpty) {
        await fetchOrderDetails(order);
      }
      final updatedOrder = useLoadedOrder
          ? order
          : (orders + soldOrders).firstWhere(
              (o) => o.id == order.id,
              orElse: () => order,
            );

      if (updatedOrder.items.isNotEmpty) {
        final orderType = OrderType.values.firstWhere(
          (e) => e.id == updatedOrder.sales_odr_order_type,
          orElse: () => OrderType.dineIn,
        );
        AppState.orderType = orderType;
        if (Get.isRegistered<OrderTypeController>()) {
          Get.find<OrderTypeController>().selectedType.value = orderType;
        }

        final cartController = Get.find<CartController>();
        final homeController = Get.find<HomeController>();

        cartController.startEditingOrder(updatedOrder);
        homeController.changeIndex(0);
      } else {
        showSafeSnackbar('error'.tr, 'load_items_error'.tr);
      }
    } catch (e) {
      debugPrint("Error editing order: $e");
    } finally {
      isLoading.value = false;
    }
  }

  Future<void> goToCashier(OrderModel order) async {
    if (AppState.isCaptain) return;

    try {
      isLoading.value = true;
      if (resolveOrder(order).items.isEmpty) {
        await fetchOrderDetails(order);
      }

      final updatedOrder = resolveOrder(order);

      if (updatedOrder.items.isNotEmpty) {
        final orderType = OrderType.values.firstWhere(
          (e) => e.id == updatedOrder.sales_odr_order_type,
          orElse: () => OrderType.dineIn,
        );
        AppState.orderType = orderType;
        if (Get.isRegistered<OrderTypeController>()) {
          Get.find<OrderTypeController>().selectedType.value = orderType;
        }

        final cartController = Get.find<CartController>();
        cartController.startEditingOrder(
          updatedOrder,
          clearWhenCashierCloses: true,
        );
        Get.toNamed(Routes.CASHIER, arguments: updatedOrder);
      } else {
        showSafeSnackbar('error'.tr, 'load_items_error'.tr);
      }
    } catch (e) {
      debugPrint("Error going to cashier: $e");
    } finally {
      isLoading.value = false;
    }
  }

  final _cancellingOrders = <String>{};
  final _cancelledOrderKeys = <String>{};

  bool _wasCancelled(String id, String invNo) =>
      _cancelledOrderKeys.contains('id:$id') ||
      (_isRealInvNo(invNo) && _cancelledOrderKeys.contains('inv:$invNo'));

  bool _isVisibleOrder(OrderModel order) =>
      order.status.value != OrderStatus.cancelled &&
      !_wasCancelled(order.id, order.invNo);

  bool _isActiveServerOrder(dynamic row) =>
      row is Map &&
      (row['sales_odr_pos_status'] ?? row['res_status']).toString() != '3' &&
      _isVisibleServerOrder(row);

  bool _isVisibleServerOrder(dynamic row) =>
      (row['sales_odr_pos_status'] ?? row['res_status']).toString() != '4' &&
      !_wasCancelled(
        (row['sales_odr_id'] ?? '').toString(),
        (row['sales_odr_inv_no'] ?? '').toString(),
      );

  Future<void> _refreshAfterCancellation(
    OrderModel order, {
    bool matchInvoice = false,
  }) async {
    if (matchInvoice) _cancelledOrderKeys.add(_orderKey(order));
    removeCancelledOrderById(order.id);
    if (Get.isRegistered<TablesController>()) {
      await Get.find<TablesController>().fetchTables();
    }
  }

  void removeCancelledOrderById(String id) {
    if (id.isNotEmpty) _cancelledOrderKeys.add('id:$id');
    orders.removeWhere((o) => !_isVisibleOrder(o));
    soldOrders.removeWhere((o) => !_isVisibleOrder(o));
  }

  Future<bool> _printCancellation(
    OrderModel order, {
    bool checkConnections = false,
  }) async {
    try {
      return order.items.isNotEmpty &&
          await Get.find<PrinterController>().printCancelledOrder(
            order,
            checkConnections: checkConnections,
          );
    } catch (e) {
      debugPrint("Cancellation print error: $e");
      return false;
    }
  }

  Future<void> cancelOrder(OrderModel order) async {
    final key = _orderKey(order);
    if (!_isVisibleOrder(order) || !_cancellingOrders.add(key)) return;
    try {
      if (await _dbHelper.isRecoveredOrderHeld(order.id)) {
        showSafeSnackbar('Recovered sale needs review', 'Review this sale in Settings first.');
        return;
      }
      bool? confirm = await Get.dialog<bool>(
        AlertDialog(
          title: Text('cancel_confirm_title'.tr),
          content: Text(
            'cancel_confirm_msg'.trParams({'order': order.isUnsynced ? "(Offline)" : "#${order.branchInv}"}),
          ),
          actions: [
            TextButton(
              onPressed: () => Get.back(result: false),
              child: Text('no'.tr),
            ),
            TextButton(
              onPressed: () => Get.back(result: true),
              child: Text('yes'.tr, style: const TextStyle(color: Colors.red)),
            ),
          ],
        ),
      );
      if (confirm != true) return;
      final requiresPrinting = DeviceConfig.requireOrderPrinting;
      if (DeviceConfig.isLocal ||
          (order.isUnsynced && !_isRealInvNo(order.invNo))) {
        final local = DeviceConfig.isLocal;
        final client = local && DeviceConfig.isClient;
        final hostIp = DeviceConfig.hostIp?.trim();
        final port = DeviceConfig.hostPort;
        final expectedStatus = order.status.value;
        final shouldPrint = expectedStatus != OrderStatus.draft;
        if (client && (hostIp == null || hostIp.isEmpty)) {
          showSafeSnackbar('error'.tr, 'order_cancel_error'.tr);
          return;
        }
        if (shouldPrint && order.items.isEmpty) {
          await fetchOrderDetails(order);
        }
        final updatedOrder = resolveOrder(order);
        if (updatedOrder.status.value != expectedStatus ||
            (local && order.hubRevision != null &&
                updatedOrder.hubRevision != order.hubRevision)) {
          showSafeSnackbar('error'.tr, HubOrderConflict.message);
          return;
        }
        if (requiresPrinting && shouldPrint &&
            !await _printCancellation(updatedOrder)) {
          showSafeSnackbar(
            'Printing required',
            'The order was not cancelled. Check the printer and try again.',
          );
          return;
        }

        if (client) {
          await LocalHubClient.instance.cancelOrder(
            orderId: order.id,
            expectedStatus: expectedStatus.name,
            expectedRevision: updatedOrder.hubRevision,
            hostIp: hostIp!,
            port: port,
          );
          await _dbHelper.deleteOrder(order.id);
        } else if (local) {
          await LocalHubOrderService.instance.cancelOrder(
            order.id,
            expectedStatus: expectedStatus.name,
            expectedRevision: updatedOrder.hubRevision,
          );
        } else {
          await _dbHelper.deleteOrder(order.id);
        }
        await _refreshAfterCancellation(order, matchInvoice: local);
        showSafeSnackbar('success'.tr, 'offline_cancel_success'.tr);
        if (!requiresPrinting && shouldPrint) {
          unawaited(_printCancellation(updatedOrder));
        }
        return;
      }

      if (order.items.isEmpty) {
        await fetchOrderDetails(order);
      }

      final updatedOrder = (orders + soldOrders).firstWhere(
        (o) => o.invNo == order.invNo,
        orElse: () => order,
      );
      final originalStatus = order.status.value;
      final online = DeviceConfig.isOnline;
      if (requiresPrinting && originalStatus != OrderStatus.draft &&
          !await _printCancellation(updatedOrder, checkConnections: online)) {
        showSafeSnackbar(
          'Printing required',
          'The order was not cancelled. Check the printer and try again.',
        );
        return;
      }
      final cartController = Get.find<CartController>();
      final success = await cartController.cancelOrder(order.invNo);

      if (success) {
        await _dbHelper.deleteOrder(order.id, invNo: order.invNo);
        await _refreshAfterCancellation(order, matchInvoice: true);
        showSafeSnackbar(
          'success'.tr,
          'order_cancel_success'.trParams({'inv': order.invNo}),
        );

        if ((!requiresPrinting || online) &&
            originalStatus != OrderStatus.draft) {
          unawaited(_printCancellation(updatedOrder));
        }
      } else {
        showSafeSnackbar('error'.tr, 'order_cancel_error'.tr);
      }
    } catch (e) {
      debugPrint("Error cancelling order: $e");
      showSafeSnackbar('error'.tr, 'order_cancel_error'.tr);
    } finally {
      _cancellingOrders.remove(key);
    }
  }

  void addOrder(OrderModel order) {
    orders.insert(0, order);
  }

  void updateOrderStatus(String orderId, OrderStatus newStatus) {
    var index = orders.indexWhere((o) => o.id == orderId);
    if (index != -1) {
      orders[index].status.value = newStatus;
    } else {
      index = soldOrders.indexWhere((o) => o.id == orderId);
      if (index != -1) {
        soldOrders[index].status.value = newStatus;
      }
    }
  }

  List<OrderModel> get pendingOrders => orders
      .where(
        (o) =>
            (o.status.value == OrderStatus.pending ||
                o.status.value == OrderStatus.preparing ||
                o.status.value == OrderStatus.ready ||
                o.status.value == OrderStatus.served ||
                o.status.value == OrderStatus.draft ||
                o.status.value == OrderStatus.billed) &&
            o.status.value != OrderStatus.paid &&
            o.status.value != OrderStatus.cancelled,
      )
      .toList();

  List<OrderModel> get dineInOrders =>
      pendingOrders.where((o) => o.sales_odr_order_type == 0).toList();
  List<OrderModel> get deliveryOrders =>
      pendingOrders.where((o) => o.sales_odr_order_type == 1).toList();
  List<OrderModel> get pickupOrders =>
      pendingOrders.where((o) => o.sales_odr_order_type == 2).toList();

  List<OrderModel> get paidOrders => soldOrders.toList();

  List<OrderModel> get completedOrders => paidOrders;

  void changeSoldDate(DateTime date) {
    _history = false;
    _pageRevision++;
    hasMorePaid.value = false;
    _remotePaid = [];
    soldOrders.clear();
    selectedSoldDate.value = date;
    _fetchSoldOrders();
  }

  Future<void> handlePrint(OrderModel ref, {bool isBill = false}) async {
    if (kDebugMode ||
        isLoading.value ||
        (ref.status.value == OrderStatus.paid && isLoadingPaidOrders.value) ||
        printingOrderIds.contains(ref.id)) {
      return;
    }

    var order = resolveOrder(ref);
    if (order.items.isEmpty) {
      await fetchOrderDetails(order);
      order = resolveOrder(order);
    }
    if (order.items.isEmpty) {
      showSafeSnackbar('error'.tr, 'load_items_error'.tr);
      return;
    }
    if (detailsState(order) != OrderDetailsState.loaded) return;

    final printKeys = {order.id, if (_isRealInvNo(order.invNo)) order.invNo};
    if (printKeys.any(printingOrderIds.contains)) return;
    printingOrderIds.addAll(printKeys);

    var retryRequested = false;
    void requestRetry() {
      retryRequested = true;
    }
    try {
      final p = Get.find<PrinterController>();
      if (order.status.value == OrderStatus.paid) {
        final ok = await p.printReceipt(
          order,
          order.totalAmount,
          0,
          roundOff: order.roundOff,
          discount: order.discount,
        );
        if (!ok) {
          await _showPrintFailureDialog(
            title: "Receipt Print Failed",
            message:
                "Printer is unavailable, disconnected, or out of paper. Please check the printer and retry.",
            onRetry: requestRetry,
          );
        }
      } else if (isBill) {
        if (order.status.value != OrderStatus.billed) {
          await _printBill(order, requestRetry);
        } else {
          final ok = await p.printReceipt(order, 0, 0, isBill: true);
          if (!ok) {
            await _showPrintFailureDialog(
              title: "Bill Print Failed",
              message:
                  "Printer is unavailable, disconnected, or out of paper. Please check the printer and retry.",
              onRetry: requestRetry,
            );
          }
        }
      } else {
        final ok = await p.printKOT(order);
        if (!ok) {
          await _showPrintFailureDialog(
            title: "KOT Print Failed",
            message:
                "Printer is unavailable, disconnected, or out of paper. Please check the printer and retry.",
            onRetry: requestRetry,
          );
        }
      }
    } finally {
      await Future.delayed(const Duration(seconds: 2));
      printingOrderIds.removeAll(printKeys);
    }
    if (retryRequested) await handlePrint(ref, isBill: isBill);
  }

  Future<void> _showPrintFailureDialog({
    required String title,
    required String message,
    required VoidCallback onRetry,
  }) async {
    final ctx = Get.context;
    if (ctx == null || !ctx.mounted) return;
    await showDialog(
      context: ctx,
      builder: (d) => AlertDialog(
        icon: const Icon(Icons.print_disabled, color: Colors.red, size: 36),
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: () {
              Navigator.pop(d);
              onRetry();
            },
            child: const Text('Retry'),
          ),
        ],
      ),
    );
  }
}