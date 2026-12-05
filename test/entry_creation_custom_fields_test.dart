import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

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
      }

      final sheet = find.byType(DraggableScrollableSheet);
      final formScroll = find
          .descendant(of: sheet, matching: find.byType(Scrollable))
          .first;
      final picker = find.text('Choose Template');
      final title = find.widgetWithText(TextField, 'Title');
      final note = find.widgetWithText(TextField, 'Note Content');

      void expectTitleFocused() {
        final editableTitle = find.descendant(
          of: title,
          matching: find.byType(EditableText),
        );
        expect(
          tester.widget<EditableText>(editableTitle).focusNode.hasPrimaryFocus,
          isTrue,
        );
      }

      Future<void> selectTemplate(String name) async {
        final pointer = layout == 'wide'
            ? PointerDeviceKind.mouse
            : PointerDeviceKind.touch;
        await tester.tap(picker, kind: pointer);
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(ListTile, name), kind: pointer);
        await tester.pumpAndSettle();
        expectTitleFocused();
      }

      expectTitleFocused();
      await selectTemplate('Login');
      await selectTemplate('Secure Note');
      tester.testTextInput.enterText('Example entry');
      await tester.pump();
      await tester.enterText(note, 'template value');
      await selectTemplate('Secure Note');
      expect(tester.widget<TextField>(note).controller!.text, 'template value');

      await selectTemplate('Login');
      expect(note, findsNothing);
      expect(tester.widget<TextField>(title).controller!.text, 'Example entry');

      if (layout == 'narrow') {
        addTearDown(tester.view.resetViewInsets);
        tester.view.viewInsets = const FakeViewPadding(bottom: 320);
        await tester.pumpAndSettle();
        await selectTemplate('Credit Card');
        expect(title.hitTestable(), findsOneWidget);
        tester.view.resetViewInsets();
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(picker, -160, scrollable: formScroll);
        await tester.pumpAndSettle();
        await selectTemplate('Login');
      } else {
        await selectTemplate('Secure Note');
        await tester.enterText(note, 'template value');
      }

      final addField = find.descendant(
        of: sheet,
        matching: find.text('Add Field'),
      );
      await tester.scrollUntilVisible(addField, 160, scrollable: formScroll);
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
