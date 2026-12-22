import 'dart:async';

import 'package:flutter/material.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/feature/server/transfer/profile_file_reader.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';

typedef ProfileReadCallback = Future<void> Function(TransferResult profile);

/// One instance for the TV navigation. It owns the picker, retries and external
/// VIEW notification until the consumer's preview finishes. No persistence.
final class ProfileFileImport {
  final _reader = const ProfileFileReader();
  bool _busy = false;
  bool _disposed = false;
  bool _externalPending = false;
  BuildContext? _externalContext;
  ProfileReadCallback? _externalCallback;

  /// Call after the TV navigator is mounted. Pulls an external VIEW that
  /// arrived before Dart was ready and listens for later VIEW notifications.
  void attachExternal(BuildContext context, ProfileReadCallback onRead) {
    if (_disposed) return;
    _externalContext = context;
    _externalCallback = onRead;
    ProfileFileReader.channel.setMethodCallHandler((call) async {
      if (call.method == 'externalAvailable') {
        _externalPending = true;
        unawaited(_drainExternal());
      }
    });
    _externalPending = true;
    unawaited(_drainExternal());
  }

  /// Consumer is called only with a fully decoded, still unpersisted result.
  Future<void> pick(BuildContext context, ProfileReadCallback onRead) => _run(context, onRead, _reader.open);

  Future<void> _drainExternal() async {
    final context = _externalContext;
    final callback = _externalCallback;
    if (_busy || _disposed || !_externalPending || context == null || !context.mounted || callback == null) return;
    _externalPending = false;
    await _run(context, callback, _reader.takeExternal);
  }

  Future<void> _run(
    BuildContext context,
    ProfileReadCallback onRead,
    Future<ProfileReadResult> Function() firstRead,
  ) async {
    if (_busy || _disposed || !context.mounted) return;
    _busy = true;
    final origin = FocusManager.instance.primaryFocus;
    var delivered = false;
    try {
      var result = await firstRead();
      while (!_disposed) {
        if (!context.mounted) return;
        if (result is ProfileReadReady) {
          delivered = true;
          await onRead(result.profile);
          return;
        }
        final status = result as ProfileReadStatus;
        if (status == ProfileReadStatus.none || status == ProfileReadStatus.cancelled) return;
        if (!await _retryDialog(context, status) || _disposed || !context.mounted) return;
        result = await _reader.open();
      }
    } finally {
      _busy = false;
      final focusContext = origin?.context;
      if (!delivered &&
          !_disposed &&
          context.mounted &&
          focusContext != null &&
          focusContext.mounted &&
          (ModalRoute.of(focusContext)?.isCurrent ?? true) &&
          origin!.canRequestFocus) {
        origin.requestFocus();
      }
      if (_externalPending) unawaited(_drainExternal());
    }
  }

  Future<bool> _retryDialog(BuildContext context, ProfileReadStatus status) async {
    final ln = context.ln;
    final message = switch (status) {
      ProfileReadStatus.unavailable => ln.transferReadUnavailable,
      ProfileReadStatus.denied => ln.transferReadDenied,
      ProfileReadStatus.tooLarge => ln.transferReadTooLarge,
      ProfileReadStatus.invalid => ln.transferReadInvalid,
      ProfileReadStatus.unsupported => ln.transferReadUnsupported,
      ProfileReadStatus.unknownVersion => ln.transferReadVersion,
      _ => ln.transferReadFailed,
    };
    return await showDialog<bool>(
          context: context,
          requestFocus: true,
          traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
          builder: (context) => AlertDialog(
            title: Text(context.ln.transferReadFile),
            content: Text(message),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(context.ln.cancel),
              ),
              FilledButton(
                autofocus: true,
                onPressed: () => Navigator.pop(context, true),
                child: Text(context.ln.transferChooseAnother),
              ),
            ],
          ),
        ) ??
        false;
  }

  void dispose() {
    _disposed = true;
    _externalPending = false;
    if (_externalContext != null) ProfileFileReader.channel.setMethodCallHandler(null);
    _externalContext = null;
    _externalCallback = null;
  }
}
