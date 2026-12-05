import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/features/autotype/widgets/autotype_picker.dart';
import 'package:material_ui/material_ui.dart';

Future<void> openPicker(WidgetTester tester, List<int?> results) async {
  await tester.pumpWidget(
    MaterialApp(
      home: AutoTypePicker(
        title: 'AutoType',
        searchLabel: 'Search entries',
        noResultsLabel: 'No results',
        cancelLabel: 'Cancel',
        hotkey: 'Ctrl+Alt+A',
        entries: const [
          (title: '其他', username: 'another'),
          (title: '飞鸟云', username: 'account-one'),
          (title: '飞鸟备份', username: 'account-two'),
        ],
        onFinish: results.add,
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the reusable picker clears each session before the next one', (
    tester,
  ) async {
    const channel = MethodChannel('keestone/autotype_picker');
    const codec = StandardMethodCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return null;
    });
    addTearDown(() {
      channel.setMethodCallHandler(null);
      messenger.setMockMethodCallHandler(channel, null);
    });

    Future<void> send(String method, Object arguments) async {
      final reply = Completer<ByteData?>();
      await messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(MethodCall(method, arguments)),
        reply.complete,
      );
      codec.decodeEnvelope((await reply.future)!);
    }

    unawaited(runAutoTypePicker());
    await tester.pumpAndSettle();
    expect(calls.single.method, 'ready');

    Map<String, Object> data(String title, bool dark) => {
      'seed': 'slate',
      'fontLanguage': 'en',
      'locale': 'en',
      'dark': dark,
      'title': 'AutoType',
      'search': 'Search entries',
      'noResults': 'No results',
      'cancel': 'Cancel',
      'hotkey': 'Ctrl+Alt+A',
      'entries': [
        [title, 'username'],
      ],
    };

    final first = send('present', [1, data('First session', false)]);
    await tester.pumpAndSettle();
    await first;
    expect(find.text('First session'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'old query');

    final clear = send('clear', 1);
    await tester.pumpAndSettle();
    await clear;
    expect(find.byType(AutoTypePicker), findsNothing);
    expect(calls.last.method, 'cleared');
    expect(calls.last.arguments, 1);

    final second = send('present', [2, data('Second session', true)]);
    await tester.pumpAndSettle();
    await second;
    expect(find.text('First session'), findsNothing);
    expect(find.text('old query'), findsNothing);
    expect(find.text('Second session'), findsOneWidget);
    expect(
      Theme.of(tester.element(find.byType(AutoTypePicker))).brightness,
      Brightness.dark,
    );
    await tester.tap(find.text('Second session'));
    expect(calls.last.method, 'finish');
    expect(calls.last.arguments, [2, 0]);
  });

  testWidgets('filters by username and returns the original row index', (
    tester,
  ) async {
    final results = <int?>[];
    await openPicker(tester, results);
    await tester.enterText(find.byType(TextField), '  ACCOUNT-TWO ');
    await tester.pumpAndSettle();
    expect(find.text('飞鸟云'), findsNothing);
    expect(find.text('account-two'), findsOneWidget);
    await tester.tap(find.text('飞鸟备份'));
    expect(results, [2]);
  });

  testWidgets('moves the selected candidate and confirms on Enter release', (
    tester,
  ) async {
    final results = <int?>[];
    await openPicker(tester, results);
    await tester.enterText(find.byType(TextField), '飞鸟');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    expect(results, isEmpty);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    expect(results, [2]);
  });

  testWidgets('empty results cannot be confirmed and Escape cancels', (
    tester,
  ) async {
    final results = <int?>[];
    await openPicker(tester, results);
    await tester.enterText(find.byType(TextField), 'unmatched');
    await tester.pumpAndSettle();
    expect(find.text('No results'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(results, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(results, [null]);
  });

  testWidgets('Cancel closes without choosing the highlighted row', (
    tester,
  ) async {
    final results = <int?>[];
    await openPicker(tester, results);
    await tester.tap(find.text('Cancel'));
    expect(results, [null]);
  });

  testWidgets('the close button keeps a small inset at the upper right', (
    tester,
  ) async {
    final results = <int?>[];
    await openPicker(tester, results);
    final close = find.byTooltip('Close');
    final window = tester.getRect(find.byType(Scaffold));
    final button = tester.getRect(close);
    expect(window.right - button.right, 6);
    expect(button.top - window.top, 4);
    expect(tester.getRect(find.byType(TextField)).top - window.top, 52);
    await tester.tap(close);
    expect(results, [null]);
  });

  testWidgets('Enter used to commit composing text does not pick a row', (
    tester,
  ) async {
    final results = <int?>[];
    await openPicker(tester, results);
    const text = '飞鸟';
    const committed = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    tester.testTextInput.updateEditingValue(
      committed.copyWith(composing: const TextRange(start: 0, end: 2)),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    tester.testTextInput.updateEditingValue(committed);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    expect(results, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(results, [1]);
  });
}
