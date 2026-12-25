import 'package:material_ui/material_ui.dart';

/// On Android, resizes only for an editable field on the foreground route.
class KeyboardAwareScaffold extends StatefulWidget {
  final PreferredSizeWidget? appBar;
  final Widget body;
  final Color? backgroundColor;

  const KeyboardAwareScaffold({
    super.key,
    this.appBar,
    required this.body,
    this.backgroundColor,
  });

  @override
  State<KeyboardAwareScaffold> createState() => _KeyboardAwareScaffoldState();
}

class _KeyboardAwareScaffoldState extends State<KeyboardAwareScaffold> {
  final _pageFocus = FocusNode(
    debugLabel: 'Keyboard-aware page',
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void dispose() {
    _pageFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (Theme.of(context).platform != TargetPlatform.android) {
      return _scaffold(resize: true);
    }

    final isCurrent = ModalRoute.isCurrentOf(context) ?? true;
    return Focus(
      focusNode: _pageFocus,
      includeSemantics: false,
      child: ListenableBuilder(
        listenable: FocusManager.instance,
        builder: (context, _) {
          final focused = FocusManager.instance.primaryFocus;
          final editor = isCurrent && _pageFocus.hasFocus
              ? focused?.context?.findAncestorWidgetOfExactType<EditableText>()
              : null;
          return _scaffold(
            resize:
                editor != null &&
                !editor.readOnly &&
                editor.keyboardType != TextInputType.none,
          );
        },
      ),
    );
  }

  Widget _scaffold({required bool resize}) => Scaffold(
    resizeToAvoidBottomInset: resize,
    appBar: widget.appBar,
    body: widget.body,
    backgroundColor: widget.backgroundColor,
  );
}
