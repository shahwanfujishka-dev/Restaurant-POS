import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/services/api_endpoints.dart';
import 'package:restaurant_pos/app/data/services/api_services.dart';
import 'package:restaurant_pos/app/data/services/local_hub_client.dart';

class _LoopbackHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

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
    storage.writeInMemory('usr_id', 42);
    storage.writeInMemory('user_profile', {'usr_id': 42});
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
    server.listen((request) async {
      final body = await utf8.decoder.bind(request).join();
      requests[request.uri.toString()] = jsonDecode(body) as Map<String, dynamic>;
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
    }, _LoopbackHttpOverrides());

    expect(requests['/${ApiEndpoints.downloadCategories}'], {
      'part_no': 0,
      'usr_id': 42,
    });
    expect(requests['/${ApiEndpoints.getUpiSettings}'], {'usr_id': 42});
    expect(requests['/${ApiEndpoints.createSalesOrder}'], {'usr_id': 17});
    expect(requests['/${ApiEndpoints.login}'], {'company_code': 'TEST'});
    expect(requests['/${ApiEndpoints.branchToken}'], {'branch_id': 1});
    expect(requests[ApiEndpoints.hubRegisterDevice]?['usr_id'], 42);
    expect(requests[ApiEndpoints.hubCreateOrder], {'uuid': 'new', 'usr_id': 42});
    expect(requests[ApiEndpoints.hubUpdateOrder], {'usr_id': 17});
  });
}
