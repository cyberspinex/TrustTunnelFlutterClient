part of 'app_vpn_screen.dart';

enum _Filter { all, selected, system }

enum _Mode { off, include, exclude }

class _Row {
  _Row(this.apps) : packages = apps.map((app) => app.package).toList();
  _Row.missing(String package) : apps = const [], packages = [package];

  final List<_App> apps;
  final List<String> packages;

  String get title => apps.isEmpty ? packages.first : apps.first.name;
  String get letter => title.characters.first.toUpperCase();

  TvCheckState selection(Set<String> saved) {
    if (packages.every(saved.contains)) return TvCheckState.checked;
    if (packages.any(saved.contains)) return TvCheckState.partial;
    return TvCheckState.unchecked;
  }

  bool matches(String query) =>
      query.isEmpty ||
      packages.any((p) => p.toLowerCase().contains(query)) ||
      apps.any((app) => app.name.toLowerCase().contains(query));
}

class _TvAppVpnView extends StatefulWidget {
  const _TvAppVpnView({
    required this.saved,
    required this.groups,
    required this.initialPackage,
    required this.onPackageFocused,
    required this.catalogFailed,
    required this.retry,
    required this.connection,
    required this.active,
    required this.pending,
    required this.changes,
    required this.reconnect,
    required this.refresh,
    required this.retrySave,
    required this.applying,
    required this.message,
    required this.save,
  });

  final _Rules saved;
  final List<List<_App>>? groups;
  final String? initialPackage;
  final ValueChanged<String>? onPackageFocused;
  final bool catalogFailed;
  final VoidCallback retry;
  final String connection;
  final String? active;
  final bool pending;
  final VoidCallback? changes;
  final VoidCallback? reconnect;
  final VoidCallback? refresh;
  final VoidCallback? retrySave;
  final bool applying;
  final String? message;
  final void Function(String revision, {bool? enabled, bool? bypass, Set<String>? packages}) save;

  @override
  State<_TvAppVpnView> createState() => _TvAppVpnViewState();
}

class _TvAppVpnViewState extends State<_TvAppVpnView> {
  final _sidebarFocus = FocusNode(canRequestFocus: false);
  final _mode = FocusNode();
  final _filters = {for (final filter in _Filter.values) filter: FocusNode()};
  final _list = FocusNode(debugLabel: 'TV apps list');
  final _retry = FocusNode();
  final _apply = FocusNode();
  final _retrySave = FocusNode();
  final _refreshStatus = FocusNode();
  final _scroll = ScrollController();
  final _search = TextEditingController();
  _Filter _filter = _Filter.all;
  List<_Row> _rows = [];
  int _index = 0;
  late String? _package = widget.initialPackage;
  bool _hasInstalledSelection = false;
  double _extent = 0;
  int _repeats = 0;

  @override
  void initState() {
    super.initState();
    _refresh();
    _list.addListener(_listFocusChanged);
    _afterLayout(() {
      if (!widget.saved.enabled) {
        _mode.requestFocus();
      } else if (widget.catalogFailed) {
        _retry.requestFocus();
      } else if (widget.groups != null) {
        _enterList();
      }
    });
  }

  @override
  void dispose() {
    _list.removeListener(_listFocusChanged);
    for (final node in [_sidebarFocus, _mode, ..._filters.values, _list, _retry, _apply, _retrySave, _refreshStatus]) {
      node.dispose();
    }
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(_TvAppVpnView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((_apply.hasFocus && widget.reconnect == null) ||
        (_retrySave.hasFocus && widget.retrySave == null) ||
        (_refreshStatus.hasFocus && widget.refresh == null)) {
      _afterLayout(_focusFilter);
    }
    if (oldWidget.groups == widget.groups &&
        oldWidget.saved.revision == widget.saved.revision &&
        oldWidget.catalogFailed == widget.catalogFailed) {
      return;
    }

    final entering = _retry.hasFocus || (oldWidget.groups == null && widget.saved.enabled && !_sidebarFocus.hasFocus);
    final inList = _list.hasFocus;
    _refresh();
    if (widget.catalogFailed) {
      if (inList || entering) _afterLayout(_retry.requestFocus);
    } else if (inList && _rows.isEmpty) {
      if (_filter == _Filter.selected) {
        _filter = _Filter.all;
        _refresh();
      }
      _afterLayout(_focusFilter);
    } else if (entering || inList) {
      _afterLayout(_enterList);
    }
  }

  void _afterLayout(VoidCallback action) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.isCurrentOf(context) != false) action();
    });
  }

  // The Android catalog is already sorted and grouped by UID. Keep that order
  // even when a package changes selection or matches by another group member.
  void _refresh() {
    final query = _search.text.trim().toLowerCase();
    final selected = widget.saved.packages;
    final installed = <String>{};
    final rows = <_Row>[];
    for (final apps in widget.groups ?? const <List<_App>>[]) {
      final row = _Row(apps);
      installed.addAll(row.packages);
      if (_filter == _Filter.selected && !row.packages.any(selected.contains)) continue;
      if (_filter == _Filter.system && !apps.any((app) => app.system)) continue;
      if (row.matches(query)) rows.add(row);
    }
    _hasInstalledSelection = selected.any(installed.contains);
    if (_filter == _Filter.selected && widget.groups != null) {
      final missing = selected.difference(installed).toList()..sort();
      rows.addAll(missing.map(_Row.missing).where((row) => row.matches(query)));
    }
    _rows = rows;
    if (rows.isEmpty) return;
    final retained = rows.indexWhere((row) => row.packages.contains(_package));
    _index = retained >= 0 ? retained : _index.clamp(0, rows.length - 1);
    _package = rows[_index].packages.first;
    _afterLayout(_reveal);
  }

  void _listFocusChanged() {
    setState(() {});
    if (_list.hasFocus) _reveal();
  }

  void _focusFilter() {
    final node = _filters[_filter]!;
    node.requestFocus();
    final target = node.context;
    if (target != null) Scrollable.ensureVisible(target, alignment: .4);
  }

  void _enterList() {
    if (widget.catalogFailed) {
      _retry.requestFocus();
    } else if (_rows.isEmpty) {
      _focusFilter();
    } else {
      _list.requestFocus();
      _reveal();
    }
  }

  // One focus node for the virtual list keeps focus alive when a row is
  // recycled, removed by a filter, or moved by an Android package update.
  void _reveal() {
    if (_rows.isEmpty || !_scroll.hasClients) return;
    if (_list.hasFocus) widget.onPackageFocused?.call(_rows[_index].packages.first);
    final position = _scroll.position;
    final top = _index * _extent;
    final bottom = top + _extent;
    final offset = position.pixels;
    if (top < offset || bottom > offset + position.viewportDimension) {
      final target = top < offset ? top : bottom - position.viewportDimension;
      _scroll.jumpTo(target.clamp(0.0, position.maxScrollExtent));
    }
  }

  void _moveTo(int index) {
    if (_rows.isEmpty) return;
    setState(() {
      _index = index.clamp(0, _rows.length - 1);
      _package = _rows[_index].packages.first;
    });
    _reveal();
  }

  KeyEventResult _listKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || _rows.isEmpty) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.arrowUp) {
      _repeats = event is KeyRepeatEvent ? _repeats + 1 : 0;
      final step = _repeats >= 8 ? 3 : 1;
      _moveTo(_index + (key == LogicalKeyboardKey.arrowUp ? -step : step));
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      _focusFilter();
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (event is KeyDownEvent && _filter == _Filter.all) _chooseLetter();
    } else if (key == LogicalKeyboardKey.select ||
        key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      if (event is KeyDownEvent) _toggle(_rows[_index]);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Future<void> _chooseLetter() async {
    final letters = _rows.map((row) => row.letter).toSet();
    final current = _rows[_index].letter;
    final letter = await showTvDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(context.ln.tvAppsByLetter),
        scrollable: true,
        content: SizedBox(
          width: 520,
          child: Wrap(
            children: [
              for (final letter in letters)
                TvButton(
                  label: letter,
                  autofocus: current == letter,
                  onPressed: () => Navigator.pop(dialog, letter),
                ),
            ],
          ),
        ),
      ),
    );
    if (!mounted || letter == null) return;
    final index = _rows.indexWhere((row) => row.letter == letter);
    if (index >= 0) _moveTo(index);
  }

  _Mode get _currentMode => !widget.saved.enabled
      ? _Mode.off
      : widget.saved.bypass
      ? _Mode.exclude
      : _Mode.include;

  String _modeTitle(_Mode mode) => switch (mode) {
    _Mode.off => context.ln.tvDisabled,
    _Mode.include => context.ln.appVpnInclude,
    _Mode.exclude => context.ln.appVpnExclude,
  };

  Future<void> _chooseMode() async {
    final saved = widget.saved;
    final current = _currentMode;
    final ln = context.ln;
    var review = false;
    final choice = await showTvDialog<_Mode>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(ln.tvAppsMode),
        scrollable: true,
        content: SizedBox(
          width: 560,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final mode in _Mode.values)
                TvButton(
                  label: _modeTitle(mode),
                  detail: switch (mode) {
                    _Mode.off => ln.appVpnOff,
                    _Mode.include => ln.tvAppsOthersBypass,
                    _Mode.exclude => ln.tvAppsOthersVpn,
                  },
                  selected: current == mode,
                  autofocus: current == mode,
                  onPressed: () => Navigator.pop(dialog, mode),
                ),
              if (widget.changes != null)
                TvButton(
                  label: ln.tvAppsChanges,
                  onPressed: () {
                    review = true;
                    Navigator.pop(dialog);
                  },
                ),
              _TvRuleLine(ln.appVpnLockdown),
            ],
          ),
        ),
      ),
    );
    if (!mounted) return;
    if (review) {
      widget.changes?.call();
      return;
    }
    if (choice == null || choice == current) return;
    widget.save(
      saved.revision,
      enabled: choice != _Mode.off,
      bypass: choice == _Mode.off ? saved.bypass : choice == _Mode.exclude,
    );
  }

  Future<void> _toggle(_Row row) async {
    final saved = widget.saved;
    final selection = row.selection(saved.packages);
    bool? select = selection != TvCheckState.checked;
    if (row.apps.length > 1) {
      final ln = context.ln;
      select = await showTvDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          scrollable: true,
          title: Text('${ln.tvAppsShared} · ${row.apps.length}'),
          content: SizedBox(
            width: 560,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(ln.appVpnSharedUid),
                if (selection == TvCheckState.partial) Text(ln.tvAppsPartial),
                for (final app in row.apps)
                  Focus(
                    child: Builder(
                      builder: (context) => DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border.all(
                            color: Focus.of(context).hasFocus
                                ? Theme.of(context).colorScheme.onSurface
                                : Colors.transparent,
                            width: 3,
                          ),
                        ),
                        child: ListTile(
                          leading: Icon(
                            saved.packages.contains(app.package) ? Icons.check_box : Icons.check_box_outline_blank,
                          ),
                          title: Text(app.name),
                          subtitle: Text(app.package),
                        ),
                      ),
                    ),
                  ),
                TvButton(label: ln.cancel, autofocus: true, onPressed: () => Navigator.pop(dialog)),
                if (selection != TvCheckState.unchecked)
                  TvButton(label: ln.tvAppsClearGroup, onPressed: () => Navigator.pop(dialog, false)),
                if (selection != TvCheckState.checked)
                  TvButton(label: ln.tvAppsSelectGroup, onPressed: () => Navigator.pop(dialog, true)),
              ],
            ),
          ),
        ),
      );
      if (!mounted || select == null) return;
      // Never apply a confirmation to different members after a catalog refresh.
      final packages = row.packages.toSet();
      if (!_rows.any(
        (current) => current.packages.length == packages.length && packages.containsAll(current.packages),
      )) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(ln.appVpnChanged)));
        return;
      }
    }
    final updated = {...saved.packages};
    if (select) {
      updated.addAll(row.packages);
    } else {
      updated.removeAll(row.packages);
    }
    widget.save(saved.revision, packages: updated);
  }

  void _clearSearch() {
    _search.clear();
    setState(_refresh);
    _afterLayout(_enterList);
  }

  Widget _sidebar() {
    final ln = context.ln;
    return Focus(
      focusNode: _sidebarFocus,
      canRequestFocus: false,
      onKeyEvent: (_, event) {
        if (event.logicalKey != LogicalKeyboardKey.arrowRight ||
            event is KeyUpEvent ||
            FocusManager.instance.primaryFocus?.context?.findAncestorWidgetOfExactType<EditableText>() != null) {
          return KeyEventResult.ignored;
        }
        if (_rows.isNotEmpty || widget.catalogFailed) _enterList();
        return KeyEventResult.handled;
      },
      child: SingleChildScrollView(
        primary: false,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TvButton(label: ln.tvAppsMode, focusNode: _mode, onPressed: _chooseMode),
            for (final filter in _Filter.values)
              TvButton(
                label: switch (filter) {
                  _Filter.all => ln.tvAppsAll,
                  _Filter.selected => '${ln.tvAppsSelected} · ${widget.saved.packages.length}',
                  _Filter.system => ln.tvAppsSystem,
                },
                selected: _filter == filter,
                focusNode: _filters[filter],
                onPressed: () => setState(() {
                  _filter = filter;
                  _index = 0;
                  _refresh();
                }),
              ),
            TvTextInput(
              builder: (_, node, editing, edit) => TextField(
                controller: _search,
                focusNode: node,
                canRequestFocus: editing,
                onTap: edit,
                decoration: InputDecoration(
                  labelText: ln.tvAppsSearch,
                  hintText: ln.appVpnSearch,
                  prefixIcon: const Icon(Icons.search),
                ),
                textInputAction: TextInputAction.search,
                onChanged: (_) => setState(_refresh),
                onSubmitted: (_) => _enterList(),
              ),
            ),
            if (_search.text.isNotEmpty) TvButton(label: ln.tvAppsClear, onPressed: _clearSearch),
            if (widget.retrySave != null)
              TvButton(label: ln.appVpnRetry, focusNode: _retrySave, onPressed: widget.retrySave),
            if (widget.refresh != null)
              TvButton(label: ln.tvAppsRefresh, focusNode: _refreshStatus, onPressed: widget.refresh),
            if (widget.pending)
              TvButton(label: ln.appVpnReconnect, focusNode: _apply, icon: Icons.sync, onPressed: widget.reconnect),
            _TvRuleLine(ln.appVpnLockdown),
          ],
        ),
      ),
    );
  }

  Widget _catalog() {
    final ln = context.ln;
    if (widget.catalogFailed) {
      return Center(
        child: TvButton(label: ln.appVpnRetryApps, focusNode: _retry, onPressed: widget.retry),
      );
    }
    if (widget.groups == null) return const Center(child: CircularProgressIndicator());
    if (_rows.isEmpty) return Center(child: Text(ln.appVpnNoMatches));
    final scaler = MediaQuery.textScalerOf(context);
    final height = (scaler.scale(20) * 1.16 + scaler.scale(16) * 1.25 + 40).ceilToDouble();
    if (_extent != height) {
      _extent = height;
      _afterLayout(_reveal);
    }
    return Focus(
      focusNode: _list,
      onKeyEvent: _listKey,
      child: ExcludeFocus(
        child: ListView.builder(
          controller: _scroll,
          itemExtent: height,
          itemCount: _rows.length,
          itemBuilder: (_, index) {
            final row = _rows[index];
            final checked = row.selection(widget.saved.packages);
            final detail = [
              if (row.apps.isEmpty) ln.appVpnMissing,
              if (row.apps.length > 1) '${ln.tvAppsShared} · ${row.apps.length}',
              if (checked == TvCheckState.partial) ln.tvAppsPartial,
              if (row.apps.isNotEmpty) row.packages.first,
              if (row.apps.any((a) => a.system)) ln.appVpnSystemApp,
            ];
            final focused = _list.hasFocus && index == _index;
            return Semantics(
              focused: focused,
              child: TvButton(
                label: row.title,
                detail: detail.join(' · '),
                singleLine: true,
                checkState: checked,
                highlighted: focused,
                onPressed: () {
                  _moveTo(index);
                  _list.requestFocus();
                  _toggle(row);
                },
              ),
            );
          },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final ln = context.ln;
    final theme = Theme.of(context).textTheme;
    final saved = widget.saved;
    final notice = widget.applying
        ? ln.tvAppsApplying
        : widget.message ??
              (saved.enabled && widget.groups != null && !_hasInstalledSelection
                  ? saved.bypass
                        ? ln.appVpnNoExclusions
                        : ln.appVpnEmpty
                  : widget.pending
                  ? ln.appVpnPending
                  : null);
    return PopScope(
      canPop: _search.text.isEmpty,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && _search.text.isNotEmpty) _clearSearch();
      },
      child: LayoutBuilder(
        builder: (context, constraints) {
          final short = constraints.maxHeight < 260;
          return Column(
            children: [
              if (!short)
                ConstrainedBox(
                  constraints: BoxConstraints(maxHeight: constraints.maxHeight * .45),
                  child: SingleChildScrollView(
                    primary: false,
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(child: Text(ln.tvAppVpn, style: theme.titleLarge)),
                            Flexible(child: Text(widget.connection, style: theme.titleMedium)),
                          ],
                        ),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (widget.active case final active?)
                              Expanded(child: Text(ln.appVpnInUse(active), style: theme.bodySmall)),
                            Expanded(
                              child: Text(
                                '${ln.tvNextServer} · ${_modeTitle(_currentMode)} · ${saved.packages.length}',
                                style: theme.bodySmall,
                              ),
                            ),
                          ],
                        ),
                        if (notice != null) Text(notice, style: theme.bodySmall),
                      ],
                    ),
                  ),
                ),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(flex: 34, child: _sidebar()),
                    const SizedBox(width: 16),
                    Expanded(flex: 66, child: _catalog()),
                  ],
                ),
              ),
              if (!short && _filter == _Filter.all && _rows.isNotEmpty)
                Text(
                  '← ${ln.tvAppsFilters}     OK · ${ln.tvAppsToggle}     → ${ln.tvAppsByLetter}',
                  style: theme.bodySmall,
                ),
            ],
          );
        },
      ),
    );
  }
}
