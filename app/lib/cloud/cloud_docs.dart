import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:sqflite/sqflite.dart';

import '../app_paths.dart';
import '../data/local_database.dart';
import '../library/library_models.dart';

/// Turns what's on this device into the documents iCloud sync keeps, puts
/// documents from the other device back, and combines the two when both
/// changed the same document.
///
/// The documents, by name:
/// - `file_<sha256>`: one PDF's notes, highlights and pen marks, and per
///   project the reading place, the row ruler and the place in Steps.
/// - `project_<key>`: a project's counters and the pattern it uses, and the
///   whole project when it was made without Ravelry.
/// - `pdf_<sha256>`: an imported PDF, kept in iCloud with its file. PDFs
///   bought on Ravelry aren't uploaded; each device downloads them itself.
/// - `settings`: the order of the projects on the needles and each
///   pattern's screen-awake time.
///
/// Projects and patterns have different local IDs on each device, so
/// documents use keys that are the same everywhere: `r<id>` for a Ravelry
/// project, `l<uid>` for one made on a device, `volume:<id>` for a Ravelry
/// purchase and `i<sha256 of its first PDF>` for an imported pattern.
class CloudDocs {
  CloudDocs(this.database);

  final LocalDatabase database;

  Database get _db => database.sqlite;

  static const settingsName = 'settings';

  // Snapshot -----------------------------------------------------------------

  /// Puts right patterns that an earlier build of iCloud sync filed under
  /// "imported:N" instead of the library's own "import:N", so the library
  /// and projects can find them.
  Future<void> repairKeys() async {
    for (final table in ['pattern_file', 'pattern_setting', 'project_pattern']) {
      await _db.rawUpdate(
        "UPDATE OR REPLACE $table SET pattern_key = 'import:' || substr(pattern_key, 10) "
        "WHERE pattern_key LIKE 'imported:%'",
      );
    }
  }

  /// Every document as it is on this device now, as canonical JSON.
  Future<Map<String, String>> snapshot() async {
    final keys = await _Keys.load(_db);
    final docs = <String, Object?>{};

    // Marks, reading places, rulers and Steps, per PDF.
    Map<String, Object?> fileDoc(String sha) => (docs.putIfAbsent('file_$sha', () => <String, Object?>{
          'marks': <Object?>[],
          'spots': <String, Object?>{},
          'rulers': <String, Object?>{},
          'steps': <String, Object?>{},
        }) as Map<String, Object?>);

    for (final row in await _db.query('annotation', orderBy: 'id')) {
      (fileDoc(row['file_sha256'] as String)['marks'] as List).add(_mark(row));
    }
    for (final row in await _db.rawQuery('''
      SELECT pattern_file.sha256 AS sha, reading_position.project_id AS project, reading_position.page AS page,
        reading_position.saved_at AS at
      FROM reading_position JOIN pattern_file ON pattern_file.id = reading_position.file_id
      WHERE pattern_file.sha256 IS NOT NULL
      ORDER BY reading_position.saved_at
    ''')) {
      final project = keys.projectKey(row['project'] as int);
      if (project == null) continue;
      (fileDoc(row['sha'] as String)['spots'] as Map)[project] = {'page': row['page'], 'at': row['at']};
    }
    for (final row in await _db.rawQuery('''
      SELECT pattern_file.sha256 AS sha, ruler_position.*
      FROM ruler_position JOIN pattern_file ON pattern_file.id = ruler_position.file_id
      WHERE pattern_file.sha256 IS NOT NULL
      ORDER BY ruler_position.saved_at
    ''')) {
      final project = keys.projectKey(row['project_id'] as int);
      if (project == null) continue;
      (fileDoc(row['sha'] as String)['rulers'] as Map)[project] = {
        'page': row['page'],
        'top': row['top'],
        'height': row['height'],
        'visible': row['visible'] == 1,
        'at': row['saved_at'],
      };
    }
    for (final row in await _db.query('step_progress')) {
      final project = keys.projectKey(row['project_id'] as int);
      if (project == null) continue;
      (fileDoc(row['file_sha256'] as String)['steps'] as Map)[project] = {
        'step': row['current_step'],
        'size': row['size_index'],
        'counter': row['next_moves_counter'],
        'at': row['saved_at'],
      };
    }
    for (final doc in docs.values) {
      (((doc as Map)['marks']) as List).sort((a, b) => canonical(a).compareTo(canonical(b)));
    }

    // Projects: counters and pattern, and the whole project if it's local.
    Map<String, Object?> projectDoc(String key) =>
        (docs.putIfAbsent('project_$key', () => <String, Object?>{'counters': <Object?>[]}) as Map<String, Object?>);

    for (final row in await _db.query('counter', orderBy: 'project_id, sort_order, id')) {
      final project = keys.projectKey(row['project_id'] as int);
      if (project == null || project == '0') continue;
      (projectDoc(project)['counters'] as List).add({
        'label': row['label'],
        'value': row['value'],
        'every': row['every_n_rows'],
        'times': row['total_repeats'],
      });
    }
    for (final row in await _db.query('project_pattern')) {
      final project = keys.projectKey(row['project_id'] as int);
      final pattern = keys.patternKey(row['pattern_key'] as String);
      if (project == null || pattern == null) continue;
      projectDoc(project)['pattern'] = pattern;
    }
    for (final entry in keys.localBodies.entries) {
      final body = Map<String, Object?>.from(entry.value)
        ..remove('id')
        ..remove('local_photos');
      projectDoc('l${entry.key}')['local'] = body;
    }

    // Imported PDFs.
    for (final row in await _db.query(
      'pattern_file',
      where: 'attachment_id IS NULL AND sha256 IS NOT NULL',
      orderBy: 'pattern_key, sort_order, id',
    )) {
      final patternKey = row['pattern_key'] as String;
      docs['pdf_${row['sha256']}'] = {
        'pattern': keys.patternKey(patternKey),
        'title': keys.importedTitles[patternKey],
        'label': row['label'],
        'order': row['sort_order'],
      };
    }

    // Settings.
    final order = await database.setting('needles_order');
    docs[settingsName] = {
      'needles': [
        for (final id in (order == null ? const <Object?>[] : jsonDecode(order) as List<Object?>).whereType<int>())
          if (keys.projectKey(id) case final key?) key,
      ],
      'awake': {
        for (final row in await _db.query('pattern_setting'))
          if (keys.patternKey(row['pattern_key'] as String) case final key?)
            if (row['awake_minutes'] != null) key: row['awake_minutes'],
      },
    };

    return {for (final entry in docs.entries) entry.key: canonical(entry.value)};
  }

  /// The PDF to upload with a document, if it has one on this device.
  Future<String?> filePathFor(String name) async {
    if (!name.startsWith('pdf_')) return null;
    final rows = await _db.query(
      'pattern_file',
      columns: ['local_path'],
      where: 'sha256 = ? AND local_path IS NOT NULL',
      whereArgs: [name.substring(4)],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    final path = AppPaths.resolve(rows.first['local_path'] as String);
    return File(path).existsSync() ? path : null;
  }

  // Applying ------------------------------------------------------------------

  /// Puts documents from iCloud onto this device. Imported PDFs go first, so
  /// marks and projects can find the patterns they belong to.
  Future<void> apply(Map<String, String> documents) async {
    final names = documents.keys.toList()..sort((a, b) => _order(a).compareTo(_order(b)));
    for (final name in names) {
      final doc = jsonDecode(documents[name]!) as Map<String, dynamic>;
      final keys = await _Keys.load(_db);
      if (name.startsWith('pdf_')) {
        await _applyPdf(name.substring(4), doc, keys);
      } else if (name.startsWith('project_')) {
        await _applyProject(name.substring(8), doc, keys);
      } else if (name.startsWith('file_')) {
        await _applyFile(name.substring(5), doc, keys);
      } else if (name == settingsName) {
        await _applySettings(doc, keys);
      }
    }
  }

  /// Links projects to their patterns where the link couldn't be made when
  /// the project arrived, because its PDF came in a later sync. Only fills in
  /// missing links; one chosen on this device stays.
  Future<int> relink(Map<String, String> documents) async {
    final keys = await _Keys.load(_db);
    final linked = {
      for (final row in await _db.query('project_pattern', columns: ['project_id'])) row['project_id'] as int,
    };
    var added = 0;
    for (final entry in documents.entries) {
      if (!entry.key.startsWith('project_')) continue;
      final pattern = (jsonDecode(entry.value) as Map<String, dynamic>)['pattern'] as String?;
      final project = keys.projectId(entry.key.substring(8));
      final patternKey = pattern == null ? null : keys.localPatternKey(pattern);
      if (project == null || patternKey == null || linked.contains(project)) continue;
      await _db.insert('project_pattern', {'project_id': project, 'pattern_key': patternKey});
      linked.add(project);
      added++;
    }
    return added;
  }

  static int _order(String name) => name.startsWith('pdf_')
      ? 0
      : name.startsWith('project_')
          ? 1
          : 2;

  /// Removes what the other device deleted.
  Future<void> remove(List<String> names) async {
    final keys = await _Keys.load(_db);
    for (final name in names) {
      if (name.startsWith('file_')) {
        await _db.delete('annotation', where: 'file_sha256 = ?', whereArgs: [name.substring(5)]);
      } else if (name.startsWith('project_')) {
        final id = keys.projectId(name.substring(8));
        if (id == null) continue;
        await _db.delete('counter', where: 'project_id = ?', whereArgs: [id]);
        await _db.delete('project_pattern', where: 'project_id = ?', whereArgs: [id]);
        if (id < 0) await _db.delete('local_project', where: 'id = ?', whereArgs: [-id]);
      } else if (name.startsWith('pdf_')) {
        await _removePdf(name.substring(4));
      }
    }
  }

  Future<void> _applyPdf(String sha, Map<String, dynamic> doc, _Keys keys) async {
    final label = doc['label'] as String? ?? 'Pattern';
    final order = doc['order'] as int? ?? 0;
    final title = doc['title'] as String?;
    final existing = await _db.query('pattern_file', where: 'sha256 = ?', whereArgs: [sha], limit: 1);
    if (existing.isNotEmpty) {
      await _db.update('pattern_file', {'label': label, 'sort_order': order}, where: 'sha256 = ?', whereArgs: [sha]);
      final patternKey = existing.first['pattern_key'] as String;
      if (title != null && patternKey.startsWith(_importPrefix)) {
        await _db.update(
          'imported_pattern',
          {'title': title},
          where: 'id = ?',
          whereArgs: [int.parse(patternKey.substring(_importPrefix.length))],
        );
      }
      return;
    }
    final global = doc['pattern'] as String?;
    var patternKey = global == null ? null : keys.localPatternKey(global);
    if (patternKey == null) {
      final newPattern = await _db.insert('imported_pattern', {
        'title': title ?? label,
        'created_at': DateTime.now().millisecondsSinceEpoch,
      });
      patternKey = LibraryPattern.importKey(newPattern);
    }
    await _db.insert('pattern_file', {
      'pattern_key': patternKey,
      'label': label,
      'sort_order': order,
      'local_path': null,
      'sha256': sha,
      'bytes': null,
      'added_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  Future<void> _removePdf(String sha) async {
    final rows = await _db.query('pattern_file', where: 'sha256 = ? AND attachment_id IS NULL', whereArgs: [sha]);
    for (final row in rows) {
      final path = row['local_path'] as String?;
      if (path != null) {
        final file = File(AppPaths.resolve(path));
        if (file.existsSync()) await file.delete();
      }
      await _db.delete('pattern_file', where: 'id = ?', whereArgs: [row['id']]);
      final patternKey = row['pattern_key'] as String;
      if (patternKey.startsWith(_importPrefix)) {
        final left = await _db.query('pattern_file', where: 'pattern_key = ?', whereArgs: [patternKey], limit: 1);
        if (left.isEmpty) {
          final id = int.parse(patternKey.substring(_importPrefix.length));
          await _db.delete('imported_pattern', where: 'id = ?', whereArgs: [id]);
        }
      }
    }
  }

  Future<void> _applyProject(String key, Map<String, dynamic> doc, _Keys keys) async {
    var id = keys.projectId(key);
    final local = doc['local'] as Map<String, dynamic>?;
    if (key.startsWith('l') && local != null) {
      if (id == null) {
        final row = await _db.insert('local_project', {
          'body': jsonEncode({...local, 'uid': key.substring(1)}),
          'created_at': DateTime.now().millisecondsSinceEpoch,
        });
        id = -row;
      } else {
        final current = keys.localBodies[key.substring(1)] ?? const {};
        final photos = current['local_photos'];
        final body = {...local, 'uid': key.substring(1), if (photos != null) 'local_photos': photos}..remove('id');
        await _db.update('local_project', {'body': jsonEncode(body)}, where: 'id = ?', whereArgs: [-id]);
      }
    }
    if (id == null) return;

    final counters = (doc['counters'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>();
    final now = [
      for (final row in await _db.query('counter', where: 'project_id = ?', whereArgs: [id], orderBy: 'sort_order, id'))
        {'label': row['label'], 'value': row['value'], 'every': row['every_n_rows'], 'times': row['total_repeats']},
    ];
    if (canonical(now) != canonical(counters)) {
      await _db.transaction((txn) async {
        await txn.delete('counter', where: 'project_id = ?', whereArgs: [id]);
        for (var order = 0; order < counters.length; order++) {
          await txn.insert('counter', {
            'project_id': id,
            'label': counters[order]['label'],
            'value': counters[order]['value'],
            'every_n_rows': counters[order]['every'],
            'total_repeats': counters[order]['times'],
            'sort_order': order,
          });
        }
      });
    }

    final pattern = doc['pattern'] as String?;
    final patternKey = pattern == null ? null : keys.localPatternKey(pattern);
    if (patternKey != null) {
      await _db.insert(
        'project_pattern',
        {'project_id': id, 'pattern_key': patternKey},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  Future<void> _applyFile(String sha, Map<String, dynamic> doc, _Keys keys) async {
    // Marks: remove the ones no longer there, add the new ones, and leave the
    // rest alone so their IDs (which comments point to) stay the same.
    final wanted = <String, int>{};
    final marks = <String, Map<String, dynamic>>{};
    for (final mark in (doc['marks'] as List<dynamic>? ?? const []).cast<Map<String, dynamic>>()) {
      final identity = canonical(mark);
      wanted[identity] = (wanted[identity] ?? 0) + 1;
      marks[identity] = mark;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    await _db.transaction((txn) async {
      for (final row in await txn.query('annotation', where: 'file_sha256 = ?', whereArgs: [sha], orderBy: 'id')) {
        final identity = canonical(_mark(row));
        final left = wanted[identity] ?? 0;
        if (left > 0) {
          wanted[identity] = left - 1;
        } else {
          await txn.delete('annotation', where: 'id = ?', whereArgs: [row['id']]);
        }
      }
      for (final entry in wanted.entries) {
        final mark = marks[entry.key]!;
        for (var i = 0; i < entry.value; i++) {
          await txn.insert('annotation', {
            'file_sha256': sha,
            'page': mark['page'],
            'kind': mark['kind'],
            'geometry': jsonEncode(mark['geometry']),
            'note_text': mark['text'],
            'created_at': now,
            'updated_at': now,
          });
        }
      }
    });

    final files = [
      for (final row in await _db.query('pattern_file', columns: ['id'], where: 'sha256 = ?', whereArgs: [sha]))
        row['id'] as int,
    ];
    for (final spot in (doc['spots'] as Map<String, dynamic>? ?? const {}).entries) {
      final project = keys.projectId(spot.key);
      final value = spot.value as Map<String, dynamic>;
      if (project == null) continue;
      for (final file in files) {
        await _db.insert(
          'reading_position',
          {'file_id': file, 'project_id': project, 'page': value['page'], 'saved_at': value['at'] ?? now},
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
    for (final ruler in (doc['rulers'] as Map<String, dynamic>? ?? const {}).entries) {
      final project = keys.projectId(ruler.key);
      final value = ruler.value as Map<String, dynamic>;
      if (project == null) continue;
      for (final file in files) {
        await _db.insert(
          'ruler_position',
          {
            'file_id': file,
            'project_id': project,
            'page': value['page'],
            'top': value['top'],
            'height': value['height'],
            'visible': value['visible'] == true ? 1 : 0,
            'saved_at': value['at'] ?? now,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    }
    for (final step in (doc['steps'] as Map<String, dynamic>? ?? const {}).entries) {
      final project = keys.projectId(step.key);
      final value = step.value as Map<String, dynamic>;
      if (project == null) continue;
      await _db.insert(
        'step_progress',
        {
          'project_id': project,
          'file_sha256': sha,
          'current_step': value['step'],
          'size_index': value['size'],
          'next_moves_counter': value['counter'] ?? 1,
          'saved_at': value['at'] ?? now,
        },
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  Future<void> _applySettings(Map<String, dynamic> doc, _Keys keys) async {
    final needles = [
      for (final key in (doc['needles'] as List<dynamic>? ?? const []).whereType<String>())
        if (keys.projectId(key) case final id?) id,
    ];
    await database.saveSetting('needles_order', jsonEncode(needles));
    for (final entry in (doc['awake'] as Map<String, dynamic>? ?? const {}).entries) {
      final patternKey = keys.localPatternKey(entry.key);
      if (patternKey == null) continue;
      await _db.insert(
        'pattern_setting',
        {'pattern_key': patternKey, 'awake_minutes': entry.value},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
  }

  // Combining -----------------------------------------------------------------

  /// Combines a document both devices changed since [base] (null the first
  /// time two devices meet). The higher row count wins; notes and marks made
  /// on either device are kept; for anything else this device's change wins.
  static String merge(String name, String? base, String mine, String theirs) {
    final b = base == null ? const <String, dynamic>{} : jsonDecode(base) as Map<String, dynamic>;
    final l = jsonDecode(mine) as Map<String, dynamic>;
    final r = jsonDecode(theirs) as Map<String, dynamic>;
    final Map<String, Object?> merged;
    if (name.startsWith('file_')) {
      merged = {
        'marks': _mergeSet(b['marks'] as List?, l['marks'] as List? ?? const [], r['marks'] as List? ?? const []),
        for (final field in ['spots', 'rulers', 'steps'])
          field: _mergeMap(b[field] as Map?, l[field] as Map? ?? const {}, r[field] as Map? ?? const {}, latest: true),
      };
    } else if (name.startsWith('project_')) {
      merged = {
        'counters': _mergeCounters(
          b['counters'] as List?,
          l['counters'] as List? ?? const [],
          r['counters'] as List? ?? const [],
        ),
        if (_mergeValue(b['pattern'], l['pattern'], r['pattern']) case final pattern?) 'pattern': pattern,
        if (l['local'] != null || r['local'] != null)
          'local': _mergeMap(b['local'] as Map?, l['local'] as Map? ?? const {}, r['local'] as Map? ?? const {}),
      };
    } else if (name == settingsName) {
      merged = {
        'needles': _mergeValue(b['needles'], l['needles'], r['needles']),
        'awake': _mergeMap(b['awake'] as Map?, l['awake'] as Map? ?? const {}, r['awake'] as Map? ?? const {}),
      };
    } else {
      merged = _mergeMap(b, l, r);
    }
    return canonical(merged);
  }

  /// This device's value if it changed, otherwise the other device's.
  static Object? _mergeValue(Object? base, Object? mine, Object? theirs) {
    if (canonical(mine) == canonical(base)) return theirs;
    return mine;
  }

  /// Field by field. With [latest], values carry the time they were saved
  /// ("at") and, when both devices changed one, the more recent one wins.
  static Map<String, Object?> _mergeMap(
    Map<dynamic, dynamic>? base,
    Map<dynamic, dynamic> mine,
    Map<dynamic, dynamic> theirs, {
    bool latest = false,
  }) {
    final b = base ?? const {};
    final result = <String, Object?>{};
    for (final key in {...mine.keys, ...theirs.keys, ...b.keys}.cast<String>()) {
      final value = latest ? _mergeLatest(b[key], mine[key], theirs[key]) : _mergeValue(b[key], mine[key], theirs[key]);
      if (value != null) result[key] = value;
    }
    return result;
  }

  static Object? _mergeLatest(Object? base, Object? mine, Object? theirs) {
    if (canonical(mine) == canonical(base)) return theirs;
    if (canonical(theirs) == canonical(base) || theirs == null) return mine;
    if (mine == null) return theirs;
    int at(Object? value) => value is Map && value['at'] is int ? value['at'] as int : 0;
    return at(theirs) > at(mine) ? theirs : mine;
  }

  /// Items kept on both, plus new ones from either side. One removed on
  /// either side (and not added again) goes.
  static List<Object?> _mergeSet(List<dynamic>? base, List<dynamic> mine, List<dynamic> theirs) {
    final inBase = {for (final item in base ?? const []) canonical(item)};
    final inTheirs = {for (final item in theirs) canonical(item)};
    final inMine = {for (final item in mine) canonical(item)};
    final result = <Object?>[
      for (final item in mine)
        if (inTheirs.contains(canonical(item)) || !inBase.contains(canonical(item))) item,
      for (final item in theirs)
        if (!inMine.contains(canonical(item)) && !inBase.contains(canonical(item))) item,
    ];
    result.sort((a, b) => canonical(a).compareTo(canonical(b)));
    return result;
  }

  /// Counters matched by name. When both devices moved one, the higher
  /// count wins.
  static List<Object?> _mergeCounters(List<dynamic>? base, List<dynamic> mine, List<dynamic> theirs) {
    Map<String, Map<String, dynamic>> byLabel(List<dynamic> list) => {
          for (final counter in list.cast<Map<String, dynamic>>()) counter['label'] as String: counter,
        };
    final b = byLabel(base ?? const []);
    final l = byLabel(mine);
    final r = byLabel(theirs);
    final result = <Object?>[];
    for (final label in [...l.keys, ...r.keys.where((label) => !l.containsKey(label))]) {
      final mineCounter = l[label];
      final theirCounter = r[label];
      final baseCounter = b[label];
      if (mineCounter != null && theirCounter != null) {
        final mineMoved = canonical(mineCounter) != canonical(baseCounter);
        final theirsMoved = canonical(theirCounter) != canonical(baseCounter);
        if (mineMoved && theirsMoved) {
          final higher = max(mineCounter['value'] as int, theirCounter['value'] as int);
          result.add({...mineCounter, 'value': higher});
        } else {
          result.add(mineMoved ? mineCounter : theirCounter);
        }
      } else if (mineCounter != null) {
        // Removed on the other device: gone, unless it changed here since.
        if (baseCounter == null || canonical(mineCounter) != canonical(baseCounter)) result.add(mineCounter);
      } else if (theirCounter != null) {
        if (baseCounter == null || canonical(theirCounter) != canonical(baseCounter)) result.add(theirCounter);
      }
    }
    return result;
  }

  static Map<String, Object?> _mark(Map<String, Object?> row) => {
        'page': row['page'],
        'kind': row['kind'],
        'geometry': jsonDecode(row['geometry'] as String),
        'text': row['note_text'],
      };
}

/// JSON with keys in a fixed order, so equal documents give equal text.
String canonical(Object? value) => jsonEncode(_sorted(value));

/// The start of an imported pattern's key in the library, as in "import:12".
const _importPrefix = 'import:';

Object? _sorted(Object? value) {
  if (value is Map) {
    final keys = value.keys.map((key) => '$key').toList()..sort();
    return {for (final key in keys) key: _sorted(value[key])};
  }
  if (value is List) return [for (final item in value) _sorted(item)];
  return value;
}

/// Turns local IDs into the keys that are the same on every device, and back.
class _Keys {
  _Keys._(this.localUids, this.localBodies, this.firstFileSha, this.importedTitles, this.patternBySha);

  static Future<_Keys> load(Database db) async {
    final uids = <int, String>{};
    final bodies = <String, Map<String, dynamic>>{};
    for (final row in await db.query('local_project')) {
      final body = jsonDecode(row['body'] as String) as Map<String, dynamic>;
      var uid = body['uid'] as String?;
      if (uid == null) {
        // Projects made before iCloud sync get their key now.
        uid = _newUid();
        body['uid'] = uid;
        await db.update('local_project', {'body': jsonEncode(body)}, where: 'id = ?', whereArgs: [row['id']]);
      }
      uids[-(row['id'] as int)] = uid;
      bodies[uid] = body;
    }
    final firstSha = <String, String>{};
    final bySha = <String, String>{};
    for (final row in await db.query(
      'pattern_file',
      where: 'sha256 IS NOT NULL',
      orderBy: 'pattern_key, sort_order, id',
    )) {
      final key = row['pattern_key'] as String;
      firstSha.putIfAbsent(key, () => row['sha256'] as String);
      bySha.putIfAbsent(row['sha256'] as String, () => key);
    }
    final titles = {
      for (final row in await db.query('imported_pattern'))
        LibraryPattern.importKey(row['id'] as int): row['title'] as String,
    };
    return _Keys._(uids, bodies, firstSha, titles, bySha);
  }

  final Map<int, String> localUids;
  final Map<String, Map<String, dynamic>> localBodies;
  final Map<String, String> firstFileSha;
  final Map<String, String> importedTitles;
  final Map<String, String> patternBySha;

  String? projectKey(int id) {
    if (id == 0) return '0';
    if (id > 0) return 'r$id';
    final uid = localUids[id];
    return uid == null ? null : 'l$uid';
  }

  int? projectId(String key) {
    if (key == '0') return 0;
    if (key.startsWith('r')) return int.tryParse(key.substring(1));
    if (key.startsWith('l')) {
      final uid = key.substring(1);
      for (final entry in localUids.entries) {
        if (entry.value == uid) return entry.key;
      }
    }
    return null;
  }

  String? patternKey(String localKey) {
    if (localKey.startsWith('volume:')) return localKey;
    final sha = firstFileSha[localKey];
    return sha == null ? null : 'i$sha';
  }

  String? localPatternKey(String key) {
    if (key.startsWith('volume:')) return key;
    if (key.startsWith('i')) return patternBySha[key.substring(1)];
    return null;
  }

  static String _newUid() {
    final random = Random.secure();
    return [for (var i = 0; i < 16; i++) random.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
  }
}
