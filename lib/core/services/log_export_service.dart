import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:path_provider/path_provider.dart';

import '../utils/logger.dart';

/// Saves the current app log and available Android autofill diagnostics.
class LogExportService {
  LogExportService._();

  /// Returns true when the user picked a location and the log was written.
  static Future<bool> export() async {
    await fileLogOutput.flush();
    final files = await fileLogOutput.collectLogFiles();
    final output = BytesBuilder(copy: false);
    if (files.isNotEmpty) output.add(await files.first.readAsBytes());
    if (Platform.isAndroid) {
      try {
        final directory = await getApplicationSupportDirectory();
        final diagnostics = await readAndroidDiagnostics(directory);
        if (diagnostics.isNotEmpty) {
          output.add(
            utf8.encode('\n--- Android autofill diagnostics (UTC) ---\n'),
          );
          output.add(diagnostics);
        } else if (output.isNotEmpty) {
          output.add(
            utf8.encode('\nNo native Android autofill events recorded.\n'),
          );
        }
      } catch (_) {
        if (output.isNotEmpty) {
          output.add(
            utf8.encode('\nAndroid autofill diagnostics unavailable.\n'),
          );
        }
      }
    }
    if (output.isEmpty) return false;

    // saveFile writes [bytes] to the chosen location itself (on desktop it
    // uses a portal/native dialog and returns a file URI).
    final result = await FilePicker.saveFile(
      dialogTitle: 'Export Logs',
      fileName: 'keestone.log',
      mimeType: 'text/plain',
      bytes: output.takeBytes(),
    );
    return result != null;
  }

  @visibleForTesting
  static Future<Uint8List> readAndroidDiagnostics(Directory directory) async {
    final output = BytesBuilder(copy: false);
    for (final name in ['android-autofill.log.1', 'android-autofill.log']) {
      final file = File('${directory.path}/$name');
      try {
        output.add(await file.readAsBytes());
      } on PathNotFoundException {
        continue;
      }
    }
    return output.takeBytes();
  }
}
