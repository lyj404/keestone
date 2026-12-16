import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

Future<ConnectionTask<Socket>> startSocks4Connection(
  Uri proxy,
  Uri target,
) async {
  final connect = await Socket.startConnect(
    proxy.host,
    proxy.hasPort ? proxy.port : 1080,
  );
  Socket? socket;
  var cancelled = false;
  final tunnel = connect.socket.then((connected) async {
    socket = connected;
    try {
      if (cancelled) throw const SocketException('SOCKS connection cancelled');
      final result = await _openTunnel(connected, proxy, target);
      socket = result;
      if (cancelled) throw const SocketException('SOCKS connection cancelled');
      return result;
    } catch (_) {
      socket?.destroy();
      rethrow;
    }
  });
  return ConnectionTask.fromSocket(tunnel, () {
    cancelled = true;
    connect.cancel();
    socket?.destroy();
  });
}

Future<Socket> _openTunnel(Socket socket, Uri proxy, Uri target) async {
  final remoteDns = proxy.isScheme('socks4a');
  final address = remoteDns
      ? const [0, 0, 0, 1]
      : (await InternetAddress.lookup(
          target.host,
          type: InternetAddressType.IPv4,
        )).first.rawAddress;
  final username = Uri.decodeComponent(proxy.userInfo.split(':').first);
  if (username.contains('\u0000')) {
    throw const SocketException('Invalid SOCKS4 user identifier');
  }
  socket.add([
    4,
    1,
    target.port >> 8,
    target.port & 0xff,
    ...address,
    ...utf8.encode(username),
    0,
    if (remoteDns) ...[...utf8.encode(target.host), 0],
  ]);
  await socket.flush();

  final chunks = StreamIterator(socket);
  final reply = <int>[];
  var consumed = 0;
  while (reply.length < 8 && await chunks.moveNext()) {
    final bytes = chunks.current;
    consumed = bytes.length.clamp(0, 8 - reply.length);
    reply.addAll(Uint8List.sublistView(bytes, 0, consumed));
  }
  if (reply.length != 8 || reply[0] != 0 || reply[1] != 90) {
    await chunks.cancel();
    throw const SocketException('SOCKS4 proxy rejected the connection');
  }
  if (target.isScheme('https')) {
    // The Dart socket transfers the paused read subscription to TLS.
    return SecureSocket.secure(socket, host: target.host);
  }
  return _BufferedSocket(socket, _remainingBytes(chunks, consumed));
}

Stream<Uint8List> _remainingBytes(
  StreamIterator<Uint8List> chunks,
  int consumed,
) async* {
  try {
    if (consumed < chunks.current.length) {
      yield Uint8List.sublistView(chunks.current, consumed);
    }
    while (await chunks.moveNext()) {
      yield chunks.current;
    }
  } finally {
    await chunks.cancel();
  }
}

// Keep the same socket and hand the downstream HTTP reader the remaining bytes.
class _BufferedSocket extends StreamView<Uint8List> implements Socket {
  _BufferedSocket(this._socket, super.stream);

  final Socket _socket;

  @override
  InternetAddress get address => _socket.address;
  @override
  InternetAddress get remoteAddress => _socket.remoteAddress;
  @override
  int get port => _socket.port;
  @override
  int get remotePort => _socket.remotePort;
  @override
  Encoding get encoding => _socket.encoding;
  @override
  set encoding(Encoding value) => _socket.encoding = value;
  @override
  Future<dynamic> get done => _socket.done;
  @override
  void add(List<int> data) => _socket.add(data);
  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      _socket.addError(error, stackTrace);
  @override
  Future<dynamic> addStream(Stream<List<int>> stream) =>
      _socket.addStream(stream);
  @override
  Future<dynamic> flush() => _socket.flush();
  @override
  Future<dynamic> close() => _socket.close();
  @override
  void destroy() => _socket.destroy();
  @override
  void write(Object? object) => _socket.write(object);
  @override
  void writeln([Object? object = '']) => _socket.writeln(object);
  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      _socket.writeAll(objects, separator);
  @override
  void writeCharCode(int charCode) => _socket.writeCharCode(charCode);
  @override
  bool setOption(SocketOption option, bool enabled) =>
      _socket.setOption(option, enabled);
  @override
  Uint8List getRawOption(RawSocketOption option) =>
      _socket.getRawOption(option);
  @override
  void setRawOption(RawSocketOption option) => _socket.setRawOption(option);
}
