import '../data/local_database.dart';
import 'cloud_docs.dart';
import 'cloud_store.dart';

/// How a sync went.
enum CloudOutcome {
  synced,

  /// Sync is turned off in More.
  off,

  /// The device isn't signed in to iCloud.
  noAccount,

  /// iCloud is turned off by Screen Time or a device manager.
  restricted,

  /// iCloud couldn't be reached; it's tried again later.
  unavailable,

  /// The first sync found a notebook from another device and waits for the
  /// knitter to agree to put the two together.
  needsApproval,
}

class CloudResult {
  const CloudResult(this.outcome, {this.received = 0, this.sent = 0, this.preview});

  final CloudOutcome outcome;

  /// Documents brought onto this device, and sent from it.
  final int received;
  final int sent;

  /// What the other device has, for the first-time question.
  final CloudPreview? preview;
}

/// What iCloud holds from another device, shown before the first sync.
class CloudPreview {
  const CloudPreview({required this.projects, required this.patterns, required this.markedPatterns});

  final int projects;
  final int patterns;
  final int markedPatterns;
}

/// Keeps this device and the knitter's other devices in step through their
/// own iCloud. See [CloudDocs] for what is synced.
///
/// Each sync fetches what changed in iCloud, compares it with this device
/// and with how each document looked after the last sync (kept in the
/// cloud_base table), and then:
/// - takes the other device's version when only it changed,
/// - sends this device's version when only this device changed,
/// - combines the two when both changed ([CloudDocs.merge]),
/// - and passes deletions on in both directions.
class CloudSync {
  CloudSync({required this.store, required this.database}) : docs = CloudDocs(database);

  final CloudStore store;
  final LocalDatabase database;
  final CloudDocs docs;

  static const _enabledSetting = 'icloud_sync_enabled';
  static const _tokenSetting = 'icloud_change_token';
  static const _lastSyncedSetting = 'icloud_last_synced';
  static const _approvedSetting = 'icloud_merge_approved';
  static const _reportSetting = 'icloud_last_report';

  /// What the last sync did, for More: "Sent 3 · Received 1 · 12 in iCloud".
  Future<String?> lastReport() => database.setting(_reportSetting);

  /// On unless the knitter turned it off.
  Future<bool> isEnabled() async => await database.setting(_enabledSetting) != 'false';

  /// Turning it off forgets the last sync, so turning it on again combines
  /// the two devices afresh instead of deleting anything.
  Future<void> setEnabled(bool enabled) async {
    await database.saveSetting(_enabledSetting, '$enabled');
    if (!enabled) await _forget();
  }

  Future<DateTime?> lastSynced() async {
    final value = await database.setting(_lastSyncedSetting);
    return value == null ? null : DateTime.fromMillisecondsSinceEpoch(int.parse(value));
  }

  Future<CloudResult> sync({bool approved = false}) async {
    if (!await isEnabled()) return const CloudResult(CloudOutcome.off);
    switch (await store.status()) {
      case CloudStatus.noAccount:
        return const CloudResult(CloudOutcome.noAccount);
      case CloudStatus.restricted:
        return const CloudResult(CloudOutcome.restricted);
      case CloudStatus.unknown:
        return const CloudResult(CloudOutcome.unavailable);
      case CloudStatus.available:
        break;
    }
    if (approved) await database.saveSetting(_approvedSetting, 'true');

    try {
      return await _sync();
    } on CloudUnavailable {
      return const CloudResult(CloudOutcome.unavailable);
    }
  }

  Future<CloudResult> _sync() async {
    await docs.repairKeys();
    final base = await _base();
    var token = await database.setting(_tokenSetting);
    CloudChanges changes;
    try {
      changes = await store.fetchChanges(token);
    } on CloudTokenExpired {
      token = null;
      changes = await store.fetchChanges(null);
    }
    final remote = {for (final record in changes.records) record.name: record.payload};
    final deleted = changes.deleted.toSet();
    final local = await docs.snapshot();

    // The first time this device meets another one's notebook, ask first.
    final firstTime = base.isEmpty && await database.setting(_approvedSetting) != 'true';
    final remoteHasContent = remote.keys.any((name) => name != CloudDocs.settingsName);
    final localHasContent = local.keys.any((name) => name != CloudDocs.settingsName);
    if (firstTime && remoteHasContent && localHasContent) {
      return CloudResult(CloudOutcome.needsApproval, preview: _preview(remote));
    }

    final toApply = <String, String>{};
    final toPush = <String, String>{};
    final toRemoveHere = <String>[];
    final toRemoveThere = <String>[];
    final newBase = Map<String, String>.of(base);

    remote.forEach((name, theirs) {
      final mine = local[name];
      final before = base[name];
      if (mine == before || mine == null) {
        // Only the other device changed it (or this one deleted it and the
        // other changed it since: the change wins over the deletion).
        if (mine != theirs) toApply[name] = theirs;
        newBase[name] = theirs;
      } else if (mine == theirs) {
        newBase[name] = theirs;
      } else {
        final merged = CloudDocs.merge(name, before, mine, theirs);
        if (merged != mine) toApply[name] = merged;
        if (merged != theirs) toPush[name] = merged;
        newBase[name] = merged;
      }
    });

    for (final name in deleted) {
      if (remote.containsKey(name)) continue;
      final mine = local[name];
      final before = base[name];
      if (mine == null) {
        newBase.remove(name);
      } else if (before != null && mine == before) {
        toRemoveHere.add(name);
        newBase.remove(name);
      } else {
        // Changed here after the other device deleted it: keep it.
        toPush[name] = mine;
        newBase[name] = mine;
      }
    }

    local.forEach((name, mine) {
      if (remote.containsKey(name) || deleted.contains(name)) return;
      if (mine != base[name]) {
        toPush[name] = mine;
        newBase[name] = mine;
      }
    });

    for (final name in base.keys) {
      if (!local.containsKey(name) && !remote.containsKey(name) && !deleted.contains(name)) {
        toRemoveThere.add(name);
        newBase.remove(name);
      }
    }

    if (toApply.isNotEmpty) await docs.apply(toApply);
    if (toRemoveHere.isNotEmpty) await docs.remove(toRemoveHere);
    // A project can arrive before the PDF it uses; link it once the PDF is here.
    final relinked = await docs.relink(newBase);

    // Small documents go 50 at a time; each PDF goes on its own, so a few
    // large patterns can't push one request over iCloud's size limit. Base
    // and token are only saved once everything is sent, so an interrupted
    // sync simply carries on next time.
    final small = [for (final name in toPush.keys) if (!name.startsWith('pdf_')) name];
    final pdfs = [for (final name in toPush.keys) if (name.startsWith('pdf_')) name];
    for (var start = 0; start < small.length; start += 50) {
      await store.save([
        for (final name in small.skip(start).take(50)) CloudRecord(name: name, payload: toPush[name]!),
      ]);
    }
    for (final name in pdfs) {
      await store.save([CloudRecord(name: name, payload: toPush[name]!, filePath: await docs.filePathFor(name))]);
    }
    if (toRemoveThere.isNotEmpty) await store.delete(toRemoveThere);

    await _saveBase(newBase);
    final newToken = changes.token;
    if (newToken != null) await database.saveSetting(_tokenSetting, newToken);
    await database.saveSetting(_lastSyncedSetting, '${DateTime.now().millisecondsSinceEpoch}');
    await database.saveSetting(_approvedSetting, 'true');
    final pdfsHere = newBase.keys.where((name) => name.startsWith('pdf_')).length;
    await database.saveSetting(
      _reportSetting,
      'Sent ${toPush.length + toRemoveThere.length} · Received ${toApply.length + toRemoveHere.length} · '
      '${newBase.length} documents, $pdfsHere PDFs in iCloud',
    );
    return CloudResult(
      CloudOutcome.synced,
      received: toApply.length + toRemoveHere.length + relinked,
      sent: toPush.length + toRemoveThere.length,
    );
  }

  /// Downloads an imported PDF that came from another device. Returns the
  /// path of a temporary copy, or null if iCloud doesn't have it.
  Future<String?> downloadPdf(String sha256) async {
    try {
      return await store.downloadFile('pdf_$sha256');
    } on CloudUnavailable {
      return null;
    }
  }

  CloudPreview _preview(Map<String, String> remote) {
    var projects = 0;
    var patterns = 0;
    var marked = 0;
    for (final entry in remote.entries) {
      if (entry.key.startsWith('project_l')) projects++;
      if (entry.key.startsWith('pdf_')) patterns++;
      if (entry.key.startsWith('file_') && !entry.value.contains('"marks":[]')) marked++;
    }
    return CloudPreview(projects: projects, patterns: patterns, markedPatterns: marked);
  }

  Future<Map<String, String>> _base() async {
    final rows = await database.sqlite.query('cloud_base');
    return {for (final row in rows) row['name'] as String: row['payload'] as String};
  }

  Future<void> _saveBase(Map<String, String> base) async {
    await database.sqlite.transaction((txn) async {
      await txn.delete('cloud_base');
      for (final entry in base.entries) {
        await txn.insert('cloud_base', {'name': entry.key, 'payload': entry.value});
      }
    });
  }

  Future<void> _forget() async {
    await database.sqlite.delete('cloud_base');
    await database.sqlite.delete('app_setting', where: 'name IN (?, ?, ?)', whereArgs: [
      _tokenSetting,
      _lastSyncedSetting,
      _approvedSetting,
    ]);
  }
}
