import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';
import 'package:socks_socket/socks_connection.dart';

import 'linux_proxy_resolver.dart';
import 'socks4_connection.dart';

const _proxyLookupTimeout = Duration(seconds: 5);
const _redirectStatuses = {301, 302, 303, 307, 308};

class LinuxUpdateProxyAdapter extends _UpdateProxyAdapter {
  LinuxUpdateProxyAdapter(
    super.environment, {
    this._lookup = findLinuxSystemProxies,
    this._lookupTimeout = _proxyLookupTimeout,
  });

  final Future<List<Uri>> Function(Uri) _lookup;
  final Duration _lookupTimeout;

  @override
  Future<ResponseBody> send(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancelFuture,
  ) async {
    final adapter = environmentAdapter(options.uri);
    if (adapter != null) {
      return adapter.fetch(options, body, cancelFuture);
    }

    final routes = await _lookup(options.uri).timeout(
      _lookupTimeout,
      onTimeout: () => throw DioException.connectionTimeout(
        requestOptions: options,
        timeout: _lookupTimeout,
      ),
    );
    ensureOpen();
    _checkCancellation(options);

    // Only replay bodyless GET/HEAD requests, and only on a connection failure.
    final retryable = body == null && _canRedirect(options.method);
    for (final (index, route) in routes.indexed) {
      try {
        return await _routeAdapter(route).fetch(options, body, cancelFuture);
      } on DioException catch (error) {
        if (!retryable ||
            index == routes.length - 1 ||
            (error.type != DioExceptionType.connectionError &&
                error.type != DioExceptionType.connectionTimeout)) {
          rethrow;
        }
      } on HttpException catch (error) {
        if (!retryable ||
            index == routes.length - 1 ||
            !error.message.startsWith('Proxy failed to establish tunnel')) {
          rethrow;
        }
      }
      _checkCancellation(options);
    }
    throw HttpException('No system proxy route', uri: options.uri);
  }

  HttpClientAdapter _routeAdapter(Uri route) {
    if (route.scheme == 'direct') return ioAdapter('DIRECT');
    if (route.host.isEmpty) {
      throw UnsupportedError('Invalid system proxy route');
    }
    switch (route.scheme) {
      case 'http':
        // Reuse Dart's HTTP CONNECT and proxy authentication.
        final host = route.host.contains(':') ? '[${route.host}]' : route.host;
        final credentials = route.userInfo.isEmpty ? '' : '${route.userInfo}@';
        return ioAdapter('PROXY $credentials$host:${route.port}');
      case 'socks':
      case 'socks4':
      case 'socks4a':
      case 'socks5':
      case 'socks5h':
        return adapters.putIfAbsent(route, () => _socksAdapter(route));
      default:
        // A later DIRECT route must not silently bypass an unsupported proxy.
        throw UnsupportedError(
          'Unsupported system proxy scheme: ${route.scheme}',
        );
    }
  }
}

class WindowsUpdateProxyAdapter extends _UpdateProxyAdapter {
  WindowsUpdateProxyAdapter(super.environment, this._systemAdapter);

  final HttpClientAdapter _systemAdapter;

  @override
  Future<ResponseBody> send(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancelFuture,
  ) {
    final adapter = environmentAdapter(options.uri) ?? _systemAdapter;
    return adapter.fetch(options, body, cancelFuture);
  }

  @override
  void close({bool force = false}) {
    super.close(force: force);
    _systemAdapter.close(force: force);
  }
}

abstract class _UpdateProxyAdapter implements HttpClientAdapter {
  _UpdateProxyAdapter(this.environment);

  final Map<String, String> environment;
  final adapters = <Object, HttpClientAdapter>{};
  bool _closed = false;

  HttpClientAdapter ioAdapter(String route) => adapters.putIfAbsent(
    route,
    () => IOHttpClientAdapter(
      createHttpClient: () => HttpClient()..findProxy = (_) => route,
    ),
  );

  HttpClientAdapter? environmentAdapter(Uri destination) {
    final route = _environmentRoute(destination, environment);
    if (route == null) return null;
    if (route == 'DIRECT') return ioAdapter(route);

    final key = '${destination.scheme}_proxy';
    final value = environment[key] ?? environment[key.toUpperCase()];
    final proxy = value == null ? null : Uri.tryParse(value.trim());
    if (proxy != null && _socksSchemes.contains(proxy.scheme)) {
      if (proxy.host.isEmpty) throw FormatException('Invalid SOCKS proxy URL');
      return adapters.putIfAbsent(proxy, () => _socksAdapter(proxy));
    }
    return ioAdapter(route);
  }

  void ensureOpen() {
    if (_closed) throw StateError('The update HTTP adapter is closed');
  }

  Future<ResponseBody> send(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancelFuture,
  );

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final redirects = <RedirectRecord>[];
    var hop = options.copyWith(followRedirects: false);
    while (true) {
      ensureOpen();
      _checkCancellation(options);
      final response = await send(hop, requestStream, cancelFuture);
      final location =
          response.headers[HttpHeaders.locationHeader]?.firstOrNull;
      if (!options.followRedirects ||
          !_canRedirect(hop.method) ||
          requestStream != null ||
          !_redirectStatuses.contains(response.statusCode) ||
          location == null) {
        if (redirects.isNotEmpty) response.redirects = redirects;
        return response;
      }

      await response.stream.listen(null).cancel();
      if (redirects.length >= options.maxRedirects) {
        throw HttpException('Redirect limit exceeded', uri: hop.uri);
      }
      final target = hop.uri.resolve(location);
      if ((!target.isScheme('http') && !target.isScheme('https')) ||
          (hop.uri.isScheme('https') && !target.isScheme('https'))) {
        throw HttpException('Unsupported update redirect', uri: target);
      }
      final headers = Map.of(hop.headers);
      if (hop.uri.origin != target.origin) {
        headers.removeWhere(
          (name, _) => const {
            HttpHeaders.authorizationHeader,
            HttpHeaders.proxyAuthorizationHeader,
            HttpHeaders.cookieHeader,
            HttpHeaders.hostHeader,
          }.contains(name.toLowerCase()),
        );
      }
      redirects.add(RedirectRecord(response.statusCode, hop.method, target));
      hop = hop.copyWith(
        path: target.toString(),
        queryParameters: {},
        headers: headers,
      );
    }
  }

  @override
  void close({bool force = false}) {
    _closed = true;
    for (final adapter in adapters.values) {
      adapter.close(force: force);
    }
    adapters.clear();
  }
}

bool _canRedirect(String method) => method == 'GET' || method == 'HEAD';

const _socksSchemes = {'socks', 'socks4', 'socks4a', 'socks5', 'socks5h'};

void _checkCancellation(RequestOptions options) {
  final error = options.cancelToken?.cancelError;
  if (error != null) throw error;
}

// Null delegates to the system proxy. DIRECT explicitly bypasses it.
String? _environmentRoute(Uri destination, Map<String, String> environment) {
  final bypass = environment['no_proxy'] ?? environment['NO_PROXY'];
  if (bypass != null &&
      (bypass.split(',').any((host) => host.trim() == '*') ||
          HttpClient.findProxyFromEnvironment(
                destination,
                environment: {
                  'no_proxy': bypass,
                  'http_proxy': 'update.invalid:80',
                  'https_proxy': 'update.invalid:80',
                },
              ) ==
              'DIRECT')) {
    return 'DIRECT';
  }
  final route = HttpClient.findProxyFromEnvironment(
    destination,
    environment: environment,
  );
  return route == 'DIRECT' ? null : route;
}

IOHttpClientAdapter _socksAdapter(Uri proxy) {
  return IOHttpClientAdapter(
    createHttpClient: () {
      final client = HttpClient()..findProxy = null;
      client.connectionFactory = (target, _, _) async {
        if (proxy.isScheme('socks4') || proxy.isScheme('socks4a')) {
          return startSocks4Connection(proxy, target);
        }
        final timeout = client.connectionTimeout ?? const Duration(seconds: 10);
        final addresses = await InternetAddress.lookup(proxy.host)
            .timeout(timeout);
        final (username, password) = _proxyCredentials(proxy);
        final credentials = proxy.userInfo.isEmpty
            ? null
            : SocksCredentials(username, password);
        return SocksConnection.start(
          proxyHost: addresses.first,
          proxyPort: proxy.hasPort ? proxy.port : 1080,
          targetHost: target.host,
          targetPort: target.port,
          tlsHost: target.isScheme('https') ? target.host : null,
          credentials: credentials,
          timeout: timeout,
        );
      };
      return client;
    },
  );
}

(String, String) _proxyCredentials(Uri proxy) {
  final userInfo = proxy.userInfo;
  final separator = userInfo.indexOf(':');
  if (separator == -1) return (Uri.decodeComponent(userInfo), '');
  return (
    Uri.decodeComponent(userInfo.substring(0, separator)),
    Uri.decodeComponent(userInfo.substring(separator + 1)),
  );
}
