import 'dart:async';
import 'dart:developer';
import 'dart:io';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/modules/home/controller/dashboard_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/order_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/printer_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/table_controller.dart';
import 'package:restaurant_pos/helper/network_helper.dart';
import 'package:restaurant_pos/helper/snackbar_helper.dart';
import 'package:uuid/uuid.dart';
import '../../../data/Device_Roles/device_roles.dart';
import '../../../data/services/database_helper.dart';
import '../../../data/services/local_hub_client.dart';
import '../../../data/services/local_hub_network.dart';
import '../../../data/services/local_hub_server.dart';
import '../../../data/services/sync_service.dart';
import '../../../data/utils/AppState.dart';

class HubIdentityMismatch implements Exception {
  const HubIdentityMismatch();
}

class SettingsController extends GetxController {
  final SyncService _syncService = Get.find<SyncService>();
  List<OrderSyncIssue> get syncIssues => _syncService.orderSyncIssues.values.toList();
  Future<void> viewSyncIssue(OrderSyncIssue issue) => Get.find<OrdersController>().openSyncIssue(issue);
  final isBackgroundSync = AppState.isBackgroundSyncEnabled.obs;
  RxBool get isMasterSyncing => _syncService.isMasterSyncing;
  RxDouble get masterSyncProgress => _syncService.masterSyncProgress;
  final operationMode = DeviceConfig.operationMode.obs;
  final deviceRoleRx = DeviceConfig.role.obs;
  final isChangingRole = false.obs;
  final hostIp = RxnString(DeviceConfig.hostIp);
  final hostPort = DeviceConfig.hostPort.obs;
  final deviceId = DeviceConfig.deviceId.obs;
  final isHubConnected = false.obs;
  final isHubServerRunning = false.obs;
  final isTestingHubConnection = false.obs;
  final hubStatus = 'Not connected'.obs;
  Timer? _deviceListTimer;
  Timer? _countRefreshTimer;
  final connectedDevices = <Map<String, dynamic>>[].obs;
  final showMyOrdersOnly = DeviceConfig.showMyOrdersOnly.obs;
  static const _openingKey = 'opening_time_minutes';
  final openingTime = Rxn<TimeOfDay>();
  final pendingCount = 0.obs;
  final pendingCountReady = RxnBool();
  final recoveredSalesCount = 0.obs;
  final isSyncingOrders = false.obs;
  DateTime? get lastSuccessfulLiveSync => _syncService.lastSuccessfulLiveSync;
  bool get uploadPaused => _syncService.uploadPaused.value;
  String pausedUploadMessage(int count) => (_syncService.uploadTimedOut
          ? 'settings_upload_unconfirmed'
          : 'settings_upload_retry')
      .trParams({'count': '$count'});
  ({String stage, int done, int total})? get orderProgress =>
      _syncService.orderProgress.value;
  final requireOrderPrinting = DeviceConfig.requireOrderPrinting.obs;

  Future<void> setRequireOrderPrinting(bool value) async {
    requireOrderPrinting.value = value;
    await DeviceConfig.setRequireOrderPrinting(value);
  }

  @override
  void onInit() {
    super.onInit();
    _initializeHub();
    refreshPendingCount();
    _startCountRefreshPolling();
    final mins = GetStorage().read(_openingKey) as int?;
    if (mins != null) {
      openingTime.value = TimeOfDay(hour: mins ~/ 60, minute: mins % 60);
    }
    ever(_syncService.isSyncing, (bool syncing) {
      if (!syncing) {
        refreshPendingCount();
        if (Get.isRegistered<OrdersController>()) {
          Get.find<OrdersController>().fetchOrders();
        }
      }
    });

    if (isLocalMode) toggleBackgroundSync(false);
  }

  void _startCountRefreshPolling() {
    _countRefreshTimer?.cancel();
    _countRefreshTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!isSyncingOrders.value) {
        refreshPendingCount();
      }
      if (isLocalMode && isClient && hostIp.value != null) {
        verifyConnection();
      }
    });
  }

  Future<void> pickOpeningTime(BuildContext context) async {
    final picked = await showTimePicker(
      context: context,
      initialTime: openingTime.value ?? const TimeOfDay(hour: 0, minute: 0),
    );
    if (picked == null) return;
    openingTime.value = picked;
    await GetStorage().write(_openingKey, picked.hour * 60 + picked.minute);
  }

  Future<void> clearOpeningTime() async {
    openingTime.value = null;
    await GetStorage().remove(_openingKey);
  }

  @override
  void onClose() {
    _deviceListTimer?.cancel();
    _countRefreshTimer?.cancel();
    super.onClose();
  }

  void _initializeHub() async {
    isHubServerRunning.value = LocalHubServer.instance.isRunning;
    if (isLocalMode && isHost) {
      await startLocalServer();
    }
    if (isLocalMode && isHost) {
      _startConnectedDevicesPolling();
    }
    if (isLocalMode && isClient && hostIp.value != null) {
      verifyConnection();
    }
  }

  Future<bool> verifyConnection() async {
    final ip = hostIp.value;
    if (isTestingHubConnection.value) return false;
    final port = hostPort.value;
    if (ip == null || !isValidHostIp(ip) || !DeviceConfig.hasAuthToken) {
      isHubConnected.value = false;
      return false;
    }
    try {
      final status = await LocalHubClient.instance
          .testConnection(hostIp: ip, port: port)
          .timeout(const Duration(seconds: 3));
      if (!isLocalMode ||
          hostIp.value != ip ||
          hostPort.value != port ||
          isTestingHubConnection.value ||
          !DeviceConfig.hasAuthToken) {
        return false;
      }
      isHubConnected.value = true;
      final revision = status['cancellation_revision'];
      if (isClient && revision is String && Get.isRegistered<OrdersController>()) {
        unawaited(Get.find<OrdersController>().checkHostCancellations(revision));
      }
      if (Get.isRegistered<DashboardController>()) {
        final dashboard = Get.find<DashboardController>();
        await dashboard.applyHostVat(status, ip);
        unawaited(dashboard.refreshHostCatalogIfChanged(status, ip));
      }
      return true;
    } catch (_) {
      if (hostIp.value == ip && hostPort.value == port &&
          !isTestingHubConnection.value) {
        isHubConnected.value = false;
      }
      return false;
    }
  }

  void _startConnectedDevicesPolling() {
    _refreshConnectedDevices();
    _deviceListTimer?.cancel();
    _deviceListTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      _refreshConnectedDevices();
    });
  }

  void _refreshConnectedDevices() {
    connectedDevices.assignAll(LocalHubServer.instance.connectedDevices);
  }

  void toggleOrderVisibility(bool value) {
    showMyOrdersOnly.value = value;
    DeviceConfig.setShowMyOrdersOnly(value);
  }

  bool get isLocalMode => operationMode.value == OperationMode.local;
  bool get isOnlineMode => operationMode.value == OperationMode.online;
  bool get isHost => !AppState.isCaptain && deviceRoleRx.value == DeviceRole.server;
  bool get isClient => !isHost;
  String get deviceRoleLabel => DeviceConfig.roleName;
  String get operationModeLabel => DeviceConfig.operationModeName;

  String get hostAddress {
    final ip = hostIp.value;
    if (ip == null || ip.isEmpty) return 'Not configured';
    return '$ip:${hostPort.value}';
  }

  String get hubUrl {
    final ip = hostIp.value;
    if (ip == null || ip.isEmpty) return 'Not configured';
    return 'http://$ip:${hostPort.value}';
  }

  Future<void> changeOperationMode(bool local) async {
    final newMode = local ? OperationMode.local : OperationMode.online;
    if (isChangingRole.value ||
        isTestingHubConnection.value ||
        newMode == operationMode.value) {
      return;
    }

    isChangingRole.value = true;
    try {
      if (!local && isHost && connectedDevices.isNotEmpty) {
        final confirm = await Get.dialog<bool>(
          AlertDialog(
            title: Text('settings_switch_online_title'.tr),
            content: Text(
              'settings_online_disconnect'.trParams({'count': '${connectedDevices.length}'}),
            ),
            actions: [
              TextButton(
                onPressed: () => Get.back(result: false),
                child: Text('cancel'.tr),
              ),
              TextButton(
                onPressed: () => Get.back(result: true),
                child: Text('settings_switch_anyway'.tr),
              ),
            ],
          ),
        );
        if (confirm != true) return;
      }

      var localMessage = 'local_mode_enabled'.tr;
      if (local && isHost && Get.isRegistered<OrdersController>()) {
        final result = await _offerActiveOrderDownload();
        if (result == null) return;
        localMessage = '$localMessage $result';
      }

      if (local) {
        await DeviceConfig.setOperationMode(newMode);
      } else if (!await _syncAndSwitchOnline()) {
        return;
      }
      operationMode.value = newMode;

      if (local) {
        if (isHost) {
          await startLocalServer();
        } else {
          toggleBackgroundSync(false);
          await verifyConnection();
        }
      } else if (LocalHubServer.instance.isRunning) {
        await LocalHubServer.instance.stop();
        isHubServerRunning.value = false;
      }
      await _refreshControllers();
      if (local) {
        if (isHost && !isHubServerRunning.value) {
          localMessage = '$localMessage\n${'local_mode_hub_unavailable'.tr}';
        }
        showSafeSnackbar('local_hub_mode'.tr, localMessage);
      }
    } catch (error) {
      debugPrint('Could not complete the mode switch: $error');
      showSafeSnackbar('error'.tr, 'operation_mode_switch_failed'.tr);
    } finally {
      isChangingRole.value = false;
    }
  }

  Future<bool> _syncAndSwitchOnline() async {
    final session = AppState.sessionVersion;
    while (!isClosed && AppState.sessionVersion == session && DeviceConfig.isLocal) {
      final navigator = Get.key.currentState!;
      final progress = DialogRoute<void>(
        context: navigator.context,
        barrierDismissible: false,
        builder: (_) => PopScope(
          canPop: false,
          child: AlertDialog(
            title: Text('online_switch_checking'.tr),
            content: const LinearProgressIndicator(),
          ),
        ),
      );
      final dialog = navigator.push(progress);
      late final OnlineSwitchResult result;
      try {
        result = await _syncService.switchToOnline();
      } finally {
        if (progress.isActive) navigator.removeRoute(progress);
        await dialog;
      }
      if (result == OnlineSwitchResult.switched) return true;
      if (isClosed || AppState.sessionVersion != session) return false;
      var remaining = 0;
      if (result == OnlineSwitchResult.pending || result == OnlineSwitchResult.review) {
        await refreshPendingCount();
        remaining = await DatabaseHelper.instance.getPendingSyncTotal();
        if (isClosed || AppState.sessionVersion != session) return false;
      }
      final message = switch (result) {
        OnlineSwitchResult.busy => 'online_switch_busy'.tr,
        OnlineSwitchResult.editing => 'online_switch_editing'.tr,
        OnlineSwitchResult.offline => 'check_network_msg'.tr,
        OnlineSwitchResult.review => 'settings_recovered_sales_need_review'.tr,
        OnlineSwitchResult.pending => 'online_switch_pending'.trParams({
          'count': '$remaining',
        }),
        OnlineSwitchResult.switched => throw StateError('Already online'),
      };
      final retry = await Get.dialog<bool>(
        AlertDialog(
          scrollable: true,
          title: Text('online_switch_stayed'.tr),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Get.back(result: false),
              child: Text('online_switch_stay'.tr),
            ),
            if (result != OnlineSwitchResult.editing && result != OnlineSwitchResult.review)
              FilledButton(
                onPressed: () => Get.back(result: true),
                child: Text('retry'.tr),
              ),
          ],
        ),
      );
      if (retry != true) return false;
    }
    return false;
  }

  Future<String?> _offerActiveOrderDownload() async {
    final download = await Get.dialog<bool>(
      AlertDialog(
        icon: const Icon(Icons.cloud_download_outlined),
        title: Text('local_mode_download_prompt_title'.tr),
        content: Text('local_mode_download_prompt'.tr),
        scrollable: true,
        actions: [
          TextButton(
            onPressed: () => Get.back(),
            child: Text('cancel'.tr),
          ),
          TextButton(
            onPressed: () => Get.back(result: false),
            child: Text('local_mode_skip_download'.tr),
          ),
          FilledButton(
            onPressed: () => Get.back(result: true),
            child: Text('local_mode_download_and_switch'.tr),
          ),
        ],
      ),
    );
    if (download == null) return null;
    if (!download) return 'local_mode_download_skipped'.tr;
    return _downloadActiveOrders(
      Get.find<OrdersController>(),
      switchingToLocal: true,
    );
  }

  Future<void> retryLocalOrderDownload() async {
    if (!isLocalMode ||
        !isHost ||
        isChangingRole.value ||
        isTestingHubConnection.value ||
        !Get.isRegistered<OrdersController>()) {
      return;
    }

    isChangingRole.value = true;
    try {
      final orders = Get.find<OrdersController>();
      final message = await _downloadActiveOrders(orders);
      await orders.fetchOrders();
      showSafeSnackbar('local_hub_mode'.tr, message);
    } finally {
      isChangingRole.value = false;
    }
  }

  Future<bool> checkDownloadConnection() => NetworkHelper.hasInternetConnection();

  Future<String> _downloadActiveOrders(
    OrdersController orders, {
    bool switchingToLocal = false,
  }) async {
    final cancellation = CancelToken();
    final progress = Rxn<({int checked, int total})>();
    final stopping = false.obs;
    final navigator = Get.key.currentState!;
    final route = DialogRoute<void>(
      context: navigator.context,
      barrierDismissible: false,
      builder: (context) => PopScope(
        canPop: false,
        child: Obx(() {
          final current = progress.value;
          final isStopping = stopping.value;
          return AlertDialog(
            title: Text('local_mode_downloading_orders'.tr),
            scrollable: true,
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LinearProgressIndicator(
                  value: current == null
                      ? null
                      : current.total == 0
                      ? 1
                      : current.checked / current.total,
                ),
                const SizedBox(height: 12),
                Text(
                  isStopping
                      ? 'local_mode_stopping_download'.tr
                      : current == null
                      ? 'local_mode_fetching_order_list'.tr
                      : 'local_mode_order_download_progress'.trParams({
                          'checked': '${current.checked}',
                          'total': '${current.total}',
                        }),
                ),
              ],
            ),
            actions: [
              TextButton(
                onPressed: isStopping
                    ? null
                    : () {
                        stopping.value = true;
                        cancellation.cancel();
                      },
                child: Text(
                  (switchingToLocal
                          ? 'local_mode_stop_download'
                          : 'local_mode_stop_retry')
                      .tr,
                ),
              ),
            ],
          );
        }),
      ),
    );
    final dialog = navigator.push(route);
    Timer? monitor;
    var offline = false;
    var finished = false;
    Future<void> checkNetwork() async {
      if (finished || cancellation.isCancelled) return;
      final connected = await checkDownloadConnection();
      if (finished || cancellation.isCancelled) return;
      if (!connected) {
        offline = true;
        stopping.value = true;
        cancellation.cancel();
        return;
      }
      monitor = Timer(const Duration(seconds: 3), checkNetwork);
    }

    String stoppedMessage() => offline
        ? "${'no_internet'.tr}. ${'check_network_msg'.tr}"
        : 'local_mode_download_stopped'.tr;

    try {
      await checkNetwork();
      if (cancellation.isCancelled) return stoppedMessage();
      final missing = await orders.cacheActiveOrdersForHost(
        cancelToken: cancellation,
        onProgress: (checked, total) {
          progress.value = (checked: checked, total: total);
        },
      );
      if (cancellation.isCancelled) return stoppedMessage();
      if (missing == 0) return 'local_mode_download_complete'.tr;
      if (!await checkDownloadConnection()) offline = true;
      if (offline || cancellation.isCancelled) return stoppedMessage();
      return 'local_mode_download_incomplete'.trParams({'count': '$missing'});
    } catch (error) {
      if (cancellation.isCancelled) return stoppedMessage();
      debugPrint('Could not download active orders for Local mode: $error');
      if (!await checkDownloadConnection()) offline = true;
      if (offline || cancellation.isCancelled) return stoppedMessage();
      return 'local_mode_download_failed'.tr;
    } finally {
      finished = true;
      monitor?.cancel();
      if (route.isActive) navigator.removeRoute(route);
      await dialog;
    }
  }

  Future<void> becomeHost() async {
    if (AppState.isCaptain || isChangingRole.value) return;
    isChangingRole.value = true;
    try {
      String? downloadMessage;
      if (isLocalMode && Get.isRegistered<OrdersController>()) {
        downloadMessage = await _offerActiveOrderDownload();
        if (downloadMessage == null) return;
      }

      if (isLocalMode) {
        await startLocalServer();
        if (!isHubServerRunning.value) return;
      }
      await DeviceConfig.setRole(DeviceRole.server);
      deviceRoleRx.value = DeviceRole.server;
      if (isLocalMode) _startConnectedDevicesPolling();
      await _refreshControllers();
      final message = 'settings_host_enabled_desc'.tr;
      showSafeSnackbar(
        'settings_host_enabled'.tr,
        downloadMessage == null ? message : '$message\n$downloadMessage',
      );
    } finally {
      isChangingRole.value = false;
    }
  }

  Future<void> becomeClient() async {
    if (isChangingRole.value) return;
    if (isHost && connectedDevices.isNotEmpty) {
      final confirm = await Get.dialog<bool>(
        AlertDialog(
          title: Text('settings_switch_client_title'.tr),
          content: Text(
            'settings_client_disconnect'.trParams({'count': '${connectedDevices.length}'}),
          ),
          actions: [
            TextButton(
              onPressed: () => Get.back(result: false),
              child: Text('cancel'.tr),
            ),
            TextButton(
              onPressed: () => Get.back(result: true),
              child: Text(
                'settings_switch_anyway'.tr,
                style: const TextStyle(color: Colors.red),
              ),
            ),
          ],
        ),
      );
      if (confirm != true) return;
    }
    isChangingRole.value = true;
    try {
      if (LocalHubServer.instance.isRunning) {
        await LocalHubServer.instance.stop();
        isHubServerRunning.value = false;
      }
      _deviceListTimer?.cancel();
      connectedDevices.clear();
      await DeviceConfig.setRole(DeviceRole.client);
      deviceRoleRx.value = DeviceRole.client;
      if (isLocalMode) toggleBackgroundSync(false);
      _refreshControllers();
      Get.snackbar(
        'settings_client_enabled'.tr,
        'settings_client_enabled_desc'.tr,
        snackPosition: SnackPosition.BOTTOM,
      );
    } finally {
      isChangingRole.value = false;
    }
  }

  Future<void> startLocalServer() async {
    if (!isLocalMode || AppState.isCaptain) return;
    try {
      await LocalHubServer.instance.start();
      isHubServerRunning.value = LocalHubServer.instance.isRunning;
      if (!isHubServerRunning.value) return;
      deviceId.value = DeviceConfig.deviceId;
      final ip = LocalHubServer.instance.hostAddress;
      final port = LocalHubServer.instance.port;
      hostIp.value = ip;
      hostPort.value = port;
      await DeviceConfig.setHostIp(ip);
      await DeviceConfig.setHostPort(port);
    } on LocalHubConflict catch (error) {
      await LocalHubServer.configureClient(error.peer);
      isHubServerRunning.value = false;
      deviceRoleRx.value = DeviceRole.client;
      hostIp.value = error.peer.ip;
      hostPort.value = error.peer.port;
      isHubConnected.value = false;
      _deviceListTimer?.cancel();
      connectedDevices.clear();
      toggleBackgroundSync(false);
      showSafeSnackbar(
        'settings_host_already_running'.tr,
        'settings_host_conflict'.trParams({'ip': error.peer.ip}),
      );
      unawaited(verifyConnection());
    } catch (error) {
      isHubServerRunning.value = false;
      debugPrint('Could not start Main Cashier: $error');
      showSafeSnackbar('error'.tr, 'local_mode_hub_unavailable'.tr);
    }
  }

  static bool isValidHostIp(String value) =>
      InternetAddress.tryParse(value.trim())?.type == InternetAddressType.IPv4;

  Future<void> setHostIp(String ip) async {
    final address = ip.trim();
    if (isTestingHubConnection.value ||
        address == hostIp.value ||
        (address.isNotEmpty && !isValidHostIp(address))) {
      return;
    }
    isHubConnected.value = false;
    await DeviceConfig.clearAuthToken();
    await DeviceConfig.setHostDeviceId(null);
    await DeviceConfig.setHostIp(address);
    hostIp.value = address.isEmpty ? null : address;
    if (!AppState.isCaptain && address.isNotEmpty) await testHubConnection();
  }

  Future<void> setHostPort(int port) async {
    if (isTestingHubConnection.value ||
        port == hostPort.value ||
        port < 1 ||
        port > 65535) {
      return;
    }
    isHubConnected.value = false;
    await DeviceConfig.clearAuthToken();
    await DeviceConfig.setHostDeviceId(null);
    await DeviceConfig.setHostPort(port);
    hostPort.value = port;
  }

  Future<void> testHubConnection() async {
    if (!isLocalMode || !isClient || isTestingHubConnection.value) return;
    final ip = hostIp.value?.trim();
    if (ip == null || ip.isEmpty) {
      Get.snackbar(
        'settings_host_ip_required'.tr,
        'settings_enter_host_ip'.tr,
        snackPosition: SnackPosition.BOTTOM,
      );
      return;
    }
    if (!isValidHostIp(ip)) {
      isHubConnected.value = false;
      showSafeSnackbar(
        'settings_connection_failed'.tr,
        'settings_invalid_host_ip'.tr,
      );
      return;
    }
    try {
      await _connectHub(ip);
      Get.snackbar(
        'success'.tr,
        'settings_hub_connected'.tr,
        snackPosition: SnackPosition.BOTTOM,
      );
    } catch (_) {
      isHubConnected.value = false;
      Get.snackbar(
        'settings_connection_failed'.tr,
        'settings_hub_unreachable'.tr,
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  Future<void> reconnectToHub(String ip) => _connectHub(ip);

  Future<void> _connectHub(String ip) async {
    if (!isValidHostIp(ip) || !isLocalMode || !isClient || isTestingHubConnection.value) {
      throw StateError('Main Cashier connection unavailable');
    }

    final port = hostPort.value;
    final session = AppState.sessionVersion;
    isTestingHubConnection.value = true;
    try {
      final status = await LocalHubClient.instance.testConnection(
        hostIp: ip,
        port: port,
      );
      final hostId = status['hostDeviceId']?.toString();
      final expectedHostId = DeviceConfig.hostDeviceId;
      if (hostId == null ||
          hostId.isEmpty ||
          (expectedHostId != null && expectedHostId != hostId)) {
        throw const HubIdentityMismatch();
      }
      if (AppState.isChangingUser || session != AppState.sessionVersion) {
        throw StateError('POS user session changed');
      }
      final currentDeviceId = await _getOrCreateDeviceId();
      await LocalHubClient.instance.registerDevice(
        hostIp: ip,
        port: port,
        deviceName: '${DeviceConfig.isDesktop ? "Desktop" : "Mobile"} Client',
        role: 'client',
        deviceId: currentDeviceId,
        userName: AppState.username,
      );
      await DeviceConfig.setHostDeviceId(hostId);
      if (hostIp.value != ip) {
        await DeviceConfig.setHostIp(ip);
        hostIp.value = ip;
      }
      isHubConnected.value = true;
      _syncService.syncPendingHubOrders();
      _refreshControllers();
      if (Get.isRegistered<PrinterController>()) {
        Get.find<PrinterController>().syncPrinterAssignmentsFromHub();
      }
    } finally {
      isTestingHubConnection.value = false;
    }
  }

  Future<void> _refreshControllers() async {
    await Future.wait([
      if (Get.isRegistered<DashboardController>())
        Get.find<DashboardController>().refreshDashboardData(),
      if (Get.isRegistered<TablesController>())
        Get.find<TablesController>().fetchTables(),
      if (Get.isRegistered<OrdersController>())
        Get.find<OrdersController>().fetchOrders(),
    ]);
  }

  Future<String> _getOrCreateDeviceId() async {
    String id = DeviceConfig.deviceId;
    if (id.isEmpty) {
      id = const Uuid().v4();
      await DeviceConfig.setDeviceId(id);
      deviceId.value = id;
    }
    return id;
  }

  void toggleBackgroundSync(bool value) {
    if (isLocalMode && isClient) {
      isBackgroundSync.value = false;
      AppState.isBackgroundSyncEnabled = false;
      return;
    }
    isBackgroundSync.value = value;
    AppState.isBackgroundSyncEnabled = value;
  }

  Future<void> performManualMasterSync() async {
    if (isLocalMode && isClient) return;
    try {
      await _syncService.syncMasterData();
      await _refreshControllers();
      Get.snackbar(
        'success'.tr,
        'settings_data_synced'.tr,
        snackPosition: SnackPosition.BOTTOM,
      );
    } catch (e) {
      debugPrint('Failed to sync data: $e');
      Get.snackbar(
        'error'.tr,
        'settings_data_sync_failed'.tr,
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  final isCheckingOrderBackup = false.obs;

  Future<void> checkOrderBackup() async {
    if (isCheckingOrderBackup.value) return;
    isCheckingOrderBackup.value = true;
    try {
      final report = await DatabaseHelper.instance.inspectLatestOrderBackup();
      if (isClosed) return;
      await Get.dialog<void>(
        AlertDialog(
          title: Text('settings_backup_check_title'.tr),
          content: SingleChildScrollView(
            child: Text(
              report == null
                  ? 'settings_backup_unavailable'.tr
                  : [
                    report.fileName,
                    '',
                    'settings_backup_orders_total'.trParams({
                      'count': '${report.acknowledgedOrders + report.ordersToVerify}',
                    }),
                    'settings_backup_payments_total'.trParams({
                      'count': '${report.acknowledgedPayments + report.paymentsToVerify}',
                    }),
                    '',
                    'settings_backup_flag_note'.tr,
                  ].join('\n'),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Get.back(), child: Text('close'.tr)),
          ],
        ),
      );
    } catch (error, stackTrace) {
      log('Order backup check failed', error: error, stackTrace: stackTrace);
      if (!isClosed) {
        showSafeSnackbar(
          'settings_backup_check_failed'.tr,
          'settings_backup_check_failed_desc'.tr,
        );
      }
    } finally {
      isCheckingOrderBackup.value = false;
    }
  }

  final isRunningRecoveryDrill = false.obs;

  Future<void> runDatabaseRecoveryDrill() async {
    if (isRunningRecoveryDrill.value) return;
    isRunningRecoveryDrill.value = true;
    try {
      final restored = await DatabaseHelper.instance.runDatabaseRecoveryDrill();
      await Get.dialog<void>(
        AlertDialog(
          title: const Text('Database recovery passed'),
          content: Text(
            'The damaged test copy was rejected. The restored copy passed '
            'the integrity check.\n\n'
            'Orders: ${restored.orders}\n'
            'Order items: ${restored.items}\n'
            'Payments: ${restored.payments}',
          ),
          actions: [
            TextButton(onPressed: () => Get.back(), child: Text('close'.tr)),
          ],
        ),
      );
    } catch (error, stackTrace) {
      log('Database recovery drill failed', error: error, stackTrace: stackTrace);
      showSafeSnackbar(
        'Database recovery drill failed',
        'See the debug log for details.',
        duration: const Duration(seconds: 5),
      );
    } finally {
      isRunningRecoveryDrill.value = false;
    }
  }

  bool get supportsHardCrashDrill => Platform.isAndroid;

  Future<void> runHardDatabaseCrashDrill() async {
    if (isRunningRecoveryDrill.value) return;
    isRunningRecoveryDrill.value = true;
    try {
      final confirmed = await Get.dialog<bool>(
        AlertDialog(
          title: const Text('Hard database crash test'),
          content: const Text(
            'Save any open cart first. Starting this test will immediately close '
            'the app while SQLite is writing to a test copy.\n\n'
            'After relaunch, open this test again to check recovery.',
          ),
          actions: [
            TextButton(onPressed: () => Get.back(), child: Text('cancel'.tr)),
            TextButton(
              onPressed: () => Get.back(result: true),
              child: const Text('Run or check test'),
            ),
          ],
        ),
      );
      if (confirmed != true) return;
      final recovered = await DatabaseHelper.instance.runHardDatabaseCrashDrill();
      await Get.dialog<void>(
        AlertDialog(
          title: const Text('Hard crash recovery passed'),
          content: Text(
            'SQLite rolled back the interrupted write. The recovered copy passed '
            'the integrity check.\n\n'
            'Orders: ${recovered.orders}\n'
            'Order items: ${recovered.items}\n'
            'Payments: ${recovered.payments}',
          ),
          actions: [
            TextButton(onPressed: () => Get.back(), child: Text('close'.tr)),
          ],
        ),
      );
    } catch (error, stackTrace) {
      log('Hard database crash test failed', error: error, stackTrace: stackTrace);
      showSafeSnackbar('Hard crash test failed', error.toString());
    } finally {
      isRunningRecoveryDrill.value = false;
    }
  }

  Future<void> refreshPendingCount() async {
    final database = DatabaseHelper.instance;
    try {
      pendingCount.value = await database.getDistinctUnsyncedCount();
      pendingCountReady.value = true;
    } catch (error, stackTrace) {
      pendingCountReady.value = false;
      log('Unable to read pending sales', error: error, stackTrace: stackTrace);
    }
    if (DatabaseHelper.supportsRecovery) {
      final sales = await database.getRecoveredOrdersForReview();
      recoveredSalesCount.value = sales.length;
    }
  }

  Future<void> releaseRecoveredSale(
    String uuid, {
    VoidCallback? onReviewRecoveredSales,
  }) async {
    await DatabaseHelper.instance.releaseRecoveredOrderForSync(uuid);
    if (isLocalMode && isClient) {
      await refreshPendingCount();
      showSafeSnackbar(
        'settings_review_recovered_sales'.tr,
        'settings_sale_released'.tr,
      );
      return;
    }

    if (isSyncingOrders.value) {
      await isSyncingOrders.stream.firstWhere((syncing) => !syncing);
    }
    if (_syncService.isSyncing.value) {
      await _syncService.isSyncing.stream.firstWhere((syncing) => !syncing);
    }
    await syncOrdersToLive(onReviewRecoveredSales: onReviewRecoveredSales);
  }

  Future<void> syncOrdersToLive({
    VoidCallback? onReviewRecoveredSales,
  }) async {
    if (isLocalMode && isClient) return;
    if (isSyncingOrders.value) return;
    if (_syncService.isSyncing.value) {
      showSafeSnackbar(
        'sync_in_progress'.tr,
        'settings_orders_syncing_wait'.tr,
      );
      return;
    }
    isSyncingOrders.value = true;
    try {
      await _syncService.syncPendingOrders();
      await refreshPendingCount();
      if (uploadPaused && pendingCount.value > 0) {
        showSafeSnackbar(
          'settings_upload_paused'.tr,
          pausedUploadMessage(pendingCount.value),
          duration: const Duration(seconds: 6),
        );
        return;
      }
      _refreshControllers();
      if (recoveredSalesCount.value > 0) {
        showSafeSnackbar(
          'settings_recovered_sales_need_review'.tr,
          'settings_recovered_sales_sync_count'
              .trParams({'count': '${recoveredSalesCount.value}'}),
          duration: const Duration(seconds: 6),
          mainButton: onReviewRecoveredSales == null
              ? null
              : TextButton(
                  onPressed: () {
                    Get.closeAllSnackbars();
                    onReviewRecoveredSales();
                  },
                  child: Text('settings_review_recovered_sales'.tr),
                ),
        );
      } else if (pendingCount.value == 0) {
        showSafeSnackbar(
          'sync_complete'.tr,
          'settings_sales_synced'.tr,
        );
      } else if (syncIssues.isNotEmpty) {
        final issue = syncIssues.first;
        final table = issue.table.isEmpty ? '' : ' · ${issue.table}';
        showSafeSnackbar(
          '${'settings_order_reference'.trParams({'ref': issue.reference})}$table',
          syncIssues.length == 1
              ? issue.localizedReason
              : '${issue.localizedReason} ${'settings_review_all_sync_issues'.trParams({'count': '${syncIssues.length}'})}',
          duration: const Duration(seconds: 5),
          mainButton: TextButton(
            onPressed: () {
              Get.closeAllSnackbars();
              unawaited(viewSyncIssue(issue));
            },
            child: Text('settings_review_order'.tr),
          ),
        );
      } else {
        showSafeSnackbar('settings_sync_partial'.tr, 'settings_sales_pending'.tr);
      }
    } catch (e) {
      debugPrint('Order sync failed: $e');
      showSafeSnackbar('error'.tr, 'settings_order_sync_failed'.tr);
    } finally {
      isSyncingOrders.value = false;
      await refreshPendingCount();
    }
  }
}
