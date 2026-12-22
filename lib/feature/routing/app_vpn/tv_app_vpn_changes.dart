part of 'app_vpn_screen.dart';

/// Snapshot of the two rules at the time the dialog opened.
class _TvRuleChanges extends StatelessWidget {
  const _TvRuleChanges({
    required this.active,
    required this.next,
    required this.previous,
    required this.desired,
    required this.effective,
    required this.reconnect,
  });

  final String active;
  final String next;
  final Set<String> previous;
  final Set<String> desired;
  final Set<String> effective;
  final bool reconnect;

  @override
  Widget build(BuildContext context) {
    final ln = context.ln;
    final theme = Theme.of(context);
    // Compare the actual rules, including saved packages absent from this device.
    final added = desired.difference(previous).toList()..sort();
    final removed = previous.difference(desired).toList()..sort();

    return AlertDialog(
      scrollable: true,
      title: Text(ln.tvAppsChanges),
      content: SizedBox(
        width: 600,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _TvRuleLine(ln.appVpnInUse(active)),
            Text(ln.appVpnActivePackages(effective.length), style: theme.textTheme.bodySmall),
            _TvRuleLine('${ln.tvNextServer} · $next'),
            if (added.isNotEmpty) ...[
              Text('${ln.tvAppsAdded} · ${added.length}', style: theme.textTheme.titleMedium),
              for (final name in added) _TvRuleLine('+ $name'),
            ],
            if (removed.isNotEmpty) ...[
              Text('${ln.tvAppsRemoved} · ${removed.length}', style: theme.textTheme.titleMedium),
              for (final name in removed) _TvRuleLine('− $name'),
            ],
            _TvRuleLine(ln.appVpnLockdown),
            if (reconnect) _TvRuleLine(ln.appVpnReconnectHint),
            TvButton(
              label: reconnect ? ln.cancel : MaterialLocalizations.of(context).okButtonLabel,
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
            ),
            if (reconnect) TvButton(label: ln.appVpnReconnect, onPressed: () => Navigator.pop(context, true)),
          ],
        ),
      ),
    );
  }
}

/// Long summaries and warnings must be reachable with directional keys.
class _TvRuleLine extends StatelessWidget {
  const _TvRuleLine(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Focus(
    child: Builder(
      builder: (context) => Container(
        alignment: AlignmentDirectional.centerStart,
        constraints: const BoxConstraints(minHeight: 56),
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          border: Border.all(
            width: 3,
            color: Focus.of(context).hasFocus ? Theme.of(context).colorScheme.onSurface : Colors.transparent,
          ),
        ),
        child: Text(text),
      ),
    ),
  );
}
