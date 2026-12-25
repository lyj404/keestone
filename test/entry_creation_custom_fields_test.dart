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
import 'package:keestone/features/template/data/template_service.dart';
import 'package:keestone/features/template/widgets/template_picker.dart';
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

Future<void> _dragReorderHandle(
  WidgetTester tester,
  Finder handle,
  double distance,
) async {
  final gesture = await tester.startGesture(tester.getCenter(handle));
  await tester.pump();
  for (var i = 0; i < 12; i++) {
    await gesture.moveBy(Offset(0, distance / 12));
    await tester.pump(const Duration(milliseconds: 16));
  }
  await gesture.up();
  await tester.pumpAndSettle();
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

  testWidgets('reorders sibling groups from the narrow explorer', (
    tester,
  ) async {
    final root = service.db!.root;
    final first = service.createGroup(root, 'First group');
    final second = service.createGroup(root, 'Second group');
    tester.view.physicalSize = const Size(390, 850);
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
          theme: ThemeData(platform: TargetPlatform.android),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final firstLabel = find.text(first.name);
    final secondLabel = find.text(second.name);
    final originalOrder = root.groups.toList();
    Future<void> dragSecondGroupUp() async {
      await tester.longPress(firstLabel);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reorder groups'));
      await tester.pumpAndSettle();
      final dialog = find.byType(AlertDialog);
      final secondTile = find.descendant(
        of: dialog,
        matching: find.widgetWithText(ListTile, second.name),
      );
      final handle = find.descendant(
        of: secondTile,
        matching: find.byType(ReorderableDragStartListener),
      );
      await _dragReorderHandle(tester, handle, -74);
    }

    await dragSecondGroupUp();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(root.groups, originalOrder);
    await dragSecondGroupUp();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(root.groups.indexOf(second), lessThan(root.groups.indexOf(first)));
    expect(
      tester.getTopLeft(secondLabel).dy,
      lessThan(tester.getTopLeft(firstLabel).dy),
    );
    final savedGroupNames = await tester.runAsync(() async {
      final file = File(service.filePath!);
      await file.writeAsBytes(await service.saveToBytes());
      final reader = DatabaseService();
      try {
        await reader.openFile(file.path, 'test-password');
        return reader.db!.root.groups.map((group) => group.name).toList();
      } finally {
        reader.close();
      }
    });
    expect(savedGroupNames, root.groups.map((group) => group.name));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('configures a protected template and creates an ordered entry', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 850);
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
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Add Entry'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose Template'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manage templates'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New template'));
    await tester.pumpAndSettle();
    final dialog = find.byType(Dialog);
    final usernameRow = find
        .ancestor(of: find.text('Username'), matching: find.byType(Row))
        .first;
    await tester.tap(
      find.descendant(of: usernameRow, matching: find.byTooltip('Delete')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Template name'),
      'Recovery',
    );
    await tester.tap(
      find.descendant(of: dialog, matching: find.text('Add Field')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Field Name'),
      'Recovery Key',
    );
    await tester.tap(find.byTooltip('Protect Field'));
    final handles = find.byType(ReorderableDragStartListener);
    await _dragReorderHandle(tester, handles.last, -300);

    await tester.tap(find.descendant(of: dialog, matching: find.text('Save')));
    await tester.pumpAndSettle();
    expect(
      readCustomTemplates(service.db!).single.fields.first.key,
      'Recovery Key',
    );
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, 'Recovery'));
    await tester.pumpAndSettle();
    final title = find.widgetWithText(TextField, 'Title');
    final custom = find.widgetWithText(TextField, 'Recovery Key');
    expect(tester.getTopLeft(custom).dy, lessThan(tester.getTopLeft(title).dy));
    expect(tester.widget<TextField>(custom).obscureText, isTrue);
    await tester.enterText(title, 'Example account');
    await tester.enterText(custom, 'long recovery value');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final entry = service.db!.root.entries.single;
    expect(entry.fields.keys.take(2), ['Recovery Key', 'Title']);
    expect(entry.fields.containsKey('UserName'), isFalse);
    unawaited(
      router.push(
        '/entry/detail?uuid=${Uri.encodeComponent(entry.uuid.string)}',
      ),
    );
    await tester.pumpAndSettle();
    final mask = find.text('********');
    expect(tester.widget<Text>(mask).maxLines, 1);
    expect(find.text('long recovery value'), findsNothing);

    await tester.tap(find.byTooltip('Edit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reorder fields'));
    await tester.pumpAndSettle();
    final orderingDialog = find.byType(AlertDialog);
    await _dragReorderHandle(
      tester,
      find.byType(ReorderableDragStartListener).first,
      73,
    );
    final usernameTile = find.widgetWithText(ListTile, 'Username');
    final usernameHandle = find.descendant(
      of: usernameTile,
      matching: find.byType(ReorderableDragStartListener),
    );
    final titleTile = find.widgetWithText(ListTile, 'Title');
    await _dragReorderHandle(
      tester,
      usernameHandle,
      tester.getCenter(titleTile).dy - tester.getCenter(usernameHandle).dy,
    );
    await tester.tap(
      find.descendant(of: orderingDialog, matching: find.text('Save')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Field Name'),
      'Recovery code',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(entry.fields.keys.take(3), ['UserName', 'Title', 'Recovery code']);
    expect(entry.history.last.fields.keys.take(2), ['Recovery Key', 'Title']);
    final reopened = await tester.runAsync(() async {
      final file = File(service.filePath!);
      await file.writeAsBytes(await service.saveToBytes());
      final reader = DatabaseService();
      try {
        await reader.openFile(file.path, 'test-password');
        final entry = reader.db!.root.entries.single;
        return (readCustomTemplates(reader.db!), entry.fields);
      } finally {
        reader.close();
      }
    });
    expect(reopened!.$1.single.customName, 'Recovery');
    expect(reopened.$2.keys.take(3), ['UserName', 'Title', 'Recovery code']);
    expect(reopened.$2['UserName']!.text, isEmpty);
    expect(reopened.$2['Recovery code'], isA<ProtectedTextField>());
    expect(reopened.$2['Recovery code']!.text, 'long recovery value');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('scrolls the template form above the landscape keyboard', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 850);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseServiceProvider.overrideWithValue(service),
          databaseProvider.overrideWith(
            (ref) => _OpenDatabaseNotifier(ref, service.db!),
          ),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          theme: ThemeData(platform: TargetPlatform.android),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => pickTemplate(context),
                child: const Text('Open templates'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open templates'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Manage templates'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('New template'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Template name'),
      'Recovery',
    );
    final dialog = find.byType(Dialog);
    await tester.tap(
      find.descendant(of: dialog, matching: find.text('Add Field')),
    );
    await tester.pumpAndSettle();
    final fieldName = find.widgetWithText(TextFormField, 'Field Name');
    await tester.tap(fieldName);

    tester.view.physicalSize = const Size(800, 400);
    tester.view.viewInsets = const FakeViewPadding(bottom: 240);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final form = find
        .descendant(of: dialog, matching: find.byType(Scrollable))
        .first;
    await tester.scrollUntilVisible(
      fieldName.hitTestable(),
      70,
      scrollable: form,
    );
    await tester.enterText(fieldName, 'Recovery Key');

    final save = find.descendant(of: dialog, matching: find.text('Save'));
    await tester.scrollUntilVisible(save.hitTestable(), 70, scrollable: form);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(dialog, findsNothing);
    expect(
      readCustomTemplates(service.db!).single.fields.last.key,
      'Recovery Key',
    );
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
      await tester.scrollUntilVisible(
        addField.hitTestable(),
        160,
        scrollable: formScroll,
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
