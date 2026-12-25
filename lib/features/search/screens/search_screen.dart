import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:go_router/go_router.dart';
import 'package:kpasslib/kpasslib.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/widgets/entry_list_tile.dart';
import '../../../core/widgets/empty_state.dart';
import '../../../core/widgets/keyboard_aware_scaffold.dart';
import '../../../l10n/app_localizations.dart';
import '../../database/data/database_service.dart';
import '../../database/providers/database_provider.dart';
import '../providers/search_provider.dart';
import '../../explorer/providers/explorer_provider.dart';

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _searchCtrl = TextEditingController();
  final _keyboardFocusNode = FocusNode();
  KdbxEntry? _selectedEntry;
  late final _SearchInput _searchInput;
  late final DatabaseService _databaseService;

  @override
  void initState() {
    super.initState();
    _searchInput = _SearchInput(ref.read(searchQueryProvider.notifier));
    _databaseService = ref.read(databaseServiceProvider);
  }

  @override
  void dispose() {
    // Clear the query so a stale search (and its full-vault result
    // computation) does not survive the page for the next visit. Also drop
    // the lowercase search index: it duplicates the text of every entry and
    // is only worth keeping while a search session is active.
    // Deferred: modifying a provider synchronously inside dispose is
    // forbidden while the widget tree is being finalized (Riverpod debug
    // assert), so the reset runs after the current build phase ends.
    final queryController = _searchInput.queryController;
    final databaseService = _databaseService;
    _searchInput.cancel();
    _selectedEntry = null;
    Future.microtask(() {
      queryController.state = '';
      databaseService.clearSearchIndex();
    });
    _searchCtrl.dispose();
    // Focus installs a callback that captures the visible search results.
    _keyboardFocusNode.onKeyEvent = null;
    _keyboardFocusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final results = ref.watch(searchResultsProvider);
    final service = ref.read(databaseServiceProvider);
    final colorScheme = Theme.of(context).colorScheme;
    final l10n = AppLocalizations.of(context)!;

    return KeyboardAwareScaffold(
      appBar: AppBar(
        title: TextField(
          controller: _searchCtrl,
          autofocus: true,
          style: TextStyle(fontSize: 15, color: colorScheme.onSurface),
          decoration: InputDecoration(
            hintText: l10n.searchEntries,
            hintStyle: TextStyle(
              color: colorScheme.onSurfaceVariant,
              fontSize: 15,
            ),
            border: InputBorder.none,
            prefixIcon: Icon(
              Icons.search_rounded,
              size: 20,
              color: colorScheme.onSurfaceVariant,
            ),
            filled: false,
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
          ),
          onChanged: _searchInput.onChanged,
        ),
      ),
      body: _searchCtrl.text.isEmpty
          ? EmptyState(icon: Icons.search_rounded, message: l10n.enterKeywords)
          : results.isEmpty
          ? EmptyState(icon: Icons.search_off_rounded, message: l10n.noResults)
          : KeyboardListener(
              focusNode: _keyboardFocusNode,
              autofocus: Theme.of(context).platform != TargetPlatform.android,
              onKeyEvent: (event) {
                if (event is! KeyDownEvent) return;
                if (event.logicalKey == LogicalKeyboardKey.arrowDown) {
                  setState(() {
                    final idx = _selectedEntry == null
                        ? -1
                        : results.indexWhere((r) => r.entry == _selectedEntry);
                    if (idx < results.length - 1) {
                      _selectedEntry = results[idx + 1].entry;
                      ref.read(activeEntryProvider.notifier).state =
                          _selectedEntry;
                    }
                  });
                } else if (event.logicalKey == LogicalKeyboardKey.arrowUp) {
                  setState(() {
                    final idx = _selectedEntry == null
                        ? results.length
                        : results.indexWhere((r) => r.entry == _selectedEntry);
                    if (idx > 0) {
                      _selectedEntry = results[idx - 1].entry;
                      ref.read(activeEntryProvider.notifier).state =
                          _selectedEntry;
                    }
                  });
                } else if (event.logicalKey == LogicalKeyboardKey.enter &&
                    _selectedEntry != null) {
                  final groupPath = _selectedEntry!.parent != null
                      ? service.getGroupPath(_selectedEntry!.parent!)
                      : '';
                  final encodedUuid = Uri.encodeComponent(
                    _selectedEntry!.uuid.string,
                  );
                  context.push(
                    '/entry/detail?uuid=$encodedUuid&groupPath=${Uri.encodeComponent(groupPath)}',
                  );
                }
              },
              child: ListView.builder(
                addAutomaticKeepAlives: false,
                scrollCacheExtent: const ScrollCacheExtent.pixels(200),
                padding: const EdgeInsets.symmetric(vertical: 4),
                itemCount: results.length,
                itemBuilder: (ctx, i) {
                  final result = results[i];
                  final entry = result.entry;
                  final groupPath = entry.parent != null
                      ? service.getGroupPath(entry.parent!)
                      : '';
                  return RepaintBoundary(
                    child: EntryListTile(
                      key: ValueKey(entry.uuid),
                      entry: entry,
                      isSelected: entry == _selectedEntry,
                      query: _searchCtrl.text,
                      onTap: () {
                        setState(() => _selectedEntry = entry);
                        ref.read(activeEntryProvider.notifier).state = entry;
                      },
                      onOpen: () {
                        final encodedUuid = Uri.encodeComponent(
                          entry.uuid.string,
                        );
                        context.push(
                          '/entry/detail?uuid=$encodedUuid&groupPath=${Uri.encodeComponent(groupPath)}',
                        );
                      },
                    ),
                  );
                },
              ),
            ),
    );
  }
}

// The platform input connection can keep the callback alive after dismissal.
// Keep its receiver independent of the search page and its results.
class _SearchInput {
  _SearchInput(this.queryController);

  final StateController<String> queryController;
  Timer? _debounce;

  void onChanged(String value) {
    cancel();
    _debounce = Timer(AppConstants.searchDebounceDelay, () {
      queryController.state = value;
    });
  }

  void cancel() {
    _debounce?.cancel();
    _debounce = null;
  }
}
