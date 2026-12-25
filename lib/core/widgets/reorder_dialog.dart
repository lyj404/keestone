import 'package:material_ui/material_ui.dart';

import '../../l10n/app_localizations.dart';
import 'button_label.dart';

Future<List<T>?> showReorderDialog<T extends Object>(
  BuildContext context, {
  required String title,
  required Iterable<T> items,
  required String Function(T) label,
}) {
  final order = items.toList();
  final l10n = AppLocalizations.of(context)!;
  return showDialog<List<T>>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 380,
          height: MediaQuery.sizeOf(context).height * 0.45,
          child: ReorderableListView.builder(
            shrinkWrap: true,
            buildDefaultDragHandles: false,
            itemCount: order.length,
            onReorderItem: (oldIndex, newIndex) {
              setState(() => order.insert(newIndex, order.removeAt(oldIndex)));
            },
            itemBuilder: (context, index) {
              final item = order[index];
              return ListTile(
                key: ValueKey(item),
                title: Text(
                  label(item),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: ReorderableDragStartListener(
                  index: index,
                  child: const ColoredBox(
                    color: Colors.transparent,
                    child: Padding(
                      padding: EdgeInsets.all(10),
                      child: Icon(Icons.drag_handle_rounded),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: ButtonLabel(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, order),
            child: ButtonLabel(l10n.save),
          ),
        ],
      ),
    ),
  );
}
