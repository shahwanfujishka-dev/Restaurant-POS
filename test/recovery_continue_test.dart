import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:get_storage/get_storage.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:restaurant_pos/app/widgets/database_recovery_app.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  const channel = MethodChannel('plugins.flutter.io/path_provider');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final helper = DatabaseHelper.instance;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('pos_continue_');
    messenger.setMockMethodCallHandler(channel, (_) async => root.path);
    await GetStorage.init();
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    DatabaseHelper.configureDatabasesDirectory(root.path);
    final db = await helper.database;
    await db.insert('orders', {'uuid': 'pending-sale', 'is_synced': 0});
  });

  tearDownAll(() async {
    Get.reset();
    await (await helper.database).close();
    messenger.setMockMethodCallHandler(channel, null);
    await root.delete(recursive: true);
  });

  testWidgets('Continue opens the POS route without replacing pending orders', (tester) async {
    var openings = 0;
    late final Completer<void> started;
    final opened = ValueNotifier(false);
    addTearDown(opened.dispose);
    await tester.pumpWidget(ValueListenableBuilder<bool>(
      valueListenable: opened,
      builder: (_, ready, __) => ready
          ? GetMaterialApp(
              initialRoute: '/pos',
              getPages: [
                GetPage(name: '/pos', page: () => const Scaffold(body: Text('POS ready'))),
              ],
            )
          : DatabaseRecoveryApp(
              allowContinue: true,
              onRestored: () async {
                openings++;
                opened.value = true;
                started.complete();
              },
            ),
    ));
    await tester.pump();
    await tester.runAsync(() async {
      started = Completer<void>();
      await tester.tap(find.text('Continue without restoring'));
      await started.future.timeout(const Duration(seconds: 5));
    });
    await tester.pumpAndSettle(const Duration(milliseconds: 100),
        EnginePhase.sendSemanticsUpdate, const Duration(seconds: 3));
    expect(openings, 1);
    expect(find.text('Opening POS…'), findsNothing);
    expect(find.text('POS ready'), findsOneWidget);
    expect(Get.currentRoute, '/pos');
    expect(await tester.runAsync(helper.getUnsyncedOrdersCount), 1);
  });
}
