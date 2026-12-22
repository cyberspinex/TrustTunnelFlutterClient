import 'package:flutter/material.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_remote.dart';

/// Spacing and typography for routes hosted by the Android TV navigator.
class TvLayout extends StatelessWidget {
  const TvLayout({super.key, required this.child});

  final Widget child;

  static bool contains(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_TvLayoutScope>() != null || TvRemote.isActive(context);

  static bool isCompact(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return size.width < 960 || size.height < 540;
  }

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    final compact = isCompact(context);
    final theme = Theme.of(context);
    final text = theme.textTheme.copyWith(
      displaySmall: theme.textTheme.displaySmall?.copyWith(fontSize: compact ? 36 : 44, height: 1.15),
      titleLarge: theme.textTheme.titleLarge?.copyWith(fontSize: compact ? 28 : 32, height: 1.15),
      titleMedium: theme.textTheme.titleMedium?.copyWith(fontSize: 22),
      titleSmall: theme.textTheme.titleSmall?.copyWith(fontSize: 20),
      bodyLarge: theme.textTheme.bodyLarge?.copyWith(fontSize: 20),
      bodyMedium: theme.textTheme.bodyMedium?.copyWith(fontSize: 20),
      bodySmall: theme.textTheme.bodySmall?.copyWith(fontSize: 16),
      labelLarge: theme.textTheme.labelLarge?.copyWith(fontSize: 20),
    );
    return _TvLayoutScope(
      child: Theme(
        data: theme.copyWith(
          textTheme: text,
          visualDensity: VisualDensity.standard,
          appBarTheme: theme.appBarTheme.copyWith(titleTextStyle: text.titleLarge),
          listTileTheme: theme.listTileTheme.copyWith(
            minTileHeight: 56,
            titleTextStyle: text.bodyLarge,
            subtitleTextStyle: text.bodySmall,
          ),
        ),
        child: SafeArea(
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: size.width * .05, vertical: size.height * .05),
            child: FocusTraversalGroup(child: child),
          ),
        ),
      ),
    );
  }
}

class _TvLayoutScope extends InheritedWidget {
  const _TvLayoutScope({required super.child});

  @override
  bool updateShouldNotify(_TvLayoutScope oldWidget) => false;
}
