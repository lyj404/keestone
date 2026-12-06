import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';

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

final class _TestAttachment extends PlatformFile {
  _TestAttachment({this.reader});

  final Future<Uint8List> Function()? reader;

  @override
  String get name => 'attachment.txt';

  @override
  Future<Uint8List> readAsBytes() async =>
      reader == null ? Uint8List.fromList([1, 2, 3]) : await reader!();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AttachmentPicker extends FilePickerPlatform {
  Future<PlatformFile?> Function() pick = () async => _TestAttachment();

  @override
  Future<PlatformFile?> pickFile({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) => pick();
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

      void expectCommonFieldsFirstAndTitleFocused() {
        final fields = find.descendant(
          of: sheet,
          matching: find.byType(TextField),
        );
        expect(
          tester
              .widgetList<TextField>(fields)
              .take(3)
              .map((field) => field.decoration?.labelText),
          ['Title', 'Username', 'URL'],
        );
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
        expectCommonFieldsFirstAndTitleFocused();
      }

      expectCommonFieldsFirstAndTitleFocused();
      for (final name in [
        'Login',
        'Bank Account',
        'Credit Card',
        'Server',
        'Identity',
        'Software License',
      ]) {
        await selectTemplate(name);
      }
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

  testWidgets(
    'validates titles and keeps attachments in the draft until save',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final previousPicker = FilePickerPlatform.instance;
      final picker = _AttachmentPicker();
      FilePickerPlatform.instance = picker;
      addTearDown(() => FilePickerPlatform.instance = previousPicker);
      final container = ProviderContainer(
        overrides: [
          databaseServiceProvider.overrideWithValue(service),
          databaseProvider.overrideWith(
            (ref) => _OpenDatabaseNotifier(ref, service.db!),
          ),
          webDavConfigProvider.overrideWith((_) async => null),
        ],
      );
      final router = container.read(appRouterProvider)..go('/explorer');
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('en'),
            theme: ThemeData(platform: TargetPlatform.linux),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final sheet = find.byType(DraggableScrollableSheet);
      final title = find.byKey(const ValueKey('entry-title'));
      final save = find.descendant(of: sheet, matching: find.text('Save'));

      Future<void> openSheet() async {
        await tester.tap(find.byTooltip('Add Entry'));
        await tester.pumpAndSettle();
      }

      Future<void> tapAddAttachment() async {
        final add = find.text('Add Attachment');
        final scroll = find.descendant(
          of: sheet,
          matching: find.byType(Scrollable),
        );
        await tester.scrollUntilVisible(
          add.hitTestable(),
          160,
          scrollable: scroll.first,
        );
        await tester.pumpAndSettle();
        await tester.tap(add);
      }

      Future<void> attachFile() async {
        await tapAddAttachment();
        await tester.pumpAndSettle();
        expect(find.text('attachment.txt'), findsOneWidget);
        expect(service.allEntries, isEmpty);
        expect(service.isDirty, isFalse);
      }

      await openSheet();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Enter a title.'), findsOneWidget);
      expect(service.allEntries, isEmpty);
      await tester.enterText(title, '   ');
      await attachFile();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('Enter a title.'), findsOneWidget);
      expect(service.allEntries, isEmpty);
      await tester.tap(find.byIcon(Icons.close_rounded).first);
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(service.allEntries, isEmpty);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      await openSheet();
      await tester.enterText(title, 'Manual entry');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      final entry = service.allEntries.single;
      expect(entry.fields['Title']?.text, 'Manual entry');
      expect(entry.fields['UserName']?.text, isEmpty);
      expect(entry.fields['Password']?.text, isEmpty);
      expect(entry.binaries, isEmpty);

      service.markClean();
      await openSheet();
      await tester.enterText(title, 'With attachment');
      final saveButton = find.ancestor(
        of: save,
        matching: find.byType(TextButton),
      );
      final addButton = find.widgetWithText(OutlinedButton, 'Add Attachment');
      final chooseFile = Completer<PlatformFile?>();
      picker.pick = () => chooseFile.future;
      await tapAddAttachment();
      await tester.pump();
      expect(tester.widget<TextButton>(saveButton).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(addButton).onPressed, isNull);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      chooseFile.complete(null);
      await tester.pumpAndSettle();
      expect(tester.widget<TextButton>(saveButton).onPressed, isNotNull);
      expect(tester.widget<OutlinedButton>(addButton).onPressed, isNotNull);

      picker.pick = () async => _TestAttachment(
        reader: () async => throw StateError('fixture read failure'),
      );
      await tapAddAttachment();
      await tester.pumpAndSettle();
      expect(tester.widget<TextButton>(saveButton).onPressed, isNotNull);
      expect(tester.widget<OutlinedButton>(addButton).onPressed, isNotNull);
      expect(find.text('attachment.txt'), findsNothing);

      final readFile = Completer<Uint8List>();
      picker.pick = () async => _TestAttachment(reader: () => readFile.future);
      await tapAddAttachment();
      await tester.pump();
      expect(tester.widget<TextButton>(saveButton).onPressed, isNull);
      expect(tester.widget<OutlinedButton>(addButton).onPressed, isNull);
      await tester.tap(save);
      await tester.pump();
      expect(sheet, findsOneWidget);
      expect(service.allEntries, hasLength(1));
      expect(service.isDirty, isFalse);
      readFile.complete(Uint8List.fromList([1, 2, 3]));
      await tester.pumpAndSettle();
      expect(find.text('attachment.txt'), findsOneWidget);
      expect(tester.widget<TextButton>(saveButton).onPressed, isNotNull);
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      final attachedEntry = service.allEntries.last;
      final binary = service.db!.binaries.getByRef(
        attachedEntry.binaries['attachment.txt']!,
      );
      expect(binary?.data, [1, 2, 3]);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();

      final abandonedRead = Completer<Uint8List>();
      picker.pick = () async =>
          _TestAttachment(reader: () => abandonedRead.future);
      await openSheet();
      await tester.enterText(title, 'Abandoned attachment');
      await tapAddAttachment();
      await tester.pump();
      await tester.tap(find.byIcon(Icons.close_rounded).first);
      abandonedRead.complete(Uint8List.fromList([4, 5, 6]));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(service.allEntries, hasLength(2));

      unawaited(router.push<void>('/entry/edit'));
      await tester.pumpAndSettle();
      final editorTitle = find.widgetWithText(TextFormField, 'Title');
      expect(
        tester
            .widget<EditableText>(
              find.descendant(
                of: editorTitle,
                matching: find.byType(EditableText),
              ),
            )
            .focusNode
            .hasPrimaryFocus,
        isTrue,
      );
      await tester.enterText(editorTitle, '   ');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Enter a title.'), findsOneWidget);
      expect(service.allEntries, hasLength(2));
      await tester.enterText(editorTitle, 'Standalone entry');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(service.allEntries.last.fields['Title']?.text, 'Standalone entry');
      await tester.pumpWidget(const SizedBox.shrink());
      container.dispose();
    },
  );
}
