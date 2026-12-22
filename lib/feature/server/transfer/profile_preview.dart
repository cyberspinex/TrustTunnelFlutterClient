import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:trusttunnel/common/assets/font_families.dart';
import 'package:trusttunnel/common/extensions/context_extensions.dart';
import 'package:trusttunnel/common/localization/extensions/locale_enum_extension.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/common/utils/routing_profile_utils.dart';
import 'package:trusttunnel/common/utils/validation_utils.dart';
import 'package:trusttunnel/data/model/routing_profile.dart';
import 'package:trusttunnel/data/model/server_data.dart';
import 'package:trusttunnel/feature/server/servers/widget/scope/servers_scope.dart';
import 'package:trusttunnel/feature/server/servers/widget/scope/servers_scope_controller.dart';
import 'package:trusttunnel/feature/server/transfer/profile_import_store.dart';
import 'package:trusttunnel/feature/server/transfer/profile_transfer.dart';

/// TV entry point for both ProfileFileImport callbacks. True requests a
/// return to the home action after an explicit change of default.
Future<bool> previewProfile(BuildContext context, TransferResult result) {
  final repos = context.repositoryFactory;
  return showProfilePreview(
    context,
    result,
    store: ProfileImportStore(
      database: context.dependencyFactory.database,
      routing: repos.routingRepository,
      servers: repos.serverRepository,
    ),
    servers: ServersScope.controllerOf(context, listen: false),
  );
}

Future<bool> showProfilePreview(
  BuildContext context,
  TransferResult result, {
  required ProfileImportStore store,
  required ServersScopeController servers,
}) async {
  final TransferPreview preview;
  if (result is TransferAddressChoice) {
    final address = await _choose(context, context.ln.transferOneAddress, result.addresses, (a) => a);
    if (address == null || !context.mounted) return false;
    preview = result.confirm(address, acknowledgedSingleAddress: true);
  } else {
    preview = result as TransferPreview;
  }
  return await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        requestFocus: true,
        builder: (_) => _Preview(preview, store, servers),
      ) ??
      false;
}

Future<T?> _choose<T>(BuildContext context, String title, List<T> options, String Function(T) label) => showDialog<T>(
  context: context,
  requestFocus: true,
  builder: (context) => AlertDialog(
    title: Text(title),
    content: SizedBox(
      width: 580,
      height: (options.length * 80.0).clamp(80, MediaQuery.sizeOf(context).height * .45),
      child: ListView.builder(
        itemCount: options.length,
        itemBuilder: (context, index) => _button(
          context,
          autofocus: index == 0,
          onPressed: () => Navigator.pop(context, options[index]),
          child: Text(label(options[index])),
        ),
      ),
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: Text(context.ln.cancel))],
  ),
);

class _Preview extends StatefulWidget {
  final TransferPreview preview;
  final ProfileImportStore store;
  final ServersScopeController servers;
  const _Preview(this.preview, this.store, this.servers);

  @override
  State<_Preview> createState() => _PreviewState();
}

class _PreviewState extends State<_Preview> {
  final _routing = FocusNode();
  final _details = FocusNode();
  final _add = FocusNode();
  final _cancel = FocusNode();
  List<RoutingProfile>? _profiles;
  RoutingProfile? _route;
  bool _busy = false;
  String? _savedId;
  bool _selectionError = false;
  bool _saveError = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final node in [_routing, _details, _add, _cancel]) {
      node.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _profiles = null;
      _route = null;
      _saveError = false;
    });
    List<RoutingProfile> profiles;
    try {
      profiles = await widget.store.profiles();
    } catch (_) {
      profiles = [];
    }
    if (!mounted) return;
    setState(() {
      _profiles = profiles;
      if (profiles.length == 1) _route = profiles.single;
    });
  }

  String _name(RoutingProfile route) {
    final defaultLabel = context.ln.transferDefault;
    String label(RoutingProfile item) => RoutingProfileUtils.displayName(
      name: item.data.name,
      defaultProfileName: defaultLabel,
    );
    final value = label(route);
    // Custom names can coincide with the localized built-in name.
    final same = _profiles!.where((item) => label(item).trim().toLowerCase() == value.trim().toLowerCase());
    return same.length > 1 ? '#${route.id} · $value' : value;
  }

  Future<void> _pickRoute() async {
    if (_busy) return;
    final value = await _choose(context, context.ln.transferRouting, _profiles!, _name);
    if (mounted && value != null) setState(() => _route = value);
  }

  Future<void> _save() async {
    final route = _route;
    if (_busy || _savedId != null || route == null) return;
    setState(() {
      _busy = true;
      _saveError = false;
    });
    try {
      String? confirmed;
      while (mounted) {
        final decision = await widget.store.add(widget.preview, route, confirmedCopy: confirmed);
        if (!mounted) return;
        switch (decision) {
          case RoutesChanged():
            setState(() {
              _profiles = [];
              _route = null;
            });
            return;
          case ConfirmCopy(:final name):
            final ok = await showDialog<bool>(
              context: context,
              requestFocus: true,
              builder: (context) => AlertDialog(
                scrollable: true,
                title: Text(context.ln.transferDuplicate),
                content: Text(_safeName(name), maxLines: 3, overflow: TextOverflow.ellipsis),
                actions: [
                  _button(
                    context,
                    autofocus: true,
                    onPressed: () => Navigator.pop(context, false),
                    child: Text(context.ln.cancel),
                  ),
                  _button(
                    context,
                    primary: true,
                    onPressed: () => Navigator.pop(context, true),
                    child: Text(context.ln.transferCopy),
                  ),
                ],
              ),
            );
            if (ok != true) return;
            confirmed = name;
          case ImportedServer(:final id):
            // Latch the committed state before notifying any UI. Refresh
            // and selection failures must never offer a second insertion.
            setState(() => _savedId = id);
            widget.servers.fetchServers();
            return;
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          if (_savedId == null) {
            _saveError = true;
          } else {
            _selectionError = true;
          }
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _select() {
    if (_busy || _savedId == null) return;
    setState(() => _busy = true);
    void failed() {
      if (mounted) {
        setState(() {
          _busy = false;
          _selectionError = true;
        });
      }
    }

    try {
      widget.servers.selectServer(
        _savedId,
        onSelected: () {
          if (mounted) Navigator.pop(context, true);
        },
        onError: failed,
      );
    } catch (_) {
      failed();
    }
  }

  Widget _saved() => AlertDialog(
    scrollable: true,
    title: Text(context.ln.transferAdded),
    content: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(context.ln.transferCredentialsWarning),
        if (_selectionError) Text(context.ln.transferSelectionError),
        if (_busy) const LinearProgressIndicator(),
      ],
    ),
    actions: [
      _button(
        context,
        autofocus: true,
        onPressed: () {
          if (!_busy) Navigator.pop(context, false);
        },
        child: Text(context.ln.transferKeep),
      ),
      _button(context, primary: true, onPressed: _select, child: Text(context.ln.transferSelect)),
    ],
  );

  KeyEventResult _move(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (event is KeyRepeatEvent &&
        (key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.select || key == LogicalKeyboardKey.numpadEnter))
      return KeyEventResult.handled;
    if (_busy) return KeyEventResult.handled;
    if (key == LogicalKeyboardKey.arrowDown && _routing.hasFocus) {
      _details.requestFocus();
    } else if (key == LogicalKeyboardKey.arrowDown && _details.hasFocus) {
      (_route == null ? _cancel : _add).requestFocus();
    } else if (key == LogicalKeyboardKey.arrowUp && (_cancel.hasFocus || _add.hasFocus)) {
      _details.requestFocus();
    } else if (key == LogicalKeyboardKey.arrowUp && _details.hasFocus) {
      _routing.requestFocus();
    } else if (key == LogicalKeyboardKey.arrowRight && _add.hasFocus) {
      _cancel.requestFocus();
    } else if (key == LogicalKeyboardKey.arrowLeft && _cancel.hasFocus && _route != null) {
      _add.requestFocus();
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => PopScope<bool>(
    canPop: !_busy,
    child: Focus(
      canRequestFocus: false,
      onKeyEvent: _move,
      child: _savedId != null ? _saved() : _body(),
    ),
  );

  Widget _body() {
    final ln = context.ln;
    if (_profiles == null) return const Center(child: CircularProgressIndicator());
    if (_profiles!.isEmpty)
      return AlertDialog(
        scrollable: true,
        title: Text(ln.transferRoutesError),
        actions: [
          _button(context, onPressed: () => Navigator.pop(context), child: Text(ln.cancel)),
          _button(context, autofocus: true, onPressed: _load, child: Text(ln.tryAgain)),
        ],
      );
    final data = widget.preview.server;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final size = MediaQuery.sizeOf(context);
    final compact = size.height < 550;
    final gap = SizedBox(height: compact ? 6 : 16);
    final muted = dark ? const Color(0xffc1d3e2) : const Color(0xff40556b);
    final small = TextStyle(fontSize: compact ? 16 : 18, color: muted);
    final title = TextStyle(fontSize: compact ? 28 : 32, fontWeight: FontWeight.w700);
    Widget field(String label, String value, int flex) => Expanded(
      flex: flex,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: small),
          Text(
            value,
            style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
    Widget row(String label, String value) => Row(
      children: [
        Expanded(child: Text(label)),
        Expanded(
          child: Text(value, textAlign: TextAlign.end, maxLines: 2, overflow: TextOverflow.ellipsis),
        ),
        const SizedBox(width: 8),
        const Icon(Icons.chevron_right),
      ],
    );
    return Dialog.fullscreen(
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: dark ? const [Color(0xff0c1729), Color(0xff172d40)] : const [Color(0xfff6f9fc), Color(0xffe6eef5)],
          ),
        ),
        child: Center(
          child: SingleChildScrollView(
            padding: EdgeInsets.symmetric(horizontal: size.width * .055, vertical: size.height * .05),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Expanded(flex: 3, child: Text(ln.transferCheck, style: title)),
                    Expanded(
                      child: Text(ln.transferSource, textAlign: TextAlign.end, style: small),
                    ),
                  ],
                ),
                gap,
                Text(
                  _safeName(data.name),
                  style: title.copyWith(fontSize: compact ? 36 : 44),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                gap,
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: dark ? const Color(0xff203548) : Colors.white,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      field(ln.transferAddress, ValidationUtils.normalizeServerAddress(data.ipAddress), 4),
                      const SizedBox(width: 12),
                      field(ln.transferDomain, data.domain, 4),
                      const SizedBox(width: 12),
                      field(ln.protocol, data.vpnProtocol.localized(context), 2),
                    ],
                  ),
                ),
                gap,
                _button(
                  context,
                  focus: _routing,
                  autofocus: true,
                  onPressed: _pickRoute,
                  child: row(ln.transferRouting, _route == null ? ln.transferChoose : _name(_route!)),
                ),
                gap,
                _button(
                  context,
                  focus: _details,
                  onPressed: () {
                    if (!_busy) showDialog<void>(context: context, builder: (_) => _Details(data));
                  },
                  child: row(ln.transferDetails, ln.transferSummary),
                ),
                if (!listEquals(data.dnsServers, data.normalizedDnsServers)) Text(ln.transferDnsChange, style: small),
                if (_saveError) Text(ln.transferSaveError, style: const TextStyle(fontSize: 20)),
                if (_busy && ModalRoute.isCurrentOf(context) == true) const LinearProgressIndicator(),
                gap,
                Row(
                  children: [
                    Expanded(
                      flex: 2,
                      child: _button(
                        context,
                        focus: _add,
                        primary: true,
                        onPressed: _route == null ? null : _save,
                        child: Text(ln.add),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      flex: 2,
                      child: _button(
                        context,
                        focus: _cancel,
                        onPressed: () {
                          if (!_busy) Navigator.pop(context);
                        },
                        child: Text(ln.cancel),
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      flex: 4,
                      child: Text(ln.transferManual, textAlign: TextAlign.end, style: small),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

String _safeName(String name) => name.toLowerCase().contains('tt://') ? '•••' : name;

Widget _button(
  BuildContext context, {
  required VoidCallback? onPressed,
  required Widget child,
  FocusNode? focus,
  bool autofocus = false,
  bool primary = false,
}) {
  final dark = Theme.of(context).brightness == Brightness.dark;
  final button = OutlinedButton(
    focusNode: focus,
    autofocus: autofocus,
    onPressed: onPressed,
    style:
        OutlinedButton.styleFrom(
          minimumSize: Size(120, focus != null && MediaQuery.sizeOf(context).height >= 650 ? 76 : 56),
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          disabledBackgroundColor: dark ? const Color(0xff293949) : const Color(0xffe6ebf0),
          disabledForegroundColor: dark ? const Color(0xffa4b7c5) : const Color(0xff637384),
          backgroundColor: primary
              ? const Color(0xff67e2c6)
              : dark
              ? const Color(0xff203548)
              : const Color(0xffe3edf6),
          foregroundColor: primary || !dark ? const Color(0xff102338) : Colors.white,
          textStyle: TextStyle(
            fontFamily: FontFamilies.roboto,
            fontSize: focus != null && MediaQuery.sizeOf(context).height >= 650 ? 24 : 20,
            fontWeight: FontWeight.w600,
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ).copyWith(
          overlayColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.focused) && !primary
                ? (dark ? const Color(0xff294f63) : const Color(0xffc7e4f3))
                : null,
          ),
          side: const WidgetStatePropertyAll(BorderSide.none),
        ),
    child: onPressed == null
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.block_outlined, size: 20),
              const SizedBox(width: 6),
              Flexible(child: child),
            ],
          )
        : child,
  );
  return Focus(
    canRequestFocus: false,
    child: Builder(
      builder: (context) {
        final focused = Focus.of(context).hasFocus;
        return Container(
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              width: 3,
              color: focused ? (dark ? Colors.white : const Color(0xff0c456e)) : Colors.transparent,
            ),
          ),
          child: button,
        );
      },
    ),
  );
}

// DNS URLs can carry private paths, user info and tokens. Never render them
// verbatim or expose encoded DNS stamps to accessibility services.
String _dns(String value) {
  if (value.startsWith('sdns://')) return 'sdns://…';
  if (!value.contains('://')) return value;
  final uri = Uri.tryParse(value);
  if (uri == null || uri.host.isEmpty) return '…';
  return Uri(scheme: uri.scheme, host: uri.host, port: uri.hasPort ? uri.port : null).toString();
}

class _Details extends StatefulWidget {
  final ServerData data;
  const _Details(this.data);
  @override
  State<_Details> createState() => _DetailsState();
}

class _DetailsState extends State<_Details> {
  final _scroll = ScrollController();
  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final data = widget.data;
    final ln = context.ln;
    final lines = [
      _safeName(data.name),
      ValidationUtils.normalizeServerAddress(data.ipAddress),
      data.domain,
      'IPv6 · ${data.ipv6 ? ln.transferYes : ln.transferNo}',
      'SNI · ${data.customSni?.isNotEmpty == true ? data.customSni : '—'}',
      '${ln.transferAuth} · ${data.tlsAuthenticationType.localized(context)}',
      'TLS · ${data.tlsFingerprint.localized(context)}',
      '${ln.transferCert} · ${data.certificate == null ? ln.transferNo : ln.transferYes}',
      'DNS',
      if (data.normalizedDnsServers.isEmpty) '—',
      ...data.normalizedDnsServers.map(_dns),
    ];
    return Focus(
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (event is KeyUpEvent || !_scroll.hasClients) return KeyEventResult.ignored;
        final down = event.logicalKey == LogicalKeyboardKey.arrowDown;
        if (!down && event.logicalKey != LogicalKeyboardKey.arrowUp) return KeyEventResult.ignored;
        _scroll.jumpTo((_scroll.offset + (down ? 100 : -100)).clamp(0, _scroll.position.maxScrollExtent));
        return KeyEventResult.handled;
      },
      child: AlertDialog(
        title: Text(ln.transferDetails),
        content: SizedBox(
          width: 620,
          height: MediaQuery.sizeOf(context).height * .5,
          child: Scrollbar(
            controller: _scroll,
            thumbVisibility: true,
            child: ListView.builder(
              controller: _scroll,
              itemCount: lines.length,
              itemBuilder: (_, i) => Padding(
                padding: const EdgeInsets.only(right: 14, bottom: 8),
                child: Text(lines[i], style: const TextStyle(fontSize: 20)),
              ),
            ),
          ),
        ),
        actions: [
          _button(context, autofocus: true, onPressed: () => Navigator.pop(context), child: Text(ln.windowClose)),
        ],
      ),
    );
  }
}
