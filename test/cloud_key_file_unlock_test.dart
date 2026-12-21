import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart'
    show FlutterSecureStorage;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:kpasslib/kpasslib.dart';
import 'package:keestone/core/providers/biometric_provider.dart';
import 'package:keestone/core/utils/password_encryptor.dart';
import 'package:keestone/core/widgets/key_file_picker.dart';
import 'package:keestone/features/database/data/cloud_key_file_store.dart';
import 'package:keestone/features/database/data/recent_files_service.dart';
import 'package:keestone/features/database/providers/database_provider.dart';
import 'package:keestone/features/database/screens/unlock_screen.dart';
import 'package:keestone/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

const _cachePath = 'cloud/cache.kdbx';
const _profileId = 'cloud-fixture';
const _keyFileName = 'fixture.keyx';
const _password = 'fixture master password';
final _keyBytes = Uint8List.fromList([1, 2, 3, 4]);

final class _KeyFile extends PlatformFile {
  @override
  String get name => _keyFileName;

  @override
  Future<Uint8List> readAsBytes() async => _keyBytes;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Picker extends FilePickerPlatform {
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
  }) async => _KeyFile();
}

class _UnlockNotifier extends DatabaseNotifier {
  _UnlockNotifier(super.ref);

  @override
  Future<void> preloadFile(String filePath) async {}

  @override
  Future<void> openFile(
    String filePath,
    String password, {
    bool isCloud = false,
    String? webDavProfileId,
    String? syncedETag,
    Uint8List? keyData,
  }) async {
    state = const AsyncLoading();
    if (password != _password || !listEquals(keyData, _keyBytes)) {
      state = AsyncError(
        const InvalidCredentialsError('invalid key'),
        StackTrace.current,
      );
      return;
    }
    state = AsyncData(
      KdbxDatabase.create(
        credentials: KdbxCredentials(
          password: ProtectedData.fromString(password),
        ),
        name: 'fixture',
      ),
    );
  }
}

void main() {
  testWidgets('remembers an opted-in cloud key only after successful unlock', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
    final previousPicker = FilePickerPlatform.instance;
    FilePickerPlatform.instance = _Picker();
    addTearDown(() => FilePickerPlatform.instance = previousPicker);

    Future<void> reopen({
      String path = _cachePath,
      bool cloud = true,
      String profileId = _profileId,
    }) async {
      await tester.pumpWidget(const SizedBox.shrink());
      final router = GoRouter(
        initialLocation: '/unlock',
        routes: [
          GoRoute(
            path: '/unlock',
            builder: (context, state) => UnlockScreen(
              filePath: path,
              isCloud: cloud,
              webDavProfileId: profileId,
            ),
          ),
          GoRoute(
            path: '/explorer',
            builder: (context, state) => const Scaffold(body: Text('Opened')),
          ),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWith(_UnlockNotifier.new),
            biometricEnabledProvider.overrideWithValue(false),
          ],
          child: MaterialApp.router(
            locale: const Locale('en'),
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            routerConfig: router,
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> unlock(String password) async {
      await tester.enterText(find.byType(EditableText), password);
      final button = find.widgetWithText(FilledButton, 'Unlock');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    const store = CloudKeyFileStore();
    final picker = find.byType(KeyFilePicker);
    final checkbox = find.byType(CheckboxListTile);

    await reopen();
    expect(checkbox, findsNothing);
    await tester.tap(
      find.descendant(of: picker, matching: find.byType(OutlinedButton)),
    );
    await tester.pumpAndSettle();
    expect(find.text(_keyFileName), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(checkbox).value, isFalse);
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    await unlock('wrong-password');
    expect(await store.load(_cachePath, profileId: _profileId), isNull);

    await unlock(_password);
    expect(find.text('Opened'), findsOneWidget);
    expect(
      (await store.load(_cachePath, profileId: _profileId))?.bytes,
      _keyBytes,
    );
    final rawStorage = await const FlutterSecureStorage().readAll();
    final saved = rawStorage.entries
        .singleWhere((entry) => entry.key.startsWith('cloud_key_file_'))
        .value;
    expect(saved, startsWith(PasswordEncryptor.encryptedMarker));
    expect(rawStorage.values.join(), isNot(contains(_password)));
    expect(saved, isNot(contains(_keyFileName)));

    await reopen(path: 'other/cache.kdbx');
    expect(tester.widget<KeyFilePicker>(picker).keyData, isNull);
    await reopen(profileId: 'other');
    expect(tester.widget<KeyFilePicker>(picker).keyData, isNull);
    await reopen(cloud: false);
    expect(tester.widget<KeyFilePicker>(picker).keyData, isNull);

    await RecentFilesService().setLastOpenedFile(
      _cachePath,
      isCloud: true,
      webDavProfileId: _profileId,
    );
    await reopen(path: '');
    expect(tester.widget<KeyFilePicker>(picker).keyData, _keyBytes);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      isEmpty,
    );
    expect(tester.widget<CheckboxListTile>(checkbox).value, isTrue);
    await unlock(_password);
    expect(find.text('Opened'), findsOneWidget);

    await reopen();
    await tester.tap(checkbox);
    await tester.pumpAndSettle();
    expect(await store.load(_cachePath, profileId: _profileId), isNull);
    expect(tester.widget<KeyFilePicker>(picker).keyData, _keyBytes);
    await reopen();
    expect(tester.widget<KeyFilePicker>(picker).keyData, isNull);

    await store.save(
      _cachePath,
      _keyBytes,
      _keyFileName,
      profileId: _profileId,
    );
    await reopen();
    await tester.tap(find.byTooltip('Remove Key File'));
    await tester.pumpAndSettle();
    expect(await store.load(_cachePath, profileId: _profileId), isNull);
    expect(tester.widget<KeyFilePicker>(picker).keyData, isNull);
  });
}
