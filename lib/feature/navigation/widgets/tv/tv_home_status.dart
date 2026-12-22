import 'package:flutter/foundation.dart';
import 'package:trusttunnel/data/model/vpn_state.dart';

enum TvVpnStage { idle, preparing, permission, starting, stopping, unknown }

typedef TvAppRule = ({bool enabled, bool bypass, Set<String> packages});

final class TvHomeStatus {
  TvHomeStatus(Map<String, Object?> data)
    : state = switch (data['state']) {
        'CONNECTED' => VpnState.connected,
        'CONNECTING' => VpnState.connecting,
        'DISCONNECTED' => VpnState.disconnected,
        'WAITING_FOR_NETWORK' => VpnState.waitingForNetwork,
        'WAITING_FOR_RECOVERY' => VpnState.waitingForRecovery,
        'RECOVERING' => VpnState.recovering,
        _ => null,
      },
      stage = switch (data['stage']) {
        'IDLE' => TvVpnStage.idle,
        'PROFILE' => TvVpnStage.preparing,
        'PERMISSION' => TvVpnStage.permission,
        'STARTING' => TvVpnStage.starting,
        'STOPPING' => TvVpnStage.stopping,
        _ => TvVpnStage.unknown,
      },
      saved = _rule(data['rules']),
      applied = _rule(data['applied']),
      activeCount = (data['effective'] as List<Object?>?)?.length,
      nextCount = data['nextCount'] as int?,
      rulesError = (data['storageError'] ?? data['validationError']) as String?,
      serviceError = data['error'] as String?,
      revision = data['connectionRevision'] as int?,
      connectionError = data['connectionError'] as String?;

  final VpnState? state;
  final TvVpnStage stage;
  final TvAppRule? saved;
  final TvAppRule? applied;
  final int? activeCount;
  final int? nextCount;
  final String? rulesError;
  final String? serviceError;
  final String? connectionError;
  final int? revision;

  bool get isKnown => state != null && stage != TvVpnStage.unknown && revision != null;

  bool get hasPendingRules {
    final running = applied;
    final next = saved;
    return running != null &&
        next != null &&
        (running.enabled != next.enabled ||
            (running.enabled && (running.bypass != next.bypass || !setEquals(running.packages, next.packages))));
  }

  static TvAppRule? _rule(Object? value) => switch (value) {
    {'enabled': final bool enabled, 'bypass': final bool bypass, 'packages': final List<Object?> packages} => (
      enabled: enabled,
      bypass: bypass,
      packages: packages.cast<String>().toSet(),
    ),
    _ => null,
  };
}
