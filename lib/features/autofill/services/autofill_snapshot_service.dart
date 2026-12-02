import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';

import '../../../core/utils/logger.dart';
import '../../database/data/database_service.dart';
import '../data/autofill_credential_snapshot.dart';
import '../data/autofill_matcher.dart';

const _appGroupId = 'group.com.keestone.keestone';
const _channel = MethodChannel('com.keestone.keestone/app_group');
const _snapshotFileName = 'keestone_autofill_snapshot.bin';

/// Android only: the AES key next to the snapshot file so the Kotlin
/// AutofillService can decrypt it without going through the (often frozen)
/// Dart engine. App-private directory, same uid — not readable by others.
const _androidKeyFileName = 'keestone_autofill_snapshot.key';
const _keyStorageKey = 'autofill_snapshot_key';
const _keyStorage = FlutterSecureStorage(
  iOptions: IOSOptions(
    groupId: _appGroupId,
    accessibility: KeychainAccessibility.first_unlock,
  ),
);

/// Builds the iOS autofill credential snapshot from the open vault, encrypts it
/// with AES-GCM, and writes it to the shared App Group container; the native
/// Credential Provider Extension reads + decrypts it (CryptoKit) to fill.
///
/// The snapshot is the *only* credential material that leaves the main app's
/// memory: it contains just the fields autofill needs, and is deleted on lock.
class AutofillSnapshotService {
  /// Writes a fresh snapshot for the currently open [service].
  ///
  /// iOS: App Group container (read by the Credential Provider Extension).
  /// Android: app files directory, read directly by the native autofill service.
  Future<void> writeFor(DatabaseService service) async {
    if (!service.isOpen) return;
    String? filePath;
    if (Platform.isIOS) {
      String? containerPath;
      try {
        containerPath = await _channel.invokeMethod<String>('getContainerPath');
      } catch (e) {
        log.w(
          'app_group.getContainerPath failed (iOS App Group not configured?)',
          error: e,
        );
        return;
      }
      if (containerPath == null) return;
      filePath = _joinPath(containerPath, _snapshotFileName);
    } else if (Platform.isAndroid) {
      try {
        final dir = await getApplicationSupportDirectory();
        filePath = _joinPath(dir.path, _snapshotFileName);
      } catch (e) {
        log.w('getApplicationSupportDirectory failed', error: e);
        rethrow;
      }
    } else {
      return;
    }

    final snapshot = buildSnapshot(
      service,
      includeAndroidAssociations: Platform.isAndroid,
    );
    if (snapshot.entries.isEmpty && Platform.isIOS) {
      await delete(reason: 'empty');
      return;
    }

    try {
      final clearText = Uint8List.fromList(
        utf8.encode(snapshot.toUtf8JsonString()),
      );
      final key = await _getOrCreateKey();
      final cipher = AesGcm.with256bits();
      final secretKey = SecretKey(key);
      final box = await cipher.encrypt(clearText, secretKey: secretKey);
      final combined = box.concatenation();
      final wrapped = AutofillSnapshotFile.wrap(Uint8List.fromList(combined));
      if (Platform.isIOS) {
        await _channel.invokeMethod('writeFile', {
          'path': filePath,
          'bytes': wrapped,
        });
      } else {
        final file = File(filePath);
        await file.parent.create(recursive: true);
        final keyFile = File(_joinPath(file.parent.path, _androidKeyFileName));
        await _replaceAndroidFile(keyFile, key);
        await _replaceAndroidFile(file, wrapped);
        log.i(
          '[Android Autofill] ${DateTime.now().toUtc().toIso8601String()} '
          'snapshot written entries=${snapshot.entries.length}',
        );
      }
    } catch (e, st) {
      log.e('Autofill snapshot write failed', error: e, stackTrace: st);
      if (Platform.isAndroid) rethrow;
    }
  }

  Future<void> _replaceAndroidFile(File destination, List<int> bytes) async {
    final temporary = File('${destination.path}.tmp');
    try {
      await temporary.writeAsBytes(bytes, flush: true);
      await temporary.rename(destination.path);
    } finally {
      if (await temporary.exists()) await temporary.delete();
    }
  }

  /// Deletes the snapshot (called on lock/close so no credentials linger).
  Future<void> delete({String reason = 'disabled'}) async {
    try {
      if (Platform.isIOS) {
        final containerPath = await _channel.invokeMethod<String>(
          'getContainerPath',
        );
        if (containerPath == null) return;
        await _channel.invokeMethod('deleteFile', {
          'path': _joinPath(containerPath, _snapshotFileName),
        });
      } else if (Platform.isAndroid) {
        final dir = await getApplicationSupportDirectory();
        final file = File(_joinPath(dir.path, _snapshotFileName));
        final hadSnapshot = await file.exists();
        if (hadSnapshot) await file.delete();
        final keyFile = File(_joinPath(dir.path, _androidKeyFileName));
        if (await keyFile.exists()) await keyFile.delete();
        for (final path in [file.path, keyFile.path]) {
          final temporary = File('$path.tmp');
          if (await temporary.exists()) await temporary.delete();
        }
        log.i(
          '[Android Autofill] ${DateTime.now().toUtc().toIso8601String()} '
          'snapshot cleanup reason=$reason result=${hadSnapshot ? 'deleted' : 'missing'}',
        );
      }
    } catch (_) {
      if (Platform.isAndroid) {
        log.w(
          '[Android Autofill] ${DateTime.now().toUtc().toIso8601String()} '
          'snapshot cleanup reason=$reason result=failed',
        );
      }
    }
  }

  // ── Pure helpers ───────────────────────────────────────────────────────────

  static final _numberedUrl = RegExp(r'^URL_[1-9][0-9]*$');
  static final _applicationField = RegExp(r'^AndroidApp(_[1-9][0-9]*)?$');
  static final _packageName = RegExp(
    r'^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+$',
  );
  static final _fingerprint = RegExp(r'^[0-9A-F]{64}$');

  @visibleForTesting
  static AutofillSnapshot buildSnapshot(
    DatabaseService service, {
    bool includeAndroidAssociations = false,
  }) {
    final now = DateTime.now().millisecondsSinceEpoch;
    final entries = <AutofillSnapshotEntry>[];
    for (final entry in service.allEntries) {
      if (service.isInRecycleBin(entry)) continue;
      final title = entry.fields['Title']?.text ?? '';
      final username = entry.fields['UserName']?.text ?? '';
      final password = entry.fields['Password']?.text ?? '';
      final urlRaw = entry.fields['URL']?.text ?? '';
      if (password.isEmpty && username.isEmpty && title.isEmpty) continue;
      final tokens = AutofillMatcher.parseUrlField(urlRaw);
      final domains = <String>{};
      final packageIds = <String>{};
      final packageSignatures = <String, Set<String>>{};
      for (final t in tokens) {
        if (t.isPackage) {
          packageIds.add(t.value);
        } else {
          domains.add(t.value);
        }
      }
      if (includeAndroidAssociations) {
        for (final field in entry.fields.entries) {
          if (_numberedUrl.hasMatch(field.key)) {
            domains.addAll(
              AutofillMatcher.parseUrlField(field.value.text)
                  .where((token) => !token.isPackage)
                  .map((token) => token.value),
            );
          }
          final application = _applicationField.firstMatch(field.key);
          if (application == null) continue;
          final packageId = field.value.text.trim();
          if (!_packageName.hasMatch(packageId)) continue;
          final suffix = application.group(1) ?? '';
          final signature =
              entry.fields['AndroidApp Signature$suffix']?.text.trim() ?? '';
          if (signature.isEmpty) {
            packageIds.add(packageId);
          } else {
            final fingerprints = packageSignatures.putIfAbsent(
              packageId,
              () => {},
            );
            fingerprints.addAll(
              signature
                  .split('##SIG##')
                  .map(
                    (value) => value.trim().replaceAll(':', '').toUpperCase(),
                  )
                  .where(_fingerprint.hasMatch),
            );
          }
        }
        packageIds.removeAll(packageSignatures.keys);
      }
      entries.add(
        AutofillSnapshotEntry(
          uuid: entry.uuid.string,
          title: title,
          username: username,
          password: password,
          domains: domains.toList(),
          packageIds: packageIds.toList(),
          packageSignatures: packageSignatures.map(
            (id, values) => MapEntry(id, values.toList()),
          ),
        ),
      );
    }
    return AutofillSnapshot(
      version: AutofillSnapshot.currentVersion,
      createdAt: now,
      entries: entries,
    );
  }

  Future<Uint8List> _getOrCreateKey() async {
    final existing = await _keyStorage.read(key: _keyStorageKey);
    if (existing != null && existing.isNotEmpty) {
      final bytes = base64Decode(existing);
      if (bytes.length == 32) return Uint8List.fromList(bytes);
    }
    final key = Uint8List.fromList(
      List<int>.generate(32, (_) => _random.nextInt(256)),
    );
    await _keyStorage.write(key: _keyStorageKey, value: base64Encode(key));
    return key;
  }

  static String _joinPath(String dir, String name) {
    if (dir.endsWith('/')) return '$dir$name';
    return '$dir/$name';
  }

  static final _random = Random.secure();
}

final autofillSnapshotServiceProvider = Provider<AutofillSnapshotService?>(
  (ref) =>
      Platform.isAndroid || Platform.isIOS ? AutofillSnapshotService() : null,
);
