import 'package:flutter_test/flutter_test.dart';
import 'package:keestone/features/database/data/csv_service.dart';

const protonHeader =
    'type,name,url,autofillUrls,email,username,password,note,totp,'
    'createTime,modifyTime,vault';

void main() {
  final service = CsvService();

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
