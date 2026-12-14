import 'package:flutter/services.dart';

/// System document picker for the backup file (iCloud Drive or 「このiPhone内」).
class BackupFiles {
  const BackupFiles();

  static const _channel = MethodChannel('jp.mitsumori.app/backup_files');

  /// True when the user saved the file, false when they canceled.
  Future<bool> save(String path) async {
    final saved = await _channel.invokeMethod<bool>('save', {'path': path});
    return saved ?? false;
  }

  /// The picked file's text, or null when canceled.
  Future<String?> open() => _channel.invokeMethod<String>('open');
}
