import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_pos/app/data/services/database_helper.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('table layout keeps empty areas and orders tables within each area', () async {
    final directory = await Directory.systemTemp.createTemp('pos_table_layout_');
    addTearDown(() => directory.delete(recursive: true));
    FlutterSecureStorage.setMockInitialValues({
      'pos_app_database_key_v1': List.filled(64, 'a').join(),
    });
    sqfliteFfiInit();
    DatabaseHelper.configureDatabasesDirectory(directory.path);
    final storage = DatabaseHelper.instance;
    final db = await storage.database;
    addTearDown(db.close);

    await db.insert('areas', {'id': 10, 'sort_order': 2});
    await db.insert('areas', {'id': 20, 'sort_order': 1});
    await db.insert('pos_tables', {'id': 1, 'area_id': 10, 'sort_order': 2});
    await db.insert('pos_tables', {'id': 2, 'area_id': 10, 'sort_order': 1});

    final layout = await storage.getTableLayout();
    expect(layout.areas.map((area) => area['id']), [20, 10]);
    expect(layout.tables.map((table) => table['id']), [2, 1]);
    expect(layout.tables, await storage.getTablesForArea(10));
  });

}
