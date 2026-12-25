part of 'explorer_screen.dart';

class _BreadcrumbBar extends ConsumerWidget {
  final List<String> breadcrumbs;
  const _BreadcrumbBar({required this.breadcrumbs});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final service = ref.read(databaseServiceProvider);
    final recycleBinName = service.recycleBinName;
    final displayNames = [
      l10n.rootDirectory,
      for (final name in breadcrumbs.skip(1))
        if (name == recycleBinName) l10n.recycleBin else name,
    ];
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (int i = 0; i < displayNames.length; i++) ...[
            if (i > 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Icon(
                  Icons.chevron_right,
                  size: 16,
                  color: colorScheme.outline,
                ),
              ),
            Text(
              displayNames[i],
              style: TextStyle(
                fontSize: 14,
                fontWeight: i == displayNames.length - 1
                    ? FontWeight.w700
                    : FontWeight.w500,
                color: i == displayNames.length - 1
                    ? null
                    : colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ─── Entry list ──────────────────────────────────────────────────────────

class _EntryListBody extends StatelessWidget {
  final List<KdbxEntry> entries;
  final KdbxEntry? selectedEntry;
  final ValueChanged<KdbxEntry> onEntrySelect;
  final ValueChanged<KdbxEntry> onEntryOpen;
  final ValueChanged<KdbxEntry> onDeleteEntry;
  final ValueChanged<KdbxEntry>? onRestoreEntry;
  final ValueChanged<KdbxEntry>? onMoveEntry;
  final ValueChanged<KdbxEntry>? onToggleFavoriteEntry;
  final ValueChanged<KdbxEntry>? onTogglePinEntry;
  final bool isMultiSelect;
  final Set<KdbxEntry> selectedEntries;
  final ValueChanged<KdbxEntry> onToggleEntrySelection;
  final bool isDraggable;

  const _EntryListBody({
    required this.entries,
    this.selectedEntry,
    required this.onEntrySelect,
    required this.onEntryOpen,
    required this.onDeleteEntry,
    this.onRestoreEntry,
    this.onMoveEntry,
    this.onToggleFavoriteEntry,
    this.onTogglePinEntry,
    this.isMultiSelect = false,
    this.selectedEntries = const {},
    required this.onToggleEntrySelection,
    this.isDraggable = false,
  });

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      return EmptyState(
        icon: Icons.folder_open_rounded,
        message: AppLocalizations.of(context)!.thisGroupIsEmpty,
      );
    }

    return ListView.builder(
      addAutomaticKeepAlives: false,
      scrollCacheExtent: const ScrollCacheExtent.pixels(200),
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount: entries.length + 1,
      itemBuilder: (context, index) {
        if (index == entries.length) return const SizedBox(height: 80);
        final e = entries[index];
        return RepaintBoundary(
          child: EntryListTile(
            key: ValueKey(e.uuid),
            entry: e,
            isSelected: e == selectedEntry,
            onTap: isMultiSelect
                ? () => onToggleEntrySelection(e)
                : () => onEntrySelect(e),
            onOpen: () => onEntryOpen(e),
            onDelete: () => onDeleteEntry(e),
            onRestore: onRestoreEntry != null ? () => onRestoreEntry!(e) : null,
            onMove: onMoveEntry != null ? () => onMoveEntry!(e) : null,
            onToggleFavorite: onToggleFavoriteEntry != null
                ? () => onToggleFavoriteEntry!(e)
                : null,
            onTogglePin: onTogglePinEntry != null
                ? () => onTogglePinEntry!(e)
                : null,
            showCheckbox: isMultiSelect,
            isChecked: selectedEntries.contains(e),
            draggable: isDraggable,
          ),
        );
      },
    );
  }
}

// ─── Mobile entry list with group navigation ──────────────────────────────

class _MobileEntryListBody extends ConsumerWidget {
  final KdbxGroup? currentGroup;
  final List<KdbxEntry> entries;
  final KdbxEntry? selectedEntry;
  final ValueChanged<KdbxGroup> onGroupTap;
  final ValueChanged<KdbxEntry> onEntrySelect;
  final ValueChanged<KdbxEntry> onEntryOpen;
  final ValueChanged<KdbxEntry> onDeleteEntry;
  final ValueChanged<KdbxEntry>? onRestoreEntry;
  final ValueChanged<KdbxEntry>? onMoveEntry;
  final ValueChanged<KdbxEntry>? onToggleFavoriteEntry;
  final ValueChanged<KdbxEntry>? onTogglePinEntry;
  final ValueChanged<KdbxGroup>? onDeleteGroup;
  final ValueChanged<KdbxGroup>? onRenameGroup;
  final ValueChanged<KdbxGroup>? onRestoreGroup;
  final ValueChanged<KdbxGroup>? onPermanentDeleteGroup;
  final bool isMultiSelect;
  final Set<KdbxEntry> selectedEntries;
  final ValueChanged<KdbxEntry> onToggleEntrySelection;

  const _MobileEntryListBody({
    required this.currentGroup,
    required this.entries,
    this.selectedEntry,
    required this.onGroupTap,
    required this.onEntrySelect,
    required this.onEntryOpen,
    required this.onDeleteEntry,
    this.onRestoreEntry,
    this.onMoveEntry,
    this.onToggleFavoriteEntry,
    this.onTogglePinEntry,
    this.onDeleteGroup,
    this.onRenameGroup,
    this.onRestoreGroup,
    this.onPermanentDeleteGroup,
    this.isMultiSelect = false,
    this.selectedEntries = const {},
    required this.onToggleEntrySelection,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final subGroups = currentGroup?.groups ?? [];
    final l10n = AppLocalizations.of(context)!;

    if (subGroups.isEmpty && entries.isEmpty) {
      return EmptyState(
        icon: Icons.folder_open_rounded,
        message: l10n.thisGroupIsEmpty,
      );
    }

    return ListView.builder(
      addAutomaticKeepAlives: false,
      scrollCacheExtent: const ScrollCacheExtent.pixels(200),
      padding: const EdgeInsets.symmetric(vertical: 6),
      itemCount:
          (subGroups.isNotEmpty ? 1 : 0) +
          (entries.isNotEmpty ? 1 : 0) +
          entries.length +
          1,
      itemBuilder: (context, index) {
        if (subGroups.isNotEmpty && index == 0) {
          final service = ref.read(databaseServiceProvider);
          // The recycle bin always sorts first among sibling groups.
          final sortedGroups = [
            ...subGroups.where(service.isRecycleBinGroup),
            ...subGroups.where((group) => !service.isRecycleBinGroup(group)),
          ];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  ClayLayout.space16,
                  12,
                  ClayLayout.space16,
                  8,
                ),
                child: Text(
                  l10n.groups,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              for (final group in sortedGroups)
                _MobileGroupTile(
                  group: group,
                  isRecycleBin: service.isRecycleBinGroup(group),
                  onTap: () => onGroupTap(group),
                  onDeleteGroup: onDeleteGroup,
                  onRenameGroup: onRenameGroup,
                  onReorder:
                      currentGroup != null &&
                          onRenameGroup != null &&
                          !service.isRecycleBinGroup(group) &&
                          subGroups
                                  .where(
                                    (sibling) =>
                                        !service.isRecycleBinGroup(sibling),
                                  )
                                  .length >
                              1
                      ? () => _reorderSiblingGroups(context, ref, currentGroup!)
                      : null,
                  onRestoreGroup: onRestoreGroup,
                  onPermanentDeleteGroup: onPermanentDeleteGroup,
                ),
            ],
          );
        }
        final offset = subGroups.isNotEmpty ? 1 : 0;
        if (entries.isNotEmpty && index == offset) {
          return Padding(
            padding: const EdgeInsets.fromLTRB(
              ClayLayout.space16,
              24,
              ClayLayout.space16,
              8,
            ),
            child: Text(
              l10n.entries,
              style: Theme.of(context).textTheme.titleSmall,
            ),
          );
        }
        final entryIndex = index - offset - (entries.isNotEmpty ? 1 : 0);
        if (entryIndex == entries.length) return const SizedBox(height: 80);
        final e = entries[entryIndex];
        return RepaintBoundary(
          child: EntryListTile(
            key: ValueKey(e.uuid),
            entry: e,
            mobileStyle: true,
            isSelected: e == selectedEntry,
            onTap: isMultiSelect
                ? () => onToggleEntrySelection(e)
                : () => onEntrySelect(e),
            onOpen: () => onEntryOpen(e),
            onDelete: () => onDeleteEntry(e),
            onRestore: onRestoreEntry != null ? () => onRestoreEntry!(e) : null,
            onMove: onMoveEntry != null ? () => onMoveEntry!(e) : null,
            onToggleFavorite: onToggleFavoriteEntry != null
                ? () => onToggleFavoriteEntry!(e)
                : null,
            onTogglePin: onTogglePinEntry != null
                ? () => onTogglePinEntry!(e)
                : null,
            showCheckbox: isMultiSelect,
            isChecked: selectedEntries.contains(e),
          ),
        );
      },
    );
  }
}

class _MobileGroupTile extends StatelessWidget {
  final KdbxGroup group;
  final bool isRecycleBin;
  final VoidCallback onTap;
  final VoidCallback? onReorder;
  final ValueChanged<KdbxGroup>? onDeleteGroup;
  final ValueChanged<KdbxGroup>? onRenameGroup;
  final ValueChanged<KdbxGroup>? onRestoreGroup;
  final ValueChanged<KdbxGroup>? onPermanentDeleteGroup;

  const _MobileGroupTile({
    required this.group,
    required this.onTap,
    this.onReorder,
    this.isRecycleBin = false,
    this.onDeleteGroup,
    this.onRenameGroup,
    this.onRestoreGroup,
    this.onPermanentDeleteGroup,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;
    final displayName = isRecycleBin ? l10n.recycleBin : group.name;
    final hasMenu =
        onDeleteGroup != null ||
        onRenameGroup != null ||
        onReorder != null ||
        onRestoreGroup != null ||
        onPermanentDeleteGroup != null;

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: ClayLayout.space16,
        vertical: 4,
      ),
      child: Material(
        color: Theme.of(context).brightness == Brightness.dark
            ? ClayColors.surfaceCardDark
            : ClayColors.surfaceCardLight,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ClayLayout.radiusLg),
          side: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
        child: InkWell(
          onTap: onTap,
          onLongPress: hasMenu
              ? () {
                  final box = context.findRenderObject() as RenderBox?;
                  final pos = box?.localToGlobal(Offset.zero) ?? Offset.zero;
                  final size = box?.size ?? Size.zero;
                  _showContextMenu(
                    context,
                    Offset(pos.dx + size.width / 2, pos.dy + size.height / 2),
                  );
                }
              : null,
          borderRadius: BorderRadius.circular(ClayLayout.radiusLg),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Container(
                  width: ClayLayout.listIconSize,
                  height: ClayLayout.listIconSize,
                  decoration: BoxDecoration(
                    color: isRecycleBin
                        ? colorScheme.errorContainer
                        : colorScheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(ClayLayout.radiusMd),
                  ),
                  child: Icon(
                    isRecycleBin
                        ? Icons.delete_outline_rounded
                        : Icons.folder_outlined,
                    size: 18,
                    color: isRecycleBin
                        ? colorScheme.error
                        : colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    displayName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: isRecycleBin
                          ? colorScheme.error
                          : colorScheme.onSurface,
                    ),
                  ),
                ),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: colorScheme.onSurfaceVariant,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _showContextMenu(BuildContext context, Offset globalPos) {
    final l10n = AppLocalizations.of(context)!;
    final overlay =
        Overlay.of(context).context.findRenderObject() as RenderBox?;
    if (overlay == null) return;
    final screenSize = overlay.size;
    final position = RelativeRect.fromLTRB(
      globalPos.dx,
      globalPos.dy,
      screenSize.width - globalPos.dx,
      screenSize.height - globalPos.dy,
    );
    showMenu<String>(
      context: context,
      position: position,
      items: [
        if (onReorder != null)
          PopupMenuItem(
            value: 'reorder',
            child: ListTile(
              leading: const Icon(Icons.drag_handle_rounded),
              title: Text(l10n.reorderGroups),
              dense: true,
              contentPadding: EdgeInsets.zero,
            ),
          ),
        if (onRenameGroup != null)
          PopupMenuItem(
            value: 'rename',
            child: ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(l10n.rename),
              dense: true,
              contentPadding: EdgeInsets.zero,
            ),
          ),
        if (onDeleteGroup != null)
          PopupMenuItem(
            value: 'delete',
            child: ListTile(
              leading: const Icon(Icons.delete_outline_rounded),
              title: Text(l10n.deleteGroup),
              dense: true,
              contentPadding: EdgeInsets.zero,
            ),
          ),
        if (onRestoreGroup != null)
          PopupMenuItem(
            value: 'restore',
            child: ListTile(
              leading: const Icon(Icons.restore_rounded),
              title: Text(l10n.restore),
              dense: true,
              contentPadding: EdgeInsets.zero,
            ),
          ),
        if (onPermanentDeleteGroup != null)
          PopupMenuItem(
            value: 'permanent_delete',
            child: ListTile(
              leading: const Icon(Icons.delete_forever_rounded),
              title: Text(l10n.permanentDelete),
              dense: true,
              contentPadding: EdgeInsets.zero,
            ),
          ),
      ],
    ).then((value) {
      if (!context.mounted) return;
      if (value == 'reorder') onReorder?.call();
      if (value == 'rename') onRenameGroup?.call(group);
      if (value == 'delete') onDeleteGroup?.call(group);
      if (value == 'restore') onRestoreGroup?.call(group);
      if (value == 'permanent_delete') onPermanentDeleteGroup?.call(group);
    });
  }
}

class _MobileSearchResults extends ConsumerWidget {
  final String query;
  final ValueChanged<KdbxEntry> onEntryOpen;

  const _MobileSearchResults({required this.query, required this.onEntryOpen});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final results = ref.watch(searchResultsForQueryProvider(query));
    final l10n = AppLocalizations.of(context)!;

    if (results.isEmpty) {
      return EmptyState(
        icon: Icons.search_off_rounded,
        message: l10n.noResults,
      );
    }

    return ListView.builder(
      addAutomaticKeepAlives: false,
      scrollCacheExtent: const ScrollCacheExtent.pixels(200),
      padding: const EdgeInsets.symmetric(vertical: 4),
      itemCount: results.length,
      itemBuilder: (ctx, i) {
        final result = results[i];
        final entry = result.entry;
        return RepaintBoundary(
          child: EntryListTile(
            key: ValueKey(entry.uuid),
            entry: entry,
            mobileStyle: true,
            query: query,
            onTap: () => onEntryOpen(entry),
            onOpen: () => onEntryOpen(entry),
          ),
        );
      },
    );
  }
}

// ─── Mobile tools tab ───────────────────────────────────────────────────

class _MobileToolsPanel extends StatelessWidget {
  final bool isOpenedFromCloud;
  final bool canSyncToCloud;
  final bool isCloudOfflineMode;
  final String? cloudOfflineReason;
  final VoidCallback onClose;
  final VoidCallback? onImportCsv;
  final VoidCallback? onExportCsv;
  final VoidCallback? onExportKdbx;

  const _MobileToolsPanel({
    required this.isOpenedFromCloud,
    required this.canSyncToCloud,
    required this.isCloudOfflineMode,
    this.cloudOfflineReason,
    required this.onClose,
    this.onImportCsv,
    this.onExportCsv,
    this.onExportKdbx,
  });

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        ClayLayout.space16,
        ClayLayout.space12,
        ClayLayout.space16,
        ClayLayout.space24,
      ),
      children: [
        if (isOpenedFromCloud && isCloudOfflineMode)
          _CloudOfflineBanner(reason: cloudOfflineReason),
        if (canSyncToCloud || isOpenedFromCloud)
          _ToolsSection(
            title: canSyncToCloud && isOpenedFromCloud ? l10n.sync : null,
            children: [
              if (canSyncToCloud)
                _ToolTile(
                  icon: Icons.cloud_upload_outlined,
                  title: l10n.syncToCloud,
                  onTap: () => _syncToCloud(context),
                ),
              if (isOpenedFromCloud)
                _ToolTile(
                  icon: Icons.cloud_download_outlined,
                  title: l10n.syncFromCloud,
                  onTap: () => _syncFromCloud(context),
                ),
            ],
          ),
        if (onImportCsv != null || onExportCsv != null || onExportKdbx != null)
          _ToolsSection(
            title: l10n.importExport,
            children: [
              if (onImportCsv != null)
                _ToolTile(
                  icon: Icons.file_upload_outlined,
                  title: l10n.importCsv,
                  onTap: onImportCsv!,
                ),
              if (onExportCsv != null)
                _ToolTile(
                  icon: Icons.file_download_outlined,
                  title: l10n.exportCsv,
                  onTap: onExportCsv!,
                ),
              if (onExportKdbx != null)
                _ToolTile(
                  icon: Icons.save_as_outlined,
                  title: l10n.exportKdbx,
                  onTap: onExportKdbx!,
                ),
            ],
          ),
        _ToolsSection(
          children: [
            _ToolTile(
              icon: Icons.health_and_safety_outlined,
              title: l10n.passwordHealth,
              navigates: true,
              onTap: () => context.push('/audit'),
            ),
            _ToolTile(
              icon: Icons.settings_outlined,
              title: l10n.settings,
              navigates: true,
              onTap: () => context.push('/settings'),
            ),
            if (!ClayLayout.isDesktopPlatform(context))
              _ToolTile(
                icon: Icons.info_outline_rounded,
                title: l10n.about,
                navigates: true,
                onTap: () => context.push('/about'),
              ),
          ],
        ),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton.icon(
            onPressed: onClose,
            icon: const Icon(Icons.close_rounded),
            label: ButtonLabel(l10n.closeDatabase),
          ),
        ),
      ],
    );
  }
}

class _ToolsSection extends StatelessWidget {
  final String? title;
  final List<Widget> children;

  const _ToolsSection({this.title, required this.children});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title case final label?) ...[
          Text(label, style: Theme.of(context).textTheme.titleSmall),
          const SizedBox(height: ClayLayout.space8),
        ],
        SectionCard(
          padding: EdgeInsets.zero,
          margin: const EdgeInsets.only(bottom: ClayLayout.space16),
          children: [
            for (var index = 0; index < children.length; index++) ...[
              if (index > 0) const Divider(height: 1),
              children[index],
            ],
          ],
        ),
      ],
    );
  }
}

class _ToolTile extends StatelessWidget {
  final IconData icon;
  final String title;
  final VoidCallback onTap;
  final bool navigates;

  const _ToolTile({
    required this.icon,
    required this.title,
    required this.onTap,
    this.navigates = false,
  });

  @override
  Widget build(BuildContext context) {
    return ListTile(
      leading: Icon(icon),
      title: Text(title),
      trailing: navigates ? const Icon(Icons.chevron_right_rounded) : null,
      onTap: onTap,
    );
  }
}

// ─── Add entry bottom sheet ──────────────────────────────────────────────
