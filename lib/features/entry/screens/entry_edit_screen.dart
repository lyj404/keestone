import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:kpasslib/kpasslib.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/providers/auto_lock_provider.dart';
import '../../../core/providers/auto_save_provider.dart';
import '../../../core/utils/logger.dart';
import '../../../core/widgets/attachments_section.dart';
import '../../../core/widgets/password_text_field.dart';
import '../../../core/widgets/password_generator_dialog.dart';
import '../../../core/widgets/section_card.dart';
import '../../../core/widgets/reorder_dialog.dart';
import '../../../core/widgets/button_label.dart';
import '../../../core/widgets/toast.dart';
import '../../../core/widgets/keyboard_aware_scaffold.dart';
import '../../../l10n/app_localizations.dart';
import '../../database/data/database_service.dart';
import '../../database/providers/database_provider.dart';
import '../../explorer/providers/explorer_provider.dart';
import '../../totp/data/totp_service.dart';
import '../../totp/widgets/totp_edit_sheet.dart';
import '../widgets/custom_fields_editor.dart';
import '../data/entry_fields.dart';
import '../widgets/username_suggest_field.dart';

part 'entry_edit_sections.dart';

class EntryEditScreen extends ConsumerStatefulWidget {
  final String? entryUuid;
  final String groupPath;

  const EntryEditScreen({super.key, this.entryUuid, required this.groupPath});

  @override
  ConsumerState<EntryEditScreen> createState() => _EntryEditScreenState();
}

class _EntryEditScreenState extends ConsumerState<EntryEditScreen> {
  final _scrollController = ScrollController();
  // Start with a valid selection so autofocus doesn't count as an edit.
  final _titleCtrl = TextEditingController.fromValue(
    const TextEditingValue(selection: TextSelection.collapsed(offset: 0)),
  );
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();
  final _urlCtrl = TextEditingController();
  final _notesCtrl = TextEditingController();
  final List<CustomFieldDraft> _customFields = [];
  List<Object> _fieldOrder = [];
  final Set<String> _loadedCustomFieldKeys = {};
  final List<String> _tags = [];
  bool _isEdit = false;
  bool _showTitleError = false;
  KdbxEntry? _entry;
  bool _wasDirtyBeforeCreate = false;
  KdbxGroup? _targetGroup;
  bool _loaded = false;
  bool _expires = false;
  DateTime? _expiryDate;
  TotpConfig? _totpConfig;
  bool _totpChanged = false;
  final _totpService = TotpService();
  DatabaseService? _databaseService;

  @override
  void initState() {
    super.initState();
    // Defer _loadEntry() to didChangeDependencies (Bug #8 fix)
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_loaded) {
      _loaded = true;
      _loadEntry();
      // Attach activity listeners only after the initial values are loaded so
      // programmatic field population is not treated as a user edit.
      _titleCtrl.addListener(_onFormChanged);
      _usernameCtrl.addListener(_onFormChanged);
      _passwordCtrl.addListener(_onFormChanged);
      _urlCtrl.addListener(_onFormChanged);
      _notesCtrl.addListener(_onFormChanged);
    }
  }

  /// Any edit on this screen counts as user activity: reset the auto-lock and
  /// auto-save timers so typing (which produces no pointer/key events at the
  /// root listener on mobile) cannot trigger a mid-edit lock, and remember
  /// there are unsaved changes for the back-navigation guard.
  void _onFormChanged() {
    if (!_hasChanges) setState(() => _hasChanges = true);
    ref.read(autoLockProvider.notifier).resetTimer();
    ref.read(autoSaveProvider.notifier).resetTimer();
  }

  Future<void> _confirmDiscardChanges() async {
    if (!mounted) return;
    final l10n = AppLocalizations.of(context)!;
    final discard = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l10n.discardChangesTitle),
        content: Text(l10n.discardChangesBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: ButtonLabel(l10n.keepEditing),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: ButtonLabel(l10n.discardAndLeave),
          ),
        ],
      ),
    );
    if (discard == true && mounted) {
      context.pop();
    }
  }

  void _loadEntry() {
    final service = ref.read(databaseServiceProvider);
    _databaseService = service;

    // Look up by UUID if provided
    if (widget.entryUuid != null && widget.entryUuid!.isNotEmpty) {
      final uuid = KdbxUuid.fromString(widget.entryUuid!);
      final group = service.findGroupByPath(widget.groupPath);
      log.d(
        '[EntryEdit] lookup uuid=${widget.entryUuid} groupPath="${widget.groupPath}" group=${group?.name} groupEntries=${group?.entries.length}',
      );
      var entry = group?.entries.where((e) => e.uuid == uuid).firstOrNull;
      if (entry == null) {
        log.w(
          '[EntryEdit] not in group, trying findEntryByUuid cacheSize=${service.allEntries.length}',
        );
        entry = service.findEntryByUuid(uuid);
        if (entry == null) {
          log.e(
            '[EntryEdit] ENTRY NOT FOUND uuid=${widget.entryUuid} groupPath="${widget.groupPath}"',
          );
        }
      }
      if (entry != null) {
        _titleCtrl.text = entry.fields['Title']?.text ?? '';
        _usernameCtrl.text = entry.fields['UserName']?.text ?? '';
        _passwordCtrl.text = entry.fields['Password']?.text ?? '';
        _urlCtrl.text = entry.fields['URL']?.text ?? '';
        _notesCtrl.text = entry.fields['Notes']?.text ?? '';
        _isEdit = true;
        _entry = entry;
        _expires = entry.times.expires;
        _expiryDate = entry.times.expiry.time;
        _totpConfig = _totpService.loadFromEntry(entry);
        _loadCustomFields(entry);
        final customByKey = {
          for (final field in _customFields) field.originalKey: field,
        };
        _fieldOrder = [
          for (final key in entry.fields.keys.where(isVisibleEntryField))
            customByKey[key] ?? (key as Object),
        ];
        final entryTags = entry.tags;
        if (entryTags != null) _tags.addAll(entryTags);
        return;
      }
    }

    // For new entries, store the target group but defer creation to _save(). (Bug #2 fix)
    _targetGroup = service.findGroupByPath(widget.groupPath);
  }

  void _loadCustomFields(KdbxEntry entry) {
    for (final e in entry.fields.entries) {
      if (AppConstants.isInternalField(e.key)) continue;
      _loadedCustomFieldKeys.add(e.key);
      final field = CustomFieldDraft(
        originalKey: e.key,
        name: e.key,
        value: e.value.text,
        protected: e.value is ProtectedTextField,
      );
      _customFields.add(field);
    }
  }

  bool _saved = false;
  bool _hasChanges = false;

  @override
  void dispose() {
    _scrollController.dispose();
    // If creating a new entry was abandoned, permanently discard the draft
    // (do not soft-delete into recycle bin).
    if (!_saved && !_isEdit && _entry != null) {
      final service = _databaseService;
      if (service != null) {
        service.discardItem(_entry!);
        if (!_wasDirtyBeforeCreate) {
          service.markClean();
        }
        service.rebuildEntryCache();
      }
    }
    _titleCtrl.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    _urlCtrl.dispose();
    _notesCtrl.dispose();
    for (final f in _customFields) {
      f.dispose();
    }
    super.dispose();
  }

  List<Object> get _orderedFields => {
    ..._fieldOrder.where(
      (field) => field is String || _customFields.contains(field),
    ),
    ...AppConstants.standardKeys,
    ..._customFields,
  }.toList();

  Future<void> _reorderFields() async {
    final l10n = AppLocalizations.of(context)!;
    final order = await showReorderDialog(
      context,
      title: l10n.reorderFields,
      items: _orderedFields,
      label: (field) => switch (field) {
        String key => entryFieldLabel(key, l10n),
        CustomFieldDraft draft when draft.name.isNotEmpty => draft.name,
        _ => l10n.unnamedField,
      },
    );
    if (!mounted || order == null) return;
    setState(() => _fieldOrder = order);
    _onFormChanged();
  }

  Map<String, Widget> _standardFields(AppLocalizations l10n) => {
    'Title': TextFormField(
      controller: _titleCtrl,
      autofocus: !_isEdit,
      onChanged: (value) {
        if (_showTitleError && value.trim().isNotEmpty) {
          setState(() => _showTitleError = false);
        }
      },
      decoration: InputDecoration(
        labelText: l10n.title,
        errorText: _showTitleError ? l10n.entryTitleRequired : null,
        prefixIcon: const Icon(Icons.title_rounded),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        filled: false,
        contentPadding: const EdgeInsets.symmetric(vertical: 8),
      ),
    ),
    'UserName': UsernameSuggestField(
      controller: _usernameCtrl,
      labelText: l10n.username,
      excludeEntry: _entry,
      decoration: InputDecoration(
        labelText: l10n.username,
        prefixIcon: const Icon(Icons.person_outline_rounded),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        filled: false,
        contentPadding: const EdgeInsets.symmetric(vertical: 8),
      ),
    ),
    'URL': TextFormField(
      controller: _urlCtrl,
      decoration: InputDecoration(
        labelText: l10n.url,
        prefixIcon: const Icon(Icons.link_rounded),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        filled: false,
        contentPadding: const EdgeInsets.symmetric(vertical: 8),
      ),
    ),
    'Password': Column(
      children: [
        PasswordTextField(
          controller: _passwordCtrl,
          labelText: l10n.password,
          showStrengthIndicator: true,
        ),
        const SizedBox(height: 4),
        Align(
          alignment: Alignment.centerRight,
          child: TextButton.icon(
            onPressed: () async {
              final password = await showPasswordGeneratorDialog(context);
              if (password != null) {
                _passwordCtrl.text = password;
              }
            },
            icon: const Icon(Icons.casino_outlined, size: 16),
            label: ButtonLabel(l10n.generatePassword),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
          ),
        ),
      ],
    ),
    'Notes': TextFormField(
      controller: _notesCtrl,
      decoration: InputDecoration(
        labelText: l10n.notes,
        prefixIcon: const Icon(Icons.note_outlined),
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        filled: false,
        contentPadding: const EdgeInsets.symmetric(vertical: 8),
      ),
      maxLines: 4,
    ),
  };

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;

    return PopScope(
      canPop: !_hasChanges,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        unawaited(_confirmDiscardChanges());
      },
      child: KeyboardAwareScaffold(
        appBar: AppBar(
          title: Text(_isEdit ? l10n.editEntry : l10n.newEntry),
          actions: [
            TextButton(onPressed: _save, child: ButtonLabel(l10n.save)),
          ],
        ),
        body: Form(
          child: ListView(
            controller: _scrollController,
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
            children: [
              _SectionCard(
                children: [
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: _reorderFields,
                      icon: const Icon(Icons.drag_handle_rounded),
                      label: ButtonLabel(l10n.reorderFields),
                    ),
                  ),
                  CustomFieldsEditor(
                    fields: _customFields,
                    onChanged: _onFormChanged,
                    fieldOrder: _orderedFields,
                    standardFields: _standardFields(l10n),
                  ),
                ],
              ),
              // Expiration
              const SizedBox(height: 12),
              _SectionCard(
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.schedule_rounded,
                        size: 20,
                        color: colorScheme.onSurfaceVariant,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          l10n.expiration,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            color: colorScheme.onSurface,
                          ),
                        ),
                      ),
                      Switch(
                        value: _expires,
                        onChanged: (v) {
                          setState(() {
                            _expires = v;
                            if (v && _expiryDate == null) {
                              _expiryDate = DateTime.now().add(
                                const Duration(days: 30),
                              );
                            }
                          });
                          _onFormChanged();
                        },
                      ),
                    ],
                  ),
                  if (_expires) ...[
                    Divider(
                      height: 1,
                      color: colorScheme.outlineVariant.withValues(alpha: 0.15),
                    ),
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: () async {
                        final picked = await showDatePicker(
                          context: context,
                          initialDate:
                              _expiryDate ??
                              DateTime.now().add(const Duration(days: 30)),
                          firstDate: DateTime(2000),
                          lastDate: DateTime(2100),
                        );
                        if (picked != null) {
                          setState(() => _expiryDate = picked);
                          _onFormChanged();
                        }
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 10),
                        child: Row(
                          children: [
                            Icon(
                              Icons.calendar_today_rounded,
                              size: 18,
                              color: colorScheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                _expiryDate != null
                                    ? '${_expiryDate!.year}-${_expiryDate!.month.toString().padLeft(2, '0')}-${_expiryDate!.day.toString().padLeft(2, '0')}'
                                    : l10n.noExpiration,
                                style: TextStyle(
                                  fontSize: 14,
                                  color: colorScheme.onSurface,
                                ),
                              ),
                            ),
                            if (_expiryDate != null)
                              IconButton(
                                icon: Icon(
                                  Icons.clear_rounded,
                                  size: 18,
                                  color: colorScheme.onSurfaceVariant,
                                ),
                                onPressed: () {
                                  setState(() => _expiryDate = null);
                                  _onFormChanged();
                                },
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              // Tags
              if (_entry != null) ...[
                const SizedBox(height: 12),
                _buildTagsSection(colorScheme, l10n),
              ],
              // TOTP
              if (_entry != null) ...[
                const SizedBox(height: 12),
                _buildTotpSection(colorScheme, l10n),
              ],
              // Attachments
              if (_entry != null) ...[
                const SizedBox(height: 4),
                _AttachmentsSectionWrapper(
                  entry: _entry!,
                  onFormActivity: _onFormChanged,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _save() {
    if (!_isEdit && _titleCtrl.text.trim().isEmpty) {
      setState(() => _showTitleError = true);
      if (_scrollController.hasClients) _scrollController.jumpTo(0);
      return;
    }
    final service = ref.read(databaseServiceProvider);
    final l10n = AppLocalizations.of(context)!;

    // Validate custom field names BEFORE creating a new entry so a failed
    // save never leaves a blank draft entry behind for auto-save to persist.
    final fieldError = validateCustomFieldNames(_customFields, l10n);
    if (fieldError != null) {
      showToast(context, fieldError, isError: true);
      return;
    }

    // Create entry on demand for new entries (deferred from _loadEntry, Bug #2 fix).
    if (!_isEdit && _entry == null) {
      final target = service.db?.getGroup(uuid: _targetGroup?.uuid);
      if (target == null) {
        showToast(context, l10n.entryGroupUnavailable, isError: true);
        return;
      }
      _wasDirtyBeforeCreate = service.isDirty;
      _entry = service.createEntry(target);
    }
    var entry = _entry;
    if (entry == null) return;

    if (_isEdit) {
      // The database instance can be replaced underneath this screen (e.g.
      // reloadFromCloud after a remote change). Resolve the live entry by
      // UUID so edits land in the database that is actually open instead of
      // an orphaned object from a replaced instance.
      final live = service.findEntryByUuid(entry.uuid);
      if (live == null) {
        if (!mounted) return;
        showToast(context, l10n.entryNoLongerExists, isError: true);
        return;
      }
      entry = live;
      _entry = live;
    }

    if (_isEdit) {
      entry.times.touch();
      entry.pushHistory();
    }
    // Avoid the inconsistent "expires=true but expiry=null" state: only honour
    // the expiry date when one is actually set.
    final effectiveExpires = _expires && _expiryDate != null;
    entry.times.expires = effectiveExpires;
    entry.times.expiry = KdbxTime(effectiveExpires ? _expiryDate : null);
    final standardValues = {
      'Title': _titleCtrl.text,
      'UserName': _usernameCtrl.text,
      'Password': _passwordCtrl.text,
      'URL': _urlCtrl.text,
      'Notes': _notesCtrl.text,
    };
    for (final MapEntry(key: key, value: text) in standardValues.entries) {
      final previous = entry.fields[key];
      // Explicitly ordered fields need a stored value to retain their position.
      if (previous == null && text.isEmpty && !_fieldOrder.contains(key)) {
        continue;
      }
      entry.fields[key] = KdbxTextField.fromText(
        text: text,
        protected: isProtectedEntryField(key, previous),
      );
    }

    // Only remove fields this form loaded. Autofill can remember an app while
    // the editor stays open, so newly added fields must survive this save.
    final currentKeys = _customFields.map((field) => field.name).toSet();
    for (final key in _loadedCustomFieldKeys.difference(currentKeys)) {
      entry.fields.remove(key);
    }

    // Remove old keys first (separate pass to avoid data loss on field rename swaps)
    for (final f in _customFields) {
      if (f.originalKey.isNotEmpty && f.originalKey != f.name) {
        entry.fields.remove(f.originalKey);
      }
    }
    for (final f in _customFields) {
      entry.fields[f.name] = f.toKdbxField();
    }

    setEntryFieldOrder(
      entry,
      _orderedFields.map(
        (field) => field is CustomFieldDraft ? field.name : field as String,
      ),
    );

    // Save tags
    entry.tags = _tags.isEmpty ? null : List.from(_tags);

    // Save TOTP
    if (_totpChanged) {
      final config = _totpConfig;
      if (config == null) {
        _totpService.removeFromEntry(entry);
      } else {
        _totpService.replaceInEntry(entry, config);
      }
    }

    _saved = true;
    _hasChanges = false;
    service.markDirty();
    refreshExplorerLists(ref);
    if (mounted) context.pop();
  }
}

class _SectionCard extends StatelessWidget {
  final List<Widget> children;
  const _SectionCard({required this.children});

  @override
  Widget build(BuildContext context) {
    return SectionCard(children: children);
  }
}

class _AttachmentsSectionWrapper extends ConsumerStatefulWidget {
  final KdbxEntry entry;
  final VoidCallback onFormActivity;

  const _AttachmentsSectionWrapper({
    required this.entry,
    required this.onFormActivity,
  });

  @override
  ConsumerState<_AttachmentsSectionWrapper> createState() =>
      _AttachmentsSectionWrapperState();
}

class _AttachmentsSectionWrapperState
    extends ConsumerState<_AttachmentsSectionWrapper> {
  @override
  Widget build(BuildContext context) {
    final service = ref.read(databaseServiceProvider);
    return AttachmentsSection(
      entry: widget.entry,
      service: service,
      onChanged: () {
        setState(() {});
        widget.onFormActivity();
      },
    );
  }
}
