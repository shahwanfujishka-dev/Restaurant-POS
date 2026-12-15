import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:restaurant_pos/app/data/services/local_hub_order_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('hub cancellation removes a held order and rejects stale writes', () async {
    final directory = await Directory.systemTemp.createTemp('pos_cancel_');
    final key = List.filled(64, 'a').join();
    FlutterSecureStorage.setMockInitialValues({'pos_app_database_key_v1': key});
    sqfliteFfiInit();
    DatabaseHelper.configureDatabasesDirectory(directory.path);
    final storage = DatabaseHelper.instance;
    final db = await storage.database;
    addTearDown(() async {
      await db.close();
      await directory.delete(recursive: true);
    });

    final draft = {'uuid': 'ORD-held', 'server_id': '42', 'status': 'draft'};
    final items = [{'product_id': '7', 'quantity': 2}];
    await storage.createHostOrder(draft, items);
    await storage.createHostOrder({'uuid': 'ORD-paid', 'status': 'paid'}, items);

    await storage.insertAreas([
      {
        'ra_id': 1,
        'ra_name': 'Main floor',
        'pos_tables': [
          {
            'rt_id': 1,
            'rt_name': 'Table 1',
            'rt_seat_count': 2,
            'rt_avl_seat': 0,
            'processing_table': [
              {'sales_odr_id': 42, 'sales_odr_no_seats': 2},
            ],
          },
        ],
      },
    ]);

    await expectLater(storage.deleteHeldOrder('ORD-paid'), throwsStateError);
    expect(await storage.deleteHeldOrder('42'), 'ORD-held');
    expect(await storage.deleteHeldOrder('ORD-held'), isNull);
    await expectLater(storage.createHostOrder(draft, items), throwsStateError);
    await expectLater(
      storage.saveOrderOffline({...draft, 'status': 'pending'}, items),
      throwsStateError,
    );

    final hub = LocalHubOrderService.instance;
    const pending = {
      'uuid': 'ORD-placed',
      'created_at': '2026-12-15T11:13:54',
      'status': 'pending',
    };
    await storage.createHostOrder(pending, items);
    final beforeCancellation = hub.cancellationRevision;
    await expectLater(
      hub.cancelOrder('ORD-placed', expectedStatus: 'pending', expectedRevision: 'old'),
      throwsStateError,
    );
    await expectLater(
      hub.cancelOrder('ORD-paid', expectedStatus: 'pending'),
      throwsStateError,
    );
    expect(hub.cancellationRevision, beforeCancellation);
    await hub.cancelOrder('ORD-placed', expectedStatus: 'pending',
        expectedRevision: pending['created_at']);
    expect(hub.cancellationRevision, isNot(beforeCancellation));
    await hub.cancelOrder('ORD-placed', expectedStatus: 'pending');
    await expectLater(
      hub.updateOrder(payload: {'uuid': 'ORD-placed', 'res_status': 3}),
      throwsA(isA<HubOrderConflict>()),
    );
    await expectLater(storage.createHostOrder(pending, items), throwsStateError);
    await expectLater(
      hub.cancelOrder('unknown', expectedStatus: 'pending'),
      throwsStateError,
    );

    final table = (await storage.getTableLayout()).tables.single;
    expect(table['processing_table'], '[]');
    expect(table['available_seat_count'], 2);
    expect((await db.query('orders')).single['uuid'], 'ORD-paid');
    expect((await db.query('order_items')).single['order_uuid'], 'ORD-paid');
  });
}

