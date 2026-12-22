import 'package:flutter/services.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';

sealed class ProfileReadResult {
  const ProfileReadResult();
}

final class ProfileReadReady extends ProfileReadResult {
  final TransferResult profile;

  const ProfileReadReady(this.profile);
}

enum ProfileReadStatus implements ProfileReadResult {
  none,
  cancelled,
  unavailable,
  denied,
  tooLarge,
  unreadable,
  invalid,
  unsupported,
  unknownVersion,
  busy,
}

/// Read a selected URI through Android. Only bytes and safe statuses cross the channel.
final class ProfileFileReader {
  static const channel = MethodChannel('trusttunnel/profile_document_read');

  const ProfileFileReader();

  Future<ProfileReadResult> open() => _read('open');

  Future<ProfileReadResult> takeExternal() => _read('takeExternal');

  Future<ProfileReadResult> _read(String method) async {
    Uint8List? bytes;
    try {
      final result = await channel.invokeMapMethod<String, Object?>(method);
      final raw = result?['bytes'];
      if (raw is Uint8List) bytes = raw;
      switch (result?['status']) {
        case 'read':
          if (bytes == null) return ProfileReadStatus.unreadable;
          return ProfileReadReady(await const ProfileTransfer().decode(bytes));
        case 'none':
          return ProfileReadStatus.none;
        case 'cancelled':
          return ProfileReadStatus.cancelled;
        case 'unavailable':
          return ProfileReadStatus.unavailable;
        case 'denied':
          return ProfileReadStatus.denied;
        case 'tooLarge':
          return ProfileReadStatus.tooLarge;
        case 'busy':
          return ProfileReadStatus.busy;
        default:
          return ProfileReadStatus.unreadable;
      }
    } on TransferError catch (error) {
      return switch (error) {
        TransferError.tooLarge => ProfileReadStatus.tooLarge,
        TransferError.unsupported => ProfileReadStatus.unsupported,
        TransferError.unknownVersion => ProfileReadStatus.unknownVersion,
        _ => ProfileReadStatus.invalid,
      };
    } on MissingPluginException {
      return ProfileReadStatus.unavailable;
    } catch (_) {
      // No filename, URI, bytes or platform/parser exception in UI or logs.
      return ProfileReadStatus.unreadable;
    } finally {
      bytes?.fillRange(0, bytes.length, 0);
    }
  }
}
