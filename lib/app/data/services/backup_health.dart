part of 'database_helper.dart';

/// Device-local diagnostics. Never include storage readings in support exports.
class BackupHealth extends ChangeNotifier {
  static const _storage = MethodChannel('restaurant_pos/storage');
  static const _mib = 1024 * 1024;
  static const _reserve = 16 * _mib;
  DateTime? _lastVerified;
  int? _free;
  int _warningLimit = 256 * _mib;
  bool _failed = false;
  bool _archiveFailed = false;
  bool _outOfSpace = false;
  bool _checked = false;

  DateTime? get lastVerified => _lastVerified;
  int? get availableBytes => _free;
  bool get failed => _failed;
  bool get archiveFailed => _archiveFailed;
  bool get lowSpace => _outOfSpace || (_free != null && _free! < _warningLimit);
  bool get checked => _checked;
  bool get needsAttention => failed || archiveFailed || lowSpace;

  Future<void> _measure(String path) async {
    final previous = _free;
    final wasLow = lowSpace;
    try {
      final value = await _storage.invokeMethod<int>('availableBytes', dirname(path))
          .timeout(const Duration(seconds: 1));
      _free = value != null && value >= 0 ? value : null;
      if (_free != null) {
        final size = await File(path).length();
        _warningLimit = math.max(256 * _mib, 2 * size + 64 * _mib);
        _outOfSpace = false;
      }
    } catch (_) {
      // A missing or busy platform channel must never prevent a backup.
      _free = null;
    }
    final changed = !_checked || previous != _free || wasLow != lowSpace;
    _checked = true;
    if (changed) notifyListeners();
  }

  void _checkReserve({int estimatedBytes = 0}) {
    if (_free != null && _free! < _reserve + estimatedBytes) {
      throw const FileSystemException('Insufficient space for a safe backup');
    }
  }

  void _failure(Object error, {bool archive = false}) {
    if (archive) {
      _archiveFailed = true;
    } else {
      _failed = true;
    }
    if ((error is DatabaseException && ((error.getResultCode() ?? 0) & 255) == 13) ||
        (error is FileSystemException &&
            const {28, 39, 112}.contains(error.osError?.errorCode))) {
      _outOfSpace = true;
      _free = null;
    }
    notifyListeners();
  }

  void _clearVerification() {
    if (_lastVerified == null) return;
    _lastVerified = null;
    notifyListeners();
  }

  void _verified(DateTime time) {
    _lastVerified = time;
    _failed = false;
    _outOfSpace = false;
    notifyListeners();
  }

  void _archiveComplete() {
    if (!_archiveFailed) return;
    _archiveFailed = false;
    notifyListeners();
  }
}

extension _BackupStartup on DatabaseHelper {
  // Only run inside the backup queue. Never promote an unfinished snapshot.
  Future<void> _inspectBackupSlots(Directory directory, List<File> slots) async {
    final health = backupHealth;
    final files = <File>[];
    for (final slot in slots) {
      if (await slot.exists()) files.add(slot);
    }
    DateTime? newest;
    for (final file in files) {
      try {
        await verifyRecoverySnapshot(file);
        final modified = await file.lastModified();
        if (newest == null || modified.isAfter(newest)) newest = modified;
      } catch (_) {
        // Rotate into the damaged slot first, preserving the readable copy.
        _repairSlot ??= file.path;
      }
    }
    if (newest != null) {
      health._verified(newest);
    } else {
      health._clearVerification();
    }
    if (_repairSlot != null) _saleBackupNeedsRetry = true;
    if (await directory.exists()) {
      await for (final item in directory.list(followLinks: false)) {
        if (item is! Directory ||
            !RegExp(r'^\.pos-backup-[A-Za-z0-9_-]+$').hasMatch(basename(item.path))) {
          continue;
        }
        _saleBackupNeedsRetry = true;
        _interruptedBackups.add(item);
      }
    }
    _slotsChecked = true;
  }

  Future<void> _discardInterruptedBackups() async {
    // Only discard known temporary files after publishing a verified replacement.
    for (final folder in _interruptedBackups.toList()) {
      try {
        if (await FileSystemEntity.type(folder.path, followLinks: false) !=
            FileSystemEntityType.directory) {
          continue;
        }
        await for (final file in folder.list(followLinks: false)) {
          if (file is File && const {'snapshot.db', 'snapshot.db-journal',
              'snapshot.db-wal', 'snapshot.db-shm'}.contains(basename(file.path))) {
            await file.delete();
          }
        }
        await folder.delete();
      } on FileSystemException {
        log('Backup cleanup deferred. Temporary folder was not empty or accessible.');
      }
    }
    _interruptedBackups.clear();
  }
}
