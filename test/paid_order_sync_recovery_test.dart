import 'dart:convert';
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
import 'package:restaurant_pos/app/data/services/sync_service.dart';
import 'package:restaurant_pos/app/modules/home/controller/table_controller.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _SeatConflictApi extends ApiService {
  final creates = <Map<String, dynamic>>[];
  final updates = <Map<String, dynamic>>[];
  bool failNextUpdate = false;
  bool loseSettlementResponse = true;
  bool soldOrderVisible = false;
  Map<String, dynamic>? openEdit;
  Map<String, dynamic>? soldEdit;

  @override
  Future<Response> post(
    String path, {
    dynamic data,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    Object body = {'data': []};
    const preview = {'sq_id': 42, 'sq_inv_no': 43};
    if (openEdit != null && path == ApiEndpoints.getSoldOrderDetails) {
      body = {
        'status': 200,
        'data': {'preview': soldEdit ?? [], 'pos_split_count': 0, 'pos_split': []},
      };
    } else if (openEdit != null && path == ApiEndpoints.getOrderDetails) {
      body = {'status': 200, 'data': openEdit};
    } else if (openEdit != null && path == ApiEndpoints.updateSalesOrder) {
      updates.add(Map<String, dynamic>.from(data as Map));
      if (failNextUpdate) {
        failNextUpdate = false;
        throw DioException(requestOptions: RequestOptions(path: path),
            type: DioExceptionType.receiveTimeout);
      }
      body = {
        'message': {
          'status': 1,
          'preview': {...preview, 'tot_amount': 25, 'sales_odr_paid': 0,
            'sales_odr_sales_branch_inv': 'SALE-597'},
        },
      };
    } else if (path == ApiEndpoints.createSalesOrder) {
      creates.add(Map<String, dynamic>.from(data as Map));
      body = {
        'message': creates.length == 1
            ? {'status': '0', 'msg': 'Requested Seat Not available, Please Refresh and try again'}
            : {'status': 1, 'preview': preview},
      };
    } else if (path == ApiEndpoints.updateSalesOrder) {
      updates.add(Map<String, dynamic>.from(data as Map));
      if (loseSettlementResponse) {
        loseSettlementResponse = false;
        expect(options?.responseType, ResponseType.plain);
        return Response(
          requestOptions: RequestOptions(path: path),
          statusCode: 200,
          data: 'Unexpected upstream response',
        );
      }
      if (failNextUpdate) {
        failNextUpdate = false;
        throw DioException(
          requestOptions: RequestOptions(path: path),
          type: DioExceptionType.connectionTimeout,
        );
      }
      body = {'message': {'status': 1}};
    } else if (path == ApiEndpoints.getSoldOrderDetails && soldOrderVisible) {
      body = {
        'data': {'preview': {...preview, 'sales_odr_pos_status': 3}},
      };
    } else if (path == ApiEndpoints.getOrderDetails) {
      body = {
        'data': {
          'sales_order_sub': [
            {
              'sales_ord_sub_id': 10,
              'sales_ord_sub_prod_id': 2,
              'sales_ord_sub_unit_id': 3,
            },
          ],
        },
      };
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
    await GetStorage().write('usr_id', 7);
    final storage = DatabaseHelper.instance;
    final db = await storage.database;
    addTearDown(() async {
      Get.reset();
      await GetStorage().erase();
      await GetStorage().save();
      await db.close();
      messenger.setMockMethodCallHandler(pathProvider, null);
    });

    final api = _SeatConflictApi();
    Get.put<ApiService>(api);
    final sync = SyncService();
    await DeviceConfig.setRole(DeviceRole.server);
    await DeviceConfig.setOperationMode(OperationMode.local);
    Future<OnlineSwitchResult> switchOnline() =>
        sync.switchToOnline(checkConnection: () async => true);
    expect(await sync.switchToOnline(checkConnection: () async {
      expect(await switchOnline(), OnlineSwitchResult.busy);
      return false;
    }), OnlineSwitchResult.offline);
    expect(DeviceConfig.isLocal, isTrue);
    expect(sync.switchingOnline, isFalse);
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
    expect(await switchOnline(), OnlineSwitchResult.pending);
    expect(DeviceConfig.isLocal, isTrue);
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
    expect(sync.orderSyncIssues[uuid]?.reason, contains('Settlement is unconfirmed'));
    expect((await storage.getUnsyncedOrders()).single['server_id'], '42');
    expect(await storage.getUnsyncedPayments(), hasLength(1));

    expect(await switchOnline(), OnlineSwitchResult.pending);
    expect(DeviceConfig.isLocal, isTrue);
    expect(api.updates, hasLength(1));
    expect(sync.lastSuccessfulLiveSync, isNull);
    api.soldOrderVisible = true;
    expect(await switchOnline(), OnlineSwitchResult.switched);
    expect(DeviceConfig.isOnline, isTrue);
    expect(api.creates, hasLength(2));
    expect(api.updates, hasLength(1));
    final completed = sync.lastSuccessfulLiveSync;
    expect(completed, isNotNull);
    expect(SyncService().lastSuccessfulLiveSync, completed);
    await sync.syncPendingOrders();
    expect(sync.lastSuccessfulLiveSync, completed);
    await GetStorage().write('usr_id', 8);
    expect(sync.lastSuccessfulLiveSync, isNull);
    await GetStorage().write('usr_id', 7);
    final savedOrder = (await db.query('orders')).single;
    expect(savedOrder['status'], 'paid');
    expect(savedOrder['table_id'], 1);
    expect(savedOrder['is_synced'], 1);
    final payment = (await db.query('payments')).single;
    expect(payment['amount'], 25.0);
    expect(payment['is_synced'], 1);
    expect(sync.orderSyncIssues, isEmpty);

    // A later local edit can retain the invoice while losing processing_table.
    await db.update('orders', {
      'is_synced': 0,
      'payload': jsonEncode({
        ...create,
        'sq_inv_no': 43,
        'sale_items': [
          {'salesub_prd_id': 2, 'salesub_unit_id': 3, 'salesub_qty': 1},
        ],
      }),
    });
    await DeviceConfig.setOperationMode(OperationMode.local);
    api.failNextUpdate = true;
    expect(await switchOnline(), OnlineSwitchResult.offline);
    expect(DeviceConfig.isLocal, isTrue);

    expect((await storage.getUnsyncedOrders()).single['uuid'], uuid);
    expect(sync.uploadPaused.value, isTrue);
    expect(sync.orderSyncIssues.containsKey(uuid), isFalse);
    expect(sync.lastSuccessfulLiveSync, completed);

    expect(await switchOnline(), OnlineSwitchResult.switched);
    expect(DeviceConfig.isOnline, isTrue);

    expect(api.creates, hasLength(2));
    final edit = api.updates.last;
    expect(edit['sq_inv_no'], 43);
    expect(edit['res_table']['processing_table'].single['sq_id'], 42);
    expect(edit['sale_items'].single['sales_ord_sub_id'], 10);
    expect(await storage.getUnsyncedOrders(), isEmpty);
    expect(sync.orderSyncIssues, isEmpty);

    await DeviceConfig.setOperationMode(OperationMode.local);
    // A paid edit with an explicit empty list may replace local lines only
    // after matching the original order. An absent list is inconclusive.
    final localItems = [
      {'salesub_prd_id': 2, 'salesub_unit_id': 3, 'salesub_qty': 1,
        'sales_ord_sub_id': null, 'salesub_rate': 25},
    ];
    final paid = {
      ...create, 'res_status': 3, 'sale_pay_type': 2, 'sq_total': 25,
      'cash_amnt': 25, 'sq_inv_no': 43, 'sale_items': localItems,
      'res_table': {
        'rt_id': 1,
        'processing_table': [
          {'sq_id': 42, 'sq_inv_no': 43, 'rt_id': 1, 'sales_odr_branch_inv': 'SO-1'},
        ],
      },
    };
    await db.update('orders', {'is_synced': 0, 'create_payload': null,
      'payload': jsonEncode(paid)});
    await db.update('payments', {'is_synced': 0});
    api.openEdit = {
      'sales_odr_id': 42, 'sales_odr_inv_no': 43, 'sales_odr_total': 25,
      'sales_odr_table_id': 1, 'sales_odr_pos_status': 1,
      'sales_odr_sales_inv_no': 0, 'sales_odr_paid': 0,
      'sales_odr_branch_inv': 'SO-1',
    };
    final before = api.updates.length;
    expect(await switchOnline(), OnlineSwitchResult.pending);
    api.openEdit!['sales_order_sub'] = [];
    api.openEdit!['sales_odr_total'] = 26;
    expect(await switchOnline(), OnlineSwitchResult.pending);
    expect(api.updates, hasLength(before));
    api.openEdit!['sales_odr_total'] = 25;
    final snapshot = (await storage.getUnsyncedOrders()).single;
    await storage.saveSetting('paid_edit_attempt_$uuid',
        jsonEncode([42, 43, snapshot['payload']]));
    expect(await switchOnline(), OnlineSwitchResult.pending);
    expect(api.updates, hasLength(before));
    final review = sync.orderSyncIssues[uuid]!;
    expect(review.canReviewAttempt, isTrue);
    await sync.retryReviewedAttempt(review, snapshot);
    expect(api.updates.last['sale_items'], localItems);
    expect(await storage.getUnsyncedPayments(), isEmpty);
    expect(await storage.getUnsyncedOrders(), isEmpty);
    expect(api.updates, hasLength(before + 1));
    api.soldEdit = {
      'sq_id': 42, 'sq_inv_no': 43, 'tot_amount': 25, 'sq_flag': 2,
      'sales_odr_sales_branch_inv': 'SALE-597', 'sales_odr_paid': 0,
      'sales_odr_pay_type': 0,
    };
    expect(await switchOnline(), OnlineSwitchResult.switched);
    expect(api.updates, hasLength(before + 1));
    expect(await storage.getUnsyncedPayments(), isEmpty);
    expect((await db.query('orders')).single['branch_inv'], 'SALE-597');

    // A sale converted outside the app must be reconciled without an update.
    await DeviceConfig.setOperationMode(OperationMode.local);
    await db.update('orders', {'is_synced': 0});
    await db.update('payments', {'is_synced': 0});
    // A mismatched live total must never clear the local payment.
    api.soldEdit!['tot_amount'] = 26;
    expect(await switchOnline(), OnlineSwitchResult.pending);
    expect(await storage.getUnsyncedPayments(), isNotEmpty);
    expect(api.updates, hasLength(before + 1));

    // A sold receipt may omit legacy status flags and clear the table.
    api.soldEdit!
      ..remove('sq_flag')
      ..['tot_amount'] = 25
      ..['sales_odr_table_id'] = 0
      ..['sq_branch_qt_no'] = ''
      ..['sales_odr_pos_status'] = 1;
    expect(await switchOnline(), OnlineSwitchResult.pending);
    expect(await storage.getUnsyncedPayments(), isNotEmpty);
    api.soldEdit!.remove('sales_odr_pos_status');
    expect(await switchOnline(), OnlineSwitchResult.switched);
    expect(await storage.getUnsyncedPayments(), isEmpty);
    expect(sync.orderSyncIssues.containsKey(uuid), isFalse);
    expect(api.updates, hasLength(before + 1));

    await DeviceConfig.setOperationMode(OperationMode.local);
    await db.update('orders', {'is_synced': 0});
    await db.update('payments', {'is_synced': 0});
    final confirmed = api.soldEdit;
    api.soldEdit = null;
    api.failNextUpdate = true;
    expect(await switchOnline(), OnlineSwitchResult.offline);
    expect(await switchOnline(), OnlineSwitchResult.pending);
    expect(api.updates, hasLength(before + 2));
    api.soldEdit = confirmed;
    expect(await switchOnline(), OnlineSwitchResult.switched);
    expect(api.updates, hasLength(before + 2));

    await DeviceConfig.setOperationMode(OperationMode.local);
    await DeviceConfig.setRole(DeviceRole.client);
    await db.update('orders', {'hub_synced': 0});
    expect(await switchOnline(), OnlineSwitchResult.pending);
    expect(DeviceConfig.isLocal, isTrue);
    expect(api.creates, hasLength(2));
    await storage.markOrderHubSynced(uuid);
    expect(await switchOnline(), OnlineSwitchResult.switched);
    expect(DeviceConfig.isOnline, isTrue);
  });
}
