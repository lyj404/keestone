import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:kpasslib/kpasslib.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/widgets/button_label.dart';
import '../../../l10n/app_localizations.dart';
import '../../database/providers/database_provider.dart';
import '../../entry/data/entry_fields.dart';
import '../data/template_service.dart';

Future<EntryTemplate?> pickTemplate(BuildContext context) =>
    showModalBottomSheet<EntryTemplate>(
      context: context,
      useSafeArea: true,
      builder: (_) => const _TemplatePicker(),
    );

class _TemplatePicker extends ConsumerStatefulWidget {
  const _TemplatePicker();

  @override
  ConsumerState<_TemplatePicker> createState() => _TemplatePickerState();
}

class _TemplatePickerState extends ConsumerState<_TemplatePicker> {
  bool _managing = false;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final db = ref.watch(databaseProvider).value;
    final custom = db == null
        ? const <EntryTemplate>[]
        : readCustomTemplates(db);
    return SafeArea(
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          if (_managing && db != null) ...[
            ListTile(
              leading: IconButton(
                icon: const Icon(Icons.arrow_back_rounded),
                tooltip: MaterialLocalizations.of(context).backButtonTooltip,
                onPressed: () => setState(() => _managing = false),
              ),
              title: Text(l10n.manageTemplates),
            ),
            for (final template in custom)
              ListTile(
                leading: const Icon(Icons.edit_outlined),
                title: Text(templateDisplayName(template, l10n)),
                onTap: () => _edit(db, template),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline_rounded),
                  tooltip: l10n.deleteTemplate,
                  onPressed: () => _delete(db, template),
                ),
              ),
            ListTile(
              leading: const Icon(Icons.add_rounded),
              title: Text(l10n.newTemplate),
              onTap: () => _edit(db),
            ),
          ] else ...[
            for (final template in [...builtInTemplates, ...custom])
              ListTile(
                leading: Icon(templateIcon(template.icon)),
                title: Text(templateDisplayName(template, l10n)),
                onTap: () => Navigator.pop(context, template),
              ),
            if (db != null)
              ListTile(
                leading: const Icon(Icons.settings_outlined),
                title: Text(l10n.manageTemplates),
                onTap: () => setState(() => _managing = true),
              ),
          ],
        ],
      ),
    );
  }

  Future<void> _edit(KdbxDatabase db, [EntryTemplate? original]) async {
    final template = await showDialog<EntryTemplate>(
      context: context,
      builder: (_) => _TemplateEditor(template: original),
    );
    if (!mounted || template == null) return;
    final service = ref.read(databaseServiceProvider);
    if (!identical(service.db, db)) return;
    final templates = readCustomTemplates(db);
    final index = templates.indexWhere((item) => item.id == template.id);
    if (index == -1) {
      if (original != null) return;
      templates.add(template);
    } else {
      templates[index] = template;
    }
    writeCustomTemplates(db, templates);
    service.markDirty();
    setState(() {});
  }

  Future<void> _delete(KdbxDatabase db, EntryTemplate template) async {
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n.deleteTemplate),
        content: Text(l10n.deleteTemplateConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: ButtonLabel(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: ButtonLabel(l10n.delete),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    final service = ref.read(databaseServiceProvider);
    if (!identical(service.db, db)) return;
    final templates = readCustomTemplates(db);
    templates.removeWhere((item) => item.id == template.id);
    writeCustomTemplates(db, templates);
    service.markDirty();
    setState(() {});
  }
}

class _TemplateFieldDraft {
  final String? standardKey;
  String name;
  bool protected;

  _TemplateFieldDraft(this.name, {this.standardKey, this.protected = false});
}

class _TemplateEditor extends StatefulWidget {
  final EntryTemplate? template;

  const _TemplateEditor({this.template});

  @override
  State<_TemplateEditor> createState() => _TemplateEditorState();
}

class _TemplateEditorState extends State<_TemplateEditor> {
  late String _name;
  late final List<_TemplateFieldDraft> _fields;
  String? _error;

  @override
  void initState() {
    super.initState();
    final template = widget.template;
    _name = template?.customName ?? '';
    _fields = [
      for (final field
          in template?.fields ??
              AppConstants.standardKeys.map(configuredTemplateField))
        _TemplateFieldDraft(
          field.key,
          standardKey: AppConstants.standardKeys.contains(field.key)
              ? field.key
              : null,
          protected: field.protected,
        ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final remaining = AppConstants.standardKeys.where(
      (key) => !_fields.any((field) => field.standardKey == key),
    );
    return Dialog(
      child: SizedBox(
        width: 480,
        child: ReorderableListView.builder(
          shrinkWrap: true,
          buildDefaultDragHandles: false,
          padding: const EdgeInsets.all(16),
          itemCount: _fields.length,
          onReorderItem: (oldIndex, newIndex) {
            setState(
              () => _fields.insert(newIndex, _fields.removeAt(oldIndex)),
            );
          },
          itemBuilder: (context, index) =>
              _fieldRow(_fields[index], index, l10n),
          header: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.template == null ? l10n.newTemplate : l10n.editTemplate,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: 12),
              TextFormField(
                initialValue: _name,
                onChanged: (value) => _name = value,
                decoration: InputDecoration(labelText: l10n.templateName),
              ),
              const SizedBox(height: 8),
            ],
          ),
          footer: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error case final error?)
                Text(
                  error,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              Wrap(
                spacing: 8,
                children: [
                  if (remaining.isNotEmpty)
                    PopupMenuButton<String>(
                      tooltip: l10n.addStandardField,
                      onSelected: (key) => setState(() {
                        _fields.add(_TemplateFieldDraft(key, standardKey: key));
                      }),
                      itemBuilder: (context) => [
                        for (final key in remaining)
                          PopupMenuItem(
                            value: key,
                            child: Text(entryFieldLabel(key, l10n)),
                          ),
                      ],
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 12,
                        ),
                        child: Text(l10n.addStandardField),
                      ),
                    ),
                  TextButton(
                    onPressed: () =>
                        setState(() => _fields.add(_TemplateFieldDraft(''))),
                    child: ButtonLabel(l10n.addCustomField),
                  ),
                ],
              ),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 8,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: ButtonLabel(l10n.cancel),
                  ),
                  FilledButton(
                    onPressed: () => _save(l10n),
                    child: ButtonLabel(l10n.save),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _fieldRow(
    _TemplateFieldDraft field,
    int index,
    AppLocalizations l10n,
  ) {
    final key = field.standardKey;
    return Padding(
      key: ObjectKey(field),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        children: [
          Listener(
            // Remove the text selection overlay before the row enters the drag overlay.
            onPointerDown: (_) => FocusManager.instance.primaryFocus?.unfocus(),
            child: ReorderableDragStartListener(
              index: index,
              child: const ColoredBox(
                color: Colors.transparent,
                child: Padding(
                  padding: EdgeInsets.only(right: 10, top: 10, bottom: 10),
                  child: Icon(Icons.drag_handle_rounded),
                ),
              ),
            ),
          ),
          Expanded(
            child: key == null
                ? TextFormField(
                    initialValue: field.name,
                    onChanged: (value) => field.name = value,
                    decoration: InputDecoration(
                      labelText: l10n.fieldName,
                      isDense: true,
                    ),
                  )
                : Text(entryFieldLabel(key, l10n)),
          ),
          if (key == null)
            IconButton(
              icon: Icon(
                field.protected ? Icons.shield_rounded : Icons.shield_outlined,
              ),
              tooltip: field.protected
                  ? l10n.unprotectField
                  : l10n.protectField,
              onPressed: () =>
                  setState(() => field.protected = !field.protected),
            ),
          if (key != 'Title')
            IconButton(
              icon: const Icon(Icons.delete_outline_rounded),
              tooltip: l10n.delete,
              onPressed: () => setState(() => _fields.remove(field)),
            ),
        ],
      ),
    );
  }

  void _save(AppLocalizations l10n) {
    final name = _name.trim();
    final keys = <String>{};
    final fields = <TemplateField>[];
    String? error = name.isEmpty ? l10n.templateNameRequired : null;
    for (final draft in _fields) {
      if (error != null) break;
      final key = draft.standardKey ?? draft.name.trim();
      if (key.isEmpty) {
        error = l10n.fieldNameEmpty;
      } else if (draft.standardKey == null &&
          AppConstants.isInternalField(key)) {
        error = l10n.fieldNameReserved(key);
      } else if (!keys.add(key)) {
        error = l10n.fieldNameDuplicate(key);
      } else {
        fields.add(configuredTemplateField(key, protected: draft.protected));
      }
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    Navigator.pop(
      context,
      EntryTemplate(
        id: widget.template?.id ?? 'custom:${KdbxUuid.random().string}',
        icon: KdbxIcon.key,
        fields: fields,
        customName: name,
      ),
    );
  }
}
