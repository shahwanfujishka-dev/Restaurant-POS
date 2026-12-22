import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:restaurant_pos/app/widgets/backup_health_view.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('low space, interrupted backups and a damaged newest slot preserve sales', () async {
    final root = await Directory.systemTemp.createTemp('pos_backup_health_');
    sqfliteFfiInit();
    FlutterSecureStorage.setMockInitialValues({});
    DatabaseHelper.configureDatabasesDirectory(root.path);
    final helper = DatabaseHelper.instance;
    final db = await helper.database;
    final health = helper.backupHealth;
    const channel = MethodChannel('restaurant_pos/storage');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    int? freeMiB = 1024;
    String? measuredPath;
    messenger.setMockMethodCallHandler(channel, (call) async {
      measuredPath = call.arguments as String;
      return freeMiB == null ? null : freeMiB * 1024 * 1024;
    });
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await db.close();
      await root.delete(recursive: true);
    });

    await helper.saveOrderOffline({'uuid': 'first', 'status': 'pending'}, []);
    final safe = (await helper.findRecoverySnapshots()).single;
    final original = await safe.readAsBytes();
    final timestamp = health.lastVerified;
    expect(measuredPath, root.path);
    expect(timestamp, isNotNull);
    expect(health.needsAttention, isFalse);

    freeMiB = 100;
    await helper.backupLocalDatabase();
    expect(health.lowSpace, isTrue);
    expect(health.failed, isFalse);
    freeMiB = 0;
    await helper.saveOrderOffline({'uuid': 'second', 'status': 'pending'}, []);
    expect(await db.query('orders'), hasLength(2));
    expect(health.failed, isTrue);
    expect(health.lastVerified, timestamp);
    expect(await safe.readAsBytes(), original);
    expect(await helper.findRecoverySnapshots(), hasLength(1));

    freeMiB = 1024;
    await helper.backupLocalDatabase();
    expect(health.needsAttention, isFalse);
    final other = (await helper.findRecoverySnapshots())
        .singleWhere((file) => file.path != safe.path);
    expect((await helper.verifyRecoverySnapshot(other)).orders, 2);

    // Simulate a cut during export. Never promote the half-written database.
    final orphan = await safe.parent.createTemp('.pos-backup-');
    await File(join(orphan.path, 'snapshot.db')).writeAsString('interrupted');
    final unrelated = await safe.parent.createTemp('user-data-');
    await helper.verifyStartupDatabase();
    await helper.backupLocalDatabase();
    expect(await orphan.exists(), isFalse);
    expect(await unrelated.exists(), isTrue);
    expect((await helper.verifyRecoverySnapshot(safe)).orders, 2);

    // Corrupt the newer slot. Preserve the older verified copy during repair.
    await safe.setLastModified(DateTime(2001));
    final preserved = await safe.readAsBytes();
    await other.writeAsString('corrupted');
    await helper.verifyStartupDatabase();
    await helper.backupLocalDatabase();
    expect(await safe.readAsBytes(), preserved);
    expect(await safe.lastModified(), DateTime(2001));
    expect((await helper.verifyRecoverySnapshot(other)).orders, 2);
    expect(health.needsAttention, isFalse);

    freeMiB = null;
    await helper.backupLocalDatabase(force: true);
    expect(health.availableBytes, isNull);
    expect(health.failed, isFalse);
    expect(await db.query('orders'), hasLength(2));
  });

  testWidgets('warning stays visible until retry and leaves billing accessible', (tester) async {
    final root = (await tester.runAsync(() => Directory.systemTemp.createTemp('health_ui_')))!;
    const channel = MethodChannel('restaurant_pos/storage');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    sqfliteFfiInit();
    var bytes = 0;
    messenger.setMockMethodCallHandler(channel, (_) async => bytes);
    DatabaseHelper.configureDatabasesDirectory(root.path);
    FlutterSecureStorage.setMockInitialValues({});
    final helper = DatabaseHelper.instance;
    await tester.runAsync(() => helper.verifyStartupDatabase());
    addTearDown(() async {
      messenger.setMockMethodCallHandler(channel, null);
      await (await helper.database).close();
      await root.delete(recursive: true);
    });
    var tapped = false;
    await tester.pumpWidget(MaterialApp(
      builder: (_, child) => BackupWarning(child: child!),
      home: Scaffold(body: ListView(children: [
        TextButton(onPressed: () => tapped = true, child: const Text('Billing')),
        const BackupHealthTile(),
      ])),
    ));
    await tester.runAsync(() async {
      await expectLater(helper.backupLocalDatabase(force: true),
          throwsA(isA<FileSystemException>()));
    });
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.warning_amber_rounded), findsNWidgets(2));
    await tester.tap(find.text('Billing'));
    expect(tapped, isTrue);
    bytes = 1024 * 1024 * 1024;
    await tester.runAsync(() async {
      final retry = tester.widget<TextButton>(find.descendant(
        of: find.byType(BackupHealthTile),
        matching: find.byWidgetPredicate((widget) => widget is TextButton),
      ));
      final complete = Completer<void>();
      void listener() {
        if (!helper.backupHealth.failed && !complete.isCompleted) complete.complete();
      }
      helper.backupHealth.addListener(listener);
      try {
        retry.onPressed!();
        await complete.future.timeout(const Duration(seconds: 5));
        await helper.findRecoverySnapshots();
      } finally {
        helper.backupHealth.removeListener(listener);
      }
    });
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
    expect(find.byIcon(Icons.backup_outlined), findsOneWidget);
    expect(find.text('backup_health_free'), findsNothing);
    messenger.setMockMethodCallHandler(channel, (_) async => null);
    await tester.runAsync(() => helper.backupLocalDatabase(force: true));
    await tester.pumpAndSettle();
    expect(helper.backupHealth.availableBytes, isNull);
    expect(find.text('backup_health_unknown'), findsNothing);
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
    expect(find.text('backup_health_now'), findsOneWidget);
  });
}
