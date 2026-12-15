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
  int orderProductId = 7;
  int? orderVersion;
  List<Map<String, dynamic>> activeOrders = [];
  List<Map<String, dynamic>> soldOrders = [];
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
      ApiEndpoints.listOrders => activeOrders,
      ApiEndpoints.listSoldOrders => soldOrders,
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
          if (orderVersion != null) 'server_sync_time': orderVersion,
          'sales_odr_agent_ledger_id': 365,
          'agent': {'ledger_id': 365, 'ledger_name': 'caption1'},
          'sales_order_sub': [
            {
              'sales_ord_sub_id': 1,
              'sales_ord_sub_prod_id': orderProductId,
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
    expect(order.captainId, 365);
    expect(order.captainName, 'caption1');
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

    preferences.writeInMemory('operation_mode', OperationMode.online.name);
    cloud.offline = false;
    await db.update(
      'orders',
      {'status': 'draft'},
      where: 'uuid = ?',
      whereArgs: ['42'],
    );
    await db.insert('orders', {
      'uuid': '88',
      'server_id': '88',
      'status': 'draft',
      'is_synced': 1,
    });
    const billed = {
      'sales_odr_id': 42,
      'sales_odr_inv_no': 6139,
      'sales_odr_pos_status': 2,
    };
    cloud.activeOrders = [billed];

    await orders.fetchOrders();
    final updatedOrder = orders.orders.singleWhere((order) => order.id == '42');
    expect(updatedOrder.status.value.name, 'billed');
    expect(updatedOrder.sales_odr_pos_status, 2);
    expect(orders.orders.map((order) => order.id), contains('client-order'));
    expect(orders.orders.map((order) => order.id), isNot(contains('88')));

    // A remote edit can replace an item without changing the total.
    cloud.orderProductId = 8;
    cloud.orderVersion = 2;
    cloud.activeOrders = [
      {
        ...billed,
        'sales_odr_total': 12,
        'sales_odr_table_id': 3,
        'sales_odr_no_seats': 2,
        'server_sync_time': 2,
      },
    ];
    final requestsBeforeEdit = cloud.detailRequests.length;
    await orders.refreshOrdersInBackground();
    final refreshed = orders.resolveOrder(updatedOrder);
    expect(refreshed.totalAmount, 12);
    expect(refreshed.items.single.product.id, '8');
    expect(refreshed.serverSyncTime, '2');
    expect(cloud.detailRequests.length, requestsBeforeEdit + 1);
    await orders.refreshOrdersInBackground();
    expect(cloud.detailRequests.length, requestsBeforeEdit + 1);

    cloud.orderProductId = 9;
    cloud.orderVersion = null;
    cloud.activeOrders = [
      {...cloud.activeOrders.single}..remove('server_sync_time'),
    ];
    await orders.fetchOrders();
    expect(orders.resolveOrder(refreshed).items.single.product.id, '9');
    expect(cloud.detailRequests.length, requestsBeforeEdit + 2);

    final billedSnapshot = cloud.activeOrders.single;
    const delivery = {
      'sales_odr_id': 77,
      'sales_odr_inv_no': 6177,
      'sales_odr_pos_status': 1,
      'sales_odr_order_type': 1,
    };
    cloud.activeOrders = [billedSnapshot, delivery];
    await orders.fetchOrders();
    expect(orders.deliveryOrders.map((order) => order.id), ['77']);

    cloud.activeOrders = [];
    await orders.fetchOrders();
    expect(orders.deliveryOrders.map((order) => order.id), ['77']);

    cloud.offline = true;
    await orders.fetchOrders();
    expect(orders.deliveryOrders.map((order) => order.id), ['77']);

    cloud.offline = false;
    cloud.activeOrders = [billedSnapshot, delivery];
    await orders.fetchOrders();
    expect(orders.deliveryOrders.map((order) => order.id), ['77']);

    cloud.activeOrders = [billedSnapshot];
    await orders.fetchOrders();
    expect(orders.deliveryOrders.map((order) => order.id), ['77']);
    await orders.fetchOrders();
    expect(orders.deliveryOrders, isEmpty);

    cloud.activeOrders = [];
    cloud.soldOrders = [{...billed, 'sales_odr_pos_status': 3}];
    await orders.fetchOrders();
    expect(orders.orders.map((order) => order.id), ['client-order']);
    expect(orders.soldOrders.map((order) => order.id), contains('42'));

    preferences.writeInMemory('operation_mode', OperationMode.local.name);
    // The cloud reports 32 occupied seats but omits the corresponding orders.
    await DatabaseHelper.instance.insertAreas([
      {
        'ra_id': 1,
        'ra_name': 'Dining room',
        'pos_tables': [
          {'rt_id': 30, 'rt_name': 'AC table-2', 'rt_seat_count': 39, 'rt_avl_seat': 7},
        ],
      },
    ]);
    final hub = LocalHubOrderService.instance;
    Map<String, dynamic> dineIn(String uuid, int seats) => {
      'uuid': uuid,
      'pos_odr_type': OrderType.dineIn.id,
      'res_table': {'rt_id': 30},
      'no_seats': seats,
      'res_status': 1,
    };

    await expectLater(
      hub.createOrder(payload: dineIn('ORD-oversized', 39)),
      throwsA(isA<HubSeatUnavailable>()),
    );

    Future<bool> tryCreate(String uuid) async {
      try {
        await hub.createOrder(payload: dineIn(uuid, 7));
        return true;
      } on HubSeatUnavailable {
        return false;
      }
    }

    final outcomes = await Future.wait([
      tryCreate('ORD-first'),
      tryCreate('ORD-second'),
    ]);
    expect(outcomes.where((saved) => saved), hasLength(1));
    final savedId = outcomes.first ? 'ORD-first' : 'ORD-second';
    expect((await hub.createOrder(payload: dineIn(savedId, 7)))['duplicate'], isTrue);
    await expectLater(
      hub.updateOrder(payload: dineIn(savedId, 8)),
      throwsA(isA<HubSeatUnavailable>()),
    );
    expect((await hub.updateOrder(payload: dineIn(savedId, 7)))['success'], isTrue);
    expect(await db.query('orders', where: 'table_id = ?', whereArgs: [30]), hasLength(1));
  });
}
