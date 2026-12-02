import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/core/utils/secure_storage_helper.dart';
import 'package:keestone/core/utils/secure_store.dart';
import 'package:keestone/features/autofill/providers/autofill_provider.dart';
import 'package:keestone/features/autofill/services/autofill_snapshot_service.dart';
import 'package:keestone/features/database/data/database_service.dart';
import 'package:keestone/features/database/providers/database_provider.dart';

class _DelayedAutofillPreference extends PluginSecureStore {
  final result = Completer<String?>();

  @override
  Future<String?> read({required String key}) => result.future;
}

class _RecordingSnapshots extends AutofillSnapshotService {
  final operations = <String>[];
  final writeStarted = Completer<void>();
  Completer<void>? finishWrite;

  @override
  Future<void> writeFor(DatabaseService service) async {
    expect(service.isOpen, isTrue);
    if (!writeStarted.isCompleted) writeStarted.complete();
    await finishWrite?.future;
    operations.add('write');
  }

  @override
  Future<void> delete({String reason = 'disabled'}) async {
    operations.add('delete:$reason');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String path;
  late _DelayedAutofillPreference preference;
  late _RecordingSnapshots snapshots;
  late ProviderContainer container;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({'backup_auto_enabled': 'false'});
    final directory = await Directory.systemTemp.createTemp('autofill_vault_');
    addTearDown(() => directory.delete(recursive: true));
    path = '${directory.path}/vault.kdbx';
    final seed = DatabaseService();
    await seed.createDatabase('Test vault', 'test-password', path);
    seed.close();

    preference = _DelayedAutofillPreference();
    snapshots = _RecordingSnapshots();
    container = ProviderContainer(
      overrides: [
        autofillEnabledProvider.overrideWith(
          (ref) => AutofillEnabledNotifier(SecureStorageHelper(preference)),
        ),
        autofillSnapshotServiceProvider.overrideWithValue(snapshots),
      ],
    );
    addTearDown(() async {
      if (!preference.result.isCompleted) preference.result.complete(null);
      await Future<void>.delayed(Duration.zero);
      container.dispose();
    });
  });

  test('writes snapshot when preference loads after unlock', () async {
    final database = container.read(databaseProvider.notifier);
    await database.openFile(path, 'test-password');
    expect(container.read(databaseProvider).requireValue, isNotNull);
    expect(snapshots.operations, isEmpty);

    preference.result.complete('true');
    await snapshots.writeStarted.future.timeout(const Duration(seconds: 2));
    await database.close();
    expect(snapshots.operations, ['write', 'delete:close']);
  });

  test('skips snapshot when vault locks before preference loads', () async {
    final database = container.read(databaseProvider.notifier);
    await database.openFile(path, 'test-password');
    await database.lock();
    preference.result.complete('true');
    await Future<void>.delayed(Duration.zero);

    expect(container.read(autofillEnabledProvider), isTrue);
    expect(snapshots.operations, ['delete:lock']);
  });

  test('cleans up a snapshot write already in flight', () async {
    final database = container.read(databaseProvider.notifier);
    snapshots.finishWrite = Completer<void>();
    await database.openFile(path, 'test-password');
    preference.result.complete('true');
    await snapshots.writeStarted.future.timeout(const Duration(seconds: 2));

    final locked = database.lock();
    expect(container.read(databaseProvider).requireValue, isNull);
    expect(snapshots.operations, isEmpty);
    snapshots.finishWrite!.complete();
    await locked;
    expect(snapshots.operations, ['write', 'delete:lock']);
  });

  test(
    'waits for snapshot publication before reporting a fill is ready',
    () async {
      final database = container.read(databaseProvider.notifier);
      snapshots.finishWrite = Completer<void>();
      await database.openFile(path, 'test-password');
      preference.result.complete('true');
      await snapshots.writeStarted.future;

      var returned = false;
      final prepared = database.prepareAutofillSnapshot().then((ready) {
        returned = true;
        return ready;
      });
      await Future<void>.delayed(Duration.zero);
      expect(returned, isFalse);
      snapshots.finishWrite!.complete();
      expect(await prepared, isTrue);
      expect(snapshots.operations, ['write', 'write']);
    },
  );

  test('cancels pending fill if the vault locks while publishing', () async {
    final database = container.read(databaseProvider.notifier);
    snapshots.finishWrite = Completer<void>();
    await database.openFile(path, 'test-password');
    preference.result.complete('true');
    await snapshots.writeStarted.future;

    final prepared = database.prepareAutofillSnapshot();
    final locked = database.lock();
    snapshots.finishWrite!.complete();
    expect(await prepared, isFalse);
    await locked;
    expect(snapshots.operations, ['write', 'delete:lock']);
  });

  test('honors disabling autofill during preference loading', () async {
    final database = container.read(databaseProvider.notifier);
    await database.openFile(path, 'test-password');

    final update = container
        .read(autofillEnabledProvider.notifier)
        .setEnabled(false);
    preference.result.complete('true');
    await update;
    await database.close();

    expect(container.read(autofillEnabledProvider), isFalse);
    expect(snapshots.operations, ['delete:close']);
  });
}
