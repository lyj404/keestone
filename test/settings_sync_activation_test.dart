import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/features/settings/data/webdav_config.dart';
import 'package:keestone/features/settings/data/webdav_service.dart';
import 'package:keestone/features/settings/providers/settings_provider.dart';
import 'package:keestone/features/settings/screens/settings_screen.dart';
import 'package:keestone/features/sync/data/git_config.dart';
import 'package:keestone/features/sync/data/git_settings_service.dart';
import 'package:keestone/features/sync/data/s3_config.dart';
import 'package:keestone/features/sync/data/s3_settings_service.dart';
import 'package:keestone/features/sync/providers/sync_provider.dart';
import 'package:keestone/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

class _GitSettings extends GitSettingsService {
  final finishSave = Completer<void>();
  GitSyncConfig config = const GitSyncConfig(
    id: 'git_test',
    name: 'Git',
    token: 'test',
  );
  bool saving = false;

  @override
  Future<List<GitSyncConfig>> getProfiles() async => [config];

  @override
  Future<void> saveConfig(GitSyncConfig config) async {
    saving = true;
    await finishSave.future;
    this.config = config;
  }
}

class _WebDavSettings extends WebDavSettingsService {
  @override
  Future<WebDavProfilesState> getProfilesState() async =>
      const WebDavProfilesState(profiles: [], activeProfileId: null);
}

class _S3Settings extends S3SettingsService {
  final finishSave = Completer<void>();
  S3SyncConfig config = const S3SyncConfig(
    id: 's3_test',
    name: 'S3',
    endpoint: 'https://s3.example.com',
    bucket: 'vaults',
    accessKeyId: 'test',
    secretAccessKey: 'test',
  );
  bool saving = false;

  @override
  Future<List<S3SyncConfig>> getProfiles() async => [config];

  @override
  Future<void> saveConfig(S3SyncConfig config) async {
    saving = true;
    await finishSave.future;
    this.config = config;
  }
}

void main() {
  for (final backend in ['Git', 'S3']) {
    testWidgets('$backend activation refreshes upload after Settings closes', (
      tester,
    ) async {
      FlutterSecureStorage.setMockInitialValues({});
      final git = _GitSettings();
      final s3 = _S3Settings();
      final container = ProviderContainer.test(
        overrides: [
          gitSettingsServiceProvider.overrideWithValue(git),
          s3SettingsServiceProvider.overrideWithValue(s3),
          webDavSettingsServiceProvider.overrideWithValue(_WebDavSettings()),
        ],
      );
      Widget app(Widget home) => UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          locale: const Locale('en'),
          home: home,
        ),
      );
      final explorer = Consumer(
        builder: (context, ref, child) {
          final available =
              ref.watch(activeSyncBackendEnabledProvider).value ?? false;
          return Text(available ? 'Upload available' : 'Upload hidden');
        },
      );
      tester.view.physicalSize = const Size(1200, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(app(explorer));
      await tester.pumpAndSettle();
      expect(find.text('Upload hidden'), findsOneWidget);

      await tester.pumpWidget(app(const SettingsScreen()));
      await tester.pumpAndSettle();
      final context = tester.element(find.byType(SettingsScreen));
      final l10n = AppLocalizations.of(context)!;
      await tester.tap(find.text(l10n.settingsCategorySync));
      await tester.pumpAndSettle();
      await tester.tap(find.text(backend));
      await tester.pumpAndSettle();
      final save = find.widgetWithText(FilledButton, l10n.save);
      await tester.ensureVisible(save);
      await tester.pumpAndSettle();
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(backend == 'Git' ? git.saving : s3.saving, isTrue);

      await tester.pumpWidget(app(explorer));
      await tester.pumpAndSettle();
      expect(find.text('Upload hidden'), findsOneWidget);

      (backend == 'Git' ? git.finishSave : s3.finishSave).complete();
      await tester.pumpAndSettle();
      expect(find.text('Upload available'), findsOneWidget);
    });
  }
}
