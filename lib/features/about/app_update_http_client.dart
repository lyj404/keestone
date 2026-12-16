import 'dart:io';

import 'package:cupertino_http/cupertino_http.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:dio_compatibility_layer/dio_compatibility_layer.dart';
import 'package:ok_http/ok_http.dart';
import 'package:win_http/win_http.dart';

import 'linux_proxy_resolver.dart';

const _connectTimeout = Duration(seconds: 10);
const _receiveTimeout = Duration(seconds: 30);

Dio createAppUpdateHttpClient() {
  final dio = Dio(
    BaseOptions(
      connectTimeout: _connectTimeout,
      receiveTimeout: _receiveTimeout,
    ),
  );
  dio.httpClientAdapter = _createAdapter();
  return dio;
}

// These clients apply the platform proxy to the actual destination, including
// GitHub's redirects to release asset hosts.
HttpClientAdapter _createAdapter() {
  if (Platform.isWindows) {
    return ConversionLayerAdapter(
      WinHttpClient.fromConfiguration(
        const WinHttpClientConfiguration(
          accessType: WinHttpAccessType.automatic,
          resolveTimeout: _connectTimeout,
          connectTimeout: _connectTimeout,
          receiveTimeout: _receiveTimeout,
        ),
      ),
    );
  }
  if (Platform.isAndroid) {
    return ConversionLayerAdapter(
      OkHttpClient(
        configuration: const OkHttpClientConfiguration(
          connectTimeout: _connectTimeout,
          readTimeout: _receiveTimeout,
        ),
      ),
    );
  }
  if (Platform.isMacOS) {
    return ConversionLayerAdapter(
      CupertinoClient.fromSessionConfiguration(
        URLSessionConfiguration.ephemeralSessionConfiguration()
          ..timeoutIntervalForRequest = _receiveTimeout,
      ),
    );
  }
  if (Platform.isLinux) {
    return IOHttpClientAdapter(
      createHttpClient: () => HttpClient()..findProxy = findLinuxSystemProxy,
    );
  }
  return IOHttpClientAdapter();
}
