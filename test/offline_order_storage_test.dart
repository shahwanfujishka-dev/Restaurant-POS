import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('concurrent creation, sync and backup preserve an offline sale', () async {
    final directory = await Directory.systemTemp.createTemp('pos_orders_');
    addTearDown(() => directory.delete(recursive: true));
    final key = List.filled(64, 'a').join();
    FlutterSecureStorage.setMockInitialValues({'pos_app_database_key_v1': key});
    sqfliteFfiInit();
    DatabaseHelper.configureDatabasesDirectory(directory.path);
    final storage = DatabaseHelper.instance;
    final db = await storage.database;

    final orderValues = {'uuid': 'ORD-local', 'server_id': '42'};
    final submissions = await Future.wait(
      List.generate(
        20,
        (_) => storage.createHostOrder(orderValues, [
          {'product_id': '7', 'quantity': 2},
        ]),
      ),
    );
    expect(submissions.where((result) => result.created), hasLength(1));
    // Inspect the filesystem directly. findRecoverySnapshots waits for queued
    // writes and would hide a premature return from createHostOrder.
    final recovery = Directory(await storage.recoveryBackupDirectoryPath());
    final initialSnapshot = File(join(recovery.path, 'pos_app.db.backup-1'));
    expect(await initialSnapshot.exists(), isTrue);
    expect((await storage.verifyRecoverySnapshot(initialSnapshot)).orders, 1);
    expect(
      submissions.map((result) => result.order['offline_seq']).toSet(),
      {1},
    );
    expect(await storage.assignOfflineSeqForOrder('42'), 1);
    expect(await db.query('order_items'), hasLength(1));

    await expectLater(
      storage.createHostOrder({'uuid': 'ORD-invalid'}, [
        {'product_id': '7'},
        {'invalid_column': 1},
      ]),
      throwsA(isA<DatabaseException>()),
    );
    expect(await db.query('orders'), hasLength(1));
    expect(await db.query('order_items'), hasLength(1));
    expect(
      (await db.query('app_settings', where: "key = 'offline_order_seq'"))
          .single['value'],
      '1',
    );

    // Simulate an unavailable backup directory without touching the live DB.
    final parked = await recovery.rename(join(directory.path, 'parked'));
    final blocker = await File(recovery.path).create();
    await storage.saveOrderOffline({
      'uuid': 'ORD-local',
      'server_id': '42',
      'status': 'pending',
      'payload': '{"sale_items":[{"salesub_qty":2}]}',
      'is_synced': 0,
    }, [
      {'product_id': '7', 'quantity': 2},
    ]);
    expect(await db.query('orders'), hasLength(1));
    expect((await db.query('orders')).single['status'], 'pending');
    await blocker.delete();
    await parked.rename(recovery.path);
    // A recent snapshot must not suppress the retry after a failed backup.
    final retrySnapshot = File(join(recovery.path, 'pos_app.db.backup-2'));
    expect(await retrySnapshot.exists(), isFalse);
    await storage.backupLocalDatabase();
    expect(await retrySnapshot.exists(), isTrue);
    expect((await storage.verifyRecoverySnapshot(retrySnapshot)).orders, 1);

    await storage.saveOrderOffline({
      'uuid': '42',
      'server_id': '42',
      'status': 'pending',
      'payload': '{"sale_items":[{"salesub_qty":3}]}',
      'is_synced': 0,
    }, [
      {'product_id': '7', 'quantity': 3},
    ]);
    expect(await recovery.list().length, 2);
    final uploading = (await storage.getUnsyncedOrders()).single;
    expect(uploading['uuid'], 'ORD-local');

    await storage.saveOfflinePayment({
      'order_uuid': '42',
      'amount': 35.0,
      'method': 'cash',
      'discount_amount': 0.0,
      'is_synced': 0,
    }, roundOff: 0, payType: 2);

    expect(
      await storage.acknowledgeOrderUpload(uploading, serverId: '42'),
      isFalse,
    );
    await storage.cacheSoldOrders([
      {'sales_odr_id': 42, 'sales_odr_total': 10.0},
    ]);
    await storage.pruneSyncedActiveOrders({});
    expect(
      await storage.updateOrderStatusByUuid(
        '42',
        'pending',
        isSynced: 1,
        refreshingCache: true,
      ),
      0,
    );
    expect((await storage.getUnsyncedOrders()).single['status'], 'paid');
    expect((await storage.getUnsyncedPayments()).single['order_uuid'], 'ORD-local');

    expect(
      await storage.runDatabaseRecoveryDrill(),
      (orders: 1, items: 1, payments: 1),
    );
    expect((await storage.getUnsyncedPayments()).single['amount'], 35.0);

    // Simulate a failed write after SQLite has applied part of the transaction.
    await expectLater(
      db.transaction((txn) async {
        await txn.delete('payments');
        await txn.update('orders', {'total_amount': 0});
        throw StateError('Simulated interruption before commit');
      }),
      throwsStateError,
    );
    expect((await db.query('orders')).single['total_amount'], 35.0);
    expect((await db.query('payments')).single['amount'], 35.0);

    final backupDirectory = join(directory.path, 'recovery-backups');
    expect(await storage.recoveryBackupDirectoryPath(), backupDirectory);
    final firstSnapshot = File(join(backupDirectory, 'pos_app.db.backup-1'));
    final secondSnapshot = File(join(backupDirectory, 'pos_app.db.backup-2'));
    final snapshots = await storage.findRecoverySnapshots();
    expect(snapshots, hasLength(2));
    final summaries = await Future.wait(snapshots.map(storage.verifyRecoverySnapshot));
    final paymentSnapshot = snapshots[summaries.indexWhere((summary) => summary.payments == 1)];
    final backup = await databaseFactoryFfi.openDatabase(
      paymentSnapshot.path,
      options: OpenDatabaseOptions(
        singleInstance: false,
        readOnly: true,
        onConfigure: (db) => db.execute("PRAGMA key = \"x'$key'\""),
      ),
    );
    try {
      expect(await backup.getVersion(), await db.getVersion());
      for (final table in ['orders', 'order_items', 'payments']) {
        expect(await backup.query(table), await db.query(table));
      }
    } finally {
      await backup.close();
    }

    final savedTimes = await Future.wait(snapshots.map((file) => file.lastModified()));
    await storage.backupLocalDatabase();
    expect(await Future.wait(snapshots.map((file) => file.lastModified())), savedTimes);
    await firstSnapshot.setLastModified(DateTime(2000));
    final firstModified = await firstSnapshot.lastModified();
    final secondModified = await secondSnapshot.lastModified();
    await storage.backupLocalDatabase(force: true);
    expect(await firstSnapshot.lastModified(), isNot(firstModified));
    expect(await secondSnapshot.lastModified(), secondModified);

    // At 06:00, the order from one second before opening belongs to the
    // completed business day, and an order at opening belongs to the new day.
    final opening = DateTime(2030, 1, 3, 6);
    final originalCreatedAt = (await db.query('orders')).single['created_at'];
    await db.update('orders', {
      'created_at': opening.subtract(const Duration(seconds: 1))
          .toUtc().toIso8601String(),
    });
    final boundaryOrder = await db.insert('orders', {
      'uuid': 'at-opening',
      'created_at': opening.toIso8601String(),
    });
    final olderOrder = await db.insert('orders', {
      'uuid': 'missed-day',
      'created_at': '2030-01-01 06:15:00',
    });
    final archives = Directory(join(directory.path, 'daily-order-backups'));
    await storage.archiveCompletedOrderDays(openingMinutes: 360, now: opening);

    final dailyFile = File(join(archives.path, 'orders-2030-01-02_open-360.db'));
    final daily = await databaseFactoryFfi.openDatabase(
      dailyFile.path,
      options: OpenDatabaseOptions(
        singleInstance: false,
        readOnly: true,
        onConfigure: (db) => db.execute("PRAGMA key = \"x'$key'\""),
      ),
    );
    try {
      for (final table in ['orders', 'order_items', 'payments']) {
        final rows = await daily.query(table);
        expect(rows, hasLength(1));
        expect(rows.single[table == 'orders' ? 'uuid' : 'order_uuid'], 'ORD-local');
      }
      expect((await daily.query('archive_metadata')).single['format_version'], 1);
    } finally {
      await daily.close();
    }
    final modified = await dailyFile.lastModified();
    await storage.archiveCompletedOrderDays(openingMinutes: 360, now: opening);
    expect(await dailyFile.lastModified(), modified);
    expect(await archives.list().length, 2);
    expect(await File(join(archives.path, 'orders-2030-01-01_open-360.db')).exists(),
        isTrue);
    await db.delete('orders', where: 'local_id IN (?, ?)', whereArgs: [
      boundaryOrder,
      olderOrder,
    ]);
    await dailyFile.setLastModified(DateTime.now().add(const Duration(minutes: 1)));

    await db.update('orders', {'created_at': originalCreatedAt});

    // Open the same encrypted file independently after closing the app's handle.
    await db.close();
    final report = await storage.inspectLatestOrderBackup();
    expect(report, (
      fileName: basename(dailyFile.path),
      acknowledgedOrders: 0,
      ordersToVerify: 1,
      acknowledgedPayments: 0,
      paymentsToVerify: 1,
      ordersPendingHub: 0,
    ));

    final reopened = await databaseFactoryFfi.openDatabase(
      join(directory.path, 'pos_app.db'),
      options: OpenDatabaseOptions(
        readOnly: true,
        onConfigure: (db) => db.execute("PRAGMA key = \"x'$key'\""),
      ),
    );
    try {
      final order = (await reopened.query('orders')).single;
      expect(order['uuid'], 'ORD-local');
      expect(order['is_synced'], 0);
      expect(order['total_amount'], 35.0);
      expect((await reopened.query('order_items')).single['quantity'], 3);
      expect((await reopened.query('payments')).single['is_synced'], 0);
    } finally {
      await reopened.close();
    }

    // Corrupt only the temporary test database after all live handles close.
    final livePath = join(directory.path, 'pos_app.db');
    await File(livePath).writeAsBytes(List<int>.filled(4096, 0xff), flush: true);
    Future<Database> openEncrypted(String path) =>
        databaseFactoryFfi.openDatabase(
          path,
          options: OpenDatabaseOptions(
            readOnly: true,
            singleInstance: false,
            onConfigure: (db) => db.execute("PRAGMA key = \"x'$key'\""),
          ),
        );

    await expectLater(() async {
      final damaged = await openEncrypted(livePath);
      try {
        await damaged.query('orders');
      } finally {
        await damaged.close();
      }
    }(), throwsA(isA<DatabaseException>()));

    // Rehearse restoring a snapshot to a separate file, preserving both inputs.
    final restoredPath = join(directory.path, 'restored.db');
    await firstSnapshot.copy(restoredPath);
    final restored = await openEncrypted(restoredPath);
    try {
      final integrity = await restored.rawQuery('PRAGMA integrity_check');
      expect(integrity.single.values.single, 'ok');
      final order = (await restored.query('orders')).single;
      expect(order['uuid'], 'ORD-local');
      expect(order['status'], 'paid');
      expect(order['is_synced'], 0);
      expect(order['total_amount'], 35.0);
      expect((await restored.query('order_items')).single['quantity'], 3);
      final payment = (await restored.query('payments')).single;
      expect(payment['order_uuid'], 'ORD-local');
      expect(payment['amount'], 35.0);
      expect(payment['is_synced'], 0);
    } finally {
      await restored.close();
    }

    await expectLater(storage.verifyStartupDatabase(), throwsStateError);
    expect(await storage.findRecoverySnapshots(), hasLength(2));
    expect((await storage.verifyRecoverySnapshot(firstSnapshot)).pending, 2);
    await expectLater(
      storage.restoreRecoverySnapshot(firstSnapshot),
      throwsStateError,
    );

    final acknowledged = await databaseFactoryFfi.openDatabase(
      firstSnapshot.path,
      options: OpenDatabaseOptions(
        singleInstance: false,
        onConfigure: (db) => db.execute("PRAGMA key = \"x'$key'\""),
      ),
    );
    try {
      await acknowledged.update('orders', {'is_synced': 1, 'hub_synced': 1});
      await acknowledged.update('payments', {'is_synced': 1});
    } finally {
      await acknowledged.close();
    }
    await storage.restoreRecoverySnapshot(
      firstSnapshot,
      allowUnverifiedCurrent: true,
    );
    await storage.verifyStartupDatabase();
    final recovered = await storage.database;
    expect((await recovered.query('orders')).single['uuid'], 'ORD-local');
    expect(await storage.getUnsyncedPayments(), isEmpty);
    final preserved = await directory.list().where(
      (entry) => basename(entry.path).startsWith('database-before-restore-'),
    ).single;
    final original = File(join(preserved.path, 'pos_app.db'));
    expect((await original.readAsBytes()).first, 0xff);

    final archivedTime = opening.subtract(const Duration(seconds: 1))
        .toUtc().toIso8601String();
    await recovered.update('orders', {'created_at': archivedTime});
    await recovered.update('payments', {'is_synced': 0});
    await storage.clearAcknowledgedOrderBackups();
    expect(await dailyFile.exists(), isTrue);
    expect(await firstSnapshot.exists(), isTrue);
    expect(await secondSnapshot.exists(), isTrue);

    await recovered.update('payments', {'is_synced': 1});
    await dailyFile.setLastModified(DateTime(2000));
    final debugFolder = await Directory(
      join(directory.path, 'test-order-backups'),
    ).create();
    final debugBackup = await dailyFile.copy(
      join(debugFolder.path, 'orders-2030-01-02T05-58-00Z.db'),
    );
    await storage.clearAcknowledgedOrderBackups();
    expect(await debugBackup.exists(), isFalse);
    await storage.clearAcknowledgedOrderBackups();
    expect(await dailyFile.exists(), isFalse);
    expect(await File(join(archives.path, 'orders-2030-01-01_open-360.db')).exists(),
        isTrue);
    expect(await firstSnapshot.exists(), isTrue);
    await storage.archiveCompletedOrderDays(openingMinutes: 360, now: opening);
    expect(await dailyFile.exists(), isFalse);

    await recovered.update('orders', {'created_at': originalCreatedAt});
    await storage.clearAcknowledgedOrderBackups();
    expect((await storage.verifyRecoverySnapshot(firstSnapshot)).orders, 1);
    expect((await storage.verifyRecoverySnapshot(secondSnapshot)).orders, 1);

    // A missing live database must trigger recovery while snapshots exist.
    await recovered.close();
    final liveFile = File(recovered.path);
    await liveFile.rename('${liveFile.path}.test-original');
    await expectLater(storage.verifyStartupDatabase(), throwsStateError);
    expect(await liveFile.exists(), isFalse);
    expect(await storage.findRecoverySnapshots(), hasLength(2));
  });

  test('debug inspection opens an isolated plaintext database', () async {
    final directory = await Directory.systemTemp.createTemp('pos_inspection_');
    addTearDown(() => directory.delete(recursive: true));
    final original = File(join(directory.path, 'pos_app.db'));
    await original.writeAsString('existing database');
    sqfliteFfiInit();
    DatabaseHelper.configureDatabasesDirectory(
      directory.path,
      inspectPlaintextInDebug: true,
    );
    final storage = DatabaseHelper.instance;
    await storage.verifyStartupDatabase();
    final db = await storage.database;
    addTearDown(db.close);

    expect(db.path, join(directory.path, 'debug', 'pos_app.db'));
    await db.insert('orders', {'uuid': 'ORD-debug'});
    final reader = await databaseFactoryFfi.openDatabase(
      db.path,
      options: OpenDatabaseOptions(readOnly: true, singleInstance: false),
    );
    try {
      expect((await reader.query('orders')).single['uuid'], 'ORD-debug');
    } finally {
      await reader.close();
    }
    await storage.backupLocalDatabase(force: true);
    expect(await storage.findRecoverySnapshots(), isEmpty);
    expect(await File('${db.path}.backup-1').exists(), isFalse);
    expect(await original.readAsString(), 'existing database');
  });
}