import 'dart:convert';
import 'dart:developer' as developer;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

abstract final class ApiDebugLog {
  static final _credentialKey = RegExp(
    r'password|passwd|passcode|token$|authorization|cookie|secret|apikey|^pin$',
  );

  static void attachTo(Dio dio) {
    if (!kDebugMode) return;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          request(options.method, options.uri, options.data);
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
    final appStatus = data is Map ? int.tryParse('${data['status']}') : null;
    final failed =
        (status != null && status >= 400) ||
        (appStatus != null && appStatus >= 400) ||
        (data is Map && data['success'] == false);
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
