import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/Device_Roles/device_roles.dart';
import 'package:restaurant_pos/app/data/services/api_endpoints.dart';
import 'package:restaurant_pos/app/data/services/api_services.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:restaurant_pos/app/data/services/sync_service.dart';
import 'package:restaurant_pos/app/data/utils/AppState.dart';
import 'package:restaurant_pos/app/modules/auth/controllers/sync_controller.dart';
import 'package:restaurant_pos/app/modules/cart/controller/cart_controller.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _RepeatSyncApi extends ApiService {
  bool updated = false;
  bool rejectBranchProducts = false;
  bool shareWorkspace = false;
  final branchRequests = <String>[];
  final employeeRequests = <String>[];
  bool categoryCursorAvailable = true;
  bool categoryRowTimeAvailable = false;
  bool addedCategoryAvailable = false;
  bool productsUnchanged = false;
  bool productCursorAvailable = true;
  bool vegetableCurryDisabled = false;
  final productRequests = <(Object?, Object?, Object?)>[];
  final pageRequests = <(String, int, Object?)>[];

  @override
  Future<Response> postForMasterSync(
    String path, {
    required Map<String, dynamic> data,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    if (AppState.isLoggedIn) employeeRequests.add(path);
    if (!AppState.isLoggedIn) {
      expect(data.containsKey('usr_id'), isFalse);
      branchRequests.add(path);
      if (rejectBranchProducts && path == ApiEndpoints.getProducts) {
        throw StateError('Authentication required');
      }
    }
    final partNo = data['part_no'];
    const paginatedPaths = {
      ApiEndpoints.downloadCategories,
      ApiEndpoints.downloadCustomers,
      ApiEndpoints.getProductUnitsAndAddons,
    };
    if (partNo is int && paginatedPaths.contains(path)) {
      pageRequests.add((path, partNo, data['sync_time']));
    }
    final isProductRequest = path == ApiEndpoints.getProducts;
    if (isProductRequest) {
      productRequests.add((
        data['category_id'],
        data['fav_id'],
        data['sync_time'],
      ));
    }
    final Object rows = switch (path) {
      ApiEndpoints.getProducts when productsUnchanged && data['sync_time'] != '' => [],
      ApiEndpoints.downloadCategories when addedCategoryAvailable => [
        {
          'cat_id': 70,
          'cat_name': 'ANAS!',
          'cat_flag': 1,
          'cat_pos': 1,
          'cat_tax_cat_id': 3,
          'server_sync_flag': 0,
          'server_sync_time': 261207174503301269,
          'local_sync_time': 0,
          'cat_token_printer': 2,
        },
      ],
      ApiEndpoints.downloadCategories when updated => [
        {
          'cat_id': 69,
          'cat_pos': 1,
          'cat_name': 'TEST SDSDS',
          'cat_flag': 1,
          'server_sync_flag': 0,
          if (categoryRowTimeAvailable)
            'server_sync_time': 261207172921135223,
          'cat_token_printer': '7',
        },
      ],
      ApiEndpoints.downloadCategories => switch (partNo) {
        0 => List.generate(1000, (i) => {'cat_id': i + 100, 'cat_pos': 0}),
        _ => [],
      },
      ApiEndpoints.getVatType => {'vat_type': 0},
      ApiEndpoints.getCaptains => [
        {'ledger_id': 15, 'ledger_name': 'Original captain'},
        if (updated) {'ledger_id': 16, 'ledger_name': 'New captain'},
      ],
      ApiEndpoints.downloadCustomers => [
        if (updated) {'cust_id': 21, 'name': 'New customer'},
      ],
      ApiEndpoints.getTables when !AppState.isLoggedIn => [
        {'ra_id': 1, 'ra_prcgrp_id': 15}, {'ra_id': 2, 'ra_prcgrp_id': 15},
      ],
      ApiEndpoints.listFavorites => [
        if (productsUnchanged) {'favp_id': 11, 'favp_name': 'jacket'},
        if (updated) {'fav_id': 1, 'fav_name': 'Favorites'},
      ],
      ApiEndpoints.getProducts when updated && data['fav_id'] == 1 => [
        if (!productsUnchanged) {'prd_id': 31, 'prd_name': 'Vegetable curry'},
        if (productsUnchanged && data['sync_time'] == '')
          {'prd_id': 32, 'prd_name': 'Chicken curry'},
      ],
      ApiEndpoints.getProducts when updated && data['category_id'] == 69 => [
        if (!vegetableCurryDisabled)
          {'prd_id': 31, 'prd_name': 'Vegetable curry', 'prd_is_veg': 1,
            'server_sync_time': '261207172921135223'},
        {'prd_id': 32, 'prd_name': 'Chicken curry', 'prd_is_veg': 2},
      ],
      _ => [],
    };
    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
      data: {
        'data': rows,
        if (shareWorkspace && !AppState.isLoggedIn && path == ApiEndpoints.getTables)
          'branch_shared_endpoints': [
            ApiEndpoints.getTables, ApiEndpoints.listFavorites,
            ApiEndpoints.getBranchCashAccounts, ApiEndpoints.getBranchBankAccounts,
            ApiEndpoints.listSoldOrders, ApiEndpoints.getCaptains, ApiEndpoints.getUpiSettings,
          ],
        if (paginatedPaths.contains(path) &&
            (path != ApiEndpoints.downloadCategories || categoryCursorAvailable))
          'sync_time': 'cursor:$path:$partNo',
        if (isProductRequest && productCursorAvailable)
          'sync_time': 'products:${data['category_id']}:${data['fav_id']}',
      },
    );
  }
}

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
      // GetStorage writes backup files asynchronously after flushing storage.
      await Future<void>.delayed(const Duration(milliseconds: 50));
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

    final api = _RepeatSyncApi();
    Get.put<ApiService>(api);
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
        await staging.saveSetting(
          'master_sync_time:${ApiEndpoints.downloadCategories}',
          'unpublished-checkpoint',
        );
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
    expect(
      await storage.getSetting('master_sync_time:${ApiEndpoints.downloadCategories}'),
      isNull,
    );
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

    final liveCart = Get.put(CartController());
    await service.syncMasterData();
    expect(liveCart.captainsList.map((row) => row['ledger_id']), [15]);
    expect(await storage.getProducts(), isEmpty);
    expect(api.pageRequests, unorderedEquals([
      (ApiEndpoints.downloadCategories, 0, ''),
      (ApiEndpoints.downloadCategories, 1, ''),
      (ApiEndpoints.downloadCustomers, 0, ''),
      (ApiEndpoints.getProductUnitsAndAddons, 0, ''),
    ]));
    api.pageRequests.clear();
    expect(api.productRequests, [(null, null, '')]);
    api.productRequests.clear();

    await storage.insertCustomers([
      {'cust_id': 20, 'name': 'Local customer'},
    ]);
    api.updated = true;
    await service.syncMasterData();

    expect(liveCart.captainsList.map((row) => row['ledger_id']), [15, 16]);
    expect(api.pageRequests, unorderedEquals([
      (ApiEndpoints.downloadCategories, 0,
        'cursor:${ApiEndpoints.downloadCategories}:1'),
      (ApiEndpoints.downloadCustomers, 0,
        'cursor:${ApiEndpoints.downloadCustomers}:0'),
      (ApiEndpoints.getProductUnitsAndAddons, 0,
        'cursor:${ApiEndpoints.getProductUnitsAndAddons}:0'),
    ]));
    final categories = await storage.getCategories();
    expect(categories, hasLength(1001));
    expect(categories.last['token_printer_id'], 7);
    final products = await storage.getProducts(categoryId: '69');
    expect(products.map((row) => row['is_veg']), [1, 2]);
    final favorites = await storage.getFavoriteProducts(1, 0);
    expect(favorites.single['category_id'], '69');
    expect(favorites.single['is_veg'], 1);
    expect(api.productRequests, [
      (null, null, 'products:null:null'),
      (69, null, ''),
      (null, 1, ''),
    ]);

    api.productRequests.clear();
    api.productsUnchanged = true;
    api.categoryCursorAvailable = false;
    await service.syncMasterData();
    expect(api.productRequests, [
      (null, null, 'products:null:null'),
      (69, null, 'products:69:null'),
      (69, null, ''),
      (null, 11, ''),
      (null, 1, 'products:null:1'),
      (null, 1, ''),
    ]);
    expect(await storage.getProducts(categoryId: '69'), hasLength(2));
    final favoriteGroups = await storage.getFavorites();
    expect(favoriteGroups.map((row) => row['name']), ['jacket', 'Favorites']);
    expect(await storage.getFavoriteProducts(11, 0), isEmpty);
    final updatedFavorites = await storage.getFavoriteProducts(1, 0);
    expect(updatedFavorites.map((row) => row['id']), ['32']);
    api.vegetableCurryDisabled = true;
    await service.syncMasterData();
    expect((await storage.getProducts()).map((row) => row['id']), ['32']);
    expect((await storage.searchProducts('Vegetable')), isEmpty);
    expect((await storage.getFavoriteProducts(1, 0)).map((row) => row['id']), ['32']);

    api.vegetableCurryDisabled = false;
    api.productCursorAvailable = false;
    await service.syncMasterData();
    api.productRequests.clear();
    await service.syncMasterData();
    expect(api.productRequests, contains((69, null, '261207172921135223')));
    expect(api.productRequests, contains((null, 1, 'products:null:1')));
    expect((await storage.getProducts(categoryId: '69')).map((row) => row['id']),
        ['31', '32']);

    final customers = await db.query('customers', orderBy: 'cust_id');
    expect(customers.map((row) => row['name']), [
      'Local customer',
      'New customer',
    ]);

    api.pageRequests.clear();
    api.categoryRowTimeAvailable = true;
    await service.syncMasterData();
    Iterable<(String, int, Object?)> categoryRequests() => api.pageRequests
        .where((request) => request.$1 == ApiEndpoints.downloadCategories);
    expect(categoryRequests(), [(ApiEndpoints.downloadCategories, 0, '')]);
    final category = (await storage.getCategories()).single;
    expect(category['id'], '69');
    expect(category['name'], 'TEST SDSDS');
    expect(category['cat_pos'], '1');

    api.pageRequests.clear();
    api.addedCategoryAvailable = true;
    await service.syncMasterData();
    expect(categoryRequests(), [
      (ApiEndpoints.downloadCategories, 0, '261207172921135223'),
    ]);
    final updatedCategories = await storage.getCategories();
    expect(updatedCategories.map((row) => row['id']), ['69', '70']);
    expect(updatedCategories.last['name'], 'ANAS!');
    expect(updatedCategories.last['cat_pos'], '1');
    expect(updatedCategories.last['token_printer_id'], 2);

    api.pageRequests.clear();
    api.productRequests.clear();
    await service.syncMasterData();
    final noServerTime = api.productRequests.firstWhere((r) => r.$1 == 70);
    expect(noServerTime.$3, matches(RegExp(r'^\d{18}$')));
    expect(categoryRequests(), [
      (ApiEndpoints.downloadCategories, 0, '261207174503301269'),
    ]);

    await db.insert('orders', {'uuid': 'sale-after-preferences-erased'});
    await db.insert('payments', {
      'order_uuid': 'sale-after-preferences-erased',
    });
    await preferences.erase();

    final nextProfile = {'usr_id': 44};
    await expectLater(
      AppState.updateSession(profile: nextProfile),
      throwsA(
        isA<PendingSalesSignInError>()
            .having((error) => error.count, 'count', 2)
            .having(
              (error) => error.message,
              'message',
              contains('previous sign-in details are missing'),
            ),
      ),
    );
    expect(AppState.isLoggedIn, isFalse);
    expect(await storage.getPendingSyncTotal(), 2);

    await expectLater(
      AppState.updateSession(profile: nextProfile, confirmedDiscardCount: 1),
      throwsA(isA<PendingSalesSignInError>()),
    );
    expect(await storage.getPendingSyncTotal(), 2);

    await AppState.updateSession(profile: nextProfile, confirmedDiscardCount: 2);
    expect(AppState.userId, '44');
    expect(await storage.getPendingSyncTotal(), 0);
    expect(await db.query('orders'), isEmpty);
    expect(await db.query('payments'), isEmpty);

    // GetStorage writes its backup asynchronously after flushing the main file.
    final backup = File('${directory.path}/GetStorage.bak');
    var savedProfile = '';
    for (var attempt = 0; attempt < 100; attempt++) {
      if (await backup.exists()) {
        savedProfile = await backup.readAsString();
        if (savedProfile.contains('"user_profile":{"usr_id":44}')) break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(savedProfile, contains('"user_profile":{"usr_id":44}'));

    await AppState.expireUserSession();
    await preferences.write('company_code', 'TEST');
    await preferences.write('branch_id', '1');
    await preferences.write('branch_token', 'verified-branch');
    await preferences.write('base_url', 'https://example.test/');
    Get.put<SyncService>(service);
    api.updated = true;
    api.addedCategoryAvailable = false;
    api.vegetableCurryDisabled = false;
    api.rejectBranchProducts = true;
    await expectLater(
      SyncController(purpose: SyncPurpose.branch).prepareBranch(),
      throwsA(anything),
    );
    expect(await AppState.hasBranchCatalog(), isFalse);
    api.rejectBranchProducts = false;
    await SyncController(purpose: SyncPurpose.branch).prepareBranch();
    expect(api.branchRequests, isNot(contains(ApiEndpoints.listSoldOrders)));
    api.employeeRequests.clear();
    await AppState.updateSession(profile: {'usr_id': 44});
    expect(await SyncController.prepareUserLogin(), isTrue);
    expect(api.employeeRequests, containsAll([
      ApiEndpoints.getTables, ApiEndpoints.listFavorites, ApiEndpoints.listSoldOrders,
      ApiEndpoints.getBranchCashAccounts, ApiEndpoints.getBranchBankAccounts,
      ApiEndpoints.getCaptains, ApiEndpoints.getUpiSettings,
    ]));
    await AppState.expireUserSession();

    api.shareWorkspace = true;
    await SyncController(purpose: SyncPurpose.branch).prepareBranch();
    expect(api.branchRequests, contains(ApiEndpoints.getProducts));
    expect(api.branchRequests, contains(ApiEndpoints.listFavorites));
    expect(api.branchRequests, contains(ApiEndpoints.getTables));
    expect(await db.query('products', where: 'price_group_id = 15'), isNotEmpty);
    expect(await AppState.hasBranchCatalog(), isTrue);
    expect(await db.query('products'), isNotEmpty);
    expect(api.branchRequests, containsAll([
      ApiEndpoints.getBranchCashAccounts, ApiEndpoints.getBranchBankAccounts,
      ApiEndpoints.listSoldOrders, ApiEndpoints.getCaptains, ApiEndpoints.getUpiSettings,
    ]));
    api.employeeRequests.clear();
    for (final user in [45, 46]) {
      api.pageRequests.clear();
      api.productRequests.clear();
      await AppState.updateSession(profile: {'usr_id': user});
      expect(await db.query('favorites'), isEmpty);
      expect(await SyncController.prepareUserLogin(), isTrue);
      expect(api.employeeRequests, isEmpty);
      expect(await db.query('areas'), hasLength(2));
      expect(await AppState.requiresMasterSync(), isFalse);
      expect(await db.query('products'), isNotEmpty);
      expect(await db.query('favorites'), isNotEmpty);
      expect(api.pageRequests, isEmpty);
      expect(api.productRequests, isEmpty);
      expect(await db.query('products', where: 'price_group_id = 15'), isNotEmpty);
      expect(await storage.getFavoriteProducts(1, 15), isNotEmpty);
      await AppState.expireUserSession();
    }
    api.rejectBranchProducts = true;
    await expectLater(
      SyncController(purpose: SyncPurpose.branch).prepareBranch(),
      throwsA(anything),
    );
    expect(await AppState.hasBranchCatalog(), isTrue);
    expect(await db.query('products'), isNotEmpty);
    await preferences.write('branch_id', '2');
    expect(await AppState.hasBranchCatalog(), isFalse);
    await AppState.updateSession(profile: {'usr_id': 47});
    expect(await db.query('products'), isEmpty);
  });
}
