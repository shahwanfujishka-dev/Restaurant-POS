import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final now = DateTime(2026, 12, 11, 10);
  final start = DateTime(2026, 12, 2, 10);
  final old = start.subtract(const Duration(seconds: 1)).toIso8601String();
  final storage = DatabaseHelper.instance;

  test('business day rolls at opening, including across year boundaries', () {
    expect(DatabaseHelper.paidHistoryStart(now, 600), start);
    expect(DatabaseHelper.paidHistoryStart(DateTime(2026, 12, 11, 9, 59), 600),
        DateTime(2026, 12, 1, 10));
    expect(DatabaseHelper.paidHistoryStart(DateTime(2027, 1, 1), 0),
        DateTime(2026, 12, 23));
  });

  test('only acknowledged paid sales expire, atomically and idempotently', () async {
    final dir = await Directory.systemTemp.createTemp('paid_retention_');
    addTearDown(() => dir.delete(recursive: true));
    FlutterSecureStorage.setMockInitialValues({
      'pos_app_database_key_v1': List.filled(64, 'b').join(),
    });
    sqfliteFfiInit();
    DatabaseHelper.configureDatabasesDirectory(dir.path);
    final db = await storage.database;
    Future<int> clean() => storage.prunePaidHistory(now: now, openingMinutes: 600);
    Future<Set<Object?>> ids() async =>
        (await db.query('orders')).map((row) => row['uuid']).toSet();

    final keep = <String>{};
    Future<void> sale(String uuid, int id, {
      String status = 'paid', int synced = 1, int hub = 1, String? date,
    }) async {
      keep.add(uuid);
      await db.insert('orders', {
        'uuid': uuid, 'server_id': '$id', 'status': status,
        'is_synced': synced, 'hub_synced': hub, 'created_at': date ?? old,
      });
      await db.insert('order_items', {'order_uuid': uuid, 'quantity': 1});
    }

    await sale('expired', 101);
    await sale('local', 102, synced: 0);
    await sale('hub', 103, hub: 0);
    await sale('missing', 0);
    await sale('review', 104);
    await sale('partial', 105);
    await sale('malformed', 106, date: '2025-02-31');
    await sale('pendingPayment', 107);
    await sale('aliasPayment', 108);
    await sale('active', 109, status: 'pending');
    await sale('cancelled', 110, status: 'cancelled');
    await sale('billed', 111, status: 'billed');
    await sale('draft', 112, status: 'draft');
    await sale('recentPayment', 113);
    for (var day = 2; day <= 11; day++) {
      await sale('day$day', 200 + day,
          date: DateTime(2026, 12, day, 10).toUtc().toIso8601String());
    }
    await storage.saveSetting('recovery_hold:review', '1');
    await storage.saveSetting('sync_step1_partial', 'pending');
    for (final key in ['expired', 'pendingPayment', '108', 'recentPayment']) {
      await db.insert('payments', {
        'order_uuid': key,
        'created_at': key == 'recentPayment' ? now.toIso8601String() : old,
        'is_synced': key == 'expired' || key == 'recentPayment' ? 1 : 0,
      });
    }
    await storage.cacheSoldOrders([
      {'sales_odr_id': 301, 'sales_odr_datetime': old},
      {'sales_odr_id': 302, 'sales_odr_datetime': start.toIso8601String()},
    ], historyStart: start);
    keep.add('302');
    expect(await ids(), keep);

    final page = await storage.paidPage(start: start, end: DateTime(2026, 12, 12));
    expect(page.map((r) => r['uuid']).toSet(), {
      '302', for (var day = 2; day <= 11; day++) 'day$day',
    });
    expect((await storage.paidIdentities(['102', 'review', 'not-found']))
        .map((r) => r['uuid']).toSet(), {'local', 'review'});

    await db.execute("""CREATE TRIGGER abort_cleanup BEFORE DELETE ON orders
      BEGIN SELECT RAISE(ABORT, 'simulated interruption'); END""");
    await expectLater(clean(), throwsA(isA<DatabaseException>()));
    expect(await ids(), keep);
    expect(await db.query('payments'), hasLength(4));
    expect(await storage.getOrderItemsByUuid('expired'), hasLength(1));
    await db.execute('DROP TRIGGER abort_cleanup');
    expect(await clean(), 1);
    keep.remove('expired');
    expect(await ids(), keep);
    expect(await db.query('payments'), hasLength(3));
    expect(await storage.getOrderItemsByUuid('expired'), isEmpty);
    expect(await clean(), 0);
    await db.update('payments', {'is_synced': 1}, where: "order_uuid = '108'");
    expect(await clean(), 1);
    keep.remove('aliasPayment');
    expect(await ids(), keep);
    expect(await storage.getOrderItemsByUuid('local'), hasLength(1));
    await db.close();
  });
}
