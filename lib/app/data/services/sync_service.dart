import 'dart:async';
import 'dart:convert';
import 'dart:developer';
import 'dart:io' show SocketException;
import 'package:dio/dio.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get_core/src/get_main.dart';
import 'package:get/get_instance/src/extension_instance.dart';
import 'package:get/get_navigation/src/extension_navigation.dart';
import 'package:get/get_navigation/src/snackbar/snackbar.dart';
import 'package:get/get_rx/src/rx_types/rx_types.dart';
import 'package:get/get_state_manager/src/rx_flutter/rx_disposable.dart';
import 'package:get/get_utils/src/extensions/internacionalization.dart';
import 'package:get_storage/get_storage.dart';
import '../../modules/cart/controller/cart_controller.dart';
import '../../modules/home/controller/dashboard_controller.dart';
import '../../modules/home/controller/order_controller.dart';
import '../../modules/home/controller/printer_controller.dart';
import '../../modules/home/controller/table_controller.dart';
import '../Device_Roles/device_roles.dart';
import '../models/order_type.dart';
import '../utils/AppState.dart';
import 'api_debug_log.dart';
import 'api_endpoints.dart';
import 'api_services.dart';
import 'database_helper.dart';
import 'local_hub_client.dart';
import 'local_hub_order_service.dart';
import 'local_hub_server.dart';
import '../../../helper/network_helper.dart';

enum OnlineSwitchResult { switched, busy, editing, offline }

typedef OrderSyncIssue = ({
  String uuid,
  String reference,
  String table,
  int seats,
  bool canReviewAttempt,
  bool canChangeTable,
  String reason,
});

extension OrderSyncIssueLocalization on OrderSyncIssue {
  String get localizedReason {
    if (canReviewAttempt) return 'settings_review_attempt'.tr;
    if (Get.locale?.languageCode != 'ar' ||
        RegExp(r'[\u0600-\u06FF]').hasMatch(reason)) {
      return reason;
    }
    if (reason == 'Table updated. Upload is pending.') {
      return 'settings_sync_table_updated'.tr;
    }
    if (RegExp(r'\bseats?\s+(?:not\s+available|unavailable)\b',
        caseSensitive: false).hasMatch(reason)) {
      return 'settings_sync_seats_unavailable'.tr;
    }
    return 'settings_sync_order_rejected'.tr;
  }
}

class _SyncNetworkPause implements Exception {
  const _SyncNetworkPause(this.reason);
  final String reason;
}

class SyncService extends GetxService with WidgetsBindingObserver {
  final uploadPaused = false.obs;
  bool get uploadTimedOut => uploadPaused.value && _timedOut;
  bool _timedOut = false;

  // Limit only live sync traffic. Cancel the underlying request as well as
  // bounding the caller's wait, including DNS, connect and response time.
  Future<Response> _postForSync(
    String path, {
    required dynamic data,
    ResponseType responseType = ResponseType.json,
  }) async {
    final cancel = CancelToken();
    try {
      return await _apiService.post(
        path,
        data: data,
        cancelToken: cancel,
        options: Options(
          responseType: responseType,
          extra: kDebugMode ? ApiDebugLog.orderSyncExtras(path) : null,
          sendTimeout: const Duration(seconds: 10),
          receiveTimeout: const Duration(seconds: 12),
        ),
      ).timeout(const Duration(seconds: 15), onTimeout: () {
        cancel.cancel('Sync deadline reached');
        throw const _SyncNetworkPause('deadline');
      });
    } on DioException catch (error) {
      if (error.type == DioExceptionType.connectionError ||
          error.type == DioExceptionType.connectionTimeout ||
          error.type == DioExceptionType.sendTimeout ||
          error.type == DioExceptionType.receiveTimeout ||
          error.error is SocketException || error.error is TimeoutException) {
        throw _SyncNetworkPause(
          error.error is TimeoutException ? 'timeout' : error.type.name,
        );
      }
      rethrow;
    } on SocketException {
      throw const _SyncNetworkPause('connectionError');
    } on TimeoutException {
      throw const _SyncNetworkPause('timeout');
    }
  }

  void _pauseUpload(_SyncNetworkPause failure) {
    _timedOut = const {'deadline', 'timeout', 'receiveTimeout', 'sendTimeout'}
        .contains(failure.reason);
    uploadPaused.value = true;
    log('SyncService: Upload paused (${failure.reason}). '
        'Unconfirmed orders and payments remain queued.');
  }

  final ApiService _apiService = Get.find<ApiService>();
  final DatabaseHelper _dbHelper = DatabaseHelper.instance;
  final isSyncing = false.obs;
  final _lastLiveSync = Rxn<({String key, DateTime utc})>();

  String get _liveSyncKey => 'last_live_order_sync_v1_${jsonEncode([
    AppState.serverUrl,
    AppState.companyCode,
    GetStorage().read('branch_id')?.toString() ?? '',
    AppState.userId,
  ])}';

  DateTime? get lastSuccessfulLiveSync {
    final latest = _lastLiveSync.value;
    if (!AppState.isLoggedIn || AppState.userId.isEmpty) return null;
    final key = _liveSyncKey;
    if (latest != null && latest.key == key) return latest.utc.toLocal();
    final saved = GetStorage().read(key);
    return saved is String ? DateTime.tryParse(saved)?.toLocal() : null;
  }

  Future<void> _recordLiveSync(int session, String key) async {
    if (!AppState.isLoggedIn || AppState.isChangingUser ||
        AppState.sessionVersion != session || AppState.userId.isEmpty ||
        _liveSyncKey != key) return;
    final utc = DateTime.now().toUtc();
    _lastLiveSync.value = (key: key, utc: utc);
    try {
      await GetStorage().write(key, utc.toIso8601String());
    } catch (error) {
      // A display preference must never cause a completed sale to be retried.
      log('Could not persist the last successful upload time: ${error.runtimeType}');
    }
  }

  final orderProgress = Rxn<({String stage, int done, int total})>();
  bool _switchingOnline = false;
  bool get switchingOnline => _switchingOnline;

  CartController? get _cart => Get.isRegistered<CartController>()
      ? Get.find<CartController>()
      : null;

  // Keep queued sales intact for normal sync, independent of mode changes.
  Future<OnlineSwitchResult> switchToOnline({
    Future<bool> Function() checkConnection = NetworkHelper.hasInternetConnection,
  }) async {
    final hub = LocalHubServer.instance;
    if (_switchingOnline || isSyncing.value || isHubSyncing.value ||
        _inFlight.isNotEmpty || _inFlightPayments.isNotEmpty ||
        isMasterSyncing.value || LocalHubOrderService.instance.isCancelling ||
        hub.hasActiveWrites || _cart?.isProcessing.value == true ||
        !AppState.isLoggedIn || AppState.isChangingUser || !DeviceConfig.isLocal) {
      return OnlineSwitchResult.busy;
    }
    if (_cart?.isEditing == true) return OnlineSwitchResult.editing;

    final session = AppState.sessionVersion;
    final role = DeviceConfig.role;
    bool stillLocal() => AppState.isLoggedIn && !AppState.isChangingUser &&
        AppState.sessionVersion == session && DeviceConfig.isLocal &&
        DeviceConfig.role == role;
    _switchingOnline = true;
    try {
      if (!await checkConnection()) return OnlineSwitchResult.offline;

      if (!stillLocal() || _cart?.isProcessing.value == true || hub.hasActiveWrites) {
        return OnlineSwitchResult.busy;
      }
      if (_cart?.isEditing == true) return OnlineSwitchResult.editing;
      await DeviceConfig.setOperationMode(OperationMode.online);
      return OnlineSwitchResult.switched;
    } finally {
      _switchingOnline = false;
    }
  }

  final isMasterSyncing = false.obs;
  final masterCatalogRevision = 0.obs;
  final masterSyncProgress = 0.0.obs;
  final isHubSyncing = false.obs;
  final orderSyncIssues = <String, OrderSyncIssue>{}.obs;
  Timer? _syncTimer;
  bool _archivingOrders = false;
  DateTime? _lastPaidCutoff;
  int? _paidSession;

  Future<void> _cleanPaidHistory({bool force = false}) async {
    if (!AppState.isLoggedIn || AppState.isChangingUser) return;
    try {
      final session = AppState.sessionVersion;
      final now = DateTime.now();
      final opening = GetStorage().read<int>('opening_time_minutes') ?? 0;
      final cutoff = DatabaseHelper.paidHistoryStart(now, opening);
      if (!force && _lastPaidCutoff == cutoff && _paidSession == session) return;
      bool cancelled() => !AppState.isLoggedIn || AppState.isChangingUser ||
          AppState.sessionVersion != session;
      final removed = await _dbHelper.prunePaidHistory(
        now: now, openingMinutes: opening, cancelled: cancelled,
      );
      if (cancelled()) return;
      _lastPaidCutoff = cutoff;
      _paidSession = session;
      if (removed > 0) log('Paid history: removed $removed acknowledged sales.');
    } catch (error, stackTrace) {
      _lastPaidCutoff = null;
      log('Paid history cleanup deferred', error: error, stackTrace: stackTrace);
    }
  }
  static DateTime _touchedAt(Map<String, dynamic> o) =>
      DateTime.tryParse(o['updated_at']?.toString() ?? '') ??
      DateTime.tryParse(o['created_at']?.toString() ?? '') ??
      DateTime.fromMillisecondsSinceEpoch(0);
  static const Duration syncReminderAfter = Duration(days: 7);

  @override
  void onInit() {
    super.onInit();
    WidgetsBinding.instance.addObserver(this);
    _startPeriodicSync();
    if (AppState.isLoggedIn) {
      unawaited(_backupLocalData());
      unawaited(_archiveOrderDays());
    }
  }

  @override
  void onClose() {
    WidgetsBinding.instance.removeObserver(this);
    _syncTimer?.cancel();
    super.onClose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed &&
        AppState.isLoggedIn && !AppState.isChangingUser) {
      unawaited(_backupLocalData());
      unawaited(_archiveOrderDays());
      if (AppState.isBackgroundSyncEnabled) {
        log("SyncService: App resumed, triggering sync...");
        syncPendingOrders();
      }
      syncPendingHubOrders();
      if (Get.isRegistered<PrinterController>()) {
        Get.find<PrinterController>().syncPrinterAssignmentsFromHub();
      }
      Future.delayed(const Duration(seconds: 1), checkSyncReminder);
    }
  }

  void _startPeriodicSync() {
    _syncTimer?.cancel();
    _syncTimer = Timer.periodic(const Duration(minutes: 2), (timer) {
      if (!AppState.isLoggedIn || AppState.isChangingUser) return;
      unawaited(_archiveOrderDays());
      unawaited(_backupLocalData());
      if (Get.isRegistered<OrdersController>()) {
        unawaited(Get.find<OrdersController>().refreshOrdersInBackground());
      }
      if (AppState.isBackgroundSyncEnabled) {
        syncPendingOrders();
      }
      syncPendingHubOrders();
      if (Get.isRegistered<PrinterController>()) {
        Get.find<PrinterController>().syncPrinterAssignmentsFromHub();
      }
    });
  }

  Future<void> checkSyncReminder() async {
    if (!AppState.isLoggedIn || AppState.isChangingUser) return;
    // Clients in local mode never sync to live, so skip them
    if (DeviceConfig.isLocal && DeviceConfig.role == DeviceRole.client) return;
    if (Get.isDialogOpen == true) return;

    final s = await _dbHelper.getUnsyncedOrderSummary();
    final int count = s['count'] as int;
    final DateTime? oldest = s['oldest'] as DateTime?;
    if (count == 0 || oldest == null) return;

    final age = DateTime.now().difference(oldest);
    if (age < syncReminderAfter) return;

    Get.dialog(
      AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange),
            SizedBox(width: 8),
            Text('Sync Required'),
          ],
        ),
        content: Text(
          '$count order(s) have not been synced to the live server for '
          '${_ageText(age)}. Please sync now to avoid data loss.',
        ),
        actions: [
          TextButton(onPressed: () => Get.back(), child: const Text('Later')),
          ElevatedButton(
            onPressed: () async {
              Get.back();
              await syncPendingOrders();
              final after = await _dbHelper.getUnsyncedOrderSummary();
              Get.snackbar(
                (after['count'] as int) == 0 ? 'Sync Complete' : 'Sync Partial',
                (after['count'] as int) == 0
                    ? 'All orders synced to live.'
                    : '${after['count']} order(s) still pending. Check your internet.',
                snackPosition: SnackPosition.BOTTOM,
              );
            },
            child: const Text('Sync Now'),
          ),
        ],
      ),
      barrierDismissible: false,
    );
  }

  String _ageText(Duration d) {
    if (d.inDays >= 1) return '${d.inDays} day(s)';
    if (d.inHours >= 1) return '${d.inHours} hour(s)';
    if (d.inMinutes >= 1) return '${d.inMinutes} minute(s)';
    return '${d.inSeconds} second(s)';
  }

  static int _createdKey(Map<String, dynamic> o) {
    final m = RegExp(r'^ORD-(\d+)-').firstMatch(o['uuid']?.toString() ?? '');
    if (m != null) return int.parse(m.group(1)!);
    return DateTime.tryParse(
          o['created_at']?.toString() ?? '',
        )?.millisecondsSinceEpoch ??
        0;
  }

  /// add_sales_order only. Saves the result so step 2 can run later. Returns null on failure.
  Future<Map<String, dynamic>?> _runStep1(
    Map<String, dynamic> order,
    String createStr,
  ) async {
    final String uuid = order['uuid'];
    if (await _dbHelper.isRecoveredOrderHeld(uuid)) {
      log('SyncService: Live order $uuid skipped (recovery hold).');
      return null;
    }
    final create = Map<String, dynamic>.from(jsonDecode(createStr));
    create['is_pos_edit'] = false;
    create['client_uuid'] = uuid;
    log(
      "SyncService: [STEP 1] add_sales_order for $uuid (branch_ref_no: ${create['branch_ref_no']})",
    );
    final res = await _postForSync(
      ApiEndpoints.createSalesOrder,
      data: create,
    );
    if (res.statusCode != 200) return null;
    dynamic d = res.data;
    if (d is String) d = jsonDecode(d);
    final msg = d is Map ? d['message'] : null;
    if (msg is Map && msg['status'] != null && _safeInt(msg['status']) == 0) {
      log("SyncService: ❌ Step 1 rejected: ${msg['msg']}");
      await _reportOrderRejection(order, create, msg, creating: true);
      return null;
    }
    final preview =
        (msg is Map ? msg['preview'] : null) ??
        (d is Map ? d['preview'] : null);
    final String serverId =
        preview?['sq_id']?.toString() ??
        preview?['sales_odr_id']?.toString() ??
        '';
    final String invNo =
        preview?['sq_inv_no']?.toString() ??
        preview?['sales_odr_inv_no']?.toString() ??
        '';
    String firstNonEmpty(List<dynamic> v) => v
        .map((e) => e?.toString() ?? '')
        .firstWhere((s) => s.isNotEmpty, orElse: () => '');

    if (serverId.isEmpty || serverId == '0') {
      await _reportOrderRejection(order, create, const {
        'msg': 'The live server did not return an order ID after creation.',
      });
      return null;
    }
    final step1 = {
      'sq_id': serverId,
      'inv_no': invNo,
      'so_branch': firstNonEmpty([
        preview?['sales_odr_sales_branch_inv'],
        preview?['sq_branch_qt_no'],
        create['branch_ref_no'],
      ]),
      'subs': preview?['sales_order_sub'] ?? [],
      'settlement_unconfirmed': false,
    };
    await _dbHelper.saveSetting('sync_step1_$uuid', jsonEncode(step1));
    final db = await _dbHelper.database;
    final previousServerId = order['server_id'];
    await db.update(
      'orders',
      {'server_id': serverId, 'inv_no': invNo},
      where: 'uuid = ? AND local_id = ? AND is_synced = 0 AND '
          'server_id IS ${previousServerId == null ? 'NULL' : '?'}',
      whereArgs: [
        uuid,
        order['local_id'],
        if (previousServerId != null) previousServerId,
      ],
    );
    log("SyncService: [STEP 1] ✅ serverId: $serverId invNo: $invNo");
    return step1;
  }

  static List<Map<String, dynamic>> oldestFirst(
    List<Map<String, dynamic>> rows,
  ) {
    final list = List<Map<String, dynamic>>.from(rows);
    list.sort((a, b) {
      final c = _touchedAt(a).compareTo(_touchedAt(b));
      if (c != 0) return c;
      final ia =
          int.tryParse((a['local_id'] ?? a['id'])?.toString() ?? '') ?? 0;
      final ib =
          int.tryParse((b['local_id'] ?? b['id'])?.toString() ?? '') ?? 0;
      return ia.compareTo(ib);
    });
    return list;
  }

  Future<void> syncOrder(Map<String, dynamic> order) async {
    if (_switchingOnline || _cart?.isProcessing.value == true) return;
    try {
      await _syncOrder(order);
    } on _SyncNetworkPause catch (failure) {
      _pauseUpload(failure);
    }
  }

  Future<void> syncPayment(Map<String, dynamic> payment) async {
    if (_switchingOnline || _cart?.isProcessing.value == true) return;
    try {
      await _syncPayment(payment);
    } on _SyncNetworkPause catch (failure) {
      _pauseUpload(failure);
    }
  }

  Future<void> syncPendingHubOrders() async {
    if (_switchingOnline || _cart?.isProcessing.value == true) return;
    await _syncPendingHubOrders();
  }

  Future<void> _syncPendingHubOrders() async {
    if (isHubSyncing.value || !AppState.isLoggedIn || AppState.isChangingUser) return;
    if (!(DeviceConfig.isLocal && DeviceConfig.role == DeviceRole.client))
      return;

    final hostIp = DeviceConfig.hostIp;
    if (hostIp == null || hostIp.trim().isEmpty || !DeviceConfig.hasAuthToken)
      return;

    isHubSyncing.value = true;
    try {
      final pending = await _dbHelper.getOrdersPendingHubSync();
      if (pending.isEmpty) return;
      log('SyncService: ${pending.length} order(s) pending hub sync, retrying...');
      for (var order in pending) {
        final String uuid = order['uuid'];
        if (await _dbHelper.isRecoveredOrderHeld(uuid)) continue;
        final String? payloadStr = order['payload'];
        if (payloadStr == null || payloadStr.isEmpty) continue;

        try {
          final Map<String, dynamic> hubPayload = jsonDecode(payloadStr);
          final result = await LocalHubClient.instance.createOrder(
            order: hubPayload,
            hostIp: hostIp,
            port: DeviceConfig.hostPort,
          );

          if (result['success'] == true || result['duplicate'] == true) {
            await _dbHelper.markOrderHubSynced(uuid);
            log("SyncService: ✅ Hub-synced pending order $uuid");

            if (Get.isRegistered<OrdersController>()) {
              unawaited(Get.find<OrdersController>().refreshOrdersInBackground());
            }
          }
        } catch (e) {
          log("SyncService: Hub still unreachable, stopping retry batch: $e");
          break;
        }
      }
    } finally {
      isHubSyncing.value = false;
    }
  }

  Future<bool> _fillSubIdsFromServer(Map<String, dynamic> payload) async {
    try {
      final res = await _postForSync(
        ApiEndpoints.getOrderDetails,
        data: {
          "usr_id": payload['usr_id'],
          "sales_odr_inv_no": _safeInt(payload['sq_inv_no']),
          "cmp_tax": AppState.cmpTaxType,
        },
      );
      if (res.statusCode != 200) return false;

      dynamic d = res.data;
      if (d is String) d = jsonDecode(d);
      final data = d is Map ? d['data'] : null;
      final src = (data is Map && data['preview'] is Map)
          ? data['preview']
          : data;
      final List allSubs =
          (src is Map ? src['sales_order_sub'] : null) as List? ?? [];
      return _mapSubIds(payload, allSubs);
    } on _SyncNetworkPause {
      rethrow;
    } catch (e) {
      log("SyncService: _fillSubIdsFromServer failed: $e");
      return false;
    }
  }

  bool _mapSubIds(Map<String, dynamic> payload, List allSubs) {
    final List items = (payload['sale_items'] as List?) ?? [];
    if (allSubs.isEmpty) return false;

    // Tolerant field readers: this endpoint's field names can differ
    // from the add_sales_order response.
    int subIdOf(Map s) => _toInt(s['sales_ord_sub_id'] ?? s['salesub_id']);
    int prdOf(Map s) =>
        _toInt(s['sales_ord_sub_prod_id'] ?? s['salesub_prd_id']);
    int unitOf(Map s) => _toInt(
      s['sales_ord_sub_unit_id'] ?? s['salesub_unit_id'] ?? s['sqs_unit_id'],
    );
    int parentOf(Map s) => _toInt(
      s['sales_odr_sub_addon_parent_prd_id'] ?? s['addon_parent_prd_id'],
    );
    String keyOf(int prd, int unit, int parent) => '$prd|$unit|$parent';

    // ignore voided rows (flags == 0)
    final subs = allSubs.whereType<Map>().where((s) {
      final f = s['sales_ord_sub_flags'];
      return f == null || _toInt(f) != 0;
    }).toList();

    log(
      "SyncService: server sub keys → "
      "${subs.map((s) => '${keyOf(prdOf(s), unitOf(s), parentOf(s))}=${subIdOf(s)}').toList()}",
    );

    if (subs.isEmpty) return false;
    final serverIds = subs.map(subIdOf).toSet();

    bool needs(dynamic v) =>
        v == null ||
        v.toString().isEmpty ||
        v.toString() == 'null' ||
        !serverIds.contains(_toInt(v));

    // Pool of server sub ids per key
    final Map<String, List<int>> pool = {};
    for (final s in subs) {
      pool
          .putIfAbsent(keyOf(prdOf(s), unitOf(s), parentOf(s)), () => [])
          .add(subIdOf(s));
    }

    // Remove ids the payload already uses, from ALL pools
    for (final i in items) {
      if (!needs(i['sales_ord_sub_id'])) {
        final used = _toInt(i['sales_ord_sub_id']);
        for (final list in pool.values) {
          list.remove(used);
        }
      }
    }

    // Fill the missing ones
    for (final i in items) {
      if (!needs(i['sales_ord_sub_id'])) continue;

      final prd = _toInt(i['salesub_prd_id']);
      final unit = _toInt(i['salesub_unit_id']);
      final parent = _toInt(i['addon_parent_prd_id']);

      // 1) exact match: product + unit + parent
      List<int>? ids = pool[keyOf(prd, unit, parent)];

      // 2) fallback: same product + parent, any unit
      if (ids == null || ids.isEmpty) {
        for (final e in pool.entries) {
          final p = e.key.split('|');
          if (p[0] == '$prd' && p[2] == '$parent' && e.value.isNotEmpty) {
            ids = e.value;
            break;
          }
        }
      }

      if (ids != null && ids.isNotEmpty) {
        i['sales_ord_sub_id'] = ids.removeAt(0);
        if (_toInt(i['is_deleted']) != 1) {
          i['is_edited'] = _toInt(i['salesub_qty']) != _toInt(i['oldqty']);
        }
      } else {
        log(
          "SyncService: no server row for $prd|$unit|$parent (${i['prd_name']}) — will be sent as new",
        );
      }
    }
    return true;
  }

  // A missing sale must be explicit. An error or an unexpected response
  // must never be interpreted as permission to submit another settlement.
  Future<Map?> _soldEdit(Map<String, dynamic> payload, int invoice) async {
    final response = await _postForSync(ApiEndpoints.getSoldOrderDetails, data: {
      'usr_id': payload['usr_id'],
      'sales_odr_inv_no': invoice,
      'cmp_tax': AppState.cmpTaxType,
      'is_reprint': 1,
    });
    final body = response.data is String ? jsonDecode(response.data) : response.data;
    if (response.statusCode != 200 || body is! Map || body['success'] == false ||
        (body['status'] != null && _safeInt(body['status']) != 200) ||
        body['message'] is Map && _safeInt(body['message']['status']) == 0) {
      throw const FormatException('Could not verify live sale');
    }
    final data = body['data'];
    if (data is List && data.isEmpty) return null;
    if (data is Map && data.containsKey('preview')) {
      final preview = data['preview'];
      if (preview is List && preview.isEmpty &&
          _safeInt(body['status']) == 200 &&
          (data['pos_split_count'] ?? 0) == 0 &&
          (data['pos_split'] == null ||
              (data['pos_split'] is List && (data['pos_split'] as List).isEmpty))) {
        return null;
      }
      if (preview is Map && preview.isNotEmpty) return preview;
      throw const FormatException('Invalid or split sale preview');
    }
    if (data is Map && (data['sq_id'] != null || data['sales_odr_id'] != null)) {
      return data;
    }
    throw const FormatException('Unexpected sold order response');
  }

  int? _minorUnits(dynamic value) {
    final amount = double.tryParse('$value');
    return amount != null && amount.isFinite ? (amount * 100).round() : null;
  }

  Future<void> _syncPaidEdit(
    Map<String, dynamic> order,
    Map<String, dynamic> payload,
    Map processing,
    Map<String, dynamic>? reviewed,
  ) async {
    final id = _safeInt(order['server_id']);
    final invoice = _safeInt(payload['sq_inv_no']);
    final total = _minorUnits(payload['sq_total']);
    final session = AppState.sessionVersion;
    final key = 'paid_edit_attempt_${order['uuid']}';
    final originalRef = processing['sales_odr_branch_inv']?.toString().trim() ?? '';
    final table = _safeInt(processing['rt_id']);
    // Older versions used the same value for a lookup and an actual POST.
    final legacy = jsonEncode([id, invoice, order['payload']]);
    final attempt = 'submitted:$legacy';
    bool current() => session == AppState.sessionVersion &&
        AppState.isLoggedIn && !AppState.isChangingUser;
    Future<void> hold(String message) =>
        _reportOrderRejection(order, payload, {'msg': message});
    bool sameOrder(Map row) =>
        _safeInt(row['sales_odr_id'] ?? row['sq_id']) == id &&
        _safeInt(row['sales_odr_inv_no'] ?? row['sq_inv_no']) == invoice &&
        _minorUnits(row['tot_amount'] ?? row['sales_odr_total'] ?? row['sq_total']) == total;

    // Table and quotation metadata identify an open order before replacement.
    // After conversion those fields may be cleared or reassigned.
    bool matches(Map row) => sameOrder(row) &&
        (row['sq_branch_qt_no'] == null || originalRef.isEmpty ||
            row['sq_branch_qt_no'] == originalRef) &&
        (row['sales_odr_table_id'] == null || table <= 0 ||
            _safeInt(row['sales_odr_table_id']) == table);

    if (id <= 0 || invoice <= 0 || total == null || total <= 0 ||
        _safeInt(order['inv_no']) != invoice ||
        _safeInt(processing['sq_id']) != id ||
        _safeInt(processing['sq_inv_no']) != invoice) {
      return hold('Check the live order ID, invoice and amount before settlement.');
    }

    Future<void> confirm(Map sale, {bool soldReceipt = false, bool accepted = false}) async {
      if (!current()) return;
      final reference = sale['sales_odr_sales_branch_inv']?.toString().trim() ?? '';
      final missingStatus = sale['sales_odr_pos_status'] == null &&
          sale['res_status'] == null && sale['sq_flag'] == null;
      final completed = accepted || (soldReceipt && missingStatus) ||
          _settlementStatus(sale) == 3 || _safeInt(sale['sq_flag']) == 2;
      if (!sameOrder(sale) || reference.isEmpty || reference == '0' || !completed) {
        await _dbHelper.saveSetting(key, attempt);
        final reason = !sameOrder(sale)
            ? 'The live order ID, invoice or total differs from this device.'
            : 'The server has not returned a completed sale receipt.';
        return hold('Order $invoice: $reason No payment was resent.');
      }
      final saved = await _dbHelper.acknowledgeOrderUpload(
        order, serverId: '$id', invNo: '$invoice', branchInv: reference,
        includesPayment: true,
      );
      if (saved) {
        orderSyncIssues.remove(order['uuid']);
        if (Get.isRegistered<OrdersController>()) {
          unawaited(Get.find<OrdersController>().refreshOrdersInBackground());
        }
      }
    }

    final attempted = await _dbHelper.getSetting(key);
    if (!current()) return;
    if (attempted != null && attempted != attempt && attempted != legacy) {
      return hold('Order $invoice changed after a settlement attempt. Review the live sale.');
    }
    final sold = await _soldEdit(payload, invoice);
    if (!current()) return;
    if (sold != null) return confirm(sold, soldReceipt: true);
    if (attempted == attempt) {
      return hold('Settlement was attempted for order $invoice. Verify the sale and payment.');
    }
    final open = await _lookupSettlement(payload, id, invoice, sold: false);
    if (!current()) return;
    if (open == null) return hold('Could not verify live order $invoice.');
    if (_settlementStatus(open) == 3 ||
        _safeInt(open['sales_odr_sales_inv_no']) > 0 ||
        (open['sales_odr_sales_branch_inv'] ?? '').toString().trim().isNotEmpty) {
      return confirm(open);
    }
    final rows = open['sales_order_sub'];
    final items = payload['sale_items'];
    if (rows is! List || items is! List || items.isEmpty ||
        ![0, 1, 2].contains(_settlementStatus(open))) {
      return hold('Live order $invoice has incomplete details or is no longer open.');
    }
    final needsReview = attempted == legacy;
    if (rows.isEmpty || needsReview) {
      if (!matches(open) || _settlementStatus(open) != 1 ||
          originalRef.isEmpty || open['sales_odr_branch_inv'] != originalRef ||
          table <= 0 || _safeInt(open['sales_odr_table_id']) != table ||
          _minorUnits(open['sales_odr_paid']) != 0 ||
          int.tryParse('${open['sales_odr_sales_inv_no']}') != 0 ||
          items.any((item) => item is! Map || _safeInt(item['salesub_prd_id']) <= 0 ||
              _safeInt(item['salesub_unit_id']) <= 0 ||
              (num.tryParse('${item['salesub_qty']}') ?? 0) <= 0 ||
              _safeInt(item['is_deleted']) != 0)) {
        return hold('Empty live items for $invoice. Verify the original order before replacement.');
      }
      if (needsReview && (reviewed == null ||
          reviewed['uuid'] != order['uuid'] ||
          reviewed['local_id'] != order['local_id'] ||
          reviewed['payload'] != order['payload'] ||
          reviewed['updated_at'] != order['updated_at'])) {
        return _reportOrderRejection(order, payload, {
          'msg': 'settings_review_attempt'.tr,
        }, canReviewAttempt: true);
      }
    }
    if (rows.isEmpty) {
      log('SyncService: Verified open order $invoice. Using complete local items.');
    } else if (!_mapSubIds(payload, rows)) {
      return hold('Could not match live items for order $invoice.');
    }

    // A lost response must survive restarts. Clear only on explicit rejection
    // or in the transaction that acknowledges this exact local order.
    await _dbHelper.saveSetting(key, attempt);
    if (!current()) return;
    final response = await _postForSync(ApiEndpoints.updateSalesOrder, data: payload);
    if (!current()) return;
    final data = response.data is String ? jsonDecode(response.data) : response.data;
    final message = data is Map ? data['message'] : null;
    if (response.statusCode == 200 && data is Map) {
      if (message is Map && message['status']?.toString() == '0') {
        await _dbHelper.clearPaidEditAttempt(order['uuid'] as String);
        return _reportOrderRejection(order, payload, message);
      }
      final preview = (message is Map ? message['preview'] : null) ?? data['preview'];
      final accepted = message is Map
          ? message['status']?.toString() == '1'
          : data['success'] == true || _safeInt(data['status']) == 200;
      if (accepted && data['success'] != false && preview is Map &&
          sameOrder(preview) &&
          (preview['sales_odr_sales_branch_inv']?.toString().trim() ?? '').isNotEmpty) {
        return confirm(preview, accepted: true);
      }
    }
    final verified = await _soldEdit(payload, invoice);
    if (verified != null) return confirm(verified, soldReceipt: true);
    return hold('Settlement unconfirmed for $invoice. Verify the sale and payment.');
  }


  Future<void> syncPendingOrders() async {
    if (_switchingOnline || _cart?.isProcessing.value == true) return;
    await _syncPendingOrders();
  }

  Future<void> retryReviewedAttempt(OrderSyncIssue issue, Map<String, dynamic> row) async {
    if (_switchingOnline || _cart?.isProcessing.value == true ||
        !issue.canReviewAttempt || issue.uuid != row['uuid'] ||
        orderSyncIssues[issue.uuid] != issue) return;
    await _syncPendingOrders(reviewed: row);
  }

  Future<void> _syncPendingOrders({Map<String, dynamic>? reviewed}) async {
    if (!AppState.isLoggedIn || AppState.isChangingUser) {
      log('SyncService: Live order sync skipped (no stable login session).');
      return;
    }
    if (DeviceConfig.isLocal && DeviceConfig.role == DeviceRole.client) {
      log('SyncService: Live order sync skipped (local client; upload runs on host).');
      return;
    }
    if (LocalHubOrderService.instance.isCancelling) {
      log('SyncService: Skipping upload during host cancellation.');
      return;
    }
    if (isSyncing.value) {
      log('SyncService: Live order sync skipped (another sync is running).');
      return;
    }
    isSyncing.value = true;
    uploadPaused.value = false;
    try {
      final session = AppState.sessionVersion;
      final syncKey = _liveSyncKey;
      // ── PASS 1: create on server in PLACEMENT order (decides SO numbers) ──
      final all = await _dbHelper.getUnsyncedOrders();
      log('SyncService: Live order sync found ${all.length} pending local orders.');
      for (final order in all) {
        log(
          'SyncService: Live order queued uuid=${order['uuid']} '
          'reference=${order['branch_inv']} invoice=${order['inv_no']} '
          'serverId=${order['server_id']} status=${order['status']}.',
        );
      }
      final pendingIds = all.map((order) => order['uuid']).toSet();
      orderSyncIssues.removeWhere((uuid, _) => !pendingIds.contains(uuid));
      final byPlaced = List<Map<String, dynamic>>.from(all)
        ..sort((a, b) {
          final c = _createdKey(a).compareTo(_createdKey(b));
          if (c != 0) return c;
          return (_toInt(a['local_id'])).compareTo(_toInt(b['local_id']));
        });

      void report(String stage, int done, int total) {
        orderProgress.value = (stage: stage, done: done, total: total);
      }

      final attempted = <String>{};
      var checked = 0;
      for (final o in byPlaced) {
        report('orders_prepare', checked++, byPlaced.length);
        final sid = o['server_id']?.toString() ?? '';
        if (sid.isNotEmpty && !sid.startsWith('ORD-')) continue;
        final uuid = o['uuid'].toString();

        if (_needsTwoStep(o)) {
          try {
            final saved = await _dbHelper.getSetting('sync_step1_$uuid');
            if ((saved == null || saved.isEmpty) &&
                await _runStep1(o, o['create_payload'].toString()) == null) {
              attempted.add(uuid);
            }
          } catch (error) {
            attempted.add(uuid);
            await _reportUploadFailure(o, error);
          }
        } else {
          attempted.add(uuid);
          await _syncOrder(o, reviewed: reviewed);
        }
      }

      if (checked > 0) report('orders_prepare', checked, byPlaced.length);

      // Settle or edit in last-touched order to preserve invoice numbering.
      final remaining = await _dbHelper.getUnsyncedOrders();
      final toFinish = remaining
          .where((o) => !attempted.contains(o['uuid']))
          .length;
      var finished = 0;
      for (final o in remaining) {
        if (attempted.contains(o['uuid'])) continue;
        report('orders_finish', finished++, toFinish);
        await _syncOrder(o, reviewed: reviewed);
      }

      if (finished > 0) report('orders_finish', finished, toFinish);
      final unsyncedPayments = await _dbHelper.getUnsyncedPayments();
      var paid = 0;
      for (final p in unsyncedPayments) {
        report('orders_payments', paid++, unsyncedPayments.length);
        await _syncPayment(p);
      }
      if (paid > 0) report('orders_payments', paid, unsyncedPayments.length);
      final pendingOrders = await _dbHelper.getUnsyncedOrdersCount();
      final pendingPayments = await _dbHelper.getUnsyncedPaymentsCount();
      // Idle polling, downloads and partial uploads must not advance the time.
      if ((all.isNotEmpty || remaining.isNotEmpty || unsyncedPayments.isNotEmpty) &&
          pendingOrders == 0 && pendingPayments == 0) {
        await _recordLiveSync(session, syncKey);
      }
      report('orders_cleanup', 0, 0);
      log(
        'SyncService: Live order sync finished with $pendingOrders orders '
        'and $pendingPayments payments still pending.',
      );
      try {
        await _dbHelper.clearAcknowledgedOrderBackups();
      } catch (error, stackTrace) {
        log('Order backup cleanup failed', error: error, stackTrace: stackTrace);
      }
      if (AppState.sessionVersion == session &&
          (all.isNotEmpty || remaining.isNotEmpty || unsyncedPayments.isNotEmpty)) {
        await _cleanPaidHistory(force: true);
      }
      try {
        if (!_switchingOnline) await fillMissingProductUnits();
      } catch (e) {
        log("$e");
      }
    } on _SyncNetworkPause catch (failure) {
      _pauseUpload(failure);
    } catch (e) {
      log("SyncService Error: $e");
    } finally {
      orderProgress.value = null;
      isSyncing.value = false;
    }
  }

  Future<void> _reportUploadFailure(
    Map<String, dynamic> order,
    Object error,
  ) async {
    if (error is _SyncNetworkPause) throw error;
    final status = error is DioException ? error.response?.statusCode : null;
    final details = error is DioException
        ? status == null ? error.type.name : 'HTTP $status'
        : error.runtimeType.toString();
    log("SyncService: Upload failed for ${order['uuid']} ($details)");
    final reason = status != null
        ? 'The live server returned HTTP $status during upload.'
        : error is DioException
            ? 'The live upload request failed ($details).'
            : 'The queued order could not be uploaded ($details).';
    await _reportOrderRejection(order, const {}, {'msg': reason});
  }

  Future<void> _reportOrderRejection(
    Map<String, dynamic> order,
    Map<String, dynamic> payload,
    Map message, {
    bool creating = false,
    bool canReviewAttempt = false,
  }) async {
    final uuid = order['uuid'] as String;
    final reference = [order['branch_inv'], order['inv_no'], uuid]
        .map((value) => value?.toString().trim() ?? '')
        .firstWhere((value) =>
            value.isNotEmpty && value != '0' && value != 'LOCAL');
    final table = payload['res_table'];
    final tableName = (table is Map ? table['rt_name'] : null) ??
        payload['table_name'] ?? '';
    final reason = message['msg']?.toString() ?? 'The server rejected the order.';
    final seats = _safeInt(payload['no_seats']);
    final seatRejected = RegExp(
      r'\bseats?\s+(?:not\s+available|unavailable)\b',
      caseSensitive: false,
    ).hasMatch(reason);
    orderSyncIssues[uuid] = (
      uuid: uuid,
      reference: reference,
      table: tableName.toString().trim(),
      seats: seats,
      canReviewAttempt: canReviewAttempt,
      canChangeTable: creating && seatRejected && seats > 0 &&
          _safeInt(payload['pos_odr_type']) == OrderType.dineIn.id &&
          table is Map && _safeInt(table['rt_id']) > 0,
      reason: reason,
    );

    if (reason.toLowerCase().contains('seat') &&
        Get.isRegistered<TablesController>()) {
      try {
        await Get.find<TablesController>().fetchTables(silent: true);
      } catch (error) {
        log('SyncService: table refresh failed after order rejection', error: error);
      }
    }
  }

  /// Corrects the table on the pending upload. The saved receipt and payment
  /// stay intact, and both stages use the same table for offline KOT-first sales.
  Future<void> changePaidOrderSyncTable(
    OrderSyncIssue issue,
    Map<String, dynamic> order,
    AreaModel area,
    TableModel table,
  ) async {
    if (_switchingOnline || _cart?.isProcessing.value == true ||
        !AppState.isLoggedIn || AppState.isChangingUser || isSyncing.value ||
        (DeviceConfig.isLocal && DeviceConfig.role == DeviceRole.client) ||
        _inFlight.contains(issue.uuid) ||
        orderSyncIssues[issue.uuid] != issue || !issue.canChangeTable) {
      throw StateError('The order changed or sync is busy. Reopen the issue and try again.');
    }
    isSyncing.value = true;
    try {
      final serverId = order['server_id']?.toString() ?? '';
      final savedStep = await _dbHelper.getSetting('sync_step1_${issue.uuid}');
      if ((serverId.isNotEmpty && !serverId.startsWith('ORD-')) ||
          (savedStep?.isNotEmpty ?? false) ||
          await _dbHelper.isRecoveredOrderHeld(issue.uuid)) {
        throw StateError('This upload requires reconciliation on the server.');
      }

      String reassign(String encoded) {
        final payload = Map<String, dynamic>.from(jsonDecode(encoded));
        final original = Map<String, dynamic>.from(payload['res_table'] as Map);
        final seats = _safeInt(payload['no_seats']);
        if (table.id == _safeInt(original['rt_id']) ||
            seats <= 0 || seats > table.availableSeatCount ||
            area.priceGroupID != _safeInt(original['prcgrp_id'])) {
          throw StateError('Choose another table with enough seats in the same price group.');
        }
        payload['table_name'] = table.name;
        payload['res_table'] = {
          ...original,
          'rt_id': table.id,
          'rt_area_id': area.id,
          'rt_name': table.name,
          'rt_seat_count': seats,
          'rt_avl_seat': seats,
          if (original.containsKey('processing_table')) 'processing_table': [],
        };
        return jsonEncode(payload);
      }

      final create = order['create_payload'] as String?;
      final db = await _dbHelper.database;
      final updated = await db.update(
        'orders',
        {
          'payload': reassign(order['payload'] as String),
          if (create != null && create.isNotEmpty) 'create_payload': reassign(create),
        },
        where: 'uuid = ? AND local_id = ? AND is_synced = 0 '
            "AND COALESCE(status, '') = ? AND COALESCE(server_id, '') = ? "
            "AND payload = ? AND COALESCE(create_payload, '') = ? "
            "AND COALESCE(updated_at, '') = ?",
        whereArgs: [
          issue.uuid,
          order['local_id'],
          order['status'] ?? '',
          serverId,
          order['payload'] as String,
          create ?? '',
          order['updated_at'] ?? '',
        ],
      );
      if (updated == 0) throw StateError('The order changed. Reopen the sync issue.');
      orderSyncIssues[issue.uuid] = (
        uuid: issue.uuid,
        reference: issue.reference,
        table: table.name,
        seats: issue.seats,
        canReviewAttempt: false,
        canChangeTable: false,
        reason: 'Table updated. Upload is pending.',
      );
    } finally {
      isSyncing.value = false;
    }
    await syncPendingOrders();
  }

  int _safeInt(dynamic value) {
    if (value == null) return 0;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? 0;
    return 0;
  }

  Future<void> _fetchAddonsPaginated(DatabaseHelper staging, int userId) =>
      downloadMasterPages(
        staging,
        ApiEndpoints.getProductUnitsAndAddons,
        'bulk_product_units',
        (path, {required data}) => _apiService.postForMasterSync(
          path,
          data: {'usr_id': userId, ...data},
          options: Options(
            sendTimeout: const Duration(minutes: 2),
            receiveTimeout: const Duration(minutes: 2),
          ),
        ),
        (page, _) => staging.insertBulkProductUnits(page),
      );

  /// Clears the current cart and table selection to ensure new master data
  /// doesn't conflict with existing session state.
  void _clearCartState() {
    try {
      if (Get.isRegistered<CartController>()) {
        final cart = Get.find<CartController>();
        cart.stopEditing(); // clears editing state + cart + table selection
        log("SyncService: Cart and table selection cleared for Master Sync.");
      }
    } catch (e) {
      log("SyncService: Error clearing cart state: $e");
    }
  }

  Future<void> _archiveOrderDays() async {
    if (_archivingOrders || AppState.isChangingUser) return;
    _archivingOrders = true;
    try {
      await _cleanPaidHistory();
      final openingMinutes = GetStorage().read<int>('opening_time_minutes') ?? 0;
      await _dbHelper.archiveCompletedOrderDays(
        openingMinutes: openingMinutes,
        now: DateTime.now(),
        debugFiveMinuteWindows: kDebugMode,
      );
    } catch (error, stackTrace) {
      log('Daily order archive failed', error: error, stackTrace: stackTrace);
    } finally {
      _archivingOrders = false;
    }
  }

  Future<void> _backupLocalData({bool force = false}) async {
    try {
      await _dbHelper.backupLocalDatabase(force: force);
    } catch (error, stackTrace) {
      log('Local database backup failed', error: error, stackTrace: stackTrace);
    }
  }

  Future<void> runMasterSync(Future<void> Function() download) async {
    if (!AppState.isLoggedIn || AppState.isChangingUser) {
      throw StateError('Sign in before syncing master data');
    }
    if (_switchingOnline || isMasterSyncing.value) {
      throw StateError('Mode change or master sync is already running');
    }

    final userId = AppState.userId;
    final token = AppState.token;
    isMasterSyncing.value = true;
    try {
      await _backupLocalData(force: true);
      await AppState.markMasterSyncPending();
      await download();
      if (!AppState.isLoggedIn ||
          AppState.userId != userId ||
          AppState.token != token) {
        throw StateError('Session changed during master sync');
      }
      await AppState.markMasterSyncComplete(userId);
      if (Get.isRegistered<CartController>()) {
        await Get.find<CartController>().loadCaptains();
      }
    } finally {
      isMasterSyncing.value = false;
    }
  }

  Future<void> syncMasterData() async {
    await runMasterSync(_downloadMasterCatalog);
    masterSyncProgress.value = 1.0;
  }

  Future<void> refreshMasterCatalog(
    Future<void> Function(DatabaseHelper staging) download, {
    required bool fullRefresh,
    bool userOnly = false,
    bool Function()? isCancelled,
  }) async {
    final userId = AppState.userId;
    final token = AppState.token;
    void checkSession() {
      if ((isCancelled?.call() ?? false) ||
          !AppState.isLoggedIn ||
          AppState.userId != userId ||
          AppState.token != token) {
        throw StateError('Session changed or master sync was cancelled');
      }
    }

    await _dbHelper.replaceMasterCatalog(
      download,
      fullRefresh: fullRefresh,
      userOnly: userOnly,
      checkSession: checkSession,
    );
    checkSession();
    masterCatalogRevision.value++;
    if (Get.isRegistered<DashboardController>()) {
      await Get.find<DashboardController>().fetchFavorites();
      checkSession();
    }
    final upiId = await _dbHelper.getSetting('as_upi_id');
    final upiEnabled = await _dbHelper.getSetting('as_upi_enable');
    checkSession();
    final storage = GetStorage();
    if (upiId != null) await storage.write('as_upi_id', upiId);
    if (upiEnabled != null) {
      await storage.write('as_upi_enable', int.tryParse(upiEnabled) ?? 0);
    }
  }

  static String _masterSyncScope() {
    final account = jsonEncode([
      AppState.serverUrl,
      AppState.companyCode,
      AppState.branchName,
      AppState.userId,
    ]);
    return '$account\n';
  }

  static Future<String> _readMasterSyncTime(String key, String scope) async {
    final saved = AppState.isLoggedIn
        ? await DatabaseHelper.instance.getSetting(key)
        : null;
    return saved != null && saved.startsWith(scope)
        ? saved.substring(scope.length)
        : '';
  }

  static String? _responseSyncTime(Response response) {
    final value = response.data['sync_time'];
    if (value is num || (value is String && value.trim().isNotEmpty)) {
      return value.toString();
    }
    return null;
  }

  static String? _productSyncTime(Response response) {
    final cursor = _responseSyncTime(response)?.trim();
    if (cursor != null && cursor != '0') return cursor;
    BigInt? timestamp(Object? value) {
      final parsed = BigInt.tryParse(value?.toString() ?? '');
      return parsed != null && parsed > BigInt.zero ? parsed : null;
    }

    final server = timestamp(response.data['server_sync_time']);
    if (server != null) return server.toString();
    BigInt? latest;
    for (final row in masterRows(response)) {
      final time = timestamp(row['server_sync_time']);
      if (time != null && (latest == null || time > latest)) latest = time;
    }
    return latest?.toString();
  }

  static Future<Response> downloadMasterProductList(
    DatabaseHelper staging,
    Map<String, dynamic> request,
    Future<Response> Function(String, {required Map<String, dynamic> data})
    post,
  ) async {
    final scope = jsonEncode([
      AppState.serverUrl, AppState.companyCode, AppState.branchId,
      AppState.branchName, request['usr_id'], request['price_group_id'],
      request['category_id'], request['fav_id'],
    ]);
    final key = '${DatabaseHelper.productSyncCheckpointPrefix}$scope';
    final saved = await DatabaseHelper.instance.getSetting(key);
    var previous = '';
    final previousIds = <String>{};
    if (saved != null) {
      try {
        final state = jsonDecode(saved);
        if (state is Map && state['time'] is String && state['ids'] is List) {
          previous = state['time'];
          previousIds.addAll((state['ids'] as List).map((id) => id.toString()));
        }
      } on FormatException {
        // A malformed checkpoint requires a full list.
      }
    }

    Future<Response> fetch(String time) => post(
      ApiEndpoints.getProducts,
      data: {...request, 'sync_time': time},
    );
    Set<String> ids(Response response) => masterRows(response)
        .map((row) => row['prd_id'].toString()).toSet();

    final label = 'pg=${request['price_group_id']} category=${request['category_id']} '
        'favorite=${request['fav_id']}';
    if (kDebugMode && previous.isEmpty) {
      log('[MASTER SYNC] No saved product timestamp for $label');
    }
    final started = DateTime.now();
    var response = await fetch(previous);
    final firstTime = _productSyncTime(response);
    var currentIds = ids(response);
    // A delta alone cannot distinguish unchanged IDs from removed products.
    if (previous.isNotEmpty && !currentIds.containsAll(previousIds)) {
      if (kDebugMode) {
        log('[MASTER SYNC] Full list verification for $label (missing IDs)');
      }
      response = await fetch('');
      currentIds = ids(response);
    }
    final serverTime = _productSyncTime(response) ?? firstTime;
    // Use the POS timestamp format at request start if the API omits its cursor.
    final time = serverTime ?? (previous.isNotEmpty
        ? previous
        : "${DateFormat('yyMMddHHmmssSSS', 'en_US').format(started)}000");
    if (kDebugMode) {
      final source = serverTime != null ? 'server' : previous.isEmpty ? 'device' : 'previous';
      log('[MASTER SYNC] Staging $label sync_time=$time source=$source');
    }
    await staging.saveSetting(key, jsonEncode({
      'time': time, 'ids': currentIds.toList(),
    }));
    return response;
  }

  static Future<void> downloadMasterPages(
    DatabaseHelper staging,
    String path,
    String? table,
    Future<Response> Function(String, {required Map<String, dynamic> data})
    post,
    Future<void> Function(List<dynamic> page, int partNo) applyPage, {
    void Function(int partNo)? onPage,
    bool requireServerCheckpoint = false,
  }) async {
    const limit = 1000;
    final key = 'master_sync_time:$path';
    final accountScope = _masterSyncScope();
    final scope = requireServerCheckpoint
        ? 'server-category-v2:$accountScope'
        : accountScope;
    final previous = await _readMasterSyncTime(key, scope);
    if (previous.isNotEmpty && table != null) {
      await staging.seedMasterTable(table);
    }

    // Fall back to the start of the fetch so changes made during paging can
    // be requested again on the next run.
    final startedAt = DateTime.now().toUtc().toIso8601String();
    String? serverTime;
    BigInt? latestCategoryTime;
    for (var partNo = 0; ; partNo++) {
      onPage?.call(partNo);
      final response = await post(
        path,
        data: {'part_no': partNo, 'limit': limit, 'sync_time': previous},
      );
      final page = masterRows(response);
      serverTime = _responseSyncTime(response) ?? serverTime;
      if (requireServerCheckpoint) {
        for (final row in page) {
          final value = row['server_sync_time'];
          final time = BigInt.tryParse(value?.toString() ?? '');
          if (time != null &&
              time > BigInt.zero &&
              (latestCategoryTime == null || time > latestCategoryTime)) {
            latestCategoryTime = time;
          }
        }
      }

      if (page.isNotEmpty) await applyPage(page, partNo);
      if (page.length < limit) {
        // Settings publish in the same transaction as the staged catalog.
        final checkpoint = serverTime ??
            latestCategoryTime?.toString() ??
            (requireServerCheckpoint ? '' : startedAt);
        await staging.saveSetting(key, '$scope$checkpoint');
        return;
      }
    }
  }

  static Future<void> downloadMasterCategories(
    DatabaseHelper staging,
    Future<Response> Function(String, {required Map<String, dynamic> data})
    post,
  ) {
    final sortOrders = <String, int>{};
    var nextSortOrder = 0;
    return downloadMasterPages(
      staging,
      ApiEndpoints.downloadCategories,
      'categories',
      post,
      (page, partNo) async {
        if (partNo == 0) {
          for (final category in await staging.getCategories()) {
            final sortOrder = category['sort_order'] as int? ?? 0;
            sortOrders[category['id'] as String] = sortOrder;
            if (sortOrder >= nextSortOrder) nextSortOrder = sortOrder + 1;
          }
        }
        final categories = page.map((row) {
          final id = (row['cat_id'] ?? '').toString().trim();
          return <String, dynamic>{
            'id': id,
            'name': (row['cat_name'] ?? '').toString(),
            'cat_pos': (row['cat_pos'] ?? '').toString(),
            'token_printer_id': row['cat_token_printer'] is num
                ? (row['cat_token_printer'] as num).toInt()
                : int.tryParse(row['cat_token_printer']?.toString() ?? '') ?? 0,
            'sort_order': sortOrders.putIfAbsent(id, () => nextSortOrder++),
          };
        }).toList();
        await staging.insertCategories(categories);
      },
      requireServerCheckpoint: true,
    );
  }

  static Future<void> downloadMasterCustomers(
    DatabaseHelper staging,
    Future<Response> Function(String, {required Map<String, dynamic> data})
    post, {
    bool replaceCustomers = false,
  }) => downloadMasterPages(
    staging,
    ApiEndpoints.downloadCustomers,
    replaceCustomers ? 'customers' : null,
    post,
    (page, _) => staging.insertCustomers(page.cast<Map<String, dynamic>>()),
  );

  static List<dynamic> masterRows(Response response) {
    final body = response.data as Map;
    if (!body.containsKey('data')) {
      throw StateError(
        'Missing catalog data from ${response.requestOptions.path}',
      );
    }
    return body['data'] as List<dynamic>? ?? [];
  }

  Future<void> _downloadMasterCatalog() => refreshMasterCatalog((staging) async {
      _clearCartState();
      masterSyncProgress.value = 0.0;
      log("SyncService: Starting manual master data sync...");
      final int userId = int.tryParse(AppState.userId) ?? 0;

      final (_, _, apiResults) = await (
        downloadMasterCategories(staging, _apiService.postForMasterSync),
        downloadMasterCustomers(staging, _apiService.postForMasterSync),
        Future.wait([
          _apiService.postForMasterSync(
            ApiEndpoints.getTables,
            data: {"usr_id": userId},
          ),
          _apiService.postForMasterSync(
            ApiEndpoints.listFavorites,
            data: {"usr_id": userId},
          ),
          _apiService.postForMasterSync(
            ApiEndpoints.getVatType,
            data: {"part_no": 0, "limit": 500, "sync_time": ""},
          ),
          _apiService.postForMasterSync(
            ApiEndpoints.getBranchCashAccounts,
            data: {"usr_id": userId},
          ),
          _apiService.postForMasterSync(
            ApiEndpoints.getBranchBankAccounts,
            data: {"usr_id": userId},
          ),
          _apiService.postForMasterSync(
            ApiEndpoints.getCaptains,
            data: {"usr_id": userId},
          ),
          _apiService.postForMasterSync(
            ApiEndpoints.getUpiSettings,
            data: {"usr_id": userId},
          ),
          _apiService.postForMasterSync(
            ApiEndpoints.downloadUnits,
            data: {"part_no": 0, "limit": "", "sync_time": ""},
          ),
          _apiService.postForMasterSync(
            ApiEndpoints.downloadStockUnitRates,
            data: {"part_no": 0, "limit": "", "sync_time": ""},
          ),
        ]),
      ).wait;

      masterSyncProgress.value = 0.1;

      final tablesResponse = apiResults[0];
      final favoritesResponse = apiResults[1];
      final vatResponse = apiResults[2];
      final cashAccResponse = apiResults[3];
      final bankAccResponse = apiResults[4];
      final captainsResponse = apiResults[5];
      final upiResponse = apiResults[6];

      // Save UPI Settings
      if (upiResponse.statusCode == 200) {
        var upiData = upiResponse.data['data'];
        if (upiData is List && upiData.isNotEmpty) {
          upiData = upiData.first;
        }
        if (upiData != null && upiData is Map) {
          int upiEnable = 0;
          if (upiData['as_upi_enable'] is int) {
            upiEnable = upiData['as_upi_enable'];
          } else if (upiData['as_upi_enable'] != null) {
            upiEnable = int.tryParse(upiData['as_upi_enable'].toString()) ?? 0;
          }
          final upiId = upiData['as_upi_id']?.toString() ?? '';

          await staging.saveSetting('as_upi_enable', upiEnable.toString());
          await staging.saveSetting('as_upi_id', upiId);

          log("SyncService: Saved UPI Settings: Enable=$upiEnable, ID=$upiId");
        }
      }

      // Save VAT type
      if (vatResponse.statusCode == 200) {
        final data = vatResponse.data['data'];
        if (data != null && data['vat_type'] != null) {
          await staging.saveSetting('vat_type', data['vat_type'].toString());
        }
      }

      // Save Cash & Bank Accounts
      if (cashAccResponse.statusCode == 200) {
        final List<dynamic> data = cashAccResponse.data['data'] ?? [];
        await staging.insertLedgers(
          data.cast<Map<String, dynamic>>(),
          'cash',
        );
        log("SyncService: Cached ${data.length} cash accounts.");
      }
      if (bankAccResponse.statusCode == 200) {
        final List<dynamic> data = bankAccResponse.data['data'] ?? [];
        await staging.insertLedgers(
          data.cast<Map<String, dynamic>>(),
          'bank',
        );
        log("SyncService: Cached ${data.length} bank accounts.");
      }

      // Save Captains
      if (captainsResponse.statusCode == 200) {
        final captainsData = masterRows(captainsResponse);
        await staging.insertCaptains(
          captainsData.cast<Map<String, dynamic>>(),
        );
        log("SyncService: Cached ${captainsData.length} captains.");
      }

      final categoriesList = await staging.getCategories();

      // 4. Process Tables & Areas
      Set<int> priceGroupIds = {0};
      List<dynamic> areasData = [];
      if (tablesResponse.statusCode == 200) {
        areasData = tablesResponse.data['data'] ?? [];
        for (var area in areasData) {
          final int pgId = (area['ra_prcgrp_id'] as num? ?? 0).toInt();
          priceGroupIds.add(pgId);
        }
      }

      // 5. Process Favorites
      final List<Map<String, dynamic>> favoritesData = [];
      if (favoritesResponse.statusCode == 200) {
        final List<dynamic> favData = favoritesResponse.data['data'] ?? [];
        for (var json in favData) {
          final dynamic fId = json['fav_id'] ?? json['favp_id'] ?? json['id'];
          if (fId != null) {
            favoritesData.add({
              'id': fId,
              'name':
                  json['fav_name'] ?? json['favp_name'] ?? json['name'] ?? '',
              'image':
                  json['fav_img_url'] ??
                  json['favp_img_url'] ??
                  json['image'] ??
                  '',
            });
          }
        }
      }

      // Store basic master data
      await Future.wait([
        staging.insertAreas(areasData.cast<Map<String, dynamic>>()),
        staging.insertFavorites(favoritesData),
      ]);

      masterSyncProgress.value = 0.2;

      final unitsData = masterRows(apiResults[7]);
      await staging.insertUnits(unitsData);

      final posCategories = categoriesList
          .where((c) => c['cat_pos'] == "1")
          .toList();

      // 7. Sync Products
      await _syncProductsInParallel(
        staging,
        priceGroupIds,
        posCategories,
        favoritesData,
      );

      final ratesData = masterRows(apiResults[8]);
      await staging.insertStockUnitRates(ratesData);

      masterSyncProgress.value = 0.9;
      await _fetchAddonsPaginated(staging, userId);

    }, fullRefresh: false);

  Future<void> _syncProductsInParallel(
    DatabaseHelper staging,
    Set<int> priceGroupIds,
    List<Map<String, dynamic>> posCategories,
    List<Map<String, dynamic>> favorites,
  ) async {
    final pgList = priceGroupIds.toList();
    int totalToSync =
        pgList.length * (1 + posCategories.length + favorites.length);
    int syncedSoFar = 0;

    const pgChunkSize = 2;
    for (int i = 0; i < pgList.length; i += pgChunkSize) {
      final pgChunk = pgList.sublist(
        i,
        (i + pgChunkSize > pgList.length) ? pgList.length : i + pgChunkSize,
      );

      await Future.wait(
        pgChunk.map((pgId) async {
          await _fetchAndInsertProducts(staging, pgId: pgId);
          syncedSoFar++;
          _updateMasterProgress(syncedSoFar, totalToSync);

          // Categories
          const catChunkSize = 5;
          for (int j = 0; j < posCategories.length; j += catChunkSize) {
            final catChunk = posCategories.sublist(
              j,
              (j + catChunkSize > posCategories.length)
                  ? posCategories.length
                  : j + catChunkSize,
            );
            await Future.wait(
              catChunk.map((cat) async {
                final catId = cat['id'] as String;
                await _fetchAndInsertProducts(staging, 
                  pgId: pgId,
                  catId: catId,
                  forceCatId: catId,
                );
                syncedSoFar++;
                _updateMasterProgress(syncedSoFar, totalToSync);
              }),
            );
          }

          // Favorites
          for (var fav in favorites) {
            final dynamic fId = fav['id'] ?? fav['fav_id'] ?? fav['favp_id'];
            final int favId = fId is int
                ? fId
                : int.tryParse(fId.toString()) ?? 0;
            if (favId > 0) {
              await _fetchAndInsertProducts(staging, pgId: pgId, favId: favId);
            }
            syncedSoFar++;
            _updateMasterProgress(syncedSoFar, totalToSync);
          }
        }),
      );
    }
  }

  void _updateMasterProgress(int current, int total) {
    if (total > 0) {
      masterSyncProgress.value = 0.2 + (0.6 * current / total);
    }
  }

  // Add to SyncService
  Future<void> fillMissingProductUnits() async {
    final missingIds = await _dbHelper.getProductIdsMissingBulkUnits();
    if (missingIds.isEmpty) {
      log("SyncService: No missing product units, nothing to fill.");
      return;
    }
    log(
      "SyncService: ${missingIds.length} products missing unit data, fetching...",
    );

    final int userId = int.tryParse(AppState.userId) ?? 0;
    const chunkSize = 50;

    for (int i = 0; i < missingIds.length; i += chunkSize) {
      final chunk = missingIds.sublist(
        i,
        (i + chunkSize > missingIds.length) ? missingIds.length : i + chunkSize,
      );
      try {
        final response = await _postForSync(
          ApiEndpoints.getProductUnitsAndAddons,
          data: {
            "usr_id": userId,
            "prd_ids":
                chunk, // adjust param name to match your actual endpoint contract
            "limit": chunkSize,
            "sync_time": "",
          },
        );
        if (response.statusCode == 200) {
          final List<dynamic> pageData = response.data['data'] ?? [];
          if (pageData.isNotEmpty) {
            await _dbHelper.insertBulkProductUnits(pageData);
            log("SyncService: Filled ${pageData.length} missing unit records.");
          }
        }
      } on _SyncNetworkPause {
        // Optional catalog refresh must not mark completed uploads as failed.
        return;
      } catch (e) {
        log("SyncService: fillMissingProductUnits chunk failed: $e");
      }
    }
  }

  Future<void> _fetchAndInsertProducts(DatabaseHelper staging, {
    required int pgId,
    String? catId,
    String? forceCatId,
    int? favId,
  }) async {
    final requestData = <String, dynamic>{
      "usr_id": int.tryParse(AppState.userId) ?? 0,
      "price_group_id": pgId,
      "keyword": "",
    };
    if (catId != null) requestData["category_id"] = int.tryParse(catId) ?? 0;
    if (favId != null) requestData["fav_id"] = favId;
    log("_fetchAndInsertProducts called: pgId=$pgId catId=$catId favId=$favId");
    final res = await downloadMasterProductList(
      staging,
      requestData,
      _apiService.postForMasterSync,
    );

    final rawData = masterRows(res);
    if (rawData.isEmpty) return;

    final String baseUrl = res.data['url']?.toString() ?? "";

    final List<Map<String, dynamic>> products = [];
    final List<String> favoriteProductIds = [];
    final List<Map<String, dynamic>> basicUnits = [];

    for (int i = 0; i < rawData.length; i++) {
      final json = rawData[i];
      final String prdId = (json['prd_id'] ?? '').toString();

      String imgUrl = json['prd_img_url']?.toString() ?? '';
      if (imgUrl.isNotEmpty &&
          baseUrl.isNotEmpty &&
          !imgUrl.startsWith('http')) {
        imgUrl = baseUrl + imgUrl;
      }

      products.add({
        'id': prdId,
        'price_group_id': pgId,
        'name': (json['prd_name'] ?? '').toString(),
        'category_id':
            forceCatId ?? (json['prd_cat_id'] ?? '').toString().trim(),
        'price': (json['sale_rate'] as num? ?? 0.0).toDouble(),
        'prd_tax': (json['prd_tax'] as num? ?? 0.0).toDouble(),
        'image': imgUrl,
        'unit_display': (json['unit_display'] ?? '').toString(),
        'tax_cat_id': (json['prd_tax_cat_id'] as num? ?? 0).toInt(),
        'tax_per': (json['tax_per'] as num? ?? 0.0).toDouble(),
        'is_veg': int.tryParse(json['prd_is_veg']?.toString() ?? "0") ?? 0,
        'sort_order': i,
      });

      final double saleRate = (json['sale_rate'] as num? ?? 0.0).toDouble();
      final String unitDisplay = (json['unit_display'] ?? '').toString();
      basicUnits.add({
        'prd_id': prdId,
        'price_group_id': pgId,
        'unit_id': 0,
        'unit_name': unitDisplay.isNotEmpty ? unitDisplay : 'Unit',
        'unit_display': unitDisplay.isNotEmpty ? unitDisplay : 'Unit',
        'rate': saleRate,
        'unit_base_qty': 1.0,
        'exist_addons': '[]',
      });

      if (favId != null) {
        favoriteProductIds.add(prdId);
      }
    }

    await staging.insertProducts(products, insertMissing: favId != null);

    if (basicUnits.isNotEmpty) {
      await staging.insertBasicProductUnits(basicUnits);
      log("basicUnits built: ${basicUnits.length} rows for pgId=$pgId");
    }

    if (favId != null && favoriteProductIds.isNotEmpty) {
      await staging.insertFavoriteProducts(favId, pgId, favoriteProductIds);
    }
  }

  bool _needsTwoStep(Map<String, dynamic> order) {
    try {
      final createStr = order['create_payload']?.toString();
      if (createStr == null || createStr.isEmpty) return false;
      final sid = order['server_id']?.toString();
      if (sid != null && sid.isNotEmpty && !sid.startsWith('ORD-'))
        return false; // already on server
      final payload = jsonDecode(order['payload'] as String);
      if (_safeInt(payload['res_status']) != 3) return false; // not settled
      final c = jsonDecode(createStr) as Map<String, dynamic>;
      final createAlreadySettled =
          _safeInt(c['res_status']) == 3 || _safeInt(c['sale_pay_type']) != 0;
      return !createAlreadySettled;
    } catch (_) {
      return false;
    }
  }

  Future<void> _syncTwoStep(
    Map<String, dynamic> order,
    Map<String, dynamic> settle,
    String createStr,
    String? savedStep1,
  ) async {
    final String uuid = order['uuid'];
    Map<String, dynamic> step1;

    // ── STEP 1: add_sales_order (skipped on retry if already done) ──
    if (savedStep1 != null && savedStep1.isNotEmpty) {
      step1 = Map<String, dynamic>.from(jsonDecode(savedStep1));
    } else {
      final s = await _runStep1(order, createStr);
      if (s == null) return;
      step1 = s;
    }

    // ── STEP 2: update_sales_order (settle) ──
    final int sqId = int.tryParse(step1['sq_id'].toString()) ?? 0;
    final int sqInv = int.tryParse(step1['inv_no'].toString()) ?? 0;
    if (sqId == 0 || sqInv == 0) {
      await _reportOrderRejection(order, settle, const {
        'msg': 'The live server assigned an incomplete order reference. '
            'The order is still pending settlement.',
      });
      return;
    }

    // Map server sub ids onto the settle items: prd | is_addon | parent prd
    final List subs = (step1['subs'] as List?) ?? [];
    final Map<String, List<int>> pool = {};
    for (final s in subs) {
      final key =
          '${s['sales_ord_sub_prod_id']}|${s['sales_odr_sub_is_addon']}|${s['sales_odr_sub_addon_parent_prd_id'] ?? 0}';
      pool.putIfAbsent(key, () => []).add(_toInt(s['sales_ord_sub_id']));
    }

    final List<Map<String, dynamic>> items = [];
    for (final raw in (settle['sale_items'] as List)) {
      final si = Map<String, dynamic>.from(raw);
      final key =
          '${si['salesub_prd_id']}|${si['is_addon'] ?? 0}|${si['addon_parent_prd_id'] ?? 0}';
      final ids = pool[key];
      si['sales_ord_sub_id'] = (ids != null && ids.isNotEmpty)
          ? ids.removeAt(0)
          : "";
      si['is_edited'] = false;
      si['oldqty'] = si['salesub_qty'];
      si['is_deleted'] = 0;
      items.add(si);
    }

    final rt = Map<String, dynamic>.from(settle['res_table'] ?? {});
    rt['processing_table'] = [
      {
        "rt_id": rt['rt_id'],
        "rt_area_id": rt['rt_area_id'],
        "rt_name": rt['rt_name'],
        "rt_seat_count": rt['rt_seat_count'],
        "rt_status": 1,
        "prcgrp_id": rt['prcgrp_id'],
        "sq_id": sqId,
        "sq_inv_no": sqInv,
        "sales_odr_branch_inv": step1['so_branch'],
        "total_amount": settle['sq_total'],
      },
    ];

    final body = {
      ...settle,
      'sale_items': items,
      'res_table': rt,
      'is_pos_edit': true,
      'sq_inv_no': sqInv,
    };

    final checkpointKey = 'sync_step1_$uuid';
    final sessionVersion = AppState.sessionVersion;
    if (step1['settlement_unconfirmed'] != false) {
      if (step1.containsKey('settlement_payload') &&
          step1['settlement_payload'] != order['payload']) {
        await _reportUnconfirmedSettlement(order, body, sqInv);
        return;
      }
      final sold = await _lookupSettlement(body, sqId, sqInv, sold: true);
      if (sold != null && _settlementStatus(sold) == 3) {
        await _acknowledgeSettlement(order, body, step1, sold);
        return;
      }

      if (sessionVersion != AppState.sessionVersion || AppState.isChangingUser) {
        return;
      }
      final open = await _lookupSettlement(body, sqId, sqInv, sold: false);
      if (sessionVersion != AppState.sessionVersion || AppState.isChangingUser) {
        return;
      }
      final status = open == null ? null : _settlementStatus(open);
      if (status == 3) {
        await _acknowledgeSettlement(order, body, step1, open!);
        return;
      }
      if (status != 0 && status != 1 && status != 2) {
        await _reportUnconfirmedSettlement(order, body, sqInv);
        return;
      }
    }

    // Persist before sending so a restart can reconcile a lost response.
    await _dbHelper.saveSetting(
      checkpointKey,
      jsonEncode({
        ...step1,
        'settlement_unconfirmed': true,
        'settlement_payload': order['payload'],
      }),
    );
    log('SyncService: [STEP 2] Settling $uuid (live invoice $sqInv)');
    final dynamic d2;
    int? responseStatus;
    try {
      final response = await _postForSync(
        ApiEndpoints.updateSalesOrder,
        data: body,
        responseType: ResponseType.plain,
      );
      responseStatus = response.statusCode;
      if (responseStatus != 200) {
        await _reportUnconfirmedSettlement(order, body, sqInv);
        return;
      }
      d2 = response.data is String ? jsonDecode(response.data) : response.data;
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) return;
      final cause = error.error?.runtimeType;
      log('SyncService: Settlement response failed for $uuid '
          '(${error.type.name}, HTTP ${error.response?.statusCode ?? 'unavailable'}, '
          'cause: ${cause ?? 'unavailable'})');
      // Transport failures bypass this handler and retain the checkpoint.
      // Reconcile a potentially accepted settlement before sending it again.
      await _recoverSettlement(order, body, step1, sqId, sqInv);
      return;
    } on FormatException {
      log('SyncService: Settlement returned invalid JSON for live invoice '
          '$sqInv (HTTP $responseStatus)');
      await _recoverSettlement(order, body, step1, sqId, sqInv);
      return;
    }
    final msg2 = d2 is Map ? d2['message'] : null;
    if (msg2 is Map && _safeInt(msg2['status']) == 0 && msg2['status'] != null) {
      await _dbHelper.saveSetting(checkpointKey, jsonEncode({
        ...step1,
        'settlement_unconfirmed': false,
      }));
      log("SyncService: ❌ Step 2 rejected: ${msg2['msg']}");
      await _reportOrderRejection(order, body, msg2);
      return;
    }
    final rawPreview =
        (msg2 is Map ? msg2['preview'] : null) ??
        (d2 is Map ? d2['preview'] : null);
    final preview2 = rawPreview is Map ? rawPreview : null;
    if (d2 is! Map ||
        d2['success'] == false ||
        (preview2 == null &&
            _safeInt(msg2 is Map ? msg2['status'] : null) != 1)) {
      await _recoverSettlement(order, body, step1, sqId, sqInv);
      return;
    }
    await _acknowledgeSettlement(order, body, step1, preview2);
  }

  int? _settlementStatus(Map preview) => int.tryParse(
    '${preview['sales_odr_pos_status'] ?? preview['res_status']}',
  );

  Future<Map?> _lookupSettlement(
    Map<String, dynamic> body,
    int serverId,
    int invoice, {
    required bool sold,
  }) async {
    try {
      final response = await _postForSync(
        sold ? ApiEndpoints.getSoldOrderDetails : ApiEndpoints.getOrderDetails,
        data: {
          'usr_id': body['usr_id'],
          'sales_odr_inv_no': invoice,
          'cmp_tax': AppState.cmpTaxType,
          if (sold) 'is_reprint': 1,
        },
      );
      final decoded = response.data is String
          ? jsonDecode(response.data)
          : response.data;
      if (response.statusCode != 200 || decoded is! Map ||
          (decoded['status'] != null && _safeInt(decoded['status']) != 200) ||
          decoded['success'] == false) {
        return null;
      }
      final data = decoded['data'];
      final preview = data is Map && data['preview'] is Map ? data['preview'] : data;
      if (preview is! Map ||
          _safeInt(preview['sales_odr_id'] ?? preview['sq_id']) != serverId ||
          _safeInt(preview['sales_odr_inv_no'] ?? preview['sq_inv_no']) != invoice) {
        return null;
      }
      return preview;
    } on DioException catch (error) {
      log('SyncService: Invoice $invoice lookup failed (${error.type.name})');
    } on FormatException {
      log('SyncService: Invoice $invoice lookup returned invalid JSON');
    }
    return null;
  }

  Future<void> _recoverSettlement(
    Map<String, dynamic> order,
    Map<String, dynamic> body,
    Map<String, dynamic> step1,
    int serverId,
    int invoice,
  ) async {
    final sold = await _lookupSettlement(body, serverId, invoice, sold: true);
    if (sold != null && _settlementStatus(sold) == 3) {
      await _acknowledgeSettlement(order, body, step1, sold);
      return;
    }
    await _reportUnconfirmedSettlement(order, body, invoice);
  }

  Future<void> _reportUnconfirmedSettlement(
    Map<String, dynamic> order,
    Map<String, dynamic> body,
    int invoice,
  ) => _reportOrderRejection(order, body, {
    'msg': 'Live invoice $invoice was created. Settlement is unconfirmed. '
        'The sale is saved locally and sync will verify its live status.',
  });

  Future<void> _acknowledgeSettlement(
    Map<String, dynamic> order,
    Map<String, dynamic> body,
    Map<String, dynamic> step1,
    Map? preview2,
  ) async {
    final uuid = order['uuid'] as String;
    final String? finalBranch =
        preview2?['sales_odr_sales_branch_inv']?.toString() ??
        preview2?['sales_odr_branch_inv']?.toString() ??
        preview2?['sq_branch_qt_no']?.toString();

    final acknowledged = await _dbHelper.acknowledgeOrderUpload(
      order,
      serverId: step1['sq_id'].toString(),
      invNo: step1['inv_no'].toString(),
      branchInv: finalBranch,
      includesPayment: _safeInt(body['sale_pay_type']) != 0,
    );
    if (!acknowledged) return;
    orderSyncIssues.remove(uuid);
    await _dbHelper.saveSetting('sync_step1_$uuid', '');
    log("SyncService: [STEP 2] ✅ $uuid settled, branchInv: $finalBranch");
  }

  final _inFlight = <String>{};

  Future<void> _syncOrder(Map<String, dynamic> order, {
    Map<String, dynamic>? reviewed,
  }) async {
    final String uuid = order['uuid'];
    if (await _dbHelper.isRecoveredOrderHeld(uuid)) {
      log('SyncService: Live order $uuid skipped (recovery hold).');
      return;
    }
    if (!_inFlight.add(uuid)) {
      log('SyncService: Live order $uuid skipped (upload already running).');
      return;
    }

    try {
      final String? payloadStr = order['payload'];
      if (payloadStr == null || payloadStr.isEmpty) {
        log("SyncService: Skipping $uuid — no payload");
        return;
      }

      final Map<String, dynamic> payload = jsonDecode(payloadStr);
      payload['client_uuid'] ??= uuid; // idempotency key, always present

      // A real server id always means update, never add
      final String? serverIdInDb = order['server_id'];
      final bool isRealServerOrder =
          serverIdInDb != null &&
          serverIdInDb.isNotEmpty &&
          !serverIdInDb.startsWith('ORD-');

      final bool isEdit = isRealServerOrder;
      if (isEdit) payload['is_pos_edit'] = true;

      final String? createStr = order['create_payload']?.toString();
      final bool settled = _safeInt(payload['res_status']) == 3;
      final String? step1Saved = await _dbHelper.getSetting('sync_step1_$uuid');
      final bool step1Done = step1Saved != null && step1Saved.isNotEmpty;

      // Is the create payload already a settled sale? (place-and-settle)
      bool createAlreadySettled = false;
      if (createStr != null && createStr.isNotEmpty) {
        try {
          final c = jsonDecode(createStr) as Map<String, dynamic>;
          createAlreadySettled =
              _safeInt(c['res_status']) == 3 ||
              _safeInt(c['sale_pay_type']) != 0;
        } catch (_) {}
      }

      // Two-step only for KOT-first orders settled later,
      // or to finish a step 2 that is already pending.
      if (createStr != null &&
          createStr.isNotEmpty &&
          settled &&
          (step1Done || (!isRealServerOrder && !createAlreadySettled))) {
        await _syncTwoStep(order, payload, createStr, step1Saved);
        return;
      }

      // Payload says edit but there is no server id -> treat as new order
      if (payload['is_pos_edit'] == true && !isRealServerOrder) {
        log(
          "SyncService: Order $uuid marked as edit but no server ID found. Falling back to add_sales_order.",
        );
        payload['is_pos_edit'] = false;
        payload.remove('sq_id');
        payload.remove('sq_inv_no');
        payload.remove('sales_odr_id');
        payload.remove('sales_odr_inv_no');
      }

      final String endpoint = isEdit
          ? ApiEndpoints.updateSalesOrder
          : ApiEndpoints.createSalesOrder;

      log(
        "SyncService: Syncing $uuid via $endpoint (isEdit: $isEdit, sq_inv_no: ${payload['sq_inv_no']})",
      );

      if (payload['sale_items'] != null) {
        final List items = payload['sale_items'];
        log(
          "SyncService: [PAYLOAD CHECK] Order $uuid contains ${items.length} items.",
        );
      } else {
        log(
          "SyncService: ⚠️ WARNING! No sale_items found in payload for $uuid",
        );
      }

      // Use the assigned live identity when the queued edit lacks it.
      if (isRealServerOrder) {
        final inv = _safeInt(order['inv_no']);
        final sid = _safeInt(serverIdInDb);
        if (inv > 0 && sid > 0) {
          final missingInvoice = _safeInt(payload['sq_inv_no']) == 0;
          if (missingInvoice) payload['sq_inv_no'] = inv;
          final table = Map<String, dynamic>.from(payload['res_table'] ?? {});
          final processing = (table['processing_table'] as List?) ?? [];
          if (processing.isEmpty || missingInvoice) {
            table['processing_table'] = [
              {
                'rt_id': table['rt_id'],
                'rt_area_id': table['rt_area_id'],
                'rt_name': table['rt_name'],
                'rt_seat_count': table['rt_seat_count'],
                'rt_status': 1,
                'prcgrp_id': table['prcgrp_id'],
                'total_amount': payload['sq_total'],
                if (processing.isNotEmpty)
                  ...Map<String, dynamic>.from(processing.first),
                'sq_id': sid,
                'sq_inv_no': inv,
                'sales_odr_branch_inv':
                    order['branch_inv'] ?? payload['branch_ref_no'],
              },
              ...processing.skip(1),
            ];
            payload['res_table'] = table;
          }
        }
      }

      if (isEdit) {
        final int sqInvNo = _safeInt(payload['sq_inv_no']);
        final List processingTable =
            (payload['res_table']?['processing_table'] as List?) ?? [];

        if (sqInvNo == 0 || processingTable.isEmpty) {
          await _reportOrderRejection(order, payload, const {
            'msg': 'The queued edit is missing its live invoice or table details.',
          });
          return;
        }

        ApiDebugLog.preparedOrder(sqInvNo, payload);
        if (settled && _safeInt(payload['sale_pay_type']) > 0 &&
            _safeInt(payload['is_compliment']) == 0) {
          await _syncPaidEdit(order, payload, processingTable.first as Map, reviewed);
          return;
        }
        final ok = await _fillSubIdsFromServer(payload);
        if (!ok) {
          await _reportOrderRejection(order, payload, const {
            'msg': 'Could not load the live order items needed to upload this edit.',
          });
          return;
        }
      }

      log("SyncService: Posting order $uuid to $endpoint");
      final response = await _postForSync(endpoint, data: payload);

      if (response.statusCode == 200) {
        dynamic data = response.data;
        if (data is String) data = jsonDecode(data);

        if (data is Map && data['message'] is Map) {
          final msg = data['message'] as Map;
          if (msg['status'] != null && _safeInt(msg['status']) == 0) {
            log("SyncService: ❌ Server rejected $uuid: ${msg['msg']}");
            await _reportOrderRejection(order, payload, msg, creating: !isEdit);
            return;
          }
        }

        if (data is Map) {
          final message = data['message'];
          final rawPreview =
              (message is Map ? message['preview'] : null) ?? data['preview'];
          final preview = rawPreview is Map ? rawPreview : null;
          final status = message is Map ? message['status'] : null;
          final editAcknowledged = isEdit && _safeInt(status) == 1;

          final String serverId =
              preview?['sq_id']?.toString() ??
              preview?['sales_odr_id']?.toString() ??
              data['id']?.toString() ??
              data['sales_odr_id']?.toString() ??
              (editAcknowledged ? serverIdInDb : null) ??
              '';

          final String? invNo =
              preview?['sq_inv_no']?.toString() ??
              preview?['sales_odr_inv_no']?.toString() ??
              data['inv_no']?.toString() ??
              data['sales_odr_inv_no']?.toString();

          final String? branchInv =
              preview?['sales_odr_sales_branch_inv']?.toString() ??
              preview?['sales_odr_branch_inv']?.toString() ??
              data['sales_odr_branch_inv']?.toString();

          if (data['success'] != false &&
              serverId.isNotEmpty &&
              serverId != '0' &&
              (!isEdit || serverId == serverIdInDb)) {
            final acknowledged = await _dbHelper.acknowledgeOrderUpload(
              order,
              serverId: serverId,
              invNo: invNo,
              branchInv: branchInv,
              includesPayment: _safeInt(payload['sale_pay_type']) != 0,
            );
            if (!acknowledged) return;
            orderSyncIssues.remove(uuid);
            log(
              "SyncService: ✅ Synced $uuid → serverId: $serverId, invNo: $invNo, branchInv: $branchInv",
            );
            if (Get.isRegistered<OrdersController>()) {
              unawaited(Get.find<OrdersController>().refreshOrdersInBackground());
            }
            return;
          }
        }
      }
      await _reportOrderRejection(order, payload, const {
        'msg': 'The live server did not confirm the order upload.',
      });
    } catch (error) {
      await _reportUploadFailure(order, error);
    } finally {
      _inFlight.remove(uuid);
    }
  }

  final _inFlightPayments = <int>{};

  Future<void> _syncPayment(Map<String, dynamic> payment) async {
    final String orderUuid = payment['order_uuid'];
    final int localPaymentId = payment['id'];
    if (await _dbHelper.isRecoveredOrderHeld(orderUuid)) return;

    if (!_inFlightPayments.add(localPaymentId))
      return; // already syncing this payment

    try {
      final db = await _dbHelper.database;
      final List<Map<String, dynamic>> orders = await db.query(
        'orders',
        where: 'uuid = ? OR server_id = ?',
        whereArgs: [orderUuid, orderUuid],
      );

      if (orders.isEmpty) {
        log(
          "SyncService: No order found for payment uuid=$orderUuid, keeping payment pending.",
        );
        return;
      }

      final order = orders.first;

      // If the order payload already carries the payment (res_status 3 or a pay type),
      // add_sales_order / _syncTwoStep step 2 settles it. A separate settle call would
      // double-process the order. Wait for the order upload to be acknowledged
      // before clearing its payment from the pending queue.
      if (order['payload'] != null) {
        try {
          final orderPayload = jsonDecode(order['payload'] as String);
          final int resStatus = _safeInt(orderPayload['res_status']);
          final int payType = _toInt(orderPayload['sale_pay_type']);

          if (payType != 0 || (resStatus == 3 && !orderPayload.containsKey('sale_pay_type'))) {
            if (order['is_synced'] != 1) return;
            log(
              "SyncService: Payment for $orderUuid is already carried in order payload (res_status: $resStatus). Marking payment sync done.",
            );
            await _dbHelper.updatePaymentSyncStatus(localPaymentId, 1);
            return;
          }
        } catch (e) {
          log("SyncService: Error checking payload for $orderUuid: $e");
          return;
        }
      }

      if (order['is_synced'] != 1) return;

      final String? serverId = order['server_id']?.toString();
      final String? invNo = order['inv_no']?.toString();

      if (serverId == null || serverId.isEmpty || serverId.startsWith('ORD-')) {
        log(
          "SyncService: Order $orderUuid not yet synced, skipping payment API call.",
        );
        return;
      }

      // Only reached for orders placed as draft/pending and paid separately
      final Map<String, int> payTypeMap = {
        'cash': 2,
        'card': 5,
        'bank': 3,
        'credit': 1,
        'multiple': 4,
        'compliment': 2,
      };

      final String method = payment['method'].toString().toLowerCase();
      final bool isCompliment = method == 'compliment';

      final body = <String, dynamic>{
        "usr_id": _payloadUserId(order),
        "sales_odr_id": int.tryParse(serverId),
        "sales_odr_inv_no": int.tryParse(invNo ?? "0"),
        "sale_pay_type": payTypeMap[method] ?? 2,
        "amount_paid": isCompliment ? 0 : payment['amount'],
        "received_amount": payment['amount'],
        "change_given": 0,
        "settle_date": payment['created_at'].toString().split('T')[0],
        "sale_acc_ledger_id_cash": payment['cash_ledger_id'],
        "sale_acc_ledger_id_bank": payment['bank_ledger_id'],
        "sq_disc": isCompliment
            ? payment['amount']
            : payment['discount_amount'] ?? 0,
        "is_compliment": isCompliment ? 1 : 0,
      };

      if (order['payload'] != null) {
        try {
          final payload = jsonDecode(order['payload'] as String);
          if (payload['sale_items'] != null &&
              (payload['sale_items'] as List).isNotEmpty) {
            body['sale_items'] = payload['sale_items'];
            log(
              "SyncService: [SETTLEMENT] Attaching ${(payload['sale_items'] as List).length} items.",
            );
          }
        } catch (e) {
          log("SyncService: Error extracting sale_items: $e");
        }
      }

      log("SyncService: Sending settlement for order $serverId...");
      final response = await _postForSync(
        ApiEndpoints.settleSalesOrder,
        data: body,
      );

      if (response.statusCode == 200) {
        final data = response.data is String
            ? jsonDecode(response.data as String)
            : response.data;
        final message = data is Map ? data['message'] : null;
        final status = (message is Map ? message['status'] : null) ??
            (data is Map ? data['status'] : null);
        if (_safeInt(status) != 1 &&
            !(status == null && data is Map && data['success'] == true)) {
          log("SyncService: Settlement for $serverId was not acknowledged.");
          return;
        }
        await _dbHelper.updatePaymentSyncStatus(localPaymentId, 1);
        log("SyncService: ✅ Synced payment for order $serverId");
      }
    } on _SyncNetworkPause {
      rethrow;
    } catch (e) {
      log("SyncService: ❌ Payment sync failed: $e");
    } finally {
      _inFlightPayments.remove(localPaymentId);
    }
  }

  int _toInt(dynamic value) {
    if (value == null) return 0;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? 0;
    return 0;
  }

  int _payloadUserId(Map<String, dynamic> order) {
    try {
      if (order['payload'] != null) {
        final p = jsonDecode(order['payload']);
        return p['usr_id'] ?? 0;
      }
    } catch (_) {}
    return 0;
  }
}
