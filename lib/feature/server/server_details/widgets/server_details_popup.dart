import 'package:flutter/material.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_layout.dart';
import 'package:trusttunnel/feature/server/server_details/widgets/scope/server_details_scope.dart';
import 'package:trusttunnel/feature/server/server_details/widgets/server_details_view.dart';
import 'package:trusttunnel/feature/server/server_details/widgets/tv_server_details_view.dart';
import 'package:trusttunnel/widgets/scaffold_wrapper.dart';

class ServerDetailsPopUp extends StatelessWidget {
  final String? serverId;

  final ServerData? preloadedData;

  const ServerDetailsPopUp({
    super.key,
    this.serverId,
  }) : preloadedData = null;

  const ServerDetailsPopUp.preloaded({
    super.key,
    required this.preloadedData,
  }) : serverId = null;

  @override
  Widget build(BuildContext context) {
    final tv = TvLayout.contains(context);
    return ScaffoldWrapper(
      child: ServerDetailsScope(
        serverId: serverId,
        initialData: preloadedData,
        exactDraft: tv,
        child: tv ? const TvServerDetailsView() : const ServerDetailsView(),
      ),
    );
  }
}
