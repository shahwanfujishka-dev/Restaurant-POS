import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../../../data/services/database_helper.dart';
import '../../../../data/utils/AppState.dart';

class BackupFilesView extends StatefulWidget {
  const BackupFilesView({super.key});

  @override
  State<BackupFilesView> createState() => _BackupFilesViewState();
}

class _BackupFilesViewState extends State<BackupFilesView> {
  final _db = DatabaseHelper.instance;
  late Future<List<BackupEntry>> _entries = _db.listLocalBackups();
  bool _busy = false;
  late final String _userId = AppState.userId;
  bool get _authorized => AppState.isLoggedIn && !AppState.isCaptain &&
      !AppState.isChangingUser && _userId.isNotEmpty && AppState.userId == _userId;
  bool get _desktop => Platform.isWindows || Platform.isMacOS;
  String _label(String key) => 'backup_support_$key'.tr;

  void _refresh() => setState(() => _entries = _db.listLocalBackups());

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy || !_authorized) return;
    setState(() => _busy = true);
    try {
      await action();
    } on BackupOwnerMismatch {
      _message(_label('owner'));
    } catch (_) {
      _message(_label('error'));
      if (mounted) _refresh();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _verify(BackupEntry entry) async {
    final counts = await _db.verifyLocalBackup(entry);
    _message('backup_support_valid'.trParams({
      'orders': '${counts.orders}', 'payments': '${counts.payments}',
    }));
  }

  Future<void> _reveal(File file) async {
    if (Platform.isMacOS) {
      final result = await Process.run('/usr/bin/open', ['-R', file.absolute.path]);
      if (result.exitCode != 0) _message(_label('error'));
    } else if (Platform.isWindows) {
      await Process.start('explorer.exe', ['/select,', file.absolute.path],
          mode: ProcessStartMode.detached);
    }
  }

  Future<bool> _prompt(String title, Widget content, String action) async {
    return await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: content,
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: Text('cancel'.tr)),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: Text(action)),
        ],
      ),
    ) ?? false;
  }

  Future<void> _export(BackupEntry entry, Rect origin) async {
    final confirmed = await _prompt(_label('export'),
        Text('backup_support_consent'.trParams({'file': path.basename(entry.file.path)})),
        'confirm'.tr);
    if (!mounted || !confirmed || !_authorized) return;
    final cache = await getTemporaryDirectory();
    final report = await _db.createSupportExport(entry, cache, userId: _userId);
    try {
      if (!mounted || !_authorized) return;
      if (report.orders == 0 && report.payments == 0) {
        _message(_label('empty'));
        return;
      }
      final proceed = await _prompt(_label('password'), Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('backup_support_counts'.trParams({
            'orders': '${report.orders}', 'payments': '${report.payments}',
          })),
          const SizedBox(height: 16),
          SelectableText(report.password, textDirection: TextDirection.ltr,
              style: const TextStyle(fontFamily: 'monospace', fontWeight: FontWeight.bold)),
          const SizedBox(height: 16),
          Text(_label('instructions')),
        ],
      ), _label(_desktop ? 'save' : 'share'));
      if (!mounted || !proceed || !_authorized) return;
      if (_desktop) {
        final location = await getSaveLocation(suggestedName: path.basename(report.file.path));
        if (location == null || !mounted || !_authorized) return;
        final output = File(location.path);
        if (await FileSystemEntity.type(output.path, followLinks: false) !=
            FileSystemEntityType.notFound) {
          _message(_label('exists'));
          return;
        }
        await output.create(exclusive: true);
        try {
          await report.file.openRead().pipe(output.openWrite());
          if (await output.length() != await report.file.length()) {
            throw StateError('Incomplete report');
          }
        } catch (_) {
          await output.delete();
          rethrow;
        }
        _message(_label('saved'));
      } else {
        final result = await SharePlus.instance.share(ShareParams(
          files: [XFile(report.file.path, mimeType: 'application/octet-stream')],
          sharePositionOrigin: origin,
        ));
        if (result.status == ShareResultStatus.unavailable) _message(_label('error'));
      }
    } finally {
      if (await report.file.parent.exists()) {
        await report.file.parent.delete(recursive: true);
      }
    }
  }

  Widget _card(BackupEntry entry) {
    final date = DateFormat('yyyy-MM-dd HH:mm:ss').format(entry.modified.toLocal());
    final size = (entry.bytes / 1024).toStringAsFixed(1);
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(_label(entry.daily ? 'daily' : 'full'),
              style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          Text('$date  ·  $size KB', textDirection: TextDirection.ltr),
          const SizedBox(height: 8),
          SelectableText(entry.file.absolute.path, textDirection: TextDirection.ltr,
              style: Theme.of(context).textTheme.bodySmall),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 6, children: [
            OutlinedButton.icon(onPressed: _busy ? null : () => _run(() => _verify(entry)),
                icon: const Icon(Icons.verified_outlined), label: Text(_label('verify'))),
            if (_desktop)
              TextButton.icon(onPressed: _busy ? null : () => _run(() => _reveal(entry.file)),
                  icon: const Icon(Icons.folder_open), label: Text(_label('folder'))),
            Builder(builder: (button) => FilledButton.icon(
              onPressed: _busy ? null : () {
                final box = button.findRenderObject()! as RenderBox;
                final origin = box.localToGlobal(Offset.zero) & box.size;
                _run(() => _export(entry, origin));
              },
              icon: const Icon(Icons.lock_outline), label: Text(_label('export')),
            )),
          ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(_label('files')), actions: [
      IconButton(onPressed: _busy ? null : _refresh, tooltip: _label('refresh'),
          icon: const Icon(Icons.refresh)),
    ]),
    body: SafeArea(child: Center(child: Column(children: [
      if (_busy) const LinearProgressIndicator(),
      Expanded(child: FutureBuilder<List<BackupEntry>>(
        future: _entries,
        builder: (context, state) {
          if (state.connectionState != ConnectionState.done) {
            return const Center(child: CircularProgressIndicator());
          }
          final entries = state.data ?? [];
          return ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: entries.length + 1,
            itemBuilder: (_, index) => index == 0
                ? Padding(padding: const EdgeInsets.only(bottom: 16),
                    child: Text(_label(state.hasError ? 'error' :
                        entries.isEmpty ? 'none' : 'notice')))
                : _card(entries[index - 1]),
          );
        },
      )),
    ]))),
  );
}
