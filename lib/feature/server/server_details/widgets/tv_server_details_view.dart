import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:trusttunnel/common/error/model/enum/presentation_field_name.dart';
import 'package:trusttunnel/common/error/model/presentation_field.dart';
import 'package:trusttunnel/common/localization/extensions/locale_enum_extension.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/common/models/value_data.dart';
import 'package:trusttunnel/common/utils/routing_profile_utils.dart';
import 'package:trusttunnel/common/utils/validation_utils.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/data/model/tls_authentication_type.dart';
import 'package:trusttunnel/data/model/tls_fingerprint.dart';
import 'package:trusttunnel/data/model/vpn_protocol.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_controls.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_home_status.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_remote.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_text_input.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_vpn_session.dart';
import 'package:trusttunnel/feature/server/server_details/controller/tv_server_save_result.dart';
import 'package:trusttunnel/feature/server/server_details/widgets/scope/server_details_scope.dart';
import 'package:trusttunnel/feature/server/server_details/widgets/scope/server_details_scope_controller.dart';
import 'package:trusttunnel/feature/server/servers/widget/scope/servers_scope.dart';
import 'package:trusttunnel/feature/vpn/widgets/vpn_scope.dart';
import 'package:trusttunnel/widgets/custom_app_bar.dart';

enum _Field {
  name,
  address,
  port,
  domain,
  protocol,
  advanced,
  dns,
  ipv6,
  user,
  password,
  fingerprint,
  sni,
  auth,
  tlsKey,
  certificate,
  routing,
}

typedef _Endpoint = ({String host, String? port});

enum _SaveChoice { replace, copy }

class TvServerDetailsView extends StatefulWidget {
  const TvServerDetailsView({super.key});

  @override
  State<TvServerDetailsView> createState() => _TvServerDetailsViewState();
}

class _TvServerDetailsViewState extends State<TvServerDetailsView> {
  final _focus = {for (final field in _Field.values) field: FocusNode(debugLabel: field.name)};
  final _saveFocus = FocusNode(debugLabel: 'Save server');
  bool _advanced = false;
  bool _busy = false;
  bool _writing = false;
  bool _askingToDiscard = false;
  bool _initialFocus = false;
  _Field? _opened;
  String? _message;
  _Endpoint? _editedEndpoint;
  String? _originalAddress;

  ServerDetailsScopeController get _editor => ServerDetailsScope.controllerOf(context, listen: false);

  @override
  void initState() {
    super.initState();
    _editor.fetchServer();
  }

  _Endpoint _parseAddress(String address) => ValidationUtils.splitServerAddress(address) ?? (host: address, port: null);
  _Endpoint _endpoint(ServerData data) => _editedEndpoint ?? _parseAddress(data.ipAddress);

  void _editEndpoint({String? host, String? port}) {
    final current = _editor.data;
    final previous = _endpoint(current);
    _originalAddress ??= current.ipAddress;
    final name = host?.trim() ?? previous.host;
    final number = port == null ? previous.port : (port.isEmpty ? null : port);
    final endpoint = _editedEndpoint = (host: name, port: number);
    final address = endpoint == _parseAddress(_originalAddress!)
        ? _originalAddress!
        : number == null
        ? name
        : name.contains(':') && !name.startsWith('[')
        ? '[$name]:$number'
        : '$name:$number';
    _editor.updateTvDraft((data) => data.copyWith(ipAddress: address));
  }

  void _focusField(_Field field) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || ModalRoute.isCurrentOf(context) == false) return;
      final node = _focus[field]!;
      node.requestFocus();
      if (node.context case final target?) {
        unawaited(Scrollable.ensureVisible(target, alignment: .25));
      }
    });
  }

  void _open(_Field field) {
    if (_busy) return;
    setState(() {
      if (field == _Field.advanced) {
        _advanced = !_advanced;
        if (!_advanced) _opened = null;
      } else {
        _opened = field;
      }
    });
    if (field != _Field.advanced) _panelFocus.requestFocus();
  }

  final _panelFocus = FocusScopeNode(debugLabel: 'Server field editor');

  void _back() {
    if (_busy || _askingToDiscard) return;
    if (_opened case final field?) {
      setState(() => _opened = null);
      _focusField(field);
      return;
    }
    unawaited(_cancel());
  }

  Future<void> _cancel() async {
    if (_busy || _askingToDiscard) return;
    if (!_editor.hasChanges) {
      Navigator.of(context).pop();
      return;
    }
    _askingToDiscard = true;
    try {
      final discard = await showTvDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.ln.discardChangesDialogTitle),
          content: Text(context.ln.discardChangesDialogDescription),
          actions: [
            TvButton(label: context.ln.cancel, autofocus: true, onPressed: () => Navigator.pop(context, false)),
            TvButton(label: context.ln.discardChanges, onPressed: () => Navigator.pop(context, true)),
          ],
        ),
      );
      if (mounted && discard == true) Navigator.of(context).pop();
    } finally {
      _askingToDiscard = false;
    }
  }

  TvVpnSession _session(TvHomeStatus? status) => TvVpnSession(
    status,
    VpnScope.vpnControllerOf(context, listen: false),
    ServersScope.controllerOf(context, listen: false).servers,
  );

  Future<_SaveChoice?> _chooseActiveSave() => showTvDialog<_SaveChoice>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(context.ln.tvSaveAndReconnect),
      content: Text(context.ln.tvActiveEditPrompt),
      scrollable: true,
      actions: [
        TvButton(label: context.ln.cancel, autofocus: true, onPressed: () => Navigator.pop(context)),
        TvButton(label: context.ln.tvSaveCopy, onPressed: () => Navigator.pop(context, _SaveChoice.copy)),
        TvButton(
          label: context.ln.tvSaveAndReconnect,
          onPressed: () => Navigator.pop(context, _SaveChoice.replace),
        ),
      ],
    ),
  );

  Future<void> _save({bool copy = false}) async {
    if (_busy || _askingToDiscard || !_editor.hasChanges) return;
    final editor = _editor;
    final ln = context.ln;
    final id = editor.id;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      TvVpnSession? before;
      if (id != null && !copy) {
        final snapshot = await TvHomeStatus.read();
        if (!mounted) return;
        before = _session(snapshot);
        if (before.active?.id == id && before.settled) {
          final choice = await _chooseActiveSave();
          if (!mounted) return;
          if (choice == null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _saveFocus.requestFocus();
            });
            return;
          }
          copy = choice == _SaveChoice.copy;
        } else if (!before.canChangeOfflineProfile(id)) {
          setState(() => _message = ln.tvServerStateChanged);
          return;
        }
      }

      String? blockedReason;
      setState(() => _writing = true);
      final result = await editor.saveTv(
        asCopy: copy,
        numberedName: ln.serverCopyNumberedName,
        onReplaced: (request) async {
          if (mounted && id != null && before?.active?.id == id) {
            await VpnScope.vpnControllerOf(context, listen: false).approveActiveProfileEdit(id, request);
          }
        },
        canReplace: () async {
          final activeEdit = before?.active?.id == id;
          final status = await TvHomeStatus.read(validateNext: activeEdit);
          if (!mounted) return false;
          final now = _session(status);
          if (!activeEdit) return now.canChangeOfflineProfile(id!);
          if (!now.settled || now.active?.id != id || status?.revision != before?.status?.revision) return false;
          if (status?.rulesError case final error?) {
            blockedReason = TvHomeStatus.ruleErrorLabel(context, error);
            return false;
          }
          return status?.nextCount != null && status?.saved != null;
        },
      );
      if (!mounted) return;
      switch (result.result) {
        case TvServerSaveResult.saved:
          // The server list refreshes once on return. VpnController applies the
          // changed configuration to its active session through its normal path.
          Navigator.of(context).pop();
        case TvServerSaveResult.invalid:
          final current = _editor;
          final first = _Field.values.firstWhereOrNull(
            (field) => _error(context, current, field, fieldErrors: result.fieldErrors) != null,
          );
          if (first != null) _focusError(first);
        case TvServerSaveResult.missingRoutingProfile:
          setState(() => _message = ln.tvRoutingProfileUnavailable);
          _focusError(_Field.routing);
        case TvServerSaveResult.profileChanged:
          setState(() => _message = ln.tvEditedProfileChanged);
        case TvServerSaveResult.sessionChanged:
          setState(() => _message = blockedReason ?? ln.tvServerStateChanged);
        case TvServerSaveResult.failed:
          setState(() => _message = ln.tvServerSetupError);
      }
    } finally {
      if (mounted)
        setState(() {
          _busy = false;
          _writing = false;
        });
    }
  }

  void _focusError(_Field field) {
    setState(() {
      if (field.index > _Field.advanced.index) _advanced = true;
      _opened = null;
    });
    _focusField(field);
  }

  String? _error(
    BuildContext context,
    ServerDetailsScopeController editor,
    _Field field, {
    List<PresentationField>? fieldErrors,
  }) {
    final endpoint = _endpoint(editor.data);
    final invalidPort = endpoint.port != null && ValidationUtils.validateServerAddress(endpoint.host, allowPort: false);
    final match = (fieldErrors ?? editor.fieldErrors).firstWhereOrNull(
      (error) => switch (error.fieldName) {
        PresentationFieldName.serverName => field == _Field.name,
        PresentationFieldName.ipAddress => field == (invalidPort ? _Field.port : _Field.address),
        PresentationFieldName.domain => field == _Field.domain,
        PresentationFieldName.dnsServers => field == _Field.dns,
        PresentationFieldName.userName => field == _Field.user,
        PresentationFieldName.password => field == _Field.password,
        PresentationFieldName.sni => field == _Field.sni,
        PresentationFieldName.clientRandom ||
        PresentationFieldName.clientRandomMask ||
        PresentationFieldName.clientRandomValue ||
        PresentationFieldName.clientRandomAuthKey ||
        PresentationFieldName.clientRandomAuthKeySlash ||
        PresentationFieldName.clientRandomAuthKeyValue => field == _Field.tlsKey,
        _ => false,
      },
    );
    if (match == null) return null;
    return field == _Field.port ? context.ln.tvPortError : match.toLocalizedString(context);
  }

  String _label(BuildContext context, _Field field, ServerData data) {
    final ln = context.ln;
    return switch (field) {
      _Field.name => ln.serverName,
      _Field.address => ln.enterIpAddressLabel,
      _Field.port => ln.tvServerPort,
      _Field.domain => ln.enterDomainLabel,
      _Field.protocol => ln.protocol,
      _Field.advanced => ln.advanced,
      _Field.dns => ln.enterDnsServerLabel,
      _Field.ipv6 => ln.ipv6Label,
      _Field.user => ln.username,
      _Field.password => ln.password,
      _Field.fingerprint => ln.tlsFingerprint,
      _Field.sni => ln.customSniLabel,
      _Field.auth => ln.tlsAuthenticationType,
      _Field.tlsKey =>
        data.tlsAuthenticationType == TlsAuthenticationType.clientRandom
            ? ln.clientRandomLabel
            : ln.clientRandomAuthKeyLabel,
      _Field.certificate => ln.pemLabel,
      _Field.routing => ln.routingProfile,
    };
  }

  String? _summary(BuildContext context, _Field field, ServerDetailsScopeController editor) {
    final data = editor.data;
    final profile = editor.routingProfiles.firstWhereOrNull((profile) => profile.id == data.routingProfileId);
    return switch (field) {
      _Field.name => data.name,
      _Field.address => _endpoint(data).host,
      _Field.port => _endpoint(data).port ?? '443',
      _Field.domain => data.domain,
      _Field.protocol => data.vpnProtocol.localized(context),
      _Field.ipv6 => data.ipv6 ? context.ln.tvEnabled : context.ln.tvDisabled,
      _Field.fingerprint => data.tlsFingerprint.localized(context),
      _Field.sni => data.customSni,
      _Field.auth => data.tlsAuthenticationType.localized(context),
      _Field.certificate => data.certificate?.name,
      _Field.routing =>
        profile == null
            ? null
            : RoutingProfileUtils.displayName(
                name: profile.data.name,
                defaultProfileName: context.ln.defaultProfile,
              ),
      _ => null,
    };
  }

  @override
  Widget build(BuildContext context) {
    final editor = ServerDetailsScope.controllerOf(context);
    if (!_initialFocus && !editor.loading && editor.error == null) {
      _initialFocus = true;
      _focusField(_Field.name);
    }
    final fields = _advanced ? _Field.values : _Field.values.take(_Field.advanced.index + 1);
    final data = editor.data;
    return PopScope(
      canPop: !_busy && _opened == null && !editor.hasChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _back();
      },
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          if (event.logicalKey != LogicalKeyboardKey.arrowRight) return KeyEventResult.ignored;
          final field = fields.firstWhereOrNull((field) => _focus[field]!.hasPrimaryFocus);
          if (field == null) return KeyEventResult.ignored;
          if (event is KeyDownEvent) _open(field);
          return KeyEventResult.handled;
        },
        child: Scaffold(
          appBar: CustomAppBar(
            title: !editor.editing
                ? context.ln.addServer
                : data.name.isEmpty
                ? context.ln.editServer
                : '${context.ln.editServer} · ${data.name}',
            leadingIconType: AppBarLeadingIconType.back,
            onBackPressed: _back,
          ),
          body: !_initialFocus
              ? Center(
                  child: editor.error != null
                      ? TvButton(
                          label: context.ln.tryAgain,
                          detail: context.ln.tvServerSetupError,
                          autofocus: true,
                          onPressed: editor.fetchServer,
                        )
                      : const CircularProgressIndicator(),
                )
              : Column(
                  children: [
                    if (_writing) const LinearProgressIndicator(),
                    if (_message case final message?) Text(message, textAlign: TextAlign.center),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              padding: const EdgeInsets.all(4),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  for (final field in fields)
                                    TvButton(
                                      label: _label(context, field, data),
                                      detail: _error(context, editor, field) ?? _summary(context, field, editor),
                                      selected: _opened == field,
                                      icon: field == _Field.advanced
                                          ? (_advanced ? Icons.expand_less : Icons.expand_more)
                                          : null,
                                      focusNode: _focus[field],
                                      onPressed: _busy ? null : () => _open(field),
                                    ),
                                ],
                              ),
                            ),
                          ),
                          const VerticalDivider(),
                          Expanded(
                            child: FocusScope.withExternalFocusNode(
                              focusScopeNode: _panelFocus,
                              child: _opened == null
                                  ? const SizedBox()
                                  : SingleChildScrollView(
                                      key: ValueKey(_opened),
                                      padding: const EdgeInsets.all(8),
                                      child: Column(
                                        crossAxisAlignment: CrossAxisAlignment.stretch,
                                        spacing: 8,
                                        children: [
                                          Text(
                                            _label(context, _opened!, data),
                                            style: Theme.of(context).textTheme.titleLarge,
                                          ),
                                          ..._panel(context, editor, _opened!),
                                        ],
                                      ),
                                    ),
                            ),
                          ),
                        ],
                      ),
                    ),
                    Row(
                      children: [
                        Expanded(
                          child: TvButton(
                            label: context.ln.save,
                            focusNode: _saveFocus,
                            onPressed: editor.hasChanges && !_busy ? () => _save() : null,
                          ),
                        ),
                        if (editor.editing)
                          Expanded(
                            child: TvButton(
                              label: context.ln.tvSaveCopy,
                              onPressed: editor.hasChanges && !_busy ? () => _save(copy: true) : null,
                            ),
                          ),
                        Expanded(
                          child: TvButton(label: context.ln.cancel, onPressed: _busy ? null : _cancel),
                        ),
                      ],
                    ),
                  ],
                ),
        ),
      ),
    );
  }

  List<Widget> _panel(BuildContext context, ServerDetailsScopeController editor, _Field field) {
    final ln = context.ln;
    final data = editor.data;
    final key = data.tlsAuthenticationType == TlsAuthenticationType.clientRandomAuthKey;
    final error = _error(context, editor, field);
    Widget input(String value, ValueChanged<String> edit, {bool secret = false, bool numeric = false, int lines = 1}) =>
        _TvProfileInput(
          key: ValueKey((field, key && field == _Field.tlsKey)),
          value: value,
          edit: edit,
          secret: secret,
          numeric: numeric,
          lines: lines,
          error: error,
          enabled: !_busy,
        );
    return switch (field) {
      _Field.name => [input(data.name, (v) => editor.updateTvDraft((d) => d.copyWith(name: v)))],
      _Field.address => [input(_endpoint(data).host, (v) => _editEndpoint(host: v))],
      _Field.port => [
        input(_endpoint(data).port ?? '', (v) => _editEndpoint(port: v), numeric: true),
        Text(ln.tvPortHint),
      ],
      _Field.domain => [input(data.domain, (v) => editor.updateTvDraft((d) => d.copyWith(domain: v.trim())))],
      _Field.protocol => [
        ..._options(
          VpnProtocol.values,
          data.vpnProtocol,
          (v) => v.localized(context),
          (v) => editor.updateTvDraft((d) => d.copyWith(vpnProtocol: v)),
        ),
        Text(ln.tvProtocolHint),
      ],
      _Field.dns => [
        input(
          data.dnsServers.join('\n'),
          (v) => editor.updateTvDraft((d) => d.copyWith(dnsServers: v.split('\n'))),
          lines: 4,
        ),
        Text(ln.enterDnsServerHelper),
      ],
      _Field.ipv6 => _options(
        [true, false],
        data.ipv6,
        (v) => v ? ln.tvEnabled : ln.tvDisabled,
        (v) => editor.updateTvDraft((d) => d.copyWith(ipv6: v)),
      ),
      _Field.user => [input(data.username, (v) => editor.updateTvDraft((d) => d.copyWith(username: v)))],
      _Field.password => [
        input(data.password, (v) => editor.updateTvDraft((d) => d.copyWith(password: v)), secret: true),
      ],
      _Field.fingerprint => _options(
        TlsFingerprint.values,
        data.tlsFingerprint,
        (v) => v.localized(context),
        (v) => editor.updateTvDraft((d) => d.copyWith(tlsFingerprint: v)),
      ),
      _Field.sni => [
        input(data.customSni ?? '', (v) => editor.updateTvDraft((d) => d.copyWith(customSni: _optional(v)))),
      ],
      _Field.auth => _options(
        TlsAuthenticationType.values,
        data.tlsAuthenticationType,
        (v) => v.localized(context),
        (v) => editor.updateTvDraft((d) => d.copyWith(tlsAuthenticationType: v)),
      ),
      _Field.tlsKey => [
        input(
          key ? data.clientRandomAuthKey ?? '' : data.tlsPrefix ?? '',
          (v) => editor.updateTvDraft(
            (d) => key ? d.copyWith(clientRandomAuthKey: _optional(v)) : d.copyWith(tlsPrefix: _optional(v)),
          ),
          secret: true,
        ),
      ],
      _Field.certificate => [
        TvButton(
          label: ln.tvChooseCertificate,
          detail: data.certificate?.name,
          autofocus: true,
          onPressed: _busy ? null : () => _certificate(pickFile: true),
        ),
        if (data.certificate != null)
          TvButton(label: ln.delete, onPressed: _busy ? null : () => _certificate(pickFile: false)),
      ],
      _Field.routing => _options(
        editor.routingProfiles.map((p) => p.id).toList(),
        data.routingProfileId,
        (v) => RoutingProfileUtils.displayName(
          name: editor.routingProfiles.firstWhere((p) => p.id == v).data.name,
          defaultProfileName: ln.defaultProfile,
        ),
        (v) => editor.updateTvDraft((d) => d.copyWith(routingProfileId: v)),
      ),
      _Field.advanced => [],
    };
  }

  ValueData<String> _optional(String value) => ValueData(value.trim().isEmpty ? null : value.trim());

  List<Widget> _options<T>(List<T> values, T selected, String Function(T) label, ValueChanged<T> choose) => [
    for (final (index, value) in values.indexed)
      TvButton(
        label: label(value),
        selected: value == selected,
        autofocus: value == selected || (index == 0 && !values.contains(selected)),
        onPressed: _busy ? null : () => choose(value),
      ),
  ];

  Future<void> _certificate({required bool pickFile}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    final success = await _editor.changeCertificate(pickFile: pickFile);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (!success) _message = context.ln.tvCertificateReadError;
    });
  }

  @override
  void dispose() {
    for (final node in _focus.values) {
      node.dispose();
    }
    _panelFocus.dispose();
    _saveFocus.dispose();
    super.dispose();
  }
}

class _TvProfileInput extends StatefulWidget {
  const _TvProfileInput({
    super.key,
    required this.value,
    required this.edit,
    required this.secret,
    required this.numeric,
    required this.lines,
    required this.error,
    required this.enabled,
  });

  final String value;
  final ValueChanged<String> edit;
  final bool secret;
  final bool numeric;
  final int lines;
  final String? error;
  final bool enabled;

  @override
  State<_TvProfileInput> createState() => _TvProfileInputState();
}

class _TvProfileInputState extends State<_TvProfileInput> {
  late final _controller = TextEditingController(text: widget.value);

  @override
  Widget build(BuildContext context) => TvTextInput(
    autofocus: true,
    builder: (context, node, editing, edit) => TextField(
      controller: _controller,
      focusNode: node,
      enabled: widget.enabled,
      canRequestFocus: editing && widget.enabled,
      onTap: edit,
      onChanged: widget.edit,
      obscureText: widget.secret,
      enableInteractiveSelection: !widget.secret,
      enableSuggestions: !widget.secret,
      autocorrect: !widget.secret,
      keyboardType: widget.numeric
          ? TextInputType.number
          : widget.lines > 1
          ? TextInputType.multiline
          : TextInputType.text,
      inputFormatters: widget.numeric ? [FilteringTextInputFormatter.digitsOnly] : null,
      maxLines: widget.lines,
      decoration: InputDecoration(errorText: widget.error, border: const OutlineInputBorder()),
    ),
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}
