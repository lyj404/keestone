import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:kpasslib/kpasslib.dart';

import '../../../core/utils/logger.dart';
import '../data/csv_service.dart';
import '../data/database_service.dart';
import '../data/recent_files_service.dart';
export '../data/recent_files_service.dart' show RecentFile;
export '../data/csv_service.dart' show CsvEntry;
import '../../../core/providers/auto_lock_provider.dart';
import '../../../core/providers/auto_save_provider.dart';
import '../../../core/providers/expiration_reminder_provider.dart';
import '../../autofill/providers/autofill_provider.dart';
import '../../autofill/services/autofill_snapshot_service.dart';
import '../../explorer/providers/explorer_provider.dart'
    show activeEntryProvider, selectedEntryProvider;
import '../../settings/data/webdav_config.dart';
import '../../settings/providers/settings_provider.dart';
import '../../sync/data/git_config.dart';
import '../../sync/data/s3_config.dart';
import '../../sync/data/sync_service.dart'
    show RemoteFileInfo, SyncErrorType, SyncException, normalizeETag;
import '../../sync/providers/sync_provider.dart';

/// Which remote backend the current session syncs against. Git is the newer
/// API-based backend; WebDAV remains the default for existing setups.
enum SyncBackend { webdav, git, s3 }

enum PasswordChangeResult { saved, localSaveFailed, pendingUpload }

final databaseServiceProvider = Provider<DatabaseService>((ref) {
  return DatabaseService();
});

final csvServiceProvider = Provider<CsvService>((ref) {
  return CsvService();
});

final recentFilesServiceProvider = Provider<RecentFilesService>((ref) {
  return RecentFilesService();
});

final databaseProvider =
    StateNotifierProvider<DatabaseNotifier, AsyncValue<KdbxDatabase?>>((ref) {
      return DatabaseNotifier(ref);
    });

class DatabaseNotifier extends StateNotifier<AsyncValue<KdbxDatabase?>> {
  final Ref _ref;
  Object? _lastSyncError;
  String? _currentWebDavProfileId;
  String? _cloudRemotePath;
  bool _pendingUpload = false;
  _SyncTarget? _pendingLocalSyncTarget;
  SyncAuditReport? _lastSyncAuditReport;
  Future<bool>? _saveInFlight;
  Future<void> _autofillSnapshotQueue = Future.value();
  int _session = 0;

  /// Changes when an open database session ends, even during async locking.
  int get session => _session;
  String? get syncProfileId => _currentWebDavProfileId;

  DatabaseNotifier(this._ref) : super(const AsyncValue.data(null)) {
    _service.onDirtyChanged = (isDirty) {
      Future.microtask(() {
        _ref.read(isDirtyProvider.notifier).state = isDirty;
      });
    };
    if (_ref.read(autofillSnapshotServiceProvider) != null) {
      _ref.listen(autofillEnabledProvider, (previous, enabled) {
        if (enabled) {
          _maybeWriteAutofillSnapshot();
        } else {
          unawaited(_maybeDeleteAutofillSnapshot(reason: 'disabled'));
        }
      });
    }
  }

  DatabaseService get _service => _ref.read(databaseServiceProvider);

  /// Resolves the sync target for [profileId]. Git profile ids carry a
  /// `git_` prefix and S3 ids an `s3_` prefix; a null id falls back to
  /// whichever backend has an enabled config (Git first, then S3, so
  /// configuring them overrides a leftover/incomplete WebDAV profile).
  /// Delegates to the shared resolver in sync_provider.dart so all entry
  /// points agree on backend selection.
  Future<_SyncTarget?> _resolveProfileById(String? profileId) async {
    final resolved = await resolveSyncBackend(
      (id) => _ref.read(gitSettingsServiceProvider).getConfigById(id),
      (id) => _ref.read(s3SettingsServiceProvider).getConfigById(id),
      (id) => _ref.read(webDavSettingsServiceProvider).getConfigById(id),
      profileId,
    );
    if (resolved.hasGit) return _SyncTarget.git(resolved.git!);
    if (resolved.hasS3) return _SyncTarget.s3(resolved.s3!);
    if (resolved.hasWebdav) return _SyncTarget.webdav(resolved.webdav!);
    return null;
  }

  Future<_SyncTarget?> _resolveLinkedProfile() async {
    final profileId = _currentWebDavProfileId;
    return profileId == null ? null : _resolveProfileById(profileId);
  }

  /// The last sync error, if any. Used by UI to show user-friendly messages.
  Object? get lastSyncError => _lastSyncError;
  SyncAuditReport? get lastSyncAuditReport => _lastSyncAuditReport;

  Future<void> preloadFile(String filePath) => _service.preloadFile(filePath);

  Future<void> openFile(
    String filePath,
    String password, {
    bool isCloud = false,
    String? webDavProfileId,
    String? syncedETag,
    Uint8List? keyData,
  }) async {
    state = const AsyncValue.loading();
    _pendingLocalSyncTarget = null;
    try {
      final db = await _service.openFile(filePath, password, keyData: keyData);
      final target = isCloud
          ? await _resolveProfileById(webDavProfileId)
          : null;
      final profileId = isCloud ? target?.profileId ?? webDavProfileId : null;
      _currentWebDavProfileId = profileId;
      final recentSvc = _ref.read(recentFilesServiceProvider);
      _pendingUpload = false;
      _cloudRemotePath = target?.remotePath;
      _service.setLastSyncedRemoteInfo(null);
      if (isCloud) {
        // Only cache metadata can identify the revision of these bytes.
        // A remote probe could attach a newer revision to an older cache.
        final recent = (await recentSvc.getRecentFiles())
            .where((file) => file.path == filePath)
            .firstOrNull;
        final cached =
            recent != null &&
                recent.isCloud &&
                (recent.webDavProfileId == null ||
                    recent.webDavProfileId == profileId)
            ? recent
            : null;
        _cloudRemotePath ??= cached?.remotePath;
        _pendingUpload = cached?.pendingUpload ?? false;
        final eTag = normalizeETag(syncedETag ?? cached?.lastSyncedETag);
        final remoteMTime = cached?.lastSyncedMTime;
        _service.setLastSyncedRemoteInfo(
          eTag == null && remoteMTime == null
              ? null
              : RemoteFileInfo(eTag: eTag, mTime: remoteMTime),
        );
      }
      final remember = isCloud
          ? _persistCloudRevision(
              path: filePath,
              remotePath: _cloudRemotePath,
              profileId: profileId,
              info: _service.lastSyncedRemoteInfo,
              pendingUpload: _pendingUpload,
            )
          : Future.wait([
              recentSvc.addRecentFile(filePath),
              recentSvc.setLastOpenedFile(filePath),
            ]).then<void>((_) {});
      unawaited(
        remember.catchError((Object error) {
          log.w('Failed to update recent files after open', error: error);
        }),
      );
      _ref.read(openedFromCloudProvider.notifier).state = isCloud;
      state = AsyncValue.data(db);
      _ref.read(autoLockProvider.notifier).resetTimer();
      _maybeWriteAutofillSnapshot();
      unawaited(
        _ref.read(expirationReminderProvider.notifier).checkExpiringEntries(db),
      );
    } catch (e, st) {
      // The unlock screen renders this error inline; make sure it also lands
      // in the log file for diagnosis.
      log.e('Database openFile failed: $filePath', error: e, stackTrace: st);
      state = AsyncValue.error(e, st);
    }
  }

  Future<void> createDatabase(
    String name,
    String password,
    String filePath, {
    Uint8List? keyData,
  }) async {
    state = const AsyncValue.loading();
    _pendingLocalSyncTarget = null;
    try {
      final db = await _service.createDatabase(
        name,
        password,
        filePath,
        keyData: keyData,
      );
      final recentSvc = _ref.read(recentFilesServiceProvider);

      // If a sync backend is enabled, link this new database to cloud so it
      // syncs on save.
      final target = await _resolveProfileById(null);
      final bool isCloud = target != null;
      String? remotePath;
      String? eTag;
      DateTime? remoteMTime;
      _pendingUpload = false;
      _cloudRemotePath = target?.remotePath;
      if (isCloud) {
        _currentWebDavProfileId = target.profileId;
        remotePath = target.remotePath;
        _ref.read(openedFromCloudProvider.notifier).state = true;
        // Upload the newly created database to the cloud immediately. The
        // upload is conditional (If-None-Match: *) so an existing remote
        // database is never silently overwritten by a fresh local one.
        try {
          final bytes = await _service.save();
          final newInfo = await _upload(target, bytes);
          _service.setLastSyncedRemoteInfo(newInfo);
          eTag = newInfo.eTag;
          remoteMTime = newInfo.mTime;
          _ref.read(syncStateProvider.notifier).state = SyncState.success;
        } catch (e) {
          _pendingUpload = true;
          log.e('Initial cloud upload failed', error: e);
          _ref.read(syncStateProvider.notifier).state = SyncState.error;
        }
      } else {
        _currentWebDavProfileId = null;
        _ref.read(openedFromCloudProvider.notifier).state = false;
      }

      await Future.wait([
        recentSvc.addRecentFile(
          filePath,
          isCloud: isCloud,
          remotePath: remotePath,
          webDavProfileId: _currentWebDavProfileId,
          lastSyncedETag: eTag,
          lastSyncedMTime: remoteMTime,
          pendingUpload: _pendingUpload,
        ),
        recentSvc.setLastOpenedFile(
          filePath,
          isCloud: isCloud,
          remotePath: remotePath,
          webDavProfileId: _currentWebDavProfileId,
          lastSyncedETag: eTag,
          lastSyncedMTime: remoteMTime,
          pendingUpload: _pendingUpload,
        ),
      ]);
      state = AsyncValue.data(db);
      _ref.read(autoLockProvider.notifier).resetTimer();
      _maybeWriteAutofillSnapshot();
    } catch (e, st) {
      state = AsyncValue.error(e, st);
    }
  }

  /// Saves locally and syncs to the linked cloud profile.
  /// Returns false if the local save or the cloud upload fails.
  /// Concurrent callers (auto-save timer, manual save, close, app exit) share
  /// the same in-flight save instead of racing on disk writes and uploads.
  /// A caller that joins an in-flight save gets one more round automatically
  /// when mutations landed while that save was serializing, so awaiting
  /// [save] means the caller's data is actually persisted.
  Future<bool> save() {
    final inFlight = _saveInFlight;
    if (inFlight != null) {
      return inFlight.then((success) async {
        if (!success || !_service.isOpen || !_service.isDirty) return success;
        return _startSave();
      });
    }
    return _startSave();
  }

  Future<bool> saveWithLocalCommit({
    required KdbxDatabase database,
    required void Function() mutate,
    required void Function() onLocalCommitted,
    void Function()? onLocalSaveFailed,
  }) async {
    final session = _session;
    bool isCurrent() =>
        session == _session &&
        identical(state.asData?.value, database) &&
        identical(_service.db, database);
    while (_saveInFlight != null) {
      await _saveInFlight;
      if (!isCurrent()) return false;
    }
    if (!isCurrent()) return false;
    mutate();
    if (!isCurrent()) return false;
    return _startSave(
      onLocalCommitted: onLocalCommitted,
      onLocalSaveFailed: onLocalSaveFailed,
    );
  }

  Future<bool> _startSave({
    void Function()? onLocalCommitted,
    void Function()? onLocalSaveFailed,
  }) {
    final session = _session;
    late Future<bool> future;
    future =
        _doSave(
          session,
          onLocalCommitted: onLocalCommitted,
          onLocalSaveFailed: onLocalSaveFailed,
        ).whenComplete(() {
          if (identical(_saveInFlight, future)) _saveInFlight = null;
        });
    _saveInFlight = future;
    return future;
  }

  Future<bool> _doSave(
    int session, {
    void Function()? onLocalCommitted,
    void Function()? onLocalSaveFailed,
  }) async {
    if (session != _session || !_service.isOpen) return false;

    final wasDirty = _service.isDirty;
    final isCloud = _ref.read(openedFromCloudProvider);
    final path = _service.filePath!;
    final profileId = _currentWebDavProfileId;
    final lastInfo = _service.lastSyncedRemoteInfo;
    final Uint8List bytes;
    try {
      if (wasDirty || !isCloud) {
        bytes = await _service.save();
      } else if (_pendingUpload) {
        bytes = await File(path).readAsBytes();
      } else {
        onLocalCommitted?.call();
        return true;
      }
    } catch (e) {
      log.e('Local save failed', error: e);
      onLocalSaveFailed?.call();
      return false;
    }
    onLocalCommitted?.call();
    final isAndroid = defaultTargetPlatform == TargetPlatform.android;
    if (session == _session && (isAndroid || !isCloud)) {
      _maybeWriteAutofillSnapshot();
    }
    if (!isCloud) return true;

    _pendingUpload = true;
    try {
      await _markPendingUpload(path, _cloudRemotePath, profileId, lastInfo);
      if (session != _session) return false;
      final target = await _resolveLinkedProfile();
      if (session != _session) return false;
      if (target == null) {
        throw StateError('Cloud sync profile is unavailable');
      }
      _ref.read(syncStateProvider.notifier).state = SyncState.syncing;
      final newInfo = await _upload(target, bytes, expected: lastInfo);
      // Lock waits for this save before reading the revision or closing.
      _service.setLastSyncedRemoteInfo(newInfo);
      await _persistCloudRevision(
        path: path,
        remotePath: target.remotePath,
        profileId: profileId,
        info: newInfo,
        pendingUpload: false,
      );
      _pendingUpload = false;
      if (session == _session) {
        _lastSyncError = null;
        _lastSyncAuditReport = null;
        _ref.read(syncStateProvider.notifier).state = SyncState.success;
        if (!isAndroid) _maybeWriteAutofillSnapshot();
      }
      return true;
    } catch (e) {
      log.e('Sync failed', error: e);
      if (session != _session) return false;
      final conflict = e is SyncException && e.type == SyncErrorType.conflict;
      if (conflict) {
        try {
          await inspectCloudDiff();
        } catch (diffError) {
          log.e(
            'Failed to inspect cloud diff after conflict',
            error: diffError,
          );
        }
      }
      if (session == _session) {
        _lastSyncError = e;
        _ref.read(syncStateProvider.notifier).state = conflict
            ? SyncState.conflict
            : SyncState.error;
      }
      return false;
    }
  }

  /// Force upload, ignoring conflict detection (used after user chooses to overwrite).
  /// Always persists locally first so disk and cloud stay aligned.
  /// Pass [savedBytes] when the caller has already persisted the database to
  /// avoid a redundant serialization/disk write.
  Future<void> forceUpload({
    Uint8List? savedBytes,
    bool resolveLocalConflict = false,
  }) async {
    final session = _session;
    try {
      final target = resolveLocalConflict
          ? _pendingLocalSyncTarget
          : await _resolveLinkedProfile();
      if (session != _session) return;
      if (target == null ||
          (!resolveLocalConflict && !_ref.read(openedFromCloudProvider))) {
        throw Exception('please_configure_sync');
      }
      _ref.read(syncStateProvider.notifier).state = SyncState.syncing;
      final Uint8List bytes;
      if (savedBytes != null) {
        bytes = savedBytes;
      } else {
        // Wait out any in-flight save (including chained follow-up rounds)
        // so its upload cannot race the forced one.
        while (_saveInFlight != null) {
          final inFlight = _saveInFlight!;
          await inFlight.catchError((_) => false);
          if (session != _session) return;
        }
        if (!_service.isOpen) {
          _ref.read(syncStateProvider.notifier).state = SyncState.error;
          return;
        }
        // Persist to disk (and optional auto-backup) before upload so a crash
        // after overwrite cannot leave local cache behind cloud.
        bytes = await _service.save();
      }
      // A superseding lock/close already reset the sync state; touching it
      // here would wrongly flip the UI back to an error.
      if (session != _session) return;
      if (!_service.isOpen) {
        _ref.read(syncStateProvider.notifier).state = SyncState.error;
        return;
      }
      if (savedBytes == null &&
          defaultTargetPlatform == TargetPlatform.android) {
        _maybeWriteAutofillSnapshot();
      }
      final newInfo = await _upload(target, bytes, force: true);
      if (session != _session) return;
      await _finishCloudSync(target, newInfo, session);
    } catch (e) {
      if (session != _session) return;
      _lastSyncError = e;
      _ref.read(syncStateProvider.notifier).state = SyncState.error;
    }
  }

  /// Links an already-open LOCAL database to the active sync profile and
  /// uploads it. Used when the user opened a plain local file
  /// first and only configured cloud sync afterwards (so
  /// [openedFromCloudProvider] is still false and [_currentWebDavProfileId]
  /// is null).
  ///
  /// Upload is conditional: a never-seen remote uses If-None-Match so an
  /// existing remote database is never silently overwritten. When the remote
  /// path already holds a database, this reports a conflict (via
  /// [syncStateProvider] == [SyncState.conflict] and [lastSyncAuditReport])
  /// and leaves resolution to the caller (download cloud version via
  /// [reloadFromCloud], or overwrite via [forceUpload], with
  /// `resolveLocalConflict: true`). On success the
  /// database becomes a cloud database for the rest of the session so normal
  /// saves keep syncing.
  ///
  /// Throws when no usable sync profile is configured so the caller can
  /// guide the user to settings.
  Future<void> syncLocalToCloud() async {
    final session = _session;
    _pendingLocalSyncTarget = null;
    final target = await _resolveProfileById(null);
    if (session != _session) return;
    if (target == null) {
      throw Exception('please_configure_sync');
    }
    if (!_service.isOpen ||
        _service.filePath == null ||
        _ref.read(openedFromCloudProvider)) {
      throw StateError('No local database is open');
    }

    _ref.read(syncStateProvider.notifier).state = SyncState.syncing;
    try {
      // Wait out any in-flight save so its upload cannot race this one.
      while (_saveInFlight != null) {
        final inFlight = _saveInFlight!;
        await inFlight.catchError((_) => false);
        if (session != _session) return;
      }
      if (!_service.isOpen) {
        _ref.read(syncStateProvider.notifier).state = SyncState.error;
        return;
      }
      final bytes = await _service.save();
      if (session != _session) return;
      if (!_service.isOpen) {
        _ref.read(syncStateProvider.notifier).state = SyncState.error;
        return;
      }
      if (defaultTargetPlatform == TargetPlatform.android) {
        _maybeWriteAutofillSnapshot();
      }

      // Probe the remote so an existing database is treated as a conflict
      // instead of being overwritten by this freshly linked local file.
      final RemoteFileInfo? remoteInfo = await _remoteFileInfo(target);
      if (session != _session) return;
      if (remoteInfo != null) {
        throw SyncException(
          SyncErrorType.conflict,
          'Remote database already exists at ${target.remotePath}',
        );
      }

      // Remote is empty: safe conditional upload (If-None-Match: *).
      final newInfo = await _upload(target, bytes);
      if (session != _session) return;
      await _finishCloudSync(target, newInfo, session);
    } catch (e) {
      if (session != _session) return;
      if (e is SyncException && e.type == SyncErrorType.conflict) {
        SyncAuditReport? report;
        try {
          report = await _inspectCloudDiff(target, session);
        } catch (diffError) {
          log.e('Failed to inspect cloud diff while linking', error: diffError);
        }
        if (session != _session) return;
        _lastSyncAuditReport = report;
        _pendingLocalSyncTarget = target;
        _ref.read(syncStateProvider.notifier).state = SyncState.conflict;
      } else {
        log.e('Linking local database to cloud failed', error: e);
        _ref.read(syncStateProvider.notifier).state = SyncState.error;
      }
      _lastSyncError = e;
    }
  }

  void dismissLocalSyncConflict() {
    if (_pendingLocalSyncTarget == null) return;
    _pendingLocalSyncTarget = null;
    _lastSyncAuditReport = null;
    if (_ref.read(syncStateProvider) == SyncState.conflict) {
      _lastSyncError = null;
      _ref.read(syncStateProvider.notifier).state = SyncState.idle;
    }
  }

  Future<bool> restoreBackupBytes(Uint8List bytes, {String? password}) async {
    final db = await _service.reloadFromBytes(bytes, password: password);
    final savedBytes = await _service.save();
    state = AsyncValue.data(db);
    unawaited(
      _ref.read(expirationReminderProvider.notifier).checkExpiringEntries(db),
    );
    _maybeWriteAutofillSnapshot();

    if (_ref.read(openedFromCloudProvider)) {
      await forceUpload(savedBytes: savedBytes);
      return _ref.read(syncStateProvider) == SyncState.success;
    }

    return true;
  }

  Future<void> saveAs(String newPath) async {
    final previousPath = _service.filePath;
    await _service.saveAs(newPath);
    // After a real path switch the old session's cloud metadata is invalid;
    // closing (instead of keeping a half-linked session) makes the next open
    // re-establish sync state cleanly.
    if (previousPath != null && previousPath != newPath && _service.isOpen) {
      await _finishClose();
    }
  }

  /// Closes the database after best-effort save.
  /// Returns true when dirty mutations could not be persisted and were
  /// discarded (callers that can show UI should confirm with the user first).
  Future<bool> close() async {
    if (_service.isOpen) {
      try {
        // A save that was already in flight may have serialized before the
        // latest edit (the mutationCount mechanism keeps the dirty flag set in
        // that case). Keep saving until the dirty flag clears so closing never
        // discards mutations that landed mid-serialization.
        for (var attempt = 0; attempt < 3 && _service.isDirty; attempt++) {
          final success = await save();
          if (!success) {
            log.w(
              'Database saved locally before close, but cloud sync reported a conflict.',
            );
            // Local save may still have cleared the dirty flag; only a
            // remaining dirty state means mutations were lost.
            break;
          }
        }
      } catch (e, st) {
        log.e('Failed to save database before close', error: e, stackTrace: st);
      }
    }
    final discardedDirty = _service.isOpen && _service.isDirty;
    await _finishClose();
    return discardedDirty;
  }

  /// Locks immediately from the UI's perspective, then persists locally.
  /// Cloud upload continues from encrypted bytes and never delays the lock.
  Future<void> lock() async {
    if (!_service.isOpen) return;
    final lockSession = ++_session;
    final path = _service.filePath;
    final isCloud = _ref.read(openedFromCloudProvider);
    final profileId = _currentWebDavProfileId;

    // Publish the locked state before the first await. Protected pages can no
    // longer read the database while local persistence finishes.
    state = const AsyncValue.data(null);
    _ref.read(isDirtyProvider.notifier).state = false;
    _ref.read(autoLockProvider.notifier).cancelTimer();
    _ref.read(autoSaveProvider.notifier).cancelTimer();
    // An in-flight sync cannot complete once the database is locked.
    _ref.read(syncStateProvider.notifier).state = SyncState.idle;
    // Remove Android credentials even if an in-flight save is waiting on WebDAV.
    final autofillCleanup = defaultTargetPlatform == TargetPlatform.android
        ? _maybeDeleteAutofillSnapshot(reason: 'lock')
        : null;

    // Wait out any in-flight save (including chained follow-up rounds that
    // re-register _saveInFlight) so its upload completes before we snapshot
    // bytes and revision metadata; otherwise the two uploads would race on
    // the remote file and on the recent-file pendingUpload marker.
    while (_saveInFlight != null) {
      final inFlight = _saveInFlight!;
      await inFlight.catchError((_) => false);
      if (lockSession != _session) return;
    }
    // Re-read after joining: the joined save may have uploaded and refreshed
    // the remote revision, so an upload started here must match against it.
    final lastInfo = _service.lastSyncedRemoteInfo;
    final wasDirty = _service.isDirty;

    Uint8List bytes = Uint8List(0);
    Object? localSaveError;
    try {
      if (wasDirty) bytes = await _service.save();
    } catch (e, st) {
      localSaveError = e;
      log.e('Failed to save database before lock', error: e, stackTrace: st);
    }

    if (lockSession != _session) return;
    _SyncTarget? target;
    if (isCloud && path != null && bytes.isNotEmpty) {
      try {
        await _markPendingUpload(path, _cloudRemotePath, profileId, lastInfo);
        if (lockSession != _session) return;
        target = await _resolveLinkedProfile();
        if (lockSession != _session) return;
      } catch (e, st) {
        // Cloud bookkeeping (config lookup / pending-upload marker) must not
        // prevent the lock from closing the database and clearing the master
        // password / key file from memory. The local save already succeeded, so
        // data is safe on disk; the upload can resume on next open. We null the
        // target so the background upload below is skipped for this attempt.
        log.e(
          'Failed to mark pending upload during lock',
          error: e,
          stackTrace: st,
        );
        target = null;
      }
    }

    final cleanup = _finishClose(
      clearLastOpened: false,
      autofillCleanup: autofillCleanup,
    );
    if (target != null && path != null && bytes.isNotEmpty) {
      unawaited(
        _uploadEncryptedBytes(
          bytes: bytes,
          target: target,
          path: path,
          profileId: profileId,
          expected: lastInfo,
        ),
      );
    }
    if (localSaveError != null) {
      _ref.read(lastLockErrorProvider.notifier).state = localSaveError;
    }
    await cleanup;
  }

  Future<bool> resumePendingUpload(RecentFile file) async {
    _ref.read(lastPendingUploadErrorProvider.notifier).state = null;
    if (!file.pendingUpload) return true;
    try {
      final profileId = file.webDavProfileId;
      if (!file.isCloud ||
          profileId == null ||
          !await File(file.path).exists()) {
        return false;
      }
      final target = await _resolveProfileById(profileId);
      if (target == null) return false;
      final bytes = await File(file.path).readAsBytes();
      return await _uploadEncryptedBytes(
        bytes: bytes,
        target: target,
        path: file.path,
        profileId: profileId,
        expected: file.lastSyncedETag == null && file.lastSyncedMTime == null
            ? null
            : RemoteFileInfo(
                eTag: file.lastSyncedETag,
                mTime: file.lastSyncedMTime,
              ),
      );
    } catch (e, st) {
      _ref.read(lastPendingUploadErrorProvider.notifier).state = e;
      log.e('Unable to resume pending cloud upload', error: e, stackTrace: st);
      return false;
    }
  }

  Future<bool> _uploadEncryptedBytes({
    required Uint8List bytes,
    required _SyncTarget target,
    required String path,
    required String? profileId,
    required RemoteFileInfo? expected,
  }) async {
    try {
      final info = await _upload(target, bytes, expected: expected);
      await _persistCloudRevision(
        path: path,
        remotePath: target.remotePath,
        profileId: profileId,
        info: info,
        pendingUpload: false,
      );
      _ref.read(lastPendingUploadErrorProvider.notifier).state = null;
      _ref.invalidate(recentFilesProvider);
      return true;
    } catch (e, st) {
      _ref.read(lastPendingUploadErrorProvider.notifier).state = e;
      log.e('Pending cloud upload failed', error: e, stackTrace: st);
      return false;
    }
  }

  Future<void> _markPendingUpload(
    String path,
    String? remotePath,
    String? profileId,
    RemoteFileInfo? info,
  ) => _persistCloudRevision(
    path: path,
    remotePath: remotePath,
    profileId: profileId,
    info: info,
    pendingUpload: true,
  );

  Future<void> _persistCloudRevision({
    required String path,
    required String? remotePath,
    required String? profileId,
    required RemoteFileInfo? info,
    required bool pendingUpload,
  }) async {
    final recent = _ref.read(recentFilesServiceProvider);
    await Future.wait([
      recent.addRecentFile(
        path,
        isCloud: true,
        remotePath: remotePath,
        webDavProfileId: profileId,
        lastSyncedETag: info?.eTag,
        lastSyncedMTime: info?.mTime,
        pendingUpload: pendingUpload,
      ),
      recent.setLastOpenedFile(
        path,
        isCloud: true,
        remotePath: remotePath,
        webDavProfileId: profileId,
        lastSyncedETag: info?.eTag,
        lastSyncedMTime: info?.mTime,
        pendingUpload: pendingUpload,
      ),
    ]);
  }

  Future<void> _finishClose({
    bool clearLastOpened = true,
    Future<void>? autofillCleanup,
  }) {
    ++_session;
    _saveInFlight = null;
    _service.close();
    // Batch selection watches databaseProvider and resets on this change.
    state = const AsyncValue.data(null);
    _currentWebDavProfileId = null;
    _cloudRemotePath = null;
    _pendingUpload = false;
    _pendingLocalSyncTarget = null;
    // Dropping the reference stops copy shortcuts from reading fields of a
    // closed (locked) database.
    _ref.read(activeEntryProvider.notifier).state = null;
    _ref.invalidate(selectedEntryProvider);
    _ref.read(openedFromCloudProvider.notifier).state = false;
    _ref.read(syncStateProvider.notifier).state = SyncState.idle;
    final cleanup =
        autofillCleanup ??
        _maybeDeleteAutofillSnapshot(
          reason: clearLastOpened ? 'close' : 'lock',
        );
    if (clearLastOpened) {
      unawaited(_ref.read(recentFilesServiceProvider).clearLastOpenedFile());
    }
    _ref.read(autoLockProvider.notifier).cancelTimer();
    _ref.read(autoSaveProvider.notifier).cancelTimer();
    _ref.read(syncServiceProvider).clearCache();
    _ref.invalidate(recentFilesProvider);
    return cleanup;
  }

  void _maybeWriteAutofillSnapshot() {
    unawaited(prepareAutofillSnapshot());
  }

  /// Refreshes the snapshot before Android resumes a pending fill request.
  Future<bool> prepareAutofillSnapshot() async {
    final snapshots = _ref.read(autofillSnapshotServiceProvider);
    final database = state.asData?.value;
    final session = _session;
    bool isCurrent() =>
        mounted &&
        session == _session &&
        identical(database, state.asData?.value) &&
        _ref.read(autofillEnabledProvider);
    if (snapshots == null || database == null || !isCurrent()) return false;

    var published = false;
    await _queueAutofillSnapshotOperation('write', () async {
      if (!isCurrent()) return;
      await snapshots.writeFor(_service);
      published = true;
    });
    return published && isCurrent();
  }

  Future<void> _maybeDeleteAutofillSnapshot({required String reason}) {
    final snapshots = _ref.read(autofillSnapshotServiceProvider);
    if (snapshots == null) return Future.value();
    return _queueAutofillSnapshotOperation(
      'delete',
      () => snapshots.delete(reason: reason),
    );
  }

  Future<void> _queueAutofillSnapshotOperation(
    String operation,
    Future<void> Function() action,
  ) {
    return _autofillSnapshotQueue = _autofillSnapshotQueue
        .then((_) => action())
        .catchError((Object error, StackTrace stackTrace) {
          log.w(
            'Autofill snapshot $operation failed',
            error: error,
            stackTrace: stackTrace,
          );
        });
  }

  Future<void> reloadFromCloud({bool resolveLocalConflict = false}) async {
    final session = _session;
    final target = resolveLocalConflict
        ? _pendingLocalSyncTarget
        : await _resolveLinkedProfile();
    if (session != _session) return;
    if (target == null ||
        (!resolveLocalConflict && !_ref.read(openedFromCloudProvider))) {
      throw Exception('please_configure_sync');
    }
    final result = await _downloadWithInfo(target);
    if (session != _session) return;
    if (result == null) throw Exception('cloud_database_not_exist');
    final db = await _service.reloadFromBytes(result.bytes);
    if (session != _session) return;
    // Persist downloaded bytes so local cache matches what is now open in memory.
    await _service.save();
    if (session != _session) return;
    state = AsyncValue.data(db);
    unawaited(
      _ref.read(expirationReminderProvider.notifier).checkExpiringEntries(db),
    );
    _maybeWriteAutofillSnapshot();
    await _finishCloudSync(target, result.info, session);
  }

  Future<void> _finishCloudSync(
    _SyncTarget target,
    RemoteFileInfo info,
    int session,
  ) async {
    _currentWebDavProfileId = target.profileId;
    _cloudRemotePath = target.remotePath;
    _pendingLocalSyncTarget = null;
    _service.setLastSyncedRemoteInfo(info);
    _ref.read(openedFromCloudProvider.notifier).state = true;
    final path = _service.filePath;
    if (path != null) {
      await _persistCloudRevision(
        path: path,
        remotePath: target.remotePath,
        profileId: target.profileId,
        info: info,
        pendingUpload: false,
      );
      _ref.invalidate(recentFilesProvider);
    }
    if (session != _session) return;
    _pendingUpload = false;
    _lastSyncError = null;
    _lastSyncAuditReport = null;
    _ref.read(syncStateProvider.notifier).state = SyncState.success;
  }

  /// Checks if the remote file has changed since last sync.
  /// Returns true if remote has newer changes (conflict).
  Future<bool> checkRemoteChanges() async {
    final target = await _resolveLinkedProfile();
    if (target == null) return false;
    final remoteInfo = await _remoteFileInfo(target);
    final lastInfo = _service.lastSyncedRemoteInfo;
    if (remoteInfo == null || lastInfo == null) return false;
    return _hasRemoteChanged(remoteInfo, lastInfo);
  }

  Future<SyncAuditReport?> inspectCloudDiff() async {
    final session = _session;
    final target = await _resolveLinkedProfile();
    if (target == null || session != _session) return null;
    final report = await _inspectCloudDiff(target, session);
    if (session == _session) _lastSyncAuditReport = report;
    return report;
  }

  Future<SyncAuditReport?> _inspectCloudDiff(
    _SyncTarget target,
    int session,
  ) async {
    if (_service.db == null) return null;
    final result = await _downloadWithInfo(target);
    if (result == null || session != _session) return null;
    return _service.buildSyncAuditReportFromBytes(result.bytes);
  }

  bool _hasRemoteChanged(RemoteFileInfo? remoteInfo, RemoteFileInfo? lastInfo) {
    if (remoteInfo == null || lastInfo == null) return false;
    // normalizeETag also makes records stored before weak-ETag normalization
    // compare equal to their normalized remote counterparts.
    if (remoteInfo.eTag != null && lastInfo.eTag != null) {
      return normalizeETag(remoteInfo.eTag) != normalizeETag(lastInfo.eTag);
    }
    if (remoteInfo.mTime != null && lastInfo.mTime != null) {
      return remoteInfo.mTime != lastInfo.mTime;
    }
    return false;
  }

  Future<PasswordChangeResult> changePassword(
    String oldPassword,
    String newPassword, {
    bool updateKeyFile = false,
    Uint8List? newKeyData,
  }) async {
    final database = state.asData?.value;
    if (database == null) return PasswordChangeResult.localSaveFailed;
    void Function()? restoreCredentials;
    var committed = false;
    final synced = await saveWithLocalCommit(
      database: database,
      mutate: () {
        restoreCredentials = _service.changePassword(
          oldPassword,
          newPassword,
          updateKeyFile: updateKeyFile,
          newKeyData: newKeyData,
        );
      },
      onLocalCommitted: () => committed = true,
      onLocalSaveFailed: () => restoreCredentials?.call(),
    );
    if (!committed) return PasswordChangeResult.localSaveFailed;
    return synced
        ? PasswordChangeResult.saved
        : PasswordChangeResult.pendingUpload;
  }

  void markDirty() => _service.markDirty();
  bool get isDirty => _service.isDirty;
  bool get hasKeyFile => _service.hasKeyFile;

  Future<RemoteFileInfo?> _remoteFileInfo(_SyncTarget target) =>
      switch (target) {
        _WebDavTarget(:final config) =>
          _ref.read(syncServiceProvider).getRemoteFileInfo(config),
        _GitTarget(:final config) =>
          _ref.read(gitSyncServiceProvider).getRemoteFileInfo(config),
        _S3Target(:final config) =>
          _ref.read(s3SyncServiceProvider).getRemoteFileInfo(config),
      };

  Future<({Uint8List bytes, RemoteFileInfo info})?> _downloadWithInfo(
    _SyncTarget target,
  ) => switch (target) {
    _WebDavTarget(:final config) =>
      _ref.read(syncServiceProvider).downloadWithInfo(config),
    _GitTarget(:final config) =>
      _ref.read(gitSyncServiceProvider).downloadWithInfo(config),
    _S3Target(:final config) =>
      _ref.read(s3SyncServiceProvider).downloadWithInfo(config),
  };

  Future<RemoteFileInfo> _upload(
    _SyncTarget target,
    Uint8List bytes, {
    RemoteFileInfo? expected,
    bool force = false,
  }) => switch (target) {
    _WebDavTarget(:final config) => () async {
      final sync = _ref.read(syncServiceProvider);
      await sync.ensureRemoteDirectory(config);
      return sync.uploadDatabase(
        config,
        bytes,
        expected: expected,
        force: force,
      );
    }(),
    _GitTarget(:final config) => () async {
      final git = _ref.read(gitSyncServiceProvider);
      // First push creates the gist/snippet; persist the returned id on the
      // profile so later syncs update it instead of creating duplicates.
      git.onGistIdCreated = (updated) =>
          _ref.read(gitSettingsServiceProvider).saveConfig(updated);
      return git.uploadDatabase(
        config,
        bytes,
        expected: expected,
        force: force,
      );
    }(),
    _S3Target(:final config) =>
      _ref
          .read(s3SyncServiceProvider)
          .uploadDatabase(config, bytes, expected: expected, force: force),
  };
}

/// The remote sync destination resolved for the current session. All sync
/// operations in [DatabaseNotifier] go through these dispatch helpers so the
/// conflict/pendingUpload machinery stays backend-agnostic.
sealed class _SyncTarget {
  String get profileId;
  String get remotePath;

  const _SyncTarget();

  factory _SyncTarget.webdav(WebDavConfig config) = _WebDavTarget;
  factory _SyncTarget.git(GitSyncConfig config) = _GitTarget;
  factory _SyncTarget.s3(S3SyncConfig config) = _S3Target;
}

class _WebDavTarget extends _SyncTarget {
  final WebDavConfig config;
  const _WebDavTarget(this.config);

  @override
  String get profileId => config.id;

  @override
  String get remotePath => config.remoteFilePath;
}

class _GitTarget extends _SyncTarget {
  final GitSyncConfig config;
  const _GitTarget(this.config);

  @override
  String get profileId => config.id;

  @override
  String get remotePath => config.filePath;
}

class _S3Target extends _SyncTarget {
  final S3SyncConfig config;
  const _S3Target(this.config);

  @override
  String get profileId => config.id;

  @override
  String get remotePath => config.objectKey;
}

final recentFilesProvider = FutureProvider<List<RecentFile>>((ref) async {
  return ref.read(recentFilesServiceProvider).getRecentFiles();
});

/// Whether the current database was opened from a cloud backend
/// (WebDAV or Git).
final openedFromCloudProvider = StateProvider<bool>((ref) => false);

final cloudOfflineModeProvider = StateProvider<bool>((ref) => false);

final cloudOfflineReasonProvider = StateProvider<String?>((ref) => null);

/// Whether the database has unsaved changes.
final isDirtyProvider = StateProvider<bool>((ref) => false);

/// Last local persistence error raised while security-locking.
final lastLockErrorProvider = StateProvider<Object?>((ref) => null);

/// Last error raised while resuming an encrypted pending cloud upload.
final lastPendingUploadErrorProvider = StateProvider<Object?>((ref) => null);
