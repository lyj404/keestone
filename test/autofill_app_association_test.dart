import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kpasslib/kpasslib.dart';
import 'package:keestone/features/autofill/services/autofill_app_association.dart';
import 'package:keestone/features/autofill/services/autofill_snapshot_service.dart';
import 'package:keestone/features/database/data/database_service.dart';
import 'package:keestone/features/database/providers/database_provider.dart';
import 'package:keestone/features/settings/data/webdav_config.dart';
import 'package:keestone/features/sync/data/sync_service.dart';
import 'package:keestone/features/sync/providers/sync_provider.dart';

class _ControlledDatabase extends DatabaseService {
  bool failSave = false;
  Completer<void>? pauseSave;
  Completer<void>? saveStarted;
  final savedPackages = <List<String>>[];

  @override
  Future<Uint8List> save() async {
    final pause = pauseSave;
    pauseSave = null;
    final started = saveStarted;
    saveStarted = null;
    started?.complete();
    await pause?.future;
    if (failSave) throw const FileSystemException('test save failure');
    final bytes = await super.save();
    savedPackages.add(
      AutofillSnapshotService.buildSnapshot(
        this,
        includeAndroidAssociations: true,
      ).entries.expand((entry) => entry.packageIds).toList(),
    );
    return bytes;
  }
}

class _FailingSync extends SyncService {
  @override
  Future<void> ensureRemoteDirectory(WebDavConfig config) async {}

  @override
  Future<RemoteFileInfo> uploadDatabase(
    WebDavConfig config,
    Uint8List bytes, {
    RemoteFileInfo? expected,
    bool force = false,
  }) async => throw const SocketException('test sync failure');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late String path;
  late _ControlledDatabase service;
  late ProviderContainer container;
  late DatabaseNotifier notifier;
  late KdbxDatabase database;
  late KdbxEntry entry;
  var requestActive = true;

  Future<AutofillAssociationResult> remember({
    bool enabled = true,
    String? packageName = 'com.example.app',
  }) => AutofillAppAssociation.remember(
    remember: enabled,
    packageName: packageName,
    entryUuid: entry.uuid.string,
    service: service,
    database: database,
    isCurrent: () =>
        requestActive &&
        identical(container.read(databaseProvider).asData?.value, database),
    save: (mutate, committed) => notifier.saveWithLocalCommit(
      database: database,
      mutate: mutate,
      onLocalCommitted: committed,
    ),
  );

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({'backup_auto_enabled': 'false'});
    directory = await Directory.systemTemp.createTemp('autofill_association_');
    path = '${directory.path}/vault.kdbx';
    final seed = DatabaseService();
    await seed.createDatabase('Test vault', 'test-password', path);
    seed.close();
    service = _ControlledDatabase();
    container = ProviderContainer(
      overrides: [
        databaseServiceProvider.overrideWithValue(service),
        autofillSnapshotServiceProvider.overrideWithValue(null),
        syncServiceProvider.overrideWithValue(_FailingSync()),
      ],
    );
    notifier = container.read(databaseProvider.notifier);
    await notifier.openFile(path, 'test-password');
    database = service.db!;
    entry = service.createEntry(database.root);
    entry.fields['Title'] = KdbxTextField.fromText(text: 'Example');
    entry.fields['UserName'] = KdbxTextField.fromText(text: 'example-user');
    entry.fields['URL'] = KdbxTextField.fromText(
      text: 'https://example.com; https://example.net',
    );
    await notifier.save();
    service.savedPackages.clear();
    requestActive = true;
  });

  tearDown(() async {
    service.close();
    await Future<void>.delayed(Duration.zero);
    container.dispose();
    FlutterSecureStorage.setMockInitialValues({});
    await directory.delete(recursive: true);
  });

  test('only an explicit choice changes the entry', () async {
    final history = List.of(entry.history);
    expect(await remember(enabled: false), AutofillAssociationResult.skipped);
    expect(entry.fields.containsKey('AndroidApp'), isFalse);
    expect(entry.history, history);
    expect(service.isDirty, isFalse);
    expect(service.savedPackages, isEmpty);
  });

  test('preserves websites and existing associations, is idempotent, and survives reopen', () async {
    entry.fields['AndroidApp'] = KdbxTextField.fromText(
      text: 'com.example.other',
    );
    final originalUrl = entry.fields['URL'];
    expect(await remember(), AutofillAssociationResult.saved);
    expect(entry.fields['URL'], same(originalUrl));
    expect(entry.fields['AndroidApp']?.text, 'com.example.other');
    expect(entry.fields['AndroidApp_1']?.text, 'com.example.app');
    final historyCount = entry.history.length;
    expect(await remember(), AutofillAssociationResult.unchanged);
    expect(entry.history.length, historyCount);
    expect(service.savedPackages, hasLength(1));
    final reopened = DatabaseService();
    await reopened.openFile(path, 'test-password');
    final snapshot = AutofillSnapshotService.buildSnapshot(
      reopened,
      includeAndroidAssociations: true,
    ).entries.single;
    expect(
      snapshot.packageIds,
      containsAll(['com.example.other', 'com.example.app']),
    );
    expect(snapshot.domains, ['example.com', 'example.net']);
    reopened.close();
  });

  test('rejects invalid packages without a save', () async {
    for (final package in [
      null,
      '',
      'androidapp://com.example.app',
      'com..app',
      'com.example.app\n',
    ]) {
      expect(
        await remember(packageName: package),
        AutofillAssociationResult.failed,
      );
    }
    expect(service.savedPackages, isEmpty);
    expect(entry.fields.containsKey('AndroidApp'), isFalse);
  });

  test('does not weaken existing signature constraints', () async {
    final signature = List.filled(64, 'A').join();
    entry.fields['AndroidApp_2'] = KdbxTextField.fromText(
      text: 'com.example.app',
    );
    entry.fields['AndroidApp Signature_2'] = KdbxTextField.fromText(
      text: signature,
    );
    expect(await remember(), AutofillAssociationResult.unchanged);
    final snapshot = AutofillSnapshotService.buildSnapshot(
      service,
      includeAndroidAssociations: true,
    ).entries.single;
    expect(snapshot.packageIds, isNot(contains('com.example.app')));
    expect(snapshot.toJson()['packageSignatures'], {
      'com.example.app': [signature],
    });
    expect(entry.fields.containsKey('AndroidApp'), isFalse);
    expect(service.savedPackages, isEmpty);
  });

  test('local save failure removes only the attempted association and restores timestamps', () async {
    final modified = entry.times.modification;
    final accessed = entry.times.access;
    final history = List.of(entry.history);
    service.failSave = true;
    expect(await remember(), AutofillAssociationResult.failed);
    expect(entry.fields.containsKey('AndroidApp'), isFalse);
    expect(entry.times.modification, same(modified));
    expect(entry.times.access, same(accessed));
    expect(entry.history, history);
    expect(service.isDirty, isTrue);
    final reopened = DatabaseService();
    await reopened.openFile(path, 'test-password');
    expect(
      reopened.allEntries.single.fields.containsKey('AndroidApp'),
      isFalse,
    );
    reopened.close();
  });

  test(
    'waits for an earlier save and commits the association in a new round',
    () async {
      final release = Completer<void>();
      final started = Completer<void>();
      service.pauseSave = release;
      service.saveStarted = started;
      final previous = notifier.save();
      await started.future;
      final association = remember();
      await Future<void>.delayed(Duration.zero);
      expect(entry.fields.containsKey('AndroidApp'), isFalse);
      release.complete();
      await previous;
      expect(await association, AutofillAssociationResult.saved);
      expect(service.savedPackages, [
        <String>[],
        ['com.example.app'],
      ]);
    },
  );

  test(
    'request cancellation while waiting does not modify the entry',
    () async {
      final release = Completer<void>();
      service.pauseSave = release;
      final previous = notifier.save();
      final association = remember();
      requestActive = false;
      release.complete();
      await previous;
      expect(await association, AutofillAssociationResult.unavailable);
      expect(entry.fields.containsKey('AndroidApp'), isFalse);
      expect(service.savedPackages, hasLength(1));
    },
  );

  test(
    'locking while waiting does not write the association into another session',
    () async {
      final release = Completer<void>();
      service.pauseSave = release;
      final previous = notifier.save();
      final association = remember();
      final locked = notifier.lock();
      release.complete();
      await previous;
      await locked;
      expect(await association, AutofillAssociationResult.unavailable);
      await notifier.openFile(path, 'test-password');
      expect(
        service.allEntries.single.fields.containsKey('AndroidApp'),
        isFalse,
      );
    },
  );

  test('rollback preserves edits and history added while saving', () async {
    final release = Completer<void>();
    final started = Completer<void>();
    service.pauseSave = release;
    service.saveStarted = started;
    service.failSave = true;
    final association = remember();
    await started.future;
    entry.pushHistory();
    final concurrentHistory = entry.history.last;
    entry.fields['Notes'] = KdbxTextField.fromText(text: 'Concurrent edit');
    entry.times.touch();
    final modified = entry.times.modification;
    service.markDirty();
    release.complete();
    expect(await association, AutofillAssociationResult.failed);
    expect(entry.fields.containsKey('AndroidApp'), isFalse);
    expect(entry.fields['Notes']?.text, 'Concurrent edit');
    expect(entry.history, [concurrentHistory]);
    expect(entry.times.modification, same(modified));
    expect(service.isDirty, isTrue);
  });

  for (final permanently in [false, true]) {
    test(
      'does not associate an entry removed while waiting: permanent=$permanently',
      () async {
        final release = Completer<void>();
        service.pauseSave = release;
        final previous = notifier.save();
        final association = remember();
        if (permanently) {
          service.discardItem(entry);
        } else {
          service.deleteItem(entry);
        }
        release.complete();
        await previous;
        expect(await association, AutofillAssociationResult.unavailable);
        expect(entry.fields.containsKey('AndroidApp'), isFalse);
        expect(service.savedPackages, hasLength(1));
      },
    );
  }

  test(
    'failed save does not remove a field replaced by a concurrent edit',
    () async {
      final release = Completer<void>();
      final started = Completer<void>();
      service.pauseSave = release;
      service.saveStarted = started;
      service.failSave = true;
      final association = remember();
      await started.future;
      final replacement = KdbxTextField.fromText(text: 'com.example.other');
      entry.fields['AndroidApp'] = replacement;
      service.markDirty();
      release.complete();
      expect(await association, AutofillAssociationResult.failed);
      expect(entry.fields['AndroidApp'], same(replacement));
      expect(service.isDirty, isTrue);
    },
  );

  test('lock during the association save keeps the local commit in the original vault', () async {
    final release = Completer<void>();
    final started = Completer<void>();
    service.pauseSave = release;
    service.saveStarted = started;
    final association = remember();
    await started.future;
    final locked = notifier.lock();
    release.complete();
    expect(await association, AutofillAssociationResult.unavailable);
    await locked;
    final reopened = DatabaseService();
    await reopened.openFile(path, 'test-password');
    expect(
      reopened.allEntries.single.fields['AndroidApp']?.text,
      'com.example.app',
    );
    reopened.close();
  });

  test('a different open database cannot receive the association', () async {
    final otherPath = '${directory.path}/other.kdbx';
    final other = DatabaseService();
    await other.createDatabase('Other vault', 'test-password', otherPath);
    other.close();
    await notifier.close();
    await notifier.openFile(otherPath, 'test-password');
    expect(await remember(), AutofillAssociationResult.unavailable);
    expect(service.allEntries, isEmpty);
    expect(entry.fields.containsKey('AndroidApp'), isFalse);
  });

  test(
    'orphan signature fields are not reused for another application',
    () async {
      entry.fields['AndroidApp Signature'] = KdbxTextField.fromText(
        text: 'existing constraint',
      );
      expect(await remember(), AutofillAssociationResult.saved);
      expect(entry.fields.containsKey('AndroidApp'), isFalse);
      expect(entry.fields['AndroidApp_1']?.text, 'com.example.app');
      expect(entry.fields['AndroidApp Signature']?.text, 'existing constraint');
    },
  );

  test('an existing application URL is not duplicated', () async {
    entry.fields['URL'] = KdbxTextField.fromText(
      text: 'https://example.com;androidapp://com.example.app',
    );
    expect(await remember(), AutofillAssociationResult.unchanged);
    expect(service.savedPackages, isEmpty);
    expect(entry.fields.containsKey('AndroidApp'), isFalse);
  });

  test('cloud failure preserves the association committed locally', () async {
    FlutterSecureStorage.setMockInitialValues({
      'backup_auto_enabled': 'false',
      'webdav_profiles': jsonEncode({
        'activeProfileId': 'test',
        'profiles': [
          {
            'id': 'test',
            'name': 'Test',
            'serverUrl': 'https://example.com/dav',
            'username': '',
            'password': '',
            'remotePath': '/',
            'remoteFilename': 'vault.kdbx',
            'enabled': true,
          },
        ],
      }),
    });
    await notifier.close();
    await notifier.openFile(
      path,
      'test-password',
      isCloud: true,
      webDavProfileId: 'test',
      syncedETag: '"test-revision"',
    );
    database = service.db!;
    entry = service.allEntries.single;
    expect(await remember(), AutofillAssociationResult.savedLocally);
    final reopened = DatabaseService();
    await reopened.openFile(path, 'test-password');
    expect(
      reopened.allEntries.single.fields['AndroidApp']?.text,
      'com.example.app',
    );
    reopened.close();
  });
}
