import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('unconfirmed receipt jobs survive reopening the database', () async {
    final directory = await Directory.systemTemp.createTemp('pos_receipts_');
    addTearDown(() => directory.delete(recursive: true));
    FlutterSecureStorage.setMockInitialValues({});
    sqfliteFfiInit();
    DatabaseHelper.configureDatabasesDirectory(directory.path);
    final storage = DatabaseHelper.instance;
    const job = '{"bytes":"G0A=","message":"Print status unknown"}';
    await storage.saveUnconfirmedReceiptJob('785', job);
    await storage.saveSetting('receipt_printer_address', 'printer');
    await (await storage.database).close();
    await storage.verifyStartupDatabase();
    addTearDown(() async => (await storage.database).close());

    expect(await storage.loadUnconfirmedReceiptJobs(), {'785': job});
    await storage.clearUnconfirmedReceiptJob('785');
    expect(await storage.loadUnconfirmedReceiptJobs(), isEmpty);
    expect(await storage.getSetting('receipt_printer_address'), 'printer');
  });
}
