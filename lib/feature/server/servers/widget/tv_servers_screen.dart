import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:trusttunnel/common/extensions/context_extensions.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/common/router/app_routes.dart';
import 'package:trusttunnel/data/model/server.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/data/model/vpn_state.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_controls.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_home_status.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_remote.dart';
import 'package:trusttunnel/feature/routing/app_vpn/app_vpn_platform.dart';
import 'package:trusttunnel/feature/server/server_details/widgets/server_details_popup.dart';
import 'package:trusttunnel/feature/server/servers/widget/scope/servers_scope_controller.dart';
import 'package:trusttunnel/feature/vpn/widgets/vpn_scope_controller.dart';
import 'package:trusttunnel/widgets/custom_app_bar.dart';

class TvServersScreen extends StatefulWidget {
  const TvServersScreen({
    super.key,
    required this.servers,
    required this.vpn,
    required this.operationErrors,
    required this.readProfile,
    this.deepLinkData,
  });

  final ServersScopeController servers;
  final VpnScopeController vpn;
  final Listenable operationErrors;
  final Future<void> Function() readProfile;
  final ServerData? deepLinkData;

  @override
  State<TvServersScreen> createState() => _TvServersScreenState();
}

class _TvServersScreenState extends State<TvServersScreen> with WidgetsBindingObserver {
  final _status = ValueNotifier<TvHomeStatus?>(null);
  late final _updates = Listenable.merge([_status, widget.servers, widget.vpn, widget.vpn.configurationChanges]);
  late final StreamSubscription<Object?> _events;
  int _readId = 0;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _events = AppVpnPlatform.changes.listen((_) => _refresh(), onError: (_) => _refresh());
    unawaited(_refresh());
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      widget.servers.fetchServers();
      if (widget.deepLinkData != null) unawaited(_edit(preloaded: widget.deepLinkData));
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<TvHomeStatus?> _refresh({bool validateNext = false}) async {
    final request = ++_readId;
    final status = await TvHomeStatus.read(validateNext: validateNext);
    if (!mounted) return null;
    if (request == _readId) _status.value = status;
    // A routine refresh may finish during validation. Its connection revision
    // must agree before the earlier read can authorize a command.
    return request == _readId || (status != null && _status.value?.revision == status.revision) ? status : null;
  }

  Future<void> _open(Future<void> Function() open) async {
    if (_opening) return;
    _opening = true;
    try {
      await open();
    } finally {
      _opening = false;
    }
  }

  Future<void> _edit({String? id, ServerData? preloaded}) async {
    await context.push<void>(
      preloaded == null ? ServerDetailsPopUp(serverId: id) : ServerDetailsPopUp.preloaded(preloadedData: preloaded),
      route: AppRoutes.serverDetails,
    );
    if (mounted) widget.servers.fetchServers();
  }

  Future<void> _openCard(String serverId) async {
    final selected = await context.push<bool>(
      _TvServerCard(
        serverId: serverId,
        servers: widget.servers,
        vpn: widget.vpn,
        status: _status,
        changes: _updates,
        operationErrors: widget.operationErrors,
        refresh: _refresh,
        edit: () => _edit(id: serverId),
      ),
      route: AppRoutes.tvServerCard,
    );
    if (mounted && selected == true) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _updates,
    builder: (context, _) {
      final ln = context.ln;
      final servers = widget.servers.servers;
      final session = _Session(_status.value, widget.vpn, servers);
      return Scaffold(
        appBar: CustomAppBar(title: ln.servers, leadingIconType: AppBarLeadingIconType.back),
        body: ListView(
          padding: const EdgeInsets.all(8),
          children: [
            _SessionStatus(session: session, selected: widget.servers.selectedServer),
            if (widget.servers.loading) const LinearProgressIndicator(),
            if (widget.servers.error != null)
              TvButton(
                label: ln.tryAgain,
                detail: ln.tvServerSetupError,
                onPressed: widget.servers.loading ? null : widget.servers.fetchServers,
              ),
            for (final (index, server) in servers.indexed)
              TvButton(
                key: ValueKey(server.id),
                label: server.serverData.name,
                detail: _serverDetails(context, server, session),
                selected: server.serverData.selected,
                autofocus: index == 0,
                onPressed: () => _open(() => _openCard(server.id)),
              ),
            TvButton(
              label: ln.tvReadProfile,
              icon: Icons.file_open_outlined,
              autofocus: servers.isEmpty,
              onPressed: () => _open(widget.readProfile),
            ),
            TvButton(label: ln.addServer, icon: Icons.add, onPressed: () => _open(() => _edit())),
          ],
        ),
      );
    },
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    unawaited(_events.cancel());
    _status.dispose();
    super.dispose();
  }
}

class _Session {
  _Session(this.status, this.vpn, this.servers);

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

String _serverDetails(BuildContext context, Server server, _Session session) => [
  server.serverData.ipAddress,
  if (session.active?.id == server.id) context.ln.tvCurrentServer,
  if (server.serverData.selected) context.ln.tvDefaultServer,
].where((part) => part.isNotEmpty).join(' · ');

class _SessionStatus extends StatelessWidget {
  const _SessionStatus({required this.session, required this.selected});

  final _Session session;
  final Server? selected;

  @override
  Widget build(BuildContext context) {
    final ln = context.ln;
    final state = session.state;
    final label = switch (session.status?.stage) {
      TvVpnStage.permission => ln.tvVpnPermission,
      TvVpnStage.stopping => ln.tvVpnStopping,
      TvVpnStage.preparing || TvVpnStage.starting => ln.trayStatusConnecting,
      _ => switch (state) {
        null => ln.tvUnknownStatus,
        VpnState.disconnected => ln.appVpnDisconnected,
        VpnState.connected => ln.appVpnConnected,
        VpnState.connecting => ln.trayStatusConnecting,
        VpnState.waitingForRecovery => ln.vpnWaitingForRecovery,
        VpnState.recovering => ln.vpnRecovering,
        VpnState.waitingForNetwork => ln.vpnWaitingForNetwork,
      },
    };
    final active = state != null && state != VpnState.disconnected;
    final current = session.active?.serverData.name ?? ln.tvUnknownServer;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(active ? '$label · ${ln.tvCurrentServer} · $current' : label),
          if (selected != null) Text('${ln.tvNextServer} · ${selected!.serverData.name}'),
          if (session.status?.connectionErrorLabel(context) case final error?) Text(error),
        ],
      ),
    );
  }
}

class _TvServerCard extends StatefulWidget {
  const _TvServerCard({
    required this.serverId,
    required this.servers,
    required this.vpn,
    required this.status,
    required this.changes,
    required this.operationErrors,
    required this.refresh,
    required this.edit,
  });

  final String serverId;
  final ServersScopeController servers;
  final VpnScopeController vpn;
  final ValueListenable<TvHomeStatus?> status;
  final Listenable changes;
  final Listenable operationErrors;
  final Future<TvHomeStatus?> Function({required bool validateNext}) refresh;
  final Future<void> Function() edit;

  @override
  State<_TvServerCard> createState() => _TvServerCardState();
}

class _TvServerCardState extends State<_TvServerCard> {
  bool _busy = false;
  String? _message;
  Completer<bool>? _waitingForStop;

  _Session _session(TvHomeStatus? status) => _Session(status, widget.vpn, widget.servers.servers);

  void _report(String message) {
    if (mounted) setState(() => _message = message);
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await work();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<bool> _confirm(String title, Widget message, String action) async =>
      await showTvDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: message,
          scrollable: true,
          actions: [
            TvButton(
              label: context.ln.cancel,
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
            ),
            TvButton(label: action, onPressed: () => Navigator.pop(context, true)),
          ],
        ),
      ) ??
      false;

  Future<void> _chooseDefault() async {
    final status = await widget.refresh(validateNext: false);
    if (!mounted) return;
    if (!_session(status).settled) {
      _report(context.ln.tvServerStateChanged);
      return;
    }
    final done = Completer<bool>();
    widget.servers.selectServer(
      widget.serverId,
      onSelected: () => done.complete(true),
      onError: () => done.complete(false),
    );
    final selected = await done.future;
    if (!mounted) return;
    if (selected) {
      Navigator.of(context).pop(true);
    } else {
      _report(context.ln.tvServerSetupError);
    }
  }

  Future<void> _duplicate() async {
    final done = Completer<bool>();
    widget.servers.duplicateServer(
      serverId: widget.serverId,
      numberedName: context.ln.serverCopyNumberedName,
      onDuplicated: (_) => done.complete(true),
      onError: () => done.complete(false),
    );
    if (await done.future) {
      if (mounted) _report(context.ln.serverDuplicated);
    } else if (mounted) {
      _report(context.ln.tvServerSetupError);
    }
  }

  Future<void> _delete(Server server) async {
    final ln = context.ln;
    final accepted = await _confirm(
      ln.deleteServerDialogTitle,
      Text(server.serverData.name),
      ln.delete,
    );
    if (!mounted || !accepted) return;
    var sessionAllowsRemoval = false;
    final deleted = await widget.servers.deleteServer(
      serverId: server.id,
      canDelete: () async {
        final latest = await widget.refresh(validateNext: false);
        sessionAllowsRemoval = mounted && _session(latest).canChangeOfflineProfile(server.id);
        return sessionAllowsRemoval;
      },
    );
    if (!mounted) return;
    if (deleted) {
      Navigator.of(context).pop();
    } else {
      _report(sessionAllowsRemoval ? ln.tvServerSetupError : ln.tvStopBeforeDelete);
    }
  }

  Future<bool> _stop(_Session before, {bool retry = false}) async {
    final from = before.active?.id;
    if (from == null || (!before.settled && !(retry && before.retryStop))) return false;
    final done = _waitingForStop = Completer<bool>();
    final changes = widget.changes;
    final errors = widget.operationErrors;
    void finish(bool result) {
      if (!done.isCompleted) done.complete(result);
    }

    void check() {
      if (!mounted) return;
      final now = _session(widget.status.value);
      if (now.settled && now.state == VpnState.disconnected) finish(true);
      if (now.idle && now.active != null && now.active!.id != from) finish(false);
      if (now.retryStop && now.status?.revision != before.status?.revision) finish(false);
    }

    void failed() => finish(false);
    changes.addListener(check);
    errors.addListener(failed);
    try {
      if (!await widget.vpn.disconnectFromServer(from, retryFailedStop: retry)) return false;
      check();
      return await done.future.timeout(const Duration(seconds: 35), onTimeout: () => false);
    } finally {
      changes.removeListener(check);
      errors.removeListener(failed);
      _waitingForStop = null;
    }
  }

  Future<void> _stopCurrent() async {
    final before = _session(await widget.refresh(validateNext: false));
    if (!mounted) return;
    if (before.active?.id != widget.serverId) {
      _report(context.ln.tvServerStateChanged);
      return;
    }
    if (!await _stop(before, retry: before.retryStop) && mounted) {
      _report(widget.status.value?.connectionErrorLabel(context) ?? context.ln.tvVpnStopError);
    }
  }

  Future<void> _switchTo(Server server, Server active) async {
    final ln = context.ln;
    final title = ln.tvSwitchServer(server.serverData.name);
    if (!await _confirm(title, Text(ln.tvSwitchServerPrompt(active.serverData.name)), title) || !mounted) return;
    final before = _session(await widget.refresh(validateNext: true));
    if (!mounted) return;
    if (!before.settled || before.active?.id != active.id) {
      _report(ln.tvServerStateChanged);
      return;
    }
    if (!_targetIsReady(before.status, server.id)) return;
    if (!await _stop(before)) {
      if (mounted) _report(widget.status.value?.connectionErrorLabel(context) ?? ln.tvVpnStopError);
      return;
    }
    if (!mounted) return;
    final after = _session(await widget.refresh(validateNext: true));
    if (!mounted) return;
    if (!after.settled || after.state != VpnState.disconnected) {
      _report(ln.tvServerStateChanged);
      return;
    }
    if (!_targetIsReady(after.status, server.id)) return;
    widget.vpn.connectToServer(server.id, onlyIfIdle: true);
  }

  bool _targetIsReady(TvHomeStatus? status, String id) {
    if (status?.rulesError case final error?) {
      _report(TvHomeStatus.ruleErrorLabel(context, error));
      return false;
    }
    if (status?.nextCount == null || status?.saved == null || !widget.vpn.canStartUsing(id)) {
      _report(context.ln.tvServerSetupError);
      return false;
    }
    return true;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.changes,
    builder: (context, _) {
      final ln = context.ln;
      final session = _session(widget.status.value);
      final server = widget.servers.servers.firstWhereOrNull((server) => server.id == widget.serverId);
      final active = session.active;
      final current = active?.id == widget.serverId;
      final available = !_busy && !widget.servers.loading;
      final editable = session.canChangeOfflineProfile(widget.serverId);
      return PopScope(
        canPop: !_busy,
        child: Scaffold(
          appBar: CustomAppBar(
            title: ln.servers,
            leadingIconType: AppBarLeadingIconType.back,
            onBackPressed: () => Navigator.of(context).maybePop(),
          ),
          body: ListView(
            padding: const EdgeInsets.all(8),
            children: [
              _SessionStatus(session: session, selected: widget.servers.selectedServer),
              if (_message case final message?) Text(message),
              if (_busy) const LinearProgressIndicator(),
              if (server != null) ...[
                TvConnectionTitle(server.serverData.name),
                Text(_serverDetails(context, server, session), textAlign: TextAlign.center),
                TvButton(
                  label: ln.tvChooseDefault,
                  icon: Icons.flag_outlined,
                  selected: server.serverData.selected,
                  autofocus: !server.serverData.selected,
                  onPressed: available && session.settled && !server.serverData.selected
                      ? () => _run(_chooseDefault)
                      : null,
                ),
                if (active != null && !current)
                  TvButton(
                    label: ln.tvSwitchServer(server.serverData.name),
                    icon: Icons.swap_horiz,
                    onPressed: available && session.settled && widget.vpn.canStartUsing(server.id)
                        ? () => _run(() => _switchTo(server, active))
                        : null,
                  ),
                if (current)
                  TvButton(
                    label: ln.disconnect,
                    icon: Icons.power_off_outlined,
                    onPressed: available && (session.settled || session.retryStop) ? () => _run(_stopCurrent) : null,
                  ),
                TvButton(
                  label: ln.edit,
                  icon: Icons.edit_outlined,
                  onPressed: available && editable ? () => _run(widget.edit) : null,
                ),
                TvButton(
                  label: ln.duplicate,
                  icon: Icons.copy_outlined,
                  autofocus: server.serverData.selected,
                  onPressed: available ? () => _run(_duplicate) : null,
                ),
                TvButton(
                  label: ln.delete,
                  detail: editable ? null : ln.tvStopBeforeDelete,
                  icon: Icons.delete_outline,
                  onPressed: available && editable ? () => _run(() => _delete(server)) : null,
                ),
              ],
              TvButton(
                label: ln.tvCheckStatus,
                icon: Icons.refresh,
                onPressed: available
                    ? () => _run(() async {
                        await widget.refresh(validateNext: false);
                      })
                    : null,
              ),
            ],
          ),
        ),
      );
    },
  );

  @override
  void dispose() {
    final waiting = _waitingForStop;
    if (waiting != null && !waiting.isCompleted) waiting.complete(false);
    super.dispose();
  }
}
