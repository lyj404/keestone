import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/widgets/button_label.dart';
import '../../../l10n/app_localizations.dart';
import '../data/autotype_hotkey.dart';

Future<AutoTypeHotkey?> showAutoTypeHotkeyDialog(
  BuildContext context,
  AutoTypeHotkey current,
) {
  final l10n = AppLocalizations.of(context)!;
  AutoTypeHotkey? selected;
  var invalid = false;
  return showDialog<AutoTypeHotkey>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          if (event is! KeyDownEvent ||
              event.logicalKey == LogicalKeyboardKey.escape ||
              (event.physicalKey.usbHidUsage >= 0x700e0 &&
                  event.physicalKey.usbHidUsage <= 0x700e7)) {
            return KeyEventResult.ignored;
          }
          final shortcut = AutoTypeHotkey.fromEvent(event);
          if (shortcut == null &&
              !HardwareKeyboard.instance.isControlPressed &&
              !HardwareKeyboard.instance.isAltPressed &&
              !HardwareKeyboard.instance.isMetaPressed &&
              (event.logicalKey == LogicalKeyboardKey.tab ||
                  event.logicalKey == LogicalKeyboardKey.enter ||
                  event.logicalKey == LogicalKeyboardKey.space)) {
            return KeyEventResult.ignored;
          }
          setState(() {
            selected = shortcut;
            invalid = shortcut == null;
          });
          return KeyEventResult.handled;
        },
        child: AlertDialog(
          title: Text(l10n.autotypeHotkeyChange),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(l10n.autotypeHotkeyRecord),
              const SizedBox(height: 12),
              Text(
                invalid
                    ? l10n.autotypeHotkeyInvalid
                    : (selected ?? current).label,
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: invalid ? Theme.of(context).colorScheme.error : null,
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, AutoTypeHotkey.standard),
              child: ButtonLabel(l10n.autotypeHotkeyReset),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: ButtonLabel(l10n.cancel),
            ),
            FilledButton(
              onPressed: selected == null
                  ? null
                  : () => Navigator.pop(context, selected),
              child: ButtonLabel(l10n.save),
            ),
          ],
        ),
      ),
    ),
  );
}
