import 'dart:convert';
import 'dart:developer';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/cupertino.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:get_storage/get_storage.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart' as mobile_sqflite;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

part 'backup_support.dart';
part 'backup_health.dart';

class DatabaseHelper {
  static final DatabaseHelper instance = DatabaseHelper._init();
  static Database? _database;
  static Future<Database>? _databaseFuture;
  static String? _databasesDirectory;
  static bool _inspectPlaintextDatabase = false;
  static Future<void>? _backupInProgress;
  static const _backupInterval = Duration(minutes: 5);
  static const String _databaseKeyName = 'pos_app_database_key_v1';
  static final FlutterSecureStorage _secureStorage = Platform.isMacOS
      ? const FlutterSecureStorage(
          mOptions: MacOsOptions(usesDataProtectionKeychain: false),
        )
      : const FlutterSecureStorage();

  static const _lastTouched = '''
  MAX(
    COALESCE(o.updated_at, o.created_at, ''),
    COALESCE((SELECT MAX(p.created_at) FROM payments p WHERE p.order_uuid = o.uuid), '')
  )
''';

  DatabaseHelper._init() : _isMasterStaging = false;

  DatabaseHelper._masterStaging() : _isMasterStaging = true;

  final bool _isMasterStaging;
  Future<Database>? _stagingDatabase;

  static const productSyncCheckpointPrefix = 'master_product_sync_time:';

  static const branchCatalogKey = 'branch_catalog_v2';
  static const branchWorkspaceKey = 'branch_workspace_v1';
  static const _branchTables = {
    'categories', 'products', 'favorite_products', 'bulk_product_units', 'units',
    'stock_unit_rates', 'customers',
  };
  static const _userTables = [
    'areas', 'pos_tables', 'favorites', 'ledgers', 'captains',
  ];

  static const _catalogTables = [
    'categories',
    'products',
    'areas',
    'pos_tables',
    'favorites',
    'favorite_products',
    'bulk_product_units',
    'units',
    'stock_unit_rates',
    'ledgers',
    'captains',
  ];

  /// Downloads into a private database, then publishes a complete catalog in
  /// one transaction. The active database stays available during downloads.
  Future<void> replaceMasterCatalog(
    Future<void> Function(DatabaseHelper staging) download, {
    required bool fullRefresh,
    bool userOnly = false,
    required void Function() checkSession,
  }) async {
    final staging = DatabaseHelper._masterStaging();
    try {
      await download(staging);
      checkSession();
      final snapshot = await staging.database;
      final live = await database;
      final replacementTables = userOnly ? _userTables : [
        ..._catalogTables,
        if (fullRefresh) ...['product_units', 'common_addons', 'customers'],
      ];
      await live.transaction((txn) async {
        for (final table in replacementTables) {
          await txn.delete(table);
          await _copyMasterRows(snapshot, txn, table);
        }
        if (!userOnly) {
          await txn.delete('app_settings', where: 'key IN (?, ?)',
              whereArgs: [branchCatalogKey, branchWorkspaceKey]);
        }
        if (!fullRefresh && !userOnly) {
          // Manual sync adds basic fallback units alongside detailed units.
          await _copyMasterRows(
            snapshot,
            txn,
            'product_units',
            insertMissing: true,
          );
        }
        if (!fullRefresh && !userOnly) {
          await _copyMasterRows(snapshot, txn, 'customers');
        }
        if (!userOnly) {
          // A price group, category or favorite can disappear from the catalog.
          // Its next request must start fresh if it becomes available again.
          await txn.delete(
            'app_settings',
            where: 'key GLOB ?',
            whereArgs: ['$productSyncCheckpointPrefix*'],
          );
        }
        await _copyMasterRows(snapshot, txn, 'app_settings');
        await txn.insert('app_settings', {
          'key': 'catalog_revision',
          'value': DateTime.now().microsecondsSinceEpoch.toString(),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        checkSession();
      });
    } finally {
      final pending = staging._stagingDatabase;
      if (pending != null) {
        // The download already propagates any error opening the database.
        final opened = await pending.then<Database?>(
          (db) => db,
          onError: (Object _) => null,
        );
        await opened?.close();
      }
    }
  }

  Future<void> seedMasterTable(
    String table, {
    String? where,
    List<Object?>? whereArgs,
  }) async {
    final live = await instance.database;
    final staging = await database;
    await staging.transaction(
      (txn) => _copyMasterRows(
        live,
        txn,
        table,
        where: where,
        whereArgs: whereArgs,
      ),
    );
  }

  Future<void> _copyMasterRows(
    Database source,
    Transaction target,
    String table, {
    bool insertMissing = false,
    String? where,
    List<Object?>? whereArgs,
  }) async {
    const pageSize = 500;
    for (int offset = 0; ; offset += pageSize) {
      final rows = await source.query(
        table,
        where: where,
        whereArgs: whereArgs,
        orderBy: 'rowid',
        limit: pageSize,
        offset: offset,
      );
      final batch = target.batch();
      for (final row in rows) {
        if (insertMissing) {
          final values = Map<String, Object?>.of(row)..remove('id');
          batch.insert(
            table,
            values,
            conflictAlgorithm: ConflictAlgorithm.ignore,
          );
        } else {
          batch.insert(table, row, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
      await batch.commit(noResult: true);
      if (rows.length < pageSize) return;
    }
  }

  static void configureDatabasesDirectory(
    String path, {
    bool inspectPlaintextInDebug = false,
  }) {
    _inspectPlaintextDatabase = kDebugMode && inspectPlaintextInDebug;
    _databasesDirectory = _inspectPlaintextDatabase ? join(path, 'debug') : path;
  }

  static bool get supportsRecovery => !_inspectPlaintextDatabase;

  Future<Database> get database async {
    if (_isMasterStaging) {
      return _stagingDatabase ??= databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: _createDB,
          singleInstance: false,
        ),
      );
    }
    if (_database != null) return _database!;
    final pending = _databaseFuture ??= _initDB('pos_app.db');
    try {
      _database = await pending;
      return _database!;
    } catch (_) {
      if (identical(_databaseFuture, pending)) _databaseFuture = null;
      rethrow;
    }
  }

  Future<Database> _initDB(String filePath) async {
    final dbPath =
        _databasesDirectory ?? await databaseFactoryFfi.getDatabasesPath();
    final path = join(dbPath, filePath);
    await Directory(dirname(path)).create(recursive: true);

    if (_inspectPlaintextDatabase) {
      return databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 25,
          onConfigure: (db) async {
            await db.execute('PRAGMA synchronous = EXTRA');
            await db.execute('PRAGMA busy_timeout = 5000');
          },
          onCreate: _createDB,
          onUpgrade: _onUpgrade,
          onOpen: _ensureOrderColumns,
        ),
      );
    }

    await _recoverInterruptedEncryption(path);
    if (!await File(path).exists() &&
        (await _listRecoverySnapshots()).isNotEmpty) {
      throw StateError(
        'The local database is missing. Encrypted backups are available for recovery.',
      );
    }
    final key = await _loadOrCreateEncryptionKey(path);
    await _encryptExistingDatabase(path, key);

    final database = await _openAppDatabase(path, key);
    if (!await _hasCipherSupport(database)) {
      await database.close();
      throw StateError('SQLCipher support is unavailable in this build.');
    }
    return database;
  }

  Future<Database> _openAppDatabase(String path, String key) =>
      databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 25,
          onConfigure: (db) => _configureEncryptedDatabase(db, key),
          onCreate: _createDB,
          onUpgrade: _onUpgrade,
          onOpen: _ensureOrderColumns,
        ),
      );

  Future<void> _configureEncryptedDatabase(Database db, String key) async {
    await db.execute("PRAGMA key = \"x'$key'\"");
    await db.execute('PRAGMA cipher_memory_security = ON');
    await db.execute('PRAGMA synchronous = EXTRA');
    await db.execute('PRAGMA busy_timeout = 5000');
  }

  /// Publishes a verified, independent SQLCipher snapshot in one of two slots.
  Future<void> backupLocalDatabase({bool force = false}) async {
    if (_isMasterStaging || _inspectPlaintextDatabase) return;
    if (force) {
      await _runBackupOperation(() => _backupLocalDatabase(force: true));
      return;
    }
    // A scheduled check can share an existing check. Never coalesce forced
    // snapshots or change the after-sale backup queue.
    await (_scheduledBackup ??= _runBackupOperation(
      () => _backupLocalDatabase(force: false),
    ).whenComplete(() => _scheduledBackup = null));
  }

  Future<void>? _scheduledBackup;
  Future<void>? _pendingSaleBackup;
  bool _saleBackupNeedsRetry = false;
  final backupHealth = BackupHealth();
  bool _slotsChecked = false;
  String? _repairSlot;
  final _interruptedBackups = <Directory>[];

  Future<void> _backupCommittedSale() {
    if (_isMasterStaging || _inspectPlaintextDatabase) return Future.value();
    return _pendingSaleBackup ??= _queueSaleBackup();
  }

  Future<void> _queueSaleBackup() async {
    try {
      var started = false;
      await _runBackupOperation(() async {
        // A retry must leave any newer queued backup in place.
        if (!started) {
          started = true;
          await Future<void>.value();
          _pendingSaleBackup = null;
        }
        await _backupLocalDatabase(force: true);
      });
    } catch (error, stackTrace) {
      // The sale has already committed. A backup failure must not trigger a retry
      // of the sale itself.
      _saleBackupNeedsRetry = true;
      log('Backup after saving a local sale failed', error: error, stackTrace: stackTrace);
    }
  }

  Future<void> _runBackupOperation(Future<void> Function() operation) async {
    final previous = _backupInProgress;
    final pending = () async {
      if (previous != null) {
        // The previous caller reports its own failure.
        await previous.catchError((Object _) {});
      }
      const delays = [Duration(milliseconds: 250), Duration(seconds: 1)];
      for (var attempt = 0; ; attempt++) {
        try {
          await operation();
          return;
        } on DatabaseException catch (error) {
          final code = error.getResultCode();
          final primaryCode = code == null ? null : code & 0xff;
          // SQLITE_BUSY (5) and SQLITE_LOCKED (6) can be transient.
          if ((primaryCode != 5 && primaryCode != 6) ||
              attempt == delays.length) {
            rethrow;
          }
          await Future<void>.delayed(delays[attempt]);
        }
      }
    }();
    _backupInProgress = pending;
    try {
      await pending;
    } finally {
      if (identical(_backupInProgress, pending)) _backupInProgress = null;
    }
  }

  Future<void> _backupLocalDatabase({required bool force}) async {
    try {
      await _publishRecoveryBackup(force: force);
    } catch (error) {
      _saleBackupNeedsRetry = true;
      backupHealth._failure(error);
      rethrow;
    }
  }

  Future<void> _publishRecoveryBackup({required bool force}) async {
    final source = await database;
    final path = source.path;
    final directory = Directory(_recoveryBackupDirectory(path));
    final first = File(join(directory.path, '${basename(path)}.backup-1'));
    final second = File(join(directory.path, '${basename(path)}.backup-2'));
    await backupHealth._measure(path);
    if (!_slotsChecked) {
      await _inspectBackupSlots(directory, [first, second]);
      // A crash can occur after commit but before a temp directory is made.
      final last = backupHealth.lastVerified;
      if (last != null) {
        for (final file in [File(path), File('$path-wal')]) {
          final stat = await file.stat();
          if (stat.type == FileSystemEntityType.file && stat.modified.isAfter(last)) {
            _saleBackupNeedsRetry = true;
          }
        }
      }
    }
    final firstStat = await first.stat();
    final secondStat = await second.stat();
    final firstIsOlder = firstStat.type == FileSystemEntityType.notFound ||
        (secondStat.type != FileSystemEntityType.notFound &&
            firstStat.modified.isBefore(secondStat.modified));
    final destination = _repairSlot == null
        ? (firstIsOlder ? first : second)
        : File(_repairSlot!);
    final newest = firstIsOlder ? secondStat : firstStat;
    if (!force &&
        !_saleBackupNeedsRetry &&
        newest.type == FileSystemEntityType.file &&
        DateTime.now().difference(newest.modified) < _backupInterval) {
      return;
    }

    backupHealth._checkReserve(estimatedBytes: await File(path).length());
    final key = await _loadOrCreateEncryptionKey(path);
    await directory.create(recursive: true);
    final temporaryDirectory = await directory.createTemp('.pos-backup-');
    try {
      final snapshot = join(temporaryDirectory.path, 'snapshot.db');
      await _exportVerifiedSnapshot(path, key, snapshot, liveDatabase: source);
      final saved = await File(snapshot).rename(destination.path);
      _repairSlot = null;
      _saleBackupNeedsRetry = false;
      backupHealth._verified(await saved.lastModified());
      await _discardInterruptedBackups();
    } finally {
      await temporaryDirectory.delete(recursive: true);
    }
  }

  static const _needsLiveAcknowledgement = '''
    o.is_synced IS NOT 1 OR COALESCE(CAST(o.server_id AS INTEGER), 0) <= 0
    OR EXISTS (
      SELECT 1 FROM payments p
      WHERE p.order_uuid = o.uuid AND p.is_synced IS NOT 1
    )
  ''';

  /// Archives all orders for completed business days with unresolved sales.
  /// Fully acknowledged days do not need a new offline archive.
  Future<void> archiveCompletedOrderDays({
    required int openingMinutes,
    required DateTime now,
    bool debugFiveMinuteWindows = false,
  }) async {
    if (_isMasterStaging || _inspectPlaintextDatabase) return;
    if (openingMinutes < 0 || openingMinutes >= 24 * 60) {
      throw ArgumentError.value(openingMinutes, 'openingMinutes');
    }
    try {
      await _runBackupOperation(
        () => _archiveCompletedOrderDays(
          openingMinutes: openingMinutes,
          now: now,
          useTestWindows: kDebugMode && debugFiveMinuteWindows,
        ),
      );
      backupHealth._archiveComplete();
    } catch (error) {
      backupHealth._failure(error, archive: true);
      rethrow;
    }
  }

  Future<void> _archiveCompletedOrderDays({
    required int openingMinutes,
    required DateTime now,
    required bool useTestWindows,
  }) async {
    final path = (await database).path;
    final key = await _loadOrCreateEncryptionKey(path);
    final directory = Directory(
      join(dirname(path), useTestWindows ? 'test-order-backups' : 'daily-order-backups'),
    );
    // SQLite treats unzoned timestamps as written. Convert explicitly zoned
    // timestamps to local wall time before applying the opening-time offset.
    const timestamp = 'COALESCE(NULLIF(o.created_at, \'\'), o.updated_at)';
    const hasZone = '''
      upper(substr($timestamp, -1)) = 'Z'
      OR instr(substr($timestamp, 11), '+') > 0
      OR instr(substr($timestamp, 11), '-') > 0
    ''';
    const businessDay = '''
      date(CASE WHEN $hasZone
        THEN datetime($timestamp, 'localtime')
        ELSE $timestamp
      END, ?)
    ''';
    const utcSeconds = '''
      CAST(CASE WHEN $hasZone
        THEN strftime('%s', $timestamp)
        ELSE strftime('%s', $timestamp, 'utc')
      END AS INTEGER)
    ''';
    const windowSeconds = 5 * 60;
    final period = useTestWindows
        ? "strftime('%Y-%m-%dT%H-%M-00Z', "
            "$utcSeconds - (($utcSeconds % $windowSeconds + $windowSeconds) "
            "% $windowSeconds), 'unixepoch')"
        : businessDay;
    final periodArgs = useTestWindows ? <String>[] : ['-$openingMinutes minutes'];
    final localNow = now.toLocal();
    final opening = DateTime(
      localNow.year,
      localNow.month,
      localNow.day,
      openingMinutes ~/ 60,
      openingMinutes % 60,
    );
    final currentDay = localNow.isBefore(opening)
        ? DateTime(opening.year, opening.month, opening.day - 1)
        : opening;
    final currentWindow = now.toUtc();
    final currentPeriod = useTestWindows
        ? DateTime.utc(
            currentWindow.year,
            currentWindow.month,
            currentWindow.day,
            currentWindow.hour,
            currentWindow.minute ~/ 5 * 5,
          ).toIso8601String().substring(0, 19).replaceAll(':', '-') + 'Z'
        : currentDay.toIso8601String().substring(0, 10);
    final source = await _openBackupConnection(path, key);
    try {
      final days = await source.rawQuery('''
        SELECT DISTINCT $period AS archive_period
        FROM orders o
        WHERE archive_period < ? AND ($_needsLiveAcknowledgement)
        ORDER BY archive_period
      ''', [...periodArgs, currentPeriod]);
      if (days.isEmpty) return;

      await directory.create(recursive: true);
      for (final row in days) {
        final archivedPeriod = row['archive_period'] as String;
        final fileName = useTestWindows
            ? 'orders-$archivedPeriod.db'
            : 'orders-${archivedPeriod}_open-$openingMinutes.db';
        final destination = File(join(directory.path, fileName));
        if (await destination.exists()) continue;
        await backupHealth._measure(path);
        backupHealth._checkReserve();
        final temporary = await directory.createTemp('.pending-');
        try {
          final snapshot = join(temporary.path, 'orders.db');
          await source.execute(
            "ATTACH DATABASE ? AS daily_archive KEY \"x'$key'\"",
            [snapshot],
          );
          try {
            await source.execute('PRAGMA daily_archive.synchronous = EXTRA');
            await source.transaction((txn) async {
              const tables = ['orders', 'order_items', 'payments'];
              final definitions = await txn.rawQuery(
                "SELECT name, sql FROM main.sqlite_master WHERE type = 'table' "
                'AND name IN (?, ?, ?)',
                tables,
              );
              final schema = {
                for (final definition in definitions)
                  definition['name']: definition['sql'] as String,
              };
              for (final table in tables) {
                await txn.execute(
                  schema[table]!.replaceFirst(
                    RegExp(r'^CREATE TABLE\s+', caseSensitive: false),
                    'CREATE TABLE daily_archive.',
                  ),
                );
              }

              await txn.execute('''
                INSERT INTO daily_archive.orders
                SELECT o.* FROM main.orders o WHERE $period = ?
              ''', [...periodArgs, archivedPeriod]);
              for (final table in tables.skip(1)) {
                await txn.execute('''
                  INSERT INTO daily_archive.$table
                  SELECT child.* FROM main.$table child
                  JOIN daily_archive.orders archived
                    ON archived.uuid = child.order_uuid
                ''');
              }
              await txn.execute('''
                CREATE TABLE daily_archive.archive_metadata (
                  format_version INTEGER NOT NULL,
                  business_date TEXT NOT NULL,
                  opening_minutes INTEGER NOT NULL,
                  exported_at_utc TEXT NOT NULL
                )
              ''');
              await txn.execute('''
                CREATE TABLE daily_archive.support_owner AS
                SELECT value FROM main.app_settings WHERE key = 'master_sync_user_id'
              ''');
              await txn.rawInsert(
                'INSERT INTO daily_archive.archive_metadata VALUES (?, ?, ?, ?)',
                [
                  1,
                  archivedPeriod.substring(0, 10),
                  useTestWindows ? 0 : openingMinutes,
                  now.toUtc().toIso8601String(),
                ],
              );
            });
          } finally {
            await source.execute('DETACH DATABASE daily_archive');
          }

          final verification = await _openBackupConnection(
            snapshot,
            key,
            readOnly: true,
          );
          try {
            await _verifySnapshotIntegrity(verification);
            if ((await verification.rawQuery('PRAGMA foreign_key_check'))
                .isNotEmpty) {
              throw StateError('Daily order archive contains orphaned records.');
            }
          } finally {
            await verification.close();
          }
          await File(snapshot).rename(destination.path);
        } finally {
          await temporary.delete(recursive: true);
        }
      }
    } finally {
      await source.close();
    }
  }

  /// Clears verified order archives whose sales are all acknowledged locally.
  /// Full recovery snapshots are retained until replaced by a verified snapshot.
  Future<void> clearAcknowledgedOrderBackups() async {
    if (_isMasterStaging || _inspectPlaintextDatabase) return;
    final cutoff = DateTime.now();
    await _runBackupOperation(() => _clearAcknowledgedOrderBackups(cutoff));
  }

  Future<void> _clearAcknowledgedOrderBackups(DateTime cutoff) async {
    final path = await _recoveryLivePath();
    final archives = <File>[];
    final patterns = {
      'daily-order-backups': RegExp(r'^orders-\d{4}-\d{2}-\d{2}_open-\d+\.db$'),
      'test-order-backups': RegExp(r'^orders-\d{4}-\d{2}-\d{2}T\d{2}-\d{2}-00Z\.db$'),
    };
    for (final folder in patterns.entries) {
      final directory = Directory(join(dirname(path), folder.key));
      if (!await directory.exists()) continue;
      await for (final entry in directory.list(followLinks: false)) {
        if (entry is File && folder.value.hasMatch(basename(entry.path))) {
          archives.add(entry);
        }
      }
    }
    if (archives.isEmpty) return;

    final key = await _loadOrCreateEncryptionKey(path);
    final source = await _openBackupConnection(path, key);
    try {
      if ((await source.rawQuery('''
        SELECT 1 FROM orders o WHERE $_needsLiveAcknowledgement
        UNION ALL SELECT 1 FROM payments WHERE is_synced IS NOT 1
        LIMIT 1
      ''')).isNotEmpty) {
        return;
      }

      for (final entry in archives) {
        if (await FileSystemEntity.type(entry.path, followLinks: false) !=
                FileSystemEntityType.file ||
            (await entry.lastModified()).isAfter(cutoff)) {
          continue;
        }

        await source.execute(
          "ATTACH DATABASE ? AS archived_orders KEY \"x'$key'\"",
          [entry.path],
        );
        final bool allAcknowledged;
        try {
          final integrity = await source.rawQuery(
            'PRAGMA archived_orders.integrity_check',
          );
          if (integrity.length != 1 || integrity.single.values.single != 'ok') {
            continue;
          }
          final metadata = await source.rawQuery(
            'SELECT format_version FROM archived_orders.archive_metadata',
          );
          if (metadata.length != 1 || metadata.single['format_version'] != 1) {
            continue;
          }
          final unresolved = await source.rawQuery('''
            SELECT 1 FROM archived_orders.orders a
            WHERE NOT EXISTS (
              SELECT 1 FROM main.orders o
              WHERE o.uuid = a.uuid AND o.created_at IS a.created_at
                AND NOT ($_needsLiveAcknowledgement)
            )
            UNION ALL
            SELECT 1 FROM archived_orders.payments a
            WHERE NOT EXISTS (
              SELECT 1 FROM main.payments p
              WHERE p.id = a.id AND p.order_uuid = a.order_uuid
                AND p.created_at IS a.created_at
                AND p.transaction_id IS a.transaction_id
                AND p.amount IS a.amount AND p.method IS a.method
                AND p.cash_ledger_id IS a.cash_ledger_id
                AND p.bank_ledger_id IS a.bank_ledger_id
                AND p.discount_amount IS a.discount_amount
                AND p.is_synced = 1
            )
            LIMIT 1
          ''');
          allAcknowledged = unresolved.isEmpty;
        } finally {
          await source.execute('DETACH DATABASE archived_orders');
        }
        if (allAcknowledged) await entry.delete();
      }
    } finally {
      await source.close();
    }
  }

  Future<void> verifyStartupDatabase() async {
    await rollbackInterruptedRecovery();
    await _verifyActiveDatabase();
    // Inspect backup slots on the first queued check after startup. A failed
    // backup must never send an otherwise usable database into recovery mode.
    _slotsChecked = false;
    _repairSlot = null;
    _interruptedBackups.clear();
  }

  Future<void> _verifyActiveDatabase() async {
    if (_database?.isOpen == false) {
      _database = null;
      _databaseFuture = null;
    }
    final db = await database;
    try {
      await _checkStartupIntegrity(db);
    } catch (_) {
      await _closeRecoveryDatabase();
      rethrow;
    }
  }

  Future<void> _checkStartupIntegrity(Database db) async {
    final check = await db.rawQuery('PRAGMA quick_check');
    if (check.length != 1 || check.single.values.single != 'ok') {
      throw StateError('The local database failed its integrity check.');
    }
  }

  Future<void> _closeRecoveryDatabase() async {
    if (_database?.isOpen == true) await _database!.close();
    _database = null;
    _databaseFuture = null;
  }

  Future<String> _recoveryLivePath() async => join(
    _databasesDirectory ?? await databaseFactoryFfi.getDatabasesPath(),
    'pos_app.db',
  );

  String _recoveryBackupDirectory(String livePath) =>
      join(dirname(livePath), 'recovery-backups');

  Future<String> recoveryBackupDirectoryPath() async =>
      absolute(_recoveryBackupDirectory(await _recoveryLivePath()));

  Future<List<File>> findRecoverySnapshots() async {
    if (_inspectPlaintextDatabase) return [];
    await _backupInProgress?.catchError((Object _) {});
    return _listRecoverySnapshots();
  }

  Future<List<File>> _listRecoverySnapshots() async {
    final path = await _recoveryLivePath();
    final files = <File>[];
    for (final directory in [_recoveryBackupDirectory(path), dirname(path)]) {
      for (final slot in [1, 2]) {
        final file = File(join(directory, '${basename(path)}.backup-$slot'));
        if (await file.exists()) files.add(file);
      }
    }
    return files;
  }

  Future<({int orders, int payments, int pending})> verifyRecoverySnapshot(
    File file,
  ) async {
    if (!await file.exists()) throw StateError('The backup file is missing.');
    final db = await _openBackupConnection(
      file.path,
      await _recoveryKey(),
      readOnly: true,
    );
    try {
      await _verifySnapshotIntegrity(db);
      // An order-only archive does not have the app's catalog or settings.
      await db.query('app_settings', limit: 0);
      await db.query('products', limit: 0);
      await db.query('order_items', limit: 0);
      final row = (await db.rawQuery('''
        SELECT (SELECT COUNT(*) FROM orders) AS orders,
               (SELECT COUNT(*) FROM payments) AS payments
      ''')).single;
      return (
        orders: row['orders'] as int,
        payments: row['payments'] as int,
        pending: await _countRecoveryPendingSales(db),
      );
    } finally {
      await db.close();
    }
  }

  Future<String> _recoveryKey() async {
    final key = await _secureStorage.read(key: _databaseKeyName);
    if (key == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(key)) {
      throw StateError('The original database encryption key is unavailable.');
    }
    return key;
  }

  Future<int> _countRecoveryPendingSales(Database db) async {
    final columns = await db.rawQuery('PRAGMA table_info(orders)');
    final checksHub = columns.any((column) => column['name'] == 'hub_synced');
    final rows = await db.rawQuery('''
      SELECT (SELECT COUNT(*) FROM orders
              WHERE is_synced IS NOT 1
              ${checksHub ? 'OR hub_synced IS NOT 1' : ''})
           + (SELECT COUNT(*) FROM payments WHERE is_synced IS NOT 1)
    ''');
    return rows.single.values.single as int;
  }

  /// Null means the existing files could not be checked for pending sales.
  Future<int?> inspectCurrentRecoverySales() async {
    final path = await _recoveryLivePath();
    if (!await File(path).exists()) {
      for (final suffix in _recoverySidecars) {
        if (await File('$path$suffix').exists()) return null;
      }
      return 0;
    }
    final scratch = await Directory(dirname(path)).createTemp('.pos-inspect-');
    try {
      final copy = join(scratch.path, 'current.db');
      for (final suffix in ['', '-wal', '-journal']) {
        final source = File('$path$suffix');
        if (await source.exists()) await source.copy('$copy$suffix');
      }
      final db = await _openBackupConnection(copy, await _recoveryKey());
      try {
        return await _countRecoveryPendingSales(db);
      } finally {
        await db.close();
      }
    } on DatabaseException catch (error) {
      log('Could not open current POS database copy', error: error);
      return null;
    } finally {
      await scratch.delete(recursive: true);
    }
  }

  static const _recoveryHoldPrefix = 'recovery_hold:';

  Future<bool> isRecoveredOrderHeld(String orderId) async {
    if (orderId.isEmpty) return false;
    final db = await database;
    final rows = await db.rawQuery('''
      SELECT 1 FROM app_settings s
      WHERE s.key = ?
         OR s.key IN (
           SELECT ? || uuid FROM orders WHERE server_id = ?
         )
      LIMIT 1
    ''', ['$_recoveryHoldPrefix$orderId', _recoveryHoldPrefix, orderId]);
    return rows.isNotEmpty;
  }

  Future<List<Map<String, Object?>>> getRecoveredOrdersForReview() async {
    final db = await database;
    return db.rawQuery('''
      SELECT substr(s.key, ?) AS uuid, o.branch_inv, o.inv_no, o.server_id,
             o.created_at,
             (SELECT COUNT(*) FROM payments p
              WHERE p.is_synced IS NOT 1
                AND (p.order_uuid = substr(s.key, ?) OR p.order_uuid = o.server_id))
               AS pending_payments
      FROM app_settings s
      LEFT JOIN orders o ON s.key = ? || o.uuid
      WHERE s.key GLOB ?
      ORDER BY o.created_at, s.key
    ''', [
      _recoveryHoldPrefix.length + 1,
      _recoveryHoldPrefix.length + 1,
      _recoveryHoldPrefix,
      '$_recoveryHoldPrefix*',
    ]);
  }

  Future<void> releaseRecoveredOrderForSync(String uuid) async {
    final db = await database;
    await db.delete(
      'app_settings',
      where: 'key = ?',
      whereArgs: ['$_recoveryHoldPrefix$uuid'],
    );
  }

  Future<void> _holdRecoveredSales(Database db) async {
    await db.rawInsert('''
      INSERT OR IGNORE INTO app_settings (key, value)
      SELECT ? || uuid, 'pending review'
      FROM orders WHERE is_synced IS NOT 1 OR hub_synced IS NOT 1
      UNION
      SELECT ? || COALESCE(
        (SELECT uuid FROM orders WHERE uuid = p.order_uuid LIMIT 1),
        (SELECT uuid FROM orders WHERE server_id = p.order_uuid LIMIT 1),
        p.order_uuid
      ), 'pending review'
      FROM payments p WHERE p.is_synced IS NOT 1
        AND p.order_uuid IS NOT NULL AND p.order_uuid != ''
    ''', [_recoveryHoldPrefix, _recoveryHoldPrefix]);
  }

  static const _recoverySidecars = ['-wal', '-shm', '-journal'];
  static const _recoveryFiles = ['', ..._recoverySidecars];
  bool _restoreInProgress = false;

  Future<void> restoreRecoverySnapshot(
    File source, {
    bool allowUnverifiedCurrent = false,
    bool holdPendingSalesForReview = false,
  }) async {
    if (_inspectPlaintextDatabase) {
      throw StateError('Recovery is unavailable in plaintext inspection mode.');
    }
    if (_database?.isOpen == false) {
      await _closeRecoveryDatabase();
    }
    if (_restoreInProgress || _databaseFuture != null) {
      throw StateError('Recovery requires exclusive access to the local database.');
    }

    _restoreInProgress = true;
    try {
      await rollbackInterruptedRecovery();
      final path = await _recoveryLivePath();
      if (equals(normalize(absolute(source.path)), normalize(absolute(path)))) {
        throw ArgumentError('Choose a backup file.');
      }

      final parent = Directory(dirname(path));
      final staging = await parent.createTemp('.pos-restore-');
      try {
        final candidate = await source.copy(join(staging.path, 'candidate.db'));
        final summary = await verifyRecoverySnapshot(candidate);
        if (summary.pending != 0 && !holdPendingSalesForReview) {
          throw StateError('Confirm that recovered sales will be held for review.');
        }
        final stagedDatabase = await _openAppDatabase(
          candidate.path,
          await _recoveryKey(),
        );
        try {
          await _checkStartupIntegrity(stagedDatabase);
          if (summary.pending != 0) await _holdRecoveredSales(stagedDatabase);
          final mode = await stagedDatabase.rawQuery('PRAGMA journal_mode = DELETE');
          if (mode.single.values.single != 'delete') {
            throw StateError('The staged database could not be consolidated.');
          }
        } finally {
          await stagedDatabase.close();
        }
        final pending = await inspectCurrentRecoverySales();
        if (pending != null && pending > 0) {
          throw StateError('Sync the current orders and payments before restoring.');
        }
        if (pending == null && !allowUnverifiedCurrent) {
          throw StateError('Confirm the risk to unverified local sales.');
        }

        final preserved = await parent.createTemp('database-before-restore-');
        for (final suffix in _recoveryFiles) {
          final original = File('$path$suffix');
          if (await original.exists()) {
            final copy = await original.copy(join(preserved.path, 'pos_app.db$suffix'));
            await _flushRecoveryFile(copy);
          }
        }
        await _flushRecoveryFile(candidate);

        // Publish the rollback record before touching any live file.
        final marker = await File(join(staging.path, 'rollback'))
            .writeAsString(basename(preserved.path), flush: true);
        final activeMarker = await marker.rename('$path.restore-rollback');
        try {
          for (final suffix in _recoverySidecars) {
            final original = File('$path$suffix');
            if (await original.exists()) await original.delete();
          }
          await candidate.rename(path);
          await _verifyActiveDatabase();
          await activeMarker.delete();
        } catch (_) {
          await _closeRecoveryDatabase();
          await rollbackInterruptedRecovery();
          rethrow;
        }
      } finally {
        await staging.delete(recursive: true);
      }
    } finally {
      _restoreInProgress = false;
    }
  }

  Future<void> _flushRecoveryFile(File file) async {
    final handle = await file.open(mode: FileMode.append);
    try {
      await handle.flush();
    } finally {
      await handle.close();
    }
  }

  /// Replays rollback until all original files are back in place.
  Future<void> rollbackInterruptedRecovery() async {
    final path = await _recoveryLivePath();
    final marker = File('$path.restore-rollback');
    if (!await marker.exists()) return;
    final folder = await marker.readAsString();
    if (basename(folder) != folder || !folder.startsWith('database-before-restore-')) {
      throw StateError('The database restore record is invalid.');
    }
    final preserved = Directory(join(dirname(path), folder));
    if (!await preserved.exists()) {
      throw StateError('The original database files are missing.');
    }
    final staging = await Directory(dirname(path)).createTemp('.pos-rollback-');
    try {
      for (final suffix in _recoveryFiles) {
        final original = File(join(preserved.path, 'pos_app.db$suffix'));
        final target = File('$path$suffix');
        if (await original.exists()) {
          final copy = await original.copy(join(staging.path, 'pos_app.db$suffix'));
          await _flushRecoveryFile(copy);
          await copy.rename(target.path);
        } else if (await target.exists()) {
          await target.delete();
        }
      }
      await marker.delete();
    } finally {
      await staging.delete(recursive: true);
    }
  }

  /// Reads the latest archive without opening the active database.
  Future<({
    String fileName,
    int acknowledgedOrders,
    int ordersToVerify,
    int acknowledgedPayments,
    int paymentsToVerify,
    int ordersPendingHub,
  })?> inspectLatestOrderBackup() async {
    if (_inspectPlaintextDatabase) return null;
    final dbDirectory =
        _databasesDirectory ?? await databaseFactoryFfi.getDatabasesPath();
    const backupFolders = [
      'daily-order-backups',
      if (kDebugMode) 'test-order-backups',
    ];
    File? latest;
    DateTime? latestModified;
    for (final folder in backupFolders) {
      final directory = Directory(join(dbDirectory, folder));
      if (!await directory.exists()) continue;
      await for (final entry in directory.list(followLinks: false)) {
        if (entry is! File ||
            !basename(entry.path).startsWith('orders-') ||
            extension(entry.path) != '.db') {
          continue;
        }
        final modified = await entry.lastModified();
        if (latest == null ||
            modified.isAfter(latestModified!) ||
            (modified == latestModified &&
                basename(entry.path).compareTo(basename(latest.path)) > 0)) {
          latest = entry;
          latestModified = modified;
        }
      }
    }
    if (latest == null) return null;

    final key = await _secureStorage.read(key: _databaseKeyName);
    if (key == null || !RegExp(r'^[0-9a-f]{64}$').hasMatch(key)) {
      throw StateError('The original database encryption key is unavailable.');
    }
    final archive = await _openBackupConnection(latest.path, key, readOnly: true);
    try {
      await _verifySnapshotIntegrity(archive);
      final metadata = await archive.query('archive_metadata');
      if (metadata.length != 1 || metadata.single['format_version'] != 1) {
        throw StateError('Unsupported order backup format.');
      }
      final orderFlags = (await archive.rawQuery('''
        SELECT COUNT(*) AS total,
               COUNT(CASE WHEN is_synced = 1 THEN 1 END) AS acknowledged,
               COUNT(CASE WHEN hub_synced = 0 THEN 1 END) AS pending_hub
        FROM orders
      ''')).single;
      final paymentFlags = (await archive.rawQuery('''
        SELECT COUNT(*) AS total,
               COUNT(CASE WHEN is_synced = 1 THEN 1 END) AS acknowledged
        FROM payments
      ''')).single;
      final acknowledgedOrders = orderFlags['acknowledged'] as int;
      final acknowledgedPayments = paymentFlags['acknowledged'] as int;
      return (
        fileName: basename(latest.path),
        acknowledgedOrders: acknowledgedOrders,
        ordersToVerify: (orderFlags['total'] as int) - acknowledgedOrders,
        acknowledgedPayments: acknowledgedPayments,
        paymentsToVerify: (paymentFlags['total'] as int) - acknowledgedPayments,
        ordersPendingHub: orderFlags['pending_hub'] as int,
      );
    } finally {
      await archive.close();
    }
  }

  /// Exercises corruption and restore against a private copy in debug builds.
  Future<({int orders, int items, int payments})> runDatabaseRecoveryDrill() async {
    if (!kDebugMode || _isMasterStaging) {
      throw StateError('The database recovery drill requires a debug build.');
    }

    if (_inspectPlaintextDatabase) {
      throw StateError('Recovery drills require an encrypted database.');
    }

    final livePath = (await database).path;
    final key = await _loadOrCreateEncryptionKey(livePath);
    final directory = await Directory(dirname(livePath)).createTemp('.pos-drill-');
    try {
      final snapshot = join(directory.path, 'backup.db');
      final copy = join(directory.path, 'test.db');
      await _exportVerifiedSnapshot(livePath, key, snapshot);
      final expected = await _recoveryDrillCounts(snapshot, key);
      await File(snapshot).copy(copy);

      // Damage the disposable file after every handle to it has closed.
      await File(copy).writeAsBytes(List<int>.filled(4096, 0xff), flush: true);
      if (await _canOpenDatabase(copy, key: key)) {
        throw StateError('The damaged test database unexpectedly opened.');
      }

      await File(snapshot).copy(copy);
      final restored = await _recoveryDrillCounts(copy, key);
      if (restored != expected) {
        throw StateError('The restored order, item, or payment count differs.');
      }
      return restored;
    } finally {
      await directory.delete(recursive: true);
    }
  }

  /// Kills the debug process during a real SQLite write and verifies on relaunch.
  Future<({int orders, int items, int payments})> runHardDatabaseCrashDrill() async {
    if (!kDebugMode || !Platform.isAndroid || _isMasterStaging) {
      throw StateError('The hard crash drill requires an Android debug build.');
    }

    if (_inspectPlaintextDatabase) {
      throw StateError('Recovery drills require an encrypted database.');
    }

    final livePath = (await database).path;
    final key = await _loadOrCreateEncryptionKey(livePath);
    final directory = Directory(join(dirname(livePath), '.pos-hard-crash'));
    final baseline = join(directory.path, 'baseline.db');
    final copy = join(directory.path, 'test.db');
    final marker = File(join(directory.path, 'interrupted'));
    if (await marker.exists()) {
      if (await marker.readAsString() == pid.toString()) {
        throw StateError('Restart the app process before checking recovery.');
      }
      // A writable open lets SQLite replay the hot rollback journal.
      final db = await _openBackupConnection(copy, key);
      try {
        final probe = (await db.query('crash_probe')).single;
        if (probe['state'] != 'committed' || probe['payload'] != null) {
          throw StateError('SQLite did not roll back the interrupted write.');
        }
      } finally {
        await db.close();
      }
      final recovered = await _recoveryDrillCounts(copy, key);
      if (recovered != await _recoveryDrillCounts(baseline, key)) {
        throw StateError('Recovered counts differ from the pre-crash snapshot.');
      }
      await directory.delete(recursive: true);
      return recovered;
    }

    if (await directory.exists()) await directory.delete(recursive: true);
    await directory.create();
    try {
      await _exportVerifiedSnapshot(livePath, key, baseline);
      await File(baseline).copy(copy);
      final db = await _openBackupConnection(copy, key);
      try {
        await db.rawQuery('PRAGMA journal_mode = DELETE');
        await db.execute('PRAGMA cache_size = 8');
        await db.execute('PRAGMA cache_spill = ON');
        await db.execute('CREATE TABLE crash_probe (state TEXT, payload BLOB)');
        await db.insert('crash_probe', {'state': 'committed'});
        await db.transaction((txn) async {
          await txn.delete('payments');
          await txn.execute(
            "UPDATE crash_probe SET state = 'uncommitted', payload = randomblob(1048576)",
          );
          final journal = File('$copy-journal');
          if (!await journal.exists() || await journal.length() <= 512) {
            throw StateError('SQLite did not write a rollback journal.');
          }
          await marker.writeAsString(pid.toString(), flush: true);
          if (!Process.killPid(pid, ProcessSignal.sigkill)) {
            throw StateError('Could not kill the debug app process.');
          }
          await Future<void>.delayed(const Duration(seconds: 1));
          throw StateError('The app process survived the kill signal.');
        });
      } finally {
        await db.close();
      }
      throw StateError('The crash drill transaction unexpectedly completed.');
    } catch (_) {
      await directory.delete(recursive: true);
      rethrow;
    }
  }

  Future<({int orders, int items, int payments})> _recoveryDrillCounts(
    String path,
    String key,
  ) async {
    final db = await _openBackupConnection(path, key, readOnly: true);
    try {
      await _verifySnapshotIntegrity(db);
      Future<int> count(String table) async =>
          (await db.rawQuery('SELECT COUNT(*) FROM $table')).single.values.single as int;
      return (
        orders: await count('orders'),
        items: await count('order_items'),
        payments: await count('payments'),
      );
    } finally {
      await db.close();
    }
  }

  Future<void> _exportVerifiedSnapshot(
    String path,
    String key,
    String snapshot, {
    Database? liveDatabase,
  }) async {
    final source = liveDatabase ?? await _openBackupConnection(path, key);
    var attached = false;
    try {
      await source.execute(
        "ATTACH DATABASE ? AS snapshot KEY \"x'$key'\"",
        [snapshot],
      );
      attached = true;
      await source.execute('PRAGMA snapshot.synchronous = EXTRA');
      await source.transaction((txn) async {
        final versionRows = await txn.rawQuery('PRAGMA main.user_version');
        final version = versionRows.single.values.single as int;
        await txn.rawQuery("SELECT sqlcipher_export('snapshot', 'main')");
        await txn.execute('PRAGMA snapshot.user_version = $version');
      });
    } finally {
      if (liveDatabase == null) {
        await source.close();
      } else if (attached) {
        await source.execute('DETACH DATABASE snapshot');
      }
    }

    final verification = await _openBackupConnection(
      snapshot,
      key,
      readOnly: true,
    );
    try {
      await _verifySnapshotIntegrity(verification);
    } finally {
      await verification.close();
    }
  }

  Future<void> _verifySnapshotIntegrity(Database db) async {
    final result = await db.rawQuery('PRAGMA integrity_check');
    if (result.length != 1 || result.single.values.single != 'ok') {
      throw StateError('Local database backup failed its integrity check.');
    }
  }

  Future<Database> _openBackupConnection(
    String path,
    String key, {
    bool readOnly = false,
  }) =>
      databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          readOnly: readOnly,
          singleInstance: false,
          onConfigure: (db) => _configureEncryptedDatabase(db, key),
        ),
      );

  Future<bool> _hasCipherSupport(Database db) async {
    final rows = await db.rawQuery('PRAGMA cipher_version');
    return rows.isNotEmpty && rows.first.values.first?.toString().isNotEmpty == true;
  }

  Future<bool> _canOpenDatabase(
    String path, {
    String? key,
    bool recoverJournal = false,
  }) async {
    if (!await File(path).exists()) return false;
    Database? db;
    try {
      db = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(
          readOnly: !recoverJournal,
          singleInstance: false,
          onConfigure: key == null ? null : (db) => _configureEncryptedDatabase(db, key),
        ),
      );
      await db.rawQuery('SELECT name FROM sqlite_master LIMIT 1');
      return await _hasCipherSupport(db);
    } catch (_) {
      return false;
    } finally {
      await db?.close();
    }
  }

  Future<String> _loadOrCreateEncryptionKey(String path) async {
    final savedKey = await _secureStorage.read(key: _databaseKeyName);
    if (savedKey != null) {
      if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(savedKey)) {
        throw StateError('The stored database encryption key is invalid.');
      }
      return savedKey;
    }

    if (await File(path).exists() &&
        !await _canOpenDatabase(path, key: null)) {
      throw StateError(
        'The local database is encrypted but its key is missing. '
        'The database was left untouched; restore the key before continuing.',
      );
    }

    final random = math.Random.secure();
    final keyBytes = List<int>.generate(32, (_) => random.nextInt(256));
    final key = keyBytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    await _secureStorage.write(key: _databaseKeyName, value: key);
    return key;
  }

  Future<void> _recoverInterruptedEncryption(String path) async {
    final backupPath = '$path.plaintext_backup';
    final temporaryPath = '$path.encrypted_tmp';
    final backup = File(backupPath);
    final temporary = File(temporaryPath);

    if (await backup.exists()) {
      final key = await _secureStorage.read(key: _databaseKeyName);
      if (key != null && await _canOpenDatabase(path, key: key)) {
        await backup.delete();
        if (await temporary.exists()) await temporary.delete();
        return;
      }
      if (key != null &&
          !await File(path).exists() &&
          await _canOpenDatabase(temporaryPath, key: key)) {
        await temporary.rename(path);
        if (await _canOpenDatabase(path, key: key)) {
          await backup.delete();
          return;
        }
      }

      if (await File(path).exists()) await File(path).delete();
      await backup.rename(path);
      if (await temporary.exists()) await temporary.delete();
      return;
    }

    // An export that never reached the commit step is safe to discard.
    if (await temporary.exists()) await temporary.delete();
  }

  Future<void> _encryptExistingDatabase(String path, String key) async {
    final databaseFile = File(path);
    if (!await databaseFile.exists()) return;
    // SQLite needs a writable handle to replay an interrupted write at startup.
    if (await _canOpenDatabase(path, key: key, recoverJournal: true)) return;
    if (!await _canOpenDatabase(path, key: null, recoverJournal: true)) {
      throw StateError(
        'The local database cannot be opened with its stored key or as a '
        'legacy SQLite database. The file was left untouched.',
      );
    }

    final temporaryPath = '$path.encrypted_tmp';
    final backupPath = '$path.plaintext_backup';
    final temporary = File(temporaryPath);
    final backup = File(backupPath);
    if (await temporary.exists()) await temporary.delete();

    Database? source;
    try {
      source = await databaseFactoryFfi.openDatabase(
        path,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      if (!await _hasCipherSupport(source)) {
        throw StateError('SQLCipher support is unavailable for migration.');
      }
      final versionRows = await source.rawQuery('PRAGMA user_version');
      final schemaVersion = int.tryParse(
            versionRows.first.values.first.toString(),
          ) ??
          0;
      await source.execute(
        "ATTACH DATABASE ? AS encrypted KEY \"x'$key'\"",
        [temporaryPath],
      );
      await source.rawQuery("SELECT sqlcipher_export('encrypted')");
      // sqlcipher_export copies schema/data but does not preserve user_version.
      await source.execute('PRAGMA encrypted.user_version = $schemaVersion');
      await source.execute('DETACH DATABASE encrypted');
    } finally {
      await source?.close();
    }

    if (!await _canOpenDatabase(temporaryPath, key: key)) {
      if (await temporary.exists()) await temporary.delete();
      throw StateError('Encrypted database verification failed.');
    }

    try {
      await databaseFile.rename(backupPath);
      await temporary.rename(path);
      if (!await _canOpenDatabase(path, key: key)) {
        throw StateError('The migrated database failed verification.');
      }
      await backup.delete();
    } catch (_) {
      if (await File(path).exists() &&
          !await _canOpenDatabase(path, key: key)) {
        await File(path).delete();
      }
      if (await backup.exists() && !await File(path).exists()) {
        await backup.rename(path);
      }
      rethrow;
    }
  }

  // Robust Parsing Helpers
  double _toDouble(dynamic value, {double defaultValue = 0.0}) {
    if (value == null) return defaultValue;
    if (value is num) return value.toDouble();
    return double.tryParse(value.toString()) ?? defaultValue;
  }

  int _toInt(dynamic value, {int defaultValue = 0}) {
    if (value == null) return defaultValue;
    if (value is num) return value.toInt();
    return int.tryParse(value.toString()) ?? defaultValue;
  }

  Future<void> _ensureOrderColumns(Database db) async {
    final cols = (await db.rawQuery(
      'PRAGMA table_info(orders)',
    )).map((c) => c['name'].toString()).toSet();
    if (!cols.contains('create_payload')) {
      await db.execute('ALTER TABLE orders ADD COLUMN create_payload TEXT');
    }
    if (!cols.contains('hub_synced')) {
      await db.execute(
        'ALTER TABLE orders ADD COLUMN hub_synced INTEGER DEFAULT 1',
      );
    }
    if (!cols.contains('updated_at')) {
      await db.execute('ALTER TABLE orders ADD COLUMN updated_at TEXT');
    }

    await db.execute(
      'CREATE INDEX IF NOT EXISTS orders_inv_no_idx ON orders(inv_no)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS orders_status_created_idx ON orders(status, created_at)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS orders_server_id_idx ON orders(server_id)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS order_items_order_uuid_idx ON order_items(order_uuid)',
    );
    await db.execute(
      'CREATE INDEX IF NOT EXISTS payments_order_uuid_created_at_idx '
      'ON payments(order_uuid, created_at)',
    );
    await db.transaction((txn) async {
      if (!cols.contains('paid_at')) {
        await txn.execute('ALTER TABLE orders ADD COLUMN paid_at TEXT');
        // Older cashiers recorded settlement time on payments only.
        await txn.execute("""
          UPDATE orders SET paid_at = (
            SELECT p.created_at FROM payments p
            WHERE p.order_uuid IN (orders.uuid, orders.server_id)
              AND julianday(p.created_at) IS NOT NULL
            ORDER BY julianday(p.created_at) DESC, p.id DESC LIMIT 1
          ) WHERE status = 'paid'
        """);
      }
      await txn.execute('CREATE INDEX IF NOT EXISTS orders_settled_time_idx '
          "ON orders(($paidWallTime), local_id) WHERE status = 'paid'");
      await txn.execute('DROP INDEX IF EXISTS orders_paid_time_idx');
    });
  }

  Future<void> mergeTokenPrinterAssignments(
    List<Map<String, dynamic>> assignments,
  ) async {
    if (assignments.isEmpty) return;
    final db = await instance.database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (var a in assignments) {
        final addr = a['printer_address']?.toString() ?? '';
        if (addr.isEmpty) continue; // don't overwrite with a blank assignment
        batch.insert(
          'token_printer_assignments',
          {
            'token_printer_id': _toInt(a['token_printer_id']),
            'printer_address': addr,
            'printer_name': a['printer_name']?.toString() ?? '',
            'printer_type': a['printer_type']?.toString() ?? '',
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  Future _onUpgrade(Database db, int oldVersion, int newVersion) async {
    if (oldVersion < 2) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS product_units (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          prd_id TEXT,
          price_group_id INTEGER,
          unit_id INTEGER,
          unit_name TEXT,
          unit_display TEXT,
          rate REAL,
          unit_base_qty REAL,
          exist_addons TEXT,
          UNIQUE(prd_id, price_group_id, unit_id)
        )
      ''');

      await db.execute('''
        CREATE TABLE IF NOT EXISTS common_addons (
          prd_id INTEGER PRIMARY KEY,
          name TEXT,
          price REAL,
          unit_id INTEGER,
          unit_display TEXT,
          tax_per REAL,
          tax_cat_id INTEGER,
          unit_base_qty REAL,
          prdaddon_flags INTEGER
        )
      ''');

      try {
        await db.execute('ALTER TABLE orders ADD COLUMN payload TEXT');
      } catch (e) {}
    }
    if (oldVersion < 3) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS favorites (
          id INTEGER PRIMARY KEY,
          name TEXT,
          image TEXT,
          sort_order INTEGER
        )
      ''');
    }
    if (oldVersion < 4) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS app_settings (
          key TEXT PRIMARY KEY,
          value TEXT
        )
      ''');
    }
    if (oldVersion < 5) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS bulk_product_units (
          produnit_id          INTEGER PRIMARY KEY,
          produnit_prod_id     INTEGER,
          produnit_unit_id     INTEGER,
          produnit_ean_barcode TEXT,
          produnit_flag        INTEGER,
          exist_addons         TEXT,
          common_addons        TEXT
        )
      ''');
    }
    if (oldVersion < 6) {
      await db.execute(
        'ALTER TABLE bulk_product_units ADD COLUMN unit_name TEXT',
      );
      await db.execute(
        'ALTER TABLE bulk_product_units ADD COLUMN unit_display TEXT',
      );
      await db.execute('ALTER TABLE bulk_product_units ADD COLUMN rate REAL');
      await db.execute(
        'ALTER TABLE bulk_product_units ADD COLUMN unit_base_qty REAL',
      );
    }
    if (oldVersion < 7) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS units (
          id INTEGER PRIMARY KEY,
          name TEXT,
          code TEXT,
          display TEXT,
          base_qty REAL
        )
      ''');
    }
    if (oldVersion < 8) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS stock_unit_rates (
          sur_id INTEGER PRIMARY KEY,
          branch_stock_id INTEGER,
          sur_prd_id INTEGER,
          sur_stock_id INTEGER,
          sur_unit_id INTEGER,
          sur_batch_id INTEGER,
          sur_unit_rate REAL,
          sur_unit_rate2 REAL,
          sur_branch_id INTEGER,
          sur_flag INTEGER,
          price_group_id INTEGER,
          server_sync_time INTEGER,
          created_at TEXT,
          updated_at TEXT
        )
      ''');
    }
    if (oldVersion < 9) {
      try {
        await db.execute('ALTER TABLE orders ADD COLUMN inv_no TEXT');
      } catch (e) {}
    }
    if (oldVersion < 10) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS ledgers (
          ledger_id INTEGER PRIMARY KEY,
          ledger_name TEXT,
          type TEXT -- 'cash' or 'bank'
        )
      ''');
    }
    if (oldVersion < 11) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS favorite_products (
          favorite_id INTEGER,
          product_id TEXT,
          price_group_id INTEGER,
          PRIMARY KEY (favorite_id, product_id, price_group_id)
        )
      ''');
    }
    if (oldVersion < 12) {
      try {
        await db.execute(
          'ALTER TABLE payments ADD COLUMN cash_ledger_id INTEGER',
        );
        await db.execute(
          'ALTER TABLE payments ADD COLUMN bank_ledger_id INTEGER',
        );
        await db.execute(
          'ALTER TABLE payments ADD COLUMN discount_amount REAL',
        );
      } catch (e) {}
    }
    if (oldVersion < 13) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS customers (
          cust_id INTEGER PRIMARY KEY,
          ledger_id INTEGER,
          name TEXT,
          mobile TEXT,
          vat_no TEXT,
          address TEXT,
          email TEXT
        )
      ''');
    }
    if (oldVersion < 14) {
      await db.execute('''
        CREATE TABLE IF NOT EXISTS captains (
          ledger_id INTEGER PRIMARY KEY,
          ledger_name TEXT,
          ledg_name_only TEXT
        )
      ''');
    }
    if (oldVersion < 15) {
      try {
        await db.execute('ALTER TABLE orders ADD COLUMN offline_seq INTEGER');
      } catch (e) {}
    }
    if (oldVersion < 16) {
      try {
        await db.execute(
          'ALTER TABLE products ADD COLUMN is_veg INTEGER DEFAULT 0',
        );
      } catch (e) {}
    }
    if (oldVersion < 17) {
      try {
        await db.execute('ALTER TABLE order_items ADD COLUMN notes TEXT');
      } catch (e) {}
    }
    if (oldVersion < 18) {
      try {
        await db.execute('ALTER TABLE orders ADD COLUMN branch_inv TEXT');
      } catch (e) {}
    }
    if (oldVersion < 19) {
      try {
        await db.execute(
          'ALTER TABLE products ADD COLUMN cat_token_printer INTEGER DEFAULT 0',
        );
      } catch (e) {}
    }
    if (oldVersion < 20) {
      try {
        await db.execute(
          'ALTER TABLE orders ADD COLUMN created_by_device_id TEXT',
        );
      } catch (e) {}
    }
    if (oldVersion < 21) {
      try {
        await db.execute(
          'ALTER TABLE orders ADD COLUMN hub_synced INTEGER DEFAULT 1',
        );
      } catch (e) {}
    }
    if (oldVersion < 22) {
      try {
        await db.execute('ALTER TABLE orders ADD COLUMN create_payload TEXT');
      } catch (e) {}
    }
    if (oldVersion < 23) {
      try {
        await db.execute('ALTER TABLE orders ADD COLUMN updated_at TEXT');
      } catch (e) {}
    }
    if (oldVersion < 24) {
      try {
        await db.execute(
          'ALTER TABLE pos_tables ADD COLUMN available_seat_count INTEGER DEFAULT 0',
        );
        await db.execute(
          'UPDATE pos_tables SET available_seat_count = chair_count WHERE available_seat_count = 0',
        );
      } catch (e) {}
    }
    if (oldVersion < 25) {
      await db.execute('ALTER TABLE captains ADD COLUMN ledger_pos_usr_id INTEGER');
    }
  }

  Future _createDB(Database db, int version) async {
    await db.execute('''
      CREATE TABLE categories (
        id TEXT PRIMARY KEY,
        name TEXT,
        cat_pos TEXT,
        token_printer_id INTEGER,
        sort_order INTEGER
      )
    ''');

    await db.execute('''
      CREATE TABLE products (
        id TEXT,
        price_group_id INTEGER,
        name TEXT,
        category_id TEXT,
        price REAL,
        prd_tax REAL,
        image TEXT,
        unit_display TEXT,
        tax_cat_id INTEGER,
        tax_per REAL,
        is_veg INTEGER DEFAULT 0,
        cat_token_printer INTEGER DEFAULT 0,
        sort_order INTEGER,
        PRIMARY KEY (id, price_group_id)
      )
    ''');

    await db.execute('''
      CREATE TABLE product_units (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        prd_id TEXT,
        price_group_id INTEGER,
        unit_id INTEGER,
        unit_name TEXT,
        unit_display TEXT,
        rate REAL,
        unit_base_qty REAL,
        exist_addons TEXT,
        UNIQUE(prd_id, price_group_id, unit_id)
      )
    ''');

    await db.execute('''
      CREATE TABLE common_addons (
        prd_id INTEGER PRIMARY KEY,
        name TEXT,
        price REAL,
        unit_id INTEGER,
        unit_display TEXT,
        tax_per REAL,
        tax_cat_id INTEGER,
        unit_base_qty REAL,
        prdaddon_flags INTEGER
      )
    ''');

    await db.execute('''
      CREATE TABLE areas (
        id INTEGER PRIMARY KEY,
        name TEXT,
        is_default INTEGER,
        price_group_id INTEGER,
        sort_order INTEGER
      )
    ''');

    await db.execute('''
      CREATE TABLE pos_tables (
        id INTEGER PRIMARY KEY,
        area_id INTEGER,
        name TEXT,
        chair_count INTEGER,
        available_seat_count INTEGER DEFAULT 0,
        processing_table TEXT,
        sort_order INTEGER
      )
    ''');

    await db.execute('''
      CREATE TABLE favorites (
        id INTEGER PRIMARY KEY,
        name TEXT,
        image TEXT,
        sort_order INTEGER
      )
    ''');

    await db.execute('''
      CREATE TABLE favorite_products (
        favorite_id INTEGER,
        product_id TEXT,
        price_group_id INTEGER,
        PRIMARY KEY (favorite_id, product_id, price_group_id)
      )
    ''');

    await db.execute('''
      CREATE TABLE app_settings (
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE ledgers (
        ledger_id INTEGER PRIMARY KEY,
        ledger_name TEXT,
        type TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE token_printer_assignments (
        token_printer_id INTEGER PRIMARY KEY,
        printer_address TEXT,
        printer_name TEXT,
        printer_type TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE category_printers (
        category_id TEXT PRIMARY KEY,
        printer_address TEXT,
        printer_name TEXT,
        printer_type TEXT
      )
    ''');

    await db.execute('''
CREATE TABLE orders (
  local_id INTEGER PRIMARY KEY AUTOINCREMENT,
  uuid TEXT UNIQUE,
  server_id TEXT,
  inv_no TEXT,
  branch_inv TEXT,
  created_by_device_id TEXT,
  order_type_id INTEGER,
  table_id INTEGER,
  customer_name TEXT,
  customer_phone TEXT,
  total_amount REAL,
  total_tax REAL,
  status TEXT,
  is_synced INTEGER DEFAULT 0,
  hub_synced INTEGER DEFAULT 1,
  payload TEXT,
  create_payload TEXT,
  offline_seq INTEGER,
  created_at TEXT,
  updated_at TEXT
)
''');

    await db.execute('''
      CREATE TABLE order_items (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        order_uuid TEXT,
        product_id TEXT,
        name TEXT,
        quantity REAL,
        price REAL,
        tax REAL,
        subtotal REAL,
        is_printed INTEGER DEFAULT 0,
        notes TEXT,
        FOREIGN KEY (order_uuid) REFERENCES orders (uuid) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE payments (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        order_uuid TEXT,
        amount REAL,
        method TEXT, 
        transaction_id TEXT,
        is_synced INTEGER DEFAULT 0,
        created_at TEXT,
        cash_ledger_id INTEGER,
        bank_ledger_id INTEGER,
        discount_amount REAL,
        FOREIGN KEY (order_uuid) REFERENCES orders (uuid) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE TABLE bulk_product_units (
        produnit_id          INTEGER PRIMARY KEY,
        produnit_prod_id     INTEGER,
        produnit_unit_id     INTEGER,
        produnit_ean_barcode TEXT,
        produnit_flag        INTEGER,
        exist_addons         TEXT,
        common_addons        TEXT,
        unit_name            TEXT,
        unit_display         TEXT,
        rate                 REAL,
        unit_base_qty        REAL
      )
    ''');

    await db.execute('''
      CREATE TABLE units (
        id INTEGER PRIMARY KEY,
        name TEXT,
        code TEXT,
        display TEXT,
        base_qty REAL
      )
    ''');

    await db.execute('''
      CREATE TABLE stock_unit_rates (
        sur_id INTEGER PRIMARY KEY,
        branch_stock_id INTEGER,
        sur_prd_id INTEGER,
        sur_stock_id INTEGER,
        sur_unit_id INTEGER,
        sur_batch_id INTEGER,
        sur_unit_rate REAL,
        sur_unit_rate2 REAL,
        sur_branch_id INTEGER,
        sur_flag INTEGER,
        price_group_id INTEGER,
        server_sync_time INTEGER,
        created_at TEXT,
        updated_at TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE customers (
        cust_id INTEGER PRIMARY KEY,
        ledger_id INTEGER,
        name TEXT,
        mobile TEXT,
        vat_no TEXT,
        address TEXT,
        email TEXT
      )
    ''');

    await db.execute('''
      CREATE TABLE captains (
        ledger_id INTEGER PRIMARY KEY,
        ledger_name TEXT,
        ledg_name_only TEXT,
        ledger_pos_usr_id INTEGER
      )
    ''');
  }

  // --- App Settings ---
  Future<void> saveSetting(String key, String value) async {
    final db = await database;
    await db.insert('app_settings', {
      'key': key,
      'value': value,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<String?> getSetting(String key) async {
    final db = await instance.database;
    final List<Map<String, dynamic>> maps = await db.query(
      'app_settings',
      where: 'key = ?',
      whereArgs: [key],
    );
    if (maps.isNotEmpty) return maps.first['value'] as String;
    return null;
  }

  static const _receiptJobPrefix = 'receipt_print_job:';

  Future<Map<String, String>> loadUnconfirmedReceiptJobs() async {
    final db = await database;
    final rows = await db.query(
      'app_settings',
      where: 'key GLOB ?',
      whereArgs: ['$_receiptJobPrefix*'],
    );
    return {
      for (final row in rows)
        (row['key'] as String).substring(_receiptJobPrefix.length):
            row['value'] as String,
    };
  }

  Future<void> saveUnconfirmedReceiptJob(String orderId, String payload) =>
      saveSetting('$_receiptJobPrefix$orderId', payload);

  Future<void> clearUnconfirmedReceiptJob(String orderId) async {
    final db = await database;
    await db.delete(
      'app_settings',
      where: 'key = ?',
      whereArgs: ['$_receiptJobPrefix$orderId'],
    );
  }

  // --- Ledgers (Cash/Bank Accounts) ---
  Future<void> insertLedgers(
    List<Map<String, dynamic>> ledgers,
    String type,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      // Clear existing ledgers of this type before inserting fresh ones
      await txn.delete('ledgers', where: 'type = ?', whereArgs: [type]);
      final batch = txn.batch();
      for (var ledger in ledgers) {
        batch.insert('ledgers', {
          'ledger_id': _toInt(ledger['ledger_id']),
          'ledger_name': ledger['ledger_name'],
          'type': type,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<Map<String, dynamic>>> getLedgers(String type) async {
    final db = await instance.database;
    return await db.query('ledgers', where: 'type = ?', whereArgs: [type]);
  }

  // --- Captains ---
  Future<void> insertCaptains(List<Map<String, dynamic>> captains) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('captains');
      final batch = txn.batch();
      for (var captain in captains) {
        batch.insert('captains', {
          'ledger_id': _toInt(captain['ledger_id']),
          'ledger_name': captain['ledger_name'],
          'ledg_name_only': captain['ledg_name_only'],
          'ledger_pos_usr_id': int.tryParse(
            captain['ledger_pos_usr_id']?.toString() ?? '',
          ),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<Map<String, dynamic>>> getCaptains() async {
    final db = await instance.database;
    return await db.query('captains', orderBy: 'ledger_id ASC');
  }

  Future<void> insertCustomers(List<Map<String, dynamic>> customers) async {
    final db = await database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (var customer in customers) {
        batch.insert('customers', {
          'cust_id': _toInt(customer['cust_id']),
          'ledger_id': _toInt(customer['ledger_id']),
          'name': customer['name'],
          'mobile': customer['mobile'],
          'vat_no': customer['vat_no'],
          'address':
              customer['cust_home_addr'] ??
              customer['dflt_delvry_addr'] ??
              customer['address'],
          'email': customer['email'],
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<void> upsertCustomerByMobile(Map<String, dynamic> customer) async {
    final db = await instance.database;
    final String mobile = customer['mobile']?.toString() ?? "";
    if (mobile.isEmpty) return;

    final List<Map<String, dynamic>> existing = await db.query(
      'customers',
      where: 'mobile = ?',
      whereArgs: [mobile],
      limit: 1,
    );

    if (existing.isEmpty) {
      await db.insert('customers', {
        'name': customer['name'],
        'mobile': mobile,
        'address': customer['address'],
        'vat_no': customer['vat_no'],
        'ledger_id': customer['ledger_id'] ?? 0,
      }, conflictAlgorithm: ConflictAlgorithm.ignore);
    } else {
      await db.update(
        'customers',
        {
          'name': customer['name'],
          'address': customer['address'],
          'vat_no': customer['vat_no'],
          'ledger_id': customer['ledger_id'] ?? existing.first['ledger_id'],
        },
        where: 'mobile = ?',
        whereArgs: [mobile],
      );
    }
  }

  Future<List<Map<String, dynamic>>> getCustomers() async {
    final db = await instance.database;
    return await db.query('customers', orderBy: 'name ASC');
  }

  Future<List<Map<String, dynamic>>> searchCustomers(String query) async {
    final db = await instance.database;
    return await db.query(
      'customers',
      where: 'name LIKE ? OR mobile LIKE ?',
      whereArgs: ['%$query%', '%$query%'],
      orderBy: 'name ASC',
    );
  }

  // --- Payments ---
  Future<void> saveOfflinePayment(
    Map<String, dynamic> payment, {
    required double roundOff,
    required int payType,
  }) async {
    final db = await instance.database;
    await db.transaction((txn) async {
      final id = payment['order_uuid'];
      final rows = await txn.query(
        'orders',
        where: 'uuid = ? OR server_id = ?',
        whereArgs: [id, id],
        orderBy: 'is_synced ASC, local_id ASC',
        limit: 1,
      );
      if (rows.isEmpty) throw StateError('Order $id is missing locally');
      final row = rows.single;
      final uuid = row['uuid'];
      final values = <String, Object?>{
        'status': 'paid',
        'paid_at': payment['created_at'] ?? DateTime.now().toIso8601String(),
        'total_amount': payment['amount'],
        'updated_at': DateTime.now().toIso8601String(),
      };
      final raw = row['payload'];
      if (raw is String && raw.isNotEmpty) {
        final payload = jsonDecode(raw);
        if (payload is Map && payload['sale_items'] is List) {
          payload['tot_disc'] = payment['discount_amount'];
          payload['sales_odr_roundoff'] = roundOff;
          payload['tot_amount'] = payment['amount'];
          payload['sales_odr_total'] = payment['amount'];
          payload['res_status'] = 3;
          payload['sale_pay_type'] = payType;
          values['payload'] = jsonEncode(payload);
          values['is_synced'] = 0;
        }
      }
      await txn.insert('payments', {...payment, 'order_uuid': uuid});
      await txn.update('orders', values, where: 'uuid = ?', whereArgs: [uuid]);
    });
    await _backupCommittedSale();
  }

  Future<List<Map<String, dynamic>>> getUnsyncedPayments() async {
    final db = await instance.database;
    return await db.query(
      'payments',
      where: 'is_synced = ?',
      whereArgs: [0],
      orderBy: 'id ASC',
    );
  }

  Future<void> updatePaymentSyncStatus(int id, int isSynced) async {
    final db = await instance.database;
    await db.update(
      'payments',
      {'is_synced': isSynced},
      where: 'id = ?',
      whereArgs: [id],
    );
  }

  Future<void> insertOrder(
    Map<String, dynamic> order,
    List<Map<String, dynamic>> items,
  ) async {
    final db = await instance.database;
    await db.transaction((txn) async {
      await txn.insert(
        'orders',
        order,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
      final String uuid = order['uuid'];
      await txn.delete(
        'order_items',
        where: 'order_uuid = ?',
        whereArgs: [uuid],
      );
      for (var item in items) {
        await txn.insert(
          'order_items',
          item,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  Future<List<Map<String, dynamic>>> getUnsyncedOrders() async {
    final db = await instance.database;
    return await db.rawQuery('''
    SELECT o.* FROM orders o
    WHERE o.is_synced = 0
    ORDER BY $_lastTouched ASC, o.local_id ASC
  ''');
  }

  Future<int> getUnsyncedOrdersCount() async {
    final db = await instance.database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM orders WHERE is_synced = 0',
    );
    return mobile_sqflite.Sqflite.firstIntValue(result) ?? 0;
  }

  Future<int> getUnsyncedPaymentsCount() async {
    final db = await instance.database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM payments WHERE is_synced = 0',
    );
    return mobile_sqflite.Sqflite.firstIntValue(result) ?? 0;
  }

  Future<int> getDistinctUnsyncedCount() async {
    final db = await instance.database;
    final result = await db.rawQuery('''
      SELECT COUNT(DISTINCT uuid) as count FROM (
        SELECT uuid FROM orders WHERE is_synced = 0
        UNION
        SELECT order_uuid as uuid FROM payments WHERE is_synced = 0
      )
    ''');
    return mobile_sqflite.Sqflite.firstIntValue(result) ?? 0;
  }

  Future<List<Map<String, dynamic>>> getAllLocalOrders() async {
    final db = await instance.database;
    return await db.query('orders', orderBy: 'created_at DESC');
  }

  Future<List<Map<String, Object?>>> paidIdentities(Iterable<String> keys) async {
    final db = await database;
    final values = keys.where((key) => key.isNotEmpty).toSet().toList();
    final result = <Map<String, Object?>>[];
    for (var i = 0; i < values.length; i += 300) {
      final chunk = values.sublist(i, math.min(i + 300, values.length));
      final bind = List.filled(chunk.length, '?').join(',');
      result.addAll(await db.rawQuery("""
        SELECT uuid, server_id, inv_no FROM orders
        WHERE status = 'paid' AND
          (uuid IN ($bind) OR server_id IN ($bind) OR inv_no IN ($bind))
      """, [...chunk, ...chunk, ...chunk]));
    }
    return result;
  }

  static const paidPageSize = 50;
  static const paidLocalTime = "COALESCE(($paidWallTime), "
      "strftime('%Y-%m-%dT%H:%M:%f',$_saleDate,'localtime'))";

  // Index wall-clock timestamps without baking the device's timezone into
  // the database. Zoned timestamps share a separate NULL bucket.
  static const _saleDate = "COALESCE(NULLIF(paid_at, ''), created_at)";
  static const paidWallTime = """
    CASE WHEN upper(substr($_saleDate,-1)) = 'Z'
      OR instr(substr($_saleDate,12), '+') > 0
      OR instr(substr($_saleDate,12), '-') > 0 THEN NULL
    ELSE replace(substr($_saleDate,1,19),' ','T') || '.' ||
      substr(substr($_saleDate,21,6) || '000000',1,6) END
  """;

  Future<List<Map<String, dynamic>>> paidPage({
    required DateTime start,
    required DateTime end,
    String search = '',
    String? beforeTime,
    int? beforeId,
  }) async {
    final db = await database;
    final query = search.trim().toLowerCase();
    final args = <Object?>[];
    String segment(String time, String predicate) {
      args.addAll([
        start.toIso8601String().padRight(26, '0'),
        end.toIso8601String().padRight(26, '0'),
        if (beforeTime != null) ...[beforeTime, beforeId],
        if (query.isNotEmpty) query,
      ]);
      return """
        SELECT local_id, $time AS paid_time FROM orders INDEXED BY orders_settled_time_idx
        WHERE status = 'paid' AND $predicate
          AND ($time) >= ? AND ($time) < ?
          ${beforeTime == null ? '' : 'AND (($time), local_id) < (?, ?)'}
          ${query.isEmpty ? '' : '''
          AND instr(lower(coalesce(inv_no,'') || ' ' || coalesce(branch_inv,'') ||
            ' ' || coalesce(server_id,uuid,'') || ' ' || coalesce(customer_name,'') ||
            ' ' || coalesce(payload,'')), ?) > 0'''}
        ORDER BY paid_time DESC, local_id DESC LIMIT $paidPageSize
      """;
    }

    final local = segment(paidWallTime, '1');
    final zoned = segment(
      "strftime('%Y-%m-%dT%H:%M:%f',$_saleDate,'localtime') || '000'",
      '($paidWallTime) IS NULL',
    );
    return db.rawQuery("""
      WITH local_rows AS ($local), zoned_rows AS ($zoned), page AS (
        SELECT * FROM local_rows UNION ALL SELECT * FROM zoned_rows
        ORDER BY paid_time DESC, local_id DESC LIMIT $paidPageSize
      )
      SELECT o.*, page.paid_time FROM page JOIN orders o USING(local_id)
      ORDER BY page.paid_time DESC, page.local_id DESC
    """, args);
  }

  Future<List<Map<String, dynamic>>> getOrdersByStatus(
    List<String> statuses,
  ) async {
    final db = await instance.database;
    final String statusPlaceholder = List.filled(
      statuses.length,
      '?',
    ).join(',');
    return await db.rawQuery(
      'SELECT * FROM orders WHERE status IN ($statusPlaceholder) ORDER BY created_at DESC',
      statuses,
    );
  }

  Future<List<Map<String, dynamic>>> getOrderItemsByUuid(String uuid) async {
    final db = await instance.database;
    return await db.query(
      'order_items',
      where: 'order_uuid = ?',
      whereArgs: [uuid],
    );
  }

  Future<List<Map<String, dynamic>>> getOrdersPendingHubSync() async {
    final db = await instance.database;
    return await db.rawQuery('''
    SELECT o.* FROM orders o
    WHERE o.hub_synced = 0
    ORDER BY $_lastTouched ASC, o.local_id ASC
  ''');
  }

  Future<void> markOrderHubSynced(String uuid) async {
    final db = await instance.database;
    await db.update(
      'orders',
      {'hub_synced': 1},
      where: 'uuid = ?',
      whereArgs: [uuid],
    );
  }

  Future<int> updateOrderStatusByServerId(
    String serverId,
    String status, {
    int? isSynced,
    double? total,
    double? tax,
    String? payload,
    String? invNo,
    String? branchInv,
  }) async {
    final db = await instance.database;
    final Map<String, dynamic> values = {'status': status};
    if (isSynced != null) values['is_synced'] = isSynced;
    if (total != null) values['total_amount'] = total;
    if (tax != null) values['total_tax'] = tax;
    if (payload != null) values['payload'] = payload;
    if (invNo != null) values['inv_no'] = invNo;
    if (branchInv != null && branchInv.trim().isNotEmpty)
      values['branch_inv'] = branchInv;

    int count = await db.update(
      'orders',
      values,
      where: 'server_id = ?',
      whereArgs: [serverId],
    );
    if (count == 0) {
      count = await db.update(
        'orders',
        values,
        where: 'uuid = ?',
        whereArgs: [serverId],
      );
    }
    return count;
  }

  Future<void> cacheConfirmedSettlement({
    required String originalId,
    required String serverId,
    required Map<String, dynamic> preview,
    required String createdAt,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'orders',
        where: 'uuid IN (?, ?) OR server_id IN (?, ?)',
        whereArgs: [originalId, serverId, originalId, serverId],
      );
      final invNo = preview['sales_odr_inv_no']?.toString() ?? '';
      final branchInv = (preview['sales_odr_sales_branch_inv'] ??
              preview['sales_odr_branch_inv'] ??
              preview['sales_branch_inv'])
          ?.toString();
      final values = <String, Object?>{
        'server_id': serverId,
        if (invNo.isNotEmpty) 'inv_no': invNo,
        if (branchInv != null && branchInv.isNotEmpty) 'branch_inv': branchInv,
        'order_type_id': _toInt(preview['sales_odr_order_type']),
        'table_id': preview['sales_odr_table_id']?.toString(),
        'customer_name': (preview['sq_cust_name'] ??
                preview['sales_odr_table_name'] ??
                preview['customer_name'] ??
                preview['ledger_name'])
            ?.toString(),
        'total_amount': _toDouble(preview['sales_odr_total']),
        'total_tax': _toDouble(preview['sales_odr_tax']),
        'status': 'paid',
        'is_synced': 1,
        'hub_synced': 1,
        if (rows.isEmpty) 'created_at': createdAt,
        'paid_at': DateTime.now().toIso8601String(),
        'updated_at': DateTime.now().toIso8601String(),
        'payload': jsonEncode(preview),
      };

      if (rows.isEmpty) {
        await txn.insert('orders', {...values, 'uuid': serverId});
      } else {
        for (final row in rows) {
          await txn.update(
            'orders',
            values,
            where: 'uuid = ?',
            whereArgs: [row['uuid']],
          );
          await txn.update(
            'payments',
            {'is_synced': 1},
            where: 'order_uuid = ? AND is_synced = 0',
            whereArgs: [row['uuid']],
          );
        }
      }
    });
  }

  // A local payment can still be queued after the order itself was uploaded.
  // Recheck at write time because a payment may arrive during a cloud request.
  static const _canRefreshOrder = '''
    is_synced = 1 AND hub_synced = 1 AND NOT EXISTS (
      SELECT 1 FROM payments p
      WHERE p.order_uuid IN (orders.uuid, orders.server_id)
        AND p.is_synced IS NOT 1
    )
  ''';

  Future<List<Map<String, dynamic>>> ordersForDetailDownload({
    required bool activeOnly,
  }) async {
    final db = await database;
    final filter = activeOnly
        ? "status NOT IN ('paid', 'cancelled')"
        : "(payload IS NULL OR payload NOT LIKE '%sales_order_sub%')";
    return db.query(
      'orders',
      where: '($_canRefreshOrder) AND $filter',
      limit: activeOnly ? null : 200,
      orderBy: activeOnly ? 'created_at DESC' : null,
    );
  }

  Future<void> cacheServerOrders(
    List<dynamic> serverOrders, {
    bool isSold = false,
  }) async {
    final db = await instance.database;
    await db.transaction((txn) async {
      for (var json in serverOrders) {
        final serverId = (json['sales_odr_id'] ?? '').toString();
        if (serverId.isEmpty) continue;
        final invNo = (json['sales_odr_inv_no'] ?? '').toString();
        final branchInv =
            (json['sales_odr_branch_inv'] ??
                    json['sales_branch_inv'] ??
                    json['sales_odr_sales_branch_inv'] ??
                    '')
                .toString();

        int posStatus =
            (json['sales_odr_pos_status'] as num? ??
                    json['res_status'] as num? ??
                    (isSold ? 3 : 1))
                .toInt();
        String status = 'pending';
        if (posStatus == 0) status = 'draft';
        if (posStatus == 2) status = 'billed';
        if (posStatus == 3) status = 'paid';
        if (posStatus == 4) status = 'cancelled';

        final rawTotal =
            json['sales_odr_total'] ??
            json['tot_amount'] ??
            json['total_amount'] ??
            json['sq_total'];

        final values = {
          'server_id': serverId,
          'inv_no': invNo,
          if (branchInv.isNotEmpty) 'branch_inv': branchInv,
          'order_type_id': (json['sales_odr_order_type'] as num? ?? 0).toInt(),
          'table_id': (json['sales_odr_table_id'] ?? 0).toString(),
          'customer_name':
              json['sales_odr_table_name']?.toString() ??
              json['ledger_name']?.toString() ??
              'N/A',
          if (rawTotal != null) 'total_amount': _toDouble(rawTotal),
          'total_tax': _toDouble(
            json['sales_odr_tax'] ?? json['tot_tax'] ?? json['total_tax'],
          ),
          'status': status,
          'is_synced': 1,
          'payload': jsonEncode(json),
        };

        final existing = await txn.query(
          'orders',
          columns: ['uuid', 'is_synced', 'hub_synced', 'payload', 'total_amount', 'status'],
          where: "server_id = ? OR uuid = ? OR (inv_no = ? AND inv_no != '')",
          whereArgs: [serverId, serverId, invNo],
          limit: 1,
        );

        if (existing.isNotEmpty) {
          final row = existing.first;
          if (row['is_synced'] != 1 || row['hub_synced'] == 0) continue;
          if (row['status'] == 'paid' && status != 'paid' &&
              status != 'cancelled') {
            continue;
          }

          final oldPayload = row['payload'] as String? ?? '';
          final hasDetail = oldPayload.contains('"sales_order_sub"') ||
              oldPayload.contains('"sale_items"');
          final sameTotal = rawTotal == null ||
              (_toDouble(row['total_amount']) - _toDouble(rawTotal)).abs() < 1.0;

          final toWrite = Map<String, dynamic>.of(values);
          final incomingHasDetail = json['sales_order_sub'] is List ||
              json['sale_items'] is List;
          if (hasDetail && sameTotal && !incomingHasDetail) {
            toWrite.remove('payload');
            final captainName = json['agent_name']?.toString().trim() ?? '';
            final captainId = json['sale_agent'];
            if (captainName.isNotEmpty || captainId != null) {
              try {
                final stored = jsonDecode(oldPayload);
                if (stored is Map) {
                  toWrite['payload'] = jsonEncode({
                    ...stored,
                    if (captainName.isNotEmpty) 'agent_name': captainName,
                    if (captainId != null) 'sale_agent': captainId,
                  });
                }
              } on FormatException {
                toWrite['payload'] = values['payload'];
              }
            }
          }

          await txn.update(
            'orders',
            toWrite,
            where: 'uuid = ? AND $_canRefreshOrder',
            whereArgs: [row['uuid']],
          );
        } else {
          await txn.insert('orders', {
            ...values,
            'uuid': serverId,
            'created_at':
                DateTime.tryParse(
                  json['sales_odr_datetime'] ?? '',
                )?.toIso8601String() ??
                DateTime.now().toIso8601String(),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
      }
    });
  }

  Future<Map<String, dynamic>> getUnsyncedOrderSummary() async {
    final db = await instance.database;
    final r = await db.rawQuery(
      "SELECT COUNT(*) AS c, MIN(created_at) AS oldest FROM orders WHERE is_synced = 0",
    );
    return {
      'count': (r.first['c'] as int?) ?? 0,
      'oldest': DateTime.tryParse(r.first['oldest']?.toString() ?? ''),
    };
  }

  /// Remove synced, still-open orders that the server no longer lists (paid or cancelled elsewhere).
  Future<void> pruneSyncedActiveOrders(Set<String> liveServerIds) async {
    final db = await instance.database;
    await db.transaction((txn) async {
      final rows = await txn.query(
        'orders',
        columns: ['uuid', 'server_id'],
        where: """
          $_canRefreshOrder AND status NOT IN ('paid','cancelled')
        """,
      );
      for (final row in rows) {
        final serverId = row['server_id']?.toString() ?? '';
        if (serverId.isEmpty || liveServerIds.contains(serverId)) continue;
        final uuid = row['uuid'];
        await txn.delete('order_items', where: 'order_uuid = ?', whereArgs: [uuid]);
        await txn.delete('payments', where: 'order_uuid = ?', whereArgs: [uuid]);
        await txn.delete('orders', where: 'uuid = ?', whereArgs: [uuid]);
      }
    });
  }

  /// A response for an older upload must leave a newer local edit pending.
  Future<void> clearPaidEditAttempt(String uuid) async {
    final db = await database;
    await db.delete('app_settings', where: 'key = ?', whereArgs: ['paid_edit_attempt_$uuid']);
  }

  Future<bool> acknowledgeOrderUpload(
    Map<String, dynamic> uploaded, {
    required String serverId,
    String? invNo,
    String? branchInv,
    bool includesPayment = false,
  }) async {
    final db = await instance.database;
    return db.transaction((txn) async {
      final uuid = uploaded['uuid'];
      final identity = <String, Object?>{
        'server_id': serverId,
        if (invNo != null && invNo.isNotEmpty) 'inv_no': invNo,
      };
      // sqflite rejects null bind arguments on some platforms. Keep the
      // snapshot comparison null-safe without converting null to an empty value.
      String matches(String column) =>
          uploaded[column] == null ? '$column IS NULL' : '$column IS ?';
      final changed = await txn.update(
        'orders',
        {
          ...identity,
          'is_synced': 1,
          if (branchInv != null && branchInv.isNotEmpty) 'branch_inv': branchInv,
        },
        where: 'uuid = ? AND local_id = ? AND is_synced = 0 '
            "AND ${matches('payload')} AND ${matches('updated_at')} AND ${matches('status')}",
        whereArgs: [
          uuid, uploaded['local_id'],
          for (final column in ['payload', 'updated_at', 'status'])
            if (uploaded[column] != null) uploaded[column],
        ],
      );
      if (changed == 0) {
        // Retain the assigned IDs so the newer edit updates the same live order.
        await txn.update(
          'orders',
          identity,
          where: 'uuid = ? AND local_id = ? AND is_synced = 0 '
              "AND ${matches('server_id')}",
          whereArgs: [
            uuid, uploaded['local_id'],
            if (uploaded['server_id'] != null) uploaded['server_id'],
          ],
        );
      } else if (includesPayment) {
        await txn.delete('app_settings', where: 'key = ?',
            whereArgs: ['paid_edit_attempt_$uuid']);
        await txn.update(
          'payments',
          {'is_synced': 1},
          where: 'is_synced = 0 AND order_uuid IN (?, ?)',
          whereArgs: [uuid, serverId],
        );
      }
      return changed != 0;
    });
  }

  Future<int> updateOrderStatusByUuid(
    String uuid,
    String status, {
    int? isSynced,
    String? serverId,
    String? invNo,
    String? branchInv,
    String? payload,
    double? total,
    double? tax,
    bool refreshingCache = false,
  }) async {
    final db = await instance.database;
    final paidGuard = status == 'paid' || status == 'cancelled'
        ? ''
        : " AND COALESCE(status, '') != 'paid'";
    final cacheGuard = refreshingCache
        ? '$paidGuard AND $_canRefreshOrder'
        : '';
    final Map<String, dynamic> values = {'status': status};
    if (isSynced != null) values['is_synced'] = isSynced;
    if (serverId != null) values['server_id'] = serverId;
    if (invNo != null) values['inv_no'] = invNo;
    if (branchInv != null && branchInv.trim().isNotEmpty)
      values['branch_inv'] = branchInv;
    if (payload != null) values['payload'] = payload;
    if (total != null) values['total_amount'] = total;
    if (tax != null) values['total_tax'] = tax;
    int count = await db.update(
      'orders',
      values,
      where: 'uuid = ?$cacheGuard',
      whereArgs: [uuid],
    );
    if (count == 0) {
      count = await db.update(
        'orders',
        values,
        where: 'server_id = ?$cacheGuard',
        whereArgs: [uuid],
      );
    }
    return count;
  }

  /// Inserts a host order once and commits its items and sequence together.
  Future<({Map<String, Object?> order, bool created})> createHostOrder(
    Map<String, dynamic> order,
    List<Map<String, dynamic>> items, {
    Future<void> Function(Transaction)? validate,
  }) async {
    final db = await database;
    final result = await db.transaction((txn) async {
      final uuid = order['uuid'] as String;
      await _checkHeldOrderCancellation(txn, uuid, order['server_id']);
      final existing = await txn.query(
        'orders',
        where: 'uuid = ?',
        whereArgs: [uuid],
        limit: 1,
      );
      if (existing.isNotEmpty) {
        return (order: Map<String, Object?>.of(existing.single), created: false);
      }

      await validate?.call(txn);
      final saved = <String, Object?>{
        ...order,
        'updated_at': order['created_at'],
        'offline_seq': await _getNextOfflineSeq(txn),
      };
      await txn.insert('orders', saved);
      await _insertOrderItems(txn, uuid, items);
      return (order: saved, created: true);
    });
    if (result.created) await _backupCommittedSale();
    return result;
  }

  Future<void> _insertOrderItems(
    Transaction txn,
    String uuid,
    List<Map<String, dynamic>> items,
  ) async {
    if (items.isEmpty) return;
    final batch = txn.batch();
    for (final item in items) {
      batch.insert('order_items', {...item, 'order_uuid': uuid});
    }
    await batch.commit(noResult: true);
  }

  Future<void> saveOrderOffline(
    Map<String, dynamic> orderValues,
    List<Map<String, dynamic>> itemValues, {
    String? existingUuid,
    Future<void> Function(Transaction)? validate,
  }) async {
    final db = await instance.database;
    await db.transaction((txn) async {
      final String id = (orderValues['server_id'] ?? orderValues['uuid'])
          .toString();
      await _checkHeldOrderCancellation(txn, id, orderValues['uuid']);
      await validate?.call(txn);
      final nowIso = DateTime.now().toIso8601String();

      // Prefer the exact UUID checked by the host. Older callers may use a server ID.
      final List<Map<String, dynamic>> existing = await txn.query(
        'orders',
        columns: ['uuid'],
        where: existingUuid == null ? 'uuid = ? OR server_id = ?' : 'uuid = ?',
        whereArgs: existingUuid == null ? [id, id] : [existingUuid],
        limit: 1,
      );

      String targetUuid;
      if (existing.isNotEmpty) {
        targetUuid = existing.first['uuid'];
        orderValues['uuid'] = targetUuid;
        orderValues.remove('created_at');
        if (orderValues['status'] == 'paid') orderValues['paid_at'] = nowIso;
        orderValues['updated_at'] =
            nowIso; // every edit/settle moves it to "latest"
        await txn.update(
          'orders',
          orderValues,
          where: 'uuid = ?',
          whereArgs: [targetUuid],
        );
      } else {
        if (existingUuid != null) throw StateError('Order no longer exists');
        targetUuid = orderValues['uuid'] ?? id;
        orderValues['uuid'] = targetUuid;
        orderValues['updated_at'] ??= orderValues['created_at'] ?? nowIso;
        await txn.insert(
          'orders',
          orderValues,
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }

      // Sync items table
      await txn.delete(
        'order_items',
        where: 'order_uuid = ?',
        whereArgs: [targetUuid],
      );
      await _insertOrderItems(txn, targetUuid, itemValues);
    });
    await _backupCommittedSale();
  }

  static const _heldOrderCancellationPrefix = 'held_order_cancelled:';

  Future<void> _checkHeldOrderCancellation(
    Transaction txn,
    String id,
    Object? alias,
  ) async {
    final cancelled = await txn.query(
      'app_settings',
      columns: ['key'],
      where: 'key IN (?, ?)',
      whereArgs: [
        '$_heldOrderCancellationPrefix$id',
        '$_heldOrderCancellationPrefix${alias ?? id}',
      ],
      limit: 1,
    );
    if (cancelled.isNotEmpty) {
      throw StateError('This held order was already cancelled');
    }
  }

  Future<String?> deleteHeldOrder(String id) =>
      deleteHubOrder(id, expectedStatus: 'draft');

  Future<String?> deleteHubOrder(
    String id, {
    required String expectedStatus,
    String? expectedRevision,
    Future<bool> Function(String invoice)? cancelLive,
  }) async {
    final db = await database;
    Future<Map<String, Object?>?> checkOrder(Transaction txn) async {
      final rows = await txn.query(
        'orders',
        columns: ['uuid', 'status', 'server_id', 'inv_no', 'created_at', 'updated_at'],
        where: 'uuid = ? OR server_id = ?',
        whereArgs: [id, id],
      );
      if (rows.isEmpty) {
        final cancelled = await txn.query(
          'app_settings',
          columns: ['key'],
          where: 'key = ?',
          whereArgs: ['$_heldOrderCancellationPrefix$id'],
        );
        if (cancelled.isNotEmpty) return null;
        throw StateError('Order not found on the host');
      }
      if (rows.length != 1 ||
          !const {'draft', 'pending', 'billed'}.contains(expectedStatus) ||
          rows.single['status'] != expectedStatus) {
        throw StateError('Order status changed. Refresh Orders before cancelling.');
      }
      final row = rows.single;
      final revision = (row['updated_at'] ?? row['created_at'])?.toString();
      if (expectedRevision != null && expectedRevision != revision) {
        throw StateError('Order changed. Refresh Orders before cancelling.');
      }
      final uuid = row['uuid'] as String;
      final holds = await txn.query(
        'app_settings',
        columns: ['key'],
        where: 'key = ?',
        whereArgs: ['$_recoveryHoldPrefix$uuid'],
      );
      final payments = await txn.query(
        'payments',
        columns: ['order_uuid'],
        where: 'order_uuid IN (?, ?)',
        whereArgs: [uuid, row['server_id'] ?? uuid],
        limit: 1,
      );
      if (holds.isNotEmpty || payments.isNotEmpty) {
        throw StateError('This order needs review on the hub before cancellation');
      }
      return row;
    }

    final original = await db.transaction(checkOrder);
    if (original == null) return null;
    final invoice = original['inv_no']?.toString() ?? '';
    if ((int.tryParse(invoice) ?? 0) > 0 &&
        (cancelLive == null || !await cancelLive(invoice))) {
      throw StateError('Live cancellation was not confirmed');
    }

    final deletedUuid = await db.transaction((txn) async {
      final row = await checkOrder(txn);
      if (row == null) return null;
      if (original.keys.any((key) => original[key] != row[key])) {
        throw StateError('Order changed during cancellation');
      }
      final uuid = row['uuid'] as String;
      // Keep retries of an earlier create or edit from recreating the order.
      final serverId = row['server_id']?.toString();
      final orderIds = {uuid, if (serverId != null && serverId.isNotEmpty) serverId};
      for (final orderId in orderIds) {
        await txn.insert('app_settings', {
          'key': '$_heldOrderCancellationPrefix$orderId',
          'value': uuid,
        });
      }
      await _removeCachedTableOrders(txn, orderIds, {invoice});
      await txn.delete('order_items', where: 'order_uuid = ?', whereArgs: [uuid]);
      await txn.delete('orders', where: 'uuid = ?', whereArgs: [uuid]);
      return uuid;
    });
    if (deletedUuid != null) await _backupCommittedSale();
    return deletedUuid;
  }

  Future<void> deleteOrder(String id, {String? invNo}) async {
    final db = await instance.database;
    await db.transaction((txn) async {
      final where = invNo == null
          ? 'uuid = ? OR server_id = ?'
          : 'uuid = ? OR server_id = ? OR inv_no = ?';
      final whereArgs = [id, id, if (invNo != null) invNo];
      final rows = await txn.query(
        'orders',
        columns: ['uuid', 'server_id', 'inv_no'],
        where: where,
        whereArgs: whereArgs,
      );

      final orderIds = {id};
      final invoices = {if (invNo != null) invNo};
      for (final row in rows) {
        orderIds.addAll([row['uuid']?.toString() ?? '', row['server_id']?.toString() ?? '']);
        invoices.add(row['inv_no']?.toString() ?? '');
        final uuid = row['uuid'];
        await txn.delete(
          'order_items',
          where: 'order_uuid = ?',
          whereArgs: [uuid],
        );
        await txn.delete(
          'payments',
          where: 'order_uuid = ?',
          whereArgs: [uuid],
        );
      }

      await _removeCachedTableOrders(txn, orderIds, invoices);
      await txn.delete('orders', where: where, whereArgs: whereArgs);
    });
  }

  Future<void> _removeCachedTableOrders(
    Transaction txn,
    Set<String> orderIds,
    Set<String> invoices,
  ) async {
    orderIds.removeAll({'', '0'});
    invoices.removeAll({'', '0', 'LOCAL', 'OFFLINE'});
    if (orderIds.isEmpty && invoices.isEmpty) return;

    final tables = await txn.query('pos_tables');
    for (final table in tables) {
      final cached = table['processing_table'] as String?;
      if (cached == null || cached.isEmpty) continue;

      final Object? decoded;
      try {
        decoded = jsonDecode(cached);
      } on FormatException {
        continue;
      }
      if (decoded is! List) continue;

      var releasedSeats = 0;
      final remaining = decoded.where((row) {
        if (row is! Map) return true;
        final matchesId = ['sales_odr_id', 'sq_id', 'local_uuid', 'uuid']
            .any((key) => orderIds.contains(row[key]?.toString()));
        final invoice = row['sales_odr_inv_no'] ?? row['sq_inv_no'];
        if (!matchesId && !invoices.contains(invoice?.toString())) return true;
        releasedSeats += _toInt(row['sales_odr_no_seats'] ?? row['no_seats']);
        return false;
      }).toList();
      if (remaining.length == decoded.length) continue;

      final capacity = _toInt(table['chair_count']);
      final available = _toInt(table['available_seat_count']);
      await txn.update(
        'pos_tables',
        {
          'processing_table': jsonEncode(remaining),
          if (capacity > 0)
            'available_seat_count': (available + releasedSeats).clamp(0, capacity),
        },
        where: 'id = ?',
        whereArgs: [table['id']],
      );
    }
  }

  Future<void> markOrderSyncStatus(String id, int isSynced) async {
    final db = await instance.database;
    await db.update(
      'orders',
      {'is_synced': isSynced},
      where: 'uuid = ?',
      whereArgs: [id, id],
    );
  }

  Future<void> markItemAsPrinted(int itemId) async {
    final db = await instance.database;
    await db.update(
      'order_items',
      {'is_printed': 1},
      where: 'id = ?',
      whereArgs: [itemId],
    );
  }

  // --- Printers ---
  Future<List<Map<String, dynamic>>> getAllTokenPrinterAssignments() async {
    final db = await instance.database;
    return await db.query('token_printer_assignments');
  }

  Future<List<Map<String, dynamic>>> getAllCategoryPrinters() async {
    final db = await instance.database;
    return await db.query('category_printers');
  }

  Future<void> saveTokenPrinterAssignment(
    int tokenPrinterId,
    String address,
    String name,
    String type,
  ) async {
    final db = await instance.database;
    await db.insert('token_printer_assignments', {
      'token_printer_id': tokenPrinterId,
      'printer_address': address,
      'printer_name': name,
      'printer_type': type,
    }, conflictAlgorithm: ConflictAlgorithm.replace);
  }

  Future<void> deleteTokenPrinterAssignment(int tokenPrinterId) async {
    final db = await instance.database;
    await db.delete(
      'token_printer_assignments',
      where: 'token_printer_id = ?',
      whereArgs: [tokenPrinterId],
    );
  }

  Future<List<Map<String, dynamic>>> getActiveLocalOrders() async {
    final db = await instance.database;
    return await db.query(
      'orders',
      where: 'status NOT IN (?, ?)',
      whereArgs: ['paid', 'cancelled'],
      orderBy: 'created_at DESC',
    );
  }

  Future<int> _maxUsedSeq(
    DatabaseExecutor ex,
    RegExp re, {
    bool includeReserved = false,
  }) async {
    int max = 0;

    final rows = await ex.rawQuery(
      "SELECT branch_inv AS v FROM orders WHERE branch_inv IS NOT NULL AND branch_inv != ''",
    );
    for (final r in rows) {
      final m = re.firstMatch(r['v'].toString());
      if (m != null) {
        final n = int.parse(m.group(1)!);
        if (n > max) max = n;
      }
    }

    if (includeReserved) {
      final res = await ex.rawQuery(
        "SELECT value AS v FROM app_settings WHERE key LIKE 'reserved_inv_%'",
      );
      for (final r in res) {
        final m = re.firstMatch(r['v'].toString());
        if (m != null) {
          final n = int.parse(m.group(1)!);
          if (n > max) max = n;
        }
      }
    }
    return max;
  }

  Future<int> getPendingSyncTotal({bool usesHub = false}) async {
    return _countPendingSales(await database, usesHub: usesHub);
  }

  Future<int> clearUserData({
    required bool usesHub,
    bool keepPendingSales = false,
    bool clearBranch = false,
    String? branchScope,
    int? confirmedDiscardCount,
  }) async {
    final db = await database;
    return db.transaction((txn) async {
      final pending = await _countPendingSales(txn, usesHub: usesHub);
      final discardPending = pending > 0 && pending == confirmedDiscardCount;
      if (pending > 0 && !discardPending && (clearBranch || !keepPendingSales)) {
        return pending;
      }
      final preservePending = pending > 0 && !discardPending;

      final tables = await txn.query(
        'sqlite_master',
        columns: ['name'],
        where: 'type = ?',
        whereArgs: ['table'],
      );
      final retainCatalog = !clearBranch && branchScope != null &&
          (await txn.query('app_settings', where: 'key = ? AND value = ?',
              whereArgs: [branchCatalogKey, branchScope])).isNotEmpty;
      const printerTables = {'token_printer_assignments', 'category_printers'};
      const salesTables = ['order_items', 'payments', 'orders'];
      if (!preservePending) {
        for (final table in salesTables) {
          await txn.delete(table);
        }
      }
      for (final row in tables) {
        final name = row['name'] as String;
        if (name.startsWith('sqlite_') || name == 'android_metadata') continue;
        if (salesTables.contains(name) ||
            (retainCatalog && _branchTables.contains(name)) ||
            (!clearBranch && printerTables.contains(name))) {
          continue;
        }
        if (name == 'app_settings') {
          final retainedKeys = [
            if (!clearBranch) ...[
              'receipt_printer_*', 'receipt_paper_width', '$productSyncCheckpointPrefix*',
            ],
            if (retainCatalog) ...[branchCatalogKey, branchWorkspaceKey, 'vat_type', 'catalog_revision'],
            'local_inv_seq_*',
            'local_so_seq_*',
            if (preservePending) ...['sync_step1_*', 'reserved_inv_*', 'paid_edit_attempt_*'],
          ];
          await txn.delete(
            name,
            where: List.filled(retainedKeys.length, 'key NOT GLOB ?').join(' AND '),
            whereArgs: retainedKeys,
          );
        } else {
          await txn.delete(name);
        }
      }
      return preservePending ? pending : 0;
    });
  }

  Future<int> _countPendingSales(
    DatabaseExecutor db, {
    required bool usesHub,
  }) async {
    final orderFilter = usesHub
        ? 'hub_synced = 0'
        : 'is_synced = 0 OR hub_synced = 0';
    final o = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM orders WHERE $orderFilter',
    );
    final p = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM payments WHERE is_synced = 0',
    );
    return (mobile_sqflite.Sqflite.firstIntValue(o) ?? 0) + (mobile_sqflite.Sqflite.firstIntValue(p) ?? 0);
  }

  Future<String> generateLocalInvoiceNumber(String branchCode) async {
    final db = await instance.database;
    final box = GetStorage();
    return await db.transaction((txn) async {
      final key = 'local_inv_seq_$branchCode';
      final rows = await txn.query(
        'app_settings',
        where: 'key = ?',
        whereArgs: [key],
      );
      int current = rows.isNotEmpty
          ? (int.tryParse(rows.first['value'].toString()) ?? 0)
          : 0;

      current = math.max(current, box.read<int>(key) ?? 0); // backup copy

      final re = RegExp('^M-${RegExp.escape(branchCode)}(\\d+)\$');
      current = math.max(
        current,
        await _maxUsedSeq(txn, re, includeReserved: true),
      );

      final next = current + 1;
      await txn.insert('app_settings', {
        'key': key,
        'value': next.toString(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await box.write(key, next);
      return 'M-$branchCode${next.toString().padLeft(4, '0')}';
    });
  }

  Future<String> generateLocalSoNumber(String branchCode) async {
    final db = await instance.database;
    final box = GetStorage();
    return await db.transaction((txn) async {
      final b = branchCode.toLowerCase(); // "MPM" and "mpm" share one counter
      final key = 'local_so_seq_$b';
      final rows = await txn.query(
        'app_settings',
        where: 'key = ?',
        whereArgs: [key],
      );
      final fromDb = rows.isNotEmpty
          ? (int.tryParse(rows.first['value'].toString()) ?? 0)
          : 0;
      final fromBox = box.read<int>(key) ?? 0;

      final re = RegExp(
        '^M-${RegExp.escape(branchCode)}/SO/(\\d+)\$',
        caseSensitive: false,
      );
      final fromOrders = await _maxUsedSeq(txn, re);

      final current = math.max(fromDb, math.max(fromBox, fromOrders));
      debugPrint(
        '[SO-SEQ] branch="$branchCode" db=$fromDb box=$fromBox orders=$fromOrders',
      );

      final next = current + 1;
      await txn.insert('app_settings', {
        'key': key,
        'value': next.toString(),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      await box.write(key, next);
      return 'M-$branchCode/SO/${next.toString().padLeft(4, '0')}';
    });
  }

  // --- Master Data ---
  Future<void> insertCategories(
    List<Map<String, dynamic>> categories, {
    bool replaceAll = false,
  }) async {
    final db = await database;
    final batch = db.batch();
    if (replaceAll) batch.delete('categories');
    for (var cat in categories) {
      batch.insert(
        'categories',
        cat,
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getCategories() async {
    final db = await database;
    return await db.query('categories', orderBy: 'sort_order ASC');
  }

  Future<void> insertProducts(
    List<Map<String, dynamic>> products, {
    bool insertMissing = false,
  }) async {
    final db = await database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (var prod in products) {
        batch.insert(
          'products',
          prod,
          conflictAlgorithm: insertMissing
              ? ConflictAlgorithm.ignore
              : ConflictAlgorithm.replace,
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// Reconcile product IDs with an unfiltered, successful local host snapshot.
  /// Keep other price-group rows for products that are still on the host.
  Future<void> reconcileHubProducts(
    List<Map<String, dynamic>> products, {
    required bool Function() isCurrent,
    int? requestedPriceGroup,
  }) async {
    final hostIds = <String>{};
    for (final product in products) {
      final id = product['id']?.toString();
      if (id == null || id.trim().isEmpty) {
        throw const FormatException('Local host catalog contains a product without an ID.');
      }
      hostIds.add(id);
    }

    final db = await database;
    await db.transaction((txn) async {
      if (!isCurrent()) return;
      final localProducts = await txn.query('products', columns: ['id'], distinct: true);
      if (!isCurrent()) return;
      final batch = txn.batch();
      // Remove obsolete overrides when the host now returns a fallback price.
      if (requestedPriceGroup != null) {
        batch.delete(
          'products',
          where: 'price_group_id = ?',
          whereArgs: [requestedPriceGroup],
        );
      }
      for (final row in localProducts) {
        final id = row['id'];
        if (id == null || !hostIds.contains(id.toString())) {
          batch.delete('products', where: 'id IS ?', whereArgs: [id]);
        }
      }
      for (final product in products) {
        batch.insert('products', product, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<Map<String, dynamic>>> getProducts({
    String? categoryId,
    int priceGroupId = 0,
  }) async {
    final db = await instance.database;

    // Fallback order: Requested price_group_id -> Default group (0) -> Any available price_group_id
    String query = '''
      SELECT p.*, c.token_printer_id as cat_token_printer
      FROM (
        SELECT * FROM products WHERE price_group_id = ?
        UNION ALL
        SELECT * FROM products p1 WHERE price_group_id = 0 
        AND NOT EXISTS (SELECT 1 FROM products p2 WHERE p2.id = p1.id AND p2.price_group_id = ?)
        UNION ALL
        SELECT * FROM products p3 WHERE NOT EXISTS (SELECT 1 FROM products p4 WHERE p4.id = p3.id AND (p4.price_group_id = ? OR p4.price_group_id = 0))
      ) p
      LEFT JOIN categories c ON p.category_id = c.id
      WHERE 1=1
    ''';

    List<dynamic> args = [priceGroupId, priceGroupId, priceGroupId];

    if (categoryId != null && categoryId.isNotEmpty) {
      query += " AND p.category_id = ?";
      args.add(categoryId.trim());
    }
    query += " GROUP BY p.id ORDER BY p.sort_order ASC";

    final results = await db.rawQuery(query, args);
    log("DB_HELPER: getProducts(catId: $categoryId, pgId: $priceGroupId) -> fetched ${results.length} items");
    return results;
  }

  Future<Map<String, dynamic>?> getProductById(
    String productId, {
    int priceGroupId = 0,
  }) async {
    final db = await instance.database;
    final query = '''
      SELECT p.*, c.token_printer_id as cat_token_printer
      FROM (
        SELECT * FROM products WHERE id = ? AND price_group_id = ?
        UNION ALL
        SELECT * FROM products p1 WHERE id = ? AND price_group_id = 0 
        AND NOT EXISTS (SELECT 1 FROM products p2 WHERE p2.id = p1.id AND p2.price_group_id = ?)
        UNION ALL
        SELECT * FROM products p3 WHERE id = ? AND NOT EXISTS (SELECT 1 FROM products p4 WHERE p4.id = p3.id AND (p4.price_group_id = ? OR p4.price_group_id = 0))
      ) p
      LEFT JOIN categories c ON p.category_id = c.id
      LIMIT 1
    ''';
    final rows = await db.rawQuery(query, [
      productId,
      priceGroupId,
      productId,
      priceGroupId,
      productId,
      priceGroupId,
    ]);
    if (rows.isNotEmpty) {
      log("DB_HELPER: getProductById($productId, pgId: $priceGroupId) -> found item: ${rows.first['name']}, price: ${rows.first['price']}");
      return rows.first;
    }
    log("DB_HELPER: getProductById($productId, pgId: $priceGroupId) -> item NOT found");
    return null;
  }

  Future<List<Map<String, dynamic>>> searchProducts(
    String query, {
    String? categoryId,
    int priceGroupId = 0,
  }) async {
    final db = await instance.database;

    final category = categoryId?.trim() ?? '';
    final results = await db.rawQuery(
      '''
      SELECT p.*, c.token_printer_id as cat_token_printer
      FROM (
        SELECT * FROM products WHERE price_group_id = ?
        UNION ALL
        SELECT * FROM products p1 WHERE price_group_id = 0 
        AND NOT EXISTS (SELECT 1 FROM products p2 WHERE p2.id = p1.id AND p2.price_group_id = ?)
        UNION ALL
        SELECT * FROM products p3 WHERE NOT EXISTS (SELECT 1 FROM products p4 WHERE p4.id = p3.id AND (p4.price_group_id = ? OR p4.price_group_id = 0))
      ) p
      LEFT JOIN categories c ON p.category_id = c.id
      WHERE (p.name LIKE ?
         OR p.id = ?
         OR EXISTS (SELECT 1 FROM bulk_product_units b WHERE b.produnit_prod_id = CAST(p.id AS INTEGER) AND b.produnit_ean_barcode = ?))
      ${category.isNotEmpty ? 'AND p.category_id = ?' : ''}
      GROUP BY p.id
      ORDER BY p.sort_order ASC
    ''',
      [
        priceGroupId,
        priceGroupId,
        priceGroupId,
        '%$query%',
        query,
        query,
        if (category.isNotEmpty) category,
      ],
    );
    log("DB_HELPER: searchProducts('$query', pgId: $priceGroupId) -> found ${results.length} items");
    return results;
  }

  Future<void> insertProductUnits(
    String prdId,
    int pgId,
    List<dynamic> units,
  ) async {
    final db = await instance.database;
    final batch = db.batch();
    for (var unit in units) {
      batch.insert('product_units', {
        'prd_id': prdId,
        'price_group_id': pgId,
        'unit_id': _toInt(unit['unit_id']),
        'unit_name': unit['prd_unit_name'],
        'unit_display': unit['unit_display'],
        'rate': _toDouble(
          unit['sur_unit_rate'] ?? unit['sale_rate'] ?? unit['prd_unit_rate'],
        ),
        'unit_base_qty': _toDouble(unit['unit_base_qty'], defaultValue: 1.0),
        'exist_addons': jsonEncode(unit['existAddOn'] ?? []),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getProductUnits(
    String prdId,
    int pgId,
  ) async {
    final db = await instance.database;
    return await db.rawQuery(
      '''
      SELECT 
        p.id, p.prd_id, p.price_group_id, p.unit_id, p.rate, p.exist_addons,
        COALESCE(u.base_qty, p.unit_base_qty, 1.0) as unit_base_qty,
        CASE 
          WHEN p.unit_name IS NULL OR p.unit_name = '' OR p.unit_name = 'null' THEN u.name 
          ELSE p.unit_name 
        END as unit_name,
        CASE 
          WHEN p.unit_display IS NULL OR p.unit_display = '' OR p.unit_display = 'null' THEN u.display 
          ELSE p.unit_display 
        END as unit_display
      FROM product_units p
      LEFT JOIN units u ON p.unit_id = u.id
      WHERE p.prd_id = ? AND p.price_group_id = ?
    ''',
      [prdId, pgId],
    );
  }

  Future<void> insertCommonAddons(List<dynamic> addons) async {
    final db = await instance.database;
    final batch = db.batch();
    for (var addon in addons) {
      batch.insert('common_addons', {
        'prd_id': _toInt(addon['prd_id']),
        'name': addon['prd_name'],
        'price': _toDouble(addon['sale_rate']),
        'unit_id': _toInt(addon['unit_id']),
        'unit_display': addon['unit_display'],
        'tax_per': _toDouble(
          (_toDouble(addon['tax_per']) > 0) ? addon['tax_per'] : addon['prd_tax'],
        ),
        'tax_cat_id': _toInt(addon['prd_tax_cat_id']),
        'unit_base_qty': _toDouble(addon['unit_base_qty'], defaultValue: 1.0),
        'prdaddon_flags': _toInt(addon['prdaddon_flags']),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getCommonAddons() async {
    final db = await instance.database;
    return await db.rawQuery('''
      SELECT 
        c.prd_id, c.name, c.price, c.unit_id, c.tax_per, c.tax_cat_id, c.prdaddon_flags,
        COALESCE(u.base_qty, c.unit_base_qty, 1.0) as unit_base_qty,
        CASE 
          WHEN c.unit_display IS NULL OR c.unit_display = '' OR c.unit_display = 'null' THEN u.display 
          ELSE c.unit_display 
        END as unit_display
      FROM common_addons c
      LEFT JOIN units u ON c.unit_id = u.id
    ''');
  }

  Future<void> insertAreas(List<Map<String, dynamic>> areas) async {
    final db = await database;
    await db.transaction((txn) async {
      // This API provides a complete snapshot. Remove stale areas/tables before
      // inserting it so deleted or deactivated tables disappear without a full sync.
      await txn.delete('pos_tables');
      await txn.delete('areas');

      final batch = txn.batch();
      for (int i = 0; i < areas.length; i++) {
        final area = areas[i];
        batch.insert('areas', {
          'id': _toInt(area['ra_id']),
          'name': area['ra_name'],
          'is_default': _toInt(area['ra_is_default']),
          'price_group_id': _toInt(area['ra_prcgrp_id']),
          'sort_order': i,
        });

        if (area['pos_tables'] != null) {
          final List tables = area['pos_tables'];
          for (int j = 0; j < tables.length; j++) {
            final table = tables[j];
            final seatCapacity = _toInt(
              table['rt_seat_count'] ?? table['rt_avl_seat'] ??
                  table['rt_avl_seat_count'],
            );
            final reportedAvailability =
                table['rt_avl_seat'] ?? table['rt_avl_seat_count'];
            final availableSeats = _toInt(reportedAvailability ?? seatCapacity);
            if (seatCapacity <= 0 &&
                reportedAvailability != 0 &&
                reportedAvailability != '0') {
              continue;
            }

            batch.insert('pos_tables', {
              'id': _toInt(table['rt_id']),
              'area_id': _toInt(area['ra_id']),
              'name': table['rt_name'],
              'chair_count': seatCapacity,
              'available_seat_count': availableSeats,
              'processing_table': table['processing_table'] is String
                  ? table['processing_table']
                  : jsonEncode(table['processing_table'] ?? []),
              'sort_order': j,
            });
          }
        }
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<Map<String, dynamic>>> getAreas() async {
    final db = await instance.database;
    return await db.query('areas', orderBy: 'sort_order ASC');
  }

  Future<({
    List<Map<String, Object?>> areas,
    List<Map<String, Object?>> tables,
  })> getTableLayout({Transaction? transaction}) async {
    if (transaction == null) {
      final db = await database;
      return db.transaction((txn) => getTableLayout(transaction: txn));
    }
    final areas = await transaction.query('areas', orderBy: 'sort_order ASC');
    final tables = await transaction.query(
      'pos_tables',
      orderBy: 'area_id ASC, sort_order ASC',
    );
    return (areas: areas, tables: tables);
  }

  Future<List<Map<String, dynamic>>> getTablesForArea(int areaId) async {
    final db = await instance.database;
    return await db.query(
      'pos_tables',
      where: 'area_id = ?',
      whereArgs: [areaId],
      orderBy: 'sort_order ASC',
    );
  }

  Future<void> insertFavorites(List<Map<String, dynamic>> favorites) async {
    final db = await database;
    final batch = db.batch();
    for (int i = 0; i < favorites.length; i++) {
      final fav = favorites[i];
      batch.insert('favorites', {
        'id': _toInt(fav['id']),
        'name': fav['name'],
        'image': fav['image'],
        'sort_order': i,
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getFavorites() async {
    final db = await instance.database;
    return await db.query('favorites', orderBy: 'sort_order ASC');
  }

  Future<void> insertFavoriteProducts(
    int favId,
    int pgId,
    List<String> prdIds,
  ) async {
    final db = await database;
    await db.transaction((txn) async {
      // Clear existing records for this favorite and price group to prevent stale data
      await txn.delete(
        'favorite_products',
        where: 'favorite_id = ? AND price_group_id = ?',
        whereArgs: [favId, pgId],
      );

      final batch = txn.batch();
      for (var prdId in prdIds) {
        batch.insert('favorite_products', {
          'favorite_id': favId,
          'product_id': prdId,
          'price_group_id': pgId,
        }, conflictAlgorithm: ConflictAlgorithm.replace);
      }
      await batch.commit(noResult: true);
    });
  }

  Future<List<Map<String, dynamic>>> getFavoriteProducts(
    int favId,
    int pgId, {
    String? searchQuery,
    String? categoryId,
  }) async {
    final db = await instance.database;
    String query = '''
      SELECT p.*, c.token_printer_id as cat_token_printer
      FROM (
        SELECT * FROM products WHERE price_group_id = ?
        UNION ALL
        SELECT * FROM products p1 WHERE price_group_id = 0 
        AND NOT EXISTS (SELECT 1 FROM products p2 WHERE p2.id = p1.id AND p2.price_group_id = ?)
      ) p
      INNER JOIN favorite_products fp ON p.id = fp.product_id AND (fp.price_group_id = ? OR fp.price_group_id = 0)
      LEFT JOIN categories c ON p.category_id = c.id
      WHERE fp.favorite_id = ?
    ''';
    List<dynamic> args = [pgId, pgId, pgId, favId];
    final category = categoryId?.trim() ?? '';
    if (category.isNotEmpty) {
      query += ' AND p.category_id = ?';
      args.add(category);
    }

    if (searchQuery != null && searchQuery.trim().isNotEmpty) {
      query += " AND (p.name LIKE ? OR p.id = ?)";
      args.add('%$searchQuery%');
      args.add(searchQuery);
    }

    query += " GROUP BY p.id ORDER BY p.sort_order ASC";

    return await db.rawQuery(query, args);
  }

  // --- Units ---
  Future<void> insertUnits(List<dynamic> units) async {
    final db = await database;
    final batch = db.batch();
    for (var unit in units) {
      batch.insert('units', {
        'id': _toInt(unit['unit_id']),
        'name': unit['unit_name']?.toString(),
        'code': unit['unit_code']?.toString(),
        'display': unit['unit_display']?.toString(),
        'base_qty': _toDouble(unit['unit_base_qty'], defaultValue: 1.0),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    }
    await batch.commit(noResult: true);
  }

  // Future<List<Map<String, dynamic>>> getUnits() async {
  //   final db = await instance.database;
  //   return await db.query('units');
  // }

  // Add to DatabaseHelper
  Future<List<String>> getProductIdsMissingBulkUnits({
    bool activeOnly = false,
  }) async {
    final db = await instance.database;
    final result = await db.rawQuery('''
    SELECT DISTINCT p.id 
    FROM products p
    WHERE NOT EXISTS (
      SELECT 1 FROM bulk_product_units b 
      WHERE b.produnit_prod_id = CAST(p.id AS INTEGER)
      ${activeOnly ? 'AND COALESCE(b.produnit_flag, 1) != 0' : ''}
    )
  ''');
    return result.map((r) => r['id'].toString()).toList();
  }

  Future<Map<String, dynamic>?> getUnitById(int unitId) async {
    final db = await instance.database;
    final maps = await db.query('units', where: 'id = ?', whereArgs: [unitId]);
    if (maps.isNotEmpty) return maps.first;
    return null;
  }

  Future<void> insertBulkProductUnits(List<dynamic> rawList) async {
    final db = await database;

    log("DB_HELPER: Received ${rawList.length} records from API.");
    if (rawList.isNotEmpty) {
      log("DB_HELPER: FIRST RECORD DATA: ${rawList.first}");
    }

    await db.transaction((txn) async {
      final batch = txn.batch();
      int validCount = 0;

      for (final item in rawList) {
        // 2. RESILIENT ID MAPPING
        // We check every possible key name used in ERP systems
        final dynamic rawId =
            item['produnit_prod_id'] ??
            item['prd_id'] ??
            item['product_id'] ??
            item['prd_unit_prd_id'] ??
            item['id'];

        final int resolvedProdId = _toInt(rawId);

        if (resolvedProdId == 0) {
          // If this prints, the API key names changed and we are skipping data
          log(
            "DB_HELPER: Skipping record - No valid Product ID found in: $item",
          );
          continue;
        }

        // 3. RESILIENT FIELD MAPPING
        String? unitName =
            item['unit_name']?.toString() ?? item['prd_unit_name']?.toString();
        String? unitDisplay =
            item['unit_display']?.toString() ??
            item['unit_name']?.toString() ??
            item['prd_unit_display']?.toString();

        batch.insert('bulk_product_units', {
          'produnit_id': _toInt(
            item['produnit_id'] ?? item['id'] ?? item['prd_unit_id'],
          ),
          'produnit_prod_id': resolvedProdId,
          'produnit_unit_id': _toInt(
            item['produnit_unit_id'] ??
                item['unit_id'] ??
                item['prd_unit_unit_id'],
          ),
          'unit_name': unitName,
          'unit_display': unitDisplay,
          'rate': _toDouble(
            item['sur_unit_rate'] ??
                item['sale_rate'] ??
                item['prd_unit_rate'] ??
                item['prd_unit_price'],
          ),
          'unit_base_qty': _toDouble(
            item['unit_base_qty'] ?? item['prd_unit_base_qty'],
            defaultValue: 1.0,
          ),
          'produnit_ean_barcode':
              item['produnit_ean_barcode']?.toString() ??
              item['prd_unit_barcode']?.toString() ??
              '',
          'produnit_flag': _toInt(
            item['produnit_flag'] ?? item['prd_unit_flag'],
            defaultValue: 1,
          ),
          'exist_addons': jsonEncode(
            item['existAddOn'] ?? item['exist_addons'] ?? [],
          ),
          'common_addons': jsonEncode(
            item['cmmnAddon'] ?? item['common_addons'] ?? [],
          ),
        }, conflictAlgorithm: ConflictAlgorithm.replace);
        validCount++;
      }

      await batch.commit(noResult: true);
      log("DB_HELPER: Successfully batched $validCount records.");
    });

    // 4. FINAL VERIFICATION
    final count = mobile_sqflite.Sqflite.firstIntValue(
      await db.rawQuery('SELECT COUNT(*) FROM bulk_product_units'),
    );
    log("DB_HELPER: DATABASE VERIFIED - Total rows now in table: $count");
  }

  Future<void> insertBasicProductUnits(List<Map<String, dynamic>> units) async {
    final db = await database;
    final batch = db.batch();
    for (var unit in units) {
      batch.insert(
        'product_units',
        unit,
        conflictAlgorithm:
            ConflictAlgorithm.ignore, // don't overwrite richer data
      );
    }
    await batch.commit(noResult: true);
  }

  Future<List<Map<String, dynamic>>> getBulkProductUnits(int prodId) async {
    final db = await instance.database;
    return await db.rawQuery(
      '''
      SELECT 
        b.produnit_id, b.produnit_prod_id, b.produnit_unit_id, b.produnit_ean_barcode,
        b.produnit_flag, b.exist_addons, b.common_addons, b.rate,
        COALESCE(u.base_qty, b.unit_base_qty, 1.0) as unit_base_qty,
        CASE 
          WHEN b.unit_name IS NULL OR b.unit_name = '' OR b.unit_name = 'null' THEN u.name 
          ELSE b.unit_name 
        END as unit_name,
        CASE 
          WHEN b.unit_display IS NULL OR b.unit_display = '' OR b.unit_display = 'null' THEN u.display 
          ELSE b.unit_display 
        END as unit_display
      FROM bulk_product_units b
      LEFT JOIN units u ON b.produnit_unit_id = u.id
      WHERE b.produnit_prod_id = ?
      AND COALESCE(b.produnit_flag, 1) != 0
    ''',
      [prodId],
    );
  }

  Future<void> clearBulkProductUnits() async {
    final db = await instance.database;
    await db.delete('bulk_product_units');
  }

  // In DatabaseHelper.dart
  /// Current business day plus nine earlier days, in local calendar time.
  static DateTime paidHistoryStart(DateTime now, int openingMinutes) {
    RangeError.checkValueInInterval(openingMinutes, 0, 1439);
    final local = now.toLocal();
    final today = DateTime(local.year, local.month, local.day, 0, openingMinutes);
    return DateTime(local.year, local.month,
        local.day - (local.isBefore(today) ? 10 : 9), 0, openingMinutes);
  }

  static DateTime get currentPaidHistoryStart => paidHistoryStart(
    DateTime.now(), GetStorage().read<int>('opening_time_minutes') ?? 0,
  );

  static DateTime? _saleTime(Object? value) {
    if (value is! String || value.length < 10) return null;
    final parsed = DateTime.tryParse(value);
    // DateTime.parse normalizes invalid dates such as February 31.
    final day = DateTime.tryParse(value.substring(0, 10));
    if (parsed == null || day == null ||
        day.toIso8601String().substring(0, 10) != value.substring(0, 10)) {
      return null;
    }
    return parsed.toLocal();
  }

  /// Only acknowledged paid sales are eligible. Check and delete under the
  /// same write lock, including legacy databases without cascading deletes.
  Future<int> prunePaidHistory({
    required DateTime now,
    required int openingMinutes,
    bool Function()? cancelled,
  }) async {
    if (_isMasterStaging) return 0;
    final cutoff = paidHistoryStart(now, openingMinutes);
    final db = await database;
    // Broad index bound for UTC/offset dates. Verify exact local time below.
    final upper = DateTime(cutoff.year, cutoff.month, cutoff.day + 2).toIso8601String();
    var afterDate = '';
    var afterId = 0;
    var removed = 0;
    while (true) {
      if (cancelled?.call() == true) return removed;
      final more = await db.transaction((txn) async {
        if (cancelled?.call() == true) return false;
        final rows = await txn.rawQuery('''
          SELECT local_id, uuid, server_id, created_at, paid_at FROM orders
          WHERE status = 'paid' AND created_at < ?
            AND (created_at, local_id) > (?, ?) AND $_canRefreshOrder
            AND length(trim(uuid)) > 0
            AND server_id = CAST(CAST(server_id AS INTEGER) AS TEXT)
            AND CAST(server_id AS INTEGER) > 0
            AND NOT EXISTS (
              SELECT 1 FROM orders other
              WHERE other.local_id != orders.local_id
                AND (other.uuid IN (orders.uuid, orders.server_id)
                  OR other.server_id IN (orders.uuid, orders.server_id))
            )
            AND NOT EXISTS (
              SELECT 1 FROM app_settings s
              WHERE s.key IN ('$_recoveryHoldPrefix' || orders.uuid,
                              '$_recoveryHoldPrefix' || orders.server_id)
                 OR (s.key IN ('sync_step1_' || orders.uuid, 'sync_step1_' || orders.server_id)
                     AND s.value IS NOT '')
            )
          ORDER BY created_at, local_id LIMIT 200
        ''', [upper, afterDate, afterId]);
        if (rows.isEmpty) return false;
        afterDate = rows.last['created_at'] as String;
        afterId = rows.last['local_id'] as int;
        final candidates = rows.where((row) =>
            _saleTime(row['created_at'])?.isBefore(cutoff) == true &&
            (row['paid_at'] == null ||
             _saleTime(row['paid_at'])?.isBefore(cutoff) == true)).toList();
        if (candidates.isEmpty) return rows.length == 200;
        final ids = [for (final row in candidates) ...[row['uuid'], row['server_id']]];
        String placeholders(List<Object?> keys) => List.filled(keys.length, '?').join(',');
        final payments = await txn.query('payments',
          columns: ['order_uuid', 'is_synced', 'created_at'],
          where: 'order_uuid IN (${placeholders(ids)})', whereArgs: ids);
        final protected = payments.where((p) => p['is_synced'] != 1 ||
            _saleTime(p['created_at'])?.isBefore(cutoff) != true)
            .map((p) => p['order_uuid']).toSet();
        candidates.removeWhere((row) => protected.contains(row['uuid']) ||
            protected.contains(row['server_id']));
        if (candidates.isNotEmpty) {
          final keys = [for (final row in candidates) ...[row['uuid'], row['server_id']]];
          final linked = 'order_uuid IN (${placeholders(keys)})';
          await txn.delete('payments', where: '$linked AND is_synced = 1', whereArgs: keys);
          await txn.delete('order_items', where: linked, whereArgs: keys);
          final parents = candidates.map((r) => r['local_id']).toList();
          final deleted = await txn.delete('orders',
              where: "status = 'paid' AND local_id IN (${placeholders(parents)})",
              whereArgs: parents);
          if (deleted != parents.length) throw StateError('Paid cleanup interrupted');
          removed += deleted;
        }
        return rows.length == 200;
      });
      if (!more) return removed;
      // Release the write lock between batches so checkout can proceed.
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<void> cacheSoldOrders(List<dynamic> orders, {DateTime? historyStart}) async {
    final db = await database;
    await db.transaction((txn) async {
      for (var order in orders) {
        final serverId = (order['sales_odr_id'] ?? '').toString();
        if (serverId.isEmpty) continue;
        final existing = await txn.query(
          'orders',
          columns: ['uuid', 'branch_inv', 'is_synced', 'hub_synced'],
          where: 'uuid = ? OR server_id = ?',
          whereArgs: [serverId, serverId],
        );
        if (existing.any((row) =>
            row['is_synced'] != 1 || row['hub_synced'] == 0)) {
          continue;
        }

        final String serverBranch =
            (order['sales_odr_branch_inv'] ??
                    order['sales_branch_inv'] ??
                    order['sales_odr_sales_branch_inv'] ??
                    '')
                .toString();
        final String keepBranch = serverBranch.isNotEmpty
            ? serverBranch
            : (existing.isNotEmpty
                  ? (existing.first['branch_inv']?.toString() ?? '')
                  : '');

        final values = <String, Object?>{
          'server_id': serverId,
          'inv_no': (order['sales_odr_inv_no'] ?? '').toString(),
          'branch_inv': keepBranch,
          'customer_name':
              order['ledger_name']?.toString() ?? 'Walk-in Customer',
          'total_amount': _toDouble(
            order['sales_odr_total'] ??
                order['tot_amount'] ??
                order['total_amount'],
          ),
          'total_tax': _toDouble(
            order['sales_odr_tax'] ?? order['tot_tax'] ?? order['total_tax'],
          ),
          'status': 'paid',
          'is_synced': 1,
          'created_at':
              order['sales_odr_datetime'] ??
              order['created_at'] ??
              DateTime.now().toIso8601String(),
          'order_type_id': _toInt(order['sales_odr_order_type']),
          'table_id': (order['sales_odr_table_id'] ?? '').toString(),
          'payload': jsonEncode(order),
        };
        if (existing.isEmpty) {
          if (historyStart != null &&
              _saleTime(values['created_at'])?.isBefore(historyStart) == true) continue;
          await txn.insert('orders', {...values, 'uuid': serverId});
        } else {
          values.remove('created_at');
          for (final row in existing) {
            await txn.update(
              'orders',
              values,
              where: 'uuid = ? AND $_canRefreshOrder',
              whereArgs: [row['uuid']],
            );
          }
        }
      }
    });
  }

  // --- Stock Unit Rates ---
  Future<void> insertStockUnitRates(List<dynamic> rates) async {
    final db = await database;
    const chunkSize = 200;
    for (int i = 0; i < rates.length; i += chunkSize) {
      final end = (i + chunkSize < rates.length) ? i + chunkSize : rates.length;
      final chunk = rates.sublist(i, end);
      await db.transaction((txn) async {
        final batch = txn.batch();
        for (final item in chunk) {
          batch.insert('stock_unit_rates', {
            'sur_id': _toInt(item['sur_id']),
            'branch_stock_id': _toInt(item['branch_stock_id']),
            'sur_prd_id': _toInt(item['sur_prd_id']),
            'sur_stock_id': _toInt(item['sur_stock_id']),
            'sur_unit_id': _toInt(item['sur_unit_id']),
            'sur_batch_id': _toInt(item['sur_batch_id']),
            'sur_unit_rate': _toDouble(item['sur_unit_rate']),
            'sur_unit_rate2': _toDouble(item['sur_unit_rate2']),
            'sur_branch_id': _toInt(item['sur_branch_id']),
            'sur_flag': _toInt(item['sur_flag']),
            'price_group_id': _toInt(item['price_group_id']),
            'server_sync_time': _toInt(item['server_sync_time']),
            'created_at': item['created_at']?.toString(),
            'updated_at': item['updated_at']?.toString(),
          }, conflictAlgorithm: ConflictAlgorithm.replace);
        }
        await batch.commit(noResult: true);
      });
    }
  }

  // Future<void> replaceAllTokenPrinterAssignments(List<Map<String, dynamic>> assignments) async {
  //   final db = await instance.database;
  //   await db.transaction((txn) async {
  //     await txn.delete('token_printer_assignments');
  //     final batch = txn.batch();
  //     for (var a in assignments) {
  //       batch.insert('token_printer_assignments', {
  //         'token_printer_id': _toInt(a['token_printer_id']),
  //         'printer_address': a['printer_address']?.toString() ?? '',
  //         'printer_name': a['printer_name']?.toString() ?? '',
  //         'printer_type': a['printer_type']?.toString() ?? '',
  //       }, conflictAlgorithm: ConflictAlgorithm.replace);
  //     }
  //     await batch.commit(noResult: true);
  //   });
  // }

  Future<Map<String, double>?> getStockUnitRate(
    int prdId,
    int unitId,
    int priceGroupId,
  ) async {
    final db = await instance.database;
    // 1. Query for requested priceGroupId
    List<Map<String, dynamic>> maps = await db.query(
      'stock_unit_rates',
      columns: ['sur_unit_rate', 'sur_unit_rate2'],
      where: 'sur_prd_id = ? AND sur_unit_id = ? AND price_group_id = ?',
      whereArgs: [prdId, unitId, priceGroupId],
      limit: 1,
    );
    // 2. Fallback to default priceGroupId = 0 if requested priceGroupId was not 0
    if (maps.isEmpty && priceGroupId != 0) {
      maps = await db.query(
        'stock_unit_rates',
        columns: ['sur_unit_rate', 'sur_unit_rate2'],
        where: 'sur_prd_id = ? AND sur_unit_id = ? AND price_group_id = 0',
        whereArgs: [prdId, unitId],
        limit: 1,
      );
    }
    // 3. Resilient Fallback: If still empty (e.g. pgId 0 requested but backend only has non-zero stock_unit_rates), return the first available valid stock rate for this product & unit
    if (maps.isEmpty) {
      maps = await db.query(
        'stock_unit_rates',
        columns: ['sur_unit_rate', 'sur_unit_rate2'],
        where: 'sur_prd_id = ? AND sur_unit_id = ? AND (sur_unit_rate > 0 OR sur_unit_rate2 > 0)',
        whereArgs: [prdId, unitId],
        orderBy: 'sur_id ASC',
        limit: 1,
      );
    }

    if (maps.isNotEmpty) {
      log("DB_HELPER: getStockUnitRate(prdId: $prdId, unitId: $unitId, pgId: $priceGroupId) -> sur_unit_rate: ${maps.first['sur_unit_rate']}");
      return {
        'sur_unit_rate': _toDouble(maps.first['sur_unit_rate']),
        'sur_unit_rate2': _toDouble(maps.first['sur_unit_rate2']),
      };
    }
    log("DB_HELPER: getStockUnitRate(prdId: $prdId, unitId: $unitId, pgId: $priceGroupId) -> null (no stock rate found)");
    return null;
  }

  Future<void> clearStockUnitRates() async {
    final db = await instance.database;
    await db.delete('stock_unit_rates');
  }

  Future<void> clearAllCache() async {
    final db = await instance.database;
    await db.transaction((txn) async {
      await txn.delete('categories');
      await txn.delete('products');
      await txn.delete('product_units');
      await txn.delete('common_addons');
      await txn.delete('areas');
      await txn.delete('pos_tables');
      await txn.delete('favorites');
      await txn.delete('favorite_products');
      await txn.delete('bulk_product_units');
      await txn.delete('units');
      await txn.delete('stock_unit_rates');
      await txn.delete('ledgers');
      await txn.delete('customers');
      await txn.delete('captains');
    });
  }

  Future<int> getLocalOrderNumber(String uuidOrServerId) async {
    final db = await instance.database;
    final maps = await db.query(
      'orders',
      columns: ['local_id', 'created_at'],
      where: 'uuid = ? OR server_id = ?',
      whereArgs: [uuidOrServerId, uuidOrServerId],
      limit: 1,
    );
    if (maps.isNotEmpty) {
      final String? createdAt = maps.first['created_at']?.toString();
      final int localId = maps.first['local_id'] as int;

      if (createdAt != null && createdAt.length >= 10) {
        final String datePart = createdAt.substring(0, 10);
        final countResult = await db.rawQuery(
          "SELECT COUNT(*) as count FROM orders WHERE created_at LIKE ? AND local_id <= ?",
          ["$datePart%", localId],
        );
        return mobile_sqflite.Sqflite.firstIntValue(countResult) ?? 1;
      }
      return localId;
    }
    return 0;
  }

  // --- Offline sequential numbering ---
  Future<int> _getNextOfflineSeq(Transaction txn) async {
    final rows = await txn.query(
      'app_settings',
      columns: ['value'],
      where: 'key = ?',
      whereArgs: ['offline_order_seq'],
    );
    final current = rows.isEmpty
        ? 0
        : int.tryParse(rows.single['value'].toString()) ?? 0;
    final next = current + 1;
    await txn.insert('app_settings', {
      'key': 'offline_order_seq',
      'value': next.toString(),
    }, conflictAlgorithm: ConflictAlgorithm.replace);
    return next;
  }

  Future<int?> getOfflineSeqForOrder(String uuidOrServerId) async {
    final db = await instance.database;
    final rows = await db.query(
      'orders',
      columns: ['offline_seq'],
      where: 'uuid = ? OR server_id = ?',
      whereArgs: [uuidOrServerId, uuidOrServerId],
      limit: 1,
    );
    if (rows.isNotEmpty && rows.first['offline_seq'] != null) {
      return rows.first['offline_seq'] as int;
    }
    return null;
  }

  Future<int> assignOfflineSeqForOrder(String uuidOrServerId) async {
    final db = await instance.database;
    return db.transaction((txn) async {
      final rows = await txn.query(
        'orders',
        columns: ['local_id', 'offline_seq'],
        where: 'uuid = ? OR server_id = ?',
        whereArgs: [uuidOrServerId, uuidOrServerId],
        limit: 1,
      );
      final order = rows.firstOrNull;
      final existing = order?['offline_seq'] as int?;
      if (existing != null) return existing;

      final seq = await _getNextOfflineSeq(txn);
      // Printing can also request a fallback number for a remote-only order.
      if (order == null) return seq;
      await txn.update(
        'orders',
        {'offline_seq': seq},
        where: 'local_id = ?',
        whereArgs: [order['local_id']],
      );
      return seq;
    });
  }
}
