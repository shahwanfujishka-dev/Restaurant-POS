import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart' show DioException;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/services/api_endpoints.dart';
import 'package:restaurant_pos/app/data/services/api_services.dart';
import 'package:restaurant_pos/app/data/services/local_hub_client.dart';
import 'package:restaurant_pos/app/data/services/local_hub_order_service.dart';

class _LoopbackHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('master sync backs off and recovers only after fresh successes', () {
    final throttle = MasterSyncThrottle();
    void succeed(int count) {
      for (var i = 0; i < count; i++) {
        throttle.succeeded(throttle.generation);
      }
    }

    expect(throttle.spacing.inMilliseconds, 75);
    final beforeLimit = throttle.generation;
    throttle.rateLimited();
    expect(throttle.spacing.inMilliseconds, 150);
    succeed(9);
    throttle.succeeded(beforeLimit);
    expect(throttle.spacing.inMilliseconds, 150);
    throttle.rateLimited();
    expect(throttle.spacing.inMilliseconds, 300);
    succeed(1);
    expect(throttle.spacing.inMilliseconds, 300);
    throttle.rateLimited();
    throttle.rateLimited();
    expect(throttle.spacing.inMilliseconds, 600);
    for (final expected in [300, 150, 75, 75]) {
      succeed(10);
      expect(throttle.spacing.inMilliseconds, expected);
    }
  });

  test('signed-in cloud and hub POST requests send usr_id in JSON', () async {
    final directory = await Directory.systemTemp.createTemp('pos_api_identity_');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    messenger.setMockMethodCallHandler(pathProvider, (_) async => directory.path);
    await GetStorage.init();
    final storage = GetStorage();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final host = server.address.address;
    final port = server.port;
    storage.writeInMemory('base_url', 'http://$host:$port/');
    storage.writeInMemory('branch_id', '23');
    addTearDown(() async {
      await server.close(force: true);
      // GetStorage flushes its backup independently of the write future.
      final backup = File('${directory.path}/GetStorage.bak');
      for (var attempt = 0; attempt < 100; attempt++) {
        if (await backup.exists() &&
            (await backup.readAsString()).contains('local-hub-token')) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      await directory.delete(recursive: true);
      Get.reset();
      messenger.setMockMethodCallHandler(pathProvider, null);
    });

    final requests = <String, Map<String, dynamic>>{};
    final productBodies = <Map<String, dynamic>>[];
    final cooldown = Stopwatch();
    var rejected = 0;
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      final payload = jsonDecode(body) as Map<String, dynamic>;
      final product = request.uri.path == '/${ApiEndpoints.getProducts}';
      if (product) productBodies.add(payload);
      if ((product && productBodies.length == 1) || request.uri.path == '/limited') {
        if (product) {
          cooldown.start();
        } else {
          rejected++;
        }
        request.response.statusCode = 429;
        request.response.headers.set('Retry-After', product ? '1' : '0');
        await request.response.close();
        return;
      }
      if (request.uri.path == ApiEndpoints.hubUpdateOrder &&
          payload.containsKey('uuid')) {
        request.response.statusCode = 412;
        request.response.write(jsonEncode({
          'success': false,
          if (payload['uuid'] == 'settled') 'already_paid': true,
        }));
        await request.response.close();
        return;
      }
      requests[request.uri.toString()] = payload;
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode({
        'status': 200,
        'success': true,
        'data': {'authToken': 'local-hub-token'},
      }));
      await request.response.close();
    });

    await HttpOverrides.runWithHttpOverrides(() async {
      final api = Get.put(ApiService());
      await api.postForMasterSync(ApiEndpoints.getTables, data: const {});
      await api.postForMasterSync(ApiEndpoints.getProducts, data: const {'category_id': 7});
      expect(cooldown.elapsedMilliseconds, greaterThanOrEqualTo(950));
      expect(productBodies, [
        {'branch_id': 23, 'category_id': 7},
        {'branch_id': 23, 'category_id': 7},
      ]);
      await expectLater(api.postForMasterSync('limited', data: const {}), throwsA(
        isA<DioException>().having((e) => e.response?.statusCode, 'status', 429),
      ));
      expect(rejected, 4);
      storage.writeInMemory('usr_id', 42);
      storage.writeInMemory('user_profile', {'usr_id': 42});
      await api.postForMasterSync(
        ApiEndpoints.downloadCategories,
        data: {'part_no': 0},
      );
      await api.post(ApiEndpoints.getUpiSettings);
      await api.post(ApiEndpoints.createSalesOrder, data: {'usr_id': 17});
      await api.post(ApiEndpoints.login, data: {'company_code': 'TEST'});
      await api.post(ApiEndpoints.branchToken, data: {'branch_id': 1});
      final hub = LocalHubClient.instance;
      await hub.registerDevice(
        hostIp: host,
        port: port,
        deviceName: 'Test POS',
        role: 'client',
      );
      await hub.createOrder(order: {'uuid': 'new'}, hostIp: host, port: port);
      await hub.updateOrder(order: {'usr_id': 17}, hostIp: host, port: port);
      for (final id in ['settled', 'edited']) {
        await expectLater(
          hub.updateOrder(order: {'uuid': id}, hostIp: host, port: port),
          throwsA(isA<HubOrderConflict>().having(
            (error) => error.alreadyPaid, 'already paid', id == 'settled',
          )),
        );
      }
      await hub.cancelOrder(
        orderId: 'ORD-placed',
        expectedStatus: 'pending',
        expectedRevision: 'rev-1',
        hostIp: host,
        port: port,
      );
    }, _LoopbackHttpOverrides());

    expect(requests['/${ApiEndpoints.getTables}'], {'branch_id': 23});
    expect(requests['/${ApiEndpoints.downloadCategories}'], {
      'part_no': 0,
      'branch_id': 23,
      'usr_id': 42,
    });
    expect(requests['/${ApiEndpoints.getUpiSettings}'], {'usr_id': 42});
    expect(requests['/${ApiEndpoints.createSalesOrder}'], {'usr_id': 17});
    expect(requests['/${ApiEndpoints.login}'], {'company_code': 'TEST'});
    expect(requests['/${ApiEndpoints.branchToken}'], {'branch_id': 1});
    expect(requests[ApiEndpoints.hubRegisterDevice]?['usr_id'], 42);
    expect(requests[ApiEndpoints.hubCreateOrder], {'uuid': 'new', 'usr_id': 42});
    expect(requests[ApiEndpoints.hubUpdateOrder], {'usr_id': 17});
    final cancellation = requests.entries.singleWhere(
      (entry) => Uri.parse(entry.key).path == ApiEndpoints.hubCancelOrder,
    );
    expect(cancellation.value, {
      'id': 'ORD-placed',
      'expected_status': 'pending',
      'expected_hub_revision': 'rev-1',
      'usr_id': 42,
    });
  });
}
