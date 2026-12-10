import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart' show ConflictAlgorithm;
import 'package:purlnote/cloud/cloud_docs.dart';
import 'package:purlnote/cloud/cloud_store.dart';
import 'package:purlnote/cloud/cloud_sync.dart';
import 'package:purlnote/data/local_database.dart';

import 'support/fakes.dart';

/// iCloud in memory: every save or delete bumps a version, and a fetch
/// returns what changed after the version in its token.
class FakeCloud implements CloudStore {
  final Map<String, String> records = {};
  final Map<String, int> changedAt = {};
  final Map<String, int> deletedAt = {};
  int version = 0;
  CloudStatus nextStatus = CloudStatus.available;

  @override
  Future<CloudStatus> status() async => nextStatus;

  @override
  Future<CloudChanges> fetchChanges(String? token) async {
    final since = token == null ? 0 : int.parse(token);
    return CloudChanges(
      records: [
        for (final entry in records.entries)
          if (changedAt[entry.key]! > since) CloudRecord(name: entry.key, payload: entry.value),
      ],
      deleted: [
        for (final entry in deletedAt.entries)
          if (entry.value > since && !records.containsKey(entry.key)) entry.key,
      ],
      token: '$version',
    );
  }

  @override
  Future<void> save(List<CloudRecord> saved) async {
    for (final record in saved) {
      records[record.name] = record.payload;
      changedAt[record.name] = ++version;
    }
  }

  @override
  Future<void> delete(List<String> names) async {
    for (final name in names) {
      records.remove(name);
      deletedAt[name] = ++version;
    }
  }

  @override
  Future<String?> downloadFile(String name) async => null;
}

Future<int> addLocalProject(LocalDatabase db, String name) async {
  final id = await db.sqlite.insert('local_project', {
    'body': jsonEncode({'name': name, 'status_name': 'In progress'}),
    'created_at': 1,
  });
  return -id;
}

Future<void> setRows(LocalDatabase db, int projectId, int rows) async {
  await db.sqlite.delete('counter', where: 'project_id = ?', whereArgs: [projectId]);
  await db.sqlite.insert('counter', {'project_id': projectId, 'label': 'Rows', 'value': rows, 'sort_order': 0});
}

Future<int?> rowsOf(LocalDatabase db, int projectId) async {
  final rows = await db.sqlite.query('counter', where: 'project_id = ? AND label = ?', whereArgs: [projectId, 'Rows']);
  return rows.isEmpty ? null : rows.first['value'] as int;
}

Future<void> addMark(LocalDatabase db, String sha, String kind, {String? text, int page = 1}) async {
  await db.sqlite.insert('annotation', {
    'file_sha256': sha,
    'page': page,
    'kind': kind,
    'geometry': jsonEncode({'x': 0.1, 'y': 0.2}),
    'note_text': text,
    'created_at': 1,
    'updated_at': 1,
  });
}

Future<List<String>> marksOf(LocalDatabase db, String sha) async {
  final rows = await db.sqlite.query('annotation', where: 'file_sha256 = ?', whereArgs: [sha], orderBy: 'kind');
  return [for (final row in rows) '${row['kind']}:${row['note_text'] ?? ''}'];
}

const sha = 'abc123';

void main() {
  late FakeCloud cloud;
  late LocalDatabase iphone;
  late LocalDatabase ipad;
  late CloudSync iphoneSync;
  late CloudSync ipadSync;

  setUp(() async {
    cloud = FakeCloud();
    iphone = await emptyDatabase();
    ipad = await emptyDatabase();
    iphoneSync = CloudSync(store: cloud, database: iphone);
    ipadSync = CloudSync(store: cloud, database: ipad);
  });

  test('a project made on the iPhone, with its row count, appears on the iPad', () async {
    final id = await addLocalProject(iphone, 'Ava Jacket');
    await setRows(iphone, id, 31);

    expect((await iphoneSync.sync()).outcome, CloudOutcome.synced);
    expect((await ipadSync.sync()).outcome, CloudOutcome.synced);

    final onIpad = await ipad.sqlite.query('local_project');
    expect(onIpad, hasLength(1));
    final body = jsonDecode(onIpad.first['body'] as String) as Map<String, dynamic>;
    expect(body['name'], 'Ava Jacket');
    expect(await rowsOf(ipad, -(onIpad.first['id'] as int)), 31);
  });

  test('when both devices count rows before syncing, the higher count wins', () async {
    await setRows(iphone, 42, 10);
    await iphoneSync.sync();
    await ipadSync.sync();
    expect(await rowsOf(ipad, 42), 10);

    await setRows(iphone, 42, 12);
    await setRows(ipad, 42, 15);
    await iphoneSync.sync();
    await ipadSync.sync();
    await iphoneSync.sync();

    expect(await rowsOf(iphone, 42), 15);
    expect(await rowsOf(ipad, 42), 15);
  });

  test('marks made on each device are kept on both', () async {
    await addMark(iphone, sha, 'highlight');
    await iphoneSync.sync();
    await ipadSync.sync();

    await addMark(iphone, sha, 'note', text: 'Use 4 mm here');
    await addMark(ipad, sha, 'pen');
    await iphoneSync.sync();
    await ipadSync.sync();
    await iphoneSync.sync();

    const expected = ['highlight:', 'note:Use 4 mm here', 'pen:'];
    expect(await marksOf(iphone, sha), expected);
    expect(await marksOf(ipad, sha), expected);
  });

  test('a mark removed on one device goes on the other', () async {
    await addMark(iphone, sha, 'highlight');
    await addMark(iphone, sha, 'note', text: 'Keep me');
    await iphoneSync.sync();
    await ipadSync.sync();
    expect(await marksOf(ipad, sha), hasLength(2));

    await iphone.sqlite.delete('annotation', where: 'kind = ?', whereArgs: ['highlight']);
    await iphoneSync.sync();
    await ipadSync.sync();

    expect(await marksOf(ipad, sha), ['note:Keep me']);
  });

  test('the first sync asks before putting two notebooks together, then keeps both', () async {
    await addLocalProject(iphone, 'Socks');
    await iphoneSync.sync();
    await addLocalProject(ipad, 'Hat');

    final first = await ipadSync.sync();
    expect(first.outcome, CloudOutcome.needsApproval);
    expect(first.preview?.projects, 1);
    expect(await ipad.sqlite.query('local_project'), hasLength(1), reason: 'nothing changes before the answer');

    expect((await ipadSync.sync(approved: true)).outcome, CloudOutcome.synced);
    await iphoneSync.sync();

    for (final db in [iphone, ipad]) {
      final names = [
        for (final row in await db.sqlite.query('local_project'))
          (jsonDecode(row['body'] as String) as Map<String, dynamic>)['name'],
      ]..sort();
      expect(names, ['Hat', 'Socks']);
    }
  });

  test('nothing syncs when the device isn\'t signed in to iCloud, or sync is off', () async {
    cloud.nextStatus = CloudStatus.noAccount;
    expect((await iphoneSync.sync()).outcome, CloudOutcome.noAccount);

    cloud.nextStatus = CloudStatus.available;
    await iphoneSync.setEnabled(false);
    expect((await iphoneSync.sync()).outcome, CloudOutcome.off);
    expect(cloud.records, isEmpty);
  });

  test('combining keeps a new counter from either side and the higher shared count', () {
    String doc(List<Map<String, Object?>> counters) => canonical({'counters': counters});
    final merged = CloudDocs.merge(
      'project_r1',
      doc([
        {'label': 'Rows', 'value': 5, 'every': null, 'times': null},
      ]),
      doc([
        {'label': 'Rows', 'value': 9, 'every': null, 'times': null},
      ]),
      doc([
        {'label': 'Rows', 'value': 7, 'every': null, 'times': null},
        {'label': 'Sleeve', 'value': 2, 'every': 6, 'times': 8},
      ]),
    );
    final counters = (jsonDecode(merged) as Map<String, dynamic>)['counters'] as List<dynamic>;
    expect(counters.map((counter) => '${counter['label']}=${counter['value']}'), ['Rows=9', 'Sleeve=2']);
  });

  test('when both devices move the ruler before syncing, the most recent move wins', () async {
    Future<void> addFile(LocalDatabase db) => db.sqlite.insert('pattern_file', {
          'pattern_key': 'volume:1',
          'label': 'Pattern',
          'sort_order': 0,
          'attachment_id': 9,
          'local_path': '/tmp/a.pdf',
          'sha256': sha,
          'added_at': 1,
        });
    Future<void> moveRuler(LocalDatabase db, int page, int at) => db.sqlite.insert(
          'ruler_position',
          {'file_id': 1, 'project_id': 42, 'page': page, 'top': 0.5, 'height': 0.05, 'visible': 1, 'saved_at': at},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
    Future<int> rulerPage(LocalDatabase db) async =>
        (await db.sqlite.query('ruler_position', where: 'project_id = ?', whereArgs: [42])).single['page'] as int;

    await addFile(iphone);
    await addFile(ipad);
    await moveRuler(iphone, 1, 100);
    await iphoneSync.sync();
    await ipadSync.sync();
    expect(await rulerPage(ipad), 1);

    await moveRuler(ipad, 3, 300);
    await moveRuler(iphone, 2, 200);
    await ipadSync.sync();
    await iphoneSync.sync();
    await ipadSync.sync();

    expect(await rulerPage(iphone), 3, reason: 'the iPad moved it last, even though the iPhone synced later');
    expect(await rulerPage(ipad), 3);
  });

  test('a project that arrived before its PDF is linked once the PDF comes', () async {
    // The iPad has the project's link but not the PDF yet, as after a sync
    // that was cut short.
    final docs = CloudDocs(ipad);
    await docs.apply({'project_r7': canonical({'counters': <Object?>[], 'pattern': 'i$sha'})});
    expect(await ipad.sqlite.query('project_pattern'), isEmpty);

    await docs.apply({'pdf_$sha': canonical({'pattern': 'i$sha', 'title': 'Ava Jacket', 'label': 'AVA', 'order': 0})});
    expect(await docs.relink({'project_r7': canonical({'counters': <Object?>[], 'pattern': 'i$sha'})}), 1);

    final link = (await ipad.sqlite.query('project_pattern')).single;
    expect(link['project_id'], 7);
    expect(link['pattern_key'], startsWith('import:'));
  });

  test('an imported PDF from another device shows in the library and opens with its project', () async {
    // On the iPhone: an imported pattern, used by Ravelry project 7.
    final imported = await iphone.sqlite.insert('imported_pattern', {'title': 'Ava Jacket', 'created_at': 1});
    await iphone.sqlite.insert('pattern_file', {
      'pattern_key': 'import:$imported',
      'label': 'Pattern',
      'sort_order': 0,
      'local_path': null,
      'sha256': sha,
      'added_at': 1,
    });
    await iphone.sqlite.insert('project_pattern', {'project_id': 7, 'pattern_key': 'import:$imported'});
    await iphoneSync.sync();
    await ipadSync.sync();

    final link = (await ipad.sqlite.query('project_pattern')).single;
    final file = (await ipad.sqlite.query('pattern_file')).single;
    expect(file['pattern_key'], link['pattern_key']);
    expect(link['pattern_key'], matches(RegExp(r'^import:\d+$')));
    final title = (await ipad.sqlite.query('imported_pattern')).single['title'];
    expect(title, 'Ava Jacket');
  });

  test('patterns filed under the wrong key by an earlier build are put right', () async {
    await ipad.sqlite.insert('imported_pattern', {'title': 'Ava Jacket', 'created_at': 1});
    await ipad.sqlite.insert('pattern_file', {
      'pattern_key': 'imported:1',
      'label': 'Pattern',
      'sort_order': 0,
      'sha256': sha,
      'added_at': 1,
    });
    await ipad.sqlite.insert('project_pattern', {'project_id': 7, 'pattern_key': 'imported:1'});

    await CloudDocs(ipad).repairKeys();

    expect((await ipad.sqlite.query('pattern_file')).single['pattern_key'], 'import:1');
    expect((await ipad.sqlite.query('project_pattern')).single['pattern_key'], 'import:1');
  });
}
