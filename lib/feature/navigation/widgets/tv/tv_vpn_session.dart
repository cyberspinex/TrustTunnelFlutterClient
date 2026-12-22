import 'package:collection/collection.dart';
import 'package:trusttunnel/data/model/server.dart';
import 'package:trusttunnel/data/model/vpn_state.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_home_status.dart';
import 'package:trusttunnel/feature/vpn/widgets/vpn_scope_controller.dart';

class TvVpnSession {
  TvVpnSession(this.status, this.vpn, this.servers);

  final TvHomeStatus? status;
  final VpnScopeController vpn;
  final List<Server> servers;

  VpnState? get state {
    final native = status?.isKnown == true ? status!.state : null;
    if (native == null || (native == VpnState.disconnected) != (vpn.state == VpnState.disconnected)) return null;
    return native;
  }

  Server? get active => state == null || state == VpnState.disconnected
      ? null
      : servers.firstWhereOrNull((server) => server.id == vpn.activeServerId);

  bool get idle =>
      state != null && state != VpnState.connecting && status?.stage == TvVpnStage.idle && !vpn.isExitProcessing;
  bool get settled => idle && !vpn.isChangingSession;
  bool get retryStop => idle && status?.connectionError == 'stopFailed';

  bool canChangeOfflineProfile(String id) =>
      settled && (state == VpnState.disconnected || (active != null && active!.id != id));
}
