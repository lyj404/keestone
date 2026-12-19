import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:keestone/core/theme/app_theme.dart';
import 'package:keestone/features/about/app_update_service.dart';
import 'package:keestone/features/about/screens/about_screen.dart';
import 'package:keestone/features/settings/screens/settings_screen.dart';
import 'package:keestone/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pub_semver/pub_semver.dart';

void main() {
  testWidgets(
    'desktop Settings shows About in the sidebar and compact layout',
    (tester) async {
      const locale = Locale('zh');
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 700);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const SettingsScreen()),
          GoRoute(path: '/about', builder: (_, _) => const AboutScreen()),
        ],
      );
      addTearDown(router.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [appUpdateProvider.overrideWith((_) async => null)],
          child: MaterialApp.router(
            routerConfig: router,
            locale: locale,
            localizationsDelegates: const [
              AppLocalizations.delegate,
              ...GlobalMaterialLocalizations.delegates,
            ],
            supportedLocales: AppLocalizations.supportedLocales,
            theme: AppTheme.dark(locale: locale)
                .copyWith(platform: TargetPlatform.windows),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final about = find.text('关于');
      final aboutContent = find.byType(AboutScreen);
      expect(about.hitTestable(), findsOneWidget);
      expect(find.widgetWithText(ListTile, '关于'), findsNothing);
      expect(aboutContent, findsNothing);

      await tester.tap(about);
      await tester.pumpAndSettle();
      expect(aboutContent.hitTestable(), findsOneWidget);
      expect(find.text('设置').hitTestable(), findsOneWidget);
      expect(
        tester.getTopLeft(aboutContent).dx,
        greaterThan(tester.getTopRight(about).dx),
      );

      await tester.tap(find.text('常规'));
      await tester.pumpAndSettle();
      expect(aboutContent.hitTestable(), findsNothing);

      tester.view.physicalSize = const Size(650, 700);
      await tester.pumpAndSettle();
      final compactLink = find.widgetWithText(ListTile, '关于');
      await tester.ensureVisible(compactLink);
      await tester.tap(compactLink);
      await tester.pumpAndSettle();
      expect(aboutContent.hitTestable(), findsOneWidget);
      expect(tester.widget<AboutScreen>(aboutContent).embedded, isFalse);
    },
  );

  testWidgets('replaces the download action with progress and install status', (
    tester,
  ) async {
    const locale = Locale('zh');
    final service = _UpdateService();
    final nextUpdate = Completer<AppUpdate>();
    var checks = 0;
    addTearDown(service.dispose);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 600);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          installedVersionProvider.overrideWith(
            (ref) async => (version: Version(1, 0, 6), build: '27'),
          ),
          appUpdateServiceProvider.overrideWithValue(service),
          appUpdateProvider.overrideWith(
            (ref) async => ++checks == 1
                ? const AppUpdate('v1.0.7', installer: 'installer')
                : nextUpdate.future,
          ),
        ],
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.dark(locale: locale),
          home: const AboutScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final download = find.text('下载更新');
    final check = find.widgetWithText(TextButton, '检查更新');
    final progress = find.byType(LinearProgressIndicator);
    final appName = find.text('KeeStone');
    final update = find.text('KeeStone 1.0.7 可用');
    expect(
      tester.getTopLeft(update).dx,
      greaterThan(tester.getTopRight(appName).dx),
    );
    expect(find.text('Apache License 2.0').hitTestable(), findsOneWidget);

    tester.view.physicalSize = const Size(360, 700);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(update).dy,
      greaterThan(tester.getBottomLeft(appName).dy),
    );
    expect(find.text('查看 GitHub 发布页'), findsOneWidget);
    expect(tester.widget<TextButton>(check).onPressed, isNotNull);
    await tester.tap(download);
    await tester.pump();

    expect(download, findsNothing);
    expect(tester.widget<TextButton>(check).onPressed, isNull);
    expect(find.text('正在下载更新…'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(progress).value, isNull);

    service.reportProgress(50, 100);
    await tester.pump();
    expect(find.text('50%'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(progress).value, 0.5);

    service.reportProgress(100, 100);
    await tester.pump();
    expect(find.text('正在校验下载…'), findsOneWidget);

    service.downloadVerified.complete();
    await tester.pumpAndSettle();
    expect(find.text('下载已校验，可以安装'), findsOneWidget);
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(progress, findsNothing);

    final install = find.widgetWithText(FilledButton, '打开安装程序');
    final cancel = find.widgetWithText(TextButton, '取消');
    final installBounds = tester.getRect(install);
    final cancelBounds = tester.getRect(cancel);
    expect(installBounds.height, greaterThanOrEqualTo(48));
    expect(installBounds.left, cancelBounds.left);
    expect(installBounds.right, cancelBounds.right);
    expect(installBounds.bottom, lessThan(cancelBounds.top));

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(download, findsOneWidget);

    await tester.ensureVisible(check);
    await tester.tap(check);
    await tester.pump();
    expect(tester.widget<TextButton>(check).onPressed, isNull);
    nextUpdate.complete(const AppUpdate('v1.0.8', installer: 'installer'));
    await tester.pumpAndSettle();
    expect(find.text('KeeStone 1.0.8 可用'), findsOneWidget);
    expect(tester.widget<TextButton>(check).onPressed, isNotNull);
    expect(tester.takeException(), isNull);
  });
}

class _UpdateService extends AppUpdateService {
  final downloadVerified = Completer<void>();
  late void Function(int received, int total) reportProgress;

  @override
  Future<InstallResult> install(
    AppUpdate update, {
    required void Function(int received, int total) onProgress,
    required Future<bool> Function() confirmInstall,
  }) async {
    reportProgress = onProgress;
    await downloadVerified.future;
    await confirmInstall();
    return InstallResult.cancelled;
  }
}
