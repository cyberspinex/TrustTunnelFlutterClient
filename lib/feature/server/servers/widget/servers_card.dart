import 'package:flutter/material.dart';
import 'package:trusttunnel/common/extensions/context_extensions.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/data/model/server.dart';
import 'package:trusttunnel/data/model/vpn_state.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_controls.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_layout.dart';
import 'package:trusttunnel/feature/server/servers/widget/servers_card_connection_button.dart';
import 'package:trusttunnel/feature/server/servers/widget/servers_card_menu_button.dart';
import 'package:trusttunnel/feature/vpn/widgets/vpn_scope.dart';
import 'package:trusttunnel/feature/vpn/widgets/vpn_scope_controller.dart';
import 'package:trusttunnel/widgets/common/custom_list_tile_separated.dart';

class ServersCard extends StatefulWidget {
  final Server server;
  final VoidCallback? onShare;
  final VoidCallback onCopyLink;
  final VoidCallback onDuplicate;
  final VoidCallback onEdit;

  const ServersCard({
    super.key,
    required this.server,
    required this.onCopyLink,
    required this.onDuplicate,
    required this.onEdit,
    this.onShare,
  });

  @override
  State<ServersCard> createState() => _ServersCardState();
}

class _ServersCardState extends State<ServersCard> {
  late VpnScopeController _vpnController;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();

    _vpnController = VpnScope.vpnControllerOf(context);
  }

  @override
  Widget build(BuildContext context) {
    final vpnConnectionState = _vpnController.state;
    final vpnManagerState = _vpnController.activeServerId == widget.server.id
        ? vpnConnectionState
        : VpnState.disconnected;

    final menu = ServersCardMenuButton(
      onShare: widget.onShare,
      onCopyLink: widget.onCopyLink,
      onDuplicate: widget.onDuplicate,
    );
    if (TvLayout.contains(context)) {
      return _buildTvCard(context, vpnManagerState, menu);
    }
    return CustomListTileSeparated(
      title: widget.server.serverData.name,
      titleStyle: context.textTheme.titleSmall,
      subtitle: widget.server.serverData.ipAddress,
      onTileTap: widget.onEdit,
      actionBeforeDivider: menu,
      trailing: ServersCardConnectionButton(vpnManagerState: vpnManagerState, onPressed: _toggleConnection),
    );
  }

  Widget _buildTvCard(BuildContext context, VpnState state, Widget menu) {
    final ln = context.ln;
    final data = widget.server.serverData;
    final (label, icon) = switch (state) {
      VpnState.connected => (ln.trayStatusConnected, Icons.check_circle_outline),
      VpnState.disconnected => (ln.trayStatusDisconnected, Icons.power_off_outlined),
      VpnState.connecting => (ln.trayStatusConnecting, Icons.sync),
      VpnState.waitingForNetwork => (ln.vpnWaitingForNetwork, Icons.signal_wifi_off),
      VpnState.waitingForRecovery => (ln.vpnWaitingForRecovery, Icons.hourglass_empty),
      VpnState.recovering => (ln.vpnRecovering, Icons.sync),
    };
    final isDisconnected = state == VpnState.disconnected;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Column(
        children: [
          Row(
            children: [
              Expanded(
                child: TvButton(
                  label: data.name,
                  detail: data.ipAddress,
                  selected: data.selected,
                  onPressed: widget.onEdit,
                ),
              ),
              menu,
            ],
          ),
          Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 16,
            children: [
              TvStatus(label: label, icon: icon),
              TvButton(
                label: isDisconnected ? ln.connect : ln.disconnect,
                icon: Icons.power_settings_new,
                onPressed: _toggleConnection,
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _toggleConnection() {
    final running = _vpnController.state != VpnState.disconnected;
    if (_vpnController.activeServerId == widget.server.id && running) {
      _vpnController.disconnect();
    } else {
      _vpnController.selectAndConnectToServer(widget.server.id);
    }
  }
}
