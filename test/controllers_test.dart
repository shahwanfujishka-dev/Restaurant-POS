import 'dart:io';

import 'package:dio/dio.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_screenutil/flutter_screenutil.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:restaurant_pos/app/routes/app_pages.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/Device_Roles/device_roles.dart';
import 'package:restaurant_pos/app/data/models/order_model.dart';
import 'package:restaurant_pos/app/data/models/order_type.dart';
import 'package:restaurant_pos/app/data/services/api_services.dart';
import 'package:restaurant_pos/app/data/services/order_submission.dart';
import 'package:restaurant_pos/app/data/services/sync_service.dart';
import 'package:restaurant_pos/app/data/translations/app_translations.dart';
import 'package:restaurant_pos/app/data/utils/AppState.dart';
import 'package:restaurant_pos/app/modules/auth/controllers/auth_controller.dart';
import 'package:restaurant_pos/app/modules/cart/controller/cart_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/cashier_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/dashboard_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/home_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/order_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/printer_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/settings_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/table_controller.dart';
import 'package:restaurant_pos/app/modules/home/views/cashier/cashier_view.dart';
import 'package:restaurant_pos/app/modules/home/views/dashoard/models/dashboard_models.dart';
import 'package:restaurant_pos/app/modules/home/views/settings/settings_view.dart';
import 'package:restaurant_pos/app/modules/order_type/controller/order_type_controller.dart';
import 'package:restaurant_pos/app/routes/app_pages.dart';
import 'package:restaurant_pos/app/theme/app_theme.dart';
import 'package:restaurant_pos/app/theme/theme_controller.dart';

class _LocalModeSettings extends SettingsController {
  bool connected = true;

  @override
  Future<bool> checkDownloadConnection() async => connected;

  @override
  void onInit() {}

  @override
  Future<void> startLocalServer() async {
    isHubServerRunning.value = true;
  }
}

class _SwitchSync extends _SyncWithoutPolling {
  int attempts = 0;

  @override
  Future<OnlineSwitchResult> switchToOnline({
    Future<bool> Function()? checkConnection,
  }) async {
    if (++attempts == 1) return OnlineSwitchResult.offline;
    GetStorage().writeInMemory('operation_mode', OperationMode.online.name);
    return OnlineSwitchResult.switched;
  }
}

class _ClientConnectionSettings extends _LocalModeSettings {
  final attemptedHosts = <String?>[];

  @override
  Future<void> testHubConnection() async {
    attemptedHosts.add(hostIp.value);
  }
}

class _OrdersForLocalMode extends OrdersController {
  int downloads = 0;
  CancelToken? downloadCancellation;

  @override
  void onInit() {}

  @override
  Future<void> fetchOrders() async {}

  @override
  Future<int> cacheActiveOrdersForHost({
    required CancelToken cancelToken,
    required void Function(int checked, int total) onProgress,
  }) async {
    downloads++;
    downloadCancellation = cancelToken;
    onProgress(1, 3);
    await cancelToken.whenCancel;
    return 0;
  }
}

class _AuthWithScannerResult extends AuthController {
  Map<String, dynamic>? scannedConfig;

  @override
  Future<void> updateBranchConfig(Map<String, dynamic> config) async {
    scannedConfig = config;
  }
}

class _BranchVerificationApi extends ApiService {
  bool reject = false;
  String? activeUrlDuringVerification;

  @override
  Future<Response> verifyBranch(
    String serverUrl, {
    required Map<String, dynamic> data,
  }) async {
    activeUrlDuringVerification = AppState.serverUrl;
    final id = data['branch_id'];
    return Response(
      requestOptions: RequestOptions(path: serverUrl),
      statusCode: reject ? 403 : 200,
      data: reject ? null : {'token': 'token-$id', 'branch_name': 'Branch $id'},
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
  late Directory storageDirectory;

  setUpAll(() async {
    storageDirectory = await Directory.systemTemp.createTemp(
      'pos_controllers_',
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          pathProvider,
          (_) async => storageDirectory.path,
        );
    // Backups may finish after a widget test resets the platform channels.
    GetStorage('GetStorage', storageDirectory.path);
    await GetStorage.init();
  });

  setUp(() {
    // Widget tests reset platform handlers between cases.
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, (_) async => storageDirectory.path);
    Get.testMode = true;
    Get.put(ApiService());
  });

  tearDown(() async {
    Get.reset();
    Get.testMode = false;
    await GetStorage().erase();
    await GetStorage().save();
  });

  tearDownAll(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProvider, null);
    await storageDirectory.delete(recursive: true);
  });

  testWidgets('failed online switch stays local until a successful retry', (tester) async {
    GetStorage().writeInMemory('operation_mode', OperationMode.local.name);
    final sync = _SwitchSync();
    Get.put<SyncService>(sync);
    final controller = _LocalModeSettings();
    await tester.pumpWidget(GetMaterialApp(
      translations: AppTranslations(),
      locale: const Locale('en', 'US'),
      home: const Scaffold(),
    ));

    final switching = controller.changeOperationMode(false);
    await tester.pumpAndSettle();
    expect(controller.isLocalMode, isTrue);
    expect(find.text('Still in Local mode'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    await switching;
    expect(sync.attempts, 2);
    expect(controller.isOnlineMode, isTrue);
    expect(controller.isChangingRole.value, isFalse);
    expect(find.byType(AlertDialog), findsNothing);
  });

  for (final startDownload in [false, true]) {
    testWidgets(
      startDownload
          ? 'Local mode shows order progress and cancels the download before switching'
          : 'Local mode can switch without requesting any cloud orders',
      (tester) async {
        GetStorage().writeInMemory('device_role_override', DeviceRole.server.name);
        Get.put<SyncService>(_SyncWithoutPolling());
        final orders = Get.put<OrdersController>(_OrdersForLocalMode())
            as _OrdersForLocalMode;
        final controller = _LocalModeSettings();
        await tester.pumpWidget(
          GetMaterialApp(
            translations: AppTranslations(),
            locale: const Locale('en', 'US'),
            home: const Scaffold(),
          ),
        );

        final switchMode = controller.changeOperationMode(true);
        await tester.pumpAndSettle();
        expect(find.text('Download active orders?'), findsOneWidget);
        expect(controller.isOnlineMode, isTrue);

        if (startDownload) {
          await tester.tap(find.text('Download and switch'));
          await tester.pumpAndSettle();
          expect(find.text('Checked 1 of 3 order details'), findsOneWidget);
          expect(controller.isOnlineMode, isTrue);
          await tester.tap(find.text('Stop download and switch'));
        } else {
          await tester.tap(find.text('Switch without downloading'));
        }
        await tester.pumpAndSettle();
        await switchMode;

        expect(orders.downloads, startDownload ? 1 : 0);
        expect(orders.downloadCancellation?.isCancelled, startDownload ? true : null);
        expect(controller.isLocalMode, isTrue);
        expect(controller.isChangingRole.value, isFalse);
        await tester.pump(const Duration(seconds: 3));
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets('Connection loss stops a running order download', (tester) async {
    GetStorage().writeInMemory('device_role_override', DeviceRole.server.name);
    GetStorage().writeInMemory('operation_mode', OperationMode.local.name);
    Get.put<SyncService>(_SyncWithoutPolling());
    final orders = _OrdersForLocalMode();
    Get.put<OrdersController>(orders);
    final controller = _LocalModeSettings();
    await tester.pumpWidget(
      GetMaterialApp(
        translations: AppTranslations(),
        locale: const Locale('en', 'US'),
        home: const Scaffold(),
      ),
    );

    final retry = controller.retryLocalOrderDownload();
    await tester.pumpAndSettle();
    expect(find.text('Checked 1 of 3 order details'), findsOneWidget);
    controller.connected = false;
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await retry;
    expect(orders.downloadCancellation?.isCancelled, isTrue);
    expect(find.textContaining('No Internet Connection'), findsOneWidget);
    expect(controller.isChangingRole.value, isFalse);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('Local mode retries missing order details without switching mode', (
    tester,
  ) async {
    GetStorage().writeInMemory('device_role_override', DeviceRole.server.name);
    GetStorage().writeInMemory('operation_mode', OperationMode.local.name);
    Get.put<SyncService>(_SyncWithoutPolling());
    final orders = _OrdersForLocalMode();
    Get.put<OrdersController>(orders);
    final controller = _LocalModeSettings();
    await tester.pumpWidget(
      GetMaterialApp(
        translations: AppTranslations(),
        locale: const Locale('en', 'US'),
        home: const Scaffold(),
      ),
    );

    final retry = controller.retryLocalOrderDownload();
    await tester.pumpAndSettle();
    expect(find.text('Checked 1 of 3 order details'), findsOneWidget);
    expect(DeviceConfig.isLocal, isTrue);
    await tester.tap(find.text('Stop download'));
    await tester.pumpAndSettle();
    await retry;

    expect(orders.downloads, 1);
    expect(orders.downloadCancellation?.isCancelled, isTrue);
    expect(DeviceConfig.isLocal, isTrue);
    expect(controller.isChangingRole.value, isFalse);
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
  });

  testWidgets('AuthController accepts a result from the named scanner route', (
    tester,
  ) async {
    final controller = _AuthWithScannerResult();
    const config = {'branch_id': 42, 'company_code': 'TEST'};
    await tester.pumpWidget(
      GetMaterialApp(
        home: const Scaffold(),
        getPages: [
          GetPage(
            name: Routes.QrScann,
            page: () => Scaffold(
              body: TextButton(
                onPressed: () => Get.back(result: config),
                child: const Text('Return scan'),
              ),
            ),
          ),
        ],
      ),
    );

    final cancelled = controller.scanBranch();
    await tester.pumpAndSettle();
    expect(find.text('Return scan'), findsOneWidget);
    Get.back();
    await tester.pumpAndSettle();
    await cancelled;
    expect(controller.scannedConfig, isNull);

    final scanned = controller.scanBranch();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Return scan'));
    await tester.pumpAndSettle();
    await scanned;
    expect(controller.scannedConfig, config);
  });

  testWidgets('current sync status follows device sales independently of backup history',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    GetStorage().writeInMemory('operation_mode', OperationMode.online.name);
    Get.put<SyncService>(_SyncWithoutPolling());
    final settings = Get.put<SettingsController>(_LocalModeSettings());
    await tester.pumpWidget(ScreenUtilInit(
      designSize: const Size(360, 812),
      builder: (_, child) => GetMaterialApp(
        locale: const Locale('en', 'US'),
        translations: AppTranslations(),
        home: const SettingsView(),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Checking orders and payments…'), findsOneWidget);
    settings.pendingCountReady.value = true;
    await tester.pumpAndSettle();
    expect(find.text('All orders and payments on this device are synced.'), findsOneWidget);
    settings.pendingCount.value = 2;
    await tester.pumpAndSettle();
    expect(find.text('Sales waiting to sync: 2'), findsOneWidget);
    settings.pendingCountReady.value = false;
    await tester.pumpAndSettle();
    expect(find.text('Unable to read sync status.'), findsOneWidget);
    expect(find.text('Sales waiting to sync: 2'), findsNothing);
  });

  testWidgets('backup and token reset controls follow the hub role without restarting',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 2400);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    GetStorage().writeInMemory('device_role_override', DeviceRole.server.name);
    GetStorage().writeInMemory('operation_mode', OperationMode.local.name);
    Get.put<SyncService>(_SyncWithoutPolling());
    final settings = Get.put<SettingsController>(_LocalModeSettings());
    await tester.pumpWidget(ScreenUtilInit(
      designSize: const Size(360, 812),
      builder: (_, child) => GetMaterialApp(
        locale: const Locale('en', 'US'),
        translations: AppTranslations(),
        home: const SettingsView(),
      ),
    ));
    final labels = AppTranslations().keys['en_US']!;
    void checkControls(Matcher expected) {
      for (final key in [
        'settings_backup_recovery',
        'backup_health_now',
        'backup_support_files',
        'settings_restore_backup',
        'settings_review_recovered_sales',
      ]) {
        expect(find.text(labels[key]!), expected, reason: key);
      }
    }

    await tester.pumpAndSettle();
    void checkTokenReset(Matcher expected) {
      expect(find.text(labels['token_reset']!), expected);
      expect(find.text(labels['opening_time']!), expected);
    }

    checkControls(findsOneWidget);
    checkTokenReset(findsOneWidget);
    settings.deviceRoleRx.value = DeviceRole.client;
    await tester.pumpAndSettle();
    checkControls(findsNothing);
    checkTokenReset(findsNothing);
    expect(find.text(labels['local_hub']!), findsOneWidget);
    settings.deviceRoleRx.value = DeviceRole.server;
    await tester.pumpAndSettle();
    checkControls(findsOneWidget);
    checkTokenReset(findsOneWidget);
    settings.deviceRoleRx.value = DeviceRole.client;
    settings.operationMode.value = OperationMode.online;
    await tester.pumpAndSettle();
    checkControls(findsOneWidget);
    checkTokenReset(findsNothing);
  });

  testWidgets('Settings switches labels and time picker to Arabic', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    GetStorage().writeInMemory('device_role_override', DeviceRole.server.name);
    GetStorage().writeInMemory('operation_mode', OperationMode.local.name);
    Get.put<SyncService>(_SyncWithoutPolling());
    Get.put<SettingsController>(_LocalModeSettings());

    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(360, 812),
        builder: (context, child) => GetMaterialApp(
          locale: const Locale('en', 'US'),
          translations: AppTranslations(),
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('en', 'US'), Locale('ar', 'AR')],
          home: const SettingsView(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Backup and recovery'), findsOneWidget);

    final update = Get.updateLocale(const Locale('ar', 'AR'));
    await tester.pumpAndSettle();
    await update;

    final translations = AppTranslations().keys['ar_AR']!;
    expect(find.text('Backup and recovery'), findsNothing);
    expect(find.text(translations['settings_backup_recovery']!), findsOneWidget);
    expect(find.text(translations['order_visibility']!), findsOneWidget);
    final openingTime = find.text(translations['opening_time']!);
    await tester.ensureVisible(openingTime);
    await tester.tap(openingTime);
    await tester.pumpAndSettle();

    final dialog = find.byType(TimePickerDialog);
    expect(dialog, findsOneWidget);
    final dialogContext = tester.element(dialog);
    expect(Directionality.of(dialogContext), TextDirection.rtl);
    expect(
      find.text(MaterialLocalizations.of(dialogContext).timePickerDialHelpText),
      findsOneWidget,
    );
  });

  testWidgets('Settings validates host IP and saves while the field has focus', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 1200);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    GetStorage().writeInMemory('device_role_override', DeviceRole.client.name);
    GetStorage().writeInMemory('operation_mode', OperationMode.local.name);
    Get.put<SyncService>(_SyncWithoutPolling());
    final controller = _ClientConnectionSettings();
    Get.put<SettingsController>(controller);

    await tester.pumpWidget(
      ScreenUtilInit(
        designSize: const Size(360, 812),
        builder: (context, child) => GetMaterialApp(
          locale: const Locale('en', 'US'),
          translations: AppTranslations(),
          home: const SettingsView(),
        ),
      ),
    );

    await tester.tap(find.text('Main Cashier IP'));
    await tester.pumpAndSettle();
    final field = find.byType(TextFormField);
    await tester.enterText(field, '192.168.68.1000');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(field, findsOneWidget);
    expect(find.textContaining('Enter the Main Cashier IPv4 address'), findsOneWidget);
    expect(controller.attemptedHosts, isEmpty);
    expect(controller.hostIp.value, isNull);

    await tester.enterText(field, '172.19.139.103');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpAndSettle();

    expect(field, findsNothing);
    expect(controller.attemptedHosts, ['172.19.139.103']);
    expect(tester.takeException(), isNull);
  });

  test('order submission guard is shared across entry points', () {
    final cart = CartController();
    final first = OrderSubmission(cart);
    final second = OrderSubmission(cart);

    expect(first.tryBegin(), isTrue);
    expect(second.tryBegin(), isFalse);
    first.finish();
    expect(second.tryBegin(), isTrue);
    second.finish();
    expect(cart.isProcessing.value, isFalse);
  });

  group('CartController', () {
    test('host settlement clears only the matching cart edit', () {
      final cart = CartController();
      cart.editingOrderId.value = '42';
      cart.editingInvNo.value = 'LOCAL';
      cart.editingTokenNo.value = 'o-4';
      cart.selectedTableId.value = '59';
      cart.captainsList.add({'ledger_id': 12, 'ledg_name_only': 'Default'});
      cart.setCaption(365, 'Captain');
      final item = CartItem(product: _product(), unit: _unit(), qty: 2);
      cart.cartItems.add(item);
      cart.originalItems.add(OrderItem(
        product: _product(),
        unit: _unit(),
        quantity: 2,
        priceAtOrder: 20,
      ));
      cart.isProcessing.value = true;

      cart.stopEditingPaidOrder('43');
      expect(cart.totalItemsCount, 2);
      expect(cart.editingOrderId.value, '42');

      cart.stopEditingPaidOrder('42');
      expect(cart.isEditing, isFalse);
      expect(cart.cartItems, isEmpty);
      expect(cart.originalItems, isEmpty);
      expect(cart.editingTokenNo.value, isEmpty);
      expect(cart.hasSelectedTable, isFalse);
      expect(cart.selectedCaptainId.value, isNot(365));
      expect(cart.grandTotal, 0);

      cart.cartItems.add(item);
      cart.stopEditingPaidOrder('42');
      expect(cart.totalItemsCount, 2);
    });

    test('editing preserves the assigned captain independently of the customer', () {
      final cart = CartController();
      cart.captainsList.assignAll([
        {'ledger_id': 12, 'ledg_name_only': 'Other captain'},
        {'ledger_id': 34, 'ledg_name_only': 'Captain Raj'},
      ]);
      cart.setCaption(12, 'Other captain');
      final now = DateTime(2026, 10, 5);
      cart.startEditingOrder(OrderModel(
        id: '123',
        invNo: '456',
        tableId: '',
        tableName: 'Delivery',
        customerName: 'Cash Customer',
        captainId: 34,
        captainName: 'Captain Raj',
        chairNumber: 0,
        sales_odr_pos_status: 0,
        sales_odr_order_type: OrderType.delivery.id,
        items: [],
        status: OrderStatus.draft,
        createdAt: now,
        orderTime: now,
        totalAmount: 0,
        totalTax: 0,
      ));

      expect(cart.selectedCaptainId.value, 34);
      expect(cart.selectedCaptainName.value, 'Captain Raj');
    });

    test('preserves paid add-on quantity when free allowance grows', () {
      final cart = CartController();
      final addon = AddonModel(
        id: 1,
        prdId: 2,
        prdaddon_flags: 0,
        name: 'Sauce',
        price: 4,
        unitDisplay: 'each',
        taxPer: 5,
        initialQty: 2,
        freeQty: 1,
      );
      final item = CartItem(
        product: _product(),
        unit: _unit(),
        selectedAddons: [addon],
      );
      cart.cartItems.add(item);

      cart.updateQuantity(item, 3);

      expect(addon.quantity.value, 4);
      expect(cart.totalItemsCount, 3);
      expect(cart.totalAmount, 64);
      expect(cart.totalTaxAmount, closeTo(6.2, 0.001));
      expect(cart.grandTotal, closeTo(70.2, 0.001));
    });

    test(
      'retains removed order lines for editing and excludes them from totals',
      () {
        final cart = CartController();
        final saved = CartItem(
          subId: 7,
          product: _product(),
          unit: _unit(),
          qty: 2,
        );
        final unsaved = CartItem(product: _product(), unit: _unit());
        cart.editingOrderId.value = '42';
        cart.cartItems.addAll([saved, unsaved]);

        cart.removeItem(saved);
        expect(cart.cartItems, contains(saved));
        expect(saved.isDeleted.value, isTrue);
        expect(saved.quantity.value, 0);
        expect(cart.totalItemsCount, 1);
        expect(cart.totalAmount, 20);

        cart.removeItem(unsaved);
        expect(cart.cartItems, [saved]);
        expect(cart.grandTotal, 0);
      },
    );
  });

  group('OrdersController', () {
    test('resolves details by invoice across active and sold orders', () {
      final controller = OrdersController();
      final summary = _order(id: 'local', invoice: 'INV-42');
      final detail = _order(
        id: '42',
        invoice: 'INV-42',
        items: [
          OrderItem(
            product: _product(),
            unit: _unit(),
            quantity: 1,
            priceAtOrder: 20,
          ),
        ],
      );
      controller.orders.add(summary);
      controller.soldOrders.add(detail);

      expect(controller.resolveOrder(summary), same(detail));
      expect(controller.detailsState(summary), OrderDetailsState.loaded);
    });

    test(
      'keeps separate offline orders distinct and prioritizes a retry in progress',
      () {
        final controller = OrdersController();
        final first = _order(id: 'first', invoice: 'OFFLINE');
        final second = _order(id: 'second', invoice: 'OFFLINE');
        controller.orders.add(first);
        controller.detailsFailedIds.add(second.id);

        expect(controller.resolveOrder(second), same(second));
        expect(controller.detailsState(second), OrderDetailsState.failed);
        controller.loadingOrderDetailsIds.add(second.id);
        expect(controller.detailsState(second), OrderDetailsState.loading);
      },
    );

    test('formats elapsed time using the current clock value', () {
      final controller = OrdersController();
      final now = DateTime(2026, 11, 25, 12);
      controller.currentTime.value = now;

      expect(
        controller.getElapsedTime(now.add(const Duration(seconds: 1))),
        '00:00',
      );
      expect(
        controller.getElapsedTime(
          now.subtract(const Duration(minutes: 2, seconds: 5)),
        ),
        '02:05',
      );
      expect(
        controller.getElapsedTime(
          now.subtract(const Duration(hours: 1, seconds: 5)),
        ),
        '01:00:05',
      );
    });
  });

  test(
    'TablesController counts local replacements and excludes the edited order',
    () {
      final cart = Get.put<CartController>(_CartWithoutCaptainLoad());
      final controller = TablesController();
      final table = TableModel(
        id: 4,
        name: 'Table 4',
        chairCount: 10,
        availableSeatCount: 8,
        processingTable: [
          {'sales_odr_id': 1, 'sales_odr_no_seats': 2},
          {'sales_odr_id': 2, 'sales_odr_no_seats': 3},
          {'sales_odr_id': 3, 'sales_odr_no_seats': '1'},
        ],
      );
      cart.editingOrderId.value = '1';
      cart.selectedTableId.value = '4';
      cart.selectedChairCount.value = 4;
      controller.pendingUpdateIds.add('2');
      controller.localOrdersOccupancy[4] = 2;

      expect(
        controller.getOccupiedCountForTable(
          table,
          includeCurrentSelection: false,
        ),
        3,
      );
      expect(controller.getOccupiedCountForTable(table), 7);
    },
  );

  test('TablesController preserves occupancy omitted from processing orders', () {
    Get.put<CartController>(_CartWithoutCaptainLoad());
    final tables = TablesController();
    final table = TableModel(
      id: 30,
      name: 'AC table-2',
      chairCount: 39,
      availableSeatCount: 7,
      processingTable: [],
    );

    expect(
      table.chairCount -
          tables.getOccupiedCountForTable(table, includeCurrentSelection: false),
      7,
    );
  });

  for (final (role, saved, expected) in [
    (7, OrderType.delivery, OrderType.dineIn),
    (2, null, OrderType.delivery),
    (2, OrderType.dineIn, OrderType.dineIn),
    (2, OrderType.pickUp, OrderType.pickUp),
  ]) {
    test('home entry for role $role with saved $saved opens $expected', () async {
      await GetStorage().write('user_profile', {'usr_type': role});
      if (saved != null) AppState.orderType = saved;
      final home = Get.put(HomeController());
      final mode = Get.put(OrderTypeController());
      expect(mode.selectedType.value, expected);
      expect(home.selectedIndex.value, expected == OrderType.dineIn ? 1 : 0);
      expect(AppState.availableOrderTypes.length, role == 7 ? 1 : 3);
    });
  }

  test('HomeController updates the page title with the selected tab', () {
    final controller = HomeController();
    expect(controller.pageTitle, 'dashboard');

    controller.changeIndex(2);
    expect(controller.selectedIndex.value, 2);
    expect(controller.pageTitle, 'orders');
  });

  test(
    'OrderTypeController routes dine-in to table selection and clears the table for pickup',
    () async {
      final home = Get.put(HomeController());
      final cart = Get.put<CartController>(_CartWithoutCaptainLoad());
      final controller = OrderTypeController();

      await controller.selectOrderType(OrderType.dineIn);
      expect(home.pageTitle, 'tables');

      cart.selectedTableId.value = '4';
      cart.selectedChairCount.value = 2;
      await controller.selectOrderType(OrderType.dineIn);
      expect(home.pageTitle, 'dashboard');
      expect(cart.selectedTableId.value, '4');

      await controller.selectOrderType(OrderType.pickUp);
      expect(controller.selectedType.value, OrderType.pickUp);
      expect(AppState.orderType, OrderType.pickUp);
      expect(cart.selectedTableId.value, isEmpty);
      expect(cart.selectedChairCount.value, 0);
    },
  );

  test(
    'DashboardController refreshes on category changes and favorite toggles',
    () {
      Get.put<CartController>(_CartWithoutCaptainLoad());
      Get.put<SyncService>(_SyncWithoutPolling());
      final controller = _DashboardWithoutProductFetch();

      controller.selectCategory('drinks');
      controller.selectCategory('drinks');
      expect(controller.selectedCategoryId.value, 'drinks');
      expect(controller.fetchCount, 1);

      controller.setFavorite(5);
      expect(controller.selectedFavoriteId.value, 5);
      controller.setFavorite(5);
      expect(controller.selectedFavoriteId.value, isNull);
      expect(controller.fetchCount, 3);
    },
  );

  test(
    'PrinterController filters Bluetooth devices and deduplicates addresses',
    () {
      final controller = PrinterController();
      final kitchen = PrinterModel(
        name: 'Kitchen',
        address: '1',
        type: 'bluetooth',
        isLikelyPrinter: true,
      );
      final headset = PrinterModel(
        name: 'Headset',
        address: '2',
        type: 'bluetooth',
      );
      final rediscovered = PrinterModel(
        name: 'Kitchen',
        address: '1',
        type: 'wifi',
      );
      controller.bluetoothPrinters.assignAll([kitchen, headset]);
      controller.wifiPrinters.add(rediscovered);

      expect(controller.filteredBluetoothDevices, [kitchen, headset]);
      controller.showOnlyPrinters.value = true;
      expect(controller.filteredBluetoothDevices, [kitchen]);
      expect(controller.allPrinters, hasLength(2));
      expect(controller.getPrinterByAddress('1'), same(rediscovered));
      expect(controller.getPrinterByAddress('missing'), isNull);
    },
  );

  testWidgets('macOS discovery can finish after nine seconds and reuse the link',
      (tester) async {
    const channel = MethodChannel('restaurant_pos/macos_printer');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const address = 'ABCD1234-1234-1234-1234-ABCDEFABCDEF';
    var connected = false;
    var scans = 0;
    var connects = 0;
    var disconnects = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'connectionstatus':
          return connected;
        case 'pairedbluetooths':
          scans++;
          await Future<void>.delayed(const Duration(seconds: 5));
          return scans == 1
              ? [{'name': 'Kitchen', 'id': address}]
              : <Map<String, String>>[];
        case 'connect':
          connects++;
          if (connects.isOdd) {
            throw PlatformException(code: 'unknown_id', message: 'Saved ID not found.');
          }
          await Future<void>.delayed(const Duration(seconds: 5));
          connected = true;
          return true;
        case 'disconnect':
          disconnects++;
          connected = false;
          return true;
        default:
          throw MissingPluginException(call.method);
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final printer = PrinterController();
    final firstCheck = printer.checkPrinterConnection(
      PrinterModel(name: 'Kitchen', address: address, type: 'bluetooth'),
      forOrder: true,
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 4));
    expect(printer.isCheckingConnection.value, isTrue);
    await tester.pump(const Duration(seconds: 1));
    expect(await firstCheck, isTrue);

    final assignment = PrinterModel(
      name: 'Kitchen',
      address: address.toLowerCase(),
      type: 'bluetooth',
    );
    expect(await printer.checkPrinterConnection(assignment, forOrder: true), isTrue);
    expect(await printer.checkPrinterConnection(assignment, forOrder: true), isTrue);
    expect(scans, 1);
    expect(connects, 2);
    expect(disconnects, 0);

    // A missed advertisement must not prevent another connection attempt to
    // a Mac printer that was reachable earlier in the session.
    connected = false;
    final reconnect = printer.checkPrinterConnection(assignment, forOrder: true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 5));
    await tester.pump(const Duration(seconds: 5));
    expect(await reconnect, isTrue);
    expect(scans, 2);
    expect(connects, 4);
  }, skip: !Platform.isMacOS);

  test(
    'SettingsController clears connection state when no host is configured',
    () async {
      Get.put<SyncService>(_SyncWithoutPolling());
      final controller = SettingsController();
      controller.hostIp.value = '192.0.2.10';
      controller.hostPort.value = 8081;
      expect(controller.hubUrl, 'http://192.0.2.10:8081');

      controller.hostIp.value = '';
      controller.isHubConnected.value = true;
      expect(await controller.verifyConnection(), isFalse);
      expect(controller.isHubConnected.value, isFalse);
      expect(controller.hostAddress, 'Not configured');
    },
  );

  test(
    'SettingsController updates and persists the order printing preference',
    () async {
      Get.put<SyncService>(_SyncWithoutPolling());
      final controller = SettingsController();

      await controller.setRequireOrderPrinting(false);
      expect(controller.requireOrderPrinting.value, isFalse);
      expect(DeviceConfig.requireOrderPrinting, isFalse);
      await controller.setRequireOrderPrinting(true);
      expect(controller.requireOrderPrinting.value, isTrue);
      expect(DeviceConfig.requireOrderPrinting, isTrue);
    },
  );

  test(
    'AuthController ignores blank and file-path QR scanner values',
    () async {
      final controller = AuthController();
      controller.companyCode.value = 'BR42';
      controller.isVerified.value = true;

      await controller.processQrValue('  ');
      await controller.processQrValue('/tmp/example.png');
      await controller.processQrValue(r'C:\example.png');

      expect(controller.companyCode.value, 'BR42');
      expect(controller.isVerified.value, isTrue);
      expect(controller.isLoading.value, isFalse);
    },
  );

  testWidgets('AuthController replaces the verified branch only after success', (
    tester,
  ) async {
    const deviceInfo = MethodChannel('dev.fluttercommunity.plus/device_info');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      deviceInfo,
      (_) async => {
        'computerName': 'Test device',
        'hostName': 'test',
        'arch': 'arm64',
        'model': 'Test model',
        'kernelVersion': '',
        'osRelease': '',
        'majorVersion': 0,
        'minorVersion': 0,
        'patchVersion': 0,
        'activeCPUs': 1,
        'memorySize': 0,
        'cpuFrequency': 0,
      },
    );
    addTearDown(() => messenger.setMockMethodCallHandler(deviceInfo, null));

    Get.reset();
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    DatabaseHelper.configureDatabasesDirectory(storageDirectory.path);
    final api = _BranchVerificationApi();
    Get.put<ApiService>(api);
    final controller = Get.put(AuthController());
    final storage = GetStorage();
    await tester.pumpWidget(GetMaterialApp(
      home: const Scaffold(),
      getPages: [GetPage(name: Routes.SYNC, page: () => const Scaffold())],
    ));

    await tester.runAsync(() => controller.updateBranchConfig({
      'server_url': 'https://first.example/',
      'company_code': 'FIRST',
      'branch_id': 1,
    }));
    await tester.pumpAndSettle();
    expect(controller.isVerified.value, isTrue);
    expect(controller.getBranchInfo(), 'FIRST - Branch 1');

    controller.isEditingBranchCode.value = true;
    api.reject = true;
    await tester.runAsync(() => controller.processQrValue(
      '{"server_url":"https://second.example/","company_code":"SECOND","branch_id":2}',
    ));
    await tester.pumpAndSettle();

    expect(controller.isVerified.value, isTrue);
    expect(controller.isEditingBranchCode.value, isTrue);
    expect(controller.getBranchInfo(), 'FIRST - Branch 1');
    expect(storage.read('branch_token'), 'token-1');
    expect(storage.read('base_url'), 'https://first.example/');
    expect(api.activeUrlDuringVerification, 'https://first.example/');

    api.reject = false;
    await tester.runAsync(() => controller.updateBranchConfig({
      'server_url': 'https://second.example/',
      'company_code': 'SECOND',
      'branch_id': 2,
    }));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(controller.isEditingBranchCode.value, isFalse);
    expect(controller.getBranchInfo(), 'SECOND - Branch 2');
    expect(storage.read('branch_token'), 'token-2');
    expect(storage.read('base_url'), 'https://second.example/');
  });

  testWidgets('ThemeController restores and updates the saved preference', (
    tester,
  ) async {
    await tester.runAsync(() => GetStorage().write('is_dark_mode', true));
    await tester.pumpWidget(GetMaterialApp(home: const SizedBox.shrink()));
    final controller = Get.put(ThemeController());
    expect(controller.isDark.value, isTrue);

    controller.toggleTheme();
    await tester.pumpAndSettle();
    expect(controller.isDark.value, isFalse);
    expect(GetStorage().read<bool>('is_dark_mode'), isFalse);
    await tester.runAsync(() => GetStorage().save());
  });

  for (final (viewport, themeMode) in [
    (const Size(1920, 1080), ThemeMode.light),
    (const Size(1920, 1080), ThemeMode.dark),
    (const Size(960, 600), ThemeMode.light),
    (const Size(760, 1024), ThemeMode.light),
    (const Size(390, 844), ThemeMode.light),
    (const Size(390, 844), ThemeMode.dark),
    (const Size(320, 640), ThemeMode.light),
    (const Size(1280, 800), ThemeMode.dark),
  ]) {
    testWidgets('Checkout uses $themeMode and fits the footer at $viewport', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = viewport;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        GetMaterialApp(
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          themeMode: themeMode,
          builder: (context, child) {
            ScreenUtil.init(context, designSize: viewport);
            return child!;
          },
          home: const SizedBox.shrink(),
          getPages: [
            GetPage(
              name: '/checkout-layout-test',
              binding: BindingsBuilder(() {
                Get.put<CashierController>(_CashierForLayout());
              }),
              page: () => const CashierView(),
            ),
          ],
        ),
      );
      Get.toNamed(
        '/checkout-layout-test',
        arguments: _order(id: '42', invoice: 'INV-42', items: [
          OrderItem(
            product: _product(),
            unit: _unit(),
            quantity: 2,
            priceAtOrder: 50,
          ),
          if (viewport.width == 1280 || viewport.width == 320)
            for (var i = 0; i < 30; i++)
              OrderItem(
                product: _product(),
                unit: _unit(),
                quantity: 1,
                priceAtOrder: 10,
                notes: 'Extra instructions for item $i',
              ),
        ]),
      );
      await tester.pumpAndSettle();

      final scaffold = find.byType(Scaffold);
      final context = tester.element(scaffold);
      final dark = themeMode == ThemeMode.dark;
      expect(Theme.of(context).brightness, dark ? Brightness.dark : Brightness.light);
      expect(AppColors.of(context).isDark, dark);
      if (dark) {
        expect(tester.widget<Scaffold>(scaffold).backgroundColor, AppTheme.darkBg);
      }

      final header = tester.getRect(find.byType(AppBar));
      final body = tester.getRect(find.byType(Scrollable).first);
      final footer = tester.getRect(find.ancestor(
        of: find.text('settle_order'),
        matching: find.byType(SafeArea),
      ).first);

      expect(header.height, greaterThan(0));
      expect(body.height, greaterThan(viewport.height / 2));
      expect(footer.top, greaterThanOrEqualTo(body.bottom));
      expect(footer.bottom, viewport.height);
      expect(find.text('checkout_payment_method').hitTestable(), findsOneWidget);
      expect(find.text('settle_order').hitTestable(), findsOneWidget);

      final cashier = Get.find<CashierController>();
      cashier.selectedCashLedgerId.value = 42;
      cashier.isLoadingAccounts.value = true;
      await tester.pumpAndSettle();
      final loading = find.widgetWithText(FilledButton, 'payment_accounts_loading');
      expect(tester.widget<FilledButton>(loading).onPressed, isNull);
      await cashier.settleOrder(exactCash: true);
      await tester.pumpAndSettle();
      expect(cashier.selectedCashLedgerId.value, 42);
      expect(cashier.isProcessing.value, isFalse);
      cashier.isLoadingAccounts.value = false;
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      final ready = find.widgetWithText(FilledButton, 'settle_order');
      expect(tester.widget<FilledButton>(ready).onPressed, isNotNull);

      final longOrder = viewport.width == 1280 || viewport.width == 320;
      final details = find.text('order_details (${longOrder ? 32 : 2})');
      expect(details, findsOneWidget);
      expect(find.text('INV-42'), findsOneWidget);
      final rate = find.textContaining('2 × 50.00');
      if (viewport.width < 600) {
        expect(rate, findsNothing);
        await tester.ensureVisible(details);
        await tester.tap(details);
        await tester.pumpAndSettle();
        expect(rate, findsOneWidget);
        expect(find.text('bill_summary'), findsOneWidget);
        expect(find.text('split_amount'), findsOneWidget);
        await tester.tap(details);
        await tester.pumpAndSettle();
        expect(rate, findsNothing);
        expect(find.text('settle_order').hitTestable(), findsOneWidget);
      } else {
        expect(rate, findsOneWidget);
        expect(find.text('bill_summary').hitTestable(), findsOneWidget);
        final tile = find.descendant(
          of: find.byType(ExpansionTile),
          matching: find.byType(ListTile),
        );
        final controller = Get.find<CashierController>();
        if (viewport.width >= 900) {
          for (final (label, editingController) in [
            ('discount', controller.discountController),
            ('round_off', controller.roundOffController),
          ]) {
            final labelFinder = find.text(label).hitTestable();
            expect(labelFinder, findsOneWidget);
            expect(tester.widget<Text>(labelFinder).style?.fontSize, greaterThanOrEqualTo(14));
            final field = find.byWidgetPredicate(
              (widget) => widget is TextField && widget.controller == editingController,
            ).hitTestable();
            expect(field, findsOneWidget);
            expect(tester.widget<TextField>(field).style?.fontSize, greaterThanOrEqualTo(16));
          }
          final roundOffSign = find.byTooltip('checkout_make_negative');
          expect(roundOffSign.hitTestable(), findsOneWidget);
          await tester.tap(roundOffSign);
          await tester.pumpAndSettle();
          expect(controller.roundOffIsNegative.value, isTrue);
        }
        final customerField = find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.controller == controller.customerNameController,
        );

        expect(customerField, findsNothing);
        await tester.tap(find.widgetWithText(OutlinedButton, 'customer_info'));
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsOneWidget);
        expect(customerField, findsOneWidget);

        await tester.enterText(customerField, 'Tablet customer');
        final closeDialog = find.descendant(
          of: find.byType(Dialog),
          matching: find.byType(FilledButton),
        );
        await tester.ensureVisible(closeDialog);
        await tester.tap(closeDialog);
        await tester.pumpAndSettle();
        expect(find.byType(Dialog), findsNothing);
        expect(customerField, findsNothing);
        expect(controller.customerNameController.text, 'Tablet customer');

        final cashField = find.byWidgetPredicate(
          (widget) =>
              widget is TextField &&
              widget.controller == controller.amountController,
        );

        expect(cashField, findsNothing);
        await tester.ensureVisible(tile);
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(find.text('settle_order').hitTestable(), findsOneWidget);
        expect(cashField, findsOneWidget);

        await tester.enterText(cashField, '120.00');
        await tester.ensureVisible(tile);
        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(cashField, findsNothing);

        await tester.tap(tile);
        await tester.pumpAndSettle();
        expect(cashField, findsOneWidget);
        expect(controller.amountController.text, '120.00');
      }
      expect(find.text('settle_order').hitTestable(), findsOneWidget);
    });
  }

  testWidgets('cashier rejects excess splits and confirms complimentary orders', (tester) async {
    const size = Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    late _ConfirmCashier cashier;
    await tester.pumpWidget(GetMaterialApp(
      theme: AppTheme.lightTheme,
      translations: AppTranslations(),
      locale: const Locale('en', 'US'),
      builder: (context, child) {
        ScreenUtil.init(context, designSize: size);
        return child!;
      },
      home: const SizedBox.shrink(),
      getPages: [
        GetPage(
          name: '/cashier-check',
          binding: BindingsBuilder(() {
            cashier = _ConfirmCashier();
            Get.put<CashierController>(cashier);
          }),
          page: () => const CashierView(),
        ),
      ],
    ));
    Get.toNamed('/cashier-check', arguments: _order(id: '42', invoice: 'INV-42'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Split Amount'));
    await tester.pumpAndSettle();
    final field = find.byWidgetPredicate(
      (widget) => widget is TextField && widget.controller == cashier.splitCountController,
    );
    await tester.ensureVisible(field);
    await tester.enterText(field, '3');
    await tester.pumpAndSettle();
    await tester.enterText(field, '101');
    await tester.pumpAndSettle();
    expect(find.text('Split count cannot exceed 100.'), findsOneWidget);
    expect(cashier.splitCountController.text, '3');
    expect(cashier.splitAmounts, hasLength(3));
    await tester.enterText(field, '4');
    await tester.pumpAndSettle();
    expect(find.text('Split count cannot exceed 100.'), findsNothing);

    await tester.tap(find.text('Complimentary'));
    await tester.pumpAndSettle();
    expect(find.text('Make this order complimentary?'), findsOneWidget);
    expect(cashier.complimentaryOrders, 0);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(cashier.complimentaryOrders, 0);
    await tester.tap(find.text('Complimentary'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Make complimentary'));
    await tester.pumpAndSettle();
    expect(cashier.complimentaryOrders, 1);
  });

  test('checkout validates optional customer VAT and GSTIN formats', () {
    final normalize = CashierController.normalizeCustomerTaxId;

    expect(normalize('  ', isVat: true), '');
    expect(normalize('', isVat: false), '');
    expect(normalize(' 012345678901234 ', isVat: true), '012345678901234');
    expect(normalize('12345678901234', isVat: true), isNull);
    expect(normalize('1234567890123456', isVat: true), isNull);
    expect(normalize('12345678901234A', isVat: true), isNull);
    expect(normalize(' 29abcde1234f1z5 ', isVat: false), '29ABCDE1234F1Z5');
    expect(normalize('29ABCDE1234F1Z', isVat: false), isNull);
    expect(normalize('29ABCDE1234F1-5', isVat: false), isNull);
    expect(normalize('123456789012345', isVat: false), isNull);
  });

  testWidgets(
    'CashierController recalculates payment and tracks split differences',
    (tester) async {
      late CashierController controller;
      await tester.pumpWidget(
        GetMaterialApp(
          home: const SizedBox.shrink(),
          getPages: [
            GetPage(
              name: '/cashier-test',
              page: () {
                controller = CashierController();
                return const SizedBox.shrink();
              },
            ),
          ],
        ),
      );
      Get.toNamed(
        '/cashier-test',
        arguments: _order(id: '42', invoice: 'INV-42'),
      );
      await tester.pumpAndSettle();
      addTearDown(controller.onClose);

      controller.updateDiscountAmount('10');
      controller.roundOffController.text = '0.50';
      controller.setRoundOffSign(true);
      expect(controller.totalToPay, 89.5);
      expect(controller.receivedAmount.value, 89.5);

      controller.updateReceivedAmount('100');
      expect(controller.changeAmount, 10.5);
      controller.updateReceivedAmount('80');
      expect(controller.changeAmount, 0);

      controller.updateSplitCount('3');
      expect(controller.splitAmounts, [29.84, 29.83, 29.83]);
      expect(controller.currentSplitTotal, closeTo(89.5, 0.001));
      expect(controller.currentSplitVatTotal, closeTo(9, 0.001));
      controller.updateSplitAmount(0, '20');
      expect(controller.splitDifference, 9.84);
      controller.updateSplitCount('100');
      expect(controller.splitAmounts, hasLength(100));
      controller.updateSplitCount('999999999999999999999999');
      expect(controller.splitCount.value, 100);
      expect(controller.splitAmounts, hasLength(100));
      controller.updateSplitCount('0');
      expect(controller.splitAmounts, [89.5]);
    },
  );
}

class _ConfirmCashier extends _CashierForLayout {
  int complimentaryOrders = 0;

  @override
  Future<void> settleOrder({bool isComp = false, bool exactCash = false}) async {
    if (isComp) complimentaryOrders++;
  }
}

class _CashierForLayout extends CashierController {
  @override
  // This test lays out checkout without loading accounts or customers.
  // ignore: must_call_super
  void onInit() {
    amountController.text = totalToPay.toStringAsFixed(2);
    receivedAmount.value = totalToPay;
  }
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

class _DashboardWithoutProductFetch extends DashboardController {
  int fetchCount = 0;

  @override
  Future<void> fetchProducts() async {
    fetchCount++;
  }
}

FoodItemModel _product() => FoodItemModel(
  id: '1',
  name: 'Sandwich',
  categoryId: 'food',
  price: 20,
  prd_tax: 10,
  image: '',
  unitDisplay: 'each',
);

ProductUnit _unit() => ProductUnit(
  unitId: 1,
  unitName: 'Each',
  unitDisplay: 'each',
  rate: 20,
  unitBaseQty: 1,
  existAddOns: [],
);

OrderModel _order({
  required String id,
  required String invoice,
  List<OrderItem> items = const [],
}) {
  final createdAt = DateTime(2026, 11, 25);
  return OrderModel(
    id: id,
    invNo: invoice,
    tableId: '',
    tableName: '',
    chairNumber: 0,
    sales_odr_pos_status: 0,
    items: items,
    status: OrderStatus.pending,
    createdAt: createdAt,
    orderTime: createdAt,
    totalAmount: 100,
    totalTax: 10,
  );
}
