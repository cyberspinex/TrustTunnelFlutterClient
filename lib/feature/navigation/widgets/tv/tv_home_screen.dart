import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/data/model/vpn_state.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_controls.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_home_status.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_remote.dart';
import 'package:trusttunnel/feature/routing/app_vpn/app_vpn_platform.dart';
import 'package:trusttunnel/feature/server/servers/widget/scope/servers_scope_controller.dart';
import 'package:trusttunnel/feature/vpn/widgets/vpn_scope_controller.dart';

enum _HomeAction { wait, check, reloadServers, read, chooseServer, chooseApps, connect, disconnect }

class TvHomeScreen extends StatefulWidget {
  const TvHomeScreen({
    super.key,
    required this.vpn,
    required this.servers,
    required this.operationErrors,
    required this.openServers,
    required this.openAppVpn,
    required this.openSettings,
    required this.readProfile,
  });

  final VpnScopeController vpn;
  final ServersScopeController servers;
  final Listenable operationErrors;
  final Future<void> Function() openServers;
  final Future<void> Function() openAppVpn;
  final Future<void> Function() openSettings;
  final Future<void> Function() readProfile;

  @override
  State<TvHomeScreen> createState() => _TvHomeScreenState();
}

class _TvHomeScreenState extends State<TvHomeScreen> with WidgetsBindingObserver {
  final _focus = [
    for (final label in ['VPN', 'Servers', 'App VPN', 'Settings']) FocusNode(debugLabel: label),
  ];
  late final _updates = Listenable.merge([widget.vpn, widget.vpn.configurationChanges, widget.servers, _focus.first]);
  late final StreamSubscription<Object?> _events;
  TvHomeStatus? _status;
  _HomeAction? _pending;
  int? _submittedRevision;
  Timer? _commandTimeout;
  bool _checking = true;
  bool _navigating = false;
  bool _commandFailed = false;
  int _readId = 0;
  ({LogicalKeyboardKey key, int index, _HomeAction action})? _pressed;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.operationErrors.addListener(_onOperationError);
    _events = AppVpnPlatform.changes.listen((_) => _refresh(), onError: (_) => _refresh());
    unawaited(_refresh());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _pressed = null;
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh({bool showProgress = false}) async {
    final request = ++_readId;
    if (showProgress) setState(() => _checking = true);
    TvHomeStatus? status;
    try {
      final result = await AppVpnPlatform.methods
          .invokeMapMethod<String, Object?>('tvStatus')
          .timeout(const Duration(seconds: 5));
      if (result != null) status = TvHomeStatus(result);
    } on Object {
      // Unknown is an explicit state. In particular, a failed read is never a disconnected VPN.
    }
    if (!mounted || request != _readId) return;
    setState(() {
      _checking = false;
      _status = status;
      if (status != null && _pending != null && _nativeAccepted(status)) _clearPending();
    });
  }

  bool _nativeAccepted(TvHomeStatus status) {
    if (!status.isKnown || status.revision == _submittedRevision) return false;
    if (status.stage != TvVpnStage.idle) {
      return _pending == _HomeAction.connect || status.stage == TvVpnStage.stopping;
    }
    return _pending == _HomeAction.connect
        ? status.state != VpnState.disconnected || status.connectionError != null || status.serviceError != null
        : status.state == VpnState.disconnected || status.connectionError == 'stopFailed';
  }

  void _clearPending() {
    _commandTimeout?.cancel();
    _pending = null;
  }

  void _onOperationError() {
    if (_pending != null) {
      setState(() {
        _clearPending();
        _commandFailed = true;
      });
    }
    unawaited(_refresh());
  }

  _HomeAction get _action {
    final status = _status;
    if (_checking || _pending != null || widget.vpn.isExitProcessing) return _HomeAction.wait;
    if (status == null || !status.isKnown) return _HomeAction.check;
    if (status.stage != TvVpnStage.idle || status.state == VpnState.connecting) return _HomeAction.wait;
    final disconnected = status.state == VpnState.disconnected;
    // The existing controller owns the command. Do not start or stop against a stale controller snapshot.
    if (disconnected != (widget.vpn.state == VpnState.disconnected)) return _HomeAction.check;
    if (!disconnected) return _HomeAction.disconnect;
    if (widget.servers.loading) return _HomeAction.wait;
    if (widget.servers.error != null) return _HomeAction.reloadServers;
    if (widget.servers.servers.isEmpty) return _HomeAction.read;
    final selected = widget.servers.selectedServer;
    if (selected == null) return _HomeAction.chooseServer;
    if (status.rulesError != null || status.saved == null) return _HomeAction.chooseApps;
    if (widget.vpn.isConfigurationLoading) return _HomeAction.wait;
    if (!widget.vpn.canStartUsing(selected.id)) return _HomeAction.chooseServer;
    return _HomeAction.connect;
  }

  void _submit(_HomeAction action, String? serverId) {
    setState(() {
      // Discard any read begun before this command. Stage changes publish a fresh snapshot.
      _readId++;
      _pending = action;
      _submittedRevision = _status?.revision;
      _commandFailed = false;
    });
    _commandTimeout = Timer(const Duration(seconds: 10), () {
      setState(() {
        _clearPending();
        _status = null;
      });
      unawaited(_refresh(showProgress: true));
    });
    if (action == _HomeAction.connect) {
      widget.vpn.connectToServer(serverId!, onlyIfIdle: true);
    } else {
      widget.vpn.disconnect();
    }
  }

  void _activatePrimary() {
    if (_navigating) return;
    final action = _action;
    switch (action) {
      case _HomeAction.wait:
        return;
      case _HomeAction.check:
        unawaited(_refresh(showProgress: true));
      case _HomeAction.reloadServers:
        widget.servers.fetchServers();
      case _HomeAction.read:
        _open(0, widget.readProfile);
      case _HomeAction.chooseServer:
        _open(0, _chooseServer);
      case _HomeAction.chooseApps:
        _open(0, widget.openAppVpn);
      case _HomeAction.connect:
      case _HomeAction.disconnect:
        _submit(action, widget.servers.selectedServer?.id);
    }
  }

  Future<void> _chooseServer() async {
    final choices = widget.servers.servers;
    final selected = await showTvDialog<String>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(context.ln.tvChooseServer),
        children: [
          for (final (index, server) in choices.indexed)
            TvButton(
              label: server.serverData.name,
              autofocus: index == 0,
              onPressed: () => Navigator.pop(context, server.id),
            ),
        ],
      ),
    );
    if (mounted && selected != null && widget.servers.servers.any((server) => server.id == selected)) {
      widget.servers.selectServer(selected);
    }
  }

  void _open(int index, Future<void> Function() open) {
    if (_navigating) return;
    _navigating = true;
    _pressed = null;
    unawaited(
      open().whenComplete(() {
        if (!mounted) return;
        _navigating = false;
        _focus[index].requestFocus();
        unawaited(_refresh());
      }),
    );
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    final index = _focus.indexWhere((node) => node.hasPrimaryFocus);
    if (index < 0) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) _pressed = (key: key, index: index, action: _action);
      if (event is KeyUpEvent) {
        final pressed = _pressed;
        _pressed = null;
        if (pressed?.key == key && pressed?.index == index && !_navigating) {
          switch (index) {
            case 0:
              if (pressed!.action == _action) _activatePrimary();
            case 1:
              _open(1, widget.openServers);
            case 2:
              _open(2, widget.openAppVpn);
            case 3:
              _open(3, widget.openSettings);
          }
        }
      }
      return KeyEventResult.handled;
    }
    final next = switch (key) {
      LogicalKeyboardKey.arrowUp => 0,
      LogicalKeyboardKey.arrowDown => index == 0 ? 2 : index,
      LogicalKeyboardKey.arrowLeft => index > 1 ? index - 1 : index,
      LogicalKeyboardKey.arrowRight => index > 0 && index < 3 ? index + 1 : index,
      _ => null,
    };
    if (next == null) return KeyEventResult.ignored;
    if (event is! KeyUpEvent && next != index) {
      _pressed = null;
      _focus[next].requestFocus();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _updates,
    builder: (context, _) => _buildHome(context),
  );

  Widget _buildHome(BuildContext context) {
    final ln = context.ln;
    final status = _status;
    final state = status?.isKnown == true ? status!.state : null;
    final disconnected = state == VpnState.disconnected;
    final compact = MediaQuery.sizeOf(context).height < 450;
    final selected = widget.servers.selectedServer;
    final activeId = widget.vpn.activeServerId;
    final active = state == null || disconnected
        ? null
        : widget.servers.servers.firstWhereOrNull((server) => server.id == activeId);
    final action = _action;
    final preparing = _pending == _HomeAction.connect;
    final (label, icon) = switch (status?.stage) {
      TvVpnStage.permission => (ln.tvVpnPermission, Icons.security_outlined),
      TvVpnStage.stopping => (ln.tvVpnStopping, Icons.hourglass_empty),
      TvVpnStage.preparing || TvVpnStage.starting => (ln.trayStatusConnecting, Icons.sync),
      _ when _pending == _HomeAction.disconnect => (ln.tvVpnStopping, Icons.hourglass_empty),
      _ when preparing => (ln.trayStatusConnecting, Icons.sync),
      _ when _checking || (disconnected && (widget.servers.loading || widget.vpn.isConfigurationLoading)) => (
        ln.tvCheckingStatus,
        Icons.sync,
      ),
      _ => switch (state) {
        null => (ln.tvUnknownStatus, Icons.help_outline),
        VpnState.disconnected => (ln.appVpnDisconnected, Icons.power_off_outlined),
        VpnState.connecting => (ln.trayStatusConnecting, Icons.sync),
        VpnState.connected => (ln.appVpnConnected, Icons.check_circle_outline),
        VpnState.waitingForNetwork => (ln.vpnWaitingForNetwork, Icons.signal_wifi_off),
        VpnState.waitingForRecovery => (ln.vpnWaitingForRecovery, Icons.hourglass_empty),
        VpnState.recovering => (ln.vpnRecovering, Icons.sync),
      },
    };
    final error = switch (status?.connectionError) {
      _ when action == _HomeAction.chooseApps && status?.rulesError != null => _ruleError(context, status!.rulesError!),
      'permissionDenied' => ln.tvVpnPermissionDenied,
      'permissionFailed' => ln.tvVpnPermissionFailed,
      'stopFailed' => ln.tvVpnStopError,
      String() => ln.appVpnOperationError,
      _ when _commandFailed => ln.appVpnOperationError,
      _ when status?.rulesError != null => _ruleError(context, status!.rulesError!),
      _ when disconnected && status?.serviceError != null => _ruleError(context, status!.serviceError!),
      _ when action == _HomeAction.reloadServers || (action == _HomeAction.chooseServer && selected != null) =>
        ln.tvServerSetupError,
      _ => null,
    };
    final title = state == null
        ? selected?.serverData.name ?? ln.tvUnknownServer
        : disconnected
        ? selected?.serverData.name ?? (action == _HomeAction.read ? ln.addServer : ln.tvChooseServer)
        : active?.serverData.name ?? ln.tvUnknownServer;
    final next = !disconnected && state != null && selected != null && activeId != selected.id ? selected : null;
    final actionLabel = switch (action) {
      _HomeAction.wait => label,
      _HomeAction.check => ln.tvCheckStatus,
      _HomeAction.reloadServers => ln.tryAgain,
      _HomeAction.read => ln.tvReadProfile,
      _HomeAction.chooseServer => ln.tvChooseServer,
      _HomeAction.chooseApps => ln.tvChooseApps,
      _HomeAction.connect => error == null ? ln.connect : ln.tryAgain,
      _HomeAction.disconnect => ln.disconnect,
    };
    return Focus(
      canRequestFocus: false,
      onKeyEvent: _onKey,
      child: Scaffold(
        primary: false,
        body: Column(
          children: [
            Expanded(
              flex: compact ? 5 : 1,
              child: _HomePanel(
                leading: true,
                children: [
                  TvConnectionTitle(title, maxLines: compact ? 1 : 2),
                  TvStatus(label: label, icon: icon),
                ],
              ),
            ),
            Focus(
              autofocus: true,
              focusNode: _focus.first,
              child: ExcludeFocus(
                child: TvButton(
                  label: actionLabel,
                  icon: action == _HomeAction.read ? Icons.file_open_outlined : Icons.power_settings_new,
                  primary: true,
                  highlighted: _focus.first.hasPrimaryFocus,
                  onPressed: action == _HomeAction.wait ? null : _activatePrimary,
                ),
              ),
            ),
            Expanded(
              flex: compact ? 4 : 1,
              child: _HomePanel(
                leading: false,
                children: [
                  if (error != null) Text(error, textAlign: TextAlign.center),
                  if (next != null) Text('${ln.tvNextServer} · ${next.serverData.name}', textAlign: TextAlign.center),
                  Text(
                    action == _HomeAction.read
                        ? ln.tvProfileFileHint
                        : _ruleLabel(
                            context,
                            disconnected ? status?.saved : status?.applied,
                            disconnected ? status?.nextCount : status?.activeCount,
                          ),
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                  if (!disconnected && status?.hasPendingRules == true)
                    Text(ln.appVpnPending, textAlign: TextAlign.center),
                ],
              ),
            ),
          ],
        ),
        bottomNavigationBar: Row(
          children: [
            for (final (i, (name, icon, open)) in [
              (ln.servers, Icons.dns_outlined, widget.openServers),
              (ln.tvAppVpn, Icons.alt_route, widget.openAppVpn),
              (ln.settings, Icons.settings_outlined, widget.openSettings),
            ].indexed)
              Expanded(
                child: TvButton(label: name, icon: icon, focusNode: _focus[i + 1], onPressed: () => _open(i + 1, open)),
              ),
          ],
        ),
      ),
    );
  }

  String _ruleLabel(BuildContext context, TvAppRule? rule, int? count) {
    final ln = context.ln;
    if (rule == null) return ln.tvUnknownAppRule;
    final mode = !rule.enabled
        ? ln.appVpnOff
        : rule.bypass
        ? ln.appVpnExclude
        : ln.appVpnInclude;
    return [ln.tvAppVpn, mode, if (rule.enabled && count != null) '$count'].join(' · ');
  }

  String _ruleError(BuildContext context, String reason) => switch (reason) {
    'empty' => context.ln.appVpnEmpty,
    'storage' || 'version' => context.ln.appVpnStorageError,
    'group' => context.ln.appVpnSharedError,
    'package' || 'self' => context.ln.appVpnPackageError,
    _ => context.ln.appVpnOperationError,
  };

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.operationErrors.removeListener(_onOperationError);
    unawaited(_events.cancel());
    _commandTimeout?.cancel();
    for (final focus in _focus) {
      focus.dispose();
    }
    super.dispose();
  }
}

class _HomePanel extends StatelessWidget {
  const _HomePanel({required this.leading, required this.children});

  final bool leading;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Align(
    alignment: leading ? Alignment.bottomCenter : Alignment.topCenter,
    child: SingleChildScrollView(
      primary: false,
      reverse: leading,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Column(mainAxisSize: MainAxisSize.min, spacing: 4, children: children),
    ),
  );
}
