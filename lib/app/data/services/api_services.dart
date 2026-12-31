import 'dart:io' show HttpDate, HttpException;

import 'package:dio/dio.dart';
import 'package:get/get_state_manager/src/rx_flutter/rx_disposable.dart';
import 'package:get_storage/get_storage.dart';

import '../utils/AppState.dart';
import 'api_debug_log.dart';
import 'api_endpoints.dart';

/// Shared by concurrent master downloads. Only responses from the current
/// pacing interval count toward recovery after a rate limit.
class MasterSyncThrottle {
  static const _minimum = Duration(milliseconds: 75);
  static const _maximum = Duration(milliseconds: 600);
  Duration _spacing = _minimum;
  int _successes = 0;
  int _generation = 0;

  Duration get spacing => _spacing;
  int get generation => _generation;

  void rateLimited() {
    _generation++;
    _successes = 0;
    if (_spacing < _maximum) _spacing *= 2;
  }

  void succeeded(int requestGeneration) {
    if (requestGeneration != _generation || _spacing == _minimum) return;
    if (++_successes == 10) {
      _spacing ~/= 2;
      _successes = 0;
    }
  }
}

class ApiService extends GetxService {
  static const _sessionVersionKey = 'posSessionVersion';
  static const _branchVerificationUrlKey = 'branchVerificationUrl';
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
          final currentUrl = baseUrl;
          final verificationUrl =
              options.extra[_branchVerificationUrlKey] as String?;
          options.baseUrl = verificationUrl ?? currentUrl;
          options.headers['mobileapptoken'] =
              options.baseUrl == currentUrl ? AppState.token : '';
          if (AppState.isChangingUser) {
            return handler.reject(_sessionChanged(options));
          }
          if (AppState.isLoggedIn &&
              options.path != ApiEndpoints.login &&
              options.path != ApiEndpoints.branchToken) {
            options.extra[_sessionVersionKey] = AppState.sessionVersion;
            _addUserId(options);
          }

          return handler.next(options);
        },
        onResponse: (response, handler) {
          final options = response.requestOptions;
          final version = options.extra[_sessionVersionKey];
          if (version != null && version != AppState.sessionVersion) {
            return handler.reject(_sessionChanged(options));
          }
          return handler.next(response);
        },
      ),
    );
    ApiDebugLog.attachTo(_dio);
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

  Future<Response> verifyBranch(
    String serverUrl, {
    required Map<String, dynamic> data,
  }) {
    return post(
      ApiEndpoints.branchToken,
      data: data,
      options: Options(
        extra: {
          _branchVerificationUrlKey:
              serverUrl.endsWith('/') ? serverUrl : '$serverUrl/',
        },
      ),
    );
  }

  DateTime? _syncResumeAt;
  final _throttle = MasterSyncThrottle();
  DateTime? _lastSyncRequest;

  Future<void> _waitForSyncSlot(CancelToken? token) async {
    while (true) {
      if (token?.isCancelled == true) throw token!.cancelError!;
      final now = DateTime.now();
      final cooldown = _syncResumeAt;
      final next = _lastSyncRequest?.add(_throttle.spacing) ?? now;
      final start = cooldown != null && cooldown.isAfter(next) ? cooldown : next;
      if (!start.isAfter(now)) {
        _lastSyncRequest = now;
        return;
      }
      await Future.any<void>([
        Future<void>.delayed(start.difference(now)),
        if (token != null) token.whenCancel.then<void>((error) => throw error),
      ]);
    }
  }

  Duration _retryDelay(String? header, int attempt) {
    final seconds = int.tryParse(header ?? '');
    if (seconds != null && seconds >= 0) return Duration(seconds: seconds);
    if (header != null) {
      try {
        final delay = HttpDate.parse(header).difference(DateTime.now().toUtc());
        if (!delay.isNegative) return delay;
      } on FormatException {
        // Fall back to exponential delays for invalid Retry-After values.
      } on HttpException {
        // HttpDate also throws HttpException for malformed dates.
      }
    }
    return Duration(seconds: 2 << attempt);
  }

  Future<Response> postForMasterSync(
    String path, {
    required Map<String, dynamic> data,
    Options? options,
    CancelToken? cancelToken,
  }) async {
    final session = AppState.sessionVersion;
    final branch = AppState.branchScope;
    final token = AppState.token;
    final branchId = AppState.branchId;
    final payload = {...data, 'branch_id': ?branchId};
    late final Response response;
    late int requestGeneration;
    for (var attempt = 0; ; attempt++) {
      await _waitForSyncSlot(cancelToken);
      requestGeneration = _throttle.generation;
      if (session != AppState.sessionVersion || branch != AppState.branchScope ||
          token != AppState.token || AppState.isChangingUser) {
        throw _sessionChanged(RequestOptions(path: path));
      }
      try {
        response = await post(
          path,
          data: payload,
          options: (options ?? Options()).copyWith(
            receiveTimeout: options?.receiveTimeout ?? const Duration(seconds: 45),
            sendTimeout: options?.sendTimeout ?? const Duration(seconds: 45),
            extra: {...?options?.extra, ApiDebugLog.masterSyncKey: true},
          ),
          cancelToken: cancelToken,
        );
        break;
      } on DioException catch (error) {
        if (error.response?.statusCode != 429) rethrow;
        _throttle.rateLimited();
        final delay = _retryDelay(error.response?.headers.value('retry-after'), attempt);
        final resume = DateTime.now().add(delay);
        if (_syncResumeAt == null || resume.isAfter(_syncResumeAt!)) {
          _syncResumeAt = resume;
        }
        if (attempt >= 3) rethrow;
        ApiDebugLog.syncRetry(path, attempt + 1, delay);
      }
    }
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
    _throttle.succeeded(requestGeneration);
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
}
