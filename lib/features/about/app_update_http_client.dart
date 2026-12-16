import 'dart:io';
import 'dart:typed_data';

import 'package:cupertino_http/cupertino_http.dart';
import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:http/http.dart' as http;
import 'package:ok_http/ok_http.dart';
import 'package:win_http/win_http.dart';

import 'update_proxy_adapter.dart';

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
    final adapter = NativeUpdateHttpAdapter(
      WinHttpClient.fromConfiguration(
        const WinHttpClientConfiguration(
          accessType: WinHttpAccessType.automatic,
          resolveTimeout: _connectTimeout,
          connectTimeout: _connectTimeout,
          receiveTimeout: _receiveTimeout,
        ),
      ),
    );
    final environment = Platform.environment;
    final hasOverrides = const ['http_proxy', 'https_proxy', 'no_proxy'].any(
      (name) => (environment[name] ?? environment[name.toUpperCase()] ?? '')
          .trim()
          .isNotEmpty,
    );
    return hasOverrides
        ? WindowsUpdateProxyAdapter(environment, adapter)
        : adapter;
  }
  if (Platform.isAndroid) {
    return NativeUpdateHttpAdapter(
      OkHttpClient(
        configuration: const OkHttpClientConfiguration(
          connectTimeout: _connectTimeout,
          readTimeout: _receiveTimeout,
        ),
      ),
    );
  }
  if (Platform.isMacOS) {
    return NativeUpdateHttpAdapter(
      CupertinoClient.fromSessionConfiguration(
        URLSessionConfiguration.ephemeralSessionConfiguration()
          ..timeoutIntervalForRequest = _receiveTimeout,
      ),
    );
  }
  if (Platform.isLinux) {
    return LinuxUpdateProxyAdapter(Platform.environment);
  }
  return IOHttpClientAdapter();
}

/// Adapts the streaming responses of the platform HTTP clients to Dio.
class NativeUpdateHttpAdapter implements HttpClientAdapter {
  NativeUpdateHttpAdapter(this._client);

  final http.Client _client;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final http.BaseRequest request;
    if (requestStream == null) {
      request = http.AbortableRequest(
        options.method,
        options.uri,
        abortTrigger: cancelFuture,
      );
    } else {
      final streamed = http.AbortableStreamedRequest(
        options.method,
        options.uri,
        abortTrigger: cancelFuture,
      );
      streamed.sink.done.ignore();
      requestStream.listen(
        streamed.sink.add,
        onError: streamed.sink.addError,
        onDone: streamed.sink.close,
        cancelOnError: true,
      );
      request = streamed;
    }
    request
      ..followRedirects = options.followRedirects
      ..maxRedirects = options.maxRedirects
      ..persistentConnection = options.persistentConnection;
    options.headers.forEach((name, value) {
      if (value != null) request.headers[name] = value.toString().trim();
    });

    final response = await _client.send(request);
    return ResponseBody(
      response.stream.map(
        (chunk) => chunk is Uint8List ? chunk : Uint8List.fromList(chunk),
      ),
      response.statusCode,
      headers: response.headers.map((name, value) => MapEntry(name, [value])),
      isRedirect: response.isRedirect,
      statusMessage: response.reasonPhrase,
    );
  }

  @override
  void close({bool force = false}) => _client.close();
}
