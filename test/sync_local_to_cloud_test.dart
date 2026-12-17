import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/features/autofill/data/autofill_credential_snapshot.dart';
import 'package:keestone/features/autofill/providers/autofill_provider.dart';
import 'package:keestone/features/autofill/services/autofill_snapshot_service.dart';
import 'package:keestone/features/database/data/database_service.dart';
import 'package:keestone/features/database/providers/database_provider.dart';
import 'package:keestone/features/settings/data/webdav_config.dart';
import 'package:keestone/features/settings/providers/settings_provider.dart';
import 'package:keestone/features/sync/data/git_config.dart';
import 'package:keestone/features/sync/data/s3_config.dart';
import 'package:keestone/features/sync/data/sync_service.dart';
import 'package:keestone/features/sync/providers/sync_provider.dart';
import 'package:kpasslib/kpasslib.dart';

/// A SyncService stand-in that records calls and returns scripted remote
/// state so linking a local database to the cloud can be exercised without a
/// live WebDAV server.
class _FakeSyncService extends SyncService {
  _FakeSyncService({this.remoteInfo});

  /// When non-null, the remote path is treated as already holding a database.
  RemoteFileInfo? remoteInfo;

  int ensureDirCalls = 0;
  int uploadCalls = 0;
  RemoteFileInfo? lastExpected;
  bool lastForce = false;
  Uint8List? remoteBytes;
  SyncException? nextUploadFailure;
  final uploadStarted = Completer<void>();
  Completer<SyncException>? pendingUploadFailure;

  @override
  Future<void> ensureRemoteDirectory(WebDavConfig config) async {
    ensureDirCalls++;
  }

  @override
  Future<RemoteFileInfo?> getRemoteFileInfo(WebDavConfig config) async {
    return remoteInfo;
  }

  @override
  Future<RemoteFileInfo> uploadDatabase(
    WebDavConfig config,
    Uint8List bytes, {
    RemoteFileInfo? expected,
    bool force = false,
  }) async {
    uploadCalls++;
    lastExpected = expected;
    lastForce = force;
    final nextFailure = nextUploadFailure;
    nextUploadFailure = null;
    if (nextFailure != null) throw nextFailure;
    final pending = pendingUploadFailure;
    if (pending != null) {
      uploadStarted.complete();
      throw await pending.future;
    }
    return const RemoteFileInfo(eTag: '"uploaded"');
  }

  @override
  Future<({Uint8List bytes, RemoteFileInfo info})?> downloadWithInfo(
    WebDavConfig config,
  ) async {
    final bytes = remoteBytes;
    final info = remoteInfo;
    return bytes == null || info == null ? null : (bytes: bytes, info: info);
  }

  @override
  void clearCache() {}
}

class _RecordingSnapshots extends AutofillSnapshotService {
  AutofillSnapshot? latest;
  final entryPublished = Completer<void>();
  final deleted = Completer<void>();

  @override
  Future<void> writeFor(DatabaseService service) async {
    final snapshot = AutofillSnapshotService.buildSnapshot(
      service,
      includeAndroidAssociations: true,
    );
    latest = snapshot;
    if (snapshot.entries.isNotEmpty && !entryPublished.isCompleted) {
      entryPublished.complete();
    }
  }

  @override
  Future<void> delete({String reason = 'disabled'}) async {
    latest = null;
    deleted.complete();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory directory;
  late String databasePath;

  Future<void> seedWebDavProfile({required bool enabled}) async {
    FlutterSecureStorage.setMockInitialValues({
      // Disable auto-backup so save() does not reach path_provider, which has
      // no implementation in a plain unit test.
      'backup_auto_enabled': 'false',
      'webdav_profiles': jsonEncode({
        'activeProfileId': 'p1',
        'profiles': [
          {
            'id': 'p1',
            'name': 'Home',
            'serverUrl': 'https://example.com/dav',
            'username': 'user',
            'password': 'secret',
            'remotePath': '/vaults',
            'remoteFilename': 'vault.kdbx',
            'enabled': enabled,
          },
        ],
      }),
    });
  }

  setUp(() async {
    // Keep auto-backup off for the seed save below too.
    FlutterSecureStorage.setMockInitialValues({'backup_auto_enabled': 'false'});
    directory = await Directory.systemTemp.createTemp('keestone_link_cloud_');
    databasePath = '${directory.path}${Platform.pathSeparator}vault.kdbx';
    // Create a real local database file to open.
    final seedService = DatabaseService();
    await seedService.createDatabase('Vault', 'test-password', databasePath);
    await seedService.save();
    seedService.close();
  });

  tearDown(() async {
    FlutterSecureStorage.setMockInitialValues({});
    if (await directory.exists()) await directory.delete(recursive: true);
  });

  ProviderContainer makeContainer(
    _FakeSyncService fake, {
    _RecordingSnapshots? snapshots,
  }) {
    return ProviderContainer(
      overrides: [
        syncServiceProvider.overrideWithValue(fake),
        if (snapshots != null)
          autofillSnapshotServiceProvider.overrideWithValue(snapshots),
      ],
    );
  }

  test(
    'empty remote: links local database and uploads conditionally',
    () async {
      await seedWebDavProfile(enabled: true);
      final fake = _FakeSyncService(remoteInfo: null);
      final container = makeContainer(fake);
      addTearDown(container.dispose);

      final notifier = container.read(databaseProvider.notifier);
      await notifier.openFile(databasePath, 'test-password', isCloud: false);
      expect(container.read(openedFromCloudProvider), isFalse);

      await notifier.syncLocalToCloud();

      expect(container.read(syncStateProvider), SyncState.success);
      expect(container.read(openedFromCloudProvider), isTrue);
      expect(fake.ensureDirCalls, 1);
      expect(fake.uploadCalls, 1);
      // A never-seen remote must use the conditional (If-None-Match) path.
      expect(fake.lastExpected, isNull);
      expect(fake.lastForce, isFalse);

      final recent = await container
          .read(recentFilesServiceProvider)
          .getLastOpenedFile();
      expect(recent?.isCloud, isTrue);
      expect(recent?.webDavProfileId, 'p1');
      expect(recent?.remotePath, '/vaults/vault.kdbx');
    },
  );

  test('cancelling an upload conflict keeps subsequent saves local', () async {
    await seedWebDavProfile(enabled: true);
    final fake = _FakeSyncService(
      remoteInfo: const RemoteFileInfo(eTag: '"remote"'),
    );
    final container = makeContainer(fake);
    addTearDown(container.dispose);

    final notifier = container.read(databaseProvider.notifier);
    await notifier.openFile(databasePath, 'test-password', isCloud: false);

    await notifier.syncLocalToCloud();

    expect(container.read(syncStateProvider), SyncState.conflict);
    expect(fake.uploadCalls, 0);
    expect(container.read(openedFromCloudProvider), isFalse);
    expect(notifier.syncProfileId, isNull);
    expect(
      container.read(databaseServiceProvider).lastSyncedRemoteInfo,
      isNull,
    );

    notifier.dismissLocalSyncConflict();
    expect(container.read(syncStateProvider), SyncState.idle);
    notifier.markDirty();
    expect(await notifier.save(), isTrue);
    expect(fake.uploadCalls, 0);
  });

  test(
    'creation conflict keeps the target for an explicit overwrite',
    () async {
      await seedWebDavProfile(enabled: true);
      final fake = _FakeSyncService()
        ..nextUploadFailure = SyncException(SyncErrorType.conflict, 'HTTP 412');
      final container = makeContainer(fake);
      addTearDown(container.dispose);

      final notifier = container.read(databaseProvider.notifier);
      await notifier.openFile(databasePath, 'test-password');
      await notifier.syncLocalToCloud();

      expect(container.read(syncStateProvider), SyncState.conflict);
      expect(container.read(openedFromCloudProvider), isFalse);
      expect(fake.lastForce, isFalse);

      await notifier.forceUpload(resolveLocalConflict: true);
      expect(fake.uploadCalls, 2);
      expect(fake.lastForce, isTrue);
      expect(container.read(syncStateProvider), SyncState.success);
      expect(container.read(openedFromCloudProvider), isTrue);
      expect(notifier.syncProfileId, 'p1');
    },
  );

  test(
    'downloading to resolve a conflict links the downloaded revision',
    () async {
      await seedWebDavProfile(enabled: true);
      const info = RemoteFileInfo(eTag: '"downloaded"');
      final fake = _FakeSyncService(remoteInfo: info)
        ..remoteBytes = await File(databasePath).readAsBytes();
      final container = makeContainer(fake);
      addTearDown(container.dispose);

      final notifier = container.read(databaseProvider.notifier);
      await notifier.openFile(databasePath, 'test-password');
      await notifier.syncLocalToCloud();
      expect(container.read(openedFromCloudProvider), isFalse);

      await notifier.reloadFromCloud(resolveLocalConflict: true);
      expect(container.read(openedFromCloudProvider), isTrue);
      expect(notifier.syncProfileId, 'p1');
      expect(
        container.read(databaseServiceProvider).lastSyncedRemoteInfo,
        info,
      );
      expect(fake.uploadCalls, 0);
    },
  );

  test(
    'cloud save keeps the cached revision and retries the committed bytes',
    () async {
      await seedWebDavProfile(enabled: true);
      final fake = _FakeSyncService(
        remoteInfo: const RemoteFileInfo(eTag: '"newer"'),
      )..nextUploadFailure = SyncException(SyncErrorType.network, 'Offline');
      final container = makeContainer(fake);
      addTearDown(container.dispose);
      final recent = container.read(recentFilesServiceProvider);
      await recent.addRecentFile(
        databasePath,
        isCloud: true,
        webDavProfileId: 'p1',
        lastSyncedETag: '"cached"',
      );
      final notifier = container.read(databaseProvider.notifier);
      await notifier.openFile(
        databasePath,
        'test-password',
        isCloud: true,
        webDavProfileId: 'p1',
      );

      notifier.markDirty();
      expect(await notifier.save(), isFalse);
      expect(notifier.isDirty, isFalse);
      expect(fake.lastExpected?.eTag, '"cached"');
      final committedBytes = await File(databasePath).readAsBytes();
      final pending = (await recent.getRecentFiles()).single;
      expect(pending.pendingUpload, isTrue);
      expect(pending.lastSyncedETag, '"cached"');

      await notifier.close();
      await notifier.openFile(
        databasePath,
        'test-password',
        isCloud: true,
        webDavProfileId: 'p1',
      );
      expect(await notifier.save(), isTrue);
      expect(fake.uploadCalls, 2);
      expect(fake.lastExpected?.eTag, '"cached"');
      expect(await File(databasePath).readAsBytes(), committedBytes);
      expect((await recent.getRecentFiles()).single.pendingUpload, isFalse);
    },
  );

  test(
    'an unknown cache revision never adopts the current cloud ETag',
    () async {
      await seedWebDavProfile(enabled: true);
      final fake = _FakeSyncService(
        remoteInfo: const RemoteFileInfo(eTag: '"unseen"'),
      )..nextUploadFailure = SyncException(SyncErrorType.conflict, 'Exists');
      final container = makeContainer(fake);
      addTearDown(container.dispose);
      final notifier = container.read(databaseProvider.notifier);
      await notifier.openFile(databasePath, 'test-password', isCloud: true);
      notifier.markDirty();

      expect(await notifier.save(), isFalse);
      expect(fake.lastExpected, isNull);
      expect(container.read(syncStateProvider), SyncState.conflict);
    },
  );

  test(
    'credential changes distinguish local failure from pending upload',
    () async {
      await seedWebDavProfile(enabled: true);
      final fake = _FakeSyncService()
        ..nextUploadFailure = SyncException(SyncErrorType.network, 'Offline');
      final container = makeContainer(fake);
      addTearDown(container.dispose);
      final notifier = container.read(databaseProvider.notifier);
      await notifier.openFile(databasePath, 'test-password', isCloud: true);
      final file = File(databasePath);
      final savedFile = await file.rename('$databasePath.original');
      final obstruction = await Directory(databasePath).create();
      try {
        expect(
          await notifier.changePassword('test-password', 'new-password'),
          PasswordChangeResult.localSaveFailed,
        );
        expect(fake.uploadCalls, 0);
      } finally {
        await obstruction.delete();
        await savedFile.rename(databasePath);
      }

      expect(
        await notifier.changePassword('test-password', 'new-password'),
        PasswordChangeResult.pendingUpload,
      );
      final reopened = DatabaseService();
      addTearDown(reopened.close);
      await reopened.openFile(databasePath, 'new-password');
    },
  );

  test(
    'linked WebDAV saves stay on the bound profile when Git is enabled',
    () async {
      await seedWebDavProfile(enabled: true);
      final fake = _FakeSyncService();
      final container = makeContainer(fake);
      addTearDown(container.dispose);
      final notifier = container.read(databaseProvider.notifier);
      await notifier.openFile(
        databasePath,
        'test-password',
        isCloud: true,
        webDavProfileId: 'p1',
        syncedETag: '"original"',
      );
      await container
          .read(gitSettingsServiceProvider)
          .saveConfig(
            const GitSyncConfig(
              id: 'git_1',
              name: 'Git',
              provider: 'gitlab',
              enabled: true,
            ),
          );
      await container
          .read(s3SettingsServiceProvider)
          .saveConfig(
            const S3SyncConfig(id: 's3_1', name: 'S3', enabled: true),
          );

      notifier.markDirty();
      expect(await notifier.save(), isTrue);
      expect(fake.uploadCalls, 1);
      expect(fake.lastExpected?.eTag, '"original"');

      final webdav = container.read(webDavSettingsServiceProvider);
      final config = (await webdav.getConfigById('p1'))!;
      await webdav.saveConfig(config.copyWith(enabled: false));
      notifier.markDirty();
      expect(await notifier.save(), isFalse);
      expect(notifier.isDirty, isFalse);
      expect(fake.uploadCalls, 1);
      expect(notifier.syncProfileId, 'p1');
    },
  );

  test('disabled WebDAV: throws and leaves the database local', () async {
    await seedWebDavProfile(enabled: false);
    final fake = _FakeSyncService();
    final container = makeContainer(fake);
    addTearDown(container.dispose);

    final notifier = container.read(databaseProvider.notifier);
    await notifier.openFile(databasePath, 'test-password', isCloud: false);

    await expectLater(notifier.syncLocalToCloud(), throwsA(isA<Exception>()));
    expect(container.read(openedFromCloudProvider), isFalse);
    expect(fake.uploadCalls, 0);
  });

  for (final (name, errorType, lockDuringUpload) in [
    (
      'keeps the app binding after a WebDAV failure',
      SyncErrorType.network,
      false,
    ),
    (
      'keeps the app binding after a WebDAV conflict',
      SyncErrorType.conflict,
      false,
    ),
    (
      'deletes the app binding on lock during upload',
      SyncErrorType.network,
      true,
    ),
  ]) {
    test(name, () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await seedWebDavProfile(enabled: true);
      final uploadFailure = Completer<SyncException>();
      final fake = _FakeSyncService()..pendingUploadFailure = uploadFailure;
      final snapshots = _RecordingSnapshots();
      final container = makeContainer(fake, snapshots: snapshots);
      addTearDown(container.dispose);

      final database = container.read(databaseProvider.notifier);
      await database.openFile(databasePath, 'test-password', isCloud: true);
      await container.read(autofillEnabledProvider.notifier).setEnabled(true);
      expect(await database.prepareAutofillSnapshot(), isTrue);
      expect(snapshots.latest!.entries, isEmpty);

      final service = container.read(databaseServiceProvider);
      final entry = service.createEntry(service.db!.root);
      const url = 'https://www.facebook.com;androidapp://com.facebook.katana';
      entry.fields['URL'] = KdbxTextField.fromText(text: url);
      entry.fields['UserName'] = KdbxTextField.fromText(text: 'test-user');
      entry.fields['Password'] = KdbxTextField.fromText(text: 'test-password');
      service.markDirty();

      final save = database.save();
      Future<void>? lock;
      try {
        await fake.uploadStarted.future.timeout(const Duration(seconds: 5));
        await snapshots.entryPublished.future.timeout(
          const Duration(seconds: 5),
        );
        expect(container.read(syncStateProvider), SyncState.syncing);
        expect(service.isDirty, isFalse);
        final published = snapshots.latest!.entries.single;
        expect(published.packageIds, ['com.facebook.katana']);
        expect(published.domains, ['www.facebook.com']);
        expect(published.username, 'test-user');
        expect(published.password, 'test-password');
        if (lockDuringUpload) {
          lock = database.lock();
          await snapshots.deleted.future.timeout(const Duration(seconds: 5));
          expect(snapshots.latest, isNull);
        }
      } finally {
        uploadFailure.complete(SyncException(errorType, 'Test sync error'));
        expect(await save, isFalse);
        await lock;
      }
      if (!lockDuringUpload) {
        expect(snapshots.latest!.entries.single.packageIds, [
          'com.facebook.katana',
        ]);
        await database.lock();
      }
      expect(snapshots.latest, isNull);
    });
  }
}
