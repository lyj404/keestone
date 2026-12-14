import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

const _maxRequest = 16 * 1024;
const _maxResponse = 256 * 1024;
const _nonceLength = 12;
const _tagLength = 16;
final _cipher = AesGcm.with256bits();
final _random = Random.secure();

/// One framed JSON request per local connection. The runner prepares the
/// private runtime directory before this listener is started.
class BrowserSocket {
  final ServerSocket _listener;
  final _clients = <Socket>{};
  final File? _endpoint;
  final RandomAccessFile? _lock;
  final SecretKey? _key;

  BrowserSocket._(this._listener) : _endpoint = null, _lock = null, _key = null;

  BrowserSocket._loopback(
    this._listener,
    this._endpoint,
    this._lock,
    this._key,
  );

  static Future<BrowserSocket> start(
    String path,
    Future<Map<String, Object?>> Function(Map<String, Object?>) handle, {
    bool encryptedLoopback = false,
  }) async {
    final server = encryptedLoopback
        ? await _startLoopback(path)
        : BrowserSocket._(
            await ServerSocket.bind(
              InternetAddress(path, type: InternetAddressType.unix),
              0,
            ),
          );
    server._listener.listen((socket) {
      if (server._clients.length >= 16) {
        socket.destroy();
        return;
      }
      server._clients.add(socket);
      unawaited(server._serve(socket, handle));
    });
    return server;
  }

  static Future<BrowserSocket> _startLoopback(String path) async {
    final endpoint = File(path);
    final lock = await File('$path.lock').open(mode: FileMode.append);
    ServerSocket? listener;
    try {
      await lock.lock(FileLock.exclusive);
      listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final key = List.generate(32, (_) => _random.nextInt(256));
      final port = ByteData(2)..setUint16(0, listener.port, Endian.little);
      final staging = await Directory(
        '${endpoint.parent.path}${Platform.pathSeparator}',
      ).createTemp('endpoint-');
      try {
        final file = File.fromUri(staging.uri.resolve('endpoint'));
        await file.writeAsBytes([...port.buffer.asUint8List(), ...key]);
        await file.rename(path);
      } finally {
        await staging.delete(recursive: true);
      }
      return BrowserSocket._loopback(listener, endpoint, lock, SecretKey(key));
    } catch (_) {
      await listener?.close();
      await lock.close();
      rethrow;
    }
  }

  Future<void> _serve(
    Socket socket,
    Future<Map<String, Object?>> Function(Map<String, Object?>) handle,
  ) async {
    final timer = Timer(const Duration(seconds: 5), socket.destroy);
    try {
      final key = _key;
      final challenge = key == null
          ? const <int>[]
          : List.generate(_nonceLength, (_) => _random.nextInt(256));
      if (key != null) {
        socket.add(challenge);
        await socket.flush();
      }
      final frame = await _readFrame(socket, encrypted: key != null);
      if (frame == null && key != null) return;
      List<int>? body = frame;
      List<int>? replyNonce;
      if (key != null && frame != null) {
        final nonce = frame.sublist(0, _nonceLength);
        if (nonce[0] & 0x80 != 0) return;
        body = await _cipher.decrypt(
          SecretBox(
            frame.sublist(_nonceLength, frame.length - _tagLength),
            nonce: nonce,
            mac: Mac(frame.sublist(frame.length - _tagLength)),
          ),
          secretKey: key,
          aad: challenge,
        );
        // Reserve the high bit for replies, keeping both nonce spaces disjoint.
        nonce[0] |= 0x80;
        replyNonce = nonce;
      }
      final request = _decodeRequest(body);
      Map<String, Object?> reply;
      try {
        reply = request == null
            ? {'error': 'invalidRequest'}
            : await handle(request);
      } catch (_) {
        reply = {'error': 'internalError'};
      }
      List<int> bytes = utf8.encode(jsonEncode(reply));
      if (bytes.length > _maxResponse) {
        bytes = utf8.encode('{"error":"responseTooLarge"}');
      }
      if (key != null && replyNonce != null) {
        final reply = await _cipher.encrypt(
          bytes,
          secretKey: key,
          nonce: replyNonce,
          aad: challenge,
        );
        bytes = [...reply.cipherText, ...reply.mac.bytes];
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

  Future<Uint8List?> _readFrame(
    Socket socket, {
    required bool encrypted,
  }) async {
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
      final overhead = encrypted ? _nonceLength + _tagLength : 0;
      if (expectedLength <= overhead ||
          expectedLength > _maxRequest + overhead) {
        return null;
      }
      if (body.length + chunk.length - offset > expectedLength) return null;
      body.add(Uint8List.sublistView(chunk, offset));
      if (body.length == expectedLength) return body.takeBytes();
    }
    return null;
  }

  Map<String, Object?>? _decodeRequest(List<int>? body) {
    if (body == null) return null;
    try {
      final parsed = jsonDecode(utf8.decode(body));
      return parsed is Map<String, Object?> ? parsed : null;
    } on FormatException {
      return null;
    }
  }

  Future<void> close() async {
    await _listener.close();
    for (final socket in _clients.toList()) {
      socket.destroy();
    }
    try {
      await _endpoint?.delete();
    } on FileSystemException {
      // A stale endpoint is replaced the next time the desktop starts.
    } finally {
      await _lock?.close();
    }
  }
}
