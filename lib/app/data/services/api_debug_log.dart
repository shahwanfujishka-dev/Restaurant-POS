import 'dart:convert';
import 'dart:developer' as developer;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'api_endpoints.dart';

abstract final class ApiDebugLog {
  static const masterSyncKey = 'posMasterSync';

  static void syncRetry(String path, int attempt, Duration delay) {
    if (!kDebugMode) return;
    developer.log('[MASTER SYNC] HTTP 429 $path retry $attempt/3 '
        'after ${delay.inMilliseconds}ms', name: 'API');
  }

  static const _traceKey = 'posOrderSyncTrace';
  static int _nextTrace = 0;

  static Map<String, dynamic>? orderSyncExtras(String path) {
    const paths = {
      ApiEndpoints.getOrderDetails,
      ApiEndpoints.getSoldOrderDetails,
      ApiEndpoints.createSalesOrder,
      ApiEndpoints.updateSalesOrder,
      ApiEndpoints.settleSalesOrder,
    };
    if (!kDebugMode || !paths.contains(path)) return null;
    return {_traceKey: ++_nextTrace};
  }

  static const _timerKey = 'posDetailTimer';

  static bool _isDetail(RequestOptions options) =>
      options.path == ApiEndpoints.getOrderDetails ||
      options.path == ApiEndpoints.getSoldOrderDetails;

  static bool _rejected(Object? body) {
    if (body is! Map) return false;
    final status = int.tryParse('${body['status']}');
    final message = body['message'];
    return body['success'] == false || status == 0 ||
        (status != null && status >= 400) ||
        (message is Map && message['status']?.toString() == '0');
  }

  @visibleForTesting
  static String detailSummary(Object? request, Object? response) {
    final input = _decode(request);
    final invoice = input is Map ? int.tryParse('${input['sales_odr_inv_no']}') : null;
    final body = _decode(response);
    final prefix = 'invoice=${invoice ?? "unknown"}';
    if (_rejected(body)) return '$prefix API_REJECTED';
    final data = body is Map ? body['data'] : null;
    final sale = data is Map && data.containsKey('preview') ? data['preview'] : data;
    if (sale is List && sale.isEmpty) return '$prefix EMPTY_RESULT';
    if (sale is! Map) return '$prefix INVALID_RESPONSE';
    final actual = int.tryParse('${sale['sales_odr_inv_no'] ?? sale['sq_inv_no']}');
    final items = sale['sales_order_sub'] ?? sale['sale_items'];
    final flags = [
      if (invoice == null || invoice <= 0) 'INVALID_REQUEST_INVOICE',
      if (actual == null) 'MISSING_INVOICE'
      else if (invoice != actual) 'INVOICE_MISMATCH',
      if (items is! List) 'INVALID_ITEMS'
      else if (items.isEmpty) 'EMPTY_ITEMS'
      else if (items.any((row) => row is! Map)) 'INVALID_ITEM_ROW',
    ];
    return '$prefix returned=$actual items=${items is List ? items.length : "?"} '
        '${flags.isEmpty ? "OK" : flags.join(" ")}';
  }

  static void _syncBody(RequestOptions options, String event, Object? body) {
    final trace = options.extra[_traceKey];
    if (trace == null || !kDebugMode) return;
    if (_isDetail(options) && event != 'REQUEST') {
      final timer = options.extra[_timerKey] as Stopwatch?;
      timer?.stop();
      try {
        final summary = detailSummary(options.data, body);
        developer.log('[ORDER DETAILS #$trace] $event ${options.path} '
            '${timer?.elapsedMilliseconds}ms $summary', name: 'API');
      } catch (_) {
        developer.log('[ORDER DETAILS #$trace] summary unavailable', name: 'API');
      }
    }
    _writeChunks('[SYNC BODY #$trace] $event ${options.path}', body);
  }

  static void preparedOrder(int invoice, Map<String, dynamic> payload) {
    if (!kDebugMode) return;
    _writeChunks('[SYNC PREPARED] invoice=$invoice before item lookup', payload);
  }

  static void _writeChunks(String label, Object? body) {
    try {
      final lines = bodyChunks(body);
      for (var i = 0; i < lines.length; i++) {
        developer.log('$label [${i + 1}/${lines.length}] ${lines[i]}', name: 'API');
      }
    } catch (_) {
      developer.log('$label [body unavailable]', name: 'API');
    }
  }

  @visibleForTesting
  static List<String> bodyChunks(Object? body) {
    final data = _decode(body);
    if (data is String) return ['[non-JSON body omitted]'];
    final json = jsonEncode(_redact(data));
    final chunks = <String>[];
    for (var start = 0; start < json.length;) {
      var end = (start + 750).clamp(0, json.length);
      if (end < json.length && (json.codeUnitAt(end - 1) & 0xfc00) == 0xd800) {
        end--;
      }
      chunks.add(json.substring(start, end));
      start = end;
    }
    return chunks;
  }

  static final _credentialKey = RegExp(
    r'password|passwd|passcode|token|authorization|cookie|secret|apikey|pin$|'
    r'qrlink|zatcaqr|vatno|branchtin|branchmob|usrnickname|custcode|'
    r'phone|mobile|email|address|customername|custname|usrname|username|'
    r'cardnumber|cardno|cardholder|cvv|cvc|^pan$|accountnumber|accountno|'
    r'upiid|upivpa|iban|trackdata|expiry|signature|qrdata|custph|custtin|'
    r'contctprsn|contactperson|addrs|notes|remarks|ledgername|cardref|upiref',
  );

  static void attachTo(Dio dio) {
    if (!kDebugMode) return;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (_isDetail(options)) {
            options.extra[_traceKey] ??= ++_nextTrace;
            options.extra[_timerKey] = Stopwatch()..start();
          }
          request(options.method, options.uri, options.data);
          if (options.extra[masterSyncKey] == true) {
            _writeChunks('[MASTER SYNC] ${options.method} ${options.path}', options.data);
          } else {
            _syncBody(options, 'REQUEST', options.data);
          }
          handler.next(options);
        },
        onResponse: (response, handler) {
          final options = response.requestOptions;
          ApiDebugLog.response(
            options.method,
            options.uri,
            response.statusCode,
            response.data,
          );
          _syncBody(options, 'RESPONSE [${response.statusCode}]', response.data);
          handler.next(response);
        },
        onError: (error, handler) {
          final options = error.requestOptions;
          final cause = error.error;
          final reason = error.type == DioExceptionType.unknown && cause != null
              ? '${error.type.name}: ${cause.runtimeType}'
              : error.type.name;
          failure(
            options.method,
            options.uri,
            reason,
            status: error.response?.statusCode,
            body: error.response?.data,
          );
          _syncBody(options, 'ERROR [${error.response?.statusCode ?? reason}]',
              error.response?.data);
          handler.next(error);
        },
      ),
    );
  }

  static void request(String method, Uri uri, Object? body) {
    if (!kDebugMode) return;
    _write('REQUEST', method, uri, body);
  }

  static void response(String method, Uri uri, int? status, Object? body) {
    if (!kDebugMode) return;
    final data = _decode(body);
    final failed = (status != null && status >= 400) || _rejected(data);
    _write('${failed ? 'ERROR' : 'RESPONSE'} [$status]', method, uri, data);
  }

  static void failure(
    String method,
    Uri uri,
    String reason, {
    int? status,
    Object? body,
  }) {
    if (!kDebugMode) return;
    final label = status == null ? reason : '$status, $reason';
    _write('ERROR [$label]', method, uri, body);
  }

  static void _write(String event, String method, Uri uri, Object? body) {
    final endpoint = uri.hasAuthority ? '${uri.host}${uri.path}' : uri.path;
    const includePayloads = bool.fromEnvironment('POS_LOG_API_PAYLOADS');
    final query = includePayloads && uri.hasQuery
        ? '\nQuery: ${jsonEncode(_redact(uri.queryParametersAll))}'
        : '';
    final payload = includePayloads
        ? '\nBody: ${jsonEncode(_redact(_decode(body)))}'
        : '';
    developer.log('[API] $event $method $endpoint$query$payload', name: 'API');
  }

  static Object? _decode(Object? body) {
    if (body is! String) return body;
    try {
      return jsonDecode(body);
    } on FormatException {
      return body;
    }
  }

  static Object? _redact(Object? value) {
    if (value is Map) {
      return {
        for (final entry in value.entries)
          '${entry.key}': _credentialKey.hasMatch(
            '${entry.key}'.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), ''),
          )
              ? '[redacted]'
              : _redact(entry.value),
      };
    }
    if (value is String && (value.trimLeft().startsWith('{') ||
        value.trimLeft().startsWith('['))) {
      final decoded = _decode(value);
      if (decoded is Map || decoded is List) return _redact(decoded);
    }
    if (value is FormData) {
      return {
        'fields': [
          for (final field in value.fields) _redact({field.key: field.value}),
        ],
        'files': [for (final file in value.files) file.key],
      };
    }
    if (value is Uint8List) return '[${value.length} bytes]';
    if (value is List) return value.map(_redact).toList();
    if (value is num && !value.isFinite) return value.toString();
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    return '[${value.runtimeType}]';
  }
}
