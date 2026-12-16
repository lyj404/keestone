import 'dart:io';

import 'package:dio_compatibility_layer/dio_compatibility_layer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/features/about/app_update_http_client.dart';
import 'package:win_http/win_http.dart';

void main() {
  test(
    'update downloads follow cross-host redirects through a proxy',
    () async {
      final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => proxy.close(force: true));
      final received = <Uri>[];
      final api = Uri.http('release.example.invalid', '/installer');
      final asset = Uri.http('asset.example.invalid', '/installer');
      final bytes = [0, 1, 127, 255];
      proxy.listen((request) async {
        final uri = request.uri;
        received.add(uri);
        if (uri == api) {
          await request.response.redirect(asset);
        } else {
          request.response.contentLength = bytes.length;
          request.response.add(bytes);
          await request.response.close();
        }
      });

      final client = createAppUpdateHttpClient();
      client.httpClientAdapter.close(force: true);
      // Use a per-session proxy without changing the machine's proxy settings.
      client.httpClientAdapter = ConversionLayerAdapter(
        WinHttpClient.fromConfiguration(
          WinHttpClientConfiguration(
            accessType: WinHttpAccessType.named,
            proxy: '127.0.0.1:${proxy.port}',
          ),
        ),
      );
      addTearDown(() => client.close(force: true));
      final directory = await Directory.systemTemp.createTemp(
        'app_update_test',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/installer');
      final progress = <(int, int)>[];

      await client.download(
        api.toString(),
        file.path,
        onReceiveProgress: (received, total) => progress.add((received, total)),
      );

      expect(received, [api, asset]);
      expect(await file.readAsBytes(), bytes);
      expect(progress.last, (bytes.length, bytes.length));
    },
    skip: !Platform.isWindows,
  );
}
