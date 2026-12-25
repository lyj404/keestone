import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kpasslib/kpasslib.dart';
import 'package:keestone/core/providers/biometric_provider.dart';
import 'package:keestone/core/router/app_router.dart';
import 'package:keestone/features/about/app_update_service.dart';
import 'package:keestone/features/backup/providers/backup_provider.dart';
import 'package:keestone/features/database/data/database_service.dart';
import 'package:keestone/features/database/providers/database_provider.dart';
import 'package:keestone/features/settings/providers/settings_provider.dart';
import 'package:keestone/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

class _OpenDatabaseNotifier extends DatabaseNotifier {
  _OpenDatabaseNotifier(super.ref, KdbxDatabase db) {
    state = AsyncData(db);
  }

  @override
  Future<void> preloadFile(String filePath) async {}
}

void main() {
  const keyboard = FakeViewPadding(bottom: 280);
  late Directory directory;
  late DatabaseService service;
  late String entryQuery;

  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('keestone_ime_');
    service = DatabaseService();
    final db = await service.createDatabase(
      'Fixture',
      'test-password',
      '${directory.path}/fixture.kdbx',
    );
    final group = service.createGroup(db.root, 'Accounts');
    final entry = service.createEntry(group);
    entry.fields['Title'] = KdbxTextField.fromText(text: 'Test account');
    entry.pushHistory();
    entryQuery =
        '?uuid=${Uri.encodeComponent(entry.uuid.string)}&groupPath=Accounts';
  });

  tearDownAll(() async {
    service.onDirtyChanged = null;
    service.close();
    await directory.delete(recursive: true);
  });

  final routes = [
    ('/welcome', () => '', false),
    ('/unlock', () => '?path=${Uri.encodeComponent(service.filePath!)}', true),
    ('/create', () => '', true),
    ('/entry/detail', () => entryQuery, false),
    ('/entry/edit', () => entryQuery, true),
    ('/entry/history', () => entryQuery, false),
    ('/group/edit', () => '?groupPath=Accounts', true),
    ('/search', () => '', true),
    ('/settings', () => '', false),
    ('/backup', () => '', false),
    ('/audit', () => '', false),
    ('/about', () => '', false),
  ];

  for (final (path, query, hasTextInput) in routes) {
    testWidgets('$path ignores a stale Android keyboard inset', (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(path == '/backup' ? 430 : 560, 850);
      addTearDown(tester.view.reset);
      final container = ProviderContainer(
        overrides: [
          databaseServiceProvider.overrideWithValue(service),
          databaseProvider.overrideWith(
            (ref) => _OpenDatabaseNotifier(ref, service.db!),
          ),
          biometricEnabledProvider.overrideWithValue(false),
          appUpdateProvider.overrideWith((_) async => null),
          backupListProvider.overrideWith((_) async => []),
          autoBackupEnabledProvider.overrideWith((_) async => true),
          backupRetentionProvider.overrideWith((_) async => 5),
          webDavConfigProvider.overrideWith((_) async => null),
        ],
      );
      addTearDown(container.dispose);
      final router = container.read(appRouterProvider)..go(path + query());
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(
            routerConfig: router,
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: Locale(path == '/settings' ? 'zh' : 'en'),
            theme: ThemeData(platform: TargetPlatform.android),
          ),
        ),
      );
      if (path == '/audit') {
        // Allow the audit isolate to finish outside the widget test's fake clock.
        await tester.runAsync(() async {
          for (var i = 0; i < 50; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump();
            if (find.byTooltip('Rescan').evaluate().isNotEmpty) return;
          }
        });
      }
      await tester.pumpAndSettle();

      double bodyBottom() {
        final scaffold = tester.widget<Scaffold>(find.byType(Scaffold));
        return tester.getBottomLeft(find.byWidget(scaffold.body!)).dy;
      }

      FocusManager.instance.primaryFocus?.unfocus();
      await tester.pumpAndSettle();
      final before = bodyBottom();
      tester.view.viewInsets = keyboard;
      await tester.pumpAndSettle();
      expect(bodyBottom(), before);

      if (hasTextInput) {
        final field = tester.widget<EditableText>(
          find.byType(EditableText).first,
        );
        field.focusNode.requestFocus();
        await tester.pumpAndSettle();
        expect(bodyBottom(), lessThan(before));
        field.focusNode.unfocus();
        await tester.pumpAndSettle();
        expect(bodyBottom(), before);
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
