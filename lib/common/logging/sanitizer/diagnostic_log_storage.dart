import 'package:adguard_logger/adguard_logger.dart';
import 'package:trusttunnel/common/logging/sanitizer/log_sanitizer.dart';

/// FileLogAppender reads each rotation directly, bypassing AppLogger.
/// Reapply the unconditional rules to the export copy only.
final class DiagnosticLogStorage extends FileLogStorage {
  @override
  Future<String?> readLogData(String path, {Duration? modifiedDuration}) async {
    final text = await super.readLogData(path, modifiedDuration: modifiedDuration);
    return text == null ? null : LogSanitizer.maskSecrets(text);
  }
}
