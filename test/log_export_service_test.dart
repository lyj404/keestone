import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/core/services/log_export_service.dart';

void main() {
  test('reads only the native autofill logs, oldest first', () async {
    final directory = await Directory.systemTemp.createTemp('autofill_logs_');
    addTearDown(() => directory.delete(recursive: true));

    expect(await LogExportService.readAndroidDiagnostics(directory), isEmpty);
    await File('${directory.path}/android-autofill.log.1')
        .writeAsString('older request\n');
    await File('${directory.path}/android-autofill.log')
        .writeAsString('newer request\n');
    await File('${directory.path}/keestone_autofill_snapshot.key')
        .writeAsString('not a log');

    final bytes = await LogExportService.readAndroidDiagnostics(directory);
    expect(utf8.decode(bytes), 'older request\nnewer request\n');
  });
}
