import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Keep Flutter's directional traversal and Android's Back and Home handling.
class TvRemote extends StatelessWidget {
  const TvRemote({super.key, required this.child});

  final Widget child;

  static bool isActive(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_TvRemoteScope>() != null;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    onKeyEvent: (_, event) {
      final key = event.logicalKey;
      return event is KeyRepeatEvent &&
              (key == LogicalKeyboardKey.select ||
                  key == LogicalKeyboardKey.enter ||
                  key == LogicalKeyboardKey.numpadEnter)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    },
    child: _TvRemoteScope(child: child),
  );
}

class _TvRemoteScope extends InheritedWidget {
  const _TvRemoteScope({required super.child});

  @override
  bool updateShouldNotify(_TvRemoteScope oldWidget) => false;
}

Future<T?> showTvDialog<T>({required BuildContext context, required WidgetBuilder builder}) => showDialog<T>(
  context: context,
  requestFocus: true,
  traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
  builder: builder,
);
