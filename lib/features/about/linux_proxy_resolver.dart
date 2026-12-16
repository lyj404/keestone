import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

final _resolver = _GioProxyResolver.tryLoad();

typedef _LookupProxy = Pointer<Pointer<Utf8>> Function(
  Pointer<Void> resolver,
  Pointer<Utf8> uri,
  Pointer<Void> cancellable,
  Pointer<Void> error,
);

String findLinuxSystemProxy(Uri destination) {
  final resolver = _resolver;
  if (resolver == null) return HttpClient.findProxyFromEnvironment(destination);
  return resolver.findProxy(destination);
}

class _GioProxyResolver {
  _GioProxyResolver(
    DynamicLibrary gio,
    DynamicLibrary glib,
    DynamicLibrary gobject,
  ) : _getDefault = gio
          .lookupFunction<Pointer<Void> Function(), Pointer<Void> Function()>(
            'g_proxy_resolver_get_default',
          ),
      _getTypeName = gobject
          .lookupFunction<
            Pointer<Utf8> Function(Pointer<Void>),
            Pointer<Utf8> Function(Pointer<Void>)
          >('g_type_name_from_instance'),
      _lookup = gio.lookupFunction<_LookupProxy, _LookupProxy>(
        'g_proxy_resolver_lookup',
      ),
      _free = glib
          .lookupFunction<
            Void Function(Pointer<Pointer<Utf8>>),
            void Function(Pointer<Pointer<Utf8>>)
          >('g_strfreev');

  final Pointer<Void> Function() _getDefault;
  final Pointer<Utf8> Function(Pointer<Void>) _getTypeName;
  final _LookupProxy _lookup;
  final void Function(Pointer<Pointer<Utf8>>) _free;

  static _GioProxyResolver? tryLoad() {
    try {
      return _GioProxyResolver(
        DynamicLibrary.open('libgio-2.0.so.0'),
        DynamicLibrary.open('libglib-2.0.so.0'),
        DynamicLibrary.open('libgobject-2.0.so.0'),
      );
    } on ArgumentError {
      return null;
    }
  }

  String findProxy(Uri destination) {
    final resolver = _getDefault();
    // GIO supplies a direct-only dummy when no desktop resolver is installed.
    if (resolver == nullptr ||
        _getTypeName(resolver).toDartString() == 'GDummyProxyResolver') {
      return HttpClient.findProxyFromEnvironment(destination);
    }
    return using((arena) {
      final proxies = _lookup(
        resolver,
        destination.toString().toNativeUtf8(allocator: arena),
        nullptr,
        nullptr,
      );
      if (proxies == nullptr) {
        throw HttpException(
          'Could not resolve the system proxy',
          uri: destination,
        );
      }
      try {
        final routes = <String>[];
        for (var index = 0; proxies[index] != nullptr; index++) {
          final proxy = Uri.tryParse(proxies[index].toDartString());
          if (proxy == null) continue;
          if (proxy.scheme == 'direct') {
            routes.add('DIRECT');
          } else if (proxy.scheme == 'http' && proxy.host.isNotEmpty) {
            final host = proxy.host.contains(':')
                ? '[${proxy.host}]'
                : proxy.host;
            final credentials = proxy.userInfo.isEmpty
                ? ''
                : '${proxy.userInfo}@';
            routes.add('PROXY $credentials$host:${proxy.port}');
          }
        }
        if (routes.isEmpty) {
          throw HttpException(
            'No supported system proxy route',
            uri: destination,
          );
        }
        return routes.join('; ');
      } finally {
        _free(proxies);
      }
    });
  }
}
