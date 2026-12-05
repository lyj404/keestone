import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/features/database/data/database_service.dart';
import 'package:keestone/features/database/providers/database_provider.dart';
import 'package:keestone/features/explorer/providers/explorer_provider.dart';
import 'package:keestone/features/explorer/screens/explorer_screen.dart';
import 'package:keestone/features/settings/providers/settings_provider.dart';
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

void main() {
  late Directory directory;
  late DatabaseService service;

  setUp(() async {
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

  Future<void> openExplorer(WidgetTester tester, double width) async {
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
        ],
        child: const MaterialApp(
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

  for (final wide in [true, false]) {
    final layout = wide ? 'wide' : 'narrow';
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
        await tap(tester, find.byTooltip('More'));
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
