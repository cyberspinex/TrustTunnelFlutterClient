import 'package:flutter/material.dart';
import 'package:trusttunnel/common/extensions/context_extensions.dart';
import 'package:trusttunnel/common/extensions/theme_extensions.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_controls.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_layout.dart';
import 'package:trusttunnel/feature/navigation/widgets/tv/tv_remote.dart';

class CustomDropdownMenu<T> extends StatelessWidget {
  final bool expanded;
  final T value;
  final List<T> values;
  final String Function(T item) toText;
  final String labelText;
  final String? errorText;
  final bool enabled;
  final EdgeInsets padding;
  final ValueChanged<T?>? onChanged;

  final Widget? Function(T item)? toWidget;

  const CustomDropdownMenu({
    super.key,
    required this.value,
    required this.values,
    required this.toText,
    required this.labelText,
    required this.onChanged,
    this.toWidget,
    this.enabled = true,
    this.padding = EdgeInsets.zero,
    this.errorText,
  }) : expanded = false;

  const CustomDropdownMenu.expanded({
    super.key,
    required this.value,
    required this.values,
    required this.labelText,
    required this.onChanged,
    required this.toText,
    this.toWidget,
    this.enabled = true,
    this.padding = EdgeInsets.zero,
    this.errorText,
  }) : expanded = true;

  @override
  Widget build(BuildContext context) {
    if (TvLayout.contains(context)) {
      return Padding(
        padding: padding,
        child: TvButton(
          label: labelText,
          detail: errorText ?? toText(value),
          icon: Icons.expand_more,
          onPressed: enabled && onChanged != null && values.isNotEmpty ? () => _selectOnTv(context) : null,
        ),
      );
    }

    return Padding(
      padding: padding,
      child: Theme(
        data: context.theme.copyWith(
          dropdownMenuTheme: enabled
              ? context.theme.extension<CustomDropdownMenuTheme>()!.enabled
              : context.theme.extension<CustomDropdownMenuTheme>()!.disabled,
        ),
        child: DropdownMenu<T>(
          initialSelection: value,
          label: Text(labelText),
          enabled: enabled,
          expandedInsets: expanded ? EdgeInsets.zero : null,
          onSelected: onChanged,
          errorText: errorText,
          hintText: labelText,
          requestFocusOnTap: false,
          dropdownMenuEntries: values
              .map(
                (e) => DropdownMenuEntry<T>(
                  value: e,
                  label: toText(e),
                  labelWidget: toWidget?.call(e),
                ),
              )
              .toList(),
        ),
      ),
    );
  }

  Future<void> _selectOnTv(BuildContext context) async {
    final selected = await showTvDialog<int>(
      context: context,
      builder: (context) => SimpleDialog(
        title: Text(labelText),
        children: [
          for (final (index, item) in values.indexed)
            TvButton(
              label: toText(item),
              selected: item == value,
              autofocus: item == value || (index == 0 && !values.contains(value)),
              onPressed: () => Navigator.of(context).pop(index),
            ),
        ],
      ),
    );
    if (selected != null && context.mounted) onChanged?.call(values[selected]);
  }
}
