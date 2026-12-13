import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const _maxRequest = 16 * 1024;
const _maxResponse = 256 * 1024;

/// One framed JSON request per local connection. The runner prepares the
/// private runtime directory before this listener is started.
class BrowserSocket {
  final ServerSocket _listener;
  final _clients = <Socket>{};

  BrowserSocket._(this._listener);

  static Future<BrowserSocket> start(
    String path,
    Future<Map<String, Object?>> Function(Map<String, Object?>) handle,
  ) async {
    final listener = await ServerSocket.bind(
      InternetAddress(path, type: InternetAddressType.unix),
      0,
    );
    final server = BrowserSocket._(listener);
    listener.listen((socket) {
      if (server._clients.length >= 16) {
        socket.destroy();
        return;
      }
      server._clients.add(socket);
      unawaited(server._serve(socket, handle));
    });
    return server;
  }

  Future<void> _serve(
    Socket socket,
    Future<Map<String, Object?>> Function(Map<String, Object?>) handle,
  ) async {
    final timer = Timer(const Duration(seconds: 5), socket.destroy);
    try {
      final request = await _readRequest(socket);
      Map<String, Object?> reply;
      try {
        reply = request == null
            ? {'error': 'invalidRequest'}
            : await handle(request);
      } catch (_) {
        reply = {'error': 'internalError'};
      }
      var bytes = utf8.encode(jsonEncode(reply));
      if (bytes.length > _maxResponse) {
        bytes = utf8.encode('{"error":"responseTooLarge"}');
      }
      final header = ByteData(4)..setUint32(0, bytes.length, Endian.little);
      socket.add(header.buffer.asUint8List());
      socket.add(bytes);
      await socket.flush();
    } catch (_) {
      // A timed-out or disconnected peer cannot receive a response.
    } finally {
      timer.cancel();
      _clients.remove(socket);
      socket.destroy();
    }
  }

  Future<Map<String, Object?>?> _readRequest(Socket socket) async {
    final header = ByteData(4);
    final body = BytesBuilder(copy: false);
    var headerLength = 0;
    var expectedLength = 0;
    await for (final chunk in socket) {
      var offset = 0;
      while (headerLength < 4 && offset < chunk.length) {
        header.setUint8(headerLength++, chunk[offset++]);
      }
      if (headerLength < 4) continue;
      expectedLength = header.getUint32(0, Endian.little);
      if (expectedLength == 0 || expectedLength > _maxRequest) return null;
      if (body.length + chunk.length - offset > expectedLength) return null;
      body.add(Uint8List.sublistView(chunk, offset));
      if (body.length == expectedLength) {
        try {
          final parsed = jsonDecode(utf8.decode(body.takeBytes()));
          return parsed is Map<String, Object?> ? parsed : null;
        } on FormatException {
          return null;
        }
      }
    }
    return null;
  }

  Future<void> close() async {
    await _listener.close();
    for (final socket in _clients.toList()) {
      socket.destroy();
    }
  }
}
