import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_storage/get_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:restaurant_pos/app/data/Device_Roles/device_roles.dart';
import 'package:restaurant_pos/app/data/services/api_endpoints.dart';
import 'package:restaurant_pos/app/data/services/api_services.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:restaurant_pos/app/data/services/sync_service.dart';
import 'package:restaurant_pos/app/data/utils/AppState.dart';
import 'package:restaurant_pos/app/modules/cart/controller/cart_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/dashboard_controller.dart';
import 'package:restaurant_pos/app/modules/home/views/dashoard/models/dashboard_models.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    final directory = await Directory.systemTemp.createTemp('pos_dashboard_');
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      pathProvider,
      (_) async => directory.path,
    );
    addTearDown(() => messenger.setMockMethodCallHandler(pathProvider, null));
    await GetStorage.init();
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    DatabaseHelper.configureDatabasesDirectory(directory.path);
    final db = await DatabaseHelper.instance.database;
    addTearDown(() async {
      Get.reset();
      await db.close();
      await directory.delete(recursive: true);
    });
  });

  tearDown(Get.reset);

  test('an open dashboard shows newly synced categories and favorites', () async {
    await AppState.updateSession(profile: {'usr_id': 42});
    Get.put<ApiService>(_EmptyDashboardApi());
    Get.put<CartController>(_CartWithoutCaptainLoad());
    final sync = Get.put<SyncService>(_SyncWithoutPolling());
    final storage = DatabaseHelper.instance;
    await storage.insertCategories([
      {'id': '69', 'name': 'TEST SDSDS', 'cat_pos': '1', 'sort_order': 0},
    ]);
    final dashboard = Get.put(DashboardController());

    Future<void> waitForCategory(String id) async {
      if (dashboard.categories.any((category) => category.id == id)) return;
      final found = Completer<void>();
      final worker = ever(dashboard.categories, (_) {
        if (!found.isCompleted &&
            dashboard.categories.any((category) => category.id == id)) {
          found.complete();
        }
      });
      try {
        await found.future.timeout(const Duration(seconds: 5));
      } finally {
        worker.dispose();
      }
    }

    await waitForCategory('69');
    await sync.refreshMasterCatalog((staging) async {
      await staging.insertCategories([
        {'id': '69', 'name': 'TEST SDSDS', 'cat_pos': '1', 'sort_order': 0},
        {'id': '70', 'name': 'ANAS!', 'cat_pos': '1', 'sort_order': 1},
      ]);
      await staging.insertFavorites([
        {'id': 11, 'name': 'jacket', 'image': ''},
      ]);
    }, fullRefresh: true);
    expect(dashboard.favorites.single.name, 'jacket');
    await waitForCategory('70');
    if (dashboard.isLoadingProducts.value) {
      final finished = Completer<void>();
      final worker = ever(dashboard.isLoadingProducts, (bool loading) {
        if (!loading && !finished.isCompleted) finished.complete();
      });
      try {
        await finished.future.timeout(const Duration(seconds: 5));
      } finally {
        worker.dispose();
      }
    }

    expect(dashboard.categories.map((category) => category.name), [
      'All',
      'TEST SDSDS',
      'ANAS!',
    ]);
  });

  test('an older product response cannot replace the current search', () async {
    final api = _PendingProductApi();
    Get.put<ApiService>(api);
    Get.put<CartController>(_CartWithoutCaptainLoad());
    Get.put<SyncService>(_SyncWithoutPolling());
    final dashboard = DashboardController();

    dashboard.searchKeyword.value = 'Soup';
    final older = dashboard.fetchProducts();
    await api.called('Soup');

    dashboard.searchKeyword.value = 'Rice';
    final newer = dashboard.fetchProducts();
    await api.called('Rice');

    api.complete('Rice', 2);
    await newer;
    expect(dashboard.filteredFoodItems.single.name, 'Rice');
    expect(dashboard.isLoadingProducts.value, isFalse);

    api.complete('Soup', 1);
    await older;
    expect(dashboard.filteredFoodItems.single.name, 'Rice');

    dashboard.searchKeyword.value = 'Salad';
    final superseded = dashboard.fetchProducts();
    await api.called('Salad');
    dashboard.searchKeyword.value = 'Pasta';
    final current = dashboard.fetchProducts();
    await api.called('Pasta');

    api.complete('Salad', 3);
    await superseded;
    expect(dashboard.isLoadingProducts.value, isTrue);

    api.complete('Pasta', 4);
    await current;
    expect(dashboard.filteredFoodItems.single.name, 'Pasta');
    expect(dashboard.isLoadingProducts.value, isFalse);
  });

  test('missing synced details reuse the server response per price group', () async {
    final api = _ProductDetailsApi();
    Get.put<ApiService>(api);
    final cart = Get.put<CartController>(_CartWithoutCaptainLoad());
    cart.selectedTableId.value = '1';
    Get.put<SyncService>(_SyncWithoutPolling());
    final dashboard = DashboardController();
    final product = FoodItemModel(
      id: '321',
      name: 'Rice',
      categoryId: '',
      price: 10,
      prd_tax: 0,
      image: '',
      unitDisplay: 'Each',
    );

    Future<void> tapProduct() async {
      final finished = Completer<void>();
      final worker = ever(dashboard.isLoadingDetails, (bool loading) {
        if (!loading && !finished.isCompleted) finished.complete();
      });
      try {
        dashboard.onProductTapped(product);
        await finished.future.timeout(const Duration(seconds: 5));
      } finally {
        worker.dispose();
      }
    }

    await tapProduct();
    await tapProduct();
    expect(api.requests, 1);
    expect(cart.totalItemsCount, 2);

    cart.selectedPriceGroupId.value++;
    await tapProduct();
    expect(api.requests, 2);
    expect(cart.totalItemsCount, 3);
  });

  test('local dashboard removes products missing from the host catalog', () async {
    final preferences = GetStorage();
    final settings = {
      'operation_mode': OperationMode.local.name,
      'device_role_override': DeviceRole.client.name,
      'host_ip': '127.0.0.1',
      'host_port': 8080,
      'hub_auth_token': 'dashboard-test',
    };
    final previous = {for (final key in settings.keys) key: preferences.read(key)};
    for (final entry in settings.entries) {
      preferences.writeInMemory(entry.key, entry.value);
    }
    addTearDown(() {
      for (final entry in previous.entries) {
        preferences.writeInMemory(entry.key, entry.value);
      }
    });

    final products = [
      {'id': '101', 'name': 'Removed later', 'category_id': '1', 'price_group_id': 0},
      {'id': '102', 'name': 'Other category', 'category_id': '2', 'price_group_id': 0},
    ];
    var respondWithError = false;
    final paths = <Uri>[];
    final client = MockClient((request) async {
      paths.add(request.url);
      return http.Response(
        jsonEncode(
          respondWithError
              ? {'success': true}
              : {
                  'success': true,
                  'data': request.url.path == ApiEndpoints.hubCategories
                      ? [{'id': '2', 'name': 'Drinks', 'cat_pos': '1'}]
                      : products,
                  'vat_type': '1',
                  'captains': [
                    {'ledger_id': 365, 'ledger_name': 'Captain One'},
                  ],
                },
        ),
        200,
        headers: {'content-type': 'application/json'},
      );
    });

    Get.put<ApiService>(_EmptyDashboardApi());
    Get.put<CartController>(_CartWithoutCaptainLoad());
    Get.put<SyncService>(_SyncWithoutPolling());
    final dashboard = DashboardController();
    final storage = DatabaseHelper.instance;
    Future<void> refresh() => http.runWithClient(dashboard.fetchProducts, () => client);
    dashboard.selectedCategoryId.value = '1';
    await refresh();
    expect(dashboard.filteredFoodItems.map((p) => p.id), ['101']);

    await storage.insertProducts([
      {...products.first, 'price_group_id': 9},
    ]);
    products.removeAt(0);
    respondWithError = true;
    await refresh();
    expect(dashboard.filteredFoodItems.map((p) => p.id), ['101']);

    respondWithError = false;
    await refresh();
    expect(dashboard.filteredFoodItems, isEmpty);
    expect(await storage.searchProducts('Removed', priceGroupId: 9), isEmpty);

    dashboard.selectedCategoryId.value = '';
    await refresh();
    expect(dashboard.filteredFoodItems.map((p) => p.id), ['102']);

    products.clear();
    await refresh();
    expect(dashboard.filteredFoodItems, isEmpty);
    expect(paths, everyElement(
      isA<Uri>()
          .having((uri) => uri.path, 'path', ApiEndpoints.hubProducts)
          .having((uri) => uri.queryParameters['category_id'], 'category filter', isNull),
    ));

    paths.clear();
    await storage.saveSetting('vat_type', '0');
    await http.runWithClient(dashboard.refreshDashboard, () => client);
    expect(dashboard.vatType.value, 1);
    final reopened = DashboardController();
    await reopened.fetchVatType();
    expect(reopened.vatType.value, 1);
    await reopened.applyHostVat({'success': true}, '127.0.0.1');
    expect(reopened.vatType.value, 1);
    await reopened.applyHostVat({'success': true, 'vat_type': 0}, '127.0.0.1');
    expect(reopened.vatType.value, 0);
    expect(await storage.getSetting('vat_type'), '0');
    expect(paths.map((uri) => uri.path), [
      ApiEndpoints.hubCategories,
      ApiEndpoints.hubProducts,
    ]);
    expect(dashboard.isRefreshingHostCatalog.value, isFalse);
    expect((await storage.getCaptains()).single['ledger_id'], 365);
    expect((await storage.getCategories()).single['name'], 'Drinks');

    paths.clear();
    Future<void> poll(String revision) => http.runWithClient(
      () => dashboard.refreshHostCatalogIfChanged(
        {'catalog_revision': revision},
        '127.0.0.1',
      ),
      () => client,
    );
    await poll('1');
    expect(paths, hasLength(2));
    await poll('1');
    expect(paths, hasLength(2));
    respondWithError = true;
    await poll('2');
    expect((await storage.getCategories()).single['name'], 'Drinks');
    respondWithError = false;
    await poll('2');
    expect(paths, hasLength(6));

    final cart = Get.find<CartController>();
    cart.selectedTableId.value = '1';
    final item = FoodItemModel(
      id: '321',
      name: 'Rice',
      categoryId: '2',
      price: 10,
      prd_tax: 0,
      image: '',
      unitDisplay: 'Each',
    );
    final unitsClient = MockClient((request) async {
      expect(request.url.path, ApiEndpoints.hubProductUnits);
      expect(request.url.queryParameters['product_id'], '321');
      return http.Response(jsonEncode({
        'success': true,
        'source': 'bulk',
        'data': [
          {'produnit_unit_id': 1, 'rate': 25, 'unit_base_qty': 1},
        ],
      }), 200);
    });
    await http.runWithClient(() async {
      dashboard.onProductTapped(item);
      await dashboard.isLoadingDetails.stream
          .firstWhere((loading) => !loading)
          .timeout(const Duration(seconds: 5));
    }, () => unitsClient);
    expect(cart.cartItems.single.unitPrice, 25);
  });
}

class _ProductDetailsApi extends ApiService {
  int requests = 0;

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    expect(path, ApiEndpoints.getPosProductUnitsAndAddons);
    requests++;
    return Response(
      requestOptions: RequestOptions(),
      statusCode: 200,
      data: {
        'data': [
          {
            'unit_id': 1,
            'unit_name': 'Each',
            'sale_rate': 10,
            'unit_base_qty': 1,
          },
        ],
      },
    );
  }
}

class _PendingProductApi extends ApiService {
  final _requests = <String, Completer<Response>>{};
  final _calls = <String, Completer<void>>{};

  Future<void> called(String keyword) =>
      _calls.putIfAbsent(keyword, Completer<void>.new).future;

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Options? options,
    CancelToken? cancelToken,
  }) {
    final keyword = data['keyword'] as String;
    final request = _requests[keyword] = Completer<Response>();
    _calls.putIfAbsent(keyword, Completer<void>.new).complete();
    return request.future;
  }

  void complete(String keyword, int id) {
    _requests[keyword]!.complete(
      Response(
        requestOptions: RequestOptions(),
        statusCode: 200,
        data: {
          'data': [
            {'prd_id': id, 'prd_name': keyword, 'sale_rate': 10},
          ],
        },
      ),
    );
  }
}

class _EmptyDashboardApi extends ApiService {
  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Options? options,
    CancelToken? cancelToken,
  }) async => Response(
    requestOptions: RequestOptions(path: path),
    statusCode: 200,
    data: {'data': path == ApiEndpoints.getVatType ? {'vat_type': 0} : []},
  );
}

class _CartWithoutCaptainLoad extends CartController {
  @override
  Future<void> loadCaptains() async {}
}

class _SyncWithoutPolling extends SyncService {
  @override
  // The test drives sync explicitly without starting timers or network calls.
  // ignore: must_call_super
  void onInit() {}

  @override
  void onClose() => super.onClose();
}
