import 'dart:developer';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as path;

import '../data/services/database_helper.dart';
import '../theme/app_theme.dart';

class DatabaseRecoveryApp extends StatefulWidget {
  const DatabaseRecoveryApp({
    super.key,
    required this.onRestored,
    this.allowContinue = false,
  });

  final Future<void> Function() onRestored;
  final bool allowContinue;

  @override
  State<DatabaseRecoveryApp> createState() => _DatabaseRecoveryAppState();
}

class _DatabaseRecoveryAppState extends State<DatabaseRecoveryApp> {
  final _database = DatabaseHelper.instance;
  late final _snapshots = _loadBackups();

  Future<List<_RecoveryBackup>> _loadBackups() async {
    final backups = <_RecoveryBackup>[];
    for (final file in await _database.findRecoverySnapshots()) {
      DateTime? savedAt;
      _RecoverySummary? summary;
      try {
        savedAt = await file.lastModified();
        summary = await _database.verifyRecoverySnapshot(file);
      } catch (error, stackTrace) {
        log('Recovery backup could not be verified',
            error: error, stackTrace: stackTrace);
      }
      backups.add((file: file, savedAt: savedAt, summary: summary));
    }
    backups.sort((a, b) => (b.savedAt?.millisecondsSinceEpoch ?? 0)
        .compareTo(a.savedAt?.millisecondsSinceEpoch ?? 0));
    return backups;
  }

  String _formatSavedAt(BuildContext context, DateTime savedAt) {
    final strings = MaterialLocalizations.of(context);
    final date = strings.formatMediumDate(savedAt);
    final time = strings.formatTimeOfDay(TimeOfDay.fromDateTime(savedAt));
    return '$date at $time';
  }
  bool _busy = false;
  String? _status;

  Future<void> _recover(BuildContext context, {File? backup}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    var restored = false;
    try {
      if (backup == null) {
        final selection = await openFile();
        if (selection == null) return;
        backup = File(selection.path);
      }

      final summary = await _database.verifyRecoverySnapshot(backup);
      final modified = await backup.lastModified();
      final pendingCurrent = await _database.inspectCurrentRecoverySales();
      final String impact;
      final bool canRestore;
      if (summary.pending > 0) {
        canRestore = false;
        impact = 'This backup contains orders or payments that need reconciliation.';
      } else if (pendingCurrent != null && pendingCurrent > 0) {
        canRestore = false;
        impact = 'The current database has $pendingCurrent unsynced orders or '
            'payments. Open the POS and sync them before restoring.';
      } else {
        canRestore = true;
        impact = pendingCurrent == null
            ? 'The current database could not be checked for unsynced sales. '
                'Restoring may leave offline orders or payments in the preserved '
                'database files. Continue only if you accept that risk.'
            : 'This replaces the active local database and preserves its files. '
                'Orders and payments newer than the backup may be missing.';
      }
      if (!context.mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(canRestore ? 'Restore this backup?' : 'Restore blocked'),
          content: Text(
            'Saved ${_formatSavedAt(context, modified)}\n'
            'Orders: ${summary.orders}\n'
            'Payments: ${summary.payments}\n\n'
            '$impact',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(canRestore ? 'Cancel' : 'Close'),
            ),
            if (canRestore)
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(pendingCurrent == null
                    ? 'Restore anyway'
                    : 'Restore on this device'),
              ),
          ],
        ),
      );
      if (confirmed != true) return;
      await _database.restoreRecoverySnapshot(
        backup,
        allowUnverifiedCurrent: pendingCurrent == null,
      );
      restored = true;
    } catch (error, stackTrace) {
      log('Database recovery failed', error: error, stackTrace: stackTrace);
      if (mounted) {
        setState(() {
          _status = error is StateError
              ? error.message
              : 'Could not complete the restore. Check that the file is a full '
                  'backup from this installation and that storage is available.';
        });
      }
    } finally {
      if (mounted && !restored) setState(() => _busy = false);
    }
    if (restored) await widget.onRestored();
  }

  Future<void> _continueWithoutRestoring() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
    try {
      await _database.verifyStartupDatabase();
    } catch (error, stackTrace) {
      log('Local database startup failed', error: error, stackTrace: stackTrace);
      if (mounted) {
        setState(() {
          _busy = false;
          _status = 'The existing database could not be opened. Choose a backup to restore.';
        });
      }
      return;
    }
    await widget.onRestored();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      home: Scaffold(
        body: SafeArea(
          child: FutureBuilder<List<_RecoveryBackup>>(
            future: _snapshots,
            builder: (context, snapshot) {
              final theme = Theme.of(context);
              final backups = snapshot.data ?? [];
              final recommended = backups.indexWhere(
                (backup) => backup.summary?.pending == 0,
              );
              return SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: Alignment.centerLeft,
                          child: CircleAvatar(
                            radius: 24,
                            backgroundColor: theme.colorScheme.primaryContainer,
                            foregroundColor: theme.colorScheme.onPrimaryContainer,
                            child: const Icon(Icons.restore_rounded),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text('Recover local data', style: theme.textTheme.headlineMedium),
                        const SizedBox(height: 8),
                        Text(
                          widget.allowContinue
                              ? 'Choose a backup to restore on this device.'
                              : 'The local database could not be opened. Choose a backup to recover your data.',
                          style: theme.textTheme.bodyLarge,
                        ),
                        const SizedBox(height: 24),
                        if (_busy || snapshot.connectionState != ConnectionState.done)
                          const LinearProgressIndicator(),
                        if (snapshot.hasError)
                          const Text('Backups on this device could not be listed.')
                        else if (snapshot.connectionState == ConnectionState.done && backups.isEmpty)
                          const Text('No full backups were found on this device.'),
                        if (backups.length > 1) ...[
                          const Text(
                            'Each backup is a full copy saved at a different time. '
                            'The earlier copy is available as a fallback.',
                          ),
                          const SizedBox(height: 12),
                        ],
                        for (final (index, backup) in backups.indexed)
                          _buildBackupCard(context, backup, index == recommended),
                        const SizedBox(height: 16),
                        Wrap(
                          spacing: 12,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: _busy ? null : () => _recover(context),
                              icon: const Icon(Icons.folder_open_outlined),
                              label: const Text('Choose another backup file'),
                            ),
                            if (widget.allowContinue)
                              TextButton(
                                onPressed: _busy ? null : _continueWithoutRestoring,
                                child: const Text('Continue without restoring'),
                              ),
                          ],
                        ),
                        if (_status != null) ...[
                          const SizedBox(height: 16),
                          Text(_status!, style: TextStyle(color: theme.colorScheme.error)),
                        ],
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildBackupCard(
    BuildContext context,
    _RecoveryBackup backup,
    bool recommended,
  ) {
    final theme = Theme.of(context);
    final summary = backup.summary;
    final savedAt = backup.savedAt;
    final status = switch (summary?.pending) {
      null => 'Could not verify this backup',
      0 => 'Backup verified',
      final count => '$count records need sync review before restore',
    };
    return Card.outlined(
      margin: const EdgeInsets.only(bottom: 12),
      color: recommended ? theme.colorScheme.primaryContainer : null,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (recommended) ...[
              Text('Recommended', style: theme.textTheme.labelLarge),
              const SizedBox(height: 4),
            ],
            Text(
              savedAt == null ? path.basename(backup.file.path) : _formatSavedAt(context, savedAt),
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            if (summary != null)
              Text('${summary.orders} orders · ${summary.payments} payments'),
            Text(status),
            if (summary?.pending == 0) ...[
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _busy ? null : () => _recover(context, backup: backup.file),
                child: const Text('Review and restore'),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

typedef _RecoverySummary = ({int orders, int payments, int pending});
typedef _RecoveryBackup = ({
  File file,
  DateTime? savedAt,
  _RecoverySummary? summary,
});
