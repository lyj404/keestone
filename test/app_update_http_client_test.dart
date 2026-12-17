import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:keestone/features/about/app_update_http_client.dart';
import 'package:keestone/features/about/update_proxy_adapter.dart';
import 'package:win_http/win_http.dart';

void main() {
  test(
    'the Android client adapter converts nonempty List<int> chunks',
    () async {
      final client = Dio()
        ..httpClientAdapter = NativeUpdateHttpAdapter(
          MockClient.streaming((request, _) async {
            final chunks = <List<int>>[
              <int>[0, 1, 127],
              <int>[255],
            ];
            expect(chunks.first, isNot(isA<Uint8List>()));
            return http.StreamedResponse(Stream.fromIterable(chunks), 200);
          }),
        );
      addTearDown(() => client.close(force: true));

      final response = await client.get<List<int>>(
        'https://release.example.invalid/installer',
        options: Options(responseType: ResponseType.bytes),
      );
      expect(response.data, [0, 1, 127, 255]);
    },
  );

  for (final windows in [false, true]) {
    test(
      '${windows ? 'Windows' : 'Linux'} keeps the HTTPS_PROXY SOCKS scheme',
      () async {
        final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(proxy.close);
        final greeting = Completer<int>();
        proxy.listen((socket) {
          addTearDown(socket.destroy);
          socket.listen((data) {
            if (!greeting.isCompleted) greeting.complete(data.first);
            socket.destroy();
          });
        });
        final environment = {'HTTPS_PROXY': 'socks5://127.0.0.1:${proxy.port}'};
        final client =
            Dio(BaseOptions(connectTimeout: const Duration(seconds: 2)))
              ..httpClientAdapter = windows
                  ? WindowsUpdateProxyAdapter(
                      environment,
                      NativeUpdateHttpAdapter(
                        MockClient((_) async {
                          fail('The environment should select the SOCKS proxy');
                        }),
                      ),
                    )
                  : LinuxUpdateProxyAdapter(
                      environment,
                      lookup: (_) async =>
                          fail('The environment should select the SOCKS proxy'),
                    );
        addTearDown(() => client.close(force: true));
        await expectLater(
          client.get('https://release.example.invalid/latest'),
          throwsA(isA<DioException>()),
        );
        expect(await greeting.future.timeout(const Duration(seconds: 2)), 5);
      },
    );

    test(
      '${windows ? 'Windows' : 'Linux'} honors environment overrides at each redirect',
      () async {
        final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        final proxy = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => origin.close(force: true));
        addTearDown(() => proxy.close(force: true));
        final release = Uri.http('release.example.invalid', '/latest');
        final asset = Uri.http('127.0.0.1:${origin.port}', '/asset', {
          'token': 'abc',
        });
        final proxied = <Uri>[];
        proxy.listen((request) async {
          proxied.add(request.uri);
          await request.response.redirect(asset);
        });
        origin.listen((request) async {
          expect(request.uri.path, '/asset');
          expect(request.uri.query, 'token=abc');
          expect(
            request.headers.value(HttpHeaders.authorizationHeader),
            isNull,
          );
          request.response.write('asset');
          await request.response.close();
        });
        final environment = {
          'HTTP_PROXY': '127.0.0.1:${proxy.port}',
          'NO_PROXY': '127.0.0.1',
        };
        final client = Dio()
          ..httpClientAdapter = windows
              ? WindowsUpdateProxyAdapter(
                  environment,
                  NativeUpdateHttpAdapter(
                    MockClient((_) async {
                      fail('The environment explicitly selects both routes');
                    }),
                  ),
                )
              : LinuxUpdateProxyAdapter(
                  environment,
                  lookup: (_) async =>
                      fail('The environment explicitly selects both routes'),
                );
        addTearDown(() => client.close(force: true));

        final response = await client.get<String>(
          release.toString(),
          options: Options(
            headers: {HttpHeaders.authorizationHeader: 'secret'},
          ),
        );
        expect(response.data, 'asset');
        expect(proxied, [release]);
        expect(response.redirects.single.location, asset);
      },
    );
  }

  test('Linux bounds proxy resolution for a redirected destination', () async {
    final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => origin.close(force: true));
    final release = Uri.http('127.0.0.1:${origin.port}', '/latest');
    final asset = Uri.http('asset.example.invalid', '/asset');
    origin.listen((request) => request.response.redirect(asset));
    final lookups = <Uri>[];
    final client = Dio()
      ..httpClientAdapter = LinuxUpdateProxyAdapter(
        {},
        lookupTimeout: const Duration(milliseconds: 100),
        lookup: (uri) async {
          lookups.add(uri);
          if (uri == release) return [Uri.parse('direct://')];
          return Completer<List<Uri>>().future;
        },
      );
    addTearDown(() => client.close(force: true));

    await expectLater(
      client.get(release.toString()),
      throwsA(
        isA<DioException>().having(
          (error) => error.type,
          'type',
          DioExceptionType.connectionTimeout,
        ),
      ),
    );
    expect(lookups, [release, asset]);
  });

  test('HTTPS_PROXY is preferred to the Windows system proxy', () async {
    final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(proxy.close);
    final connect = Completer<String>();
    proxy.listen((socket) {
      addTearDown(socket.destroy);
      final header = StringBuffer();
      socket.listen((data) {
        header.write(String.fromCharCodes(data));
        if (header.toString().contains('\r\n\r\n')) {
          connect.complete(header.toString());
          socket.write('HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\n\r\n');
          socket.close();
        }
      });
    });
    final client = Dio(BaseOptions(connectTimeout: const Duration(seconds: 2)))
      ..httpClientAdapter = WindowsUpdateProxyAdapter(
        {'HTTPS_PROXY': 'http://127.0.0.1:${proxy.port}'},
        NativeUpdateHttpAdapter(
          MockClient((_) async {
            fail('The HTTPS_PROXY route should take precedence');
          }),
        ),
      );
    addTearDown(() => client.close(force: true));

    await expectLater(
      client.get('https://release.example.invalid/latest'),
      throwsA(isA<DioException>()),
    );
    expect(
      await connect.future.timeout(const Duration(seconds: 2)),
      startsWith('CONNECT release.example.invalid:443 HTTP/1.1'),
    );
  });

  for (final scheme in ['socks4a', 'socks5']) {
    test('Linux tries $scheme routes in order before DIRECT', () async {
      final unavailable = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(unavailable.close);
      final proxy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(proxy.close);
      final release = Uri.http('release.example.invalid', '/latest');
      final traffic = <String>[];
      unavailable.listen((socket) {
        traffic.add('first proxy failed');
        socket.destroy();
      });
      proxy.listen((socket) {
        addTearDown(socket.destroy);
        var stage = 0;
        socket.listen((data) {
          if (scheme == 'socks5' && stage++ == 0) {
            expect(data, [5, 1, 0]);
            socket.add([5, 0]);
          } else if (data.first == (scheme == 'socks5' ? 5 : 4)) {
            traffic.add(String.fromCharCodes(data));
            socket.add(
              scheme == 'socks5'
                  ? [5, 0, 0, 1, 127, 0, 0, 1, 0, 80]
                  : [0, 90, 0, 80, 127, 0, 0, 1],
            );
          } else {
            traffic.add(String.fromCharCodes(data));
            socket.write('HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nOK');
          }
        });
      });
      final client = Dio()
        ..httpClientAdapter = LinuxUpdateProxyAdapter(
          {},
          lookup: (_) async => [
            Uri.parse('$scheme://127.0.0.1:${unavailable.port}'),
            Uri.parse('$scheme://127.0.0.1:${proxy.port}'),
            Uri.parse('direct://'),
          ],
        );
      addTearDown(() => client.close(force: true));

      final response = await client.get<String>(release.toString());
      expect(response.data, 'OK');
      expect(traffic, [
        'first proxy failed',
        contains(release.host),
        startsWith('GET /latest HTTP/1.1'),
      ]);
    });
  }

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

      // Use a per-session proxy without changing the machine's proxy settings.
      final client = Dio()
        ..httpClientAdapter = NativeUpdateHttpAdapter(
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
