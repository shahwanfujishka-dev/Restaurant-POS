import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:get/get_core/src/get_main.dart';
import 'package:get/get_instance/src/extension_instance.dart';
import 'package:get/get_navigation/src/extension_navigation.dart';
import 'package:get/get_utils/src/extensions/internacionalization.dart';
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

class PendingSalesSignInError extends StateError {
  PendingSalesSignInError(this.count, {required bool previousUserKnown})
    : super(
        'This device has $count unsynced '
        '${count == 1 ? 'order or payment' : 'orders or payments'}. '
        '${previousUserKnown ? 'To sync them, sign in with the previous account on its original branch.' : 'The previous sign-in details are missing from this device.'}',
      );

  final int count;
}

enum _PendingLogoutAction { sync, discard }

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
  static String? get branchPhotoUrl => _storage.read<String>('branch_photo');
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

  static int? get branchId =>
      int.tryParse(_storage.read('branch_id')?.toString() ?? '');

  static String? get branchScope {
    final id = _storage.read('branch_id')?.toString() ?? '';
    if (branchToken.isEmpty || serverUrl.isEmpty || companyCode.isEmpty || id.isEmpty) {
      return null;
    }
    return jsonEncode([serverUrl, companyCode, id]);
  }

  static Future<bool> hasBranchCatalog() async {
    final scope = branchScope;
    return scope != null &&
        await DatabaseHelper.instance.getSetting(DatabaseHelper.branchCatalogKey) == scope;
  }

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
    if (id == null) return OrderType.delivery;
    return OrderType.values.firstWhere(
      (e) => e.id == id,
      orElse: () => OrderType.delivery,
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
    'branch_photo',
    'branch_mob',
    'branch_phone',
    'branch_tin',
    'cmp_tax_type',
    'opening_time_minutes',
    'session_expired_flag',
  ];

  static bool get _usesHub =>
      DeviceConfig.isLocal && DeviceConfig.role == DeviceRole.client;

  static Future<bool> prepareBranchChange() async {
    if (isLoggedIn || isChangingUser) return false;
    isChangingUser = true;
    _sessionVersion++;
    try {
      final pending = await DatabaseHelper.instance.clearUserData(
        usesHub: _usesHub,
        clearBranch: true,
      );
      if (pending != 0) return false;
      await _clearUserStorage();
      LocalHubServer.instance.clearRegistrations();
      await DeviceConfig.clearDeviceConfig();
      for (final key in _branchKeys) {
        await _storage.remove(key);
      }
      return true;
    } finally {
      isChangingUser = false;
    }
  }

  static Future<void> updateSession({
    required Map<String, dynamic> profile,
    int? confirmedDiscardCount,
  }) async {
    final id = int.tryParse(profile['usr_id']?.toString() ?? '');
    if (id == null || id <= 0) {
      throw StateError('Login response is missing a valid user ID');
    }

    final previousUserId = userId;
    final isPreviousUser = id.toString() == previousUserId;
    isChangingUser = true;
    _sessionVersion++;
    try {
      final pending = await DatabaseHelper.instance.clearUserData(
        usesHub: _usesHub,
        branchScope: branchScope,
        keepPendingSales: isPreviousUser,
        confirmedDiscardCount: confirmedDiscardCount,
      );
      if (pending > 0 && !isPreviousUser) {
        throw PendingSalesSignInError(
          pending,
          previousUserKnown: previousUserId.isNotEmpty,
        );
      }
      await _clearUserStorage();
      await DeviceConfig.setOperationMode(OperationMode.online);
      for (final key in _profileKeys) {
        await _storage.write(key, profile[key]);
      }
      await _storage.write('user_profile', profile);
      await LocalHubServer.instance.stop();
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

  static bool _logoutInProgress = false;

  static Future<void> logout() => _confirmLogout(clearBranch: false);

  static Future<void> logoutBranch() => _confirmLogout(clearBranch: true);

  static Future<void> _confirmLogout({required bool clearBranch}) async {
    if (_logoutInProgress || isChangingUser || !isLoggedIn) return;
    _logoutInProgress = true;
    try {
      final pending = await DatabaseHelper.instance.getPendingSyncTotal(
        usesHub: _usesHub,
      );
      if (pending > 0 && !clearBranch) {
        await _resolvePendingLogout(pending, clearBranch: false);
        return;
      }
      final confirmed = await Get.dialog<bool>(
        AlertDialog(
          icon: Icon(clearBranch ? Icons.storefront_outlined : Icons.logout),
          title: Text((clearBranch ? 'branch_logout' : 'confirm_logout').tr),
          content: Text((clearBranch ? 'branch_logout_msg' : 'logout_msg').tr),
          actions: [
            TextButton(
              onPressed: () => Get.back(result: false),
              child: Text('cancel'.tr),
            ),
            FilledButton(
              onPressed: () => Get.back(result: true),
              child: Text('sign_out'.tr),
            ),
          ],
        ),
      );
      if (confirmed == true) await _logout(clearBranch: clearBranch);
    } catch (error) {
      debugPrint('Unable to check pending sales for logout: $error');
      Get.snackbar('logout_failed'.tr, 'logout_check_failed'.tr);
    } finally {
      _logoutInProgress = false;
    }
  }

  static Future<void> _logout({
    required bool clearBranch,
    int? confirmedDiscardCount,
  }) async {
    if (isChangingUser || !isLoggedIn) return;
    final sync = Get.find<SyncService>();
    if (sync.switchingOnline ||
        sync.isMasterSyncing.value ||
        sync.isSyncing.value ||
        sync.isHubSyncing.value ||
        LocalHubServer.instance.hasActiveDataRequests) {
      Get.snackbar(
        'sync_in_progress'.tr,
        'settings_logout_sync_wait'.tr,
      );
      return;
    }

    isChangingUser = true;
    _sessionVersion++;
    late final int pending;
    try {
      pending = await DatabaseHelper.instance.clearUserData(
        usesHub: _usesHub,
        branchScope: branchScope,
        clearBranch: clearBranch,
        confirmedDiscardCount: confirmedDiscardCount,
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
        'logout_failed'.tr,
        clearBranch
            ? 'settings_branch_logout_failed'.tr
            : 'settings_user_logout_failed'.tr,
      );
      return;
    } finally {
      isChangingUser = false;
    }

    if (pending == 0) return;
    if (confirmedDiscardCount != null) {
      Get.snackbar('pending_logout_title'.tr, 'logout_sales_changed'.tr);
      return;
    }
    await _resolvePendingLogout(pending, clearBranch: clearBranch);
  }

  static Future<void> _resolvePendingLogout(
    int pending, {
    required bool clearBranch,
  }) async {
    final count = {'count': '$pending'};
    final action = await Get.dialog<_PendingLogoutAction>(
      AlertDialog(
        icon: const Icon(Icons.sync_problem),
        title: Text('pending_logout_title'.tr),
        content: Text(
          (clearBranch ? 'pending_logout_msg' : 'pending_logout_user_msg')
              .trParams(count),
        ),
        actions: [
          TextButton(
            onPressed: () => Get.back(),
            child: Text('stay_signed_in'.tr),
          ),
          if (!clearBranch)
            TextButton(
              onPressed: () => Get.back(result: _PendingLogoutAction.discard),
              child: Text('discard_and_sign_out'.tr),
            ),
          FilledButton(
            onPressed: () => Get.back(result: _PendingLogoutAction.sync),
            child: Text('sync_and_sign_out'.tr),
          ),
        ],
      ),
    );
    if (action == _PendingLogoutAction.discard) {
      final confirmed = await Get.dialog<bool>(
        AlertDialog(
          title: Text('confirm_discard_sales'.tr),
          content: Text('confirm_discard_sales_msg'.trParams(count)),
          actions: [
            TextButton(
              onPressed: () => Get.back(result: false),
              child: Text('cancel'.tr),
            ),
            Builder(
              builder: (context) => FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: Theme.of(context).colorScheme.error,
                  foregroundColor: Theme.of(context).colorScheme.onError,
                ),
                onPressed: () => Get.back(result: true),
                child: Text('discard_and_sign_out'.tr),
              ),
            ),
          ],
        ),
      );
      if (confirmed == true) {
        await _logout(clearBranch: false, confirmedDiscardCount: pending);
      }
    } else if (action == _PendingLogoutAction.sync) {
      final sync = Get.find<SyncService>();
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
          Get.snackbar(
            'logout_sync_incomplete'.tr,
            'logout_pending_remaining'.trParams({'count': '$left'}),
          );
        }
      } catch (error) {
        Get.snackbar('logout_sync_incomplete'.tr, 'logout_sync_retry'.tr);
      }
    }
  }
}