import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/core/theme/app_theme.dart';
import 'package:keestone/features/about/app_update_service.dart';
import 'package:keestone/features/about/screens/about_screen.dart';
import 'package:keestone/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pub_semver/pub_semver.dart';

void main() {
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
