import 'dart:async';
import 'dart:developer';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/modules/home/controller/dashboard_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/order_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/printer_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/table_controller.dart';
import 'package:restaurant_pos/helper/snackbar_helper.dart';
import 'package:uuid/uuid.dart';
import '../../../data/Device_Roles/device_roles.dart';
import '../../../data/services/api_services.dart';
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

  Future<void> viewSyncIssue(OrderSyncIssue issue) =>
      Get.find<OrdersController>().openSyncIssue(issue);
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
  final isSyncingOrders = false.obs;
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
    if (isLocalMode && isHost && !isHubServerRunning.value) {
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
    if (ip == null || ip.isEmpty || !DeviceConfig.hasAuthToken) {
      isHubConnected.value = false;
      return false;
    }
    try {
      await LocalHubClient.instance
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
    if (isChangingRole.value || isTestingHubConnection.value) return;
    final newMode = local ? OperationMode.local : OperationMode.online;
    if (!local && isLocalMode && isHost && connectedDevices.isNotEmpty) {
      final confirm = await Get.dialog<bool>(
        AlertDialog(
          title: const Text("Switch to Online Mode?"),
          content: Text(
            "${connectedDevices.length} device(s) are currently connected to this host. "
            "Switching to Online Mode will stop the local server and disconnect them immediately.",
          ),
          actions: [
            TextButton(
              onPressed: () => Get.back(result: false),
              child: const Text("Cancel"),
            ),
            TextButton(
              onPressed: () => Get.back(result: true),
              child: const Text(
                "Switch Anyway",
                style: TextStyle(color: Colors.red),
              ),
            ),
          ],
        ),
      );
      if (confirm != true) return;
    }

    operationMode.value = newMode;
    await DeviceConfig.setOperationMode(newMode);

    if (newMode == OperationMode.local) {
      if (isHost) {
        await startLocalServer();
      } else {
        toggleBackgroundSync(false);
        await verifyConnection();
      }
    } else {
      if (LocalHubServer.instance.isRunning) {
        await LocalHubServer.instance.stop();
        isHubServerRunning.value = false;
      }
    }
    _refreshControllers();
  }

  Future<Map<String, String>?> _scanSubnetForHost({
    required String myDeviceId,
    required int port,
  }) async {
    final String? myIp = await LocalHubNetwork.getLocalIp();
    if (myIp == null) return null;
    final segments = myIp.split('.');
    if (segments.length != 4) return null;
    final prefix = '${segments[0]}.${segments[1]}.${segments[2]}';
    const int chunkSize = 32;
    for (int start = 1; start <= 254; start += chunkSize) {
      final end = math.min(start + chunkSize - 1, 254);
      final candidates = [
        for (int i = start; i <= end; i++)
          if ('$prefix.$i' != myIp) '$prefix.$i',
      ];
      final results = await Future.wait(
        candidates.map((ip) async {
          try {
            final status = await LocalHubClient.instance
                .testConnection(hostIp: ip, port: port)
                .timeout(const Duration(milliseconds: 350));
            return MapEntry(ip, status);
          } catch (_) {
            return null;
          }
        }),
      );
      for (final entry in results) {
        if (entry == null) continue;
        final respondingId = entry.value['hostDeviceId']?.toString();
        if (respondingId != null &&
            respondingId.isNotEmpty &&
            respondingId != myDeviceId) {
          return {'ip': entry.key, 'deviceId': respondingId};
        }
      }
    }
    return null;
  }

  Future<void> becomeHost() async {
    if (AppState.isCaptain || isChangingRole.value) return;
    isChangingRole.value = true;
    try {
      final String myDeviceId = await _getOrCreateDeviceId();
      String? conflictIp;
      final String? knownPeerIp = DeviceConfig.hostIp;
      if (knownPeerIp != null && knownPeerIp.trim().isNotEmpty) {
        try {
          final status = await LocalHubClient.instance
              .testConnection(hostIp: knownPeerIp, port: hostPort.value)
              .timeout(const Duration(seconds: 2));
          final respondingId = status['hostDeviceId']?.toString();
          if (respondingId != null &&
              respondingId.isNotEmpty &&
              respondingId != myDeviceId)
            conflictIp = knownPeerIp;
        } catch (_) {}
      }
      if (conflictIp == null) {
        final scanResult = await _scanSubnetForHost(
          myDeviceId: myDeviceId,
          port: hostPort.value,
        );
        if (scanResult != null) conflictIp = scanResult['ip'];
      }
      if (conflictIp != null) {
        Get.snackbar(
          'Host Already Running',
          'Another device is already acting as the Main Cashier at $conflictIp on this network. Only one host is allowed.',
        );
        return;
      }
      await DeviceConfig.setRole(DeviceRole.server);
      deviceRoleRx.value = DeviceRole.server;
      if (isLocalMode) {
        await startLocalServer();
        _startConnectedDevicesPolling();
      }
      _refreshControllers();
      Get.snackbar(
        'Host Mode Enabled',
        'This device is now the Main Cashier.',
        snackPosition: SnackPosition.BOTTOM,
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
          title: const Text("Switch to Client?"),
          content: Text(
            "${connectedDevices.length} device(s) are currently connected to this host. Switching roles will disconnect them immediately.",
          ),
          actions: [
            TextButton(
              onPressed: () => Get.back(result: false),
              child: const Text("Cancel"),
            ),
            TextButton(
              onPressed: () => Get.back(result: true),
              child: const Text(
                "Switch Anyway",
                style: TextStyle(color: Colors.red),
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
        'Client Mode Enabled',
        'Enter the Main Cashier IP below to connect.',
        snackPosition: SnackPosition.BOTTOM,
      );
    } finally {
      isChangingRole.value = false;
    }
  }

  Future<void> startLocalServer() async {
    if (AppState.isCaptain) return;
    try {
      final String myDeviceId = await _getOrCreateDeviceId();
      final String? probeIp = await LocalHubNetwork.getLocalIp();
      if (probeIp != null) {
        try {
          final status = await LocalHubClient.instance.testConnection(
            hostIp: probeIp,
            port: hostPort.value,
          );
          final String? respondingDeviceId = status['hostDeviceId']?.toString();
          if (respondingDeviceId != null &&
              respondingDeviceId.isNotEmpty &&
              respondingDeviceId != myDeviceId) {
            Get.snackbar(
              'Host Already Running',
              'Another device is already acting as the Main Cashier on this network ($probeIp). Only one host is allowed.',
            );
            return;
          }
        } catch (_) {}
      }
      if (!LocalHubServer.instance.isRunning)
        await LocalHubServer.instance.start();
      isHubServerRunning.value = true;
      final ip = LocalHubServer.instance.hostAddress;
      if (ip != null) {
        hostIp.value = ip;
        await DeviceConfig.setHostIp(ip);
      }
    } catch (e) {
      isHubServerRunning.value = false;
    }
  }

  Future<void> setHostIp(String ip) async {
    final address = ip.trim();
    if (isTestingHubConnection.value || address == hostIp.value) return;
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
        'Host IP Required',
        'Please enter the IP of the Main Cashier.',
        snackPosition: SnackPosition.BOTTOM,
      );
      return;
    }
    try {
      await _connectHub(ip);
      Get.snackbar(
        'Success',
        'Connected to Main Cashier',
        snackPosition: SnackPosition.BOTTOM,
      );
    } catch (_) {
      isHubConnected.value = false;
      Get.snackbar(
        'Connection Failed',
        'Could not reach Main Cashier.',
        snackPosition: SnackPosition.BOTTOM,
      );
    }
  }

  Future<void> reconnectToHub(String ip) => _connectHub(ip);

  Future<void> _connectHub(String ip) async {
    if (!isLocalMode || !isClient || isTestingHubConnection.value) {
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

  void _refreshControllers() {
    if (Get.isRegistered<DashboardController>())
      Get.find<DashboardController>().refreshDashboardData();
    if (Get.isRegistered<TablesController>())
      Get.find<TablesController>().fetchTables();
    if (Get.isRegistered<OrdersController>())
      Get.find<OrdersController>().fetchOrders();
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
      _refreshControllers();
      Get.snackbar(
        'Success',
        'Data synced successfully',
        snackPosition: SnackPosition.BOTTOM,
      );
    } catch (e) {
      Get.snackbar(
        'Error',
        'Failed to sync data: $e',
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
          title: const Text('Order backup check'),
          content: SingleChildScrollView(
            child: Text(
              report == null
                  ? 'No order backup file is available yet.'
                  : '${report.fileName}\n\n'
                    'Orders marked synced: ${report.acknowledgedOrders}\n'
                    'Orders to verify on server: ${report.ordersToVerify}\n'
                    'Payments marked synced: ${report.acknowledgedPayments}\n'
                    'Payments to verify on server: ${report.paymentsToVerify}\n'
                    'Orders marked pending on local hub: ${report.ordersPendingHub}\n\n'
                    'These flags were recorded when the file was created.',
            ),
          ),
          actions: [
            TextButton(onPressed: () => Get.back(), child: const Text('Close')),
          ],
        ),
      );
    } catch (error, stackTrace) {
      log('Order backup check failed', error: error, stackTrace: stackTrace);
      if (!isClosed) {
        showSafeSnackbar(
          'Order backup check failed',
          'Check that the archive and its original encryption key are available.',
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
            TextButton(onPressed: () => Get.back(), child: const Text('Close')),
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
            TextButton(onPressed: () => Get.back(), child: const Text('Cancel')),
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
            TextButton(onPressed: () => Get.back(), child: const Text('Close')),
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
    // 🔥 Fix: Use distinct UUID count so an order + payment count as 1 item
    pendingCount.value = await DatabaseHelper.instance
        .getDistinctUnsyncedCount();
  }

  Future<void> syncOrdersToLive() async {
    if (isLocalMode && isClient) return;
    if (isSyncingOrders.value) return;
    if (_syncService.isSyncing.value) {
      showSafeSnackbar(
        "Sync In Progress",
        "Orders are already syncing. Please wait.",
      );
      return;
    }
    isSyncingOrders.value = true;
    try {
      try {
        final server = Uri.parse(Get.find<ApiService>().baseUrl);
        final socket = await Socket.connect(
          server.host,
          server.port,
          timeout: const Duration(seconds: 5),
        );
        socket.destroy();
      } on SocketException {
        showSafeSnackbar('no_internet'.tr, 'check_network_msg'.tr);
        return;
      }
      await _syncService.syncPendingOrders();
      await refreshPendingCount();
      _refreshControllers();
      if (pendingCount.value == 0) {
        showSafeSnackbar(
          "Sync Complete",
          "All data has been synced to the live server.",
        );
      } else if (syncIssues.isNotEmpty) {
        final issue = syncIssues.first;
        final table = issue.table.isEmpty ? '' : ' · ${issue.table}';
        showSafeSnackbar(
          'Order #${issue.reference}$table',
          syncIssues.length == 1
              ? issue.reason
              : '${issue.reason} See Sync issues for all ${syncIssues.length} orders.',
          duration: const Duration(seconds: 5),
          mainButton: TextButton(
            onPressed: () {
              Get.closeAllSnackbars();
              unawaited(viewSyncIssue(issue));
            },
            child: const Text('Open order'),
          ),
        );
      } else {
        showSafeSnackbar('Sync Partial', 'Some orders or payments are still pending.');
      }
    } catch (e) {
      showSafeSnackbar("Sync Error", "An error occurred: $e");
    } finally {
      isSyncingOrders.value = false;
      await refreshPendingCount();
    }
  }
}
