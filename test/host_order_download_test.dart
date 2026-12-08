import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/Device_Roles/device_roles.dart';
import 'package:restaurant_pos/app/data/models/order_type.dart';
import 'package:restaurant_pos/app/data/services/api_endpoints.dart';
import 'package:restaurant_pos/app/data/services/api_services.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:restaurant_pos/app/data/services/local_hub_order_service.dart';
import 'package:restaurant_pos/app/modules/home/controller/order_controller.dart';
import 'package:restaurant_pos/app/modules/home/controller/table_controller.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TablesWithoutPolling extends TablesController {
  @override
  void onInit() {}

}

class _CloudWithTableOrder extends ApiService {
  bool offline = false;
  final detailRequests = <Object?>[];
  final requests = <String>[];

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    requests.add(path);
    if (path == ApiEndpoints.getOrderDetails) {
      detailRequests.add(data['sales_odr_inv_no']);
    }
    if (offline) throw const SocketException('Offline');

    final Object rows = switch (path) {
      ApiEndpoints.listOrders => [],
      ApiEndpoints.getTables => [
        {
          'ra_id': 1,
          'ra_name': 'Dining room',
          'pos_tables': [
            {
              'rt_id': 3,
              'rt_name': 'Table 3',
              'rt_seat_count': 4,
              'rt_avl_seat': 2,
              'processing_table': [
                {
                  'sales_odr_id': 42,
                  'sales_odr_inv_no': 6139,
                  'sales_odr_pos_status': 1,
                  'sales_odr_total': 12,
                  'sales_odr_no_seats': 2,
                },
              ],
            },
            {'rt_id': 4, 'rt_name': 'Table 4', 'rt_seat_count': 4},
          ],
        },
      ],
      ApiEndpoints.getOrderDetails => {
        'preview': {
          'tot_amount': 12,
          'sales_order_sub': [
            {
              'sales_ord_sub_id': 1,
              'sales_ord_sub_prod_id': 7,
              'sales_ord_sub_qty': 1,
              'sales_ord_sub_rate': 12,
            },
          ],
        },
      },
      _ => throw StateError('Unexpected cloud request: $path'),
    };
    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
      data: {'data': rows},
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('host downloads dine-in orders listed only by the table endpoint', () async {
    final directory = await Directory.systemTemp.createTemp('pos_host_orders_');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(pathProvider, (_) async => directory.path);
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    DatabaseHelper.configureDatabasesDirectory(directory.path);
    await GetStorage.init();
    final db = await DatabaseHelper.instance.database;
    addTearDown(() async {
      Get.reset();
      messenger.setMockMethodCallHandler(pathProvider, null);
      await db.close();
      await directory.delete(recursive: true);
    });

    final preferences = GetStorage();
    preferences.writeInMemory('operation_mode', OperationMode.local.name);
    preferences.writeInMemory('device_role_override', DeviceRole.client.name);
    final cloud = _CloudWithTableOrder();
    Get.put<ApiService>(cloud);
    final tables = Get.put<TablesController>(_TablesWithoutPolling());
    final orders = OrdersController();
    final progress = <(int, int)>[];
    final missing = await orders.cacheActiveOrdersForHost(
      cancelToken: CancelToken(),
      onProgress: (checked, total) => progress.add((checked, total)),
    );

    expect(missing, 0);
    expect(progress, [(0, 1), (1, 1)]);
    expect(cloud.detailRequests, [6139]);
    final hubResult = await LocalHubOrderService.instance.getOrderDetails('42');
    expect(hubResult['success'], isTrue);
    final row = hubResult['data'] as Map<String, dynamic>;
    expect(row['table_id'].toString(), '3');
    expect(jsonDecode(row['payload'])['sales_order_sub'], hasLength(1));

    preferences.writeInMemory('device_role_override', DeviceRole.server.name);
    cloud.offline = true;
    cloud.requests.clear();
    final hostOrders = OrdersController();
    await hostOrders.fetchOrders();
    final order = hostOrders.orders.single;
    expect(order.sales_odr_order_type, OrderType.dineIn.id);
    expect(order.items, hasLength(1));
    await hostOrders.fetchOrderDetails(order);

    expect(hostOrders.detailsState(order), OrderDetailsState.loaded);
    expect(cloud.detailRequests, [6139]);
    expect(tables.visibleTables.first.availableSeatCount, 2);

    await db.update(
      'orders',
      {'table_id': '4'},
      where: 'uuid = ?',
      whereArgs: ['42'],
    );
    await db.insert('orders', {
      'uuid': 'client-order',
      'table_id': '3',
      'status': 'pending',
      'payload': '{"no_seats":1}',
    });

    await tables.fetchTables(silent: true);
    expect(tables.visibleTables.map((table) => table.availableSeatCount), [3, 2]);
    expect(
      tables.visibleTables.first.processingTable.single['sales_odr_id'],
      'client-order',
    );

    await db.update(
      'orders',
      {'status': 'paid'},
      where: 'uuid = ?',
      whereArgs: ['42'],
    );
    await tables.fetchTables(silent: true);
    expect(tables.visibleTables.map((table) => table.availableSeatCount), [3, 4]);

    final hubTables = await LocalHubOrderService.instance.fetchMasterTables();
    final hubArea = (hubTables['data'] as List).single as Map;
    final hubLayout = hubArea['pos_tables'] as List;
    expect(hubLayout.map((table) => table['rt_avl_seat']), [3, 4]);
    expect(cloud.requests, isEmpty);
  });
}
