import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/features/browser_integration/browser_integration_provider.dart';
import 'package:keestone/features/browser_integration/browser_origin.dart';
import 'package:keestone/features/database/providers/database_provider.dart';
import 'package:kpasslib/kpasslib.dart';

class _VaultNotifier extends DatabaseNotifier {
  _VaultNotifier(super.ref);

  void publish(KdbxDatabase? database) => state = AsyncData(database);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'normalizes explicit web origins and matches every saved URL',
    () {
      expect(
        browserOrigin('HTTPS://Example.com/login?a=1'),
        'https://example.com:443',
      );
      expect(browserOrigin('https://[::1]:8443/'), 'https://[::1]:8443');
      expect(browserOrigin('https://@example.com'), isNull);
      expect(browserOrigin('https://example.com:999999'), isNull);
      expect(browserOrigin('https://example.com:-1'), isNull);
      expect(browserOrigin('https://example.com:abc'), isNull);
      expect(browserOrigin('http://example.com'), 'http://example.com:80');
      expect(browserOrigin('http://[::1]:8080/login'), 'http://[::1]:8080');
      expect(browserOrigin('http://user@example.com'), isNull);
      expect(browserOrigin('example.com'), isNull);
      final urls = 'https://example.com;https://login.example.com:8443/login';
      expect(matchesBrowserOrigin(urls, 'https://example.com:443'), isTrue);
      expect(matchesBrowserOrigin(urls, 'http://example.com:80'), isFalse);
      expect(
        matchesBrowserOrigin(urls, 'https://login.example.com:8443'),
        isTrue,
      );
      expect(
        matchesBrowserOrigin(urls, 'https://login.example.com:443'),
        isFalse,
      );
      expect(
        matchesBrowserOrigin(urls, 'https://new.example.com:443'),
        isFalse,
      );
    },
  );

  test(
    'pairs once and scopes credential reads and saves to the live vault and site',
    () async {
      FlutterSecureStorage.setMockInitialValues({
        'backup_auto_enabled': 'false',
      });
      addTearDown(() => FlutterSecureStorage.setMockInitialValues({}));
      final temp = await Directory.systemTemp.createTemp('keestone_browser_');
      addTearDown(() => temp.delete(recursive: true));
      final encrypted = Platform.isWindows || Platform.isMacOS;
      final (
        parentVariable,
        endpointDirectory,
        endpointName,
      ) = switch (Platform.operatingSystem) {
        'windows' => ('LOCALAPPDATA', 'KeeStoneBrowser', 'endpoint-v1'),
        'macos' => ('HOME', '.keestone-browser', 'endpoint-v1'),
        _ => ('XDG_RUNTIME_DIR', 'keestone-browser', 'browser-v1.sock'),
      };
      final directory = await Directory(
        '${temp.path}/$endpointDirectory',
      ).create();
      final path = '${directory.path}/$endpointName';
      final nativeHost = Platform.environment['KEESTONE_TEST_BROWSER_HOST'];
      final extensionId = File(
        'native/keestone-browser-host/extension-id.txt',
      ).readAsStringSync().trim();
      const channel = MethodChannel('keestone/browser_integration');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async => path);
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final container = ProviderContainer(
        overrides: [databaseProvider.overrideWith(_VaultNotifier.new)],
      );
      addTearDown(container.dispose);
      final service = container.read(databaseServiceProvider);
      final databasePath = '${temp.path}/fixture.kdbx';
      final db = await service.createDatabase(
        'Browser fixture',
        'test',
        databasePath,
      );
      addTearDown(service.close);
      final vault = container.read(databaseProvider.notifier) as _VaultNotifier;
      vault.publish(db);
      final entry = service.createEntry(db.root);
      entry.fields.addAll({
        'Title': KdbxTextField.fromText(text: 'Fixture login'),
        'UserName': KdbxTextField.fromText(text: 'test-user'),
        'Password': KdbxTextField.fromText(text: 'fixture-password'),
        'URL': KdbxTextField.fromText(text: 'https://example.com/login'),
        'otp': KdbxTextField.fromText(
          text: 'otpauth://totp/Fixture?secret=JBSWY3DPEHPK3PXP',
        ),
      });
      final deleted = service.createEntry(db.root);
      deleted.fields['URL'] = entry.fields['URL']!;
      service.deleteItem(deleted);
      final parent = service.createGroup(db.root, 'Personal');
      final group = service.createGroup(parent, 'Websites');
      final recycledGroup = service.createGroup(
        deleted.parent!,
        'Deleted group',
      );

      String? token;
      Future<Map<String, dynamic>> send(
        String method, [
        Map<String, Object?> fields = const {},
      ]) async {
        final body = utf8.encode(
          jsonEncode({
            'version': 1,
            'method': method,
            'token': token,
            ...fields,
          }),
        );
        final answer = nativeHost == null
            ? await _sendSocket(path, body, encrypted: encrypted)
            : await _sendHost(nativeHost, extensionId, {
                parentVariable: temp.path,
              }, body);
        return jsonDecode(utf8.decode(answer)) as Map<String, dynamic>;
      }

      final integration = container.read(browserIntegrationProvider.notifier);
      addTearDown(integration.close);
      await integration.initialize();
      expect(await send('status'), {'error': 'disabled'});
      await integration.setEnabled(true);
      expect(await send('status'), {'error': 'unpaired'});
      final code = integration.createPairingCode()!;
      token = (await send('pair', {'code': code}))['token'] as String;
      expect(await send('pair', {'code': code}), {
        'error': 'invalidPairingCode',
      });
      expect(await send('status'), {'status': 'ready'});

      const origin = 'https://example.com:443';
      final result = await send('listAccounts', {'origin': origin});
      expect(result['accounts'], [
        {
          'id': entry.uuid.string,
          'title': 'Fixture login',
          'username': 'test-user',
          'hasTotp': true,
        },
      ]);
      final selection = {
        'origin': origin,
        'id': entry.uuid.string,
        'session': result['session'],
      };
      expect(await send('getLogin', selection), {
        'username': 'test-user',
        'password': 'fixture-password',
      });
      expect(
        await send('getLogin', {
          ...selection,
          'origin': 'https://other.example.com:443',
        }),
        {'error': 'entryUnavailable'},
      );
      final totp = await send('getTotp', selection);
      expect(totp['code'], matches(RegExp(r'^\d{6}$')));
      expect(
        totp['expiresAt'],
        greaterThan(DateTime.now().millisecondsSinceEpoch),
      );

      final groupRequest = {
        'origin': origin,
        'session': result['session'],
        'offset': 0,
      };
      final groups = await send('listSaveGroups', groupRequest);
      expect(groups['groups'], [
        {'id': db.root.uuid.string, 'label': db.root.name},
        {'id': parent.uuid.string, 'label': '${db.root.name} / Personal'},
        {
          'id': group.uuid.string,
          'label': '${db.root.name} / Personal / Websites',
        },
      ]);
      final save = {
        'origin': origin,
        'session': result['session'],
        'vaultId': groups['vaultId'],
        'groupId': group.uuid.string,
        'title': '  Work portal  ',
        'username': 'new-user',
        'password': List.filled(6, 'a').join(),
      };
      expect(await send('saveLogin', {...save, 'vaultId': 'other-vault'}), {
        'error': 'draftVaultChanged',
      });
      expect(
        await send('saveLogin', {
          ...save,
          'groupId': recycledGroup.uuid.string,
        }),
        {'error': 'groupUnavailable'},
      );
      expect(await send('saveLogin', {...save, 'password': ''}), {
        'error': 'invalidRequest',
      });
      expect(await send('saveLogin', {...save, 'title': ' '}), {
        'error': 'invalidRequest',
      });
      expect(await send('saveLogin', save), {'ok': true});
      expect(await send('saveLogin', save), {'ok': true});
      expect(group.entries.single.fields['Title']?.text, 'Work portal');
      expect(group.entries.single.fields['UserName']?.text, 'new-user');
      expect(group.entries.single.fields['URL']?.text, 'https://example.com');
      expect(
        group.entries.single.fields['Password'],
        isA<ProtectedTextField>(),
      );
      expect(group.entries.single.fields['Password']?.text, save['password']);
      final check = {
        'origin': origin,
        'vaultId': groups['vaultId'],
        'username': save['username'],
        'password': save['password'],
      };
      expect(await send('checkSavedLogin', check), {'saved': true});
      expect(await send('checkSavedLogin', {...check, 'password': 'changed'}), {
        'saved': false,
      });
      expect(await send('checkSavedLogin', {...check, 'username': 'other'}), {
        'saved': false,
      });
      expect(
        await send('checkSavedLogin', {
          ...check,
          'origin': 'https://other.example.com:443',
        }),
        {'saved': false},
      );
      expect(await send('checkSavedLogin', {...check, 'vaultId': 'other'}), {
        'error': 'draftVaultChanged',
      });
      service.deleteItem(group.entries.single);
      expect(await send('checkSavedLogin', check), {'saved': false});
      expect(await send('saveLogin', save), {'ok': true});
      const alternateOrigin = 'https://example.com:8443';
      final legacySave = {
        ...save,
        'origin': alternateOrigin,
        'groupId': parent.uuid.string,
      }..remove('title');
      expect(await send('saveLogin', legacySave), {'ok': true});
      expect(parent.entries.single.fields['Title']?.text, 'example.com');
      expect(parent.entries.single.fields['URL']?.text, alternateOrigin);
      const httpOrigin = 'http://example.com:8080';
      final httpSave = {
        ...save,
        'origin': httpOrigin,
        'groupId': parent.uuid.string,
      };
      final httpCheck = {...check, 'origin': httpOrigin};
      expect(await send('checkSavedLogin', httpCheck), {'saved': false});
      expect(await send('saveLogin', httpSave), {'ok': true});
      final httpEntry = parent.entries.firstWhere(
        (entry) => entry.fields['URL']?.text == httpOrigin,
      );
      expect(await send('checkSavedLogin', httpCheck), {'saved': true});
      final httpList = await send('listAccounts', {'origin': httpOrigin});
      expect(httpList['accounts'], isEmpty);
      final httpSelection = {
        ...selection,
        'id': httpEntry.uuid.string,
        'origin': httpOrigin,
      };
      expect(await send('getLogin', httpSelection), {'error': 'unsupportedSite'});
      expect(await send('getTotp', httpSelection), {'error': 'unsupportedSite'});
      expect(service.isDirty, isFalse);

      vault.publish(null);
      expect(await send('getLogin', selection), {'error': 'locked'});
      expect(await send('saveLogin', save), {'error': 'locked'});
      final generated = await send('generatePassword', {
        'length': 20,
        'uppercase': false,
        'lowercase': true,
        'digits': false,
        'symbols': false,
      });
      expect(generated['password'], matches(RegExp(r'^[a-z]{20}$')));
      service.close();
      final reopenedDb = await service.openFile(databasePath, 'test');
      vault.publish(reopenedDb);
      final reopenedGroup = reopenedDb.getGroup(uuid: group.uuid)!;
      expect(reopenedGroup.entries.single.fields['Title']?.text, 'Work portal');
      expect(
        reopenedGroup.entries.single.fields['URL']?.text,
        'https://example.com',
      );
      expect(
        reopenedGroup.entries.single.fields['Password']?.text,
        save['password'],
      );
      expect(await send('getLogin', selection), {'error': 'staleSession'});
      expect(await send('saveLogin', save), {'error': 'staleSession'});
      final reopened = await send('listAccounts', {'origin': origin});
      expect(reopened['vaultId'], groups['vaultId']);
      expect(
        (reopened['accounts'] as List).any(
          (account) => account['title'] == 'Work portal',
        ),
        isTrue,
      );
      expect(
        await send('saveLogin', {...save, 'session': reopened['session']}),
        {'ok': true},
      );
      expect(reopenedGroup.entries, hasLength(1));
      await integration.revokePairings();
      expect(await send('status'), {'error': 'unpaired'});
    },
    skip: !(Platform.isLinux || Platform.isWindows || Platform.isMacOS),
  );
}

Uint8List _frame(List<int> body, Endian endian) {
  final header = ByteData(4)..setUint32(0, body.length, endian);
  return Uint8List.fromList([...header.buffer.asUint8List(), ...body]);
}

Uint8List _frameBody(Uint8List frame, Endian endian) {
  expect(ByteData.sublistView(frame).getUint32(0, endian), frame.length - 4);
  return Uint8List.sublistView(frame, 4);
}

Future<List<int>> _sendHost(
  String executable,
  String extensionId,
  Map<String, String> environment,
  List<int> request,
) async {
  final host = await Process.start(executable, [
    'chrome-extension://$extensionId/',
  ], environment: environment);
  try {
    final response = host.stdout.fold(
      BytesBuilder(),
      (buffer, chunk) => buffer..add(chunk),
    );
    final stderr = utf8.decoder.bind(host.stderr).join();
    host.stdin.add(_frame(request, Endian.host));
    await host.stdin.close();
    expect(
      await host.exitCode.timeout(const Duration(seconds: 8)),
      0,
      reason: await stderr,
    );
    return _frameBody((await response).takeBytes(), Endian.host);
  } finally {
    host.kill();
  }
}

Future<List<int>> _sendSocket(
  String path,
  List<int> request, {
  required bool encrypted,
}) async {
  final endpoint = encrypted ? await File(path).readAsBytes() : null;
  final socket = await Socket.connect(
    endpoint == null
        ? InternetAddress(path, type: InternetAddressType.unix)
        : InternetAddress.loopbackIPv4,
    endpoint == null
        ? 0
        : ByteData.sublistView(endpoint).getUint16(0, Endian.little),
  );
  try {
    final key = endpoint == null ? null : SecretKey(endpoint.sublist(2));
    final cipher = AesGcm.with256bits();
    final random = Random.secure();
    final nonce = List.generate(12, (_) => random.nextInt(256));
    nonce[0] &= 0x7f;
    final challenge = BytesBuilder();
    final answer = BytesBuilder();
    if (key == null) socket.add(_frame(request, Endian.little));
    await for (final chunk in socket.timeout(const Duration(seconds: 3))) {
      if (key != null && challenge.length < 12) {
        challenge.add(chunk);
        if (challenge.length < 12) continue;
        expect(challenge.length, 12);
        final box = await cipher.encrypt(
          request,
          secretKey: key,
          nonce: nonce,
          aad: challenge.toBytes(),
        );
        socket.add(
          _frame([
            ...nonce,
            ...box.cipherText,
            ...box.mac.bytes,
          ], Endian.little),
        );
      } else {
        answer.add(chunk);
      }
    }
    final body = _frameBody(answer.takeBytes(), Endian.little);
    if (key == null) return body;
    nonce[0] |= 0x80;
    return await cipher.decrypt(
      SecretBox(
        body.sublist(0, body.length - 16),
        nonce: nonce,
        mac: Mac(body.sublist(body.length - 16)),
      ),
      secretKey: key,
      aad: challenge.toBytes(),
    );
  } finally {
    socket.destroy();
  }
}
