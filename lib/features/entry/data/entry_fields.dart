import 'package:kpasslib/kpasslib.dart';

import '../../../core/constants/app_constants.dart';
import '../../../l10n/app_localizations.dart';

const protectedFieldMask = '********';

bool isVisibleEntryField(String key) =>
    AppConstants.standardKeys.contains(key) ||
    !AppConstants.isInternalField(key);

bool isProtectedEntryField(String key, KdbxTextField? value) =>
    key == 'Password' || value is ProtectedTextField;

String entryFieldLabel(String key, AppLocalizations l10n) => switch (key) {
  'Title' => l10n.title,
  'UserName' => l10n.username,
  'Password' => l10n.password,
  'URL' => l10n.url,
  'Notes' => l10n.notes,
  _ => key,
};

void setEntryFieldOrder(KdbxEntry entry, Iterable<String> order) {
  final previous = entry.fields;
  final keys = order.toSet();
  entry.fields = {
    for (final key in keys)
      if (previous.containsKey(key)) key: previous[key]!,
    for (final field in previous.entries)
      if (!keys.contains(field.key)) field.key: field.value,
  };
}
