import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/Device_Roles/device_roles.dart';
import 'package:restaurant_pos/app/data/services/api_endpoints.dart';
import 'package:restaurant_pos/app/data/services/api_services.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:restaurant_pos/app/data/services/local_hub_order_service.dart';
import 'package:restaurant_pos/app/data/services/sync_service.dart';
import 'package:restaurant_pos/app/modules/cart/controller/cart_controller.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Cart extends CartController {
  @override
  Future<void> loadCaptains() async {}
}

class _LiveApi extends ApiService {
  final creates = <String>[];
  bool rejectSecond = true;

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    if (path != ApiEndpoints.createSalesOrder) throw StateError(path);
    final uuid = data['client_uuid'] as String;
    creates.add(uuid);
    final id = uuid == 'ORD-first' ? 51 : 52;
    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
      data: {
        'message': id == 52 && rejectSecond
            ? {'status': 0, 'msg': 'Order rejected'}
            : {
                'status': 1,
                'preview': {'sq_id': id, 'sq_inv_no': id + 100},
              },
      },
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('host switches online after partial upload and retries only unresolved orders', () async {
    final directory = await Directory.systemTemp.createTemp('pos_switch_');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(channel, (_) async => directory.path);
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    DatabaseHelper.configureDatabasesDirectory(directory.path);
    await GetStorage('GetStorage', directory.path).initStorage;
    await GetStorage().write('user_profile', {'usr_id': 7});
    await DeviceConfig.setRole(DeviceRole.server);
    await DeviceConfig.setOperationMode(OperationMode.local);
    final storage = DatabaseHelper.instance;
    final db = await storage.database;
    addTearDown(() async {
      Get.reset();
      // This test owns an isolated storage directory.
      await db.close();
      messenger.setMockMethodCallHandler(channel, null);
      await directory.delete(recursive: true);
    });

    final api = _LiveApi();
    Get.put<ApiService>(api);
    final cart = Get.put<CartController>(_Cart());
    final sync = SyncService();
    Future<OnlineSwitchResult> goOnline() =>
        sync.switchToOnline(checkConnection: () async => true);

    for (final uuid in ['ORD-first', 'ORD-second']) {
      await LocalHubOrderService.instance.createOrder(payload: {
        'uuid': uuid,
        'res_status': 1,
        'pos_odr_type': 1,
        'sale_pay_type': 0,
        'sq_total': 25.0,
        'sale_items': [],
      });
    }
    cart.isProcessing.value = true;
    expect(await goOnline(), OnlineSwitchResult.busy);
    cart.isProcessing.value = false;
    cart.editingOrderId.value = 'ORD-first';
    expect(await goOnline(), OnlineSwitchResult.editing);
    cart.editingOrderId.value = '';
    expect(api.creates, isEmpty);

    await sync.syncPendingOrders();
    expect(DeviceConfig.isLocal, isTrue);
    expect((await storage.getUnsyncedOrders()).single['uuid'], 'ORD-second');
    expect(await goOnline(), OnlineSwitchResult.switched);
    expect(DeviceConfig.isOnline, isTrue);
    expect(api.creates, ['ORD-first', 'ORD-second']);
    expect(await storage.getPendingSyncTotal(), 1);
    api.rejectSecond = false;
    await sync.syncPendingOrders();
    expect(api.creates, ['ORD-first', 'ORD-second', 'ORD-second']);
    expect(await storage.getPendingSyncTotal(), 0);
    final saved = (await db.query('orders', where: 'uuid = ?', whereArgs: ['ORD-first'])).single;
    expect(saved['server_id'], '51');
    expect(saved['inv_no'], '151');
    expect(saved['status'], 'pending');
    // GetStorage schedules its disk backup after the mode change returns.
    final backup = File('${directory.path}/GetStorage.bak');
    await Stream.periodic(const Duration(milliseconds: 10))
        .asyncMap((_) async => await backup.exists() &&
            (await backup.readAsString()).contains('"online"'))
        .firstWhere((saved) => saved)
        .timeout(const Duration(seconds: 3));
  });
}
