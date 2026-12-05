import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kpasslib/kpasslib.dart';
import 'package:keestone/core/utils/secure_storage_helper.dart';
import 'package:keestone/core/utils/secure_store.dart';
import 'package:keestone/features/autotype/data/autotype_hotkey.dart';
import 'package:keestone/features/autotype/providers/autotype_provider.dart';
import 'package:keestone/features/autotype/services/autotype_native.dart';
import 'package:keestone/features/autotype/widgets/autotype_hotkey_dialog.dart';
import 'package:keestone/features/database/data/database_service.dart';
import 'package:keestone/features/database/providers/database_provider.dart';
import 'package:keestone/l10n/app_localizations.dart';
import 'package:material_ui/material_ui.dart';

class _PreferenceStore extends PluginSecureStore {
  final values = <String, String?>{};
  String? get value => values['autotype_enabled'];
  set value(String? value) => values['autotype_enabled'] = value;
  bool failWrite = false;

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String? value}) async {
    if (failWrite) throw StateError('fixture storage failure');
    values[key] = value;
  }

  @override
  Future<void> delete({required String key}) async {
    values.remove(key);
  }
}

class _Database extends DatabaseService {
  @override
  Future<Uint8List> save() async => Uint8List(0);
}

class _OpenDatabase extends DatabaseNotifier {
  _OpenDatabase(super.ref, KdbxDatabase db) {
    state = AsyncData(db);
  }

  void lockForTest() => state = const AsyncData(null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('keestone/autotype');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _PreferenceStore store;
  late List<MethodCall> calls;
  late Completer<void> ended;
  late Completer<String> reported;
  late bool ready;
  late int readinessChecks;
  late int checksBeforeReady;
  Object? Function(MethodCall)? handleAction;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final previousStore = defaultSecureStore;
    store = _PreferenceStore();
    defaultSecureStore = store;
    calls = [];
    ended = Completer<void>();
    reported = Completer<String>();
    ready = true;
    readinessChecks = 0;
    checksBeforeReady = 0;
    handleAction = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'setHotkey':
          return handleAction?.call(call) ?? true;
        case 'claimTarget':
          return true;
        case 'targetReady':
          readinessChecks++;
          return ready && readinessChecks > checksBeforeReady;
        case 'endSession':
          ended.complete();
          return null;
        default:
          return handleAction?.call(call);
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      defaultSecureStore = previousStore;
      debugDefaultTargetPlatformOverride = null;
    });
  });

  Future<void> hotkey(int id) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('hotkeyPressed', id)),
      null,
    );
  }

  List<String> inputMethods() => calls
      .map((call) => call.method)
      .where({'typeText', 'pressKey', 'clearField'}.contains)
      .toList();

  Future<(AutoTypeService, _OpenDatabase)> openFixture({
    void Function(DatabaseService, KdbxEntry)? configure,
  }) async {
    store.value = 'true';
    final database = _Database();
    final db = await database.createDatabase('Fixture', 'test', 'unused.kdbx');
    final entry = database.createEntry(db.root);
    entry.fields['UserName'] = KdbxTextField.fromText(text: 'fixture-user');
    entry.fields['Password'] = KdbxTextField.fromText(text: 'fixture-password');
    configure?.call(database, entry);
    final container = ProviderContainer(
      overrides: [
        databaseServiceProvider.overrideWithValue(database),
        databaseProvider.overrideWith((ref) => _OpenDatabase(ref, db)),
      ],
    );
    addTearDown(container.dispose);
    final notifier = container.read(databaseProvider.notifier) as _OpenDatabase;
    final service = container.read(autoTypeServiceProvider);
    service.pickEntry = (candidates, _) async => candidates.single;
    service.showError = (code) async => reported.complete(code);
    await service.initialize();
    return (service, notifier);
  }

  test('routes native picker activity separately from the hotkey', () async {
    var activityEvents = 0;
    final hotkeys = <int>[];
    final activity = AutoTypeNative.pickerActivity.listen((_) {
      activityEvents++;
    });
    final shortcuts = AutoTypeNative.hotkeyPressed.listen(hotkeys.add);
    addTearDown(activity.cancel);
    addTearDown(shortcuts.cancel);

    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('pickerActivity')),
      null,
    );
    await hotkey(7);
    expect(activityEvents, 1);
    expect(hotkeys, [7]);
  });

  test('restores both saved switch values after a fresh start', () async {
    final first = ProviderContainer();
    addTearDown(first.dispose);
    final service = first.read(autoTypeServiceProvider);
    await service.initialize();
    expect(first.read(autoTypeStatusProvider).enabled, isFalse);
    await service.setEnabled(true);
    expect(store.value, 'true');

    final second = ProviderContainer();
    addTearDown(second.dispose);
    final restarted = second.read(autoTypeServiceProvider);
    await restarted.initialize();
    expect(second.read(autoTypeStatusProvider).enabled, isTrue);
    expect(second.read(autoTypeStatusProvider).hotkeyRegistered, isTrue);
    await restarted.setEnabled(false);
    expect(store.value, 'false');
    expect(calls.last.method, 'setHotkey');
    expect(calls.last.arguments, isNull);

    final third = ProviderContainer();
    addTearDown(third.dispose);
    await third.read(autoTypeServiceProvider).initialize();
    expect(third.read(autoTypeStatusProvider).enabled, isFalse);
    expect(third.read(autoTypeStatusProvider).hotkeyRegistered, isFalse);
  });

  test('paused macOS AutoType preserves the saved preferences', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    store.value = 'true';
    const savedHotkey = '["K",3,"K"]';
    store.values['autotype_hotkey'] = savedHotkey;
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final service = container.read(autoTypeServiceProvider);

    await service.initialize();
    await service.setEnabled(false);
    expect(await service.setHotkey(AutoTypeHotkey.standard), isFalse);

    expect(service.status.enabled, isFalse);
    expect(service.status.hotkeyRegistered, isFalse);
    expect(store.value, 'true');
    expect(store.values['autotype_hotkey'], savedHotkey);
    expect(calls, isEmpty);
  });

  test('persists a changed shortcut and registers it after restart', () async {
    final (service, _) = await openFixture();
    final custom = AutoTypeHotkey.decode('["F8",5,null]');
    expect(await service.setHotkey(custom), isTrue);
    expect(service.status.hotkey.label, 'Ctrl+Shift+F8');
    expect(calls.last.arguments, ['F8', 5]);
    final restarted = ProviderContainer();
    addTearDown(restarted.dispose);
    await restarted.read(autoTypeServiceProvider).initialize();
    expect(calls.last.arguments, ['F8', 5]);
  });

  test('a conflicting shortcut leaves the original registered', () async {
    final (service, _) = await openFixture();
    handleAction = (call) => call.method == 'setHotkey' ? false : null;
    expect(
      await service.setHotkey(AutoTypeHotkey.decode('["F8",5,null]')),
      isFalse,
    );
    expect(service.status.hotkey.label, 'Ctrl+Alt+A');
    expect(service.status.hotkeyRegistered, isTrue);
    expect(store.values['autotype_hotkey'], isNull);
  });

  test('a failed shortcut save rolls back the native registration', () async {
    final (service, _) = await openFixture();
    store.failWrite = true;
    await expectLater(
      service.setHotkey(AutoTypeHotkey.decode('["F8",5,null]')),
      throwsA(isA<SecureStorageWriteException>()),
    );
    expect(calls.map((call) => call.arguments), [
      ['A', 3],
      ['F8', 5],
      ['A', 3],
    ]);
    expect(service.status.hotkey.label, 'Ctrl+Alt+A');
    expect(service.status.hotkeyRegistered, isTrue);
  });

  testWidgets(
    'records a shortcut from the keyboard and saves on confirmation',
    (tester) async {
      debugDefaultTargetPlatformOverride = null;
      AutoTypeHotkey? selected;
      await tester.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async => selected = await showAutoTypeHotkeyDialog(
                context,
                AutoTypeHotkey.standard,
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyK);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.text('Ctrl+Alt+K'), findsOneWidget);
      expect(selected, isNull);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(selected?.nativeArguments, ['K', 3]);
    },
  );

  test(
    'a failed save preserves the current switch and listener status',
    () async {
      store.value = 'true';
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final service = container.read(autoTypeServiceProvider);
      await service.initialize();
      store.failWrite = true;
      await expectLater(
        service.setEnabled(false),
        throwsA(isA<SecureStorageWriteException>()),
      );
      final status = container.read(autoTypeStatusProvider);
      expect(status.enabled, isTrue);
      expect(status.hotkeyRegistered, isTrue);
      expect(status.updating, isFalse);
      expect(store.value, 'true');
    },
  );

  test('waits for target readiness and ignores repeated hotkeys', () async {
    final (service, _) = await openFixture();
    checksBeforeReady = 1;
    final opened = Completer<List<KdbxEntry>>();
    final picked = Completer<KdbxEntry?>();
    service.pickEntry = (candidates, _) {
      opened.complete(candidates);
      return picked.future;
    };
    await hotkey(7);
    final candidates = await opened.future;
    await hotkey(8);
    picked.complete(candidates.single);
    await ended.future;
    expect(calls.map((call) => call.method), [
      'setHotkey',
      'claimTarget',
      'restoreTarget',
      'targetReady',
      'targetReady',
      'typeText',
      'pressKey',
      'typeText',
      'pressKey',
      'endSession',
    ]);
    expect(calls[1].arguments, 7);
    expect(calls.skip(5).take(4).map((call) => call.arguments), [
      'fixture-user',
      'tab',
      'fixture-password',
      'enter',
    ]);
  });

  test(
    'cancelling restores focus and clears the session without typing',
    () async {
      final (service, _) = await openFixture();
      service.pickEntry = (_, _) async => null;
      await hotkey(1);
      await ended.future;
      expect(calls.map((call) => call.method), [
        'setHotkey',
        'claimTarget',
        'restoreTarget',
        'endSession',
      ]);
    },
  );

  test(
    'locking the vault while the picker is open discards its choice',
    () async {
      final (service, database) = await openFixture();
      final opened = Completer<KdbxEntry>();
      final picked = Completer<KdbxEntry?>();
      service.pickEntry = (entries, _) {
        opened.complete(entries.single);
        return picked.future;
      };
      await hotkey(1);
      final candidate = await opened.future;
      database.lockForTest();
      picked.complete(candidate);
      await ended.future;
      expect(inputMethods(), isEmpty);
      expect(reported.isCompleted, isFalse);
    },
  );

  test(
    'excludes recycled and nested entries, and includes restored entries',
    () async {
      late KdbxEntry active;
      late KdbxEntry restored;
      final (service, _) = await openFixture(
        configure: (database, entry) {
          active = entry;
          final root = database.db!.root;
          database.deleteItem(database.createEntry(root));
          final bin = database.db!.recycleBin!;
          final nested = database.createGroup(bin, 'Nested');
          database.createEntry(nested);
          restored = database.createEntry(root);
          database.deleteItem(restored);
          expect(database.restoreItem(restored), isTrue);
        },
      );
      final opened = Completer<List<KdbxEntry>>();
      service.pickEntry = (entries, _) async {
        opened.complete(entries);
        return null;
      };
      await hotkey(1);
      await ended.future;
      expect(await opened.future, unorderedEquals([active, restored]));
    },
  );

  test(
    'recycling a selected entry while the picker is open prevents typing',
    () async {
      late DatabaseService database;
      final (service, _) = await openFixture(
        configure: (current, _) {
          database = current;
        },
      );
      service.pickEntry = (entries, _) async {
        final entry = entries.single;
        database.deleteItem(entry);
        return entry;
      };
      await hotkey(1);
      await ended.future;
      expect(inputMethods(), isEmpty);
    },
  );

  test('skips the picker when all entries are recycled', () async {
    final (service, _) = await openFixture(
      configure: (database, entry) {
        database.deleteItem(entry);
      },
    );
    service.pickEntry = (_, _) async {
      fail('The picker should not open without active entries');
    };
    await hotkey(1);
    await Future<void>.delayed(Duration.zero);
    expect(calls.map((call) => call.method), ['setHotkey']);
  });

  test('a target that never regains focus receives no input', () async {
    await openFixture();
    ready = false;
    await hotkey(1);
    expect(await reported.future, 'target_unavailable');
    expect(ended.isCompleted, isTrue);
    expect(inputMethods(), isEmpty);
  });

  test(
    'locking the vault after the username stops before tab and password',
    () async {
      final (_, database) = await openFixture();
      handleAction = (call) {
        if (call.method == 'typeText') database.lockForTest();
        return null;
      };
      await hotkey(1);
      await ended.future;
      expect(inputMethods(), ['typeText']);
      expect(reported.isCompleted, isFalse);
    },
  );

  test('rejecting a native action stops all remaining actions', () async {
    await openFixture();
    handleAction = (call) {
      if (call.method == 'pressKey') {
        throw PlatformException(code: 'target_unavailable');
      }
      return null;
    };
    await hotkey(1);
    expect(await reported.future, 'target_unavailable');
    expect(ended.isCompleted, isTrue);
    expect(inputMethods(), ['typeText', 'pressKey']);
  });
}
