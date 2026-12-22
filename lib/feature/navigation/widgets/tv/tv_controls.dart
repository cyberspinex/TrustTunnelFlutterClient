import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_layout.dart';

enum TvCheckState { unchecked, checked, partial }

const _focusWidth = 3.0;
const _frameGap = 4.0;

class TvButton extends StatelessWidget {
  const TvButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.detail,
    this.selected = false,
    this.checkState,
    this.primary = false,
    this.highlighted = false,
    this.singleLine = false,
    this.focusNode,
    this.autofocus = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;
  final String? detail;
  final bool selected;
  final TvCheckState? checkState;
  final bool primary;
  final bool highlighted;
  final bool singleLine;
  final FocusNode? focusNode;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final dark = theme.brightness == Brightness.dark;
    final compact = TvLayout.isCompact(context);
    final disabled = onPressed == null;
    final foreground = dark ? const Color(0xFFF1F6FC) : const Color(0xFF18283A);
    final disabledForeground = dark ? const Color(0xFFB6C5D5) : const Color(0xFF47566A);
    final focus = dark ? const Color(0xFFA6DAFF) : const Color(0xFF173F70);
    final surface = dark ? const Color(0xFF243548) : const Color(0xFFF4F7FB);
    final activeSurface = dark ? const Color(0xFF2D4966) : const Color(0xFFDAEAFB);
    final onSurface = disabled ? disabledForeground : foreground;
    final background = !disabled && (selected || primary) ? activeSurface : surface;
    final minimumSize = primary
        ? (compact ? const Size(360, 96) : const Size(440, 112))
        : Size(0, checkState == null ? 56 : 64);
    final leading = disabled ? Icons.block_outlined : icon;
    final trailing = switch (checkState) {
      TvCheckState.checked => Icons.check_box,
      TvCheckState.unchecked => Icons.check_box_outline_blank,
      TvCheckState.partial => Icons.indeterminate_check_box,
      null => selected ? Icons.check_rounded : null,
    };
    final button = OutlinedButton(
      onPressed: onPressed,
      focusNode: focusNode,
      autofocus: autofocus,
      style: ButtonStyle(
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        minimumSize: WidgetStatePropertyAll(minimumSize),
        maximumSize: primary ? WidgetStatePropertyAll(Size(minimumSize.width, double.infinity)) : null,
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 14, vertical: 8)),
        shape: const WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
        ),
        side: WidgetStateProperty.resolveWith(
          (states) => BorderSide(
            color: highlighted || states.contains(WidgetState.focused) ? focus : Colors.transparent,
            width: _focusWidth,
          ),
        ),
        foregroundColor: WidgetStatePropertyAll(onSurface),
        iconColor: WidgetStatePropertyAll(onSurface),
        backgroundColor: const WidgetStatePropertyAll(Colors.transparent),
        backgroundBuilder: (context, states, child) => Padding(
          padding: const EdgeInsets.all(_focusWidth + _frameGap),
          child: Ink(
            decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(5)),
            child: child,
          ),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leading != null) ...[
            Icon(leading, size: primary ? 30 : 24),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: detail == null ? CrossAxisAlignment.center : CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  maxLines: singleLine ? 1 : null,
                  overflow: singleLine ? TextOverflow.ellipsis : null,
                  style: theme.textTheme.bodyLarge?.copyWith(
                    fontSize: primary ? (compact ? 28 : 32) : 20,
                    fontWeight: FontWeight.w600,
                    height: 1.16,
                    color: onSurface,
                  ),
                  textAlign: detail == null ? TextAlign.center : TextAlign.start,
                ),
                if (detail case final description?) ...[
                  const SizedBox(height: 4),
                  Text(
                    description,
                    maxLines: singleLine ? 1 : null,
                    overflow: singleLine ? TextOverflow.ellipsis : null,
                    style: theme.textTheme.bodySmall?.copyWith(fontSize: 16, height: 1.25, color: onSurface),
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...[
            const SizedBox(width: 8),
            Icon(trailing, size: 23),
          ],
        ],
      ),
    );

    return MergeSemantics(
      child: Semantics(
        selected: checkState == null ? selected : null,
        checked: checkState == null ? null : checkState == TvCheckState.checked,
        mixed: checkState == TvCheckState.partial,
        child: button,
      ),
    );
  }
}

class TvStatus extends StatelessWidget {
  const TvStatus({super.key, required this.label, required this.icon});

  final String label;
  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final foreground = theme.brightness == Brightness.dark ? const Color(0xFFF1F6FC) : const Color(0xFF18283A);
    return Semantics(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 26, color: foreground),
          const SizedBox(width: 8),
          Flexible(
            child: Text(label, style: theme.textTheme.bodyLarge?.copyWith(fontSize: 24, color: foreground)),
          ),
        ],
      ),
    );
  }
}

/// The prominent connection name. The server list retains the complete name.
class TvConnectionTitle extends StatelessWidget {
  const TvConnectionTitle(this.name, {super.key, this.maxLines = 2});

  final String name;
  final int maxLines;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final theme = Theme.of(context);
      final preferredSize = TvLayout.isCompact(context) ? 36.0 : 44.0;
      final baseStyle = DefaultTextStyle.of(context).style.merge(theme.textTheme.displaySmall);
      final painter = TextPainter(
        maxLines: maxLines,
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
      );

      var style = baseStyle.copyWith(fontSize: preferredSize, height: 1.15);
      bool fits(String text) {
        painter.text = TextSpan(text: text, style: style);
        painter.layout(maxWidth: constraints.maxWidth);
        return !painter.didExceedMaxLines;
      }

      String visible;
      try {
        if (preferredSize > 36 && !fits(name)) {
          style = style.copyWith(fontSize: 36);
        }
        visible = fits(name) ? name : _shortenName(name, fits);
      } finally {
        painter.dispose();
      }

      return Text(
        visible,
        semanticsLabel: name,
        textAlign: TextAlign.center,
        style: style,
        maxLines: maxLines,
        overflow: TextOverflow.ellipsis,
      );
    },
  );

  static String _shortenName(String name, bool Function(String) fits) {
    final boundaries = CharacterBoundary(name);
    var result = '…';
    var min = 1;
    var max = name.length - 1;
    while (min <= max) {
      final retained = (min + max) ~/ 2;
      final tail = (retained + 2) ~/ 3;
      final headEnd = boundaries.getLeadingTextBoundaryAt(retained - tail)!;
      final tailStart = boundaries.getLeadingTextBoundaryAt(name.length - tail)!;
      final head = name.substring(0, headEnd).trimRight();
      final candidate = '$head…${name.substring(tailStart)}';
      if (fits(candidate)) {
        result = candidate;
        min = retained + 1;
      } else {
        max = retained - 1;
      }
    }
    return result;
  }
}
