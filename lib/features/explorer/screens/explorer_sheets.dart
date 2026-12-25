part of 'explorer_screen.dart';

class _AddEntrySheet extends ConsumerStatefulWidget {
  final KdbxUuid groupUuid;
  const _AddEntrySheet({required this.groupUuid});

  @override
  ConsumerState<_AddEntrySheet> createState() => _AddEntrySheetState();
}

class _AddEntrySheetState extends ConsumerState<_AddEntrySheet> {
  final _titleCtrl = TextEditingController();
  final _titleFocusNode = FocusNode();
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final List<CustomFieldDraft> _customFields = [];
  final List<String> _tags = [];
  final Map<String, Uint8List> _attachments = {};
  bool _obscure = true;
  bool _showTitleError = false;
  bool _addingAttachment = false;
  KdbxDatabase? _openedDatabase;

  /// Chosen template (null = plain login form). Standard fields still map to
  /// Title/UserName/…; template-only fields go to the custom-field controllers.
  EntryTemplate? _template;
  final Map<String, TextEditingController> _templateFieldCtrls = {};

  @override
  void initState() {
    super.initState();
    _openedDatabase = ref.read(databaseServiceProvider).db;
  }

  @override
  void dispose() {
    // A platform text-input connection can outlive the sheet during dismissal.
    _attachments.clear();
    _openedDatabase = null;
    _titleCtrl.dispose();
    _titleFocusNode.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _urlCtrl.dispose();
    _notesCtrl.dispose();
    for (final ctrl in _templateFieldCtrls.values) {
      ctrl.dispose();
    }
    for (final field in _customFields) {
      field.dispose();
    }
    super.dispose();
  }

  Future<void> _chooseTemplate() async {
    final template = await pickTemplate(context);
    if (!mounted || template == null) return;
    final next = template.id == 'login' ? null : template;
    if (next?.id != _template?.id || next?.customName != null) {
      setState(() {
        if (next?.id != _template?.id) {
          final oldControllers = _templateFieldCtrls.values.toList();
          _templateFieldCtrls.clear();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            for (final ctrl in oldControllers) {
              ctrl.dispose();
            }
          });
        }
        _template = next;
      });
    }

    await WidgetsBinding.instance.endOfFrame;
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    _titleFocusNode.requestFocus();
    final titleContext = _titleFocusNode.context;
    if (titleContext != null && titleContext.mounted) {
      await Scrollable.ensureVisible(
        titleContext,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      );
    }
  }

  TextEditingController _templateCtrl(String key) {
    return _templateFieldCtrls.putIfAbsent(key, () => TextEditingController());
  }

  Widget _templateFieldInput(TemplateField field, AppLocalizations l10n) {
    final obscure = field.protected;
    return TextField(
      controller: _templateCtrl(field.key),
      obscureText: obscure,
      maxLines: field.multiline ? 3 : 1,
      decoration: InputDecoration(
        labelText: field.label(l10n),
        prefixIcon: Icon(
          obscure ? Icons.lock_outline_rounded : Icons.text_fields_rounded,
          size: 20,
        ),
      ),
    );
  }

  Map<String, Widget> _standardInputs(AppLocalizations l10n) => {
    'Title': TextField(
      key: const ValueKey('entry-title'),
      controller: _titleCtrl,
      focusNode: _titleFocusNode,
      autofocus: true,
      onChanged: (value) {
        if (_showTitleError && value.trim().isNotEmpty) {
          setState(() => _showTitleError = false);
        }
      },
      decoration: InputDecoration(
        labelText: l10n.title,
        errorText: _showTitleError ? l10n.entryTitleRequired : null,
        prefixIcon: const Icon(Icons.title_rounded),
      ),
    ),
    'UserName': UsernameSuggestField(
      controller: _usernameCtrl,
      labelText: l10n.username,
      decoration: InputDecoration(
        labelText: l10n.username,
        prefixIcon: const Icon(Icons.person_outline_rounded),
      ),
    ),
    'URL': TextField(
      controller: _urlCtrl,
      decoration: InputDecoration(
        labelText: l10n.url,
        prefixIcon: const Icon(Icons.link_rounded),
      ),
    ),
    'Password': TextField(
      controller: _passwordCtrl,
      obscureText: _obscure,
      decoration: InputDecoration(
        labelText: l10n.password,
        prefixIcon: const Icon(Icons.lock_outline_rounded),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              icon: Icon(
                _obscure
                    ? Icons.visibility_off_rounded
                    : Icons.visibility_rounded,
                size: 18,
              ),
              onPressed: () => setState(() => _obscure = !_obscure),
            ),
            IconButton(
              icon: const Icon(Icons.casino_outlined, size: 18),
              tooltip: l10n.generatePassword,
              onPressed: () async {
                final password = await showPasswordGeneratorDialog(context);
                if (password != null) {
                  _passwordCtrl.text = password;
                }
              },
            ),
          ],
        ),
      ),
    ),
    'Notes': TextField(
      controller: _notesCtrl,
      maxLines: 3,
      decoration: InputDecoration(
        labelText: l10n.notes,
        prefixIcon: const Icon(Icons.note_outlined),
      ),
    ),
  };

  @override
  Widget build(BuildContext context) {
    // A template picker or editor above this sheet owns its own keyboard inset.
    final bottom = (ModalRoute.isCurrentOf(context) ?? true)
        ? MediaQuery.viewInsetsOf(context).bottom
        : 0.0;
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final standardInputs = _standardInputs(l10n);
    final template = _template;
    final isCustomTemplate = template?.customName != null;
    final inputs = isCustomTemplate
        ? [
            for (final field in template!.fields)
              standardInputs[field.key] ?? _templateFieldInput(field, l10n),
          ]
        : [
            standardInputs['UserName']!,
            standardInputs['URL']!,
            for (final field in template?.fields ?? const <TemplateField>[])
              if (!AppConstants.standardKeys.contains(field.key))
                _templateFieldInput(field, l10n),
            standardInputs['Password']!,
            standardInputs['Notes']!,
          ];

    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: DraggableScrollableSheet(
        initialChildSize: 0.7,
        minChildSize: 0.4,
        maxChildSize: 0.9,
        expand: false,
        builder: (ctx, scrollCtrl) => Column(
          children: [
            // Handle + header
            Container(
              padding: const EdgeInsets.fromLTRB(20, 10, 8, 0),
              child: Column(
                children: [
                  // Drag handle
                  Container(
                    width: 40,
                    height: 5,
                    margin: const EdgeInsets.only(bottom: 14),
                    decoration: BoxDecoration(
                      color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                  Row(
                    children: [
                      Container(
                        width: 28,
                        height: 28,
                        decoration: BoxDecoration(
                          color: colorScheme.primaryContainer,
                          borderRadius: BorderRadius.circular(9),
                        ),
                        child: Icon(
                          Icons.add_rounded,
                          size: 16,
                          color: colorScheme.primary,
                        ),
                      ),
                      const SizedBox(width: 10),
                      Text(
                        l10n.newEntry,
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w700,
                          color: colorScheme.onSurface,
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: _addingAttachment
                            ? null
                            : () => _save(scrollCtrl),
                        child: ButtonLabel(l10n.save),
                      ),
                      IconButton(
                        onPressed: () => Navigator.pop(context),
                        icon: const Icon(Icons.close_rounded, size: 20),
                        style: IconButton.styleFrom(
                          minimumSize: const Size(32, 32),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Divider(
              height: 1,
              color: colorScheme.outlineVariant.withValues(alpha: 0.15),
            ),
            // Form
            Expanded(
              child: ListView(
                controller: scrollCtrl,
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
                children: [
                  Column(
                    children: [
                      // Template picker
                      InkWell(
                        borderRadius: BorderRadius.circular(10),
                        onTap: _chooseTemplate,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 6),
                          child: Row(
                            children: [
                              Icon(
                                _template == null
                                    ? Icons.key_rounded
                                    : templateIcon(_template!.icon),
                                size: 18,
                                color: colorScheme.primary,
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  _template == null
                                      ? l10n.tplLogin
                                      : templateDisplayName(_template!, l10n),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: colorScheme.onSurface,
                                  ),
                                ),
                              ),
                              Text(
                                l10n.chooseTemplate,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: colorScheme.primary,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                Icons.expand_more_rounded,
                                size: 18,
                                color: colorScheme.primary,
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      if (!isCustomTemplate) standardInputs['Title']!,
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (isCustomTemplate)
                    Column(
                      children: [
                        for (final input in inputs) ...[
                          input,
                          const SizedBox(height: 12),
                        ],
                      ],
                    )
                  else
                    for (final input in inputs) ...[
                      input,
                      const SizedBox(height: 12),
                    ],
                  const SizedBox(height: 8),
                  CustomFieldsEditor(fields: _customFields),
                  // Tags
                  if (_tags.isNotEmpty) ...[
                    const SizedBox(height: 12),
                    Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      children: [
                        for (int i = 0; i < _tags.length; i++)
                          Chip(
                            label: Text(
                              _tags[i],
                              style: TextStyle(fontSize: 13),
                            ),
                            visualDensity: VisualDensity.compact,
                            onDeleted: () => setState(() => _tags.removeAt(i)),
                            materialTapTargetSize:
                                MaterialTapTargetSize.shrinkWrap,
                          ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => _showAddTagDialog(l10n),
                      icon: const Icon(Icons.add_rounded, size: 16),
                      label: ButtonLabel(l10n.addTag),
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  AttachmentsSection.draft(
                    files: _attachments,
                    isAdding: _addingAttachment,
                    onAddStarted: () {
                      if (_addingAttachment) return false;
                      setState(() => _addingAttachment = true);
                      return true;
                    },
                    onAddFinished: () {
                      setState(() => _addingAttachment = false);
                    },
                    onChanged: () => setState(() {}),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _showAddTagDialog(AppLocalizations l10n) {
    final ctrl = TextEditingController();
    final db = ref.read(databaseServiceProvider).db;
    final existingTags = <String>{};
    if (db != null) {
      for (final entry in db.root.allEntries) {
        final entryTags = entry.tags;
        if (entryTags != null) existingTags.addAll(entryTags);
      }
    }

    showDialog(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Text(l10n.addTag),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: ctrl,
                autofocus: true,
                decoration: InputDecoration(labelText: l10n.tags),
                onSubmitted: (_) {
                  final tag = ctrl.text.trim();
                  if (tag.isNotEmpty && !_tags.contains(tag)) {
                    setState(() => _tags.add(tag));
                  }
                  Navigator.pop(ctx);
                },
              ),
              if (existingTags.where((t) => !_tags.contains(t)).isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: [
                    for (final tag in existingTags.where(
                      (t) => !_tags.contains(t),
                    ))
                      ActionChip(
                        label: Text(tag, style: TextStyle(fontSize: 12)),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        onPressed: () {
                          setState(() => _tags.add(tag));
                          Navigator.pop(ctx);
                        },
                      ),
                  ],
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: ButtonLabel(l10n.cancel),
            ),
            FilledButton(
              onPressed: () {
                final tag = ctrl.text.trim();
                if (tag.isNotEmpty && !_tags.contains(tag)) {
                  setState(() => _tags.add(tag));
                }
                Navigator.pop(ctx);
              },
              child: ButtonLabel(l10n.confirm),
            ),
          ],
        );
      },
    );
  }

  void _save(ScrollController scrollController) {
    if (_addingAttachment) return;
    final l10n = AppLocalizations.of(context)!;
    if (_titleCtrl.text.trim().isEmpty) {
      setState(() => _showTitleError = true);
      _titleFocusNode.requestFocus();
      final titleContext = _titleFocusNode.context;
      if (titleContext != null) {
        unawaited(Scrollable.ensureVisible(titleContext));
      } else if (scrollController.hasClients) {
        scrollController.jumpTo(0);
      }
      return;
    }
    final templateFields = _template?.fields ?? const <TemplateField>[];
    final fieldError = validateCustomFieldNames(
      _customFields,
      l10n,
      templateKeys: templateFields.map((field) => field.key),
    );
    if (fieldError != null) {
      showToast(context, fieldError, isError: true);
      return;
    }

    final service = ref.read(databaseServiceProvider);
    final db = service.db;
    final group = db?.getGroup(uuid: widget.groupUuid);
    if (db == null || !identical(db, _openedDatabase) || group == null) {
      showToast(context, l10n.entryGroupUnavailable, isError: true);
      return;
    }
    final entry = service.createEntry(group);
    entry.fields['Title'] = KdbxTextField.fromText(text: _titleCtrl.text);
    entry.fields['UserName'] = KdbxTextField.fromText(text: _usernameCtrl.text);
    entry.fields['Password'] = KdbxTextField.fromText(
      text: _passwordCtrl.text,
      protected: true,
    );
    entry.fields['URL'] = KdbxTextField.fromText(text: _urlCtrl.text);
    entry.fields['Notes'] = KdbxTextField.fromText(text: _notesCtrl.text);
    final isCustomTemplate = _template?.customName != null;
    if (isCustomTemplate) {
      final templateKeys = templateFields.map((field) => field.key).toSet();
      entry.fields.removeWhere((key, _) => !templateKeys.contains(key));
    }
    // Template-only fields become custom fields on the entry.
    for (final field in templateFields) {
      if (AppConstants.standardKeys.contains(field.key)) continue;
      final value = _templateFieldCtrls[field.key]?.text ?? '';
      if (value.isEmpty && !isCustomTemplate) continue;
      entry.fields[field.key] = KdbxTextField.fromText(
        text: value,
        protected: field.protected,
      );
    }
    for (final field in _customFields) {
      entry.fields[field.name] = field.toKdbxField();
    }
    if (isCustomTemplate) {
      setEntryFieldOrder(entry, templateFields.map((field) => field.key));
    }
    for (final attachment in _attachments.entries) {
      entry.binaries[attachment.key] = db.binaries.add(
        PlainBinary(data: attachment.value, compressed: true),
      );
    }
    entry.tags = _tags.isEmpty ? null : List.from(_tags);
    service.markDirty();
    refreshExplorerLists(ref);
    Navigator.pop(context);
  }
}

// ─── Add group bottom sheet ──────────────────────────────────────────────

class _AddGroupSheet extends ConsumerStatefulWidget {
  final KdbxGroup group;
  const _AddGroupSheet({required this.group});

  @override
  ConsumerState<_AddGroupSheet> createState() => _AddGroupSheetState();
}

class _AddGroupSheetState extends ConsumerState<_AddGroupSheet> {
  final _nameCtrl = TextEditingController();

  @override
  void dispose() {
    _nameCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bottom = MediaQuery.of(context).viewInsets.bottom;
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;

    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 10, 8, 0),
            child: Column(
              children: [
                // Drag handle
                Container(
                  width: 40,
                  height: 5,
                  margin: const EdgeInsets.only(bottom: 14),
                  decoration: BoxDecoration(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(3),
                  ),
                ),
                Row(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: colorScheme.primaryContainer,
                        borderRadius: BorderRadius.circular(9),
                      ),
                      child: Icon(
                        Icons.create_new_folder_rounded,
                        size: 16,
                        color: colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      l10n.newGroup,
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                        color: colorScheme.onSurface,
                      ),
                    ),
                    const Spacer(),
                    TextButton(onPressed: _save, child: ButtonLabel(l10n.save)),
                    IconButton(
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close_rounded, size: 20),
                      style: IconButton.styleFrom(
                        minimumSize: const Size(32, 32),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 24),
            child: TextField(
              controller: _nameCtrl,
              autofocus: true,
              decoration: InputDecoration(
                labelText: l10n.groupName,
                prefixIcon: const Icon(Icons.folder_outlined),
              ),
              onSubmitted: (_) => _save(),
            ),
          ),
        ],
      ),
    );
  }

  void _save() {
    if (_nameCtrl.text.isEmpty) return;
    final service = ref.read(databaseServiceProvider);
    service.createGroup(widget.group, _nameCtrl.text);
    refreshExplorerLists(ref);
    if (mounted) Navigator.pop(context);
  }
}

// ─── Tag filter bar ────────────────────────────────────────────────────
