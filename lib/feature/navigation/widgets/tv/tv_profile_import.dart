import 'package:flutter/material.dart';
import 'package:trusttunnel/common/router/app_routes.dart';
import 'package:trusttunnel/feature/navigation/widgets/navigation_route_observer.dart';
import 'package:trusttunnel/feature/server/transfer/profile_file_import.dart';
import 'package:trusttunnel/feature/server/transfer/profile_preview.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';

/// One reader for the lifetime of the TV navigator, including file-manager
/// intents arriving before the first frame or while a picker is open.
final class TvProfileImport {
  TvProfileImport(this.routes, {this.preview = previewProfile});

  final NavigationRouteObserver routes;
  final Future<bool> Function(BuildContext, TransferResult) preview;
  final primaryFocus = FocusNode(debugLabel: 'VPN');
  final _files = ProfileFileImport();

  void attach(BuildContext context) => _files.attachExternal(context, (result) => _show(context, result));

  Future<void> pick(BuildContext context) => _files.pick(context, (result) => _show(context, result));

  Future<void> _show(BuildContext context, TransferResult result) async {
    final origin = FocusManager.instance.primaryFocus;
    final selected = await preview(context, result);
    if (!context.mounted) return;
    if (!selected) {
      final owner = origin?.context;
      if (owner != null && owner.mounted && ModalRoute.isCurrentOf(owner) == true && origin!.canRequestFocus) {
        origin.requestFocus();
      }
      return;
    }
    // Close only our list. An external VIEW must not discard an open editor.
    if (routes.currentName == AppRoutes.servers.name) {
      routes.navigator?.pop();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (context.mounted && routes.currentName == AppRoutes.tvHome.name && primaryFocus.context != null) {
        primaryFocus.requestFocus();
      }
    });
  }

  void dispose() {
    _files.dispose();
    primaryFocus.dispose();
  }
}
