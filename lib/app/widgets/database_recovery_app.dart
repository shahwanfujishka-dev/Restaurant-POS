import 'dart:developer';
import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as path;

import '../data/services/database_helper.dart';
import '../data/translations/app_translations.dart';
import '../data/utils/AppState.dart';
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
  // Recovery must not own the global GetX navigator. Otherwise the POS can
  // inherit the recovery route when it starts, leaving "Opening POS" on screen.
  late final Locale _locale;

  @override
  void initState() {
    super.initState();
    _locale = AppState.appLanguage == 'ar'
        ? const Locale('ar', 'AR')
        : const Locale('en', 'US');
    Get.addTranslations(AppTranslations().keys);
    Get.locale = _locale;
    Get.fallbackLocale = const Locale('en', 'US');
  }

  final _database = DatabaseHelper.instance;
  late final _snapshots = _loadBackups();
  late final _backupDirectory = _database.recoveryBackupDirectoryPath();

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
    return 'recovery_saved_date_time'.trParams({'date': date, 'time': time});
  }

  bool _busy = false;
  bool _databaseReady = false;
  String? _progress;
  String? _status;
  ({DateTime savedAt, _RecoverySummary summary})? _restoredBackup;

  Future<void> _recover(BuildContext context, {File? backup}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _status = null;
    });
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
      if (pendingCurrent != null && pendingCurrent > 0) {
        canRestore = false;
        impact = 'recovery_current_pending'.trParams({'count': '$pendingCurrent'});
      } else {
        canRestore = true;
        impact = pendingCurrent == null
            ? 'recovery_current_unverified'.tr
            : 'recovery_current_replace'.tr;
      }
      final needsReview = summary.pending > 0;
      final reviewNotice = needsReview
          ? '\n\n${'recovery_pending_held'.tr}'
          : '';
      if (!context.mounted) return;
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          constraints: const BoxConstraints(maxWidth: 560),
          scrollable: true,
          title: Text(canRestore ? 'recovery_restore_prompt'.tr : 'recovery_restore_blocked'.tr),
          content: Text(
            "${'recovery_backup_summary'.trParams({
              'time': _formatSavedAt(context, modified),
              'orders': '${summary.orders}',
              'payments': '${summary.payments}',
            })}\n\n$impact${canRestore ? reviewNotice : ''}",
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text((canRestore ? 'cancel' : 'close').tr),
            ),
            if (canRestore)
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(
                  needsReview ? 'recovery_restore_and_hold'.tr : 'recovery_restore_device'.tr,
                ),
              ),
          ],
        ),
      );
      if (confirmed != true || !mounted) return;
      setState(() => _progress = 'recovery_restoring');
      await _database.restoreRecoverySnapshot(
        backup,
        allowUnverifiedCurrent: pendingCurrent == null,
        holdPendingSalesForReview: needsReview,
      );
      if (mounted) {
        setState(() {
          _restoredBackup = (savedAt: modified, summary: summary);
          _databaseReady = true;
        });
      }
    } catch (error, stackTrace) {
      log('Database recovery failed', error: error, stackTrace: stackTrace);
      if (mounted) {
        setState(() {
          _status = Get.locale?.languageCode != 'ar' && error is StateError
              ? error.message
              : 'recovery_restore_failed'.tr;
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _progress = null;
        });
      }
    }
    if (_databaseReady) await _openPos();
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
          _status = 'recovery_open_database_failed'.tr;
        });
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _databaseReady = true;
      _busy = false;
    });
    await _openPos();
  }

  Future<void> _openPos() async {
    if (!mounted || _busy) return;
    setState(() {
      _busy = true;
      _progress = 'recovery_opening_pos';
      _status = null;
    });
    try {
      await widget.onRestored();
    } catch (error, stackTrace) {
      log('POS startup after recovery failed', error: error, stackTrace: stackTrace);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _progress = null;
        _status = 'recovery_pos_start_failed'.tr;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      locale: _locale,
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      supportedLocales: const [Locale('en', 'US'), Locale('ar', 'AR')],
      theme: AppTheme.lightTheme,
      darkTheme: AppTheme.darkTheme,
      home: Scaffold(
        body: SafeArea(
          child: FutureBuilder<List<_RecoveryBackup>>(
            future: _snapshots,
            builder: (context, snapshot) {
              if (_databaseReady) return _buildStartupStatus(context);

              final theme = Theme.of(context);
              final backups = snapshot.data ?? [];
              final cleanBackup = backups.indexWhere(
                (backup) => backup.summary?.pending == 0,
              );
              final recommended = cleanBackup >= 0
                  ? cleanBackup
                  : backups.indexWhere((backup) => backup.summary != null);
              final otherBackups = [
                for (final (index, backup) in backups.indexed)
                  if (index != recommended) backup,
              ];
              final continueIsPrimary = widget.allowContinue && cleanBackup < 0;
              return SingleChildScrollView(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 640),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: CircleAvatar(
                            radius: 24,
                            backgroundColor: theme.colorScheme.primaryContainer,
                            foregroundColor: theme.colorScheme.onPrimaryContainer,
                            child: const Icon(Icons.restore_rounded),
                          ),
                        ),
                        const SizedBox(height: 16),
                        Text('recovery_title'.tr, style: theme.textTheme.headlineMedium),
                        const SizedBox(height: 8),
                        Text(
                          widget.allowContinue
                              ? 'recovery_pick_backup'.tr
                              : 'recovery_database_unavailable'.tr,
                          style: theme.textTheme.bodyLarge,
                        ),
                        if (DatabaseHelper.supportsRecovery)
                          FutureBuilder<String>(
                            future: _backupDirectory,
                            builder: (context, snapshot) {
                              final directory = snapshot.data;
                              if (directory == null) return const SizedBox.shrink();
                              return Padding(
                                padding: const EdgeInsets.only(top: 12),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text('recovery_backup_folder'.tr),
                                    SelectableText(
                                      directory,
                                      textDirection: TextDirection.ltr,
                                      style: theme.textTheme.bodySmall,
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                        const SizedBox(height: 24),
                        if (_busy || snapshot.connectionState != ConnectionState.done)
                          const LinearProgressIndicator(),
                        if (_progress case final progress?) ...[
                          const SizedBox(height: 8),
                          Text(progress.tr),
                        ],
                        if (snapshot.hasError)
                          Text('recovery_list_failed'.tr)
                        else if (snapshot.connectionState == ConnectionState.done && backups.isEmpty)
                          Text('recovery_none_found'.tr),
                        if (recommended >= 0)
                          _buildBackupCard(context, backups[recommended], true)
                        else if (backups.isNotEmpty)
                          Text('recovery_none_ready'.tr),
                        const SizedBox(height: 16),
                        Wrap(
                          spacing: 12,
                          runSpacing: 8,
                          children: [
                            if (continueIsPrimary)
                              FilledButton(
                                onPressed: _busy ? null : _continueWithoutRestoring,
                                child: Text('recovery_continue'.tr),
                              ),
                            OutlinedButton.icon(
                              onPressed: _busy ? null : () => _recover(context),
                              icon: const Icon(Icons.folder_open_outlined),
                              label: Text('recovery_choose_file'.tr),
                            ),
                            if (widget.allowContinue && !continueIsPrimary)
                              TextButton(
                                onPressed: _busy ? null : _continueWithoutRestoring,
                                child: Text('recovery_continue'.tr),
                              ),
                          ],
                        ),
                        if (otherBackups.isNotEmpty) ...[
                          const SizedBox(height: 16),
                          ExpansionTile(
                            title: Text('recovery_other_backups'.tr),
                            tilePadding: EdgeInsets.zero,
                            children: [
                              for (final backup in otherBackups)
                                _buildBackupCard(context, backup, false),
                            ],
                          ),
                        ],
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

  Widget _buildStartupStatus(BuildContext context) {
    final theme = Theme.of(context);
    final backup = _restoredBackup;
    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 40),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 640),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (backup != null) ...[
                Text('recovery_backup_restored'.tr, style: theme.textTheme.headlineMedium),
                const SizedBox(height: 16),
                Text('recovery_backup_summary'.trParams({
                  'time': _formatSavedAt(context, backup.savedAt),
                  'orders': '${backup.summary.orders}',
                  'payments': '${backup.summary.payments}',
                })),
                if (backup.summary.pending > 0) ...[
                  const SizedBox(height: 8),
                  Text('recovery_held_records'.trParams({
                    'count': '${backup.summary.pending}',
                  })),
                  Text('settings_review_recovered_sales_desc'.tr),
                ],
                const SizedBox(height: 24),
              ],
              if (_busy) ...[
                const LinearProgressIndicator(),
                const SizedBox(height: 8),
                Text('recovery_opening_pos'.tr),
              ],
              if (_status case final status?) ...[
                Text(status, style: TextStyle(color: theme.colorScheme.error)),
                const SizedBox(height: 16),
                Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: FilledButton(
                    onPressed: _openPos,
                    child: Text('recovery_retry_open_pos'.tr),
                  ),
                ),
              ],
            ],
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
      null => 'recovery_not_verified'.tr,
      0 => 'recovery_verified'.tr,
      final count => 'recovery_held_records'.trParams({'count': '$count'}),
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
              Text('recovery_recommended'.tr, style: theme.textTheme.labelLarge),
              const SizedBox(height: 4),
            ],
            Text(
              savedAt == null ? path.basename(backup.file.path) : _formatSavedAt(context, savedAt),
              style: theme.textTheme.titleLarge,
            ),
            const SizedBox(height: 6),
            if (summary != null)
              Text('recovery_sale_counts'.trParams({'orders': '${summary.orders}', 'payments': '${summary.payments}'})),
            Text(status),
            const SizedBox(height: 6),
            SelectableText(
              backup.file.absolute.path,
              textDirection: TextDirection.ltr,
              style: theme.textTheme.bodySmall,
            ),
            if (summary != null) ...[
              const SizedBox(height: 12),
              if (summary.pending == 0)
                FilledButton(
                  onPressed: _busy ? null : () => _recover(context, backup: backup.file),
                  child: Text('recovery_review_restore'.tr),
                )
              else
                OutlinedButton(
                  onPressed: _busy ? null : () => _recover(context, backup: backup.file),
                  child: Text('recovery_review_restore'.tr),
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
