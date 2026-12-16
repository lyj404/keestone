import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

final _resolver = _GioProxyResolver.tryLoad();
final _pendingLookups = <Uri, Future<List<Uri>>>{};

typedef _LookupProxy = Pointer<Pointer<Utf8>> Function(
  Pointer<Void> resolver,
  Pointer<Utf8> uri,
  Pointer<Void> cancellable,
  Pointer<Void> error,
);

Future<List<Uri>> findLinuxSystemProxies(Uri destination) {
  // The caller can time out while GIO is still blocked. Repeated checks for
  // the same destination can share the outstanding native call.
  return _pendingLookups.putIfAbsent(destination, () {
    return Isolate.run(() => _lookupSystemProxies(destination))
        .whenComplete(() {
          _pendingLookups.remove(destination);
        });
  });
}

List<Uri> _lookupSystemProxies(Uri destination) =>
    _resolver?.lookup(destination) ?? [Uri(scheme: 'direct')];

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

  List<Uri> lookup(Uri destination) {
    final resolver = _getDefault();
    // GIO supplies a direct-only dummy when no desktop resolver is installed.
    if (resolver == nullptr ||
        _getTypeName(resolver).toDartString() == 'GDummyProxyResolver') {
      return [Uri(scheme: 'direct')];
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
        final routes = [
          for (var index = 0; proxies[index] != nullptr; index++)
            Uri.parse(proxies[index].toDartString()),
        ];
        if (routes.isEmpty) {
          throw HttpException('No system proxy route', uri: destination);
        }
        return routes;
      } finally {
        _free(proxies);
      }
    });
  }
}
