import 'package:flutter/material.dart';
import 'package:trusttunnel/common/extensions/context_extensions.dart';
import 'package:trusttunnel/common/extensions/theme_extensions.dart';
import 'package:trusttunnel/common/localization/localization.dart';
import 'package:trusttunnel/widgets/custom_alert_dialog.dart';

class DiscardChangesDialog extends StatelessWidget {
  final VoidCallback onDiscardPressed;
  final bool autofocusCancel;

  const DiscardChangesDialog({
    super.key,
    required this.onDiscardPressed,
    this.autofocusCancel = false,
  });

  @override
  Widget build(BuildContext context) => CustomAlertDialog(
    title: context.ln.discardChangesDialogTitle,
    scrollable: true,
    content: Text(context.ln.discardChangesDialogDescription),
    actionsBuilder: (spacing) => [
      TextButton(
        autofocus: autofocusCancel,
        onPressed: context.pop,
        child: Text(context.ln.cancel),
      ),
      Theme(
        data: context.theme.copyWith(
          textButtonTheme: context.theme.extension<CustomTextButtonTheme>()?.danger,
        ),
        child: TextButton(
          onPressed: () {
            context.pop();
            onDiscardPressed();
          },
          child: Text(context.ln.discardChanges),
        ),
      ),
    ],
  );
}
