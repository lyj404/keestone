import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kpasslib/kpasslib.dart';
import 'package:keestone/core/router/app_router.dart';
import 'package:keestone/features/database/data/database_service.dart';
import 'package:keestone/features/database/providers/database_provider.dart';
import 'package:keestone/features/entry/widgets/custom_fields_editor.dart';
import 'package:keestone/features/settings/providers/settings_provider.dart';
import 'package:keestone/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

class _OpenDatabaseNotifier extends DatabaseNotifier {
  _OpenDatabaseNotifier(super.ref, KdbxDatabase database) {
    state = AsyncData(database);
  }
}

void main() {
  late Directory directory;
  late DatabaseService service;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('keestone_entry_');
    service = DatabaseService();
    await service.createDatabase(
      'Fixture',
      'test-password',
      '${directory.path}/fixture.kdbx',
    );
  });

  tearDown(() async {
    service.onDirtyChanged = null;
    service.close();
    await directory.delete(recursive: true);
  });

  for (final (layout, width) in [('narrow', 390.0), ('wide', 1200.0)]) {
    testWidgets('saves protected custom fields from the $layout explorer', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final container = ProviderContainer(
        overrides: [
          databaseServiceProvider.overrideWithValue(service),
          databaseProvider.overrideWith(
            (ref) => _OpenDatabaseNotifier(ref, service.db!),
          ),
          webDavConfigProvider.overrideWith((_) async => null),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider)..go('/explorer');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            theme: ThemeData(
              platform: layout == 'narrow'
                  ? TargetPlatform.android
                  : TargetPlatform.linux,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Add Entry'));
      await tester.pumpAndSettle();
      if (layout == 'narrow') {
        await tester.tap(find.text('Add Entry'));
        await tester.pumpAndSettle();
      } else {
        expect(find.text('Login'), findsOneWidget);
        final title = find.widgetWithText(TextField, 'Title');
        await tester.enterText(title, 'Example entry');
        await tester.tap(find.text('Choose Template'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Secure Note'));
        await tester.pumpAndSettle();
        expect(find.widgetWithText(TextField, 'Note Content'), findsOneWidget);

        await tester.tap(find.text('Choose Template'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Login'));
        await tester.pumpAndSettle();
        expect(find.text('Login'), findsOneWidget);
        expect(find.widgetWithText(TextField, 'Note Content'), findsNothing);
        expect(
          tester.widget<TextField>(title).controller!.text,
          'Example entry',
        );

        await tester.tap(find.text('Choose Template'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Secure Note'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextField, 'Note Content'),
          'template value',
        );
      }

      final sheet = find.byType(DraggableScrollableSheet);
      final addField = find.descendant(
        of: sheet,
        matching: find.text('Add Field'),
      );
      await tester.scrollUntilVisible(
        addField,
        160,
        scrollable: find
            .descendant(of: sheet, matching: find.byType(Scrollable))
            .first,
      );
      await tester.tap(addField);
      await tester.pumpAndSettle();

      final inputs = find.descendant(
        of: find.byType(CustomFieldsEditor),
        matching: find.byType(TextFormField),
      );
      final invalidName = layout == 'narrow' ? 'Password' : 'NoteContent';
      await tester.enterText(inputs.first, invalidName);
      await tester.enterText(inputs.last, 'example recovery code');
      final save = find.descendant(of: sheet, matching: find.text('Save'));
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(
        find.text(
          layout == 'narrow'
              ? 'Field name "Password" is reserved'
              : 'Duplicate field name: NoteContent',
        ),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      await tester.enterText(inputs.first, ' Recovery code ');
      await tester.tap(find.byTooltip('Protect Field'));
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();

      expect(sheet, findsNothing);
      final entry = service.db!.root.entries.single;
      if (layout == 'wide') {
        expect(entry.fields['NoteContent']?.text, 'template value');
      }
      final field = await tester.runAsync(() async {
        final file = File(service.filePath!);
        await file.writeAsBytes(await service.saveToBytes());
        final reader = DatabaseService();
        try {
          await reader.openFile(file.path, 'test-password');
          return reader.db!.root.entries.single.fields['Recovery code'];
        } finally {
          reader.close();
        }
      });
      expect(field, isA<ProtectedTextField>());
      expect(field!.text, 'example recovery code');
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
