import 'package:kpasslib/kpasslib.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/widgets/button_label.dart';
import '../../../l10n/app_localizations.dart';

class CustomFieldDraft {
  final String originalKey;
  final TextEditingController nameCtrl;
  final TextEditingController valueCtrl;
  final FocusNode nameFocus;
  bool protected;
  bool obscure;

  CustomFieldDraft({
    this.originalKey = '',
    String name = '',
    String value = '',
    this.protected = false,
  }) : nameCtrl = TextEditingController(text: name),
       valueCtrl = TextEditingController(text: value),
       nameFocus = FocusNode(),
       obscure = protected;

  String get name => nameCtrl.text.trim();

  KdbxTextField toKdbxField() =>
      KdbxTextField.fromText(text: valueCtrl.text, protected: protected);

  void dispose() {
    nameCtrl.dispose();
    valueCtrl.dispose();
    nameFocus.dispose();
  }
}

String? validateCustomFieldNames(
  Iterable<CustomFieldDraft> fields,
  AppLocalizations l10n, {
  Iterable<String> templateKeys = const [],
}) {
  final names = templateKeys.toSet();
  for (final field in fields) {
    final name = field.name;
    if (name.isEmpty) return l10n.fieldNameEmpty;
    if (AppConstants.isInternalField(name)) return l10n.fieldNameReserved(name);
    if (!names.add(name)) return l10n.fieldNameDuplicate(name);
  }
  return null;
}

class CustomFieldsEditor extends StatefulWidget {
  /// The enclosing form owns this list and disposes the remaining drafts.
  final List<CustomFieldDraft> fields;
  final VoidCallback? onChanged;
  final Map<String, Widget> standardFields;
  final List<Object> fieldOrder;

  const CustomFieldsEditor({
    super.key,
    required this.fields,
    this.onChanged,
    this.standardFields = const {},
    this.fieldOrder = const [],
  });

  @override
  State<CustomFieldsEditor> createState() => _CustomFieldsEditorState();
}

class _CustomFieldsEditorState extends State<CustomFieldsEditor> {
  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final rows = <Object, Widget>{
      ...widget.standardFields,
      for (final field in widget.fields)
        field: _buildCustomFieldRow(field, colorScheme, l10n),
    };
    final order = {...widget.fieldOrder.where(rows.containsKey), ...rows.keys};
    return Column(
      children: [
        for (final field in order)
          Column(
            key: ValueKey(field),
            children: [
              rows[field]!,
              Divider(
                height: 1,
                color: colorScheme.outlineVariant.withValues(alpha: 0.15),
              ),
            ],
          ),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: _addCustomField,
            icon: const Icon(Icons.add_rounded, size: 16),
            label: ButtonLabel(l10n.addCustomField),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          ),
        ),
      ],
    );
  }

  Widget _buildCustomFieldRow(
    CustomFieldDraft field,
    ColorScheme colorScheme,
    AppLocalizations l10n,
  ) {
    return Padding(
      key: ObjectKey(field),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          // Field name
          Expanded(
            flex: 2,
            child: TextFormField(
              controller: field.nameCtrl,
              onChanged: (_) => widget.onChanged?.call(),
              focusNode: field.nameFocus,
              decoration: InputDecoration(
                labelText: l10n.fieldName,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
                isDense: true,
              ),
              textInputAction: TextInputAction.next,
            ),
          ),
          const SizedBox(width: 8),
          // Field value
          Expanded(
            flex: 3,
            child: TextFormField(
              controller: field.valueCtrl,
              onChanged: (_) => widget.onChanged?.call(),
              obscureText: field.obscure,
              decoration: InputDecoration(
                labelText: l10n.fieldValue,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                filled: false,
                contentPadding: const EdgeInsets.symmetric(vertical: 8),
                isDense: true,
                suffixIcon: field.protected
                    ? IconButton(
                        icon: Icon(
                          field.obscure
                              ? Icons.visibility_off_rounded
                              : Icons.visibility_rounded,
                          size: 18,
                        ),
                        onPressed: () =>
                            setState(() => field.obscure = !field.obscure),
                      )
                    : null,
              ),
            ),
          ),
          // Protect toggle
          SizedBox(
            width: 36,
            height: 36,
            child: IconButton(
              icon: Icon(
                field.protected ? Icons.shield_rounded : Icons.shield_outlined,
                size: 18,
                color: field.protected
                    ? colorScheme.primary
                    : colorScheme.onSurfaceVariant,
              ),
              tooltip: field.protected
                  ? l10n.unprotectField
                  : l10n.protectField,
              padding: EdgeInsets.zero,
              onPressed: () {
                setState(() {
                  field.protected = !field.protected;
                  field.obscure = field.protected;
                });
                widget.onChanged?.call();
              },
            ),
          ),
          // Delete
          SizedBox(
            width: 36,
            height: 36,
            child: IconButton(
              icon: Icon(
                Icons.delete_outline_rounded,
                size: 18,
                color: colorScheme.error,
              ),
              padding: EdgeInsets.zero,
              onPressed: () => _deleteCustomField(field),
            ),
          ),
        ],
      ),
    );
  }

  void _addCustomField() {
    final field = CustomFieldDraft();
    setState(() => widget.fields.add(field));
    widget.onChanged?.call();
    field.nameFocus.requestFocus();
  }

  Future<void> _deleteCustomField(CustomFieldDraft field) async {
    final l10n = AppLocalizations.of(context)!;
    if (field.valueCtrl.text.isNotEmpty) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(l10n.delete),
          content: Text(l10n.deleteCustomFieldConfirm(field.nameCtrl.text)),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: ButtonLabel(l10n.cancel),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(ctx).colorScheme.error,
                foregroundColor: Theme.of(ctx).colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: ButtonLabel(l10n.delete),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    setState(() => widget.fields.remove(field));
    WidgetsBinding.instance.addPostFrameCallback((_) => field.dispose());
    widget.onChanged?.call();
  }
}
