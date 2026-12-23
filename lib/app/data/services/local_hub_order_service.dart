import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:intl/intl.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show Transaction;
import '../models/order_model.dart' show OrderModel;
import '../models/order_type.dart';
import '../utils/AppState.dart';
import 'database_helper.dart';
import 'sync_service.dart';
import '../../modules/cart/controller/cart_controller.dart';
import '../../modules/home/controller/order_controller.dart';
import '../../modules/home/controller/table_controller.dart';

class HubOrderConflict implements Exception {
  const HubOrderConflict({this.alreadyPaid = false});

  final bool alreadyPaid;

  static const message =
      'This order changed or is no longer open. Check Orders before retrying.';

  @override
  String toString() => message;
}

class HubSeatUnavailable implements Exception {
  const HubSeatUnavailable();

  static const message = 'Requested seats are unavailable. Refresh and select seats again.';

  @override
  String toString() => message;
}

class LocalHubOrderService {
  static final LocalHubOrderService instance = LocalHubOrderService._internal();
  LocalHubOrderService._internal();

  final DatabaseHelper _db = DatabaseHelper.instance;
  final _cancelling = <String>{};
  // A new host process must also invalidate snapshots held by connected clients.
  final _hostEpoch = DateTime.now().microsecondsSinceEpoch;
  int _cancellationCount = 0;
  String get cancellationRevision => '$_hostEpoch:$_cancellationCount';
  bool get isCancelling => _cancelling.isNotEmpty;

  Future<T> _step<T>(String name, Future<T> Function() fn) async {
    debugPrint('[LocalHubOrderService] → $name');
    try {
      final r = await fn().timeout(const Duration(seconds: 10));
      debugPrint('[LocalHubOrderService] ✓ $name');
      return r;
    } catch (e, st) {
      debugPrint('[LocalHubOrderService] ✗ $name: $e\n$st');
      rethrow;
    }
  }

  Map<String, dynamic> _buildPreviewMap(
    String uuid,
    Map<String, dynamic> payload,
  ) {
    final List<dynamic> saleItems =
        payload['sale_items'] ?? payload['sales_order_sub'] ?? [];
    List<Map<String, dynamic>> salesOrderSub = [];

    for (var item in saleItems) {
      if (item is Map) {
        final itemMap = Map<String, dynamic>.from(item);
        final bool isDeletedItem =
            (itemMap['is_deleted'] == 1) || (itemMap['is_deleted'] == '1');
        final num qtyNum =
            (itemMap['sales_ord_sub_qty'] ?? itemMap['salesub_qty'] ?? 0)
                as num;
        if (isDeletedItem || qtyNum <= 0) continue;
        salesOrderSub.add({
          'sales_ord_sub_id': _toInt(
            itemMap['sales_ord_sub_id'] ?? itemMap['salesub_id'] ?? 0,
          ),
          'sales_ord_sub_prod_id':
              itemMap['sales_ord_sub_prod_id'] ??
              itemMap['salesub_prd_id'] ??
              0,
          'sales_ord_sub_unit_id':
              itemMap['sales_ord_sub_unit_id'] ??
              itemMap['salesub_unit_id'] ??
              0,
          'sales_ord_sub_qty':
              itemMap['sales_ord_sub_qty'] ?? itemMap['salesub_qty'] ?? 1,
          'sales_ord_sub_rate':
              itemMap['sales_ord_sub_rate'] ??
              itemMap['salesub_rate'] ??
              itemMap['rate'] ??
              0.0,
          'unit_base_qty':
              itemMap['unit_base_qty'] ?? itemMap['base_qty'] ?? 1.0,
          'sales_ord_sub_cgst_rate': itemMap['sales_ord_sub_cgst_rate'] ?? 0.0,
          'sales_ord_sub_sgst_rate': itemMap['sales_ord_sub_sgst_rate'] ?? 0.0,
          'cat_token_printer':
              itemMap['cat_token_printer'] ?? itemMap['token_printer_id'] ?? 0,
          'prd_name': itemMap['prd_name'] ?? '',
          'salesub_unit_display':
              itemMap['salesub_unit_display'] ?? itemMap['unit_display'] ?? '',
          'unit_display':
              itemMap['unit_display'] ?? itemMap['salesub_unit_display'] ?? '',
          'sales_ord_sub_flags':
              itemMap['sales_ord_sub_flags'] ??
              ((itemMap['is_deleted'] == 1) ? 0 : 1),
          'item_desc':
              itemMap['item_desc'] ?? itemMap['sales_ord_sub_notes'] ?? '',
          'sales_odr_sub_is_addon':
              itemMap['sales_odr_sub_is_addon'] ?? itemMap['is_addon'] ?? 0,
          'sales_odr_sub_addon_parent_prd_id':
              itemMap['sales_odr_sub_addon_parent_prd_id'] ??
              itemMap['addon_parent_prd_id'] ??
              0,
          'sales_odr_sub_addon_parent_unit_id':
              itemMap['sales_odr_sub_addon_parent_unit_id'] ??
              itemMap['addon_parent_unit_id'] ??
              0,
          'sales_ord_sub_tax_per':
              itemMap['sales_ord_sub_tax_per'] ??
              itemMap['salesub_tax_per'] ??
              0.0,
          'sales_ord_sub_taxcat_id':
              itemMap['sales_ord_sub_taxcat_id'] ??
              itemMap['prd_tax_cat_id'] ??
              0,
        });
      }
    }

    int orderTypeId = _toInt(
      payload['order_type_id'] ?? payload['pos_odr_type'] ?? 0,
    );
    int rawResStatus = _toInt(payload['res_status']);
    String statusStr =
        payload['status'] ??
        (rawResStatus == 0
            ? 'draft'
            : (rawResStatus == 2
                  ? 'billed'
                  : (rawResStatus == 3 ? 'paid' : 'pending')));
    int posStatus = 1;
    if (statusStr == 'draft' || rawResStatus == 0) posStatus = 0;
    if (statusStr == 'billed' || rawResStatus == 2) posStatus = 2;
    if (statusStr == 'paid' || rawResStatus == 3) posStatus = 3;

    final now = DateTime.now();
    String dateStr =
        payload['date'] ??
        payload['saleqt_date'] ??
        "${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}";
    String timeStr =
        payload['time'] ??
        payload['saleqt_time'] ??
        "${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}";

    return {
      'sales_odr_id': uuid,
      'sales_odr_inv_no':
          payload['inv_no'] ??
          ((payload['sq_inv_no'] != null && payload['sq_inv_no'] != 0)
              ? payload['sq_inv_no'].toString()
              : ''),
      'sales_odr_branch_inv': payload['branch_inv'] ?? '',
      'created_by_device_id': payload['created_by_device_id'] ?? '',
      'sales_odr_token_no': payload['sales_odr_token_no'],
      'sales_odr_order_type': orderTypeId,
      'sales_odr_pos_status': posStatus,
      'sales_odr_table_id':
          payload['table_id'] ?? (payload['res_table']?['rt_id']) ?? '',
      'sales_odr_table_name':
          payload['table_name'] ??
          payload['sales_odr_table_name'] ??
          payload['res_table']?['rt_name'] ??
          '',
      'cust_name': payload['cust_name'] ?? payload['customer_name'],
      'sale_agent': payload['sale_agent'],
      'sales_odr_no_seats': _toInt(
        payload['no_seats'] ??
            payload['sales_odr_no_seats'] ??
            (payload['res_table']?['rt_seat_count']) ??
            0,
      ),
      'sales_odr_total': _toDouble(
        payload['total_amount'] ?? payload['sq_total'],
      ),
      'sales_odr_tax': _toDouble(payload['total_tax'] ?? payload['sq_tax']),
      'sales_odr_date': dateStr,
      'sales_odr_time': timeStr,
      'agent_name':
          payload['agent_name'] ??
          payload['sale_agent_name'] ??
          payload['captain_name'] ??
          '',
      'sales_order_sub': salesOrderSub,
      'offline': true,
      'local_uuid': uuid,
    };
  }

  /// Returns the sale invoice number reserved for this order, creating it once.
  Future<String> reserveInvoiceNumber(String orderId) async {
    final rows = await _findOrder(orderId);
    final String uuid = rows.isNotEmpty
        ? rows.first['uuid'].toString()
        : orderId;

    // Already carries a real invoice number (not an SO number): reuse it
    final String current = rows.isNotEmpty
        ? (rows.first['branch_inv']?.toString() ?? '')
        : '';
    if (current.isNotEmpty && !current.contains('/SO/')) return current;

    final key = 'reserved_inv_$uuid';
    final existing = await _db.getSetting(key);
    if (existing != null && existing.isNotEmpty) return existing;

    final n = await _db.generateLocalInvoiceNumber(AppState.branchDisName);
    await _db.saveSetting(key, n);
    return n;
  }

  String _nextToken() {
    final box = GetStorage();
    final int openMins = (box.read('opening_time_minutes') as int?) ?? 0;
    final String day = DateFormat(
      'yyyy-MM-dd',
    ).format(DateTime.now().subtract(Duration(minutes: openMins)));

    int seq = (box.read('offline_token_seq') as int?) ?? 0;
    if (box.read('offline_token_date') != day) {
      seq = 0;
      box.write('offline_token_date', day);
    }
    seq++;
    box.write('offline_token_seq', seq);
    return 'o-$seq';
  }

  Future<Map<String, dynamic>> createOrder({
    required Map<String, dynamic> payload,
  }) async {
    debugPrint(
      '[LocalHubOrderService] createOrder called for uuid: ${payload['uuid']}',
    );
    final String uuid = (payload['uuid'] ?? '').toString().trim();
    if (uuid.isEmpty) throw Exception('Order UUID is required');

    final existingOrders = await _step('findOrder', () => _findOrder(uuid));

    if (existingOrders.isNotEmpty) {
      return _duplicateOrderResponse(existingOrders.single);
    }

    final int resStatus = _toInt(payload['res_status']);
    final bool placeAndSettle = resStatus == 3;
    final String token = _nextToken();

    // Step 1 number: SO number, always generated
    final String soNumber = await _step(
      'soNumber',
      () => _db.generateLocalSoNumber(AppState.branchDisName),
    );

    // Step 2 number: invoice number, only for settled orders (reserved per uuid, stable on retry)
    final String? invNumber = placeAndSettle
        ? await _step('invNumber', () => reserveInvoiceNumber(uuid))
        : null;

    final String finalBranch = invNumber ?? soNumber;

    // Final payload (settle payload for settled orders)
    payload = {
      ...payload,
      'branch_inv': finalBranch,
      'branch_ref_no': finalBranch,
      'is_mob_restaurant': 1,
      'sales_odr_token_no': token,
    };

    // Create payload (step 1): unsettled, carrying the SO number
    Map<String, dynamic> createPayload = payload;
    if (placeAndSettle) {
      final double gross =
          _toDouble(payload['sq_total']) +
          _toDouble(payload['sq_disc']) -
          _toDouble(payload['sales_roundoff']);
      createPayload = {
        ...payload,
        'res_status': 1,
        'sale_pay_type': 0,
        'branch_inv': soNumber,
        'branch_ref_no': soNumber,
        'sq_total': gross,
        'sq_disc': 0,
        'sales_roundoff': 0,
        'card_amnt': null,
        'cash_amnt': null,
        'is_compliment': 0,
        'is_split': false,
        'split_amnt': [],
        'split_count': null,
        'sale_acc_ledger_id': null,
        'sale_acc_ledger_id_bank': null,
        'sale_acc_ledger_id_cash': null,
      };
    }

    final List<dynamic> rawItems = payload['items'] is List
        ? payload['items'] as List
        : [];
    final List<Map<String, dynamic>> items = rawItems
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .map((item) => {...item, 'order_uuid': uuid})
        .toList();

    final now = DateTime.now().toIso8601String();
    final Map<String, dynamic> order = {
      'uuid': uuid,
      'server_id': payload['server_id'],
      'inv_no': payload['inv_no'],
      'branch_inv': finalBranch,
      'created_by_device_id': payload['created_by_device_id'],
      'order_type_id': _toInt(
        payload['order_type_id'] ?? payload['pos_odr_type'] ?? 0,
      ),
      'table_id': payload['table_id'] ?? (payload['res_table']?['rt_id']) ?? 0,
      'customer_name':
          payload['customer_name'] ??
          payload['cust_name'] ??
          payload['table_name'],
      'customer_phone': payload['customer_phone'] ?? payload['phone_no'],
      'total_amount': _toDouble(payload['total_amount'] ?? payload['sq_total']),
      'total_tax': _toDouble(payload['total_tax'] ?? payload['sq_tax']),
      'status':
          payload['status'] ??
          (resStatus == 0
              ? 'draft'
              : (resStatus == 2
                    ? 'billed'
                    : (resStatus == 3 ? 'paid' : 'pending'))),
      'is_synced': 0,
      'payload': jsonEncode(
        payload,
      ), // settle payload (res_status 3, invoice no.)
      'create_payload': jsonEncode(
        createPayload,
      ), // step 1 payload (res_status 1, SO no.)
      'created_at': payload['created_at'] ?? now,
      if (resStatus == 3) 'paid_at': now,
    };

    final saved = await _db.createHostOrder(
      order,
      items,
      validate: (txn) => _validateSeats(txn, payload),
    );
    if (!saved.created) return _duplicateOrderResponse(saved.order);

    try {
      if (Get.isRegistered<OrdersController>()) {
        final oc = Get.find<OrdersController>();
        oc.updateExistingOrder(
          oc.parseOrderResponse({
            'preview': {
              ..._buildPreviewMap(uuid, payload),
              'hub_revision': saved.order['updated_at'],
            },
            'offline': true,
          }),
        );
      }
      if (Get.isRegistered<TablesController>()) {
        Get.find<TablesController>().fetchTables(silent: true);
      }
    } catch (e, st) {
      debugPrint(
        '[LocalHubOrderService] UI refresh failed (order already saved): $e\n$st',
      );
    }

    debugPrint('[LocalHubOrderService] createOrder success for uuid: $uuid');
    return {
      'success': true,
      'duplicate': false,
      'message': 'Order created successfully',
      'order': {
        ..._injectStatus(saved.order),
        'token_no': token,
      },
    };
  }

  Future<Map<String, dynamic>> updateOrder({
    required Map<String, dynamic> payload,
  }) async {
    debugPrint(
      '[LocalHubOrderService] updateOrder called for uuid: ${payload['uuid']}',
    );
    final String uuid = (payload['uuid'] ?? payload['local_uuid'] ?? '')
        .toString()
        .trim();
    if (uuid.isEmpty) throw Exception('Order UUID is required for update');
    if (await DatabaseHelper.instance.isRecoveredOrderHeld(uuid)) {
      throw StateError('This recovered sale needs review on the hub before editing.');
    }

    final existing = await _findOrder(uuid);
    if (existing.isEmpty) throw const HubOrderConflict();
    final ex = existing.single;
    final storedUuid = ex['uuid'] as String;
    final expected = payload['expected_hub_revision']?.toString();
    final revision = (ex['updated_at'] ?? ex['created_at'])?.toString();
    if (_cancelling.contains(storedUuid) ||
        ex['status'] == 'paid' || ex['status'] == 'cancelled' ||
        (expected != null && expected != revision)) {
      throw HubOrderConflict(alreadyPaid: ex['status'] == 'paid');
    }
    payload = Map.of(payload)..remove('expected_hub_revision');
    // Edits and settlement can omit the token assigned when the order was placed.
    final token = OrderModel.tokenFrom(payload) ?? _storedToken(ex);
    if (token != null) payload['sales_odr_token_no'] = token;
    final existingBranchInv = ex['branch_inv']?.toString();
    final existingServerId = ex['server_id']?.toString();
    final existingInvNo = ex['inv_no']?.toString();
    final resStatus = _toInt(payload['res_status']);

    // ── Branch number: SO format until paid, invoice format once paid ───────
    final String candidate =
        (existingBranchInv != null && existingBranchInv.isNotEmpty)
        ? existingBranchInv
        : (payload['branch_inv']?.toString() ?? '');

    String resolvedBranchInv;
    if (resStatus == 3) {
      resolvedBranchInv = (candidate.isNotEmpty && !candidate.contains('/SO/'))
          ? candidate
          : await reserveInvoiceNumber(uuid);
    } else {
      resolvedBranchInv = candidate.isNotEmpty
          ? candidate
          : await _db.generateLocalSoNumber(AppState.branchDisName);
    }

    payload = {
      ...payload,
      'branch_inv': resolvedBranchInv,
      'branch_ref_no': resolvedBranchInv,
      'is_mob_restaurant': 1,
    };

    final List<dynamic> rawItems = payload['items'] is List
        ? payload['items'] as List
        : [];
    final List<Map<String, dynamic>> items = rawItems
        .whereType<Map>()
        .map((item) => Map<String, dynamic>.from(item))
        .map((item) => {...item, 'order_uuid': uuid})
        .toList();

    final Map<String, dynamic> orderRow = {
      'uuid': storedUuid,
      'server_id': existingServerId,
      'inv_no': (existingInvNo?.isNotEmpty ?? false)
          ? existingInvNo
          : (payload['inv_no'] ?? payload['sq_inv_no']?.toString()),
      'branch_inv': resolvedBranchInv,
      'order_type_id': _toInt(
        payload['order_type_id'] ?? payload['pos_odr_type'] ?? 0,
      ),
      'table_id': payload['table_id'] ?? (payload['res_table']?['rt_id']) ?? 0,
      'customer_name':
          payload['customer_name'] ??
          payload['cust_name'] ??
          payload['table_name'],
      'customer_phone': payload['customer_phone'] ?? payload['phone_no'],
      'total_amount': _toDouble(payload['total_amount'] ?? payload['sq_total']),
      'total_tax': _toDouble(payload['total_tax'] ?? payload['sq_tax']),
      'status':
          payload['status'] ??
          (resStatus == 0
              ? 'draft'
              : (resStatus == 2
                    ? 'billed'
                    : (resStatus == 3 ? 'paid' : 'pending'))),
      'is_synced': 0,
      'payload': jsonEncode(payload),
    };

    await _db.saveOrderOffline(
      orderRow,
      items,
      existingUuid: storedUuid,
      validate: (txn) async {
        // Compare again under the write lock, including requests from older clients.
        final rows = await txn.query(
          'orders',
          columns: ['updated_at', 'status', 'payload', 'server_id', 'inv_no'],
          where: 'uuid = ?',
          whereArgs: [storedUuid],
        );
        if (_cancelling.contains(storedUuid) || rows.isEmpty ||
            rows.single.keys.any((key) => rows.single[key] != ex[key])) {
          throw HubOrderConflict(
            alreadyPaid: rows.isNotEmpty && rows.single['status'] == 'paid',
          );
        }
        await _validateSeats(txn, payload, editingId: storedUuid);
      },
    );

    try {
      if (Get.isRegistered<OrdersController>()) {
        final oc = Get.find<OrdersController>();
        final preview = _buildPreviewMap(storedUuid, payload);
        preview['hub_revision'] = orderRow['updated_at'];
        oc.updateExistingOrder(
          oc.parseOrderResponse({'preview': preview, 'offline': true}),
        );
      }
      if (Get.isRegistered<TablesController>()) {
        Get.find<TablesController>().fetchTables(silent: true);
      }
    } catch (error) {
      debugPrint('Host display refresh failed after saving order: $error');
    }

    debugPrint('[LocalHubOrderService] updateOrder success for uuid: $uuid');
    return {
      'success': true,
      'message': 'Order updated successfully on local hub',
      'hub_revision': orderRow['updated_at'],
      'branch_inv': resolvedBranchInv,
    };
  }

  Future<void> cancelOrder(
    String id, {
    required String expectedStatus,
    String? expectedRevision,
  }) async {
    final rows = await _findOrder(id);
    final uuid = rows.isEmpty ? id : rows.single['uuid'].toString();
    if (Get.isRegistered<SyncService>() &&
        (Get.find<SyncService>().isSyncing.value || Get.find<SyncService>().switchingOnline)) {
      throw StateError('Order sync is running. Retry cancellation after sync.');
    }
    if (!_cancelling.add(uuid)) throw StateError('Cancellation already in progress');
    try {
      final deletedUuid = await _db.deleteHubOrder(
        id,
        expectedStatus: expectedStatus,
        expectedRevision: expectedRevision,
        cancelLive: (invoice) => Get.find<CartController>().cancelOrder(
          invoice,
          clearEditing: false,
        ),
      );
      if (deletedUuid != null) _cancellationCount++;
      if (Get.isRegistered<OrdersController>()) {
        final controller = Get.find<OrdersController>();
        controller.removeCancelledOrderById(id);
        if (deletedUuid != null && deletedUuid != id) {
          controller.removeCancelledOrderById(deletedUuid);
        }
      }
      if (Get.isRegistered<TablesController>()) {
        Get.find<TablesController>().fetchTables(silent: true);
      }
    } finally {
      _cancelling.remove(uuid);
    }
  }

  Future<Map<String, dynamic>> fetchOrders({
    String? status,
    String? date,
  }) async {
    try {
      final db = await _db.database;
      String where = '1=1';
      List<dynamic> whereArgs = [];

      if (status != null) {
        where += ' AND status = ?';
        whereArgs.add(status);
      } else {
        where += ' AND status NOT IN (?, ?)';
        whereArgs.addAll(['paid', 'cancelled']);
      }

      final timestamp = status == 'paid' ? DatabaseHelper.paidLocalTime : 'created_at';
      if (date != null) {
        where += ' AND $timestamp LIKE ?';
        whereArgs.add('$date%');
      }

      final List<Map<String, dynamic>> orders = await db.query(
        'orders',
        where: where,
        whereArgs: whereArgs,
        orderBy: '$timestamp DESC',
      );
      final mappedOrders = orders.map((o) => _injectStatus(o)).toList();
      return {'success': true, 'data': mappedOrders};
    } catch (e) {
      return {'success': false, 'message': 'Failed to fetch orders: $e'};
    }
  }

  Future<Map<String, dynamic>> getOrderDetails(String id) async {
    try {
      final db = await _db.database;
      final List<Map<String, dynamic>> orders = await db.query(
        'orders',
        where: 'uuid = ? OR server_id = ?',
        whereArgs: [id, id],
        limit: 1,
      );

      if (orders.isEmpty) {
        return {'success': false, 'message': 'Order not found'};
      }

      final order = Map<String, dynamic>.from(orders.first);
      final List<Map<String, dynamic>> items = await _db.getOrderItemsByUuid(
        order['uuid'],
      );
      order['order_items'] = items;

      return {'success': true, 'data': _injectStatus(order)};
    } catch (e) {
      return {'success': false, 'message': 'Error: $e'};
    }
  }

  // --- Master Data Methods ---

  int _statusToPosStatus(String? status) {
    if (status == null) return 1;
    status = status.toLowerCase();
    if (status == 'draft') return 0;
    if (status == 'billed') return 2;
    if (status == 'paid') return 3;
    if (status == 'cancelled') return 4;
    return 1; // pending
  }

  Map<String, dynamic> _injectStatus(Map<String, dynamic> row) {
    final Map<String, dynamic> newRow = Map<String, dynamic>.from(row);
    newRow['sales_odr_pos_status'] = _statusToPosStatus(
      row['status']?.toString(),
    );
    return newRow;
  }

  Future<void> _validateSeats(
    Transaction txn,
    Map<String, dynamic> payload, {
    String? editingId,
  }) async {
    final type = payload['order_type_id'] ?? payload['pos_odr_type'];
    final tableId = _toInt(payload['table_id'] ?? payload['res_table']?['rt_id']);
    if (type == null ? tableId <= 0 : _toInt(type) != OrderType.dineIn.id) {
      return;
    }
    final seats = _toInt(
      payload['no_seats'] ?? payload['sales_odr_no_seats'] ??
          payload['res_table']?['rt_seat_count'],
    );
    if (seats <= 0 || tableId <= 0) throw const HubSeatUnavailable();

    for (final area in await _tableSnapshot(txn, editingId: editingId)) {
      for (final table in area['pos_tables'] as List<Map<String, dynamic>>) {
        if (table['rt_id'] == tableId && seats <= _toInt(table['rt_avl_seat'])) {
          return;
        }
      }
    }
    throw const HubSeatUnavailable();
  }

  Future<Map<String, dynamic>> fetchMasterTables() async {
    try {
      final db = await _db.database;
      final data = await db.transaction((txn) => _tableSnapshot(txn));
      return {'success': true, 'data': data};
    } catch (e) {
      debugPrint('[LocalHubOrderService] fetchMasterTables error: $e');
      return {'success': false, 'message': 'Failed to fetch tables: $e'};
    }
  }

  Future<List<Map<String, dynamic>>> _tableSnapshot(
    Transaction txn, {
    String? editingId,
  }) async {
    final layout = await _db.getTableLayout(transaction: txn);
    final orders = await txn.rawQuery("""
      SELECT uuid, server_id, inv_no, table_id, status, branch_inv,
             CASE WHEN status NOT IN ('paid', 'cancelled', 'deleted')
                  AND CAST(table_id AS INTEGER) > 0 THEN payload END AS payload
      FROM orders
      WHERE NOT (uuid IS NULL AND server_id IS NULL AND inv_no IS NULL)
    """);
    final representedIds = <String>{};
    final representedInvoices = <String>{};
    final ordersByTable = <int, List<Map<String, dynamic>>>{};

    bool validInvoice(String number) =>
        number.isNotEmpty && !const {'0', 'LOCAL', 'OFFLINE'}.contains(number);

    for (final order in orders) {
      for (final field in ['uuid', 'server_id']) {
        final id = order[field]?.toString() ?? '';
        if (id.isNotEmpty && id != '0') representedIds.add(id);
      }
      final invoice = order['inv_no']?.toString() ?? '';
      if (validInvoice(invoice)) representedInvoices.add(invoice);
      final tableId = _toInt(order['table_id']);
      final status = order['status']?.toString();
      if (tableId <= 0 ||
          (editingId != null && (order['uuid']?.toString() == editingId ||
              order['server_id']?.toString() == editingId)) ||
          const {'paid', 'cancelled', 'deleted'}.contains(status)) {
        continue;
      }

      var seats = 0;
      final payload = order['payload'] as String?;
      if (payload != null && payload.isNotEmpty) {
        try {
          final decoded = jsonDecode(payload);
          if (decoded is Map) {
            seats = _toInt(decoded['no_seats'] ?? decoded['sales_odr_no_seats']);
          }
        } on FormatException catch (error) {
          debugPrint('Invalid seat data for order ${order['uuid']}: $error');
        }
      }

      (ordersByTable[tableId] ??= []).add({
        'sales_odr_id': order['uuid'],
        'sq_id': order['server_id'],
        'sales_odr_inv_no': invoice,
        'sq_inv_no': _toInt(invoice),
        'sales_odr_no_seats': seats,
        'status': status,
        'sales_odr_pos_status': _statusToPosStatus(status),
        'branch_inv': order['branch_inv'],
      });
    }

    final tablesByArea = <int, List<Map<String, dynamic>>>{};
    for (final table in layout.tables) {
      final tableId = _toInt(table['id']);
      final capacity = _toInt(table['chair_count']);
      final processing = <Map<dynamic, dynamic>>[];
      var listedCachedSeats = 0;
      final cached = table['processing_table'];
      if (cached is String && cached.isNotEmpty) {
        try {
          final decoded = jsonDecode(cached);
          if (decoded is List) {
            for (final row in decoded.whereType<Map>()) {
              listedCachedSeats += _toInt(
                row['sales_odr_no_seats'] ?? row['no_seats'],
              );
              final ids = [
                row['sales_odr_id'],
                row['sq_id'],
                row['local_uuid'],
                row['uuid'],
              ];
              final hasLocalRecord = ids.any(
                (id) => id != null && representedIds.contains(id.toString()),
              );
              final isEditing = editingId != null &&
                  ids.any((id) => id?.toString() == editingId);
              final invoice =
                  (row['sales_odr_inv_no'] ?? row['sq_inv_no'])?.toString() ?? '';
              final status = row['status']?.toString();
              final posStatus = (row['sales_odr_pos_status'] ?? row['res_status'])
                  ?.toString();
              if (!hasLocalRecord &&
                  !isEditing &&
                  !representedInvoices.contains(invoice) &&
                  !const {'paid', 'cancelled', 'deleted'}.contains(status) &&
                  !const {'3', '4'}.contains(posStatus)) {
                processing.add(row);
              }
            }
          }
        } on FormatException catch (error) {
          debugPrint('Invalid cached occupancy for table $tableId: $error');
        }
      }
      processing.addAll(ordersByTable[tableId] ?? []);
      // Preserve occupied seats that the cloud reported without order details.
      final unlistedSeats =
          (capacity - _toInt(table['available_seat_count']) - listedCachedSeats)
              .clamp(0, capacity);
      final occupied = processing.fold<int>(
        unlistedSeats,
        (count, order) =>
            count + _toInt(order['sales_odr_no_seats'] ?? order['no_seats']),
      );
      (tablesByArea[_toInt(table['area_id'])] ??= []).add({
        'rt_id': tableId,
        'rt_name': table['name'],
        'rt_seat_count': capacity,
        'rt_avl_seat': (capacity - occupied).clamp(0, capacity),
        'processing_table': processing,
      });
    }

    return [
      for (final area in layout.areas)
        {
          'ra_id': area['id'],
          'ra_name': area['name'],
          'ra_is_default': area['is_default'],
          'ra_prcgrp_id': area['price_group_id'],
          'pos_tables': tablesByArea[_toInt(area['id'])] ?? [],
        },
    ];
  }

  Future<Map<String, dynamic>> fetchMasterCategories() async {
    try {
      final categories = await _db.getCategories();
      return {'success': true, 'data': categories};
    } catch (e) {
      return {'success': false, 'message': 'Failed to fetch categories: $e'};
    }
  }

  Future<Map<String, dynamic>> fetchMasterCaptains() async {
    try {
      final captains = await _db.getCaptains();
      return {'success': true, 'data': captains};
    } catch (e) {
      return {'success': false, 'message': 'Failed to fetch captains: $e'};
    }
  }

  Future<Map<String, dynamic>> fetchMasterProducts({
    String? categoryId,
    int priceGroupId = 0,
  }) async {
    try {
      final products = await _db.getProducts(
        categoryId: categoryId,
        priceGroupId: priceGroupId,
      );
      return {'success': true, 'data': products};
    } catch (e) {
      return {'success': false, 'message': 'Failed to fetch products: $e'};
    }
  }

  Future<Map<String, dynamic>> fetchMasterProductUnits(
    int productId,
    int priceGroupId,
  ) async {
    try {
      final List<Map<String, dynamic>> localBulkUnits = await _db
          .getBulkProductUnits(productId);

      final bulk = localBulkUnits.isNotEmpty;
      final units = bulk
          ? localBulkUnits
          : await _db.getProductUnits(productId.toString(), priceGroupId);
      final priced = <Map<String, dynamic>>[];
      for (final unit in units) {
        final unitId = _toInt(unit['produnit_unit_id'] ?? unit['unit_id']);
        final rates = await _db.getStockUnitRate(productId, unitId, priceGroupId);
        final primary = rates?['sur_unit_rate'] ?? 0;
        final rate = primary > 0 ? primary : rates?['sur_unit_rate2'] ?? 0;
        priced.add({...unit, if (rate > 0) 'rate': rate});
      }
      if (bulk) return {'success': true, 'data': priced, 'source': 'bulk'};
      final commonAddons = await _db.getCommonAddons();

      return {
        'success': true,
        'data': priced,
        'commonAddon': commonAddons,
        'source': 'standard',
      };
    } catch (e) {
      return {'success': false, 'message': 'Failed to fetch product units: $e'};
    }
  }

  String? _storedToken(Map<String, dynamic> order) {
    try {
      final payload = jsonDecode(order['payload']?.toString() ?? '{}');
      if (payload is Map) return OrderModel.tokenFrom(payload);
    } on FormatException {
      // Legacy orders can still be acknowledged without a decoded token.
    }
    return null;
  }

  Map<String, dynamic> _duplicateOrderResponse(Map<String, dynamic> order) {
    final token = _storedToken(order);
    return {
      'success': true,
      'duplicate': true,
      'message': 'Order already exists',
      'order': {..._injectStatus(order), 'token_no': token},
    };
  }

  Future<List<Map<String, dynamic>>> _findOrder(String uuid) async {
    final db = await _db.database;
    return await db.query(
      'orders',
      where: 'uuid = ? OR server_id = ?',
      whereArgs: [uuid, uuid],
      limit: 1,
    );
  }

  double _toDouble(dynamic value) {
    if (value == null) return 0;
    if (value is num) return value.toDouble();
    return double.tryParse(value.toString()) ?? 0;
  }

  int _toInt(dynamic value) {
    if (value == null) return 0;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString()) ?? 0;
  }
}
