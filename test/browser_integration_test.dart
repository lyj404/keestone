import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
    'normalizes only explicit HTTPS origins and matches every saved URL',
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
      expect(browserOrigin('http://example.com'), isNull);
      expect(browserOrigin('example.com'), isNull);
      final urls = 'https://example.com;https://login.example.com:8443/login';
      expect(matchesBrowserOrigin(urls, 'https://example.com:443'), isTrue);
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
    'pairs once and scopes credential reads to the live vault and site',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final temp = await Directory.systemTemp.createTemp('keestone_browser_');
      addTearDown(() => temp.delete(recursive: true));
      final path = '${temp.path}/host.sock';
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
      final db = await service.createDatabase(
        'Browser fixture',
        'test',
        '${temp.path}/fixture.kdbx',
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

      String? token;
      Future<Map<String, dynamic>> send(
        String method, [
        Map<String, Object?> fields = const {},
      ]) async {
        final socket = await Socket.connect(
          InternetAddress(path, type: InternetAddressType.unix),
          0,
        );
        try {
          final body = utf8.encode(
            jsonEncode({
              'version': 1,
              'method': method,
              'token': token,
              ...fields,
            }),
          );
          final header = ByteData(4)..setUint32(0, body.length, Endian.little);
          socket.add(header.buffer.asUint8List());
          socket.add(body);
          final answer = BytesBuilder();
          await for (final chunk in socket.timeout(
            const Duration(seconds: 3),
          )) {
            answer.add(chunk);
          }
          final bytes = answer.takeBytes();
          expect(
            ByteData.sublistView(bytes).getUint32(0, Endian.little),
            bytes.length - 4,
          );
          return jsonDecode(utf8.decode(bytes.sublist(4)))
              as Map<String, dynamic>;
        } finally {
          socket.destroy();
        }
      }

      final integration = container.read(browserIntegrationProvider.notifier);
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

      vault.publish(null);
      expect(await send('getLogin', selection), {'error': 'locked'});
      final generated = await send('generatePassword', {
        'length': 20,
        'uppercase': false,
        'lowercase': true,
        'digits': false,
        'symbols': false,
      });
      expect(generated['password'], matches(RegExp(r'^[a-z]{20}$')));
      vault.publish(db);
      expect(await send('getLogin', selection), {'error': 'staleSession'});
      await integration.revokePairings();
      expect(await send('status'), {'error': 'unpaired'});
    },
    skip: !Platform.isLinux,
  );
}
