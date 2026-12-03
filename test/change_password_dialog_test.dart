import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/core/theme/app_theme.dart';
import 'package:keestone/core/widgets/change_password_dialog.dart';
import 'package:keestone/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  testWidgets('keeps password dialog actions accessible above the keyboard', (
    tester,
  ) async {
    const screenHeight = 780.0;
    const keyboardHeight = 322.0;
    const locale = Locale('zh');
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, screenHeight);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetViewInsets);

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          locale: locale,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            ...GlobalMaterialLocalizations.delegates,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          theme: AppTheme.dark(locale: locale),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showChangePasswordDialog(context),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    tester.view.viewInsets = const FakeViewPadding(bottom: keyboardHeight);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    final confirm = find.widgetWithText(FilledButton, '确定');
    final cancel = find.widgetWithText(TextButton, '取消');
    expect(confirm.hitTestable(), findsOneWidget);
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('请输入当前密码'), findsOneWidget);

    final formViewport = find.byType(SingleChildScrollView);
    final formBottom = tester.getRect(formViewport).bottom;
    for (final action in [confirm, cancel]) {
      final bounds = tester.getRect(action);
      expect(bounds.top, greaterThanOrEqualTo(formBottom));
      expect(bounds.bottom, lessThanOrEqualTo(screenHeight - keyboardHeight));
      expect(action.hitTestable(), findsOneWidget);
    }

    final keyFile = find.text('选择密钥文件（可选）');
    await tester.ensureVisible(keyFile);
    await tester.pumpAndSettle();
    expect(keyFile.hitTestable(), findsOneWidget);

    await tester.tap(cancel);
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });
}
