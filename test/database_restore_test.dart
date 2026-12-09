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
    final newSnapshot = (await helper.findRecoverySnapshots()).single;
    final snapshot = await newSnapshot.rename('${live.path}.backup-1');
    expect((await helper.findRecoverySnapshots()).single.path, snapshot.path);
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

    final restored = await helper.database;
    await restored.insert('orders', {
      'uuid': 'recovered-order',
      'server_id': '42',
      'is_synced': 1,
    });
    await restored.insert('orders', {'uuid': 'pending-order', 'is_synced': 0});
    await restored.insert('payments', {
      'order_uuid': 'recovered-order',
      'amount': 15,
      'is_synced': 0,
    });
    await helper.backupLocalDatabase(force: true);
    final pendingSnapshot = (await helper.findRecoverySnapshots())
        .singleWhere((file) => file.path != snapshot.path);
    await restored.close();
    await live.writeAsString('simulated corruption', flush: true);

    await expectLater(
      helper.restoreRecoverySnapshot(pendingSnapshot, allowUnverifiedCurrent: true),
      throwsStateError,
    );
    await helper.restoreRecoverySnapshot(
      pendingSnapshot,
      allowUnverifiedCurrent: true,
      holdPendingSalesForReview: true,
    );
    expect(await helper.isRecoveredOrderHeld('pending-order'), isTrue);
    expect(await helper.isRecoveredOrderHeld('recovered-order'), isTrue);
    expect(await helper.isRecoveredOrderHeld('42'), isTrue);
    expect(await helper.isRecoveredOrderHeld('unrelated-order'), isFalse);

    await (await helper.database).close();
    await helper.verifyStartupDatabase();
    final sales = await helper.getRecoveredOrdersForReview();
    expect(sales.map((sale) => sale['uuid']),
        unorderedEquals(['pending-order', 'recovered-order']));
    expect(sales.singleWhere((sale) => sale['uuid'] == 'recovered-order')
        ['pending_payments'], 1);
    await helper.releaseRecoveredOrderForSync('recovered-order');
    expect(await helper.isRecoveredOrderHeld('42'), isFalse);
    expect(await helper.isRecoveredOrderHeld('pending-order'), isTrue);
    expect(await helper.getUnsyncedPayments(), hasLength(1));
  });
}
