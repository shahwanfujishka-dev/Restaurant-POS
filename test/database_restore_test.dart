import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('restore protects offline sales and rolls back an interrupted swap', () async {
    final directory = await Directory.systemTemp.createTemp('pos_restore_test_');
    final helper = DatabaseHelper.instance;
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    DatabaseHelper.configureDatabasesDirectory(directory.path);
    addTearDown(() async {
      final db = await helper.database;
      if (db.isOpen) await db.close();
      await directory.delete(recursive: true);
    });

    final db = await helper.database;
    final live = File(db.path);
    await helper.saveSetting('restore_test', 'snapshot');
    await helper.backupLocalDatabase(force: true);
    final snapshot = (await helper.findRecoverySnapshots()).single;
    await helper.saveSetting('restore_test', 'original');
    await db.insert('orders', {'uuid': 'offline-order', 'is_synced': 0});
    await db.close();

    expect(await helper.inspectCurrentRecoverySales(), 1);
    await expectLater(helper.restoreRecoverySnapshot(snapshot), throwsStateError);
    await helper.verifyStartupDatabase();
    expect(await helper.getSetting('restore_test'), 'original');
    final original = await helper.database;
    await original.update('orders', {'is_synced': 1});
    await original.close();

    // Simulate a process interruption after promotion, before commit.
    final preserved = await directory.createTemp('database-before-restore-');
    await live.copy(join(preserved.path, basename(live.path)));
    final marker = File('${live.path}.restore-rollback');
    await marker.writeAsString(basename(preserved.path));
    await snapshot.copy(live.path);
    await helper.verifyStartupDatabase();
    expect(await marker.exists(), isFalse);
    expect(await helper.getSetting('restore_test'), 'original');

    await (await helper.database).close();
    await helper.restoreRecoverySnapshot(snapshot);
    expect(await helper.getSetting('restore_test'), 'snapshot');
    expect(await marker.exists(), isFalse);
  });
}
