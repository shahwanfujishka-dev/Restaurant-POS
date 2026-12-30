import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/app/data/services/api_debug_log.dart';
import 'package:restaurant_pos/app/data/services/api_endpoints.dart';

void main() {
  test('ordinary order lookups get traces without enabling other payloads', () async {
    final dio = Dio(BaseOptions(baseUrl: 'https://example.invalid/'));
    addTearDown(() => dio.close());
    ApiDebugLog.attachTo(dio);
    dio.interceptors.add(InterceptorsWrapper(onRequest: (request, handler) {
      handler.resolve(Response(requestOptions: request, statusCode: 200,
          data: {'data': {'preview': []}}), true);
    }));
    final key = ApiDebugLog.orderSyncExtras(ApiEndpoints.getOrderDetails)!.keys.single;
    final traces = <Object?>{};
    for (final path in [ApiEndpoints.getOrderDetails, ApiEndpoints.getSoldOrderDetails]) {
      final response = await dio.post(path, data: {'sales_odr_inv_no': 43});
      final trace = response.requestOptions.extra[key];
      expect(trace, isNotNull);
      traces.add(trace);
    }
    expect(traces, hasLength(2));
    expect((await dio.post(ApiEndpoints.login)).requestOptions.extra[key], isNull);
  });

  test('only sync order calls receive distinct trace IDs', () {
    expect(ApiDebugLog.orderSyncExtras(ApiEndpoints.login), isNull);
    expect(ApiDebugLog.orderSyncExtras(ApiEndpoints.getProductUnitsAndAddons), isNull);
    final first = ApiDebugLog.orderSyncExtras(ApiEndpoints.getOrderDetails);
    final second = ApiDebugLog.orderSyncExtras(ApiEndpoints.updateSalesOrder);
    expect(first, isNotNull);
    expect(second, isNotNull);
    expect(first, isNot(equals(second)));
  });

  test('order details distinguish empty sold lookups and rejected responses', () {
    String summary(Object body) =>
        ApiDebugLog.detailSummary({'sales_odr_inv_no': 43}, jsonEncode(body));
    expect(summary({'data': {'preview': []}}), contains('EMPTY_RESULT'));
    expect(summary({'status': 200, 'message': {'status': 0}}), contains('API_REJECTED'));
    expect(summary({'data': {'sales_odr_inv_no': 42, 'sales_order_sub': []}}),
        contains('INVOICE_MISMATCH EMPTY_ITEMS'));
    expect(summary({'data': {'preview': {'sq_inv_no': '43', 'sales_order_sub': [{}]}}}),
        contains('items=1 OK'));
    expect(summary({'data': null}), contains('INVALID_RESPONSE'));
    expect(ApiDebugLog.bodyChunks({'qr_link': 'private', 'branch_mob': 'private',
      'einv_branch_vat_no': 'private'}).join(), isNot(contains('private')));
  });

  test('prepared edits preserve local item IDs without exposing customer data', () {
    final payload = {
      'sq_inv_no': 1182,
      'sale_pay_type': 1,
      'sale_items': [
        {'sales_ord_sub_id': 42, 'qty': 2},
        {'sales_ord_sub_id': 0, 'qty': 1},
      ],
      'sales_odr_cust_ph': 'private',
      'sales_odr_dlvry_addrs': 'private',
      'sales_odr_notes': 'private',
    };
    final logged = ApiDebugLog.bodyChunks(payload).join();
    expect(logged, isNot(contains('private')));
    expect(jsonDecode(logged)['sale_items'], payload['sale_items']);
    expect(jsonDecode(logged)['sale_pay_type'], 1);
    expect(payload['sales_odr_cust_ph'], 'private');
  });

  test('long responses retain order fields and redact nested secrets', () {
    final body = {
      'data': {
        'sales_order_sub': [{'sales_ord_sub_id': 123}],
        'label': '🍔' * 900,
        'details': '{"card_no":"private","access_token":"private"}',
        'customer_phone': 'private',
      },
    };
    final chunks = ApiDebugLog.bodyChunks(jsonEncode(body));
    expect(chunks.length, greaterThan(1));
    expect(chunks.join(), isNot(contains('private')));
    final data = jsonDecode(chunks.join())['data'];
    expect(data['sales_order_sub'][0]['sales_ord_sub_id'], 123);
    expect(data['label'], '🍔' * 900);
    expect(ApiDebugLog.bodyChunks('private').join(), isNot(contains('private')));
  });
}
