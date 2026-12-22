import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('support files isolate pending sales and use an independent password', () async {
    sqfliteFfiInit();
    final root = await Directory.systemTemp.createTemp('support_test_');
    final key = List.filled(64, 'a').join();
    FlutterSecureStorage.setMockInitialValues({'pos_app_database_key_v1': key});
    DatabaseHelper.configureDatabasesDirectory(root.path);
    final helper = DatabaseHelper.instance;
    final live = await helper.database;
    addTearDown(() async {
      await live.close();
      await root.delete(recursive: true);
    });
    expect(await helper.listLocalBackups(), isEmpty);
    await helper.saveSetting('master_sync_user_id', '123');
    for (final uuid in ['paid', 'pending']) {
      await live.insert('orders', {
        'uuid': uuid, 'server_id': '42', 'is_synced': 1,
        'created_at': '2026-01-01T09:00:00', 'customer_phone': 'private',
        'payload': 'private',
      });
      await live.insert('order_items', {'order_uuid': uuid, 'notes': 'private'});
    }
    await live.insert('payments', {'order_uuid': 'pending', 'amount': 35.0,
      'transaction_id': 'private', 'is_synced': 0});
    await helper.backupLocalDatabase(force: true);
    await helper.archiveCompletedOrderDays(openingMinutes: 360, now: DateTime(2026, 1, 2, 6));
    final entries = await helper.listLocalBackups();
    expect(entries, hasLength(2));
    final passwords = <String>{};
    for (final entry in entries) {
      final bytes = await entry.file.readAsBytes();
      expect(await helper.verifyLocalBackup(entry), (orders: 2, payments: 1));
      await expectLater(helper.createSupportExport(entry, root, userId: '456'),
          throwsA(isA<BackupOwnerMismatch>()));
      final report = await helper.createSupportExport(entry, root, userId: '123');
      expect(report.orders, 1);
      expect(report.payments, 1);
      expect(passwords.add(report.password), isTrue);
      expect(report.password, isNot(key));
      expect(await entry.file.readAsBytes(), bytes);
      final db = await databaseFactoryFfi.openDatabase(report.file.path,
          options: OpenDatabaseOptions(singleInstance: false, readOnly: true));
      try {
        await expectLater(db.query('orders'), throwsA(isA<DatabaseException>()));
      } finally {
        await db.close();
      }
      final unlocked = await databaseFactoryFfi.openDatabase(report.file.path,
          options: OpenDatabaseOptions(singleInstance: false, readOnly: true,
            onConfigure: (db) => db.execute("PRAGMA key = '${report.password}'")));
      try {
        expect((await unlocked.query('orders')).single['uuid'], 'pending');
        for (final table in ['orders', 'order_items', 'payments']) {
          final row = (await unlocked.query(table)).single;
          expect(row.values, isNot(contains('private')));
        }
        expect((await unlocked.query('payments')).single['amount'], 35.0);
        await expectLater(unlocked.query('app_settings'), throwsA(isA<DatabaseException>()));
      } finally {
        await unlocked.close();
      }
      await entry.file.setLastModified(DateTime(2000));
      await expectLater(helper.createSupportExport(entry, root, userId: '123'), throwsStateError);
    }
    expect(await live.query('orders'), hasLength(2));
  });
}
