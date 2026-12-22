import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/data/model/vpn_state.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_controls.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_home_status.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_layout.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_remote.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_text_input.dart';
import 'package:trusttunnel/feature/routing/app_vpn/app_vpn_platform.dart';
import 'package:trusttunnel/widgets/custom_app_bar.dart';
import 'package:trusttunnel/widgets/scaffold_wrapper.dart';

part 'tv_app_vpn_changes.dart';
part 'tv_app_vpn_view.dart';

class AppVpnScreen extends StatefulWidget {
  const AppVpnScreen({super.key, this.initialPackage, this.onPackageFocused});

  final String? initialPackage;
  final ValueChanged<String>? onPackageFocused;

  @override
  State<AppVpnScreen> createState() => _AppVpnScreenState();
}

class _Rules {
  _Rules(Map<Object?, Object?> data)
    : enabled = data['enabled'] as bool,
      bypass = data['bypass'] as bool,
      packages = Set<String>.from(data['packages'] as List),
      revision = data['revision'] as String;

  final bool enabled;
  final bool bypass;
  final Set<String> packages;
  final String revision;

  bool matches(_Rules other) =>
      enabled == other.enabled && (!enabled || (bypass == other.bypass && setEquals(packages, other.packages)));
}

class _App {
  _App(Map<Object?, Object?> data)
    : name = (data['label'] as String).trim().isEmpty ? data['package'] as String : data['label'] as String,
      package = data['package'] as String,
      uid = data['uid'] as int,
      system = data['system'] as bool;

  final String name;
  final String package;
  final int uid;
  final bool system;
}

class _AppVpnScreenState extends State<AppVpnScreen> with WidgetsBindingObserver {
  static const _methods = AppVpnPlatform.methods;
  late final StreamSubscription<dynamic> _events;
  Timer? _packageRefresh;
  bool? _isTv;
  TvHomeStatus? _status;
  Map<String, Object?>? _failedSave;
  Timer? _applyTimeout;
  String? _applyingRevision;
  bool _confirming = false;
  int _statusRequest = 0;
  int _catalogRequest = 0;
  _Rules? _saved;
  _Rules? _applied;
  Set<String> _effective = {};
  String? _storageError;
  String? _serviceError;
  String? _editError;
  String _state = 'DISCONNECTED';
  List<List<_App>>? _groups;
  bool _catalogFailed = false;
  bool _busy = false;
  final _searchController = TextEditingController();
  String _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _events = AppVpnPlatform.changes.listen((event) {
      if (event == 'packages') {
        _packageRefresh?.cancel();
        _packageRefresh = Timer(
          const Duration(milliseconds: 200),
          () {
            _loadCatalog();
            if (_isTv == true) _loadStatus();
          },
        );
      } else {
        _loadStatus();
      }
    }, onError: (_) => _loadStatus());
    _loadCatalog();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tv = TvLayout.contains(context);
    if (_isTv == tv) return;
    _isTv = tv;
    _loadStatus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _loadStatus();
      _loadCatalog();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _packageRefresh?.cancel();
    _applyTimeout?.cancel();
    _searchController.dispose();
    _events.cancel();
    super.dispose();
  }

  void _display(Map<String, Object?> snapshot) {
    final rules = snapshot['rules'];
    final applied = snapshot['applied'];
    _saved = rules is Map<Object?, Object?> ? _Rules(rules) : null;
    _applied = applied is Map<Object?, Object?> ? _Rules(applied) : null;
    _effective = Set<String>.from(snapshot['effective'] as List? ?? const []);
    _storageError = snapshot['storageError'] as String? ?? (_saved == null ? 'operation' : null);
    _serviceError = snapshot['error'] as String?;
    _state = snapshot['state'] as String? ?? 'UNKNOWN';
    if (_isTv != true) return;
    _status = TvHomeStatus(snapshot);
    if (_editError == 'session' && _status!.rulesError != null) _editError = null;
    if (_editError == 'unconfirmed' && _applied != null && _saved?.matches(_applied!) == true) {
      _editError = null;
    }
    if (_failedSave != null && _saved != null && _saved?.revision != _failedSave!['revision']) {
      _failedSave = null;
      _editError = 'changed';
    }
    if (_applyingRevision != null &&
        (_applied?.revision == _applyingRevision || _serviceError != null || _state == 'DISCONNECTED')) {
      _clearApply();
    }
  }

  void _clearApply() {
    _applyTimeout?.cancel();
    _applyingRevision = null;
  }

  Future<bool> _loadStatus() async {
    final request = ++_statusRequest;
    final tv = _isTv == true;
    try {
      final read = _methods.invokeMapMethod<String, Object?>(
        tv ? 'tvStatus' : 'status',
        tv ? {'validateNext': true} : null,
      );
      final snapshot = await (tv ? read.timeout(const Duration(seconds: 5)) : read);
      if (!mounted || request != _statusRequest) return false;
      if (snapshot == null) throw PlatformException(code: 'operation');
      setState(() => _display(snapshot));
      return true;
    } on Object catch (error) {
      if (mounted && request == _statusRequest) {
        setState(() {
          _status = null;
          _storageError = error is PlatformException ? error.code : 'operation';
          _applied = null;
        });
      }
      return false;
    }
  }

  Future<void> _loadCatalog() async {
    final request = ++_catalogRequest;
    try {
      final data = await _methods.invokeListMethod<dynamic>('catalog') ?? [];
      final byUid = <int, List<_App>>{};
      for (final item in data.cast<Map<Object?, Object?>>()) {
        final app = _App(item);
        (byUid[app.uid] ??= []).add(app);
      }
      int compare(_App a, _App b) {
        final label = a.name.toLowerCase().compareTo(b.name.toLowerCase());
        return label == 0 ? a.package.compareTo(b.package) : label;
      }

      final groups = byUid.values.toList();
      for (final group in groups) {
        group.sort(compare);
      }
      groups.sort((a, b) => compare(a.first, b.first));
      if (mounted && request == _catalogRequest)
        setState(() {
          _groups = groups;
          _catalogFailed = false;
        });
    } on PlatformException {
      if (mounted && request == _catalogRequest)
        setState(() {
          _groups = null;
          _catalogFailed = true;
        });
    }
  }

  String _message(String reason) {
    final ln = context.ln;
    return switch (reason) {
      'session' => ln.tvServerStateChanged,
      'unconfirmed' => ln.tvAppsUnconfirmed,
      'empty' => ln.appVpnEmpty,
      'group' => ln.appVpnSharedError,
      'storage' || 'version' => ln.appVpnStorageError,
      'write' => ln.appVpnWriteError,
      'changed' => ln.appVpnChanged,
      'package' || 'self' => ln.appVpnPackageError,
      'inactive' => ln.appVpnInactive,
      _ => ln.appVpnOperationError,
    };
  }

  Future<void> _command(String method, [Map<String, Object?>? args]) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _editError = null;
      _failedSave = null;
      if (_isTv == true && method == 'reconnect') {
        // A successful channel call only queues the service command.
        _applyingRevision = args!['revision'] as String;
        _applyTimeout = Timer(const Duration(seconds: 15), () {
          setState(() {
            _clearApply();
            _editError = 'unconfirmed';
          });
          _loadStatus();
        });
      }
    });
    try {
      final command = _methods.invokeMethod<void>(method, args);
      await (_isTv == true ? command.timeout(const Duration(seconds: 15)) : command);
    } on Object catch (error) {
      final code = error is PlatformException ? error.code : 'operation';
      if (mounted) {
        if (TvLayout.contains(context)) {
          setState(() {
            if (method == 'reconnect') _clearApply();
            if (method == 'save' && code == 'write') _failedSave = args;
            _editError = code;
          });
        } else {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(_message(code))));
        }
      }
    } finally {
      if (mounted) {
        await _loadStatus();
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  void _save({bool? enabled, bool? bypass, Set<String>? packages}) {
    final current = _saved;
    if (current == null || _applyingRevision != null) return;
    _command('save', {
      'enabled': enabled ?? current.enabled,
      'bypass': bypass ?? current.bypass,
      'packages': (packages ?? current.packages).toList(),
      'revision': current.revision,
    });
  }

  bool get _unknownRules {
    final status = _status;
    if (status == null || !status.isKnown) return true;
    if (status.state == VpnState.disconnected) return false;
    return _applied == null || status.activeCount == null;
  }

  bool get _canReconnect {
    final status = _status;
    return !_busy &&
        _applyingRevision == null &&
        !_unknownRules &&
        _storageError == null &&
        status != null &&
        status.state == VpnState.connected &&
        status.stage == TvVpnStage.idle &&
        status.canApplyRules &&
        status.hasPendingRules;
  }

  Future<void> _review({required bool reconnect}) async {
    final saved = _saved;
    final applied = _applied;
    final before = _status;
    final effective = _effective;
    if (_confirming || saved == null || applied == null || before == null || (reconnect && !_canReconnect)) return;
    _confirming = true;
    try {
      final confirmed = await showTvDialog<bool>(
        context: context,
        builder: (_) => _TvRuleChanges(
          active: _mode(applied),
          next: _mode(saved),
          previous: applied.enabled ? applied.packages : const {},
          desired: saved.enabled ? saved.packages : const {},
          effective: effective,
          reconnect: reconnect,
        ),
      );
      if (!mounted || !reconnect || confirmed != true) return;
      final fresh = await _loadStatus();
      if (!mounted || ModalRoute.isCurrentOf(context) == false) return;
      if (!fresh ||
          !_canReconnect ||
          before.revision != _status?.revision ||
          _saved?.revision != saved.revision ||
          _applied?.revision != applied.revision ||
          !saved.matches(_saved!) ||
          !applied.matches(_applied!) ||
          !setEquals(_effective, effective) ||
          before.nextCount != _status?.nextCount) {
        setState(
          () => _editError = _status?.rulesError ?? (_saved?.revision != saved.revision ? 'changed' : 'session'),
        );
        return;
      }
      await _command('reconnect', {'revision': saved.revision});
    } finally {
      _confirming = false;
    }
  }

  Future<void> _retrySave() async {
    final args = _failedSave;
    if (_busy || args == null) return;
    if (!await _loadStatus() || !mounted || _failedSave != args || _busy) return;
    await _command('save', args);
  }

  Future<void> _repair() async {
    final ln = context.ln;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(ln.appVpnReset),
        content: Text(ln.appVpnResetDescription),
        actions: [
          TextButton(
            autofocus: _isTv == true,
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(ln.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(ln.appVpnReset),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _command('repair');
  }

  String _mode(_Rules rules) {
    if (!rules.enabled) return context.ln.appVpnOff;
    return rules.bypass ? context.ln.appVpnExclude : context.ln.appVpnInclude;
  }

  Iterable<Widget> _connection(_Rules? saved) sync* {
    final applied = _applied;
    final ln = context.ln;
    final state = switch (_state) {
      'CONNECTED' => ln.appVpnConnected,
      'DISCONNECTED' => ln.appVpnDisconnected,
      _ => ln.appVpnTransition,
    };
    yield ListTile(
      title: Text(state),
      subtitle: applied == null ? null : Text(ln.appVpnInUse(_mode(applied))),
    );
    if (applied != null && applied.enabled && _effective.isNotEmpty) {
      yield ExpansionTile(
        title: Text(ln.appVpnActivePackages(_effective.length)),
        children: [
          for (final name in _effective.toList()..sort()) ListTile(dense: true, title: Text(name)),
        ],
      );
    }
    if (_serviceError case final reason?) {
      yield ListTile(
        leading: const Icon(Icons.info_outline),
        title: Text(_message(reason)),
      );
    }
    if (saved != null && applied != null && !saved.matches(applied)) {
      yield ListTile(
        title: Text(ln.appVpnPending),
        subtitle: Text(ln.appVpnReconnectHint),
      );
      yield Align(
        alignment: AlignmentDirectional.centerStart,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 16),
          child: FilledButton(
            onPressed: _busy ? null : () => _command('reconnect', {'revision': saved.revision}),
            child: Text(ln.appVpnReconnect),
          ),
        ),
      );
    }
  }

  Widget _entry(_Rules rules, List<String> names, String title, String detail) {
    final all = names.every(rules.packages.contains);
    final any = names.any(rules.packages.contains);
    void toggle() {
      final updated = {...rules.packages};
      if (all) {
        updated.removeAll(names);
      } else {
        updated.addAll(names);
      }
      _save(packages: updated);
    }

    return CheckboxListTile(
      value: all ? true : (any ? null : false),
      tristate: true,
      title: Text(title),
      subtitle: Text(detail),
      onChanged: _busy ? null : (_) => toggle(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ln = context.ln;
    final saved = _saved;
    final groups = _groups;
    if (TvLayout.contains(context)) {
      final error = _storageError;
      final applied = _applied;
      final status = _status;
      final unknown = _unknownRules;
      final pending = !unknown && status?.state != VpnState.disconnected && status?.hasPendingRules == true;
      final editable = !_busy && _applyingRevision == null;
      final problem = _editError ?? status?.rulesError ?? _serviceError;
      final noExclusions = saved != null && saved.enabled && saved.bypass && status?.nextCount == 0;
      return Scaffold(
        body: error != null
            ? Center(
                child: SingleChildScrollView(
                  child: Column(
                    children: [
                      Text(_message(error)),
                      if (_editError case final reason?) Text(_message(reason)),
                      TvButton(label: ln.appVpnRetry, autofocus: true, onPressed: _loadStatus),
                      if (error == 'storage' || error == 'version')
                        TvButton(label: ln.appVpnReset, onPressed: _busy ? null : _repair),
                    ],
                  ),
                ),
              )
            : saved == null
            ? const Center(child: CircularProgressIndicator())
            : _TvAppVpnView(
                saved: saved,
                groups: groups,
                initialPackage: widget.initialPackage,
                onPackageFocused: widget.onPackageFocused,
                catalogFailed: _catalogFailed,
                retry: _loadCatalog,
                connection: status?.isKnown != true
                    ? ln.tvUnknownStatus
                    : switch (_state) {
                        'CONNECTED' => ln.appVpnConnected,
                        'DISCONNECTED' => ln.appVpnDisconnected,
                        _ => ln.appVpnTransition,
                      },
                active: unknown
                    ? ln.tvUnknownAppRule
                    : applied == null || status?.state == VpnState.disconnected
                    ? null
                    : '${_mode(applied)} · ${_effective.length}',
                pending: pending,
                applying: _applyingRevision != null,
                changes: pending ? () => _review(reconnect: false) : null,
                reconnect: _canReconnect ? () => _review(reconnect: true) : null,
                refresh: unknown || _editError == 'session' || _editError == 'unconfirmed' || _editError == 'operation'
                    ? () {
                        setState(() => _editError = null);
                        _loadStatus();
                      }
                    : null,
                retrySave: _failedSave != null && editable ? _retrySave : null,
                message: problem != null
                    ? _message(problem)
                    : noExclusions
                    ? ln.appVpnNoExclusions
                    : null,
                save: (revision, {enabled, bypass, packages}) {
                  if (!editable) return;
                  if (_saved?.revision != revision) {
                    setState(() => _editError = 'changed');
                    return;
                  }
                  _save(enabled: enabled, bypass: bypass, packages: packages);
                },
              ),
      );
    }
    final controls = <Widget>[
      if (_storageError case final reason?) ...[
        ListTile(title: Text(_message(reason))),
        if (reason == 'storage' || reason == 'version')
          TextButton(
            onPressed: _busy ? null : _repair,
            child: Text(ln.appVpnReset),
          )
        else
          TextButton(onPressed: _loadStatus, child: Text(ln.appVpnRetry)),
      ] else if (saved == null)
        const LinearProgressIndicator(),
      if (saved != null) ...[
        SwitchListTile(
          title: Text(ln.appVpnEnable),
          value: saved.enabled,
          onChanged: _busy ? null : (v) => _save(enabled: v),
        ),
        if (saved.enabled) ...[
          RadioGroup<bool>(
            groupValue: saved.bypass,
            onChanged: (v) {
              if (v != null && !_busy) _save(bypass: v);
            },
            child: Column(
              children: [
                RadioListTile<bool>(
                  enabled: !_busy,
                  value: false,
                  title: Text(ln.appVpnInclude),
                ),
                RadioListTile<bool>(
                  enabled: !_busy,
                  value: true,
                  title: Text(ln.appVpnExclude),
                ),
              ],
            ),
          ),
          ListTile(
            title: Text(ln.appVpnChosen(saved.packages.length)),
            subtitle: Text(ln.appVpnLockdown),
          ),
        ],
      ],
      ..._connection(saved),
    ];
    final visible = <List<_App>>[];
    final missing = <String>[];
    if (saved != null && saved.enabled) {
      if (_catalogFailed) {
        controls.add(
          TextButton(onPressed: _loadCatalog, child: Text(ln.appVpnRetryApps)),
        );
      } else if (groups == null) {
        controls.add(const LinearProgressIndicator());
      } else {
        final installed = <String>{};
        for (final group in groups) {
          installed.addAll(group.map((a) => a.package));
          if (group.any(
            (a) => a.name.toLowerCase().contains(_query) || a.package.toLowerCase().contains(_query),
          ))
            visible.add(group);
        }
        missing.addAll(
          saved.packages.where(
            (p) => !installed.contains(p) && p.toLowerCase().contains(_query),
          ),
        );
        missing.sort();
        if (!saved.packages.any(installed.contains)) {
          controls.add(
            ListTile(
              leading: const Icon(Icons.info_outline),
              title: Text(
                saved.bypass ? ln.appVpnNoExclusions : ln.appVpnEmpty,
              ),
            ),
          );
        }
        Widget searchField() => TextField(
          controller: _searchController,
          decoration: InputDecoration(
            prefixIcon: const Icon(Icons.search),
            labelText: ln.appVpnSearch,
          ),
          onChanged: (s) => setState(() => _query = s.trim().toLowerCase()),
        );
        controls.add(
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: searchField(),
          ),
        );
        if (visible.isEmpty && missing.isEmpty) controls.add(ListTile(title: Text(ln.appVpnNoMatches)));
      }
    }
    return ScaffoldWrapper(
      child: Scaffold(
        appBar: CustomAppBar(title: ln.appVpnTitle, leadingIconType: AppBarLeadingIconType.back),
        body: ListView.builder(
          itemCount: controls.length + visible.length + missing.length,
          itemBuilder: (context, index) {
            if (index < controls.length) return controls[index];
            final row = index - controls.length;
            if (row < visible.length) {
              final group = visible[row];
              final names = group.map((a) => a.package).toList();
              final parts = [
                if (group.any((a) => a.system)) ln.appVpnSystemApp,
                if (group.length > 1) ln.appVpnSharedUid,
                ...names,
              ];
              return _entry(
                saved!,
                names,
                group.map((a) => a.name).join(' · '),
                parts.join('\n'),
              );
            }
            final name = missing[row - visible.length];
            return _entry(saved!, [name], name, ln.appVpnMissing);
          },
        ),
      ),
    );
  }
}
