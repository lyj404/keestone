import 'dart:convert';

import 'package:kpasslib/kpasslib.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../entry/data/entry_fields.dart';

/// One field in a built-in template.
class TemplateField {
  final String key;
  final String Function(AppLocalizations l10n) label;
  final bool protected;
  final bool multiline;

  const TemplateField({
    required this.key,
    required this.label,
    this.protected = false,
    this.multiline = false,
  });
}

class EntryTemplate {
  final String id;
  final KdbxIcon icon;
  final List<TemplateField> fields;
  final String? customName;

  const EntryTemplate({
    required this.id,
    required this.icon,
    required this.fields,
    this.customName,
  });
}

TemplateField _standard(String key, String Function(AppLocalizations) label) =>
    TemplateField(key: key, label: label);

TemplateField configuredTemplateField(String key, {bool protected = false}) =>
    TemplateField(
      key: key,
      label: (l10n) => entryFieldLabel(key, l10n),
      protected: key == 'Password' || protected,
    );

const _customTemplatesKey = 'KeeStone.EntryTemplates.v1';

List<EntryTemplate> readCustomTemplates(KdbxDatabase db) {
  final data = db.meta.customData.map[_customTemplatesKey]?.value;
  if (data == null) return [];
  final Object? decoded;
  try {
    decoded = jsonDecode(data);
  } on FormatException {
    return [];
  }
  if (decoded is! List) return [];
  final result = <EntryTemplate>[];
  final ids = <String>{};
  for (final item in decoded) {
    if (item
        case {
          'id': final String id,
          'name': final String name,
          'fields': final List fields,
        }
        when id.startsWith('custom:') && name.trim().isNotEmpty) {
      final keys = <String>{};
      final definitions = <TemplateField>[];
      for (final field in fields) {
        if (field
            case {'key': final String key, 'protected': final bool protected}
            when key.trim().isNotEmpty &&
                isVisibleEntryField(key) &&
                keys.add(key)) {
          definitions.add(configuredTemplateField(key, protected: protected));
        }
      }
      if (keys.contains('Title') &&
          definitions.length == fields.length &&
          ids.add(id)) {
        result.add(
          EntryTemplate(
            id: id,
            icon: KdbxIcon.key,
            fields: definitions,
            customName: name,
          ),
        );
      }
    }
  }
  return result;
}

void writeCustomTemplates(KdbxDatabase db, List<EntryTemplate> templates) {
  db.meta.customData.map[_customTemplatesKey] = KdbxCustomItem(
    value: jsonEncode([
      for (final template in templates)
        {
          'id': template.id,
          'name': template.customName,
          'fields': [
            for (final field in template.fields)
              {'key': field.key, 'protected': field.protected},
          ],
        },
    ]),
    modification: KdbxTime(DateTime.now()),
  );
}

/// Built-in templates shown in the new-entry flow, starting with the default.
final builtInTemplates = <EntryTemplate>[
  EntryTemplate(id: 'login', icon: KdbxIcon.key, fields: []),
  EntryTemplate(
    id: 'bankAccount',
    icon: KdbxIcon.homebanking,
    fields: [
      _standard('Title', _lBankName),
      _standard('UserName', _lAccountHolder),
      TemplateField(key: 'BankName', label: _lBankName),
      TemplateField(key: 'AccountNumber', label: _lAccountNumber),
      TemplateField(key: 'RoutingNumber', label: _lRoutingNumber),
      _standard('Password', _lPassword),
      TemplateField(key: 'SWIFT', label: _lSwift),
      TemplateField(key: 'IBAN', label: _lIban),
      _standard('Notes', _lNotes),
    ],
  ),
  EntryTemplate(
    id: 'creditCard',
    icon: KdbxIcon.money,
    fields: [
      _standard('Title', _lCardName),
      TemplateField(key: 'CardType', label: _lCardType),
      TemplateField(key: 'CardNumber', label: _lCardNumber, protected: true),
      TemplateField(key: 'CardholderName', label: _lCardholderName),
      TemplateField(key: 'ExpirationDate', label: _lExpirationDate),
      TemplateField(key: 'CVV', label: _lCvv, protected: true),
      TemplateField(key: 'PIN', label: _lPin, protected: true),
      _standard('Notes', _lNotes),
    ],
  ),
  EntryTemplate(
    id: 'secureNote',
    icon: KdbxIcon.note,
    fields: [
      _standard('Title', _lTitle),
      TemplateField(key: 'NoteContent', label: _lNoteContent, multiline: true),
    ],
  ),
  EntryTemplate(
    id: 'server',
    icon: KdbxIcon.networkServer,
    fields: [
      _standard('Title', _lServerName),
      _standard('URL', _lUrl),
      _standard('UserName', _lUsername),
      _standard('Password', _lPassword),
      TemplateField(key: 'Host', label: _lHost),
      TemplateField(key: 'Port', label: _lPort),
      TemplateField(key: 'AdminUsername', label: _lAdminUsername),
      TemplateField(
        key: 'AdminPassword',
        label: _lAdminPassword,
        protected: true,
      ),
      _standard('Notes', _lNotes),
    ],
  ),
  EntryTemplate(
    id: 'identity',
    icon: KdbxIcon.identity,
    fields: [
      _standard('Title', _lIdentityName),
      TemplateField(key: 'FullName', label: _lFullName),
      TemplateField(key: 'IDNumber', label: _lIdNumber, protected: true),
      TemplateField(key: 'PhoneNumber', label: _lPhoneNumber),
      TemplateField(key: 'Email', label: _lEmail),
      TemplateField(key: 'Address', label: _lAddress, multiline: true),
      _standard('Notes', _lNotes),
    ],
  ),
  EntryTemplate(
    id: 'softwareLicense',
    icon: KdbxIcon.certificate,
    fields: [
      _standard('Title', _lSoftwareName),
      TemplateField(key: 'LicenseKey', label: _lLicenseKey, protected: true),
      TemplateField(key: 'LicensedTo', label: _lLicensedTo),
      TemplateField(key: 'Version', label: _lVersion),
      TemplateField(key: 'PurchaseDate', label: _lPurchaseDate),
      _standard('Notes', _lNotes),
    ],
  ),
];

EntryTemplate? templateById(String id) {
  for (final t in builtInTemplates) {
    if (t.id == id) return t;
  }
  return null;
}

// Label resolvers keep the template table const while translations come from
// the caller's l10n instance.
String _lTitle(AppLocalizations l) => l.title;
String _lUsername(AppLocalizations l) => l.username;
String _lPassword(AppLocalizations l) => l.password;
String _lUrl(AppLocalizations l) => l.url;
String _lNotes(AppLocalizations l) => l.notes;
String _lBankName(AppLocalizations l) => l.tplBankName;
String _lAccountHolder(AppLocalizations l) => l.tplAccountHolder;
String _lAccountNumber(AppLocalizations l) => l.tplAccountNumber;
String _lRoutingNumber(AppLocalizations l) => l.tplRoutingNumber;
String _lSwift(AppLocalizations l) => l.tplSwift;
String _lIban(AppLocalizations l) => l.tplIban;
String _lCardName(AppLocalizations l) => l.tplCardName;
String _lCardType(AppLocalizations l) => l.tplCardType;
String _lCardNumber(AppLocalizations l) => l.tplCardNumber;
String _lCardholderName(AppLocalizations l) => l.tplCardholderName;
String _lExpirationDate(AppLocalizations l) => l.tplExpirationDate;
String _lCvv(AppLocalizations l) => l.tplCvv;
String _lPin(AppLocalizations l) => l.tplPin;
String _lNoteContent(AppLocalizations l) => l.tplNoteContent;
String _lServerName(AppLocalizations l) => l.tplServerName;
String _lHost(AppLocalizations l) => l.tplHost;
String _lPort(AppLocalizations l) => l.tplPort;
String _lAdminUsername(AppLocalizations l) => l.tplAdminUsername;
String _lAdminPassword(AppLocalizations l) => l.tplAdminPassword;
String _lIdentityName(AppLocalizations l) => l.tplIdentityName;
String _lFullName(AppLocalizations l) => l.tplFullName;
String _lIdNumber(AppLocalizations l) => l.tplIdNumber;
String _lPhoneNumber(AppLocalizations l) => l.tplPhoneNumber;
String _lEmail(AppLocalizations l) => l.tplEmail;
String _lAddress(AppLocalizations l) => l.tplAddress;
String _lSoftwareName(AppLocalizations l) => l.tplSoftwareName;
String _lLicenseKey(AppLocalizations l) => l.tplLicenseKey;
String _lLicensedTo(AppLocalizations l) => l.tplLicensedTo;
String _lVersion(AppLocalizations l) => l.tplVersion;
String _lPurchaseDate(AppLocalizations l) => l.tplPurchaseDate;

String templateDisplayName(EntryTemplate template, AppLocalizations l10n) {
  final customName = template.customName;
  if (customName != null) return customName;
  switch (template.id) {
    case 'login':
      return l10n.tplLogin;
    case 'bankAccount':
      return l10n.tplBankAccount;
    case 'creditCard':
      return l10n.tplCreditCard;
    case 'secureNote':
      return l10n.tplSecureNote;
    case 'server':
      return l10n.tplServer;
    case 'identity':
      return l10n.tplIdentity;
    case 'softwareLicense':
      return l10n.tplSoftwareLicense;
  }
  return template.id;
}

IconData templateIcon(KdbxIcon icon) => switch (icon) {
  KdbxIcon.homebanking => Icons.account_balance_rounded,
  KdbxIcon.money => Icons.credit_card_rounded,
  KdbxIcon.note => Icons.note_rounded,
  KdbxIcon.networkServer => Icons.dns_rounded,
  KdbxIcon.identity => Icons.badge_rounded,
  KdbxIcon.certificate => Icons.verified_rounded,
  _ => Icons.key_rounded,
};
