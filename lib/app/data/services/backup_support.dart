part of 'database_helper.dart';

class BackupOwnerMismatch implements Exception {}

typedef BackupEntry = ({File file, DateTime modified, int bytes, bool daily});
typedef SupportExport = ({File file, String password, int orders, int payments});

extension BackupSupport on DatabaseHelper {
  Future<List<BackupEntry>> listLocalBackups() async {
    if (!DatabaseHelper.supportsRecovery || _isMasterStaging) return [];
    await DatabaseHelper._backupInProgress?.catchError((Object _) {});
    final root = dirname(await _recoveryLivePath());
    final entries = <BackupEntry>[];
    Future<void> add(File file, bool daily) async {
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return;
      }
      final stat = await file.stat();
      if (stat.type == FileSystemEntityType.file) {
        entries.add((file: file, modified: stat.modified, bytes: stat.size, daily: daily));
      }
    }

    for (final file in await _listRecoverySnapshots()) {
      await add(file, false);
    }
    for (final name in ['daily-order-backups', if (kDebugMode) 'test-order-backups']) {
      final folder = Directory(join(root, name));
      if (!await folder.exists()) continue;
      await for (final file in folder.list(followLinks: false)) {
        if (file is File && RegExp(r'^orders-\d{4}-\d{2}-\d{2}(_open-\d+|T\d{2}-\d{2}-00Z)\.db$')
            .hasMatch(basename(file.path))) {
          await add(file, true);
        }
      }
    }
    return entries..sort((a, b) => b.modified.compareTo(a.modified));
  }

  // Serialize inspection with rotation and cleanup. Reject a slot that changed
  // while the user was deciding which file to inspect.
  Future<T> _withBackup<T>(BackupEntry entry, Future<T> Function() read) async {
    late T result;
    await _runBackupOperation(() async {
      if (!DatabaseHelper.supportsRecovery || _isMasterStaging ||
          await FileSystemEntity.type(entry.file.path, followLinks: false) !=
              FileSystemEntityType.file) {
        throw StateError('Backup unavailable');
      }
      final stat = await entry.file.stat();
      if (stat.modified != entry.modified || stat.size != entry.bytes) {
        throw StateError('Backup changed');
      }
      result = await read();
    });
    return result;
  }

  Future<({int orders, int payments})> verifyLocalBackup(BackupEntry entry) =>
      _withBackup(entry, () async {
        if (!entry.daily) {
          final result = await verifyRecoverySnapshot(entry.file);
          return (orders: result.orders, payments: result.payments);
        }
        final db = await _openBackupConnection(entry.file.path,
            await _recoveryKey(), readOnly: true);
        try {
          await _verifySnapshotIntegrity(db);
          if ((await db.query('archive_metadata')).single['format_version'] != 1 ||
              (await db.rawQuery('PRAGMA foreign_key_check')).isNotEmpty) {
            throw StateError('Invalid archive');
          }
          await db.query('order_items', limit: 0);
          final row = (await db.rawQuery('SELECT (SELECT COUNT(*) FROM orders) AS n, '
              '(SELECT COUNT(*) FROM payments) AS p')).single;
          return (orders: row['n'] as int, payments: row['p'] as int);
        } finally {
          await db.close();
        }
      });

  // A fresh SQLCipher passphrase per report. Never export the installation key.
  Future<SupportExport> createSupportExport(BackupEntry entry, Directory cache, {required String userId}) =>
      _withBackup(entry, () async {
        final key = await _recoveryKey();
        final random = math.Random.secure();
        final password = base64Url.encode(List.generate(18, (_) => random.nextInt(256)));
        final folder = await cache.createTemp('pos-support-');
        final stamp = DateTime.now().toUtc().toIso8601String().replaceAll(':', '-');
        final file = File(join(folder.path, 'FujiDine-Sync-$stamp.db'));
        try {
          Future<Database> open(bool readOnly) => databaseFactoryFfi.openDatabase(
            file.path,
            options: OpenDatabaseOptions(
              singleInstance: false,
              readOnly: readOnly,
              onConfigure: (db) async {
                if (!await _hasCipherSupport(db)) throw StateError('SQLCipher required');
                await db.execute("PRAGMA key = '$password'");
              },
            ),
          );
          final db = await open(false);
          try {
            await db.execute('PRAGMA journal_mode = DELETE');
            await db.execute("ATTACH DATABASE ? AS src KEY \"x'$key'\"", [entry.file.path]);
            await db.transaction((txn) async {
              final table = entry.daily ? 'support_owner' : 'app_settings';
              final exists = await txn.rawQuery(
                "SELECT 1 FROM src.sqlite_master WHERE type = 'table' AND name = ?", [table],
              );
              if (userId.isEmpty || exists.isEmpty) throw BackupOwnerMismatch();
              final owner = await txn.rawQuery(entry.daily
                  ? 'SELECT value FROM src.support_owner'
                  : "SELECT value FROM src.app_settings WHERE key = 'master_sync_user_id'");
              if (owner.length != 1 || owner.single['value'] != userId) {
                throw BackupOwnerMismatch();
              }
              // Explicit allowlists exclude payloads, customer details, notes,
              // transaction references, ledger IDs, settings and credentials.
              await txn.execute('''
                CREATE TABLE orders AS
                SELECT uuid, server_id, created_at, updated_at, status, total_amount,
                       is_synced, hub_synced FROM src.orders o
                WHERE is_synced IS NOT 1 OR hub_synced IS NOT 1
                   OR COALESCE(CAST(server_id AS INTEGER), 0) <= 0
                   OR EXISTS (SELECT 1 FROM src.payments p
                              WHERE p.order_uuid = o.uuid AND p.is_synced IS NOT 1)
              ''');
              await txn.execute('CREATE INDEX support_uuid ON orders(uuid)');
              await txn.execute('''
                CREATE TABLE order_items AS SELECT order_uuid, product_id, quantity,
                  price, tax, subtotal FROM src.order_items
                WHERE order_uuid IN (SELECT uuid FROM main.orders)
              ''');
              await txn.execute('''
                CREATE TABLE payments AS SELECT order_uuid, amount, method,
                  discount_amount, created_at, is_synced FROM src.payments
                WHERE is_synced IS NOT 1 OR order_uuid IN (SELECT uuid FROM main.orders)
              ''');
              await txn.execute('CREATE TABLE report (version INTEGER, snapshot_utc TEXT)');
              await txn.insert('report', {'version': 1,
                'snapshot_utc': entry.modified.toUtc().toIso8601String()});
            });
          } finally {
            await db.close();
          }
          final check = await open(true);
          try {
            await _verifySnapshotIntegrity(check);
            final counts = (await check.rawQuery('SELECT (SELECT COUNT(*) FROM orders) AS n, '
                '(SELECT COUNT(*) FROM payments) AS p')).single;
            return (file: file, password: password,
                orders: counts['n'] as int, payments: counts['p'] as int);
          } finally {
            await check.close();
          }
        } catch (_) {
          await folder.delete(recursive: true);
          rethrow;
        }
      });
}
