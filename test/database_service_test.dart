import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kpasslib/kpasslib.dart';
import 'package:keestone/core/crypto/crypto_service.dart';
import 'package:keestone/core/crypto/kdbx_fingerprint.dart';
import 'package:keestone/features/autofill/services/autofill_snapshot_service.dart';
import 'package:keestone/features/database/data/csv_service.dart';
import 'package:keestone/features/database/data/database_service.dart';
import 'package:keestone/features/settings/data/webdav_config.dart';
import 'package:keestone/features/sync/data/sync_service.dart';
import 'package:logger/logger.dart';

class _LoopbackHttpOverrides extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DatabaseService lifecycle and search', () {
    late Directory directory;
    late String databasePath;
    late DatabaseService service;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('keestone_database_');
      databasePath = '${directory.path}${Platform.pathSeparator}vault.kdbx';
      service = DatabaseService();
    });

    tearDown(() async {
      if (service.isOpen) service.close();
      if (await directory.exists()) await directory.delete(recursive: true);
    });

    test('empties the recycle bin including nested groups', () async {
      await service.createDatabase('Test vault', 'test-password', databasePath);
      final root = service.db!.root;
      final keep = service.createEntry(root);
      final deleted = service.createEntry(root);
      service.deleteItem(deleted);
      final bin = root.groups.singleWhere(service.isRecycleBinGroup);
      final nested = service.createGroup(bin, 'Nested');
      service.createEntry(nested);
      expect(service.allEntries, hasLength(3));
      service.markClean();

      service.emptyRecycleBin(bin);

      expect(bin.entries, isEmpty);
      expect(bin.groups, isEmpty);
      expect(root.groups, contains(bin));
      expect(service.allEntries, [keep]);
      expect(service.isDirty, isTrue);
      final bytes = await service.saveToBytes();
      await File(databasePath).writeAsBytes(bytes, flush: true);
      service.close();
      await service.openFile(databasePath, 'test-password');
      final reopenedBin = service.db!.root.groups.singleWhere(
        service.isRecycleBinGroup,
      );
      expect(reopenedBin.entries, isEmpty);
      expect(reopenedBin.groups, isEmpty);
      expect(service.allEntries, hasLength(1));
    });

    test('Android autofill reads KeePassDX associations and keeps signature constraints', () async {
      await service.createDatabase('Test vault', 'test-password', databasePath);
      final entry = service.createEntry(service.db!.root);
      final fingerprint = List.filled(32, 'ab').join(':');
      for (final field in {
        'Title': 'Imported login',
        'URL': 'https://example.com;androidapp://com.example.signed',
        'URL_1': 'https://example.com/duplicate',
        'URL_3': 'https://login.example.net/',
        'AndroidApp': 'com.example.unsigned',
        'AndroidApp_2': 'com.example.signed',
        'AndroidApp Signature_2': fingerprint,
        'AndroidApp_3': 'com.example.malformed',
        'AndroidApp Signature_3': 'invalid fingerprint',
      }.entries) {
        entry.fields[field.key] = KdbxTextField.fromText(text: field.value);
      }
      final snapshot = AutofillSnapshotService.buildSnapshot(
        service,
        includeAndroidAssociations: true,
      ).entries.single;
      expect(snapshot.domains, ['example.com', 'login.example.net']);
      expect(snapshot.packageIds, ['com.example.unsigned']);
      expect(snapshot.toJson()['packageSignatures'], {
        'com.example.signed': [fingerprint.replaceAll(':', '').toUpperCase()],
        'com.example.malformed': <String>[],
      });
      expect(
        AutofillSnapshotService.buildSnapshot(service).entries.single.domains,
        ['example.com'],
      );
    });

    test('creates, indexes, searches, and closes a database', () async {
      await service.createDatabase('Test vault', 'test-password', databasePath);
      final root = service.db!.root;
      final entry = service.createEntry(root);
      entry.fields['Title'] = KdbxTextField.fromText(text: 'GitHub');
      entry.fields['UserName'] = KdbxTextField.fromText(
        text: 'alice@example.com',
      );
      service.rebuildEntryCache();

      final results = service.search('git');
      expect(results, hasLength(1));
      expect(results.single.entry, same(entry));

      entry.fields['Title'] = KdbxTextField.fromText(text: 'GitLab');
      service.rebuildEntryCache();
      expect(service.search('github'), isEmpty);
      expect(service.search('gitlab'), hasLength(1));

      service.close();
      expect(service.isOpen, isFalse);
      expect(service.allEntries, isEmpty);
    });

    test(
      'persists entries and reopens them with the master password',
      () async {
        await service.createDatabase(
          'Test vault',
          'test-password',
          databasePath,
        );
        final entry = service.createEntry(service.db!.root);
        entry.fields['Title'] = KdbxTextField.fromText(text: 'Saved account');
        entry.fields['URL'] = KdbxTextField.fromText(
          text: 'https://example.com',
        );
        service.rebuildEntryCache();

        final bytes = await service.saveToBytes();
        await File(databasePath).writeAsBytes(bytes, flush: true);
        service.close();
        await service.openFile(databasePath, 'test-password');

        final results = service.search('example.com');
        expect(results, hasLength(1));
        expect(results.single.entry.fields['Title']?.text, 'Saved account');
        expect(service.isDirty, isFalse);
      },
    );

    for (final version in [(3, 1), (4, 1)]) {
      test(
        'opens KDBX $version without keeping parser buffers in its header',
        () async {
          const password = 'test-password';
          final original = KdbxDatabase.create(
            credentials: KdbxCredentials(
              password: ProtectedData.fromString(password),
            ),
            name: 'Test vault',
          );
          original.header.version = version;
          final entry = original.createEntry(parent: original.root);
          entry.fields['Password'] = KdbxTextField.fromText(
            text: 'saved-secret',
            protected: true,
          );
          final attachment = Uint8List.fromList(
            List.generate(4096, (i) => i % 256),
          );
          entry.binaries['example.bin'] = original.binaries.add(
            PlainBinary(data: attachment, compressed: true),
          );
          const protectedAttachment = [1, 2, 3];
          entry.binaries['protected.bin'] = original.binaries.add(
            ProtectedBinary(
              protectedData: ProtectedData.fromBytes(protectedAttachment),
            ),
          );
          await File(databasePath).writeAsBytes(await original.save());

          final opened = await service.openFile(databasePath, password);
          final header = opened.header;
          for (final field in [
            header.masterSeed,
            header.transformSeed,
            header.encryptionIV,
            header.protectedStreamKey,
            header.streamStartBytes,
          ].nonNulls) {
            expect(field.buffer.lengthInBytes, field.lengthInBytes);
          }

          final openedEntry = opened.root.entries.single;
          for (final name in entry.binaries.keys) {
            expect(openedEntry.binaries[name]?.id, entry.binaries[name]?.id);
          }
          if (version.$1 == 4) {
            final binaryRef = openedEntry.binaries['example.bin']!;
            final data = opened.binaries.getByRef(binaryRef)!.data;
            expect(data, attachment);
            expect(data, isA<Uint8List>());
            final bytes = data as Uint8List;
            expect(bytes.buffer.lengthInBytes, bytes.lengthInBytes);
          }

          final reopened = await KdbxDatabase.fromBytes(
            data: await service.saveToBytes(),
            credentials: KdbxCredentials(
              password: ProtectedData.fromString(password),
            ),
          );
          final saved = reopened.root.entries.single;
          expect(saved.fields['Password']?.text, 'saved-secret');
          final binaryRef = saved.binaries['example.bin']!;
          expect(reopened.binaries.getByRef(binaryRef)?.data, attachment);
          final protectedRef = saved.binaries['protected.bin']!;
          final protectedBinary = reopened.binaries.getByRef(protectedRef);
          expect(protectedBinary, isA<ProtectedBinary>());
          expect(protectedBinary?.data, protectedAttachment);
        },
      );
    }

    test(
      'reopens a saved Proton import from disk and after a WebDAV round trip',
      () async {
        CryptoService.initialize();
        FlutterSecureStorage.setMockInitialValues({
          'backup_auto_enabled': 'false',
        });
        addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
        final diagnostics = _captureKdbxDiagnostics();

        const password = ' example-主密码 ';
        await service.createDatabase('Test vault', password, databasePath);
        service.close();
        final db = await service.openFile(databasePath, password);
        expect(service.allEntries, isEmpty);

        final csv = CsvService();
        final entries = csv.importFromCsv('''
type,name,url,autofillUrls,email,username,password,note,totp,createTime,modifyTime,vault
login,example.com,https://example.com,,alice@example.com,,some-password,,,,,
''');
        expect(csv.createEntries(entries, db, db.root), 1);
        service.markDirty();
        final savedBytes = await service.save();
        expect(
          await File(databasePath).readAsBytes(),
          orderedEquals(savedBytes),
        );
        service.close();

        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        final remoteBytes = BytesBuilder();
        server.listen((request) async {
          final response = request.response;
          response.headers.set(HttpHeaders.etagHeader, '"test-vault"');
          if (request.method == 'PUT') {
            await for (final chunk in request) {
              remoteBytes.add(chunk);
            }
            response.statusCode = HttpStatus.created;
          } else if (request.method == 'GET') {
            response.add(remoteBytes.toBytes());
          } else {
            response.statusCode = HttpStatus.methodNotAllowed;
          }
          await response.close();
        });
        final sync = SyncService();
        final config = WebDavConfig(
          id: 'test-vault',
          name: 'Test vault',
          serverUrl: 'http://127.0.0.1:${server.port}',
        );
        final download = await HttpOverrides.runWithHttpOverrides(() async {
          await sync.uploadDatabase(config, savedBytes);
          return sync.downloadWithInfo(config);
        }, _LoopbackHttpOverrides());
        expect(download!.bytes, orderedEquals(savedBytes));
        final copyPath = '$databasePath.download.kdbx';
        await File(copyPath).writeAsBytes(download.bytes, flush: true);
        final reopened = DatabaseService();
        final fingerprint = kdbxFingerprint(savedBytes);
        expect(fingerprint, matches(RegExp(r'^[0-9a-f]{64}$')));
        for (final path in [databasePath, copyPath]) {
          if (path == copyPath) await reopened.preloadFile(path);
          await reopened.openFile(path, password);
          final entry = reopened.allEntries.single;
          expect(entry.fields['Title']?.text, 'example.com');
          expect(entry.fields['UserName']?.text, 'alice@example.com');
          expect(entry.fields['email']?.text, 'alice@example.com');
          final autofill = AutofillSnapshotService.buildSnapshot(reopened)
              .entries
              .single;
          expect(autofill.title, 'example.com');
          expect(autofill.username, 'alice@example.com');
          expect(autofill.domains, ['example.com']);
          reopened.close();
        }
        for (final operation in [
          'save-validate',
          'save-readback',
          'webdav-upload',
          'webdav-download',
          'open-disk',
          'open-preload',
        ]) {
          expect(
            diagnostics.any(
              (line) =>
                  line.contains('operation=$operation ') &&
                  line.contains('sha256=$fingerprint') &&
                  (line.contains('result=ok') || line.contains('result=match')),
            ),
            isTrue,
            reason: operation,
          );
        }
        expect(diagnostics.join('\n'), isNot(contains(password.trim())));
        expect(diagnostics.join('\n'), isNot(contains('some-password')));
      },
    );

    test('requires the same password and key file after saving', () async {
      FlutterSecureStorage.setMockInitialValues({
        'backup_auto_enabled': 'false',
      });
      addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
      final diagnostics = _captureKdbxDiagnostics();

      const password = 'test-password';
      final keyData = Uint8List.fromList(List.filled(32, 1));
      final wrongKey = Uint8List.fromList(List.filled(32, 2));
      await service.createDatabase(
        'Test vault',
        password,
        databasePath,
        keyData: keyData,
      );
      final entry = service.createEntry(service.db!.root);
      entry.fields['Title'] = KdbxTextField.fromText(text: 'Saved entry');
      await service.save();
      service.close();

      await expectLater(
        service.openFile(databasePath, 'incorrect', keyData: keyData),
        throwsA(isA<InvalidCredentialsError>()),
      );
      await expectLater(
        service.openFile(databasePath, password, keyData: wrongKey),
        throwsA(isA<InvalidCredentialsError>()),
      );
      await expectLater(
        service.openFile(databasePath, password),
        throwsA(isA<InvalidCredentialsError>()),
      );
      await service.openFile(databasePath, password, keyData: keyData);
      expect(service.allEntries.single.fields['Title']?.text, 'Saved entry');
      final failures = diagnostics.where(
        (line) => line.contains('stage=header-authentication'),
      );
      expect(failures, hasLength(3));
      expect(
        failures.where((line) => line.contains('keyFileProvided=true')),
        hasLength(2),
      );
      expect(
        failures.where((line) => line.contains('keyFileProvided=false')),
        hasLength(1),
      );
      expect(failures.every((line) => line.contains('backend=')), isTrue);
    });

    test(
      'reports KDBX header and payload failures at different stages',
      () async {
        FlutterSecureStorage.setMockInitialValues({
          'backup_auto_enabled': 'false',
        });
        addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
        final diagnostics = _captureKdbxDiagnostics();

        const password = 'test-password';
        await service.createDatabase('Test vault', password, databasePath);
        service.close();
        final file = File(databasePath);
        final bytes = await file.readAsBytes();
        final header = ByteData.sublistView(bytes);
        var headerEnd = 12;
        while (true) {
          final fieldType = header.getUint8(headerEnd);
          final fieldLength = header.getUint32(headerEnd + 1, Endian.little);
          headerEnd += 5 + fieldLength;
          if (fieldType == 0) break;
        }

        final damagedHeader = Uint8List.fromList(bytes)..[headerEnd] ^= 1;
        await file.writeAsBytes(damagedHeader);
        await expectLater(
          service.openFile(databasePath, password),
          throwsA(isA<DatabaseCorruptedException>()),
        );

        final damagedPayload = Uint8List.fromList(bytes)..[headerEnd + 64] ^= 1;
        await file.writeAsBytes(damagedPayload);
        await expectLater(
          service.openFile(databasePath, password),
          throwsA(isA<DatabaseCorruptedException>()),
        );

        await file.writeAsString('this file has no KDBX signature');
        await expectLater(
          service.openFile(databasePath, password),
          throwsA(isA<DatabaseCorruptedException>()),
        );
        expect(
          diagnostics,
          containsAll([
            contains('result=failed stage=header-integrity'),
            contains('result=failed stage=payload-read'),
            contains('sha256=unavailable result=failed stage=header-read'),
          ]),
        );
      },
    );

    test(
      'invalidates the old master password after a password change',
      () async {
        await service.createDatabase(
          'Test vault',
          'old-password',
          databasePath,
        );
        service.changePassword('old-password', 'new-password');
        final bytes = await service.saveToBytes();
        await File(databasePath).writeAsBytes(bytes, flush: true);
        service.close();

        await expectLater(
          service.openFile(databasePath, 'old-password'),
          throwsA(isA<InvalidCredentialsError>()),
        );
        expect(service.isOpen, isFalse);

        await service.openFile(databasePath, 'new-password');
        expect(service.isOpen, isTrue);
        expect(service.isDirty, isFalse);
      },
    );

    test('sync audit masks password and protected field values', () async {
      await service.createDatabase('Test vault', 'master', databasePath);
      final entry = service.createEntry(service.db!.root);
      entry.fields['Title'] = KdbxTextField.fromText(text: 'Secret account');
      entry.fields['Password'] = KdbxTextField.fromText(
        text: 'local-super-secret',
        protected: true,
      );
      entry.fields['API Token'] = KdbxTextField.fromText(
        text: 'local-token-secret',
        protected: true,
      );
      entry.fields['UserName'] = KdbxTextField.fromText(text: 'alice');
      service.rebuildEntryCache();

      final localBytes = await service.saveToBytes();
      // Mutate only protected fields on the local copy, then build a remote
      // database that still has the older values.
      entry.fields['Password'] = KdbxTextField.fromText(
        text: 'remote-super-secret',
        protected: true,
      );
      entry.fields['API Token'] = KdbxTextField.fromText(
        text: 'remote-token-secret',
        protected: true,
      );
      entry.fields['UserName'] = KdbxTextField.fromText(text: 'alice');
      service.markDirty();
      service.rebuildEntryCache();

      final report = await service.buildSyncAuditReportFromBytes(localBytes);
      expect(report.modifiedBoth, hasLength(1));
      final change = report.modifiedBoth.single;
      final joined = [
        ...change.localValues.values,
        ...change.remoteValues.values,
      ].join(' ');
      expect(joined, isNot(contains('local-super-secret')));
      expect(joined, isNot(contains('remote-super-secret')));
      expect(joined, isNot(contains('local-token-secret')));
      expect(joined, isNot(contains('remote-token-secret')));
      expect(change.localValues['Password'], DatabaseService.maskedAuditValue);
      expect(change.remoteValues['Password'], DatabaseService.maskedAuditValue);
    });
  });
}

List<String> _captureKdbxDiagnostics() {
  final messages = <String>[];
  void record(OutputEvent event) {
    messages.addAll(event.lines.where((line) => line.contains('[KDBX]')));
  }

  Logger.addOutputListener(record);
  addTearDown(() => Logger.removeOutputListener(record));
  return messages;
}
