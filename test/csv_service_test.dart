import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/features/autofill/data/autofill_matcher.dart';
import 'package:keestone/features/database/data/csv_service.dart';

const protonHeader =
    'type,name,url,autofillUrls,email,username,password,note,totp,'
    'createTime,modifyTime,vault';

void main() {
  final service = CsvService();

  test('keeps each Proton default URL as a separate autofill target', () {
    final entry = service.importFromCsv('''
$protonHeader
login,Example,"https://example.com/, https://example.net/",,alice@example.com,,example-password,,,,,
''').single;

    expect(AutofillMatcher.parseUrlField(entry.url), [
      (value: 'example.com', isPackage: false),
      (value: 'example.net', isPackage: false),
    ]);
  });

  test('imports explicit Android URLs and preserves restrictive rules', () {
    final entry = service.importFromCsv('''
$protonHeader
login,Example,https://example.com/,"[{""url"":""https://example.com/"",""mode"":0},{""url"":""androidapp://com.example.app"",""mode"":0},{""url"":""https://restricted.example.net/"",""mode"":1},{""url"":""androidapp://com.example.blocked"",""mode"":2}]",alice@example.com,,example-password,,,,,
''').single;

    expect(AutofillMatcher.parseUrlField(entry.url), [
      (value: 'example.com', isPackage: false),
      (value: 'com.example.app', isPackage: true),
    ]);
    expect(
      entry.customFields['autofillUrls'],
      contains('restricted.example.net'),
    );
  });

  test('falls back to Proton flat URLs when the rules are malformed', () {
    final entry = service.importFromCsv('''
$protonHeader
login,Example,"https://example.com/, https://example.net/",invalid-json,alice@example.com,,example-password,,,,,
''').single;

    expect(AutofillMatcher.parseUrlField(entry.url), [
      (value: 'example.com', isPackage: false),
      (value: 'example.net', isPackage: false),
    ]);
    expect(entry.customFields['autofillUrls'], 'invalid-json');
  });

  test('uses the login email only when the Proton username is blank', () {
    final entries = service.importFromCsv('''
$protonHeader
login,example.com,https://example.com,,alice@example.com,   ,example-password,,,,,
login,Other site,https://other.example,,bob@example.com,bob,other-password,,,,,
login,Password only,https://password.example,,,,example-password,,,,,
note,Note,,,note@example.com,,,Example note,,,,
''');

    expect(entries.map((entry) => entry.title), [
      'example.com',
      'Other site',
      'Password only',
      'Note',
    ]);
    expect(entries.map((entry) => entry.username), [
      'alice@example.com',
      'bob',
      '',
      '',
    ]);
    expect(entries.first.password, 'example-password');
    expect(entries.first.customFields['email'], 'alice@example.com');
    expect(entries[1].customFields['email'], 'bob@example.com');
    expect(entries.last.customFields['email'], 'note@example.com');
  });

  test('recognizes Proton fields even when columns have moved', () {
    final entry = service.importFromCsv('''
username,email,password,autofillUrls,name,type
,alice@example.com,example-password,,Example,login
''').single;

    expect(entry.title, 'Example');
    expect(entry.username, 'alice@example.com');
  });

  test('leaves the email in a custom field for generic CSVs', () {
    final entry = service.importFromCsv('''
name,username,email,password
Example,,alice@example.com,example-password
''').single;

    expect(entry.username, isEmpty);
    expect(entry.customFields['email'], 'alice@example.com');
  });
}
