import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/features/autofill/services/autofill_method_handler.dart';
import 'package:keestone/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  Future<void> openPicker(
    WidgetTester tester, {
    String? packageName,
    required void Function(AutofillEntrySelection?) selected,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        supportedLocales: AppLocalizations.supportedLocales,
        localizationsDelegates: const [
          AppLocalizations.delegate,
          ...GlobalMaterialLocalizations.delegates,
        ],
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              child: const Text('Open'),
              onPressed: () async => selected(
                await showDialog<AutofillEntrySelection>(
                  context: context,
                  builder: (_) => AutofillEntryPicker(
                    target: 'Example target',
                    associationPackage: packageName,
                    entries: const [
                      (
                        uuid: 'test-entry',
                        title: 'Account',
                        username: 'example-user',
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets(
    'remembering an app defaults off and requires an explicit choice',
    (tester) async {
      AutofillEntrySelection? selection;
      await openPicker(
        tester,
        packageName: 'com.example.app',
        selected: (value) => selection = value,
      );
      expect(
        tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value,
        isFalse,
      );
      await tester.tap(find.text('Account'));
      await tester.pumpAndSettle();
      expect(selection, (uuid: 'test-entry', rememberApp: false));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remember this app'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Account'));
      await tester.pumpAndSettle();
      expect(selection, (uuid: 'test-entry', rememberApp: true));
    },
  );

  testWidgets('website selection offers only a one-time fill', (tester) async {
    AutofillEntrySelection? selection;
    await openPicker(tester, selected: (value) => selection = value);
    expect(find.byType(CheckboxListTile), findsNothing);
    await tester.tap(find.text('Account'));
    await tester.pumpAndSettle();
    expect(selection, (uuid: 'test-entry', rememberApp: false));
  });
}
