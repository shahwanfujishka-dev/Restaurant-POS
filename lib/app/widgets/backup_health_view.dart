import 'package:flutter/material.dart';
import 'package:get/get.dart';

import '../data/services/database_helper.dart';

class BackupWarning extends StatelessWidget {
  const BackupWarning({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final health = DatabaseHelper.instance.backupHealth;
    return Column(children: [
      ListenableBuilder(
        listenable: health,
        builder: (context, _) {
          if (!DatabaseHelper.supportsRecovery || !health.needsAttention) {
            return const SizedBox.shrink();
          }
          final failed = health.failed || health.archiveFailed;
          final key = health.lowSpace
              ? (failed ? 'backup_health_critical' : 'backup_health_low')
              : (health.failed ? 'backup_health_failed' : 'backup_health_archive');
          return Material(
            color: failed ? const Color(0xff92251e) : const Color(0xff734600),
            child: SafeArea(
              bottom: false,
              child: Semantics(
                liveRegion: true,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  child: Row(children: [
                    const Icon(Icons.warning_amber_rounded, color: Colors.white, size: 21),
                    const SizedBox(width: 10),
                    Expanded(child: Text(key.tr, style: const TextStyle(
                      color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600,
                    ))),
                  ]),
                ),
              ),
            ),
          );
        },
      ),
      Expanded(child: child),
    ]);
  }
}

class BackupHealthTile extends StatefulWidget {
  const BackupHealthTile({super.key});

  @override
  State<BackupHealthTile> createState() => _BackupHealthTileState();
}

class _BackupHealthTileState extends State<BackupHealthTile> {
  final _db = DatabaseHelper.instance;
  bool _busy = false;

  Future<void> _backup() async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _db.backupLocalDatabase(force: true);
    } catch (_) {
      // The shared health state displays the failure until a backup succeeds.
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final health = _db.backupHealth;
    return ListenableBuilder(
      listenable: health,
      builder: (context, _) {
        final last = health.lastVerified?.toLocal();
        final formats = MaterialLocalizations.of(context);
        final date = last == null
            ? (health.checked ? 'backup_health_none' : 'backup_health_checking').tr
            : '${formats.formatFullDate(last)} · ${formats.formatTimeOfDay(
                TimeOfDay.fromDateTime(last),
                alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
              )}';
        return ListTile(
          leading: Icon(health.needsAttention ? Icons.warning_amber_rounded
              : Icons.backup_outlined,
              color: health.needsAttention ? Theme.of(context).colorScheme.error : null),
          title: Text('backup_health_last'.tr),
          subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(date),
            if (health.failed) Text('backup_health_failed'.tr),
            if (health.archiveFailed) Text('backup_health_archive'.tr),
            TextButton.icon(
              onPressed: _busy ? null : _backup,
              icon: _busy
                  ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh, size: 18),
              label: Text((health.failed ? 'backup_health_retry' : 'backup_health_now').tr),
            ),
          ]),
        );
      },
    );
  }
}
