import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/features/sync/data/git_config.dart';
import 'package:keestone/features/sync/data/git_sync_service.dart';

void main() {
  test('snippet list failures prevent reads and uploads', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final service = GitSyncService();
    addTearDown(service.dispose);
    final config = GitSyncConfig(
      id: 'git_test',
      name: 'Git',
      provider: 'gitlab',
      repoUrl: 'http://127.0.0.1:${server.port}',
    );
    final methods = <String>[];
    server.listen((request) async {
      methods.add(request.method);
      await request.drain<void>();
      request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
    });
    final authError = throwsA(
      isA<SyncException>().having((e) => e.type, 'type', SyncErrorType.auth),
    );
    await expectLater(service.getRemoteFileInfo(config), authError);
    await expectLater(
      service.uploadDatabase(config, Uint8List.fromList([1])),
      authError,
    );
    expect(methods, ['GET', 'GET']);
  });

  test('reads a configured GitLab snippet directly by ID', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final service = GitSyncService();
    addTearDown(service.dispose);
    final config = GitSyncConfig(
      id: 'git_test',
      name: 'Git',
      provider: 'gitlab',
      repoUrl: 'http://127.0.0.1:${server.port}',
      gistId: '42',
    );
    final paths = <String>[];
    const snippet = '/api/v4/snippets/42';
    final raw = '$snippet/files/main/${config.filePath}/raw';
    server.listen((request) async {
      paths.add(request.uri.path);
      if (request.uri.path == snippet) {
        request.response.headers.contentType = ContentType.json;
        request.response.write(
          jsonEncode({
            'id': 42,
            'files': [
              {'path': config.filePath},
            ],
          }),
        );
      } else if (request.uri.path == raw) {
        request.response.write('AQID');
      } else {
        request.response.statusCode = HttpStatus.notFound;
      }
      await request.response.close();
    });
    final result = await service.downloadWithInfo(config);
    expect(result?.bytes, [1, 2, 3]);
    expect(paths, [snippet, raw]);
  });

  test(
    'overwriting a recovered snippet writes before persisting its ID',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final service = GitSyncService();
      addTearDown(service.dispose);
      final config = GitSyncConfig(
        id: 'git_test',
        name: 'Git',
        provider: 'gitlab',
        repoUrl: 'http://127.0.0.1:${server.port}',
      );
      final updates = <Object?>[];
      var rejectUpdate = true;
      server.listen((request) async {
        request.response.headers.contentType = ContentType.json;
        if (request.method == 'GET' && request.uri.path == '/api/v4/snippets') {
          request.response.write(
            jsonEncode([
              {
                'id': 42,
                'files': [
                  {'path': config.filePath},
                ],
              },
            ]),
          );
        } else if (request.method == 'PUT' &&
            request.uri.path == '/api/v4/snippets/42') {
          updates.add(jsonDecode(await utf8.decoder.bind(request).join()));
          if (rejectUpdate) request.response.statusCode = HttpStatus.forbidden;
          request.response.write('{}');
        } else {
          request.response.statusCode = HttpStatus.notFound;
        }
        await request.response.close();
      });
      final persisted = <String>[];
      service.onGistIdCreated = (config) async => persisted.add(config.gistId);
      final bytes = Uint8List.fromList([1, 2, 3]);

      await expectLater(
        service.uploadDatabase(config, bytes),
        throwsA(
          isA<SyncException>().having(
            (e) => e.type,
            'type',
            SyncErrorType.conflict,
          ),
        ),
      );
      expect(updates, isEmpty);
      await expectLater(
        service.uploadDatabase(config, bytes, force: true),
        throwsA(isA<SyncException>()),
      );
      expect(persisted, isEmpty);

      rejectUpdate = false;
      final result = await service.uploadDatabase(config, bytes, force: true);
      expect(updates, hasLength(2));
      expect(updates.last, {
        'files': [
          {'file_path': config.filePath, 'content': base64Encode(bytes)},
        ],
      });
      expect(persisted, ['42']);
      expect(result.eTag, isNotEmpty);
    },
  );
}
