import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:keestone/core/widgets/entry_list_tile.dart';
import 'package:keestone/features/database/data/database_service.dart';
import 'package:keestone/features/database/providers/database_provider.dart';
import 'package:keestone/features/explorer/providers/explorer_provider.dart';
import 'package:keestone/features/explorer/screens/explorer_screen.dart';
import 'package:keestone/features/settings/providers/settings_provider.dart';
import 'package:keestone/features/sync/data/git_config.dart';
import 'package:keestone/features/sync/data/git_settings_service.dart';
import 'package:keestone/features/sync/data/s3_config.dart';
import 'package:keestone/features/sync/data/s3_settings_service.dart';
import 'package:keestone/features/sync/providers/sync_provider.dart';
import 'package:keestone/l10n/app_localizations.dart';
import 'package:kpasslib/kpasslib.dart';
import 'package:material_ui/material_ui.dart';

class _OpenDatabaseNotifier extends DatabaseNotifier {
  _OpenDatabaseNotifier(super.ref, KdbxDatabase database) {
    publishDatabase(database);
  }

  void publishDatabase(KdbxDatabase? database) {
    state = AsyncData(database);
  }
}

class _GitSettings extends GitSettingsService {
  GitSyncConfig? config;

  @override
  Future<GitSyncConfig?> getConfigById(String? profileId) async => config;
}

class _S3Settings extends S3SettingsService {
  S3SyncConfig? config;

  @override
  Future<S3SyncConfig?> getConfigById(String? profileId) async => config;
}

void main() {
  late Directory directory;
  late DatabaseService service;
  late _GitSettings git;
  late _S3Settings s3;

  setUp(() async {
    git = _GitSettings();
    s3 = _S3Settings();
    directory = await Directory.systemTemp.createTemp('keestone_selection_');
    service = DatabaseService();
    final database = await service.createDatabase(
      'Fixture',
      'test-password',
      '${directory.path}/fixture.kdbx',
    );
    for (final title in ['Alpha', 'Beta', 'Gamma']) {
      final entry = service.createEntry(database.root);
      entry.fields['Title'] = KdbxTextField.fromText(text: title);
      if (title != 'Gamma') entry.tags = ['Work'];
    }
    final deleted = service.createEntry(database.root);
    service.deleteItem(deleted);
    service.discardItem(deleted);
  });

  tearDown(() async {
    service.onDirtyChanged = null;
    service.close();
    await directory.delete(recursive: true);
  });

  Future<void> openExplorer(
    WidgetTester tester,
    double width, {
    Widget? app,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseServiceProvider.overrideWithValue(service),
          databaseProvider.overrideWith(
            (ref) => _OpenDatabaseNotifier(ref, service.db!),
          ),
          webDavConfigProvider.overrideWith((_) async => null),
          gitSettingsServiceProvider.overrideWithValue(git),
          s3SettingsServiceProvider.overrideWithValue(s3),
        ],
        child:
            app ??
            const MaterialApp(
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              locale: Locale('en'),
              home: ExplorerScreen(),
            ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  test('batch selection resets when the active database changes', () async {
    final original = service.db!;
    final container = ProviderContainer.test(
      overrides: [
        databaseServiceProvider.overrideWithValue(service),
        databaseProvider.overrideWith(
          (ref) => _OpenDatabaseNotifier(ref, original),
        ),
      ],
    );
    final notifier =
        container.read(databaseProvider.notifier) as _OpenDatabaseNotifier;

    void selectEntry(KdbxDatabase database) {
      container.read(isMultiSelectModeProvider.notifier).state = true;
      container.read(selectedEntriesProvider.notifier).state = {
        database.root.entries.first,
      };
    }

    void expectSelectionCleared() {
      expect(container.read(isMultiSelectModeProvider), isFalse);
      expect(container.read(selectedEntriesProvider), isEmpty);
    }

    selectEntry(original);
    notifier.publishDatabase(original);
    expect(container.read(isMultiSelectModeProvider), isTrue);
    expect(container.read(selectedEntriesProvider), {
      original.root.entries.first,
    });

    final replacement = await service.reloadFromBytes(
      Uint8List.fromList(await original.save()),
    );
    notifier.publishDatabase(replacement);
    expectSelectionCleared();

    selectEntry(replacement);
    notifier.publishDatabase(null);
    expectSelectionCleared();
    notifier.publishDatabase(original);
    expectSelectionCleared();
  });

  testWidgets('closing from the explorer clears the active batch selection', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({'backup_auto_enabled': 'false'});
    await tester.runAsync(service.save);
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => const ExplorerScreen()),
        GoRoute(path: '/welcome', builder: (_, _) => const Text('Welcome')),
      ],
    );
    addTearDown(router.dispose);
    await openExplorer(
      tester,
      1200,
      app: MaterialApp.router(
        routerConfig: router,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
      ),
    );

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ExplorerScreen)),
      listen: false,
    );
    container.read(isMultiSelectModeProvider.notifier).state = true;
    container.read(selectedEntriesProvider.notifier).state = {
      service.db!.root.entries.first,
    };
    await tester.pumpAndSettle();
    expect(container.read(selectedEntriesProvider), isNotEmpty);

    await tap(tester, find.byTooltip('More'));
    await tap(tester, find.text('Close Database'));

    expect(tester.takeException(), isNull);
    expect(find.text('Welcome'), findsOneWidget);
    expect(service.isOpen, isFalse);
    expect(container.read(databaseProvider).requireValue, isNull);
    expect(container.read(selectedEntriesProvider), isEmpty);
    expect(container.read(isMultiSelectModeProvider), isFalse);
  });

  testWidgets('mobile Home searches the vault and Favorites has its own tab', (
    tester,
  ) async {
    final group = service.createGroup(service.db!.root, 'Accounts');
    final entry = service.createEntry(group);
    entry.fields['Title'] = KdbxTextField.fromText(text: 'Nested account');
    await openExplorer(tester, 390);

    final search = find.byType(TextField);
    final favorites = find.widgetWithText(NavigationDestination, 'Favorites');
    final home = find.widgetWithText(NavigationDestination, 'Home');
    expect(search, findsOneWidget);
    expect(find.widgetWithText(NavigationDestination, 'Search'), findsNothing);
    expect(find.text('Nested account'), findsNothing);

    await tester.enterText(search, 'Nested account');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.byKey(ValueKey(entry.uuid)), findsOneWidget);
    expect(find.text('Gamma'), findsNothing);

    await tap(tester, find.byTooltip('Clear search'));
    expect(find.widgetWithText(EntryListTile, 'Alpha'), findsOneWidget);

    await tester.enterText(search, 'missing account');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text('No matching results'), findsOneWidget);

    await tap(tester, favorites);
    expect(search, findsNothing);
    await tap(tester, home);
    expect(tester.widget<TextField>(search).controller!.text, isEmpty);

    await tester.longPress(find.widgetWithText(EntryListTile, 'Alpha'));
    await tester.pumpAndSettle();
    await tap(tester, find.text('Add to Favorites'));
    await tap(tester, favorites);
    expect(find.widgetWithText(EntryListTile, 'Alpha'), findsOneWidget);
    expect(find.widgetWithText(EntryListTile, 'Beta'), findsNothing);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
  });

  testWidgets('mobile explorer resizes only for the active search keyboard', (
    tester,
  ) async {
    await openExplorer(tester, 390);
    addTearDown(tester.view.resetViewInsets);
    final home = find.widgetWithText(NavigationDestination, 'Home');
    final more = find.widgetWithText(NavigationDestination, 'More');
    final totp = find.widgetWithText(NavigationDestination, 'Codes');
    final add = find.byType(FloatingActionButton);
    Rect bodyBounds() {
      final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
      return tester.getRect(find.byWidget(scaffold.body!));
    }

    final homeBounds = bodyBounds();
    final fabOffset = tester.getTopLeft(add);
    final navOffset = tester.getTopLeft(find.byType(NavigationBar));
    await tap(tester, more);
    final moreBounds = bodyBounds();
    await tap(tester, home);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();
    expect(bodyBounds(), homeBounds);
    expect(tester.getTopLeft(add), fabOffset);
    expect(tester.getTopLeft(find.byType(NavigationBar)), navOffset);

    await tap(tester, find.byType(TextField));
    expect(bodyBounds().bottom, lessThan(homeBounds.bottom));
    await tap(tester, more);
    expect(bodyBounds(), moreBounds);
    expect(tester.getTopLeft(find.byType(NavigationBar)), navOffset);

    await tap(tester, totp);
    final totpBounds = bodyBounds();
    await tap(tester, find.byTooltip('Search'));
    expect(bodyBounds().bottom, lessThan(totpBounds.bottom));
    await tap(tester, home);
    expect(bodyBounds(), homeBounds);
    expect(tester.getTopLeft(add), fabOffset);
  });

  testWidgets(
    'desktop opens an unselected group menu on the first right-click',
    (tester) async {
      service.createGroup(service.db!.root, 'Accounts');
      await openExplorer(tester, 1100);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ExplorerScreen)),
      );
      await tester.tap(
        find.text('Accounts'),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text('Rename'), findsOneWidget);
      expect(container.read(currentGroupPathProvider), isEmpty);
    },
  );

  testWidgets(
    'mobile aligns the group list and adds groups from group actions',
    (tester) async {
      service.createGroup(service.db!.root, 'Accounts');
      await openExplorer(tester, 390);
      final search = find.byType(TextField);
      final groupRow = find
          .ancestor(of: find.text('Accounts'), matching: find.byType(Material))
          .first;
      final gutter = tester.getTopLeft(search).dx;
      expect(tester.getTopLeft(find.text('Groups')).dx, gutter);
      expect(tester.getTopLeft(groupRow).dx, gutter);

      await tap(tester, find.byTooltip('Group actions'));
      await tap(tester, find.text('Add Group'));
      expect(find.text('Group Name'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final wide in [true, false]) {
    final layout = wide ? 'wide' : 'narrow';
    testWidgets(
      '$layout explorer shows About in More on mobile only',
      (tester) async {
        await openExplorer(tester, wide ? 1200 : 390);
        final context = tester.element(find.byType(ExplorerScreen));
        final mobile = Theme.of(context).platform == TargetPlatform.android;
        await tap(
          tester,
          wide
              ? find.byTooltip('More')
              : find.widgetWithText(NavigationDestination, 'More'),
        );

        expect(find.text('Settings'), findsWidgets);
        expect(find.text('About'), mobile ? findsOneWidget : findsNothing);
        if (!wide) {
          expect(find.text('Import and export'), findsOneWidget);
          expect(find.text('Import CSV'), findsOneWidget);
        }
      },
      variant: TargetPlatformVariant({
        TargetPlatform.windows,
        TargetPlatform.android,
      }),
    );

    testWidgets('$layout explorer shows cloud upload for an enabled backend', (
      tester,
    ) async {
      await openExplorer(tester, wide ? 1100 : 380);
      final upload = wide
          ? find.byTooltip('Sync to Cloud')
          : find.text('Sync to Cloud');
      if (!wide) {
        await tap(tester, find.widgetWithText(NavigationDestination, 'More'));
      }
      expect(upload, findsNothing);

      if (wide) {
        git.config = const GitSyncConfig(
          id: 'git_test',
          name: 'Gitee',
          provider: 'gitee',
          enabled: true,
        );
      } else {
        s3.config = const S3SyncConfig(
          id: 's3_test',
          name: 'S3',
          enabled: true,
        );
      }
      ProviderScope.containerOf(tester.element(find.byType(ExplorerScreen)))
          .invalidate(activeSyncBackendEnabledProvider);
      await tester.pumpAndSettle();
      expect(upload, findsOneWidget);
    });

    testWidgets('$layout explorer can filter by tags beyond the viewport', (
      tester,
    ) async {
      final longTag = 'A' * 200;
      const lastTag = 'Z last tag';
      service.db!.root.entries.first.tags = [
        longTag,
        for (var i = 0; i < 24; i++) 'Tag $i',
        'Work',
        lastTag,
      ];
      await openExplorer(tester, wide ? 1100 : 320);

      final tile = find.ancestor(
        of: find.text('Alpha'),
        matching: find.byType(EntryListTile),
      );
      final tagLabels = find.text(longTag);
      expect(tagLabels, findsNWidgets(2));
      for (final label in tester.widgetList<Text>(tagLabels)) {
        expect(label.maxLines, 1);
        expect(label.overflow, TextOverflow.ellipsis);
      }
      expect(
        tester
            .getRect(tile)
            .contains(
              tester.getTopRight(
                find.descendant(of: tile, matching: tagLabels),
              ),
            ),
        isTrue,
      );

      final filter = find.byWidgetPredicate(
        (widget) => widget is IconButton && widget.tooltip == 'Filter by Tag',
      );
      expect(
        tester.getCenter(filter).dx,
        greaterThan(tester.getCenter(find.byTooltip('Sort by')).dx),
      );
      final dialog = find.byType(AlertDialog);
      Finder option(String tag) =>
          find.descendant(of: dialog, matching: find.text(tag));

      await tap(tester, filter);
      expect(option(longTag), findsOneWidget);
      expect(tester.widget<Text>(option(longTag)).maxLines, isNull);
      expect(option(lastTag), findsNothing);
      await tester.scrollUntilVisible(
        option(lastTag),
        180,
        scrollable: find.descendant(
          of: dialog,
          matching: find.byType(Scrollable),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(option(lastTag));
      await tester.pumpAndSettle();
      await tap(tester, option(lastTag).hitTestable());
      expect(find.text('Alpha'), findsOneWidget);
      expect(find.text('Beta'), findsNothing);
      expect(find.text('Gamma'), findsNothing);
      expect(tester.widget<IconButton>(filter).isSelected, isTrue);

      await tap(tester, filter);
      await tap(tester, option('Cancel'));
      expect(find.text('Gamma'), findsNothing);

      await tap(tester, filter);
      await tap(tester, option('All Tags'));
      expect(find.text('Beta'), findsOneWidget);
      if (!wide) {
        await tester.scrollUntilVisible(
          find.text('Gamma'),
          120,
          scrollable: find.ancestor(
            of: find.text('Beta'),
            matching: find.byType(Scrollable),
          ),
        );
      }
      expect(find.text('Gamma'), findsOneWidget);
      expect(tester.widget<IconButton>(filter).isSelected, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('$layout explorer toggles all filtered entries', (
      tester,
    ) async {
      await openExplorer(tester, wide ? 1100 : 420);
      final tagBar = find.ancestor(
        of: find.text('All Tags'),
        matching: find.byType(ListView),
      );
      await tap(
        tester,
        find.descendant(of: tagBar, matching: find.text('Work')),
      );
      expect(find.text('Gamma'), findsNothing);
      if (wide) {
        await tap(tester, find.byTooltip('Select'));
        expect(find.byTooltip('Save'), findsOneWidget);
        expect(find.byTooltip('Delete selected'), findsOneWidget);
      } else {
        await tap(tester, find.byTooltip('Group actions'));
        await tap(tester, find.text('Select'));
      }
      expect(find.text('0 selected'), findsOneWidget);
      await tap(tester, find.text('Alpha'));
      expect(find.text('1 selected'), findsOneWidget);
      await tap(tester, find.byTooltip('Select all'));
      expect(find.text('2 selected'), findsOneWidget);
      await tap(tester, find.byTooltip('Deselect all'));
      expect(find.text('0 selected'), findsOneWidget);
      await tap(tester, find.byTooltip('Select all'));
      expect(find.text('2 selected'), findsOneWidget);
    });
  }

  testWidgets('wide recycle bin keeps sort and selection with no add buttons', (
    tester,
  ) async {
    await openExplorer(tester, 1100);
    expect(find.byTooltip('Add Entry'), findsOneWidget);
    expect(find.byTooltip('Add Group'), findsOneWidget);

    await tap(tester, find.text('Recycle Bin'));
    expect(find.byTooltip('Add Entry'), findsNothing);
    expect(find.byTooltip('Add Group'), findsNothing);
    expect(find.byTooltip('Sort by'), findsOneWidget);
    final savePosition = tester.getCenter(find.byTooltip('Save'));

    await tap(tester, find.byTooltip('Select'));
    expect(find.text('0 selected'), findsOneWidget);
    expect(tester.getCenter(find.byTooltip('Save')), savePosition);
    expect(find.text('Recycle Bin'), findsNWidgets(2));
    final selectAllButton = find.byWidgetPredicate(
      (widget) => widget is IconButton && widget.tooltip == 'Select all',
    );
    expect(tester.widget<IconButton>(selectAllButton).onPressed, isNull);

    await tap(tester, find.byTooltip('Cancel'));
    expect(find.byTooltip('Sort by'), findsOneWidget);
    await tap(tester, find.byTooltip('Back'));
    expect(find.byTooltip('Add Entry'), findsOneWidget);
    expect(find.byTooltip('Add Group'), findsOneWidget);
  });
}
