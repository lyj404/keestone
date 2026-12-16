part of 'explorer_screen.dart';

class _TagFilterButton extends ConsumerWidget {
  const _TagFilterButton();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allTags = ref.watch(allTagsProvider);
    final selectedTag = ref.watch(selectedTagProvider);
    if (allTags.isEmpty && selectedTag == null) return const SizedBox.shrink();

    final l10n = AppLocalizations.of(context)!;
    final colorScheme = Theme.of(context).colorScheme;

    return IconButton(
      tooltip: l10n.filterByTag,
      isSelected: selectedTag != null,
      icon: Icon(
        Icons.label_outline_rounded,
        size: 20,
        color: colorScheme.onSurfaceVariant,
      ),
      selectedIcon: Icon(
        Icons.label_rounded,
        size: 20,
        color: colorScheme.primary,
      ),
      onPressed: () async {
        final choices = <String?>[null, ...allTags];
        final index = await showDialog<int>(
          context: context,
          builder: (dialogContext) => AlertDialog(
            title: Text(l10n.filterByTag),
            contentPadding: const EdgeInsets.only(top: 12),
            content: SizedBox(
              width: 360,
              height: 320,
              child: ListView.builder(
                itemCount: choices.length,
                itemBuilder: (_, index) {
                  final tag = choices[index];
                  final selected = selectedTag == tag;
                  return ListTile(
                    title: Text(tag ?? l10n.allTags),
                    selected: selected,
                    trailing: selected ? const Icon(Icons.check_rounded) : null,
                    onTap: () => Navigator.pop(dialogContext, index),
                  );
                },
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext),
                child: Text(l10n.cancel),
              ),
            ],
          ),
        );
        if (index == null || !context.mounted) return;
        final tag = choices[index];
        final filter = ref.read(selectedTagProvider.notifier);
        filter.state = filter.state == tag ? null : tag;
      },
    );
  }
}

class _TagFilterBar extends ConsumerWidget {
  const _TagFilterBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allTags = ref.watch(allTagsProvider);
    if (allTags.isEmpty) return const SizedBox.shrink();

    final selectedTag = ref.watch(selectedTagProvider);
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;

    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: ListView.builder(
        scrollDirection: Axis.horizontal,
        itemCount: allTags.length + 2,
        itemBuilder: (context, index) {
          if (index == 0) {
            return Padding(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Icon(
                Icons.label_outline_rounded,
                size: 16,
                color: colorScheme.onSurfaceVariant,
              ),
            );
          }
          if (index == 1) {
            return Row(
              children: [
                const SizedBox(width: 4),
                _TagChip(
                  label: l10n.allTags,
                  selected: selectedTag == null,
                  onTap: () =>
                      ref.read(selectedTagProvider.notifier).state = null,
                ),
              ],
            );
          }
          final tag = allTags[index - 2];
          return _TagChip(
            label: tag,
            selected: selectedTag == tag,
            onTap: () => ref.read(selectedTagProvider.notifier).state =
                selectedTag == tag ? null : tag,
          );
        },
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _TagChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 6),
      child: Material(
        color: selected
            ? colorScheme.primaryContainer
            : colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(14),
        child: Tooltip(
          message: label,
          excludeFromSemantics: true,
          child: InkWell(
            borderRadius: BorderRadius.circular(14),
            onTap: onTap,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 160),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Center(
                  widthFactor: 1,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: selected
                          ? colorScheme.onPrimaryContainer
                          : colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ─── Shortcut hint bar ─────────────────────────────────────────────────

class _ShortcutHintBar extends StatelessWidget {
  final KdbxEntry entry;
  const _ShortcutHintBar({required this.entry});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final username = entry.fields['UserName']?.text ?? '';
    final password = entry.fields['Password']?.text ?? '';
    final l10n = AppLocalizations.of(context)!;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        border: Border(
          top: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.15),
          ),
        ),
      ),
      child: Wrap(
        spacing: 4,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Icon(
            Icons.keyboard_rounded,
            size: 14,
            color: colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 8),
          if (Platform.isLinux || Platform.isMacOS || Platform.isWindows) ...[
            const _KeyChip(label: 'Ctrl+F'),
            const SizedBox(width: 4),
            Text(
              l10n.shortcutSearch,
              style: TextStyle(
                fontSize: 12,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 16),
            const _KeyChip(label: 'Ctrl+S'),
            const SizedBox(width: 4),
            Text(
              l10n.shortcutSave,
              style: TextStyle(
                fontSize: 12,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 16),
          ],
          if (username.isNotEmpty) ...[
            const _KeyChip(label: 'Ctrl+B'),
            const SizedBox(width: 4),
            Text(
              l10n.copyUsername,
              style: TextStyle(
                fontSize: 12,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 16),
          ],
          if (password.isNotEmpty) ...[
            const _KeyChip(label: 'Ctrl+C'),
            const SizedBox(width: 4),
            Text(
              l10n.copyPassword,
              style: TextStyle(
                fontSize: 12,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(width: 16),
          ],
          const _KeyChip(label: 'Ctrl+U'),
          const SizedBox(width: 4),
          Text(
            l10n.copyUrl,
            style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant),
          ),
          const SizedBox(width: 16),
          const _KeyChip(label: 'Ctrl+T'),
          const SizedBox(width: 4),
          Text(
            l10n.copyTotp,
            style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _KeyChip extends StatelessWidget {
  final String label;
  const _KeyChip({required this.label});

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(4),
        border: Border.all(
          color: colorScheme.outlineVariant.withValues(alpha: 0.3),
        ),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

// ─── Sync helpers ───────────────────────────────────────────────────────

Future<void> _syncToCloud(BuildContext context) async {
  final container = ProviderScope.containerOf(context);
  final l10n = AppLocalizations.of(context)!;
  final notifier = container.read(databaseProvider.notifier);
  final session = notifier.session;
  final isCloud = container.read(openedFromCloudProvider);

  // Validate via the shared backend resolver so this entry point cannot
  // disagree with DatabaseNotifier about which backend is in play.
  final backend = await resolveSyncBackend(
    (id) => container.read(gitSettingsServiceProvider).getConfigById(id),
    (id) => container.read(s3SettingsServiceProvider).getConfigById(id),
    (id) => container.read(webDavSettingsServiceProvider).getConfigById(id),
    isCloud ? notifier.syncProfileId : null,
  );
  if (!context.mounted || notifier.session != session) return;
  if (!backend.hasEnabled) {
    showToast(context, l10n.pleaseConfigureSync, isError: true);
    unawaited(context.push('/settings'));
    return;
  }
  unawaited(
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(height: 16),
              Text(
                l10n.uploadingToCloud,
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(ctx).colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  try {
    if (isCloud) {
      await notifier.forceUpload();
    } else {
      // Links the open local database to the cloud and uploads it, reporting
      // a conflict if the remote path already holds a database.
      await notifier.syncLocalToCloud();
    }
    if (context.mounted) {
      Navigator.of(context).pop();
      if (notifier.session != session) return;
      final syncState = container.read(syncStateProvider);
      if (syncState == SyncState.success) {
        showToast(context, l10n.syncedToCloud);
      } else if (syncState == SyncState.conflict) {
        unawaited(_showSyncToCloudConflictDialog(context));
      } else {
        final error = container.read(databaseProvider.notifier).lastSyncError;
        if (context.mounted) {
          _showSyncErrorDialog(
            context,
            _translateSyncError(error ?? Exception('unknown'), l10n),
          );
        }
      }
    } else if (notifier.session == session) {
      notifier.dismissLocalSyncConflict();
    }
  } catch (e) {
    if (context.mounted) {
      Navigator.of(context).pop();
      _showSyncErrorDialog(context, _translateSyncError(e, l10n));
    }
  }
}

enum _LocalSyncChoice { download, overwrite }

/// Shown when linking a local database to the cloud finds an existing remote
/// database. The user chooses to pull the cloud version down (discarding local
/// changes) or to overwrite the cloud copy with the local one.
Future<void> _showSyncToCloudConflictDialog(BuildContext context) async {
  final l10n = AppLocalizations.of(context)!;
  final container = ProviderScope.containerOf(context);
  final notifier = container.read(databaseProvider.notifier);
  final session = notifier.session;
  final choice = await showDialog<_LocalSyncChoice>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(l10n.syncConflict),
      content: Text(l10n.syncConflictMessage),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: ButtonLabel(l10n.cancel),
        ),
        OutlinedButton(
          onPressed: () => Navigator.pop(ctx, _LocalSyncChoice.download),
          child: ButtonLabel(l10n.downloadCloudVersion),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(ctx, _LocalSyncChoice.overwrite),
          child: ButtonLabel(l10n.overwriteCloud),
        ),
      ],
    ),
  );
  if (notifier.session != session) return;
  try {
    if (!context.mounted || choice == null) return;
    if (choice == _LocalSyncChoice.download) {
      await _syncFromCloud(context, resolveLocalConflict: true);
    } else {
      await notifier.forceUpload(resolveLocalConflict: true);
      if (!context.mounted || notifier.session != session) return;
      if (container.read(syncStateProvider) == SyncState.success) {
        showToast(context, l10n.overwrittenToCloud);
      } else {
        showToast(context, l10n.syncFailed, isError: true);
      }
    }
  } finally {
    if (notifier.session == session) notifier.dismissLocalSyncConflict();
  }
}

Future<void> _syncFromCloud(
  BuildContext context, {
  bool resolveLocalConflict = false,
}) async {
  final container = ProviderScope.containerOf(context);
  final l10n = AppLocalizations.of(context)!;
  final notifier = container.read(databaseProvider.notifier);
  final session = notifier.session;
  final backend = resolveLocalConflict
      ? null
      : await resolveSyncBackend(
          (id) => container.read(gitSettingsServiceProvider).getConfigById(id),
          (id) => container.read(s3SettingsServiceProvider).getConfigById(id),
          (id) =>
              container.read(webDavSettingsServiceProvider).getConfigById(id),
          notifier.syncProfileId,
        );
  if (backend != null && !backend.hasEnabled) {
    if (context.mounted) {
      _showSyncErrorDialog(context, l10n.pleaseConfigureSync);
    }
    return;
  }
  if (!context.mounted) return;
  // Git and S3 targets handle "no remote database yet" inside
  // reloadFromCloud and report it through the standard sync error dialog;
  // only WebDAV needs the upfront remoteFileExists probe to avoid
  // clobbering an absent path.
  if (backend != null && backend.hasWebdav) {
    final bool exists;
    try {
      exists = await container
          .read(syncServiceProvider)
          .remoteFileExists(backend.webdav!);
    } catch (e) {
      // Auth/network failure must not be presented as "cloud has no
      // database" — that would guide the user into overwriting a real one.
      log.e('Remote file probe failed before sync', error: e);
      if (context.mounted) {
        _showSyncErrorDialog(context, l10n.syncFailed);
      }
      return;
    }
    if (!exists) {
      if (context.mounted) {
        _showSyncErrorDialog(context, l10n.cloudNoDatabaseSaveFirst);
      }
      return;
    }
  }
  if (!context.mounted || notifier.session != session) return;
  unawaited(
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => Dialog(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 28,
                height: 28,
                child: CircularProgressIndicator(strokeWidth: 2.5),
              ),
              const SizedBox(height: 16),
              Text(
                l10n.downloadingFromCloudShort,
                style: TextStyle(
                  fontSize: 14,
                  color: Theme.of(ctx).colorScheme.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
  try {
    await notifier.reloadFromCloud(resolveLocalConflict: resolveLocalConflict);
    container.invalidate(entriesProvider);
    if (context.mounted) {
      Navigator.of(context).pop();
      if (notifier.session == session) showToast(context, l10n.syncedFromCloud);
    }
  } catch (e) {
    if (context.mounted) {
      Navigator.of(context).pop();
      _showSyncErrorDialog(context, _translateSyncError(e, l10n));
    }
  }
}

String _translateSyncError(Object e, AppLocalizations l10n) {
  if (e is SyncException) {
    switch (e.type) {
      case SyncErrorType.network:
        return l10n.syncErrorNetwork;
      case SyncErrorType.auth:
        return l10n.syncErrorAuth;
      case SyncErrorType.notFound:
        return l10n.syncErrorNotFound;
      case SyncErrorType.timeout:
        return l10n.syncErrorTimeout;
      case SyncErrorType.conflict:
        return l10n.syncConflict;
      case SyncErrorType.serverError:
        return l10n.syncErrorServer;
      case SyncErrorType.unknown:
        break;
    }
  }
  final msg = e.toString().replaceFirst('Exception: ', '');
  if (msg == 'please_configure_sync') return l10n.pleaseConfigureSync;
  if (msg == 'cloud_database_not_exist') return l10n.cloudDatabaseNotExist;
  if (msg == 'remote_database_not_exist') return l10n.remoteDatabaseNotExist;
  return l10n.syncFailedWithError(msg);
}

void _showSyncErrorDialog(BuildContext context, String message) {
  final l10n = AppLocalizations.of(context)!;
  showDialog(
    context: context,
    builder: (ctx) => AlertDialog(
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(ctx).pop(),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: ButtonLabel(l10n.cancel),
          ),
        ),
        FilledButton(
          onPressed: () {
            Navigator.of(ctx).pop();
            context.push('/settings');
          },
          style: FilledButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          child: ButtonLabel(l10n.goToSettings),
        ),
      ],
    ),
  );
}
