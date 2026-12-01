import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:get/get_core/src/get_main.dart';
import 'package:get/get_instance/src/extension_instance.dart';
import 'package:get/get_navigation/src/extension_navigation.dart';
import 'package:get_storage/get_storage.dart';
import '../../modules/cart/controller/cart_controller.dart';
import '../../modules/home/controller/dashboard_controller.dart';
import '../../modules/home/controller/order_controller.dart';
import '../../modules/home/controller/printer_controller.dart';
import '../../modules/home/controller/table_controller.dart';
import '../../modules/home/controller/cashier_controller.dart';
import '../../modules/home/controller/settings_controller.dart';
import '../../modules/order_type/controller/order_type_controller.dart';
import '../../modules/home/controller/home_controller.dart';
import '../../routes/app_pages.dart';
import '../models/order_type.dart';
import '../Device_Roles/device_roles.dart';
import '../services/database_helper.dart';
import '../services/local_hub_server.dart';
import '../services/sync_service.dart';

class AppState {
  static final GetStorage _storage = GetStorage();
  static bool get isLoggedIn => _storage.read('user_profile') != null;

  static const _recoveryRequestedKey = 'database_recovery_requested';

  static bool get databaseRecoveryRequested =>
      _storage.read<bool>(_recoveryRequestedKey) ?? false;

  static Future<void> requestDatabaseRecovery() =>
      _storage.write(_recoveryRequestedKey, true);

  static Future<void> clearDatabaseRecoveryRequest() =>
      _storage.remove(_recoveryRequestedKey);
  static String get token =>
      _storage.read('branch_token') ?? _storage.read('mobileapptoken') ?? '';
  static String get companyCode => _storage.read('company_code') ?? '';
  static String get branchToken => token;
  static String get branchName => _storage.read('branch_name') ?? '';
  static String get branchDisName => _storage.read('branch_display_name') ?? '';
  static String get branchAddress => _storage.read('branch_address') ?? '';
  static String get branchMob => _storage.read('branch_mob') ?? '';
  static String get branchPhNo => _storage.read('branch_phone') ?? '';
  static String get branchVat => _storage.read('branch_tin') ?? '';
  static String get cmptoken => _storage.read('cmptoken') ?? '';
  static String get username => _storage.read('usr_name') ?? '';
  static String get userId => _storage.read('usr_id')?.toString() ?? '';

  static int? get userType {
    final profile = _storage.read('user_profile');
    if (profile is! Map) return null;
    final value = _storage.read('usr_type') ?? profile['usr_type'];
    return value == null ? null : int.tryParse(value.toString());
  }

  static bool get isCaptain => userType == 7;

  static List<OrderType> get availableOrderTypes =>
      isCaptain ? const [OrderType.dineIn] : OrderType.values;

  static const _masterSyncKey = 'master_sync_user_id';

  static Future<bool> requiresMasterSync() async {
    final syncedUserId = await DatabaseHelper.instance.getSetting(_masterSyncKey);
    if (syncedUserId != null) {
      return syncedUserId.isEmpty || syncedUserId != userId;
    }

    // Honor the saved state of installations upgraded from GetStorage.
    final legacyUserId = _storage.read('last_synced_user_id')?.toString();
    return _storage.read('is_sync_in_progress') == true ||
        userId.isEmpty ||
        legacyUserId != userId;
  }

  static Future<void> markMasterSyncPending() =>
      DatabaseHelper.instance.saveSetting(_masterSyncKey, '');

  static Future<void> markMasterSyncComplete(String syncedUserId) =>
      DatabaseHelper.instance.saveSetting(_masterSyncKey, syncedUserId);
  static String get serverUrl => _storage.read('base_url') ?? '';
  static String get ledgerId => _storage.read('ledger_id')?.toString() ?? '0';
  static String get cashLedgerId =>
      _storage.read('usr_cash_ledger_id')?.toString() ?? '0';
  static String get bankLedgerId =>
      _storage.read('usr_bank_ledger_id')?.toString() ?? '0';
  static int get cmpTaxType => _storage.read('cmp_tax_type') ?? 1;
  static String get upiId => _storage.read('as_upi_id') ?? '';
  static bool get isUpiEnabled => (_storage.read('as_upi_enable') ?? 0) == 1;

  static String get appLanguage => _storage.read('app_language') ?? 'en';
  static Future<void> setAppLanguage(String lang) async {
    await _storage.write('app_language', lang);
  }

  static OrderType get orderType {
    if (isCaptain) return OrderType.dineIn;
    final int? id = _storage.read('selected_order_type_id');
    if (id == null) return OrderType.dineIn;
    return OrderType.values.firstWhere(
      (e) => e.id == id,
      orElse: () => OrderType.dineIn,
    );
  }

  static set orderType(OrderType type) {
    _storage.write('selected_order_type_id', type.id);
  }

  static bool get isBackgroundSyncEnabled =>
      _storage.read('bg_sync_enabled') ?? true;
  static set isBackgroundSyncEnabled(bool value) =>
      _storage.write('bg_sync_enabled', value);
  static bool isChangingUser = false;
  static int _sessionVersion = 0;
  static int get sessionVersion => _sessionVersion;

  static const _profileKeys = [
    'usr_id',
    'usr_type',
    'usr_name',
    'ledger_id',
    'usr_cash_ledger_id',
    'usr_bank_ledger_id',
  ];

  static const _userCacheKeys = [
    'as_upi_id',
    'as_upi_enable',
    'selected_order_type_id',
    'last_synced_user_id',
    'is_sync_in_progress',
  ];

  static const _branchKeys = [
    'branch_token',
    'mobileapptoken',
    'cmptoken',
    'company_code',
    'base_url',
    'branch_id',
    'branch_name',
    'branch_display_name',
    'branch_address',
    'branch_mob',
    'branch_phone',
    'branch_tin',
    'cmp_tax_type',
    'opening_time_minutes',
    'session_expired_flag',
  ];

  static bool get _usesHub =>
      DeviceConfig.isLocal && DeviceConfig.role == DeviceRole.client;

  static Future<void> updateSession({
    required Map<String, dynamic> profile,
  }) async {
    final id = int.tryParse(profile['usr_id']?.toString() ?? '');
    if (id == null || id <= 0) {
      throw StateError('Login response is missing a valid user ID');
    }

    final isPreviousUser = id.toString() == userId;
    isChangingUser = true;
    _sessionVersion++;
    try {
      final pending = await DatabaseHelper.instance.clearUserData(
        usesHub: _usesHub,
        keepPendingSales: isPreviousUser,
      );
      if (pending > 0 && !isPreviousUser) {
        throw StateError('Sign in as the previous user to sync pending sales.');
      }
      await _clearUserStorage();
      await DeviceConfig.setOperationMode(OperationMode.online);
      for (final key in _profileKeys) {
        await _storage.write(key, profile[key]);
      }
      await _storage.write('user_profile', profile);
      if (isCaptain) await LocalHubServer.instance.stop();
    } finally {
      isChangingUser = false;
    }
  }

  static Future<void> expireUserSession() async {
    await _storage.remove('user_profile');
    await _storage.remove('usr_type');
  }

  static Future<void> _clearUserStorage() async {
    await _storage.remove('user_profile');
    for (final key in [..._profileKeys, ..._userCacheKeys]) {
      await _storage.remove(key);
    }

    // Clear cached network images and in-memory image cache
    try {
      await DefaultCacheManager().emptyCache();
    } catch (e) {
      debugPrint("Error clearing image cache: $e");
    }
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  }

  static void _disposeUserControllers() {
    // Clear GetX controllers
    try {
      if (Get.isRegistered<CartController>()) {
        Get.delete<CartController>(force: true);
      }
      if (Get.isRegistered<OrdersController>()) {
        Get.delete<OrdersController>(force: true);
      }
      if (Get.isRegistered<DashboardController>()) {
        Get.delete<DashboardController>(force: true);
      }
      if (Get.isRegistered<TablesController>()) {
        Get.delete<TablesController>(force: true);
      }
      if (Get.isRegistered<PrinterController>()) {
        Get.delete<PrinterController>(force: true);
      }
      if (Get.isRegistered<OrderTypeController>()) {
        Get.delete<OrderTypeController>(force: true);
      }
      if (Get.isRegistered<HomeController>()) {
        Get.delete<HomeController>(force: true);
      }
      if (Get.isRegistered<SettingsController>()) {
        Get.delete<SettingsController>(force: true);
      }
      if (Get.isRegistered<CashierController>()) {
        Get.delete<CashierController>(force: true);
      }
    } catch (e) {
      debugPrint("Error deleting controllers: $e");
    }
  }

  static Future<void> logout() => _logout(clearBranch: false);

  static Future<void> logoutBranch() => _logout(clearBranch: true);

  static Future<void> _logout({required bool clearBranch}) async {
    if (isChangingUser || !isLoggedIn) return;
    final sync = Get.find<SyncService>();
    if (sync.isMasterSyncing.value ||
        sync.isSyncing.value ||
        sync.isHubSyncing.value ||
        LocalHubServer.instance.hasActiveDataRequests) {
      Get.snackbar(
        'Sync in progress',
        'Wait for sync to finish before signing out.',
      );
      return;
    }

    isChangingUser = true;
    _sessionVersion++;
    late final int pending;
    try {
      pending = await DatabaseHelper.instance.clearUserData(
        usesHub: _usesHub,
        clearBranch: clearBranch,
      );
      if (pending == 0) {
        await _clearUserStorage();
        if (clearBranch) {
          LocalHubServer.instance.clearRegistrations();
          await DeviceConfig.clearDeviceConfig();
          for (final key in _branchKeys) {
            await _storage.remove(key);
          }
        }
        sync.orderSyncIssues.clear();
        sync.masterSyncProgress.value = 0.0;
        final removedRoutes = <Future<dynamic>>{};
        Get.offAllNamed<void>(
          Routes.AUTH,
          predicate: (route) {
            if (route is TransitionRoute<dynamic>) {
              removedRoutes.add(route.completed);
            }
            return false;
          },
        );
        await Future.wait(removedRoutes);
        _disposeUserControllers();
      }
    } catch (error) {
      debugPrint('Unable to complete logout: $error');
      Get.snackbar(
        'Logout failed',
        clearBranch
            ? 'Could not clear the local branch registration.'
            : 'Could not clear the local user session.',
      );
      return;
    } finally {
      isChangingUser = false;
    }

    if (pending == 0) return;
    await Get.dialog(
      AlertDialog(
        title: const Text('Cannot log out'),
        content: Text('$pending order/payment(s) still need to sync.'),
        actions: [
          TextButton(onPressed: () => Get.back(), child: const Text('OK')),
          TextButton(
            onPressed: () async {
              Get.back();
              try {
                if (_usesHub) {
                  await sync.syncPendingHubOrders();
                } else {
                  await sync.syncPendingOrders();
                }
                final left = await DatabaseHelper.instance.getPendingSyncTotal(
                  usesHub: _usesHub,
                );
                if (left == 0) {
                  await _logout(clearBranch: clearBranch);
                } else {
                  Get.snackbar('Sync incomplete', '$left item(s) still pending.');
                }
              } catch (error) {
                Get.snackbar(
                  'Sync incomplete',
                  'Check the connection and try again.',
                );
              }
            },
            child: const Text('Sync now'),
          ),
        ],
      ),
    );
  }
}