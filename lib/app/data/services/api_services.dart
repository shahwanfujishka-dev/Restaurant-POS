import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get_state_manager/src/rx_flutter/rx_disposable.dart';
import 'package:get_storage/get_storage.dart';

import '../utils/AppState.dart';
import 'api_endpoints.dart';

class ApiService extends GetxService {
  static const _sessionVersionKey = 'posSessionVersion';
  late Dio _dio;
  final storage = GetStorage();

  static const String defaultUrl = "https://fujishkacloud.in/backend/";

  String get baseUrl {
    String url = AppState.serverUrl;
    if (url.isEmpty || !url.startsWith('http')) {
      return defaultUrl;
    }
    return url.endsWith('/') ? url : '$url/';
  }

  @override
  void onInit() {
    super.onInit();
    _initializeDio();
  }

  void _initializeDio() {
    _dio = Dio(
      BaseOptions(
        baseUrl: baseUrl,
        connectTimeout: const Duration(seconds: 90),
        receiveTimeout: const Duration(seconds: 90),
        sendTimeout: const Duration(seconds: 90),
        headers: {
          'Content-Type': 'application/json',
          'Accept': 'application/json',
        },
      ),
    );

    _dio.transformer = BackgroundTransformer();

    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          options.baseUrl = baseUrl;
          options.headers['mobileapptoken'] = AppState.token;
          if (AppState.isChangingUser) {
            return handler.reject(_sessionChanged(options));
          }
          if (AppState.isLoggedIn &&
              options.path != ApiEndpoints.login &&
              options.path != ApiEndpoints.branchToken) {
            options.extra[_sessionVersionKey] = AppState.sessionVersion;
            _addUserId(options);
          }

          if (kDebugMode) {
            print(
              '🚀 [API] REQUEST: ${options.method} ${options.baseUrl}${options.path}',
            );
          }
          return handler.next(options);
        },
        onResponse: (response, handler) {
          final options = response.requestOptions;
          final version = options.extra[_sessionVersionKey];
          if (version != null && version != AppState.sessionVersion) {
            return handler.reject(_sessionChanged(options));
          }
          if (kDebugMode) {
            print(
              '✅ [API] RESPONSE [${response.statusCode}] ${response.requestOptions.path}',
            );
          }
          return handler.next(response);
        },
        onError: (DioException e, handler) {
          _logError(e);
          return handler.next(e);
        },
      ),
    );
  }

  DioException _sessionChanged(RequestOptions options) => DioException(
    requestOptions: options,
    type: DioExceptionType.cancel,
    error: 'POS user session changed',
  );

  void _addUserId(RequestOptions options) {
    final userId = int.tryParse(AppState.userId);
    if (userId == null || userId <= 0) return;

    if (options.method == 'GET' || options.method == 'HEAD') {
      options.queryParameters['usr_id'] = userId;
      return;
    }

    final body = options.data;
    if (body == null) {
      options.data = {'usr_id': userId};
    } else if (body is Map) {
      // Queued sales can belong to another user on a connected POS device.
      final ownerId = int.tryParse(body['usr_id']?.toString() ?? '');
      options.data = {
        ...body,
        'usr_id': ownerId != null && ownerId > 0 ? ownerId : userId,
      };
    }
  }

  Future<Response> get(
    String path, {
    Map<String, dynamic>? queryParameters,
  }) async {
    try {
      return await _dio.get(path, queryParameters: queryParameters);
    } catch (e) {
      rethrow;
    }
  }

  Future<Response> post(
    String path, {
    dynamic data,
    Options? options,
    CancelToken? cancelToken,
  }) {
    return _dio.post(path, data: data, options: options, cancelToken: cancelToken);
  }

  Future<Response> postForMasterSync(
    String path, {
    required Map<String, dynamic> data,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    final response = await post(
      path,
      data: data,
      options: options,
      cancelToken: cancelToken,
    );
    final body = response.data;
    final status = body is Map ? body['status'] : null;
    if (response.statusCode != 200 ||
        body is! Map ||
        body['success'] == false ||
        (status != null && status.toString() != '200') ||
        (status == null && !body.containsKey('data'))) {
      throw StateError(
        'Sync request failed: $path (${status ?? response.statusCode})',
      );
    }
    return response;
  }

  Future<Response> put(String path, {dynamic data}) async {
    try {
      return await _dio.put(path, data: data);
    } catch (e) {
      rethrow;
    }
  }

  Future<Response> delete(String path) async {
    try {
      return await _dio.delete(path);
    } catch (e) {
      rethrow;
    }
  }

  void _logError(DioException error) {
    String errorDescription = "";
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
        errorDescription = "Connection timeout";
        break;
      case DioExceptionType.sendTimeout:
        errorDescription = "Send timeout";
        break;
      case DioExceptionType.receiveTimeout:
        errorDescription = "Receive timeout";
        break;
      case DioExceptionType.badResponse:
        errorDescription = "Server Error: ${error.response?.statusCode}";
        break;
      case DioExceptionType.cancel:
        return;
      case DioExceptionType.connectionError:
        errorDescription = "No Internet Connection";
        break;
      default:
        errorDescription = "Network error occurred";
    }

    if (kDebugMode) {
      print(
        '❌ [API ERROR] ${error.requestOptions.method} ${error.requestOptions.path}',
      );
      print('❌ DESCRIPTION: $errorDescription');
      if (error.response != null) {
        print('❌ RESPONSE DATA: ${error.response?.data}');
      }
    }
  }
}
