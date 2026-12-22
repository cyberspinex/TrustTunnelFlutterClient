import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Traversal highlights a field. OK hands focus to its editable text and IME.
class TvTextInput extends StatefulWidget {
  const TvTextInput({super.key, required this.builder, this.autofocus = false});

  final Widget Function(BuildContext, FocusNode, bool, VoidCallback) builder;
  final bool autofocus;

  @override
  State<TvTextInput> createState() => _TvTextInputState();
}

class _TvTextInputState extends State<TvTextInput> with WidgetsBindingObserver {
  final _fieldFocus = FocusNode(debugLabel: 'TV input');
  final _editorFocus = FocusNode(debugLabel: 'TV editable text', skipTraversal: true);
  bool _editing = false;
  bool _keyboardVisible = false;

  @override
  void initState() {
    super.initState();
    _editorFocus.addListener(_onEditorFocusChanged);
    WidgetsBinding.instance.addObserver(this);
  }

  void _edit() {
    if (_editing) return;
    setState(() {
      _editing = true;
      _keyboardVisible = View.of(context).viewInsets.bottom > 0;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _editing && ModalRoute.isCurrentOf(context) != false) _editorFocus.requestFocus();
    });
  }

  void _finishEditing({required bool restoreFocus}) {
    if (!_editing) return;
    setState(() {
      _editing = false;
      _keyboardVisible = false;
    });
    if (restoreFocus && ModalRoute.isCurrentOf(context) != false) _fieldFocus.requestFocus();
  }

  void _onEditorFocusChanged() {
    if (_editing && !_editorFocus.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_editorFocus.hasFocus) _finishEditing(restoreFocus: false);
      });
    }
  }

  @override
  void didChangeMetrics() {
    if (!_editing) return;
    final visible = View.of(context).viewInsets.bottom > 0;
    if (_keyboardVisible && !visible) {
      _finishEditing(restoreFocus: _editorFocus.hasPrimaryFocus);
    }
    _keyboardVisible = visible;
  }

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _fieldFocus,
    autofocus: widget.autofocus,
    onKeyEvent: (_, event) {
      final key = event.logicalKey;
      if (!_editing &&
          _fieldFocus.hasPrimaryFocus &&
          event is KeyDownEvent &&
          (key == LogicalKeyboardKey.select ||
              key == LogicalKeyboardKey.enter ||
              key == LogicalKeyboardKey.numpadEnter)) {
        _edit();
        return KeyEventResult.handled;
      }
      if (_editing && event is KeyDownEvent && key == LogicalKeyboardKey.escape) {
        _finishEditing(restoreFocus: true);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
    child: ListenableBuilder(
      listenable: _fieldFocus,
      builder: (context, _) => DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            width: 3,
            color: _fieldFocus.hasFocus ? Theme.of(context).colorScheme.onSurface : Colors.transparent,
          ),
        ),
        child: Padding(
          padding: const EdgeInsets.all(7),
          child: widget.builder(context, _editorFocus, _editing, _edit),
        ),
      ),
    ),
  );

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _editorFocus.removeListener(_onEditorFocusChanged);
    _editorFocus.dispose();
    _fieldFocus.dispose();
    super.dispose();
  }
}
