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

class _LoopbackOverrides extends HttpOverrides {}

class _TablesWithoutPolling extends TablesController {
  @override
  void onInit() {}

}

class _CloudWithTableOrder extends ApiService {
  bool offline = false;
  bool includeTableOrder = true;
  bool emptyDetails = false;
  Future<void> Function()? onDetailRequest;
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
      await onDetailRequest?.call();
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
                if (includeTableOrder) {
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
            if (!emptyDetails) {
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
    // Synced local rows absent from both cloud lists must never be retried.
    for (final id in ['1018', '1006']) {
      await db.insert('orders', {
        'uuid': 'cached-$id',
        'server_id': id,
        'inv_no': id,
        'status': 'pending',
        'is_synced': 1,
        'payload': '{"sales_order_sub":[]}',
      });
    }
    await db.insert('payments', {
      'order_uuid': 'cached-1018',
      'amount': 35.0,
      'is_synced': 0,
    });
    final progress = <(int, int)>[];
    cloud.includeTableOrder = false;
    expect(await orders.cacheActiveOrdersForHost(
      cancelToken: CancelToken(),
      onProgress: (checked, total) => progress.add((checked, total)),
    ), 0);
    expect(progress, [(0, 0)]);
    expect(cloud.detailRequests, isEmpty);

    // Both UUID and server-ID payment links protect an otherwise synced order.
    await db.insert('payments', {
      'order_uuid': '1006',
      'amount': 12.0,
      'is_synced': 0,
    });
    cloud.activeOrders = [
      for (final id in [1018, 1006])
        {
          'sales_odr_id': id,
          'sales_odr_inv_no': id,
          'sales_odr_total': 999,
          'sales_odr_pos_status': 2,
        },
    ];
    final protectedOrders = await db.query('orders', orderBy: 'uuid');
    final protectedPayments = await db.query('payments', orderBy: 'id');
    await DatabaseHelper.instance.cacheSoldOrders(cloud.activeOrders);
    expect(await db.query('orders', orderBy: 'uuid'), protectedOrders);

    // A currently listed table order with no returned items still needs a warning.
    cloud.includeTableOrder = true;
    cloud.emptyDetails = true;
    expect(await orders.cacheActiveOrdersForHost(
      cancelToken: CancelToken(),
      onProgress: (_, _) {},
    ), 1);
    expect(cloud.detailRequests, [6139]);
    cloud.emptyDetails = false;
    cloud.detailRequests.clear();
    // A payment arrives between selection and the response. Both the detail
    // update and its fallback must leave this order untouched.
    final before = await db.query('orders', where: "server_id = '42'");
    cloud.onDetailRequest = () async {
      await db.insert('payments', {'order_uuid': '42', 'amount': 12, 'is_synced': 0});
    };
    expect(await orders.cacheActiveOrdersForHost(
      cancelToken: CancelToken(),
      onProgress: (_, _) {},
    ), 0);
    expect(cloud.detailRequests, [6139]);
    expect(await db.query('orders', where: "server_id = '42'"), before);
    cloud.onDetailRequest = null;
    await db.update('payments', {'is_synced': 1}, where: "order_uuid = '42'");
    cloud.detailRequests.clear();
    progress.clear();
    final missing = await orders.cacheActiveOrdersForHost(
      cancelToken: CancelToken(),
      onProgress: (checked, total) => progress.add((checked, total)),
    );

    expect(missing, 0);
    expect(progress, [(0, 1), (1, 1)]);
    expect(cloud.detailRequests, [6139]);
    final stale = await db.query('orders', where: "uuid IN ('cached-1018', 'cached-1006')");
    expect(stale, hasLength(2));
    for (final row in stale) {
      expect(row['status'], 'pending');
      expect(row['payload'], '{"sales_order_sub":[]}');
    }
    expect(await db.query('orders', where: "server_id != '42'", orderBy: 'uuid'),
        protectedOrders);
    expect(await db.query('payments', where: "order_uuid != '42'", orderBy: 'id'),
        protectedPayments);
    cloud.activeOrders = [];
    // Remove only test fixtures before exercising the single-order hub flow.
    await db.delete('payments', where: "order_uuid IN ('cached-1018', '1006', '42')");
    await db.delete('orders', where: "uuid IN ('cached-1018', 'cached-1006')");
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

    // A host settlement can reach Paid Orders before the client has a local
    // payment row. It must override the one-refresh missing-order safeguard.
    preferences.writeInMemory('device_role_override', DeviceRole.client.name);
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    preferences.writeInMemory('host_ip', server.address.address);
    preferences.writeInMemory('host_port', server.port);
    preferences.writeInMemory('hub_auth_token', 'test');
    var paid = false;
    server.listen((request) async {
      if (request.uri.path == ApiEndpoints.hubTables) {
        request.response.write(jsonEncode(
          await LocalHubOrderService.instance.fetchMasterTables(),
        ));
        await request.response.close();
        return;
      }
      final sold = request.uri.path == ApiEndpoints.hubListSoldOrders;
      request.response.write(jsonEncode({
        'success': true,
        'data': [
          if (sold && paid) {...row, 'status': 'paid'},
        ],
      }));
      await request.response.close();
    });
    await HttpOverrides.runWithHttpOverrides(() async {
      final clientOrders = OrdersController();
      await clientOrders.fetchOrders();
      final other = order.copyWith(id: 'other-order', invNo: 'LOCAL');
      clientOrders.orders.assignAll([order, other]);
      paid = true;
      await clientOrders.fetchOrders();
      expect(clientOrders.soldOrders.map((item) => item.id), contains('42'));
      expect(clientOrders.orders.map((item) => item.id), ['other-order']);
    }, _LoopbackOverrides());
    await server.close(force: true);
    preferences.writeInMemory('hub_auth_token', '');
    preferences.writeInMemory('host_ip', '');
    preferences.writeInMemory('host_port', 8080);
    preferences.writeInMemory('device_role_override', DeviceRole.server.name);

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
    final saved = (await db.query('orders', where: 'table_id = ?', whereArgs: [30])).single;
    final revision = saved['updated_at'];
    Future<bool> edit(int seats) async {
      try {
        await hub.updateOrder(payload: {
          ...dineIn(savedId, seats),
          'expected_hub_revision': revision,
        });
        return true;
      } on HubOrderConflict {
        return false;
      }
    }

    final edits = await Future.wait([edit(5), edit(6)]);
    expect(edits.where((success) => success), hasLength(1));
    expect(await edit(4), isFalse);
    await expectLater(
      hub.updateOrder(payload: dineIn('missing', 1)),
      throwsA(isA<HubOrderConflict>()),
    );
    await hub.updateOrder(payload: {...dineIn(savedId, 5), 'res_status': 3});
    await expectLater(
      hub.updateOrder(payload: dineIn(savedId, 5)),
      throwsA(isA<HubOrderConflict>()),
    );
    await expectLater(
      hub.updateOrder(payload: {...dineIn(savedId, 5), 'res_status': 3}),
      throwsA(isA<HubOrderConflict>().having(
        (error) => error.alreadyPaid, 'already paid', isTrue,
      )),
    );
    final settled = (await db.query('orders', where: 'uuid = ?', whereArgs: [savedId])).single;
    expect(settled['status'], 'paid');
    await db.insert('bulk_product_units', {
      'produnit_id': 1,
      'produnit_prod_id': 321,
      'produnit_unit_id': 1,
      'rate': 10,
    });
    await db.insert('stock_unit_rates', {
      'sur_id': 1,
      'sur_prd_id': 321,
      'sur_unit_id': 1,
      'price_group_id': 7,
      'sur_unit_rate': 25,
    });
    final units = await hub.fetchMasterProductUnits(321, 7);
    expect((units['data'] as List).single['rate'], 25);
    expect(await DatabaseHelper.instance.findRecoverySnapshots(), isNotEmpty);
  });
}
