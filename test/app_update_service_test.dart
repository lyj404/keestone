import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/features/about/app_update_service.dart';
import 'package:pub_semver/pub_semver.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('promotes a beta to stable and ignores build metadata', () async {
    final http = Dio();
    http.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          expect(
            request.uri.toString(),
            'https://api.github.com/repos/lyj404/keestone/releases/latest',
          );
          handler.resolve(
            Response<Map<String, dynamic>>(
              requestOptions: request,
              data: {'tag_name': 'v1.0.5', 'assets': []},
            ),
          );
        },
      ),
    );
    final service = AppUpdateService(http: http);
    addTearDown(service.dispose);

    final update = await service.check(Version.parse('1.0.5-beta.4+27'));
    expect(update?.releasePage.path, '/lyj404/keestone/releases/tag/v1.0.5');
    expect(update?.installer, isNull);
    expect(await service.check(Version.parse('1.0.5+27')), isNull);
    expect(await service.check(Version.parse('1.0.6-beta.1')), isNull);
  });

  test('rejects a corrupted cached installer and download', () async {
    const name = 'KeeStone-v1.0.6-windows-x64-setup.exe';
    final cache = await Directory.systemTemp.createTemp('keestone-update-test');
    addTearDown(() => cache.delete(recursive: true));
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (_) async => cache.path);
    addTearDown(() => messenger.setMockMethodCallHandler(paths, null));
    final updateDir = await Directory('${cache.path}/keestone-update').create();
    final cached = File('${updateDir.path}/$name');
    await cached.writeAsString('corrupted cache');

    final http = Dio();
    http.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          final isManifest = request.uri.path.endsWith('/SHA256SUMS');
          handler.resolve(
            Response<dynamic>(
              requestOptions: request,
              statusCode: 200,
              data: isManifest
                  ? '${'0' * 64}  $name\n'
                  : ResponseBody.fromString('corrupted download', 200),
            ),
          );
        },
      ),
    );
    final service = AppUpdateService(http: http);
    addTearDown(service.dispose);
    await expectLater(
      service.install(
        const AppUpdate('v1.0.6', installer: name),
        onProgress: (_, _) {},
        confirmInstall: () async => throw StateError('Installer was offered'),
      ),
      throwsA(isA<FormatException>()),
    );
    expect(await cached.readAsString(), 'corrupted cache');
    expect(await updateDir.list().length, 1);
  });
}
