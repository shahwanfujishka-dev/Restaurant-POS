import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart' hide Response;
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/services/api_endpoints.dart';
import 'package:restaurant_pos/app/data/services/api_services.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:restaurant_pos/app/data/services/sync_service.dart';
import 'package:restaurant_pos/app/modules/home/controller/table_controller.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _SeatConflictApi extends ApiService {
  final creates = <Map<String, dynamic>>[];
  final updates = <Map<String, dynamic>>[];

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    Object body = {'data': []};
    const preview = {'sq_id': 42, 'sq_inv_no': 43};
    if (path == ApiEndpoints.createSalesOrder) {
      creates.add(Map<String, dynamic>.from(data as Map));
      body = {
        'message': creates.length == 1
            ? {'status': '0', 'msg': 'Requested Seat Not available, Please Refresh and try again'}
            : {'status': 1, 'preview': preview},
      };
    } else if (path == ApiEndpoints.updateSalesOrder) {
      updates.add(Map<String, dynamic>.from(data as Map));
      body = {'message': {'status': 1, 'preview': preview}};
    }
    return Response(
      requestOptions: RequestOptions(path: path),
      statusCode: 200,
      data: body,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a paid KOT-first order retries both stages with the selected table', () async {
    final directory = await Directory.systemTemp.createTemp('paid_sync_recovery_');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(pathProvider, (_) async => directory.path);
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    DatabaseHelper.configureDatabasesDirectory(directory.path);
    await GetStorage.init();
    await GetStorage().write('user_profile', {'usr_id': 7});
    final storage = DatabaseHelper.instance;
    final db = await storage.database;
    addTearDown(() async {
      Get.reset();
      await GetStorage().erase();
      await db.close();
      messenger.setMockMethodCallHandler(pathProvider, null);
    });

    final api = _SeatConflictApi();
    Get.put<ApiService>(api);
    final sync = SyncService();
    const uuid = 'ORD-paid';
    final create = {
      'pos_odr_type': 0,
      'no_seats': 2,
      'res_status': 1,
      'sale_pay_type': 0,
      'table_name': 'Original table',
      'res_table': {'rt_id': 1, 'rt_area_id': 2, 'rt_name': 'Original table', 'prcgrp_id': 3},
      'sale_items': <Map<String, dynamic>>[],
    };
    await db.insert('orders', {
      'uuid': uuid,
      'server_id': uuid,
      'status': 'paid',
      'table_id': 1,
      'total_amount': 25.0,
      'create_payload': jsonEncode(create),
      'payload': jsonEncode({...create, 'res_status': 3, 'sale_pay_type': 2, 'cash_amnt': 25.0}),
    });
    await db.insert('payments', {
      'order_uuid': uuid,
      'method': 'cash',
      'amount': 25.0,
    });
    await sync.syncPendingOrders();
    final issue = sync.orderSyncIssues[uuid]!;
    expect(issue.canChangeTable, isTrue);
    expect(api.updates, isEmpty);
    final order = (await storage.getUnsyncedOrders()).single;
    final table = TableModel(
      id: 4, name: 'Available table', chairCount: 4,
      availableSeatCount: 4, processingTable: [],
    );
    final area = AreaModel(
      id: 2,
      name: 'Dining room',
      isDefault: 0,
      priceGroupID: 3,
      tables: [table],
    );
    final fullTable = TableModel(
      id: 5,
      name: 'Full table',
      chairCount: 4,
      availableSeatCount: 0,
      processingTable: [],
    );
    await expectLater(
      sync.changePaidOrderSyncTable(issue, order, area, fullTable),
      throwsStateError,
    );
    expect((await storage.getUnsyncedOrders()).single['payload'], order['payload']);
    expect((await storage.getUnsyncedPayments()).single['amount'], 25.0);
    await sync.changePaidOrderSyncTable(issue, order, area, table);

    expect(api.creates, hasLength(2));
    expect(api.creates.last['client_uuid'], uuid);
    expect(api.creates.last['res_table']['rt_id'], 4);
    expect(api.updates.single['res_table']['rt_id'], 4);
    expect(api.updates.single['cash_amnt'], 25.0);
    final savedOrder = (await db.query('orders')).single;
    expect(savedOrder['status'], 'paid');
    expect(savedOrder['table_id'], 1);
    expect(savedOrder['is_synced'], 1);
    final payment = (await db.query('payments')).single;
    expect(payment['amount'], 25.0);
    expect(payment['is_synced'], 1);
    expect(sync.orderSyncIssues, isEmpty);
  });
}
