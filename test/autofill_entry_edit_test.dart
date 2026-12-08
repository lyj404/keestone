import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kpasslib/kpasslib.dart';
import 'package:keestone/core/router/app_router.dart';
import 'package:keestone/features/autofill/services/autofill_app_association.dart';
import 'package:keestone/features/autofill/services/autofill_snapshot_service.dart';
import 'package:keestone/features/database/data/database_service.dart';
import 'package:keestone/features/database/providers/database_provider.dart';
import 'package:keestone/features/entry/widgets/custom_fields_editor.dart';
import 'package:keestone/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

class _OpenDatabaseNotifier extends DatabaseNotifier {
  _OpenDatabaseNotifier(super.ref, KdbxDatabase database) {
    state = AsyncData(database);
  }
}

void main() {
  late Directory directory;
  late String path;
  late DatabaseService service;
  late ProviderContainer container;
  late KdbxDatabase database;
  late KdbxEntry entry;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({'backup_auto_enabled': 'false'});
    directory = await Directory.systemTemp.createTemp('autofill_entry_edit_');
    path = '${directory.path}/vault.kdbx';
    service = DatabaseService();
    await service.createDatabase('Test vault', 'test-password', path);
    database = service.db!;
    entry = service.createEntry(database.root);
    entry.fields['Title'] = KdbxTextField.fromText(text: 'Example');
    entry.fields['UserName'] = KdbxTextField.fromText(text: 'example-user');
    entry.fields['URL'] = KdbxTextField.fromText(
      text: 'https://example.com; https://example.net',
    );
    container = ProviderContainer(
      overrides: [
        databaseServiceProvider.overrideWithValue(service),
        databaseProvider.overrideWith(
          (ref) => _OpenDatabaseNotifier(ref, database),
        ),
        autofillSnapshotServiceProvider.overrideWithValue(null),
      ],
    );
  });

  tearDown(() async {
    service.onDirtyChanged = null;
    service.close();
    container.dispose();
    FlutterSecureStorage.setMockInitialValues({});
    await directory.delete(recursive: true);
  });

  Future<void> openEditor(WidgetTester tester) async {
    tester.view.physicalSize = const Size(420, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final router = container.read(appRouterProvider)..go('/explorer');
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp.router(
          routerConfig: router,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    unawaited(
      router.push<void>(
        '/entry/edit?uuid=${Uri.encodeComponent(entry.uuid.string)}',
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<AutofillAssociationResult> rememberInEditor() =>
      AutofillAppAssociation.remember(
        remember: true,
        packageName: 'com.example.app',
        entryUuid: entry.uuid.string,
        service: service,
        database: database,
        isCurrent: () => true,
        // Persistence is covered by autofill_app_association_test.dart.
        // Keep platform storage callbacks out of the fake async zone.
        save: (mutate, committed) async {
          mutate();
          committed();
          return true;
        },
      );

  Future<Map<String, String>> saveAndReadFields() async {
    await File(path).writeAsBytes(await service.saveToBytes());
    final reopened = DatabaseService();
    try {
      await reopened.openFile(path, 'test-password');
      return reopened.allEntries.single.fields.map(
        (key, field) => MapEntry(key, field.text),
      );
    } finally {
      reopened.close();
    }
  }

  for (final existingAssociation in [false, true]) {
    testWidgets(
      'editing preserves an app remembered after opening the form: existing=$existingAssociation',
      (tester) async {
        if (existingAssociation) {
          entry.fields['AndroidApp'] = KdbxTextField.fromText(
            text: 'com.example.other',
          );
        }
        await openEditor(tester);
        await tester.enterText(
          find.byType(TextFormField).first,
          'Edited account',
        );
        await tester.pumpAndSettle();
        expect(await rememberInEditor(), AutofillAssociationResult.saved);
        final key = existingAssociation ? 'AndroidApp_1' : 'AndroidApp';
        await tester.tap(find.widgetWithText(TextButton, 'Save'));
        await tester.pumpAndSettle();
        expect(entry.fields[key]?.text, 'com.example.app');
        final fields = await tester.runAsync(saveAndReadFields);
        expect(fields![key], 'com.example.app');
        expect(fields['Title'], 'Edited account');
        expect(fields['URL'], 'https://example.com; https://example.net');
        if (existingAssociation) {
          expect(fields['AndroidApp'], 'com.example.other');
        }
        await tester.pumpWidget(const SizedBox.shrink());
        container.dispose();
      },
    );
  }

  testWidgets(
    'explicit field deletion and rename preserve a newly remembered app',
    (tester) async {
      entry.fields['AndroidApp'] = KdbxTextField.fromText(
        text: 'com.example.other',
      );
      entry.fields['Old name'] = KdbxTextField.fromText(text: 'Keep value');
      await openEditor(tester);
      expect(await rememberInEditor(), AutofillAssociationResult.saved);
      final drafts = tester
          .widget<CustomFieldsEditor>(find.byType(CustomFieldsEditor))
          .fields;
      final deleted = drafts.singleWhere((field) => field.name == 'AndroidApp');
      final deleteButton = find.descendant(
        of: find.byKey(ObjectKey(deleted)),
        matching: find.byIcon(Icons.delete_outline_rounded),
      );
      await tester.ensureVisible(deleteButton);
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      final renamed = drafts.singleWhere((field) => field.name == 'Old name');
      final nameInput = find
          .descendant(
            of: find.byKey(ObjectKey(renamed)),
            matching: find.byType(TextFormField),
          )
          .first;
      await tester.ensureVisible(nameInput);
      await tester.enterText(nameInput, 'New name');
      await tester.tap(find.widgetWithText(TextButton, 'Save'));
      await tester.pumpAndSettle();
      final fields = await tester.runAsync(saveAndReadFields);
      expect(fields, isNot(contains('AndroidApp')));
      expect(fields, isNot(contains('Old name')));
      expect(fields!['New name'], 'Keep value');
      expect(fields['AndroidApp_1'], 'com.example.app');
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    },
  );
}
