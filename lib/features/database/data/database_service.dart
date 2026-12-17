import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:kpasslib/kpasslib.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/crypto/crypto_service.dart';
import '../../../core/crypto/kdbx_fingerprint.dart';
import 'atomic_file_store.dart';
import '../../../core/utils/logger.dart';
import '../../backup/data/backup_service.dart';
import '../../../core/utils/fuzzy_match.dart';
import '../../sync/data/sync_service.dart';
import '../../totp/data/totp_service.dart';

/// Thrown when a KDBX file cannot be parsed due to corruption or bad format.
class DatabaseCorruptedException implements Exception {
  final Object original;
  DatabaseCorruptedException(this.original);

  @override
  String toString() => 'DatabaseCorruptedException: $original';
}

/// Returns true if the exception indicates a corrupt/invalid KDBX file.
bool isCorruptionError(Object e) {
  // A parser or compatibility error does not prove the file is damaged.
  return e is FileCorruptedError;
}

/// Pre-computed lowercase text for an entry, used for fast search.

/// A search result with relevance score and match positions for highlighting.
class SearchResult {
  final KdbxEntry entry;
  final double score;
  final List<int> matchPositions;
  const SearchResult(this.entry, this.score, this.matchPositions);
}

class SyncAuditChange {
  final String type;
  final String title;
  final String? groupPath;
  final String? modifiedAt;
  final List<String> details;
  final Map<String, String> localValues;
  final Map<String, String> remoteValues;

  const SyncAuditChange({
    required this.type,
    required this.title,
    this.groupPath,
    this.modifiedAt,
    this.details = const [],
    this.localValues = const {},
    this.remoteValues = const {},
  });
}

class SyncAuditReport {
  final List<SyncAuditChange> localOnly;
  final List<SyncAuditChange> remoteOnly;
  final List<SyncAuditChange> modifiedBoth;

  const SyncAuditReport({
    required this.localOnly,
    required this.remoteOnly,
    required this.modifiedBoth,
  });

  bool get hasChanges =>
      localOnly.isNotEmpty || remoteOnly.isNotEmpty || modifiedBoth.isNotEmpty;
}

class _SearchRecord {
  final KdbxEntry entry;
  final String title;
  final String username;
  final String url;
  final String notes;
  final List<String> customFields;
  final List<String> tags;

  _SearchRecord(this.entry)
    : title = (entry.fields['Title']?.text ?? '').toLowerCase(),
      username = (entry.fields['UserName']?.text ?? '').toLowerCase(),
      url = (entry.fields['URL']?.text ?? '').toLowerCase(),
      notes = (entry.fields['Notes']?.text ?? '').toLowerCase(),
      customFields = entry.fields.entries
          .where((e) => !AppConstants.isInternalField(e.key))
          .map((e) => e.value.text.toLowerCase())
          .toList(),
      tags = (entry.tags ?? []).map((t) => t.toLowerCase()).toList();

  /// Returns the best fuzzy match score across all fields, or null if no match.
  FuzzyMatchResult? matchScore(String query) {
    final lowerQuery = query.toLowerCase();
    FuzzyMatchResult? best;

    void consider(String text) {
      final r = fuzzyMatch(text, lowerQuery);
      if (r != null && r.isMatch) {
        if (best == null || r.score > best!.score) best = r;
      }
    }

    // Primary fields
    consider(title);
    consider(username);
    consider(url);
    consider(notes);
    // Custom fields & tags
    for (final f in customFields) {
      consider(f);
    }
    for (final t in tags) {
      consider(t);
    }

    return best;
  }
}

class DatabaseService {
  final _backupService = BackupService();
  final _atomicFileStore = const AtomicFileStore();
  Future<void> _saveQueue = Future<void>.value();
  // Bumped by close() and by every open/reload/create. An in-flight open
  // that is superseded (e.g. the user locks while unlock is still running)
  // must not assign its half-opened state over the newer one.
  int _openGeneration = 0;
  KdbxDatabase? _db;
  String? _filePath;
  String? _password;
  Uint8List? _keyData;
  bool _dirty = false;
  // Incremented on every markDirty so save() can detect mutations that
  // happened while serialization was running in the background isolate.
  int _mutationCount = 0;
  Uint8List? _preloadedBytes;
  String? _preloadedFilePath;
  DateTime? _preloadedModified;
  int? _preloadedSize;
  List<KdbxEntry>? _allEntriesCache;
  Map<String, KdbxEntry>? _entryByUuid;
  List<_SearchRecord>? _searchIndex;

  /// Last known remote file metadata, used for conflict detection.
  RemoteFileInfo? _lastSyncedRemoteInfo;
  RemoteFileInfo? get lastSyncedRemoteInfo => _lastSyncedRemoteInfo;
  void setLastSyncedRemoteInfo(RemoteFileInfo? info) =>
      _lastSyncedRemoteInfo = info;

  KdbxDatabase? get db => _db;
  String? get filePath => _filePath;
  bool get isOpen => _db != null;
  bool get isDirty => _dirty;
  bool get hasKeyFile => _keyData != null;

  /// Callback invoked when dirty state changes.
  void Function(bool isDirty)? onDirtyChanged;

  void markDirty() {
    _dirty = true;
    _mutationCount++;
    // In-place edits (field/tag changes, TOTP updates) mutate live entry
    // objects without nulling the caches, so the snapshot-based search index
    // must be dropped here or searches keep matching the pre-edit text.
    _searchIndex = null;
    onDirtyChanged?.call(true);
  }

  void _ensureCacheFresh() {
    if (_allEntriesCache == null && _db != null) {
      _rebuildEntryCache();
    }
  }

  void markClean() {
    _dirty = false;
    onDirtyChanged?.call(false);
  }

  /// All entries in a flat cached list. Rebuilt on open/create/mutation.
  List<KdbxEntry> get allEntries {
    _ensureCacheFresh();
    return _allEntriesCache ?? [];
  }

  /// All unique tags across the entire database, sorted alphabetically.
  /// Computed from the cached [allEntries] list on every call so in-place tag
  /// mutations (e.g. batch tag, entry edit) are always reflected without a
  /// separate invalidation step.
  Set<String> get allTags {
    final tags = <String>{};
    for (final entry in allEntries) {
      final entryTags = entry.tags;
      if (entryTags != null) tags.addAll(entryTags);
    }
    return tags;
  }

  void _rebuildEntryCache() {
    _allEntriesCache = _db?.root.allEntries.toList();
    _entryByUuid = _allEntriesCache == null
        ? null
        : {for (final e in _allEntriesCache!) e.uuid.string: e};
    log.d(
      '[DatabaseService] _rebuildEntryCache count=${_allEntriesCache?.length}',
    );
    _searchIndex = null;
  }

  /// Upgrades TOTP secrets that only exist in this app's legacy customData
  /// keys into KeePass standard entry fields. Marks dirty so the next save
  /// persists the migration.
  void _migrateLegacyTotpFields() {
    final service = TotpService();
    var migrated = 0;
    for (final entry in allEntries) {
      if (service.migrateLegacyTotp(entry)) migrated++;
    }
    if (migrated > 0) {
      markDirty();
      log.i('Migrated $migrated legacy TOTP customData entries to fields');
    }
  }

  void _rebuildSearchIndex() {
    final entries = _allEntriesCache;
    if (entries == null) {
      _searchIndex = null;
      return;
    }
    _searchIndex = entries.map((e) => _SearchRecord(e)).toList();
  }

  void rebuildEntryCache() => _rebuildEntryCache();

  /// Drops the lowercase search index. It duplicates the text of every entry,
  /// so it is only worth keeping while a search session is actually active;
  /// the next search rebuilds it on demand.
  void clearSearchIndex() => _searchIndex = null;

  /// Returns true if the given group is the recycle bin group.
  bool isRecycleBinGroup(KdbxGroup group) {
    final recycleBinUuid = _db?.meta.recycleBinUuid;
    return recycleBinUuid != null && group.uuid == recycleBinUuid;
  }

  /// Returns true if an item is inside the recycle bin or one of its groups.
  bool isInRecycleBin(KdbxItem item) {
    final recycleBinUuid = _db?.meta.recycleBinUuid;
    if (recycleBinUuid == null) return false;

    var group = item is KdbxGroup ? item : item.parent;
    while (group != null) {
      if (group.uuid == recycleBinUuid) return true;
      group = group.parent;
    }
    return false;
  }

  /// Returns the name of the recycle bin group, or null if no recycle bin exists.
  String? get recycleBinName {
    final recycleBinUuid = _db?.meta.recycleBinUuid;
    if (recycleBinUuid == null) return null;
    final root = _db?.root;
    if (root == null) return null;
    for (final group in root.groups) {
      if (group.uuid == recycleBinUuid) return group.name;
    }
    return null;
  }

  /// Preloads file bytes into memory so openFile doesn't block on I/O.
  /// Runs in a background isolate to avoid blocking the UI.
  Future<void> preloadFile(String filePath) async {
    // Skip if already preloaded the same file
    if (_preloadedBytes != null && _preloadedFilePath == filePath) {
      log.i('File already preloaded: $filePath');
      return;
    }
    log.i('Preloading file: $filePath');
    final loaded = await Isolate.run(() async {
      final file = File(filePath);
      final stat = await file.stat();
      return (bytes: await file.readAsBytes(), stat: stat);
    });
    _preloadedBytes = loaded.bytes;
    _preloadedFilePath = filePath;
    _preloadedModified = loaded.stat.modified;
    _preloadedSize = loaded.stat.size;
  }

  /// The preloaded bytes can go stale while the unlock screen is open (e.g.
  /// a "download latest" flow rewrites the same cache path). Verify size and
  /// mtime before trusting them: opening a stale preload and saving it would
  /// overwrite the newer file while matching its remote revision.
  Future<bool> _isPreloadFresh(String filePath) async {
    if (_preloadedModified == null || _preloadedSize == null) return false;
    try {
      final stat = await File(filePath).stat();
      return stat.size == _preloadedSize && stat.modified == _preloadedModified;
    } catch (_) {
      return false;
    }
  }

  /// Loads a KDBX database in a background isolate to avoid blocking the UI.
  /// The isolate initializes its own crypto engine (FFI if available, pure Dart fallback).
  static Future<KdbxDatabase> _loadDatabase(
    Uint8List bytes,
    String password, {
    Uint8List? keyData,
    required String operation,
  }) async {
    final fingerprint = kdbxFingerprint(bytes);
    final (backend, result) = await Isolate.run<(String, Object)>(() async {
      CryptoService.initialize();
      final backend = Crypto.engine.runtimeType.toString();
      try {
        final credentials = KdbxCredentials(
          password: ProtectedData.fromString(password),
          keyData: keyData,
        );
        final db = await KdbxDatabase.fromBytes(
          data: bytes,
          credentials: credentials,
        );
        _detachHeaderByteViews(db.header);
        return (backend, db);
      } catch (error, stackTrace) {
        return (backend, AsyncError(error, stackTrace));
      }
    });
    final details =
        '[KDBX] operation=$operation backend=$backend '
        'keyFileProvided=${keyData != null} bytes=${bytes.length} '
        'sha256=${fingerprint ?? 'unavailable'}';
    if (result is AsyncError) {
      final stage = _loadFailureStage(result.error, result.stackTrace);
      log.w(
        '$details result=failed stage=$stage error=${result.error.runtimeType}',
      );
      Error.throwWithStackTrace(result.error, result.stackTrace);
    }
    log.i('$details result=ok');
    return result as KdbxDatabase;
  }

  // kpasslib parses these fields as views. Copy only the fields whose buffers
  // extend beyond the field so the encoded vault and decoded payload can be
  // collected while the parsed database stays open.
  static void _detachHeaderByteViews(KdbxHeader header) {
    Uint8List? detach(Uint8List? field) {
      if (field == null || field.buffer.lengthInBytes == field.lengthInBytes) {
        return field;
      }
      return Uint8List.fromList(field);
    }

    header.masterSeed = detach(header.masterSeed);
    header.transformSeed = detach(header.transformSeed);
    header.encryptionIV = detach(header.encryptionIV);
    header.protectedStreamKey = detach(header.protectedStreamKey);
    header.streamStartBytes = detach(header.streamStartBytes);
  }

  static String _loadFailureStage(Object error, StackTrace stackTrace) {
    if (error is FileCorruptedError &&
        error.message == 'File corrupted: header hash mismatch') {
      return 'header-integrity';
    }
    final frames = stackTrace.toString();
    if (frames.contains('KdbxHeader.fromBytes')) return 'header-read';
    if (frames.contains('KdbxHeader.computeKeysV4')) return 'key-derivation';
    if (frames.contains('HmacBlockTransform.decrypt') ||
        frames.contains('KdbxHeader.readInnerHeader') ||
        frames.contains('KdbxDatabase._transformData') ||
        frames.contains('KdbxDatabase._xmlToDB') ||
        frames.contains('XmlDocument.parse') ||
        frames.contains('GZipDecoder.decodeBytes')) {
      return 'payload-read';
    }
    if (error is InvalidCredentialsError) {
      if (frames.contains('KdbxDatabase._loadV4')) {
        return 'header-authentication';
      }
      if (frames.contains('KdbxDatabase._loadV3')) {
        return 'payload-authentication';
      }
    }
    return 'kdbx-load';
  }

  /// Validates serialized KDBX bytes without mutating the active service.
  static Future<void> validateBytes(
    Uint8List bytes,
    String password, {
    Uint8List? keyData,
  }) async {
    await _loadDatabase(
      bytes,
      password,
      keyData: keyData,
      operation: 'validate',
    );
  }

  Future<KdbxDatabase> openFile(
    String filePath,
    String password, {
    Uint8List? keyData,
  }) async {
    final generation = ++_openGeneration;
    log.i('Opening database: $filePath');
    // Recover any interrupted atomic write before reading the target path.
    final recovered = await _recoverInterruptedWrite(
      filePath,
      password,
      keyData: keyData,
    );
    _checkOpenGeneration(generation);
    // Preload is only safe when it matches this path, recovery did not
    // rewrite the file underneath, and the file has not been changed on disk
    // since the preload was taken.
    final canUsePreload =
        !recovered &&
        _preloadedBytes != null &&
        _preloadedFilePath == filePath &&
        await _isPreloadFresh(filePath);
    final bytes = canUsePreload
        ? _preloadedBytes!
        : await File(filePath).readAsBytes();
    _checkOpenGeneration(generation);
    _preloadedBytes = null;
    _preloadedFilePath = null;
    log.i(
      'Database bytes loaded: $filePath, ${bytes.length} bytes'
      '${canUsePreload ? ' (preloaded)' : ''}',
    );
    try {
      final db = await _loadDatabase(
        bytes,
        password,
        keyData: keyData,
        operation: canUsePreload ? 'open-preload' : 'open-disk',
      );
      _checkOpenGeneration(generation);
      _db = db;
    } catch (e, st) {
      if (isCorruptionError(e)) {
        log.e('Database file corrupted: $filePath', error: e, stackTrace: st);
        throw DatabaseCorruptedException(e);
      }
      log.e('Database open failed: $filePath', error: e, stackTrace: st);
      rethrow;
    }
    _filePath = filePath;
    _password = password;
    _keyData = keyData;
    markClean();
    _localizeRecycleBin();
    _rebuildEntryCache();
    _migrateLegacyTotpFields();
    log.i('Database opened, entries: ${_allEntriesCache!.length}');
    return _db!;
  }

  /// Best-effort recovery for an interrupted [AtomicFileStore.commit].
  /// Returns true if the target file was replaced from a recovery candidate.
  Future<bool> _recoverInterruptedWrite(
    String filePath,
    String password, {
    Uint8List? keyData,
  }) async {
    final pending = await _atomicFileStore.readPending(filePath);
    if (pending == null) return false;

    log.w(
      'Interrupted write detected for $filePath (stage=${pending.stage}); '
      'attempting recovery',
    );

    final candidates = await _atomicFileStore.candidates(filePath);
    // Prefer target, then rollback (previous good), then temp (new write).
    AtomicRecoveryCandidate? pick(String path) =>
        candidates.where((c) => c.path == path).firstOrNull;
    final ordered = <AtomicRecoveryCandidate>[
      ?pick(pending.target),
      ?pick(pending.rollback),
      ?pick(pending.temp),
    ];

    for (final candidate in ordered) {
      try {
        final bytes = await File(candidate.path).readAsBytes();
        await validateBytes(bytes, password, keyData: keyData);
        var rewritten = false;
        if (candidate.path != filePath) {
          await File(candidate.path).copy(filePath);
          rewritten = true;
          log.i('Recovered database from ${candidate.path}');
        } else {
          log.i('Target file already valid after interrupted write');
        }
        await _atomicFileStore.discardPending(filePath);
        return rewritten;
      } catch (e) {
        log.w('Recovery candidate failed: ${candidate.path}', error: e);
      }
    }

    log.e(
      'Unable to recover a valid database from interrupted write artifacts '
      'for $filePath',
    );
    // Leave artifacts in place for manual recovery / backup restore.
    return false;
  }

  Future<KdbxDatabase> createDatabase(
    String name,
    String password,
    String filePath, {
    Uint8List? keyData,
  }) async {
    final generation = ++_openGeneration;
    log.i('Creating database: $name -> $filePath');
    final credentials = KdbxCredentials(
      password: ProtectedData.fromString(password),
      keyData: keyData,
    );
    _db = KdbxDatabase.create(credentials: credentials, name: name);
    _filePath = filePath;
    _password = password;
    _keyData = keyData;
    markDirty();
    _localizeRecycleBin();
    _rebuildEntryCache();
    await save();
    _checkOpenGeneration(generation);
    log.i('Database created successfully');
    return _db!;
  }

  Future<KdbxDatabase> reloadFromBytes(
    Uint8List bytes, {
    String? password,
  }) async {
    final pw = password ?? _password;
    if (pw == null) throw Exception('no_password_cannot_reload');
    final generation = ++_openGeneration;
    final keyDataAtStart = _keyData;
    final db = await _loadDatabase(
      bytes,
      pw,
      keyData: keyDataAtStart,
      operation: 'reload',
    );
    _checkOpenGeneration(generation);
    _db = db;
    _password = pw;
    // Keep the database dirty until the reloaded content is actually
    // persisted: if the following save() fails, close()/auto-save must still
    // see the pending change instead of silently dropping the restore.
    markDirty();
    _localizeRecycleBin();
    _rebuildEntryCache();
    _migrateLegacyTotpFields();
    return _db!;
  }

  /// Throws when [generation] is no longer current, i.e. close() ran or
  /// another open/reload/create superseded this one while awaiting.
  void _checkOpenGeneration(int generation) {
    if (generation != _openGeneration) {
      throw StateError('database_open_superseded');
    }
  }

  void _localizeRecycleBin() {
    // Intentionally no-op: localizing the recycle bin name on every open
    // causes unnecessary dirty state and sync conflicts for bilingual users.
  }

  /// Saves the database to disk and returns the serialized bytes.
  /// Serialization runs on the calling isolate (see [_saveOnce]); concurrent
  /// saves are serialized via [_saveQueue].
  /// Returns the serialized bytes so callers can reuse them (e.g. for cloud upload).
  Future<Uint8List> save() {
    final completer = Completer<Uint8List>();
    _saveQueue = _saveQueue.then((_) => null, onError: (_) => null).then((
      _,
    ) async {
      try {
        completer.complete(await _saveOnce());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    });
    return completer.future;
  }

  Future<Uint8List> _saveOnce() async {
    final db = _db;
    final path = _filePath;
    final password = _password;
    // A queued save can start after close() cleared the state. Fail loudly so
    // callers never mistake empty bytes for a successful save (an empty result
    // must never reach a cloud upload).
    if (db == null || path == null || password == null) {
      throw StateError('Cannot save: database is closed');
    }
    log.i('Saving database: $path');
    final mutationCountAtStart = _mutationCount;
    // Serialize on the main isolate. KdbxDatabase graphs (and any enclosing
    // service state captured by a closure) are not reliably sendable to a
    // background isolate; Isolate.run previously failed with:
    // "Illegal argument in isolate message: object is unsendable ... _Future".
    // KDF/crypto inside kpasslib is already async, so the UI can still yield.
    // kpasslib's save() already returns a freshly built Uint8List; copying it
    // again via Uint8List.fromList would double the whole database in memory.
    final saved = await db.save();
    final bytes = saved is Uint8List ? saved : Uint8List.fromList(saved);
    await _loadDatabase(
      bytes,
      password,
      keyData: _keyData,
      operation: 'save-validate',
    );
    final commit = await _atomicFileStore.commit(
      path,
      bytes,
      backup: () async {
        if (await _backupService.isAutoBackupEnabled()) {
          final backup = await _backupService.createBackup(path);
          if (backup == null) {
            throw const FileSystemException('Unable to create database backup');
          }
        }
      },
    );
    await _logSavedFileFingerprint(commit);
    if (_mutationCount == mutationCountAtStart) {
      markClean();
    } else {
      log.i('Database mutated during save, keeping dirty flag');
    }
    log.i('Database saved (${bytes.length} bytes)');
    return bytes;
  }

  /// Serializes the database to bytes without writing to disk.
  Future<Uint8List> saveToBytes() async {
    if (_db == null) return Uint8List(0);
    final saved = await _db!.save();
    return saved is Uint8List ? saved : Uint8List.fromList(saved);
  }

  Future<void> saveAs(String newPath) async {
    // Serialize first so the previous good file on disk is not left half
    // committed when serialization fails.
    final bytes = await saveToBytes();
    if (_db == null) return;
    await _loadDatabase(
      bytes,
      _password!,
      keyData: _keyData,
      operation: 'save-as-validate',
    );
    final commit = await _atomicFileStore.commit(
      newPath,
      bytes,
      backup: () async {
        if (await _backupService.isAutoBackupEnabled()) {
          final backup = await _backupService.createBackup(newPath);
          if (backup == null) {
            throw const FileSystemException('Unable to create database backup');
          }
        }
      },
    );
    await _logSavedFileFingerprint(commit);
    _filePath = newPath;
    markClean();
    // The caller checks whether the path actually changed (via a captured
    // previous path) and decides how to handle the session; the service only
    // guarantees the new file is committed and the in-memory path updated.
  }

  static Future<void> _logSavedFileFingerprint(
    AtomicCommitResult commit,
  ) async {
    const prefix = '[KDBX] operation=save-readback';
    try {
      final actual = await readKdbxFingerprint(commit.path);
      final details =
          '$prefix sha256=${actual ?? 'unavailable'} '
          'expectedSha256=${commit.sha256}';
      if (actual == commit.sha256) {
        log.i('$details result=match');
      } else {
        log.w('$details result=mismatch');
      }
    } on FileSystemException catch (error) {
      log.w('$prefix result=unavailable error=${error.runtimeType}');
    }
  }

  KdbxGroup createGroup(KdbxGroup parent, String name) {
    final group = _db!.createGroup(parent: parent, name: name);
    markDirty();
    return group;
  }

  KdbxEntry createEntry(KdbxGroup parent) {
    final entry = _db!.createEntry(parent: parent);
    entry.times = KdbxTimes.fromTime();
    _allEntriesCache = null;
    // Callers mark the database dirty after populating the new entry.
    return entry;
  }

  void deleteItem(KdbxItem item) {
    _db!.remove(item);
    _allEntriesCache = null;
    markDirty();
  }

  /// Permanently discards an item (no recycle bin). Used when abandoning a
  /// never-saved draft entry so it does not pollute the recycle bin.
  void discardItem(KdbxItem item) {
    if (_db == null) return;
    _db!.move(item: item, target: null);
    _allEntriesCache = null;
  }

  /// Permanently removes the contents of the recycle bin, keeping the bin.
  void emptyRecycleBin(KdbxGroup group) {
    if (_db == null || !isRecycleBinGroup(group)) return;
    final items = <KdbxItem>[...group.entries, ...group.groups];
    if (items.isEmpty) return;
    for (final item in items) {
      discardItem(item);
    }
    markDirty();
  }

  /// Restores an item from the recycle bin to its previous parent group.
  /// Returns true if restored successfully, false if previous parent not found.
  bool restoreItem(KdbxItem item) {
    if (_db == null) return false;
    final prevUuid = item.previousParent;
    if (prevUuid == null) return false;
    final target = _db!.getGroup(uuid: prevUuid);
    if (target == null) return false;
    _db!.move(item: item, target: target);
    _allEntriesCache = null;
    markDirty();
    return true;
  }

  void moveItem(KdbxItem item, KdbxGroup target) {
    _db!.move(item: item, target: target);
    _allEntriesCache = null;
    markDirty();
  }

  KdbxEntry? findEntryByUuid(KdbxUuid uuid) {
    if (_db == null) return null;
    _ensureCacheFresh();
    final entry = _entryByUuid?[uuid.string];
    if (entry == null) {
      log.w(
        '[DatabaseService] findEntryByUuid MISS uuid=${uuid.string} cacheSize=${_allEntriesCache?.length}',
      );
    }
    return entry;
  }

  /// Searches all entries for [query], returning matches ranked by relevance.
  /// When [limit] is provided, at most [limit] top-scoring results are
  /// returned. All matches are scored first so truncation keeps the best
  /// matches regardless of their position in the vault.
  List<SearchResult> search(String query, {int? limit}) {
    if (_db == null || query.isEmpty) return [];
    // Ensure the entry cache is fresh before (re)building the search index.
    // markDirty drops _searchIndex on every mutation, so an explicit cache
    // check here guarantees the index reflects current state.
    _ensureCacheFresh();
    if (_searchIndex == null) {
      log.d('[DatabaseService] building search index lazily');
      _rebuildSearchIndex();
    }
    final index = _searchIndex ?? const <_SearchRecord>[];
    final results = <SearchResult>[];
    for (final record in index) {
      final match = record.matchScore(query);
      if (match != null && match.isMatch) {
        results.add(SearchResult(record.entry, match.score, match.positions));
      }
    }
    results.sort((a, b) => b.score.compareTo(a.score));
    if (limit != null && results.length > limit) {
      results.removeRange(limit, results.length);
    }
    return results;
  }

  KdbxGroup? findGroupByPath(String path) {
    if (_db == null || path.isEmpty) return _db?.root;
    final segments = path.split('/');
    KdbxGroup? current = _db!.root;
    for (final segment in segments) {
      if (segment.isEmpty) continue;
      current = current?.groups.where((g) => g.name == segment).firstOrNull;
      if (current == null) {
        log.w(
          '[DatabaseService] findGroupByPath MISS path="$path" failed at segment="$segment"',
        );
        return null;
      }
    }
    return current;
  }

  String getGroupPath(KdbxGroup group, {KdbxGroup? root}) {
    final parts = <String>[];
    final effectiveRoot = root ?? _db?.root;
    KdbxGroup? current = group;
    while (current != null && current != effectiveRoot) {
      parts.add(current.name);
      current = current.parent;
    }
    return parts.reversed.join('/');
  }

  SyncAuditReport buildSyncAuditReport(KdbxDatabase remoteDb) {
    final localMap = {for (final entry in allEntries) entry.uuid.string: entry};
    final remoteEntries = remoteDb.root.allEntries.toList();
    final remoteMap = {
      for (final entry in remoteEntries) entry.uuid.string: entry,
    };

    final localOnly = <SyncAuditChange>[];
    final remoteOnly = <SyncAuditChange>[];
    final modifiedBoth = <SyncAuditChange>[];

    for (final entry in allEntries) {
      final remoteEntry = remoteMap[entry.uuid.string];
      if (remoteEntry == null) {
        localOnly.add(_buildChange('local_only', entry, root: _db?.root));
        continue;
      }
      final diff = _entryDiffDetails(entry, remoteEntry);
      final details = diff.details;
      if (details.isNotEmpty) {
        modifiedBoth.add(
          _buildChange(
            'modified_both',
            entry,
            root: _db?.root,
            details: details,
            localValues: diff.localValues,
            remoteValues: diff.remoteValues,
          ),
        );
      }
    }

    for (final entry in remoteEntries) {
      if (!localMap.containsKey(entry.uuid.string)) {
        remoteOnly.add(_buildChange('remote_only', entry, root: remoteDb.root));
      }
    }

    return SyncAuditReport(
      localOnly: localOnly,
      remoteOnly: remoteOnly,
      modifiedBoth: modifiedBoth,
    );
  }

  Future<SyncAuditReport> buildSyncAuditReportFromBytes(
    Uint8List remoteBytes,
  ) async {
    if (_db == null || _password == null) {
      throw Exception('database_not_open');
    }
    final remoteDb = await _loadDatabase(
      remoteBytes,
      _password!,
      keyData: _keyData,
      operation: 'sync-audit',
    );
    return buildSyncAuditReport(remoteDb);
  }

  SyncAuditChange _buildChange(
    String type,
    KdbxEntry entry, {
    KdbxGroup? root,
    List<String> details = const [],
    Map<String, String> localValues = const {},
    Map<String, String> remoteValues = const {},
  }) {
    final title = entry.fields['Title']?.text ?? '(Untitled)';
    final groupPath = entry.parent != null
        ? getGroupPath(entry.parent!, root: root)
        : '';
    final modifiedAt = entry.times.modification.time?.toIso8601String();
    return SyncAuditChange(
      type: type,
      title: title,
      groupPath: groupPath,
      modifiedAt: modifiedAt,
      details: details,
      localValues: localValues,
      remoteValues: remoteValues,
    );
  }

  /// Placeholder shown in sync-audit UI instead of secret field values.
  /// Never put plaintext protected values into [SyncAuditChange].
  static const maskedAuditValue = '••••••';

  static bool _isSensitiveField(String key, KdbxTextField? field) {
    return key == 'Password' || field is ProtectedTextField;
  }

  ({
    List<String> details,
    Map<String, String> localValues,
    Map<String, String> remoteValues,
  })
  _entryDiffDetails(KdbxEntry local, KdbxEntry remote) {
    final details = <String>[];
    final localValues = <String, String>{};
    final remoteValues = <String, String>{};
    final keys = <String>{...local.fields.keys, ...remote.fields.keys}.toList()
      ..sort();
    for (final key in keys) {
      final localField = local.fields[key];
      final remoteField = remote.fields[key];
      final localValue = localField?.text ?? '';
      final remoteValue = remoteField?.text ?? '';
      if (localValue != remoteValue) {
        details.add('Field:$key');
        final sensitive =
            _isSensitiveField(key, localField) ||
            _isSensitiveField(key, remoteField);
        localValues[key] = sensitive
            ? (localValue.isEmpty ? '' : maskedAuditValue)
            : localValue;
        remoteValues[key] = sensitive
            ? (remoteValue.isEmpty ? '' : maskedAuditValue)
            : remoteValue;
      }
    }

    final localTags = (local.tags ?? []).toSet();
    final remoteTags = (remote.tags ?? []).toSet();
    if (localTags.length != remoteTags.length ||
        !localTags.containsAll(remoteTags)) {
      details.add('Tags');
      localValues['Tags'] = localTags.join(', ');
      remoteValues['Tags'] = remoteTags.join(', ');
    }

    final localAttachments = local.binaries.keys.toSet();
    final remoteAttachments = remote.binaries.keys.toSet();
    if (localAttachments.length != remoteAttachments.length ||
        !localAttachments.containsAll(remoteAttachments)) {
      details.add('Attachments');
      localValues['Attachments'] = localAttachments.join(', ');
      remoteValues['Attachments'] = remoteAttachments.join(', ');
    }

    if (local.history.length != remote.history.length) {
      details.add('History');
      localValues['History'] = '${local.history.length}';
      remoteValues['History'] = '${remote.history.length}';
    }

    final localModified = local.times.modification.time;
    final remoteModified = remote.times.modification.time;
    if (localModified != remoteModified) {
      details.add('ModifiedTime');
      localValues['ModifiedTime'] = localModified?.toIso8601String() ?? '';
      remoteValues['ModifiedTime'] = remoteModified?.toIso8601String() ?? '';
    }

    return (
      details: details,
      localValues: localValues,
      remoteValues: remoteValues,
    );
  }

  static bool _constantTimeEquals(String a, String b) {
    final aBytes = a.codeUnits;
    final bBytes = b.codeUnits;
    var difference = aBytes.length ^ bBytes.length;
    final maxLen = aBytes.length > bBytes.length
        ? aBytes.length
        : bBytes.length;
    for (var i = 0; i < maxLen; i++) {
      final av = i < aBytes.length ? aBytes[i] : 0;
      final bv = i < bBytes.length ? bBytes[i] : 0;
      difference |= av ^ bv;
    }
    return difference == 0;
  }

  /// Changes the master password of the currently open database.
  /// Throws [InvalidCredentialsError] if [oldPassword] is incorrect.
  /// Does NOT save to disk — caller should invoke save() afterwards.
  /// Returns a rollback callback for use if the local save fails.
  /// If [updateKeyFile] is true, [newKeyData] will be used (null means remove key file).
  /// If [updateKeyFile] is false, the existing key file is preserved.
  void Function() changePassword(
    String oldPassword,
    String newPassword, {
    bool updateKeyFile = false,
    Uint8List? newKeyData,
  }) {
    final db = _db;
    if (db == null) throw Exception('database_not_open');
    if (!_constantTimeEquals(_password ?? '', oldPassword)) {
      throw const InvalidCredentialsError('invalid key');
    }
    final previousCredentials = db.header.credentials;
    final previousKeyData = _keyData;
    final wasDirty = isDirty;
    final keyData = updateKeyFile ? newKeyData : previousKeyData;
    final credentials = KdbxCredentials(
      password: ProtectedData.fromString(newPassword),
      keyData: keyData,
    );
    db.header.credentials = credentials;
    _password = newPassword;
    _keyData = keyData;
    markDirty();
    final changeMutation = _mutationCount;
    log.i('Master password changed');
    return () {
      if (!identical(_db, db) ||
          !identical(db.header.credentials, credentials)) {
        return;
      }
      db.header.credentials = previousCredentials;
      _password = oldPassword;
      _keyData = previousKeyData;
      if (!wasDirty && _mutationCount == changeMutation) {
        markClean();
      }
    };
  }

  void close() {
    log.i('Database closed: $_filePath');
    _openGeneration++;
    _db = null;
    _filePath = null;
    _password = null;
    _keyData = null;
    if (_dirty) markClean();
    _lastSyncedRemoteInfo = null;
    _preloadedBytes = null;
    _preloadedFilePath = null;
    _preloadedModified = null;
    _preloadedSize = null;
    _allEntriesCache = null;
    _entryByUuid = null;
    _searchIndex = null;
  }
}
