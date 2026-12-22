import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:trusttunnel/common/extensions/context_extensions.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';

/// One export at a time, including the warning and Android document picker.
/// Works with an immutable snapshot of the saved server and never updates it.
final class ProfileFileExport {
  static const _channel = MethodChannel('trusttunnel/profile_document');
  bool _busy = false;

  Future<void> save(BuildContext context, ServerData profile) async {
    if (_busy) return;
    _busy = true;
    try {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.ln.transferSaveToFile),
          content: Text(context.ln.transferCredentialsWarning),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.ln.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.ln.save),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;

      final Uint8List bytes;
      try {
        bytes = const ProfileTransfer().encode(profile);
      } catch (_) {
        context.showInfoSnackBar(message: context.ln.transferInvalidProfile);
        return;
      }

      String? result;
      try {
        result = await _channel.invokeMethod<String>('save', bytes);
      } catch (_) {
        // Do not surface platform exception details. The document may exist.
        result = 'possiblyIncomplete';
      } finally {
        bytes.fillRange(0, bytes.length, 0);
      }
      if (!context.mounted) return;
      final message = switch (result) {
        'saved' => context.ln.transferFileSaved,
        'cancelled' || 'busy' => null,
        'invalid' => context.ln.transferInvalidProfile,
        'unavailable' => context.ln.transferSaveUnavailable,
        _ => context.ln.transferIncompleteFile,
      };
      if (message != null) context.showInfoSnackBar(message: message);
    } finally {
      _busy = false;
    }
  }
}
