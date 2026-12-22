import 'dart:async';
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
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _InterruptedServer extends ApiService {
  final requests = <String>[];
  final accepted = <String, int>{};
  bool offline = true;
  bool dropThirdReply = true;
  bool hang = false;
  CancelToken? lastToken;

  @override
  Future<Response> post(String path, {
    dynamic data,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    final request = RequestOptions(path: path);
    final id = data['client_uuid']?.toString() ?? path;
    requests.add(id);
    lastToken = cancelToken;
    if (hang) return Completer<Response>().future;
    if (offline) {
      throw DioException(requestOptions: request, type: DioExceptionType.connectionError);
    }
    if (path == ApiEndpoints.settleSalesOrder) {
      return Response(requestOptions: request, statusCode: 200, data: {'success': true});
    }
    // Model an idempotent server committing the order before the reply is lost.
    final number = accepted.putIfAbsent(id, () => 1185 + accepted.length);
    if (dropThirdReply && number == 1187) {
      dropThirdReply = false;
      throw DioException(requestOptions: request, type: DioExceptionType.receiveTimeout);
    }
    return Response(requestOptions: request, statusCode: 200,
        data: {'id': number, 'inv_no': number});
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pos_network_');
    messenger.setMockMethodCallHandler(channel, (_) async => root.path);
    await GetStorage.init();
  });
  tearDownAll(() async {
    await GetStorage().save();
    await root.delete(recursive: true);
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('pause the batch on disconnect, keep acknowledgements and resume pending uploads', () async {
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    DatabaseHelper.configureDatabasesDirectory(root.path);
    await GetStorage().write('user_profile', {'usr_id': 7});
    await GetStorage().write('usr_id', 7);
    await DeviceConfig.setRole(DeviceRole.server);
    await DeviceConfig.setOperationMode(OperationMode.local);
    final storage = DatabaseHelper.instance;
    final db = await storage.database;
    addTearDown(() async {
      Get.reset();
      await db.close();
      await GetStorage().save();
    });
    final api = _InterruptedServer();
    Get.put<ApiService>(api);
    final sync = SyncService();
    final ids = List.generate(5, (i) => 'ORD-${i + 1}-test');
    for (final id in ids) {
      await db.insert('orders', {
        'uuid': id, 'status': 'pending', 'payload': '{"sale_items":[]}',
      });
    }
    await sync.syncPendingOrders();
    expect(api.requests, [ids.first]);
    expect(sync.uploadTimedOut, isFalse);
    expect(await storage.getUnsyncedOrdersCount(), 5);
    expect(sync.uploadPaused.value, isTrue);
    expect(sync.orderSyncIssues, isEmpty);
    expect(sync.isSyncing.value, isFalse);
    expect(sync.orderProgress.value, isNull);

    api.offline = false;
    api.requests.clear();
    await sync.syncPendingOrders();
    expect(api.requests, ids.take(3).toList());
    expect(sync.uploadTimedOut, isTrue);
    expect(await storage.getUnsyncedOrdersCount(), 3);
    expect(sync.uploadPaused.value, isTrue);
    expect(sync.lastSuccessfulLiveSync, isNull);
    expect(sync.orderSyncIssues, isEmpty);

    api.requests.clear();
    await sync.syncPendingOrders();
    expect(api.requests, ids.skip(2).toList());
    expect(api.accepted, hasLength(5));
    expect(await storage.getUnsyncedOrdersCount(), 0);
    expect(sync.uploadPaused.value, isFalse);
    final last = sync.lastSuccessfulLiveSync;
    expect(last, isNotNull);

    for (final id in ids.take(2)) {
      await db.insert('payments', {
        'order_uuid': id, 'amount': 15, 'method': 'cash', 'is_synced': 0,
      });
    }
    api.requests.clear();
    api.hang = true;
    await sync.syncPendingOrders().timeout(const Duration(seconds: 20));
    expect(api.lastToken!.isCancelled, isTrue);
    expect(api.requests, [ApiEndpoints.settleSalesOrder]);
    expect(sync.uploadPaused.value, isTrue);
    expect(sync.lastSuccessfulLiveSync, last);
    expect(await storage.getUnsyncedPaymentsCount(), 2);
    api.hang = false;
    await sync.syncPendingOrders();
    expect(await storage.getUnsyncedPaymentsCount(), 0);
    expect(sync.uploadPaused.value, isFalse);
  });
}
