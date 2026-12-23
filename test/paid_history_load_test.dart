import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/services/api_services.dart';
import 'package:restaurant_pos/app/modules/home/controller/order_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('50k paid sales: paging, filtering, backup and concurrent checkout', () async {
    final directory = await Directory.systemTemp.createTemp('pos_paid_load_');
    addTearDown(() => directory.delete(recursive: true));
    FlutterSecureStorage.setMockInitialValues({
      'pos_app_database_key_v1': List.filled(64, 'c').join(),
    });
    sqfliteFfiInit();
    DatabaseHelper.configureDatabasesDirectory(directory.path);
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (_) async => directory.path);
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    await GetStorage.init();
    Get.put(ApiService());
    addTearDown(Get.reset);
    final storage = DatabaseHelper.instance;
    final db = await storage.database;
    addTearDown(db.close);
    final now = DateTime(2026, 12, 11, 14);
    final start = DatabaseHelper.paidHistoryStart(now, 600);
    final end = DateTime(2026, 12, 12);
    await db.transaction((txn) async {
      await txn.execute("""
        WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i < 50000)
        INSERT INTO orders(uuid,server_id,inv_no,branch_inv,status,is_synced,hub_synced,
                           created_at,total_amount,payload)
        SELECT 'ORD-'||i, i, i, 'POS-'||i, 'paid', i != 3001, 1,
          CASE WHEN i <= 3002 THEN '2026-12-01T08:00:00'
               ELSE strftime('%Y-%m-%dT%H:%M:%S','2026-12-02 10:00:00',
                 '+' || ((i % 4700) * 160) || ' seconds') END,
          25, '{"sales_odr_token_no":"' || i || '","sales_order_sub":[]}'
        FROM n
      """);
      await txn.execute("""
        INSERT INTO order_items(order_uuid,product_id,quantity,price)
        SELECT uuid, item, 1, 5 FROM orders CROSS JOIN
          (SELECT 1 item UNION ALL SELECT 2 UNION ALL SELECT 3 UNION ALL SELECT 4 UNION ALL SELECT 5)
      """);
      await txn.execute("""
        INSERT INTO payments(order_uuid,amount,method,is_synced,created_at)
        SELECT uuid,25,'cash',local_id != 3002,created_at FROM orders
      """);
    });

    Future<int> count(String table) async =>
        (await db.rawQuery('SELECT COUNT(*) AS n FROM $table')).single['n'] as int;
    expect(await count('orders'), 50000);
    expect(await count('order_items'), 250000);
    expect(await count('payments'), 50000);
    final clock = Stopwatch()..start();
    final first = await storage.paidPage(start: start, end: end);
    final firstMs = clock.elapsedMilliseconds;
    expect(first, hasLength(50));
    clock.reset();
    final second = await storage.paidPage(start: start, end: end,
        beforeTime: first.last['paid_time'] as String,
        beforeId: first.last['local_id'] as int);
    final secondMs = clock.elapsedMilliseconds;
    expect(second, hasLength(50));
    expect([...first, ...second].map((r) => r['uuid']).toSet(), hasLength(100));
    clock.reset();
    final matched = await storage.paidPage(start: start, end: end, search: 'pos-31001');
    final searchMs = clock.elapsedMilliseconds;
    expect(matched.single['uuid'], 'ORD-31001');
    final daily = await storage.paidPage(start: DateTime(2026, 12, 11), end: end);
    expect(daily, hasLength(50));
    expect(daily.every((r) => r['created_at'].toString().startsWith('2026-12-11')), isTrue);
    expect(await storage.paidPage(start: end, end: DateTime(2026, 12, 13)), isEmpty);
    clock.reset();
    final orders = OrdersController();
    orders.selectedSoldDate.value = DateTime(2026, 12, 8);
    await orders.filterPaid(history: false, query: '');
    expect(orders.paidOrders, hasLength(50));
    expect(orders.hasMorePaid.value, isTrue);
    await Future.wait([orders.loadMorePaid(), orders.loadMorePaid()]);
    expect(orders.paidOrders.map((o) => o.id).toSet(), hasLength(100));
    final target = orders.paidOrders.last;
    await orders.filterPaid(history: false, query: target.displayInvNo);
    expect(orders.paidOrders.map((o) => o.id), contains(target.id));
    await Future.wait([
      orders.filterPaid(history: false, query: ''),
      orders.filterPaid(history: false, query: 'never-matches'),
    ]);
    expect(orders.paidOrders, isEmpty);
    expect(orders.hasMorePaid.value, isFalse);

    clock.reset();
    final cleanup = storage.prunePaidHistory(now: now, openingMinutes: 600);
    // Observe an actual committed batch before starting the sale.
    while (await count('orders') == 50000) {
      if (clock.elapsed > const Duration(seconds: 20)) {
        fail('No cleanup batch committed within 20 seconds');
      }
      await Future<void>.delayed(const Duration(milliseconds: 3));
    }
    final checkoutClock = Stopwatch()..start();
    final sale = storage.createHostOrder({
      'uuid': 'live-checkout', 'status': 'pending', 'is_synced': 0,
      'created_at': now.toIso8601String(),
    }, [{'product_id': 'coffee', 'quantity': 1}]).whenComplete(checkoutClock.stop);
    expect(await cleanup, 3000);
    final cleanupMs = clock.elapsedMilliseconds;
    expect((await sale).created, isTrue);
    expect(await count('orders'), 47001);
    expect(await count('order_items'), 235001);
    expect(await count('payments'), 47000);
    expect(await db.query('orders', where: "is_synced = 0"), hasLength(2));
    expect((await db.query('payments', where: 'is_synced = 0')).single['order_uuid'], 'ORD-3002');
    clock.reset();
    await storage.backupLocalDatabase(force: true);
    final backupMs = clock.elapsedMilliseconds;
    final snapshots = await storage.findRecoverySnapshots();
    expect(snapshots, isNotEmpty);
    print('Paid load (ms): first=$firstMs next=$secondMs search=$searchMs '
        'cleanup=$cleanupMs checkoutWithBackup=${checkoutClock.elapsedMilliseconds} '
        'forcedBackup=$backupMs');
  }, timeout: const Timeout(Duration(minutes: 4)));
}
