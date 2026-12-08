import 'package:kpasslib/kpasslib.dart';

import '../../database/data/database_service.dart';
import '../data/autofill_matcher.dart';

enum AutofillAssociationResult {
  skipped,
  unchanged,
  saved,
  savedLocally,
  failed,
  unavailable,
}

class AutofillAppAssociation {
  static final _packageName = RegExp(
    r'^[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z][A-Za-z0-9_]*)+$',
  );
  static final _applicationField = RegExp(r'^AndroidApp(_[1-9][0-9]*)?$');

  static bool isValidPackage(String? packageName) =>
      packageName != null &&
      packageName.trim() == packageName &&
      _packageName.hasMatch(packageName);

  static bool _isAssociated(KdbxEntry entry, String packageName) =>
      entry.fields.entries.any(
        (field) =>
            _applicationField.hasMatch(field.key) &&
            field.value.text.trim() == packageName,
      ) ||
      AutofillMatcher.parseUrlField(entry.fields['URL']?.text ?? '').any(
        (token) => token.isPackage && token.value == packageName.toLowerCase(),
      );

  static Future<AutofillAssociationResult> remember({
    required bool remember,
    required String? packageName,
    required String entryUuid,
    required DatabaseService service,
    required KdbxDatabase database,
    required bool Function() isCurrent,
    required Future<bool> Function(
      void Function() mutate,
      void Function() onLocalCommitted,
    )
    save,
  }) async {
    if (!remember) return AutofillAssociationResult.skipped;
    if (!isValidPackage(packageName)) return AutofillAssociationResult.failed;
    bool current() => identical(service.db, database) && isCurrent();
    if (!current()) return AutofillAssociationResult.unavailable;
    final entry = service.findEntryByUuid(KdbxUuid.fromString(entryUuid));
    if (entry == null || service.isInRecycleBin(entry)) {
      return AutofillAssociationResult.unavailable;
    }
    bool available() =>
        current() &&
        identical(service.findEntryByUuid(entry.uuid), entry) &&
        !service.isInRecycleBin(entry);
    if (_isAssociated(entry, packageName!)) {
      return AutofillAssociationResult.unchanged;
    }
    String? addedKey;
    KdbxTextField? addedField;
    KdbxEntry? historyEntry;
    KdbxTimes? previousTimes;
    KdbxTime? modifiedAt;
    var committed = false;
    var completed = false;
    try {
      completed = await save(() {
        if (!available()) {
          throw StateError('autofill_association_unavailable');
        }
        if (_isAssociated(entry, packageName)) return;
        var index = 0;
        String suffix() => index == 0 ? '' : '_$index';
        while (entry.fields.containsKey('AndroidApp${suffix()}') ||
            entry.fields.containsKey('AndroidApp Signature${suffix()}')) {
          index++;
        }
        addedKey = 'AndroidApp${suffix()}';
        addedField = KdbxTextField.fromText(text: packageName);
        previousTimes = KdbxTimes.copyFrom(entry.times);
        entry.pushHistory();
        historyEntry = entry.history.last;
        entry.times.touch();
        modifiedAt = entry.times.modification;
        entry.fields[addedKey!] = addedField!;
        service.markDirty();
      }, () => committed = true);
    } catch (_) {
      completed = false;
    }
    if (!committed &&
        addedKey != null &&
        identical(entry.fields[addedKey], addedField)) {
      entry.fields.remove(addedKey);
      final historyIndex = entry.history.indexOf(historyEntry!);
      if (historyIndex >= 0) {
        entry.removeFromHistory(start: historyIndex, end: historyIndex + 1);
      }
      if (identical(entry.times.modification, modifiedAt)) {
        entry.times.modification = previousTimes!.modification;
      }
      if (identical(entry.times.access, modifiedAt)) {
        entry.times.access = previousTimes!.access;
      }
      if (identical(service.db, database)) service.markDirty();
    }
    if (!available()) return AutofillAssociationResult.unavailable;
    if (!committed) return AutofillAssociationResult.failed;
    return completed
        ? AutofillAssociationResult.saved
        : AutofillAssociationResult.savedLocally;
  }
}
