import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/Device_Roles/device_roles.dart';
import 'package:restaurant_pos/app/data/services/api_services.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:restaurant_pos/app/data/services/sync_service.dart';
import 'package:restaurant_pos/app/data/utils/AppState.dart';
import 'package:restaurant_pos/app/modules/cart/controller/cart_controller.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('master cache recovers and resets safely when switching users', () async {
    final directory = await Directory.systemTemp.createTemp('pos_master_sync_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    DatabaseHelper.configureDatabasesDirectory(directory.path);
    await GetStorage.init();
    final db = await DatabaseHelper.instance.database;
    addTearDown(() async {
      Get.reset();
      await DefaultCacheManager().dispose();
      await db.close();
      // GetStorage can recreate its backup while the test directory is deleted.
      for (var attempt = 0; ; attempt++) {
        try {
          await directory.delete(recursive: true);
          break;
        } on FileSystemException {
          if (!await directory.exists()) break;
          if (attempt == 4) rethrow;
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
    });

    Get.put(ApiService());
    final service = SyncService();
    await AppState.updateSession(profile: {'usr_id': 42, 'usr_type': 7});
    expect(AppState.userType, 7);
    expect(GetStorage().read('usr_type'), 7);
    await GetStorage().remove('usr_type');
    expect(AppState.userType, 7);
    expect(await AppState.requiresMasterSync(), isTrue);

    await service.runMasterSync(() async {});
    expect(await AppState.requiresMasterSync(), isFalse);

    final storage = DatabaseHelper.instance;
    await service.runMasterSync(
      () => service.refreshMasterCatalog(
        (staging) => staging.insertCaptains([
          {'ledger_id': 1, 'ledger_name': 'Other captain', 'ledger_pos_usr_id': 8},
          {
            'ledger_id': 5164,
            'ledger_name': 'Captain One ()',
            'ledg_name_only': 'Captain One',
            'ledger_pos_usr_id': '42',
          },
        ]),
        fullRefresh: true,
      ),
    );
    final cart = CartController();
    await cart.loadCaptains();
    expect(cart.selectedCaptainId.value, 5164);
    expect(cart.selectedCaptainName.value, 'Captain One');

    await storage.insertCategories([
      {'id': 'old', 'name': 'Previous menu', 'sort_order': 0},
    ]);
    await storage.saveSetting('unrelated', 'preserved');

    final started = Completer<void>();
    final download = Completer<void>();
    final refresh = service.runMasterSync(
      () => service.refreshMasterCatalog((staging) async {
        await staging.insertCategories([
          {'id': 'failed', 'name': 'Incomplete menu', 'sort_order': 0},
        ]);
        started.complete();
        await download.future;
      }, fullRefresh: true),
    );
    final failure = expectLater(refresh, throwsStateError);
    await started.future;
    expect((await storage.getCategories()).single['id'], 'old');
    expect(await AppState.requiresMasterSync(), isTrue);

    download.completeError(StateError('Connection lost'));
    await failure;
    expect(await AppState.requiresMasterSync(), isTrue);
    expect((await storage.getCategories()).single['id'], 'old');

    await service.runMasterSync(
      () => service.refreshMasterCatalog(
        (staging) => staging.insertCategories([
          {'id': 'new', 'name': 'Complete menu', 'sort_order': 0},
        ]),
        fullRefresh: true,
      ),
    );
    expect(await AppState.requiresMasterSync(), isFalse);
    expect((await storage.getCategories()).single['id'], 'new');
    expect(await storage.getSetting('unrelated'), 'preserved');

    final preferences = GetStorage();
    await preferences.write('branch_token', 'verified-branch');
    await preferences.write('base_url', 'https://example.test/');
    await preferences.write('selected_order_type_id', 2);
    await db.insert('orders', {'uuid': 'pending-sale'});

    await AppState.expireUserSession();
    expect(AppState.isLoggedIn, isFalse);
    await expectLater(
      AppState.updateSession(profile: {'usr_id': 43}),
      throwsStateError,
    );
    expect(await storage.getPendingSyncTotal(), 1);
    expect((await storage.getCategories()).single['id'], 'new');

    await AppState.updateSession(profile: {'usr_id': 42, 'usr_type': 7});
    expect(await storage.getPendingSyncTotal(), 1);
    expect(await storage.getCategories(), isEmpty);
    await db.update('orders', {'is_synced': 1});
    await AppState.expireUserSession();
    expect(AppState.userType, isNull);
    expect(preferences.read('usr_type'), isNull);
    await DeviceConfig.setOperationMode(OperationMode.local);
    await AppState.updateSession(profile: {'usr_id': 43});

    expect(DeviceConfig.operationMode, OperationMode.online);
    expect(AppState.userId, '43');
    expect(AppState.userType, isNull);
    expect(AppState.branchToken, 'verified-branch');
    expect(AppState.serverUrl, 'https://example.test/');
    expect(preferences.read('selected_order_type_id'), isNull);
    expect(await db.query('orders'), isEmpty);
    expect(await AppState.requiresMasterSync(), isTrue);

    await storage.saveSetting('receipt_printer_name', 'Branch printer');
    await storage.saveSetting('local_inv_seq_TEST', '12');
    await db.insert('token_printer_assignments', {'token_printer_id': 1});
    await db.insert('orders', {'uuid': 'branch-pending', 'hub_synced': 0});

    expect(await storage.clearUserData(usesHub: true, clearBranch: true), 1);
    expect(await storage.getSetting('receipt_printer_name'), 'Branch printer');
    expect(await db.query('token_printer_assignments'), hasLength(1));

    await db.update('orders', {'is_synced': 1, 'hub_synced': 1});
    expect(await storage.clearUserData(usesHub: true), 0);
    expect(await storage.getSetting('receipt_printer_name'), 'Branch printer');
    expect(await db.query('token_printer_assignments'), hasLength(1));

    expect(await storage.clearUserData(usesHub: true, clearBranch: true), 0);
    expect(await storage.getSetting('receipt_printer_name'), isNull);
    expect(await db.query('token_printer_assignments'), isEmpty);
    expect(await storage.getSetting('local_inv_seq_TEST'), '12');

    // GetStorage writes its backup asynchronously after flushing the main file.
    final backup = File('${directory.path}/GetStorage.bak');
    var savedProfile = '';
    for (var attempt = 0; attempt < 100; attempt++) {
      if (await backup.exists()) {
        savedProfile = await backup.readAsString();
        if (savedProfile.contains('"usr_id":43')) break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(savedProfile, contains('"usr_id":43'));
  });
}
