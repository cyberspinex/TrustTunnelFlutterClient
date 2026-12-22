import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:trusttunnel/data/model/server.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/data/repository/auto_connect_on_launch_settings_repository.dart';
import 'package:trusttunnel/data/repository/server_repository.dart';
import 'package:trusttunnel/feature/server/servers/controller/servers_controller.dart';
import 'package:trusttunnel/feature/server/servers/controller/servers_states.dart';

void main() {
  test('removal waits for the session recheck and clears the deleted launch target', () async {
    final repository = _ServerRepository();
    final launchTarget = _LaunchTarget('a');
    final controller = _controller(repository, launchTarget);
    addTearDown(controller.dispose);
    final gate = Completer<bool>();
    final checking = Completer<void>();

    final deletion = controller.deleteServer(
      serverId: 'a',
      canDelete: () {
        checking.complete();
        return gate.future;
      },
    );
    await checking.future;
    expect(controller.state.loading, isTrue);
    expect(repository.removed, isEmpty);
    expect(launchTarget.id, 'a');
    gate.complete(true);

    expect(await deletion, isTrue);
    expect(repository.removed, ['a']);
    expect(controller.state.servers.map((server) => server.id), ['b']);
    expect(controller.state.selectedServer, isNull);
    expect(launchTarget.id, isNull);
  });

  test('a rejected session recheck preserves both the profile and the launch target', () async {
    final repository = _ServerRepository();
    final launchTarget = _LaunchTarget('a');
    final controller = _controller(repository, launchTarget);
    addTearDown(controller.dispose);
    expect(await controller.deleteServer(serverId: 'a', canDelete: () async => false), isFalse);
    expect(repository.removed, isEmpty);
    expect(controller.state.selectedServer?.id, 'a');
    expect(controller.state.loading, isFalse);
    expect(launchTarget.id, 'a');
  });

  test('removing an unrelated profile preserves the selected server and launch target', () async {
    final repository = _ServerRepository();
    final launchTarget = _LaunchTarget('a');
    final controller = _controller(repository, launchTarget);
    addTearDown(controller.dispose);
    expect(await controller.deleteServer(serverId: 'b', canDelete: () async => true), isTrue);
    expect(repository.removed, ['b']);
    expect(controller.state.selectedServer?.id, 'a');
    expect(launchTarget.id, 'a');
  });
}

ServersController _controller(_ServerRepository repository, _LaunchTarget target) => ServersController(
  repository: repository,
  autoConnectOnLaunchSettingsRepository: target,
  initialState: ServersState.idle(
    servers: [
      Server(
        id: 'a',
        serverData: const ServerData.empty(name: 'A', selected: true),
      ),
      Server(
        id: 'b',
        serverData: const ServerData.empty(name: 'B'),
      ),
    ],
  ),
);

class _ServerRepository extends Fake implements ServerRepository {
  final removed = <String>[];

  @override
  Future<void> removeServer({required String serverId}) async => removed.add(serverId);
}

class _LaunchTarget extends Fake implements AutoConnectOnLaunchSettingsRepository {
  _LaunchTarget(this.id);

  String? id;

  @override
  Future<String?> getLastServerId() async => id;

  @override
  Future<void> setLastServerId(String? serverId) async => id = serverId;
}
