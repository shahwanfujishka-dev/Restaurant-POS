import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/app/data/services/api_endpoints.dart';
import 'package:restaurant_pos/app/data/services/local_hub_network.dart';

class _LoopbackHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a running or unresolved peer blocks a second host', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));

    var status = 'online';
    var service = LocalHubNetwork.serviceName;
    var withdrawAfterReply = false;
    server.listen((request) async {
      if (request.uri.path != ApiEndpoints.hubStatus) {
        request.response.statusCode = HttpStatus.notFound;
      } else {
        request.response.write(jsonEncode({
          'success': true,
          'service': service,
          'role': 'host',
          'status': status,
          'hostDeviceId': 'device-b',
        }));
      }
      if (withdrawAfterReply) {
        status = 'withdrawn';
        withdrawAfterReply = false;
      }
      await request.response.close();
    });

    Future<LocalHubPeer?> findConflict(String deviceId) =>
        HttpOverrides.runWithHttpOverrides(
          () => LocalHubNetwork.findConflictingHost(
            localIps: [for (var suffix = 2; suffix <= 254; suffix++) '127.0.0.$suffix'],
            deviceId: deviceId,
            port: server.port,
          ),
          _LoopbackHttpOverrides(),
        );

    final expected = (ip: '127.0.0.1', port: server.port, deviceId: 'device-b');
    expect(await findConflict('device-a'), expected);

    status = 'starting';
    expect(await findConflict('device-z'), expected);
    // Even a candidate with priority must defer while its peer is still live.
    expect(await findConflict('device-a'), expected);
    withdrawAfterReply = true;
    expect(await findConflict('device-a'), isNull);

    service = 'Unrelated service';
    expect(await findConflict('device-z'), isNull);
  });
}
