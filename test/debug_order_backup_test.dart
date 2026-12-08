import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('debug backups become visible after each five-minute window', () async {
    final directory = await Directory.systemTemp.createTemp('pos_test_archives_');
    addTearDown(() => directory.delete(recursive: true));
    final key = List.filled(64, 'a').join();
    FlutterSecureStorage.setMockInitialValues({'pos_app_database_key_v1': key});
    sqfliteFfiInit();
    DatabaseHelper.configureDatabasesDirectory(directory.path);
    final storage = DatabaseHelper.instance;
    final db = await storage.database;
    addTearDown(db.close);

    await db.insert('orders', {
      'uuid': 'before-cutoff',
      'created_at': '2030-01-03T10:04:59Z',
    });
    await storage.archiveCompletedOrderDays(
      openingMinutes: 360,
      now: DateTime.utc(2030, 1, 3, 10, 4, 59),
      debugFiveMinuteWindows: true,
    );
    expect(await storage.inspectLatestOrderBackup(), isNull);

    await db.insert('orders', {
      'uuid': 'at-cutoff',
      'created_at': '2030-01-03T10:05:00Z',
    });
    await Future.wait([
      storage.archiveCompletedOrderDays(
        openingMinutes: 360,
        now: DateTime.utc(2030, 1, 3, 10, 5),
        debugFiveMinuteWindows: true,
      ),
      storage.backupLocalDatabase(force: true),
    ]);
    expect(await storage.findRecoverySnapshots(), hasLength(1));

    final testArchives = Directory(join(directory.path, 'test-order-backups'));
    expect(
      (await testArchives.list().toList()).map((file) => basename(file.path)),
      ['orders-2030-01-03T10-00-00Z.db'],
    );
    final report = await storage.inspectLatestOrderBackup();
    expect(report?.fileName, 'orders-2030-01-03T10-00-00Z.db');
    expect(report?.ordersToVerify, 1);
    expect(await storage.getDistinctUnsyncedCount(), 2);

    await storage.archiveCompletedOrderDays(
      openingMinutes: 360,
      now: DateTime.utc(2030, 1, 3, 10, 10),
      debugFiveMinuteWindows: true,
    );
    expect(
      (await testArchives.list().toList()).map((file) => basename(file.path)),
      unorderedEquals([
        'orders-2030-01-03T10-00-00Z.db',
        'orders-2030-01-03T10-05-00Z.db',
      ]),
    );

    await db.update('orders', {'is_synced': 1, 'server_id': '42'});
    await storage.clearAcknowledgedOrderBackups();
    expect(await storage.inspectLatestOrderBackup(), isNull);
  });
}
