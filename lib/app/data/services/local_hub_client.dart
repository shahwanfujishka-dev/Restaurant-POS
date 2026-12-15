import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import '../Device_Roles/device_roles.dart';
import '../utils/AppState.dart';
import 'api_debug_log.dart';
import 'api_endpoints.dart';
import 'local_hub_order_service.dart' show HubOrderConflict, HubSeatUnavailable;

class LocalHubClient {
  static final LocalHubClient instance = LocalHubClient._internal();
  LocalHubClient._internal();

  Future<http.Response> _request(
    String method,
    Uri url, {
    Map<String, String>? headers,
    String? body,
    required Duration timeout,
  }) async {
    ApiDebugLog.request(method, url, body);
    try {
      final pending = method == 'POST'
          ? http.post(url, headers: headers, body: body)
          : http.get(url, headers: headers);
      final response = await pending.timeout(timeout);
      ApiDebugLog.response(method, url, response.statusCode, response.body);
      return response;
    } catch (error) {
      ApiDebugLog.failure(method, url, error.runtimeType.toString());
      rethrow;
    }
  }

  Uri _url({
    required String hostIp,
    required int port,
    required String path,
    Map<String, String>? queryParameters,
  }) {
    return Uri.http('$hostIp:$port', path, {
      ...?queryParameters,
      if (AppState.isLoggedIn) 'usr_id': AppState.userId,
    });
  }

  Future<Map<String, dynamic>> testConnection({
    required String hostIp,
    int port = 8080,
  }) async {
    final url = _url(hostIp: hostIp, port: port, path: ApiEndpoints.hubStatus);
    final paired = DeviceConfig.isLocal && DeviceConfig.isClient &&
        DeviceConfig.hostIp == hostIp && DeviceConfig.hostPort == port &&
        DeviceConfig.hasAuthToken;
    try {
      final response = await _request(
        'GET',
        url,
        headers: paired ? _authenticatedHeaders() : null,
        timeout: const Duration(seconds: 5),
      );
      if (response.statusCode != 200)
        throw Exception('Hub returned HTTP ${response.statusCode}');
      final data = jsonDecode(response.body);
      if (data is! Map<String, dynamic> || data['success'] != true) {
        throw StateError('Hub connection failed');
      }
      if (data['status'] == 'starting') {
        throw StateError('Main Cashier is still starting');
      }
      return data;
    } catch (e) {
      debugPrint('LOCAL HUB CLIENT ERROR: $e');
      rethrow;
    }
  }

  Future<Map<String, dynamic>> registerDevice({
    required String hostIp,
    int port = 8080,
    required String deviceName,
    required String role,
    String? deviceId,
    String? userId,
    String? userName,
  }) async {
    final url = Uri.http('$hostIp:$port', ApiEndpoints.hubRegisterDevice);
    final version = AppState.sessionVersion;
    final currentUserId = AppState.isLoggedIn ? AppState.userId : '';
    final registrationUserId =
        userId == null || userId.trim().isEmpty ? currentUserId : userId;
    try {
      if (AppState.isChangingUser) {
        throw StateError('POS user session changed');
      }
      final response = await _request(
        'POST',
        url,
        headers: {'Content-Type': 'application/json'},
        body: jsonEncode({
          'deviceId': deviceId,
          'device_name': deviceName,
          'role': role,
          'user_id': registrationUserId.isEmpty ? null : registrationUserId,
          if (registrationUserId.isNotEmpty)
            'usr_id': int.tryParse(registrationUserId) ?? registrationUserId,
          'user_name': userName,
        }),
        timeout: const Duration(seconds: 10),
      );

      if (response.statusCode != 200)
        throw Exception('Hub returned HTTP ${response.statusCode}');
      final data = jsonDecode(response.body);
      final registrationData = data['data'] as Map<String, dynamic>?;
      if (registrationData == null)
        throw Exception('Registration data missing');
      final token = registrationData['authToken']?.toString() ?? '';
      if (token.isEmpty) throw Exception('No auth token returned');

      if (AppState.isChangingUser || version != AppState.sessionVersion) {
        throw StateError('POS user session changed');
      }
      await DeviceConfig.setAuthToken(token);
      return data;
    } catch (e) {
      debugPrint('LOCAL HUB REGISTER ERROR: $e');
      rethrow;
    }
  }

  Future<http.Response> _sendAuthenticatedRequest(
    Future<http.Response> Function(Map<String, String> headers) requestFn, {
    required String hostIp,
    int port = 8080,
  }) async {
    final version = AppState.sessionVersion;
    void checkSession() {
      if (AppState.isChangingUser || version != AppState.sessionVersion) {
        throw StateError('POS user session changed');
      }
    }

    try {
      checkSession();
      final response = await requestFn(_authenticatedHeaders());
      checkSession();
      if (response.statusCode == 401) {
        debugPrint(
            '[LocalHubClient] Received 401 Unauthorized. Attempting auto re-registration...');
        await _autoReRegister(hostIp: hostIp, port: port);
        checkSession();
        final retry = await requestFn(_authenticatedHeaders());
        checkSession();
        return retry;
      }
      return response;
    } catch (e) {
      rethrow;
    }
  }

  Future<void> _autoReRegister(
      {required String hostIp, int port = 8080}) async {
    try {
      String devId = DeviceConfig.deviceId;
      if (devId.isEmpty) {
        devId = DateTime.now().millisecondsSinceEpoch.toString();
        await DeviceConfig.setDeviceId(devId);
      }
      await registerDevice(
        hostIp: hostIp,
        port: port,
        deviceName: '${DeviceConfig.isDesktop ? "Desktop" : "Mobile"} Client',
        role: 'client',
        deviceId: devId,
        userName: AppState.username.isEmpty ? null : AppState.username,
      );
    } catch (e) {
      debugPrint('[LocalHubClient] Auto re-registration failed: $e');
      rethrow;
    }
  }

  Future<Map<String, dynamic>> createOrder({
    required Map<String, dynamic> order,
    required String hostIp,
    int port = 8080,
  }) async {
    final url = Uri.http('$hostIp:$port', ApiEndpoints.hubCreateOrder);
    try {
      final response = await _sendAuthenticatedRequest(
        (headers) => _request(
          'POST',
          url,
          headers: headers,
          body: _orderBody(order),
          timeout: const Duration(seconds: 15),
        ),
        hostIp: hostIp,
        port: port,
      );

      if (response.statusCode == 409) throw const HubSeatUnavailable();
      if (response.statusCode != 200) {
        throw Exception('Hub returned HTTP ${response.statusCode}');
      }

      final data = jsonDecode(response.body);
      if (data is Map && data['success'] == false) {
        throw Exception(data['message'] ?? 'Hub rejected the request');
      }
      return Map<String, dynamic>.from(data);
    } catch (e) {
      debugPrint('LOCAL HUB CREATE ORDER ERROR: $e');
      rethrow;
    }
  }

  Future<Map<String, dynamic>> updateOrder({
    required Map<String, dynamic> order,
    required String hostIp,
    int port = 8080,
  }) async {
    final url = Uri.http('$hostIp:$port', ApiEndpoints.hubUpdateOrder);
    try {
      final response = await _sendAuthenticatedRequest(
        (headers) => _request(
          'POST',
          url,
          headers: headers,
          body: _orderBody(order),
          timeout: const Duration(seconds: 15),
        ),
        hostIp: hostIp,
        port: port,
      );

      if (response.statusCode == 412) {
        try {
          final conflict = jsonDecode(response.body);
          throw HubOrderConflict(
            alreadyPaid: conflict is Map && conflict['already_paid'] == true,
          );
        } on FormatException {
          throw const HubOrderConflict();
        }
      }
      if (response.statusCode == 409) throw const HubSeatUnavailable();
      if (response.statusCode != 200) {
        throw Exception('Hub returned HTTP ${response.statusCode}');
      }

      final data = jsonDecode(response.body);
      if (data is Map && data['success'] == false) {
        throw Exception(data['message'] ?? 'Hub rejected the request');
      }
      return Map<String, dynamic>.from(data);
    } catch (e) {
      debugPrint('LOCAL HUB UPDATE ORDER ERROR: $e');
      rethrow;
    }
  }

  Future<void> cancelOrder({
    required String orderId,
    required String expectedStatus,
    String? expectedRevision,
    required String hostIp,
    required int port,
  }) async {
    final url = _url(hostIp: hostIp, port: port, path: ApiEndpoints.hubCancelOrder);
    final response = await _sendAuthenticatedRequest(
      (headers) => _request(
        'POST',
        url,
        headers: headers,
        body: _orderBody({
          'id': orderId,
          'expected_status': expectedStatus,
          if (expectedRevision != null) 'expected_hub_revision': expectedRevision,
        }),
        timeout: const Duration(seconds: 15),
      ),
      hostIp: hostIp,
      port: port,
    );
    if (response.statusCode != 200) {
      throw StateError('Hub cancellation returned HTTP ${response.statusCode}');
    }
    final data = jsonDecode(response.body);
    if (data is! Map || data['success'] != true) {
      throw StateError('Hub did not confirm the cancellation');
    }
  }

  Future<Map<String, dynamic>> fetchActiveOrders({
    required String hostIp,
    int port = 8080,
  }) async {
    final url = _url(hostIp: hostIp, port: port, path: ApiEndpoints.hubListOrders);
    try {
      final response = await _sendAuthenticatedRequest(
        (headers) => _request(
          'GET',
          url,
          headers: headers,
          timeout: const Duration(seconds: 10),
        ),
        hostIp: hostIp,
        port: port,
      );
      if (response.statusCode != 200)
        throw Exception('Hub returned ${response.statusCode}');
      return jsonDecode(response.body);
    } catch (e) {
      debugPrint('LOCAL HUB FETCH ACTIVE ERROR: $e');
      rethrow;
    }
  }

  Future<Map<String, dynamic>> fetchSoldOrders({
    required String hostIp,
    int port = 8080,
    required String date,
  }) async {
    final url = _url(
      hostIp: hostIp,
      port: port,
      path: ApiEndpoints.hubListSoldOrders,
      queryParameters: {'date': date},
    );
    try {
      final response = await _sendAuthenticatedRequest(
        (headers) => _request(
          'GET',
          url,
          headers: headers,
          timeout: const Duration(seconds: 10),
        ),
        hostIp: hostIp,
        port: port,
      );
      if (response.statusCode != 200)
        throw Exception('Hub returned ${response.statusCode}');
      return jsonDecode(response.body);
    } catch (e) {
      debugPrint('LOCAL HUB FETCH SOLD ERROR: $e');
      rethrow;
    }
  }

  Future<Map<String, dynamic>> fetchOrderDetails({
    required String hostIp,
    int port = 8080,
    required String orderId,
  }) async {
    final url = _url(
      hostIp: hostIp,
      port: port,
      path: ApiEndpoints.hubOrderDetails,
      queryParameters: {'id': orderId},
    );
    try {
      final response = await _sendAuthenticatedRequest(
        (headers) => _request(
          'GET',
          url,
          headers: headers,
          timeout: const Duration(seconds: 10),
        ),
        hostIp: hostIp,
        port: port,
      );
      if (response.statusCode != 200)
        throw Exception('Hub returned ${response.statusCode}');
      return jsonDecode(response.body);
    } catch (e) {
      debugPrint('LOCAL HUB FETCH DETAILS ERROR: $e');
      rethrow;
    }
  }

  // Master Data Methods

  Future<Map<String, dynamic>> fetchMasterTables({
    required String hostIp,
    int port = 8080,
  }) async {
    final url = _url(hostIp: hostIp, port: port, path: ApiEndpoints.hubTables);
    try {
      final response = await _sendAuthenticatedRequest(
        (headers) => _request(
          'GET',
          url,
          headers: headers,
          timeout: const Duration(seconds: 10),
        ),
        hostIp: hostIp,
        port: port,
      );
      if (response.statusCode != 200)
        throw Exception('Hub returned ${response.statusCode}');
      return jsonDecode(response.body);
    } catch (e) {
      debugPrint('LOCAL HUB FETCH MASTER TABLES ERROR: $e');
      rethrow;
    }
  }

  Future<Map<String, dynamic>> fetchMasterCategories({
    required String hostIp,
    int port = 8080,
  }) async {
    final url = _url(hostIp: hostIp, port: port, path: ApiEndpoints.hubCategories);
    try {
      final response = await _sendAuthenticatedRequest(
        (headers) => _request(
          'GET',
          url,
          headers: headers,
          timeout: const Duration(seconds: 10),
        ),
        hostIp: hostIp,
        port: port,
      );
      if (response.statusCode != 200)
        throw Exception('Hub returned ${response.statusCode}');
      return jsonDecode(response.body);
    } catch (e) {
      debugPrint('LOCAL HUB FETCH MASTER CATEGORIES ERROR: $e');
      rethrow;
    }
  }

  Future<Map<String, dynamic>> fetchMasterCaptains({
    required String hostIp,
    int port = 8080,
  }) async {
    final url = _url(hostIp: hostIp, port: port, path: ApiEndpoints.hubCaptains);
    try {
      final response = await _sendAuthenticatedRequest(
        (headers) => _request(
          'GET',
          url,
          headers: headers,
          timeout: const Duration(seconds: 10),
        ),
        hostIp: hostIp,
        port: port,
      );
      if (response.statusCode != 200)
        throw Exception('Hub returned ${response.statusCode}');
      return jsonDecode(response.body);
    } catch (e) {
      debugPrint('LOCAL HUB FETCH MASTER CAPTAINS ERROR: $e');
      rethrow;
    }
  }

  Future<Map<String, dynamic>> fetchPrinterAssignments({
    required String hostIp,
    int port = 8080,
  }) async {
    final url = _url(hostIp: hostIp, port: port, path: ApiEndpoints.hubPrinterAssignments);
    try {
      final response = await _sendAuthenticatedRequest(
        (headers) => _request(
          'GET',
          url,
          headers: headers,
          timeout: const Duration(seconds: 10),
        ),
        hostIp: hostIp,
        port: port,
      );
      if (response.statusCode != 200)
        throw Exception('Hub returned ${response.statusCode}');
      return jsonDecode(response.body);
    } catch (e) {
      debugPrint('LOCAL HUB FETCH PRINTER ASSIGNMENTS ERROR: $e');
      rethrow;
    }
  }

  Future<Map<String, dynamic>> fetchMasterProducts({
    required String hostIp,
    int port = 8080,
    String? categoryId,
    int priceGroupId = 0,
  }) async {
    final url = _url(
      hostIp: hostIp,
      port: port,
      path: ApiEndpoints.hubProducts,
      queryParameters: {
        if (categoryId != null) 'category_id': categoryId,
        'price_group_id': priceGroupId.toString(),
      },
    );
    try {
      final response = await _sendAuthenticatedRequest(
        (headers) => _request(
          'GET',
          url,
          headers: headers,
          timeout: const Duration(seconds: 10),
        ),
        hostIp: hostIp,
        port: port,
      );
      if (response.statusCode != 200) {
        throw Exception('Hub returned ${response.statusCode}');
      }
      return jsonDecode(response.body);
    } catch (e) {
      debugPrint('LOCAL HUB FETCH MASTER PRODUCTS ERROR: $e');
      rethrow;
    }
  }

  Future<Map<String, dynamic>> fetchMasterProductUnits({
    required String hostIp,
    required int port,
    required int productId,
    required int priceGroupId,
  }) async {
    final url = _url(
      hostIp: hostIp,
      port: port,
      path: ApiEndpoints.hubProductUnits,
      queryParameters: {
        'product_id': productId.toString(),
        'price_group_id': priceGroupId.toString(),
      },
    );
    final response = await _sendAuthenticatedRequest(
      (headers) => _request(
        'GET', url, headers: headers, timeout: const Duration(seconds: 5),
      ),
      hostIp: hostIp,
      port: port,
    );
    if (response.statusCode != 200) {
      throw Exception('Hub returned ${response.statusCode}');
    }
    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  String _orderBody(Map<String, dynamic> order) {
    final owner = int.tryParse(order['usr_id']?.toString() ?? '');
    final userId = AppState.isLoggedIn ? int.tryParse(AppState.userId) : null;
    return jsonEncode({
      ...order,
      if ((owner == null || owner <= 0) && userId != null) 'usr_id': userId,
    });
  }

  Map<String, String> _authenticatedHeaders() {
    final token = DeviceConfig.authToken;
    if (token.isEmpty) throw Exception('Device not registered');
    return {
      'Content-Type': 'application/json',
      'Authorization': 'Bearer $token',
    };
  }

}