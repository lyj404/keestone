import 'dart:io';
import 'dart:typed_data';

import 'package:cryptography/dart.dart';
import 'package:kpasslib/kpasslib.dart';

String? kdbxFingerprint(Uint8List bytes) {
  if (!_hasKdbxSignature(bytes)) return null;
  return _hex(const DartSha256().hashSync(bytes).bytes);
}

Future<String?> readKdbxFingerprint(String path) async {
  final file = await File(path).open();
  try {
    final signature = await file.read(8);
    if (!_hasKdbxSignature(signature)) return null;
    final sink = const DartSha256().newHashSink()..add(signature);
    while (true) {
      final chunk = await file.read(64 * 1024);
      if (chunk.isEmpty) break;
      sink.add(chunk);
    }
    sink.close();
    return _hex(sink.hashSync().bytes);
  } finally {
    await file.close();
  }
}

bool _hasKdbxSignature(Uint8List bytes) {
  if (bytes.length < 8) return false;
  final header = ByteData.sublistView(bytes, 0, 8);
  return header.getUint32(0, Endian.little) == Signatures.fileMagic &&
      header.getUint32(4, Endian.little) == Signatures.sig2Kdbx;
}

String _hex(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
