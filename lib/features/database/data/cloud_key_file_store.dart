import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/dart.dart';

import '../../../core/utils/logger.dart';
import '../../../core/utils/password_encryptor.dart';
import '../../../core/utils/secure_storage_helper.dart';

/// Opt-in copies of cloud vault key files kept in this device's secure store.
class CloudKeyFileStore {
  static const _storage = SecureStorageHelper();

  const CloudKeyFileStore();

  Future<({Uint8List bytes, String? name})?> load(
    String cachePath, {
    String? profileId,
  }) async {
    final encrypted = await _storage.read(
      key: _storageKey(cachePath, profileId),
    );
    if (encrypted == null) return null;
    final encryptor = PasswordEncryptor();
    if (!encryptor.isEncrypted(encrypted)) return null;
    try {
      final payload = jsonDecode(await encryptor.decrypt(encrypted));
      if (payload case {
        'bytes': final String bytes,
        'name': final String? name,
      }) {
        return (bytes: base64Decode(bytes), name: name);
      }
    } on FormatException {
      log.w('Remembered cloud key file has an invalid format');
    } on PasswordDecryptionException {
      log.w('Could not decrypt remembered cloud key file');
    }
    return null;
  }

  Future<void> save(
    String cachePath,
    Uint8List bytes,
    String? name, {
    String? profileId,
  }) async {
    final encrypted = await PasswordEncryptor().encrypt(
      jsonEncode({'bytes': base64Encode(bytes), 'name': name}),
    );
    await _storage.write(
      key: _storageKey(cachePath, profileId),
      value: encrypted,
      allowDeleteOnRetry: false,
    );
  }

  Future<void> forget(String cachePath, {String? profileId}) => _storage.write(
    key: _storageKey(cachePath, profileId),
    value: null,
    allowDeleteOnRetry: false,
  );

  String _storageKey(String cachePath, String? profileId) {
    final identity = jsonEncode([cachePath, profileId]);
    final digest = const DartSha256().hashSync(utf8.encode(identity));
    return 'cloud_key_file_${base64UrlEncode(digest.bytes)}';
  }
}
