import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:restaurant_pos/app/data/services/local_hub_order_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('existing and new payments appear on settlement day locally and on hub', () async {
    sqfliteFfiInit();
    final dir = await Directory.systemTemp.createTemp('paid_day_');
    addTearDown(() => dir.delete(recursive: true));
    final folder = await Directory(path.join(dir.path, 'debug')).create();
    final legacy = await databaseFactoryFfi.openDatabase(
      path.join(folder.path, 'pos_app.db'),
      options: OpenDatabaseOptions(version: 25, onCreate: (db, _) async {
        await db.execute("""CREATE TABLE orders(
          local_id INTEGER PRIMARY KEY, uuid TEXT UNIQUE, server_id TEXT,
          inv_no TEXT, status TEXT, created_at TEXT, updated_at TEXT,
          is_synced INTEGER, total_amount REAL, payload TEXT)""");
        await db.execute('CREATE TABLE order_items(order_uuid TEXT)');
        await db.execute("""CREATE TABLE payments(id INTEGER PRIMARY KEY,
          order_uuid TEXT, created_at TEXT, amount REAL, is_synced INTEGER)""");
      }),
    );
    const opened = '2026-12-15T16:15:59.000';
    const paid = '2026-12-23T18:44:58.005';
    for (final id in ['1058', '1059']) {
      await legacy.insert('orders', {
        'uuid': id, 'server_id': id, 'inv_no': id, 'created_at': opened,
        'is_synced': 0, 'status': id == '1058' ? 'paid' : 'billed',
      });
    }
    await legacy.insert('payments', {
      'order_uuid': '1058', 'created_at': paid, 'amount': 100, 'is_synced': 0,
    });
    await legacy.close();
    DatabaseHelper.configureDatabasesDirectory(dir.path, inspectPlaintextInDebug: true);
    final storage = DatabaseHelper.instance;
    final db = await storage.database;
    addTearDown(db.close);
    await storage.saveOfflinePayment({
      'order_uuid': '1059', 'created_at': paid, 'amount': 100, 'is_synced': 0,
    }, roundOff: 0, payType: 2);
    final rows = await storage.paidPage(
      start: DateTime(2026, 12, 23), end: DateTime(2026, 12, 24),
    );
    expect(rows.map((row) => row['uuid']).toSet(), {'1058', '1059'});
    expect(rows.every((row) => row['created_at'] == opened &&
        row['paid_at'] == paid && row['is_synced'] == 0), isTrue);
    expect(await storage.paidPage(
      start: DateTime(2026, 12, 15), end: DateTime(2026, 12, 16),
    ), isEmpty);
    final hub = await LocalHubOrderService.instance.fetchOrders(
      status: 'paid', date: '2026-12-23',
    );
    expect(hub['data'], hasLength(2));
    expect(await db.query('payments', where: 'is_synced = 0'), hasLength(2));
  });
}
