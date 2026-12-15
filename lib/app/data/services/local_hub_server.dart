import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart' show Get, Inst;
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';
import 'package:uuid/uuid.dart';
import '../Device_Roles/device_roles.dart';
import '../utils/AppState.dart';
import 'api_endpoints.dart';
import 'database_helper.dart';
import 'local_hub_network.dart';
import 'local_hub_order_service.dart';
import 'sync_service.dart';

class LocalHubServer {
  static final LocalHubServer instance = LocalHubServer._internal();

  LocalHubServer._internal();

  HttpServer? _server;
  Future<void>? _starting;
  bool _ready = false;
  static String? lanIp;
  static const int defaultPort = 8080;

  int get port => _server?.port ?? defaultPort;
  bool get isRunning => _ready;
  String? get hostAddress => lanIp;
  int _activeDataRequests = 0;
  int _activeWrites = 0;
  bool get hasActiveWrites => _activeWrites > 0;
  bool get hasActiveDataRequests => _activeDataRequests > 0;
  final Map<String, String> _deviceTokens = {};
  final Map<String, Map<String, dynamic>> _deviceInfo = {}; // ← new

  List<Map<String, dynamic>> get connectedDevices => // ← new
      _deviceInfo.values.toList();

  void clearRegistrations() {
    _deviceTokens.clear();
    _deviceInfo.clear();
  }

  bool _isAuthorized(Request request) {
    final authorization = request.headers['authorization'];
    if (authorization == null || !authorization.startsWith('Bearer ')) {
      return false;
    }
    final token = authorization.substring(7).trim();
    return token.isNotEmpty && _deviceTokens.containsValue(token);
  }

  String? get serverUrl => lanIp != null ? 'http://$lanIp:$port' : null;

  String _generateAuthToken() {
    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    return base64UrlEncode(bytes);
  }

  Future<void> start() {
    if (isRunning || kIsWeb || AppState.isCaptain) return Future.value();
    return _starting ??= _start().whenComplete(() {
      _starting = null;
    });
  }

  static Future<void> configureClient(LocalHubPeer peer) async {
    if (DeviceConfig.hostDeviceId != peer.deviceId ||
        DeviceConfig.hostIp != peer.ip ||
        DeviceConfig.hostPort != peer.port) {
      await DeviceConfig.clearAuthToken();
    }
    await DeviceConfig.setHostIp(peer.ip);
    await DeviceConfig.setHostPort(peer.port);
    await DeviceConfig.setHostDeviceId(peer.deviceId);
    await DeviceConfig.setRole(DeviceRole.client);
  }

  Future<void> _start() async {
    try {
      if (DeviceConfig.deviceId.isEmpty) {
        await DeviceConfig.setDeviceId(const Uuid().v4());
      }
      final addresses = await LocalHubNetwork.localAddresses();
      if (addresses.isEmpty) throw StateError('No local network address');
      lanIp = addresses.first;
      final router = Router();

      router.get(ApiEndpoints.hubStatus, (Request request) async {
        debugPrint('[LocalHubServer] GET /hub/status called');
        return _jsonResponse({
          'success': true,
          'service': LocalHubNetwork.serviceName,
          'status': _ready ? 'online' : 'starting',
          'role': 'host',
          'hostIp': lanIp,
          'port': port,
          'hubUrl': serverUrl,
          'hostDeviceId': DeviceConfig.deviceId,
          if (_ready && AppState.isLoggedIn && !AppState.isChangingUser &&
              _isAuthorized(request)) ...{
            'vat_type': await DatabaseHelper.instance.getSetting('vat_type'),
            'catalog_revision': await DatabaseHelper.instance.getSetting('catalog_revision'),
            'cancellation_revision': LocalHubOrderService.instance.cancellationRevision,
          },
          'timestamp': DateTime.now().toIso8601String(),
        });
      });

      router.get(ApiEndpoints.hubHealth, (Request request) {
        debugPrint('[LocalHubServer] GET /health called');
        return _jsonResponse({'success': true, 'status': 'ok'});
      });

      router.post(ApiEndpoints.hubRegisterDevice, (Request request) async {
        debugPrint('[LocalHubServer] POST /device/register called');
        try {
          final body = await _readJson(request);
          final deviceId = body['deviceId']?.toString().trim() ?? '';
          final role = body['role']?.toString().trim() ?? '';

          if (deviceId.isEmpty || role.isEmpty) {
            debugPrint(
              '[LocalHubServer] POST /device/register missing deviceId or role',
            );
            return _errorResponse(
              'Device ID and role required',
              statusCode: 400,
            );
          }
          if (role != 'client') {
            debugPrint(
              '[LocalHubServer] POST /device/register only clients can register, got role: $role',
            );
            return _errorResponse('Only clients can register', statusCode: 400);
          }

          final authToken = _generateAuthToken();
          _deviceTokens[deviceId] = authToken;
          _deviceInfo[deviceId] = {
            // ← new
            'deviceId': deviceId,
            'deviceName': body['device_name']?.toString() ?? 'Unnamed Device',
            'userName': body['user_name']?.toString() ?? '',
            'connectedAt': DateTime.now().toIso8601String(),
          };

          debugPrint(
            '[LocalHubServer] POST /device/register success for deviceId: $deviceId',
          );
          return _jsonResponse({
            'success': true,
            'message': 'Device registered successfully',
            'data': {
              'deviceId': deviceId,
              'authToken': authToken,
              'hostIp': lanIp,
              'port': port,
            },
          });
        } catch (e) {
          debugPrint('[LocalHubServer] POST /device/register exception: $e');
          return _errorResponse(
            'Invalid registration request',
            statusCode: 400,
          );
        }
      });

      router.get(ApiEndpoints.hubPrinterAssignments, (Request request) async {
        debugPrint('[LocalHubServer] GET /printers/assignments called');
        if (!_isAuthorized(request)) {
          debugPrint('[LocalHubServer] GET /printers/assignments Unauthorized');
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        try {
          final assignments = await DatabaseHelper.instance
              .getAllTokenPrinterAssignments();
          return _jsonResponse({'success': true, 'data': assignments});
        } catch (e) {
          debugPrint(
            '[LocalHubServer] GET /printers/assignments exception: $e',
          );
          return _errorResponse(
            'Failed to fetch printer assignments: $e',
            statusCode: 500,
          );
        }
      });

      // ------------------------------------------------------------
      // ORDERS API
      // ------------------------------------------------------------

      router.post(ApiEndpoints.hubCreateOrder, (Request request) async {
        debugPrint('[LocalHubServer] POST /orders/create called');
        if (!_isAuthorized(request)) {
          debugPrint('[LocalHubServer] POST /orders/create Unauthorized');
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        try {
          final body = await _readJson(request);
          final result = await LocalHubOrderService.instance.createOrder(
            payload: body,
          );
          return _jsonResponse(result);
        } on HubSeatUnavailable {
          return _errorResponse(HubSeatUnavailable.message, statusCode: 409);
        } catch (e) {
          debugPrint('[LocalHubServer] POST /orders/create exception: $e');
          return _errorResponse('Failed to create order: $e', statusCode: 500);
        }
      });

      router.post(ApiEndpoints.hubUpdateOrder, (Request request) async {
        debugPrint('[LocalHubServer] POST /orders/update called');
        if (!_isAuthorized(request)) {
          debugPrint('[LocalHubServer] POST /orders/update Unauthorized');
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        try {
          final body = await _readJson(request);
          final result = await LocalHubOrderService.instance.updateOrder(
            payload: body,
          );
          return _jsonResponse(result);
        } on HubSeatUnavailable {
          return _errorResponse(HubSeatUnavailable.message, statusCode: 409);
        } on HubOrderConflict catch (conflict) {
          return _jsonResponse({
            'success': false,
            'message': HubOrderConflict.message,
            'already_paid': conflict.alreadyPaid,
          }, statusCode: 412);
        } catch (e) {
          debugPrint('[LocalHubServer] POST /orders/update exception: $e');
          return _errorResponse('Failed to update order: $e', statusCode: 500);
        }
      });

      router.post(ApiEndpoints.hubCancelOrder, (Request request) async {
        if (!_isAuthorized(request)) {
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        try {
          final body = await _readJson(request);
          final id = body['id'];
          if (id is! String || id.trim().isEmpty) {
            return _errorResponse('Order ID required', statusCode: 400);
          }
          await LocalHubOrderService.instance.cancelOrder(
            id.trim(),
            expectedStatus: body['expected_status']?.toString() ?? 'draft',
            expectedRevision: body['expected_hub_revision']?.toString(),
          );
          return _jsonResponse({'success': true});
        } on FormatException {
          return _errorResponse('Invalid cancellation request', statusCode: 400);
        } on StateError catch (e) {
          return _errorResponse(e.message, statusCode: 409);
        } catch (e) {
          debugPrint('[LocalHubServer] POST /orders/cancel exception: $e');
          return _errorResponse('Failed to cancel order', statusCode: 500);
        }
      });

      router.get(ApiEndpoints.hubListOrders, (Request request) async {
        debugPrint('[LocalHubServer] GET /orders/list called');
        if (!_isAuthorized(request)) {
          debugPrint('[LocalHubServer] GET /orders/list Unauthorized');
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        try {
          final service = LocalHubOrderService.instance;
          // A cancellation during the query must still trigger the next check.
          final revision = service.cancellationRevision;
          final result = await service.fetchOrders();
          return _jsonResponse({...result, 'cancellation_revision': revision});
        } catch (e) {
          debugPrint('[LocalHubServer] GET /orders/list exception: $e');
          return _errorResponse('Failed to fetch orders: $e', statusCode: 500);
        }
      });

      router.get(ApiEndpoints.hubListSoldOrders, (Request request) async {
        final date = request.url.queryParameters['date'];
        debugPrint('[LocalHubServer] GET /orders/sold called with date: $date');
        if (!_isAuthorized(request)) {
          debugPrint('[LocalHubServer] GET /orders/sold Unauthorized');
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        try {
          final result = await LocalHubOrderService.instance.fetchOrders(
            status: 'paid',
            date: date,
          );
          return _jsonResponse(result);
        } catch (e) {
          debugPrint('[LocalHubServer] GET /orders/sold exception: $e');
          return _errorResponse(
            'Failed to fetch sold orders: $e',
            statusCode: 500,
          );
        }
      });

      router.get(ApiEndpoints.hubOrderDetails, (Request request) async {
        final id = request.url.queryParameters['id'];
        debugPrint('[LocalHubServer] GET /orders/details called with id: $id');
        if (!_isAuthorized(request)) {
          debugPrint('[LocalHubServer] GET /orders/details Unauthorized');
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        try {
          if (id == null) {
            return _errorResponse('Order ID required', statusCode: 400);
          }
          final result = await LocalHubOrderService.instance.getOrderDetails(
            id,
          );
          return _jsonResponse(result);
        } catch (e) {
          debugPrint('[LocalHubServer] GET /orders/details exception: $e');
          return _errorResponse(
            'Failed to get order details: $e',
            statusCode: 500,
          );
        }
      });

      // ------------------------------------------------------------
      // MASTER DATA API
      // ------------------------------------------------------------

      router.get(ApiEndpoints.hubTables, (Request request) async {
        debugPrint('[LocalHubServer] GET /master/tables called');
        if (!_isAuthorized(request)) {
          debugPrint('[LocalHubServer] GET /master/tables Unauthorized');
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        try {
          final result = await LocalHubOrderService.instance
              .fetchMasterTables();
          return _jsonResponse(result);
        } catch (e) {
          debugPrint('[LocalHubServer] GET /master/tables exception: $e');
          return _errorResponse(
            'Failed to fetch master tables: $e',
            statusCode: 500,
          );
        }
      });

      router.get(ApiEndpoints.hubCategories, (Request request) async {
        debugPrint('[LocalHubServer] GET /master/categories called');
        if (!_isAuthorized(request)) {
          debugPrint('[LocalHubServer] GET /master/categories Unauthorized');
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        try {
          final result = await LocalHubOrderService.instance
              .fetchMasterCategories();
          return _jsonResponse({
            ...result,
            'vat_type': await DatabaseHelper.instance.getSetting('vat_type'),
            'captains': await DatabaseHelper.instance.getCaptains(),
          });
        } catch (e) {
          debugPrint('[LocalHubServer] GET /master/categories exception: $e');
          return _errorResponse(
            'Failed to fetch master categories: $e',
            statusCode: 500,
          );
        }
      });

      router.get(ApiEndpoints.hubCaptains, (Request request) async {
        debugPrint('[LocalHubServer] GET /master/captains called');
        if (!_isAuthorized(request)) {
          debugPrint('[LocalHubServer] GET /master/captains Unauthorized');
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        try {
          final result = await LocalHubOrderService.instance
              .fetchMasterCaptains();
          return _jsonResponse(result);
        } catch (e) {
          debugPrint('[LocalHubServer] GET /master/captains exception: $e');
          return _errorResponse(
            'Failed to fetch master captains: $e',
            statusCode: 500,
          );
        }
      });

      router.get(ApiEndpoints.hubProducts, (Request request) async {
        final categoryId = request.url.queryParameters['category_id'];
        final priceGroupId =
            int.tryParse(
              request.url.queryParameters['price_group_id'] ?? '0',
            ) ??
            0;
        debugPrint(
          '[LocalHubServer] GET /master/products called with categoryId: $categoryId, priceGroupId: $priceGroupId',
        );
        if (!_isAuthorized(request)) {
          debugPrint('[LocalHubServer] GET /master/products Unauthorized');
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        try {
          final result = await LocalHubOrderService.instance
              .fetchMasterProducts(
                categoryId: categoryId,
                priceGroupId: priceGroupId,
              );
          return _jsonResponse(result);
        } catch (e) {
          debugPrint('[LocalHubServer] GET /master/products exception: $e');
          return _errorResponse(
            'Failed to fetch master products: $e',
            statusCode: 500,
          );
        }
      });

      router.get(ApiEndpoints.hubProductUnits, (Request request) async {
        final productIdStr = request.url.queryParameters['product_id'];
        final priceGroupId =
            int.tryParse(
              request.url.queryParameters['price_group_id'] ?? '0',
            ) ??
            0;
        debugPrint(
          '[LocalHubServer] GET /master/product-units called with product_id: $productIdStr, price_group_id: $priceGroupId',
        );
        if (!_isAuthorized(request)) {
          debugPrint('[LocalHubServer] GET /master/product-units Unauthorized');
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        try {
          if (productIdStr == null) {
            return _errorResponse('Product ID required', statusCode: 400);
          }
          final productId = int.tryParse(productIdStr) ?? 0;
          final result = await LocalHubOrderService.instance
              .fetchMasterProductUnits(productId, priceGroupId);
          return _jsonResponse(result);
        } catch (e) {
          debugPrint(
            '[LocalHubServer] GET /master/product-units exception: $e',
          );
          return _errorResponse(
            'Failed to fetch master product units: $e',
            statusCode: 500,
          );
        }
      });

      router.post(ApiEndpoints.hubCreateKot, (Request request) async {
        if (!_isAuthorized(request)) {
          return _errorResponse('Unauthorized', statusCode: 401);
        }
        return _errorResponse(
          'Standalone KOT submission is unavailable.',
          statusCode: 501,
        );
      });

      final handler = const Pipeline()
          .addMiddleware(logRequests())
          .addHandler((request) async {
            final path = '/${request.url.path}';
            if (path == ApiEndpoints.hubStatus || path == ApiEndpoints.hubHealth) {
              return router.call(request);
            }
            if (!_ready) {
              return _errorResponse('Main Cashier is starting', statusCode: 503);
            }
            final canServe = path == ApiEndpoints.hubRegisterDevice
                ? AppState.branchToken.isNotEmpty
                : AppState.isLoggedIn;
            if (!canServe || AppState.isChangingUser) {
              return _errorResponse('POS user session unavailable', statusCode: 503);
            }
            final writing = request.method == 'POST';
            if (writing && (DeviceConfig.isOnline ||
                (Get.isRegistered<SyncService>() && Get.find<SyncService>().switchingOnline))) {
              return _errorResponse('Host is switching online. Retry later.', statusCode: 503);
            }
            if (writing) _activeWrites++;
            _activeDataRequests++;
            try {
              return await router.call(request);
            } finally {
              if (writing) _activeWrites--;
              _activeDataRequests--;
            }
          });
      _server = await shelf_io.serve(
        handler,
        InternetAddress.anyIPv4,
        defaultPort,
      );
      final conflict = await LocalHubNetwork.findConflictingHost(
        localIps: addresses,
        deviceId: DeviceConfig.deviceId,
        port: port,
        configuredIp: DeviceConfig.hostIp,
        configuredPort: DeviceConfig.hostPort,
      );
      if (conflict != null) throw LocalHubConflict(conflict);
      _ready = true;
      debugPrint('LOCAL HUB SERVER STARTED ON $serverUrl');
    } catch (e) {
      await _server?.close(force: true);
      _server = null;
      lanIp = null;
      rethrow;
    }
  }

  Future<void> stop() async {
    try {
      await _starting;
    } catch (_) {
      return;
    }
    final server = _server;
    if (server == null) return;
    _ready = false;
    try {
      await server.close(force: true);
    } finally {
      _server = null;
      lanIp = null;
    }
  }

  Future<Map<String, dynamic>> _readJson(Request request) async {
    final body = await request.readAsString();
    if (body.trim().isEmpty) return {};
    return jsonDecode(body) as Map<String, dynamic>;
  }

  Response _jsonResponse(Map<String, dynamic> data, {int statusCode = 200}) {
    return Response(
      statusCode,
      body: jsonEncode(data),
      headers: {
        'content-type': 'application/json',
        'access-control-allow-origin': '*',
      },
    );
  }

  Response _errorResponse(String message, {int statusCode = 500}) {
    return _jsonResponse({
      'success': false,
      'message': message,
    }, statusCode: statusCode);
  }
}
