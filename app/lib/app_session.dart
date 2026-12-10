import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;

import 'app_paths.dart';
import 'auth/auth_service.dart';
import 'cloud/cloud_sync.dart';
import 'data/local_database.dart';
import 'data/local_projects.dart';
import 'data/outbox.dart';
import 'data/pending_edit.dart';
import 'data/sync_engine.dart';
import 'library/library_models.dart';
import 'library/library_store.dart';
import 'library/pdf_files.dart';
import 'projects/project_notes.dart';
import 'projects/project_photos.dart';
import 'notes/note_sheet.dart';
import 'notes/notes_backup.dart';
import 'notes/project_comments.dart';
import 'ravelry/models.dart';
import 'ravelry/ravelry_client.dart';
import 'reader/reader_store.dart';
import 'steps/step_builder.dart';
import 'steps/steps_store.dart';

/// Which part of the app the knitter sees.
enum AppStage {
  /// Reading the database at launch.
  starting,

  /// The very first launch: a short tour of the app, which can be skipped.
  tutorial,

  /// No Ravelry account on this phone yet: show Welcome.
  signedOut,

  /// Just signed in and copying records for the first time.
  firstSync,

  /// Everything is on the phone: show the Notebook.
  ready,
}

/// Holds the app's state and the actions screens can take.
///
/// Screens listen to this and rebuild when it changes. They read only what is
/// stored here (loaded from the local database), so they work offline.
class AppSession extends ChangeNotifier {
  AppSession({
    required this.auth,
    required this.database,
    required this.sync,
    this.pdfAuth,
    this.pdfFiles,
    this.comments,
    this.backup,
    this.cloud,
    StepBuilder? stepBuilder,
  })  : library = LibraryStore(database),
        reader = ReaderStore(database),
        steps = StepsStore(database),
        localProjects = LocalProjects(database) {
    this.stepBuilder = stepBuilder ?? StepBuilder(store: steps);
    photos = ProjectPhotos(ravelry: sync.ravelry, database: database, localProjects: localProjects);
  }

  /// Adds and removes project photos.
  late final ProjectPhotos photos;

  /// Projects kept on this phone only.
  final LocalProjects localProjects;

  /// Whether a Ravelry account is connected. Purlnote works fully without
  /// one; an account adds projects, stash and purchases from Ravelry.
  bool connected = false;

  static const _withoutRavelrySetting = 'use_without_ravelry';
  static const _tutorialSeenSetting = 'tutorial_seen';

  /// Step-by-step instructions made from each PDF.
  final StepsStore steps;
  late final StepBuilder stepBuilder;

  /// Posts notes as project comments. Null in tests that don't need it.
  final ProjectComments? comments;

  /// Backs up notes to the knitter's Ravelry account. Null in some tests.
  final NotesBackup? backup;

  /// Keeps the knitter's devices in step through iCloud. Null in tests.
  final CloudSync? cloud;

  final AuthService auth;
  final LocalDatabase database;
  final SyncEngine sync;

  Outbox get outbox => sync.outbox;

  /// The separate sign-in for downloading purchased PDFs.
  final AuthService? pdfAuth;

  /// Downloads and imports PDFs. Null in tests that don't need it.
  final PdfFiles? pdfFiles;

  final LibraryStore library;
  final ReaderStore reader;

  /// Every pattern in the library, purchases and imports together.
  List<LibraryPattern> patterns = const [];

  AppStage stage = AppStage.starting;

  RavelryUser? user;
  List<Project> projects = const [];
  List<QueuedProject> queue = const [];
  List<StashYarn> stash = const [];
  List<ProjectStatus> projectStatuses = const [];

  /// The knitter's edits that haven't reached Ravelry yet.
  List<PendingEdit> pendingEdits = const [];
  DateTime? lastSyncedAt;

  /// True while a sync is running.
  bool isSyncing = false;

  /// Steps finished during the first sync, with how many records each stored.
  final Map<SyncStep, int> firstSyncProgress = {};

  /// A short message about the last failed sync, or null if it worked.
  String? syncProblem;

  /// A short message about the last failed sign-in, or null.
  String? signInProblem;

  /// Decides where to start when the app opens.
  Future<void> start() async {
    if (!await auth.isSignedIn()) {
      if (await database.setting(_withoutRavelrySetting) == 'true') {
        await _loadFromDatabase();
        _moveTo(AppStage.ready);
      } else if (await database.setting(_tutorialSeenSetting) == 'true') {
        _moveTo(AppStage.signedOut);
      } else {
        _moveTo(AppStage.tutorial);
      }
      return;
    }
    connected = true;
    await _loadFromDatabase();
    if (user == null) {
      // Signed in, but the first sync never finished.
      await _runFirstSync();
    } else {
      _moveTo(AppStage.ready);
      await refresh();
    }
  }

  /// Ends the first-launch tour, finished or skipped, and goes on to
  /// Welcome. The tour isn't shown at launch again; it stays available from
  /// More.
  Future<void> finishTutorial() async {
    await database.saveSetting(_tutorialSeenSetting, 'true');
    _moveTo(AppStage.signedOut);
  }

  /// Starts using Purlnote with everything kept on this phone. A Ravelry
  /// account can be connected later from More.
  Future<void> startWithoutRavelry() async {
    await database.saveSetting(_withoutRavelrySetting, 'true');
    await _loadFromDatabase();
    _moveTo(AppStage.ready);
  }

  /// Opens Ravelry's sign-in, then copies the knitter's records.
  Future<void> signIn() async {
    signInProblem = null;
    notifyListeners();
    try {
      await auth.signIn();
    } on SignInCancelled {
      return;
    } on SignInFailed catch (failure) {
      signInProblem = failure.message;
      notifyListeners();
      return;
    }
    connected = true;
    await _runFirstSync();
  }

  Future<void> _runFirstSync() async {
    firstSyncProgress.clear();
    _moveTo(AppStage.firstSync);
    await _sync(onProgress: (step, count) {
      firstSyncProgress[step] = count;
      notifyListeners();
    });
    // Bring back notes and counters backed up from an earlier install.
    try {
      await backup?.restore();
    } on Exception {
      // Offline or not allowed: the backup stays on Ravelry for next time.
    }
  }

  /// Tries the first sync again after it failed, for example offline.
  Future<void> retryFirstSync() => _runFirstSync();

  /// Whether the knitter can leave the first-sync screen. Projects are what
  /// the Notebook opens on, so the rest can finish in the background.
  bool get canLeaveFirstSync => firstSyncProgress.containsKey(SyncStep.projects);

  /// Moves from the first-sync screen to the Notebook.
  void finishFirstSync() => _moveTo(AppStage.ready);

  /// Pull-to-refresh, and the refresh on every launch.
  Future<void> refresh() => _sync();

  Future<void> _sync({SyncProgress? onProgress}) async {
    // Without a Ravelry account there is nothing to sync.
    if (isSyncing || !connected) return;
    isSyncing = true;
    syncProblem = null;
    notifyListeners();

    try {
      await sync.syncEverything(onProgress: onProgress);
      final username = (await database.records(RecordType.user)).first['username'] as String;
      await comments?.sendAll(username: username);
      // A backup problem shouldn't look like a sync problem; it tries again
      // next time.
      await backUpNotes();
    } on SignInExpired {
      await signOut();
      signInProblem = 'Your Ravelry sign-in ended. Please sign in again.';
    } on RavelryUnreachable {
      syncProblem = "You're offline. Showing what's on this device.";
    } on RavelryError catch (error) {
      syncProblem = 'Ravelry had a problem (${error.statusCode}). Showing what\'s on this device.';
    } on SignInFailed catch (failure) {
      syncProblem = failure.message;
    } finally {
      isSyncing = false;
      await _loadFromDatabase();
      notifyListeners();
    }
  }

  /// Forgets the Ravelry sign-in, the copied records and any unsent edits on
  /// this phone. The Ravelry records come back on the next sign-in.
  ///
  /// Purlnote keeps working afterwards with what's on the phone: phone-only
  /// projects, PDFs, notes and counters stay.
  Future<void> signOut() async {
    await auth.signOut();
    await pdfAuth?.signOut();
    await database.clearRavelryData();
    await database.saveSetting(_withoutRavelrySetting, 'true');
    connected = false;
    await _loadFromDatabase();
    _moveTo(AppStage.ready);
  }

  Future<void> _loadFromDatabase() async {
    final users = await database.records(RecordType.user);
    user = users.isEmpty ? null : RavelryUser.fromJson(users.first);
    projects = [
      ...(await database.records(RecordType.project)).map(Project.fromJson),
      ...(await localProjects.all()).map(Project.fromJson),
    ];
    queue = (await database.records(RecordType.queuedProject)).map(QueuedProject.fromJson).toList();
    stash = (await database.records(RecordType.stash)).map(StashYarn.fromJson).toList();
    projectStatuses = (await database.records(RecordType.projectStatus)).map(ProjectStatus.fromJson).toList();
    if (projectStatuses.isEmpty) {
      // Not synced from Ravelry (yet): offer the common statuses by name.
      projectStatuses = [
        for (var i = 0; i < LocalProjects.statusNames.length; i++)
          ProjectStatus(id: i + 1, name: LocalProjects.statusNames[i]),
      ];
    }
    pendingEdits = await database.pendingEdits();
    lastSyncedAt = await database.lastSyncedAt();
    patterns = await library.patterns();
    final order = await database.setting(_needlesOrderSetting);
    _needlesOrder = order == null ? const [] : List<int>.unmodifiable(jsonDecode(order) as List);
  }

  // Editing ---------------------------------------------------------------

  Project? projectById(int id) => projects.where((project) => project.id == id).firstOrNull;

  StashYarn? stashById(int id) => stash.where((yarn) => yarn.id == id).firstOrNull;

  /// The unsent edit for one record, if any.
  PendingEdit? pendingEditFor(RecordType type, int ravelryId) {
    return pendingEdits.where((edit) => edit.recordType == type && edit.ravelryId == ravelryId).firstOrNull;
  }

  /// Edits that need the knitter to choose between their version and Ravelry's.
  List<PendingEdit> get conflicts => pendingEdits.where((edit) => edit.state == PendingEditState.conflict).toList();

  /// Edits Ravelry refused for good.
  List<PendingEdit> get failedEdits => pendingEdits.where((edit) => edit.state == PendingEditState.failed).toList();

  /// Loads a project's or yarn's full details (notes, size and so on) before
  /// showing or editing it. Offline, the stored copy is used as it is.
  Future<void> loadFullRecord(RecordType type, int ravelryId) async {
    if (!connected || LocalProjects.isLocal(ravelryId)) return;
    try {
      await sync.refreshRecord(type, ravelryId);
    } on RavelryUnreachable {
      return;
    } on RavelryError {
      return;
    } on SignInFailed {
      return;
    } on SignInExpired {
      return;
    }
    await _loadFromDatabase();
    notifyListeners();
  }

  /// Saves an edit on the phone at once, then tries to send it to Ravelry.
  /// See [Outbox.saveEdit] for [changes] and [displayFields].
  Future<void> saveEdit(
    RecordType type,
    int ravelryId,
    Map<String, Object?> changes, {
    Map<String, Object?> displayFields = const {},
  }) async {
    if (changes.isEmpty) return;
    if (type == RecordType.project && LocalProjects.isLocal(ravelryId)) {
      // A phone-only project is simply saved; there's nothing to send.
      await localProjects.update(ravelryId, {...changes, ...displayFields});
      await _loadFromDatabase();
      notifyListeners();
      return;
    }
    await outbox.saveEdit(type: type, ravelryId: ravelryId, changes: changes, displayFields: displayFields);
    await _loadFromDatabase();
    notifyListeners();
    // The knitter can carry on while it sends.
    unawaited(refresh());
  }

  /// Applies the knitter's choices for a conflict, then sends the result.
  Future<void> resolveConflict(PendingEdit edit, Map<String, ConflictChoice> choices) async {
    await outbox.resolveConflict(edit, choices);
    await _loadFromDatabase();
    notifyListeners();
    unawaited(refresh());
  }

  /// Drops an edit that won't be sent, putting the old values back.
  Future<void> discardEdit(PendingEdit edit) async {
    await outbox.discard(edit);
    await _loadFromDatabase();
    notifyListeners();
  }

  /// Projects with status "In progress", for the top of the Notebook.
  /// Projects on the needles, in the order the knitter arranged them. Ones
  /// started since the last arranging come first, newest change first.
  List<Project> get onTheNeedles {
    final needles = projects.where((project) => project.isOnTheNeedles).toList();
    int placeOf(Project project) => _needlesOrder.indexOf(project.id);
    final arranged = needles.where((project) => placeOf(project) >= 0).toList()
      ..sort((a, b) => placeOf(a).compareTo(placeOf(b)));
    return [...needles.where((project) => placeOf(project) < 0), ...arranged];
  }

  /// Project IDs in the order chosen for the Notebook's cards.
  List<int> _needlesOrder = const [];

  static const _needlesOrderSetting = 'needles_order';

  /// Saves a new order for the projects on the needles, such as after one is
  /// dragged to the front.
  Future<void> arrangeOnTheNeedles(List<int> projectIds) async {
    _needlesOrder = List.unmodifiable(projectIds);
    notifyListeners();
    await database.saveSetting(_needlesOrderSetting, jsonEncode(projectIds));
  }

  /// Finished projects, most recently finished first.
  List<Project> get finishedProjects {
    final finished = projects.where((project) => project.isFinished).toList();
    DateTime finishedOn(Project project) => project.completed ?? project.updatedAt ?? DateTime(0);
    finished.sort((a, b) => finishedOn(b).compareTo(finishedOn(a)));
    return finished;
  }

  /// Projects neither on the needles nor finished (hibernating, frogged),
  /// newest change first.
  List<Project> get otherProjects {
    final others = projects.where((project) => !project.isOnTheNeedles && !project.isFinished).toList();
    others.sort((a, b) => (b.updatedAt ?? DateTime(0)).compareTo(a.updatedAt ?? DateTime(0)));
    return others;
  }

  // Needles and yarn --------------------------------------------------------

  final Map<String, List<NeedleSize>> _needleSizes = {};

  /// Ravelry's needle sizes ("knitting") or hook sizes ("crochet"), loaded
  /// once and kept. Offline, or without Ravelry, a built-in list of common
  /// sizes (without Ravelry IDs) is used instead.
  Future<List<NeedleSize>> needleSizes(String craft) async {
    final cached = _needleSizes[craft];
    if (cached != null) return cached;
    final settingKey = 'needle_sizes_$craft';
    if (connected) {
      try {
        final reply = await sync.ravelry.get('/needles/sizes.json', query: {'craft': craft});
        final listed = (reply.body?['needle_sizes'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>();
        final sizes = [
          for (final size in listed)
            if (NeedleSize.fromJson(size) case final found?) found,
        ];
        if (sizes.isNotEmpty) {
          await database.saveSetting(settingKey, jsonEncode([for (final size in sizes) size.toJson()]));
          return _needleSizes[craft] = sizes;
        }
      } on Exception {
        // Fall back to the saved or built-in list below.
      }
    }
    final saved = await database.setting(settingKey);
    if (saved != null) {
      return _needleSizes[craft] = [
        for (final size in (jsonDecode(saved) as List<dynamic>).whereType<Map<String, dynamic>>())
          if (NeedleSize.fromJson(size) case final found?) found,
      ];
    }
    return craft == 'crochet' ? commonHookSizes : commonNeedleSizes;
  }

  /// Replaces a project's needles. Like other edits, it shows right away and
  /// goes to Ravelry when there's a connection.
  Future<String?> saveNeedles(Project project, List<NeedleSize> sizes) async {
    if (!project.isOnPhoneOnly && sizes.any((size) => size.id == null)) {
      return 'Connect to Ravelry once to load its needle sizes, then try again.';
    }
    await saveEdit(RecordType.project, project.id, {
      'needle_sizes': [for (final size in sizes) size.toJson()],
    });
    return null;
  }

  /// Searches Ravelry's yarn list. Returns null when Ravelry can't be reached.
  Future<List<YarnResult>?> searchYarns(String query) async {
    if (!connected || query.trim().isEmpty) return null;
    try {
      final reply = await sync.ravelry.get('/yarns/search.json', query: {'query': query.trim(), 'page_size': '30'});
      return [
        for (final yarn in (reply.body?['yarns'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>())
          YarnResult.fromJson(yarn),
      ];
    } on Exception {
      return null;
    }
  }

  /// Adds a yarn to a project: from the stash ([stash]), from Ravelry's yarn
  /// list ([yarn], optionally adding it to the stash first), or by name.
  /// On Ravelry this needs a connection. Returns a message if it failed.
  Future<String?> addYarn(
    Project project, {
    StashYarn? stash,
    YarnResult? yarn,
    String? name,
    String? colorway,
    double? skeins,
    double? grams,
    bool addToStash = false,
  }) async {
    final amounts = {
      if (skeins != null) 'skeins': skeins,
      if (grams != null) ...{'total_weight': grams, 'weight_units': 'grams'},
    };
    if (project.isOnPhoneOnly) {
      final record = await localProjects.byId(project.id);
      final packs = [...(record?['packs'] as List<dynamic>? ?? const [])];
      packs.add({
        'id': -(DateTime.now().microsecondsSinceEpoch),
        'personal_name': stash?.name ?? yarn?.name ?? name,
        'yarn': {
          'name': stash?.name ?? yarn?.name ?? name,
          'yarn_company_name': stash?.companyName ?? yarn?.company,
        },
        'colorway': stash?.colorway ?? colorway,
        if (skeins != null) 'skeins': skeins,
        if (grams != null) 'total_grams': grams,
        if (stash != null) 'stash_id': stash.id,
      });
      await localProjects.update(project.id, {'packs': packs});
      await _loadFromDatabase();
      notifyListeners();
      return null;
    }
    final username = user?.username;
    if (!connected || username == null) return 'Adding yarn needs a connection to Ravelry.';
    try {
      var stashId = stash?.id;
      if (stashId == null && yarn != null && addToStash) {
        final reply = await sync.ravelry.post('/people/${Uri.encodeComponent(username)}/stash/create.json', {
          'yarn_id': yarn.id,
          'stash_status_id': StashStatus.inStash.ravelryId,
          'pack': {
            if (colorway != null) 'colorway': colorway,
            ...amounts,
          },
        });
        stashId = (reply['stash'] as Map<String, dynamic>?)?['id'] as int?;
      }
      await sync.ravelry.post('/packs/create.json', {
        'project_id': project.id,
        if (stashId != null) 'stash_id': stashId else if (yarn != null) 'yarn_id': yarn.id else 'personal_name': name,
        if (stashId == null && colorway != null) 'colorway': colorway,
        ...amounts,
      });
    } on RavelryUnreachable {
      return 'You\'re offline. Add the yarn when you\'re connected.';
    } on RavelryError catch (error) {
      return 'Ravelry couldn\'t add the yarn (error ${error.statusCode}).';
    }
    await _afterYarnChange(project.id);
    return null;
  }

  /// Changes how much of a yarn a project used, or its colourway.
  Future<String?> updateYarn(
    Project project,
    ProjectYarn yarn, {
    String? colorway,
    double? skeins,
    double? grams,
  }) async {
    final packId = yarn.packId;
    if (packId == null) return 'This yarn can\'t be changed here.';
    if (project.isOnPhoneOnly) {
      await _changeLocalPacks(project.id, (packs) {
        for (final pack in packs) {
          if (pack is Map && pack['id'] == packId) {
            pack['colorway'] = colorway;
            pack['skeins'] = skeins;
            pack['total_grams'] = grams;
          }
        }
      });
      return null;
    }
    if (!connected) return 'Changing yarn needs a connection to Ravelry.';
    try {
      await sync.ravelry.put('/packs/$packId.json', {
        if (yarn.stashId == null) 'colorway': colorway,
        'skeins': skeins,
        'total_weight': grams,
        'weight_units': 'grams',
      });
    } on RavelryUnreachable {
      return 'You\'re offline. Change it when you\'re connected.';
    } on RavelryError catch (error) {
      return 'Ravelry couldn\'t change the yarn (error ${error.statusCode}).';
    }
    await _afterYarnChange(project.id);
    return null;
  }

  /// Takes a yarn off a project. Its stash entry, if any, stays in the stash.
  Future<String?> removeYarn(Project project, ProjectYarn yarn) async {
    final packId = yarn.packId;
    if (packId == null) return 'This yarn can\'t be removed here.';
    if (project.isOnPhoneOnly) {
      await _changeLocalPacks(project.id, (packs) => packs.removeWhere((pack) => pack is Map && pack['id'] == packId));
      return null;
    }
    if (!connected) return 'Removing yarn needs a connection to Ravelry.';
    try {
      await sync.ravelry.delete('/packs/$packId.json');
    } on RavelryUnreachable {
      return 'You\'re offline. Remove it when you\'re connected.';
    } on RavelryError catch (error) {
      return 'Ravelry couldn\'t remove the yarn (error ${error.statusCode}).';
    }
    await _afterYarnChange(project.id);
    return null;
  }

  Future<void> _changeLocalPacks(int projectId, void Function(List<dynamic> packs) change) async {
    final record = await localProjects.byId(projectId);
    final packs = [
      for (final pack in (record?['packs'] as List<dynamic>? ?? const []))
        if (pack is Map) Map<String, dynamic>.from(pack),
    ];
    change(packs);
    await localProjects.update(projectId, {'packs': packs});
    await _loadFromDatabase();
    notifyListeners();
  }

  /// Reloads the project from Ravelry so its yarn list is current, and syncs
  /// the stash in the background in case a yarn was added to it.
  Future<void> _afterYarnChange(int projectId) async {
    await loadFullRecord(RecordType.project, projectId);
    unawaited(refresh());
  }

  // iCloud sync ---------------------------------------------------------------

  /// How the last iCloud sync went, for More.
  CloudOutcome? cloudOutcome;
  DateTime? cloudLastSynced;

  /// What the last sync sent and received, for More.
  String? cloudReport;
  bool cloudSyncing = false;
  bool cloudEnabled = true;

  /// Set when the first sync found another device's notebook and waits for
  /// the knitter to agree to put the two together.
  CloudPreview? cloudPreview;

  Timer? _cloudTimer;
  AppLifecycleListener? _lifecycle;
  bool _cloudAgain = false;

  /// Starts syncing: now, every few minutes while the app is open, when it
  /// comes back to the front, and as it goes to the background.
  Future<void> startCloudSync() async {
    final sync = cloud;
    if (sync == null) return;
    cloudEnabled = await sync.isEnabled();
    cloudLastSynced = await sync.lastSynced();
    cloudReport = await sync.lastReport();
    notifyListeners();
    _cloudTimer ??= Timer.periodic(const Duration(minutes: 3), (_) => syncCloud());
    _lifecycle ??= AppLifecycleListener(onResume: syncCloud, onHide: syncCloud);
    unawaited(syncCloud());
  }

  /// Syncs with iCloud. [approved] answers the first-time question.
  Future<void> syncCloud({bool approved = false}) async {
    final sync = cloud;
    if (sync == null || !cloudEnabled) return;
    if (cloudSyncing) {
      // One sync at a time; another runs straight after if something asked.
      _cloudAgain = true;
      return;
    }
    if (cloudPreview != null && !approved) return;
    cloudSyncing = true;
    notifyListeners();
    try {
      final result = await sync.sync(approved: approved);
      cloudOutcome = result.outcome;
      cloudPreview = result.outcome == CloudOutcome.needsApproval ? result.preview : null;
      if (result.outcome == CloudOutcome.synced) {
        cloudLastSynced = await sync.lastSynced();
        cloudReport = await sync.lastReport();
        if (result.received > 0) {
          await _loadFromDatabase();
          await _reloadLibrary();
        }
        unawaited(_downloadCloudPdfs());
      }
    } on Exception {
      cloudOutcome = CloudOutcome.unavailable;
    } finally {
      cloudSyncing = false;
      notifyListeners();
    }
    if (_cloudAgain) {
      _cloudAgain = false;
      unawaited(syncCloud());
    }
  }

  /// Turns iCloud sync on or off from More.
  Future<void> setCloudEnabled(bool enabled) async {
    final sync = cloud;
    if (sync == null) return;
    await sync.setEnabled(enabled);
    cloudEnabled = enabled;
    cloudPreview = null;
    if (!enabled) {
      cloudOutcome = CloudOutcome.off;
      cloudLastSynced = null;
    }
    notifyListeners();
    if (enabled) unawaited(syncCloud());
  }

  /// "Not now" on the first-time question: sync stays off until turned on.
  Future<void> declineCloudMerge() => setCloudEnabled(false);

  bool _downloadingPdfs = false;

  /// Brings down imported PDFs that came from another device, one at a time
  /// in the background, so they're simply here, like on the device they came
  /// from. Ones that fail are tried again after the next sync.
  Future<void> _downloadCloudPdfs() async {
    final files = pdfFiles;
    if (files == null || _downloadingPdfs || !cloudEnabled) return;
    _downloadingPdfs = true;
    try {
      final waiting = [
        for (final pattern in patterns)
          for (final file in pattern.files)
            if (!file.isDownloaded && file.attachmentId == null && file.sha256 != null) file,
      ];
      for (final file in waiting) {
        await _downloadFromCloud(file, file.sha256!, files);
      }
    } finally {
      _downloadingPdfs = false;
    }
  }

  Future<String?> _downloadFromCloud(PatternFile file, String sha, PdfFiles files) async {
    final sync = cloud;
    if (sync == null || !cloudEnabled) return 'Turn on iCloud sync in More to get this PDF.';
    final path = await sync.downloadPdf(sha);
    if (path == null) return 'iCloud can\'t be reached right now. Try again in a moment.';
    final kept = await files.saveFromCloud(file, path);
    await _reloadLibrary();
    return kept ? null : 'The PDF from iCloud didn\'t match. Try again later.';
  }

  // Library ---------------------------------------------------------------

  LibraryPattern? patternByKey(String key) => patterns.where((pattern) => pattern.key == key).firstOrNull;

  /// The library pattern a project is knitting: one linked on this phone, or
  /// a purchase of the same Ravelry pattern.
  Future<LibraryPattern?> patternForProject(Project project) async {
    final linkedKey = await library.linkedPatternKey(project.id);
    if (linkedKey != null) return patternByKey(linkedKey);
    final patternId = project.patternId;
    if (patternId == null) return null;
    return patterns.where((pattern) => pattern.ravelryPatternId == patternId).firstOrNull;
  }

  /// Ties an imported pattern (or any library pattern) to a project, so the
  /// project opens it.
  Future<void> linkProjectToPattern(int projectId, String patternKey) async {
    await library.linkProject(projectId, patternKey);
    notifyListeners();
  }

  /// Fetches the list of PDFs in a purchase. Offline, keeps what's known.
  Future<void> loadPurchaseFiles(LibraryPattern pattern) async {
    final volumeId = LibraryPattern.volumeIdOf(pattern.key);
    final files = pdfFiles;
    if (volumeId == null || files == null) return;
    try {
      await files.loadPurchaseFiles(volumeId);
    } on RavelryUnreachable {
      return;
    } on RavelryError {
      return;
    } on SignInExpired {
      return;
    }
    await _reloadLibrary();
  }

  /// Whether the knitter has allowed Purlnote to download purchased PDFs.
  Future<bool> canDownloadPdfs() async => await pdfAuth?.isSignedIn() ?? false;

  /// Asks Ravelry for permission to download purchased PDFs. Returns a
  /// message to show if it didn't work, or null if it did.
  Future<String?> allowPdfDownloads() async {
    final pdfSignIn = pdfAuth;
    if (pdfSignIn == null) return 'PDF downloads aren\'t available in this build.';
    try {
      await pdfSignIn.signIn();
      return null;
    } on SignInCancelled {
      return 'PDF downloads weren\'t allowed.';
    } on SignInFailed catch (failure) {
      return failure.message;
    }
  }

  /// Downloads one purchased PDF. Returns a message to show if it couldn't.
  Future<String?> downloadFile(PatternFile file) async {
    final files = pdfFiles;
    if (files == null) return 'PDF downloads aren\'t available in this build.';
    final sha = file.sha256;
    if (file.attachmentId == null && sha != null) return _downloadFromCloud(file, sha, files);
    try {
      await files.download(file);
    } on DownloadLimitReached {
      return 'Ravelry\'s daily download limit is reached. Try again tomorrow; files already on this device still open.';
    } on NeedsPdfPermission {
      return 'Allow PDF downloads first.';
    } on RavelryUnreachable {
      return 'You\'re offline. Download it when you\'re connected.';
    } on RavelryError catch (error) {
      return 'Ravelry couldn\'t provide this file (error ${error.statusCode}).';
    } finally {
      await _reloadLibrary();
    }
    return null;
  }

  /// Imports a PDF from Files. Returns the pattern it went into, or null if
  /// cancelled. Throws [ImportRefused] with a message for bad files.
  Future<LibraryPattern?> importPdf({String? addToPattern}) async {
    final files = pdfFiles;
    if (files == null) return null;
    final key = await files.importFromFiles(addToPattern: addToPattern);
    await _reloadLibrary();
    return key == null ? null : patternByKey(key);
  }

  Future<void> renameImportedPattern(String key, String title) async {
    await library.renameImportedPattern(key, title);
    await _reloadLibrary();
  }

  Future<void> renameFile(int fileId, String label) async {
    await library.renameFile(fileId, label);
    await _reloadLibrary();
  }

  Future<void> _reloadLibrary() async {
    patterns = await library.patterns();
    notifyListeners();
  }

  // Phone-only projects -----------------------------------------------------

  /// Starts a project on this phone, optionally with a pattern from the
  /// library. Returns its ID.
  Future<int> createProject({required String name, String? patternKey}) async {
    final pattern = patternKey == null ? null : patternByKey(patternKey);
    final id = await localProjects.create(name: name, patternName: pattern?.title);
    if (patternKey != null) await library.linkProject(id, patternKey);
    await _loadFromDatabase();
    notifyListeners();
    return id;
  }

  Future<void> deleteLocalProject(int projectId) async {
    await localProjects.delete(projectId);
    await _loadFromDatabase();
    notifyListeners();
  }

  /// Creates a phone-only project on Ravelry and moves its counters, reading
  /// spots and steps over. Returns a message to show if it couldn't.
  Future<String?> addProjectToRavelry(int projectId) async {
    final username = user?.username;
    final project = await localProjects.byId(projectId);
    if (!connected || username == null || project == null) return 'Connect a Ravelry account first.';
    final statusId =
        projectStatuses.where((status) => status.name == project['status_name']).firstOrNull?.id;
    try {
      final reply = await sync.ravelry.post('/projects/${Uri.encodeComponent(username)}/create.json', {
        'name': project['name'],
        if (project['pattern_name'] != null) 'personal_pattern_name': project['pattern_name'],
        if (statusId != null) 'project_status_id': statusId,
        if (project['progress'] != null) 'progress': project['progress'],
        if (project['started'] != null) 'started': project['started'],
        if (project['completed'] != null) 'completed': project['completed'],
        if (project['size'] != null) 'size': project['size'],
        if (project['notes'] != null) 'notes': project['notes'],
      });
      final ravelryId = (reply['project'] as Map<String, dynamic>?)?['id'] as int?;
      if (ravelryId == null) return 'Ravelry didn\'t confirm the new project.';
      final localPhotos = (project['local_photos'] as List<dynamic>? ?? const []).cast<String>();
      await localProjects.moveTo(projectId, ravelryId);
      // Photos kept on the phone go to the new Ravelry project too.
      for (final saved in localPhotos) {
        final file = File(AppPaths.resolve(saved));
        if (!await file.exists()) continue;
        try {
          await photos.add(projectId: ravelryId, username: username, bytes: await file.readAsBytes(), fileName: saved);
        } on Exception {
          // A photo that can't be added is left on the phone, not lost.
          continue;
        }
        await file.delete();
      }
    } on RavelryUnreachable {
      return 'You\'re offline. Add it to Ravelry when you\'re connected.';
    } on RavelryError catch (error) {
      return 'Ravelry couldn\'t create the project (error ${error.statusCode}).';
    }
    await refresh();
    await _loadFromDatabase();
    notifyListeners();
    return null;
  }

  // Notes to projects ------------------------------------------------------

  /// Where new notes for [projectId] go: the last choice made for that
  /// project, or "keep on the page" the first time.
  Future<NoteDestination> noteDestinationFor(int projectId) async {
    final saved = await database.setting('note_destination:$projectId');
    return NoteDestination.values.where((d) => d.name == saved).firstOrNull ?? NoteDestination.pageOnly;
  }

  /// Whether the knitter has allowed Purlnote to post comments.
  Future<bool> canPostComments() => auth.hasScope('message-write');

  /// Asks Ravelry for the comment permission. Returns a message to show if
  /// it didn't work, or null if it did.
  Future<String?> allowComments() async {
    try {
      await auth.signIn(extraScopes: const ['message-write']);
      return await canPostComments() ? null : 'Ravelry didn\'t grant permission to post comments.';
    } on SignInCancelled {
      return 'Comments weren\'t allowed. The note stays on the page.';
    } on SignInFailed catch (failure) {
      return failure.message;
    }
  }

  /// Sends a note to the project: as a comment (posted at the next sync, so
  /// it works offline), or as a dated line in the project's notes.
  Future<void> sendNoteToProject({
    required int projectId,
    required String text,
    required NoteDestination destination,
    required NoteTag tag,
    int? annotationId,
  }) async {
    await database.saveSetting('note_destination:$projectId', destination.name);
    switch (destination) {
      case NoteDestination.pageOnly:
        return;
      case NoteDestination.projectComment:
        await comments?.queue(projectId: projectId, body: tag.commentBody(text), annotationId: annotationId);
        notifyListeners();
        unawaited(refresh());
      case NoteDestination.projectNotes:
        await addProjectNote(projectId, tag.commentBody(text));
    }
  }

  // Project notes and photos -------------------------------------------------

  /// Adds a dated note to a project's notes. Returns a message to show if it
  /// couldn't be added.
  Future<String?> addProjectNote(int projectId, String text) {
    return _changeProjectNotes(projectId, (entries) => [...entries, datedNote(text, DateTime.now())]);
  }

  /// Changes one note ([text]) or removes it ([text] null).
  Future<String?> editProjectNote(int projectId, int index, String? text) {
    return _changeProjectNotes(projectId, (entries) {
      final changed = [...entries];
      if (index < 0 || index >= changed.length) return changed;
      if (text == null || text.trim().isEmpty) {
        changed.removeAt(index);
      } else {
        changed[index] = text.trim();
      }
      return changed;
    });
  }

  Future<String?> _changeProjectNotes(int projectId, List<String> Function(List<String> entries) change) async {
    await loadFullRecord(RecordType.project, projectId);
    final project = projectById(projectId);
    if (project == null) return 'This project is no longer here.';
    // Ravelry keeps all notes in one field; changing it without having read
    // it first would replace notes written on the website.
    if (!project.notesLoaded) {
      return 'This project\'s notes haven\'t loaded from Ravelry yet. Try again when you\'re online.';
    }
    await saveEdit(RecordType.project, projectId, {'notes': joinNoteEntries(change(noteEntries(project.notes)))});
    return null;
  }

  /// Adds a photo to a project. Returns a message to show if it couldn't.
  Future<String?> addProjectPhoto(int projectId, Uint8List bytes, String fileName) async {
    try {
      await photos.add(projectId: projectId, username: user?.username, bytes: bytes, fileName: fileName);
    } on RavelryUnreachable {
      return 'You\'re offline. Photos go to Ravelry, so add it when you\'re connected.';
    } on RavelryError catch (error) {
      return 'Ravelry couldn\'t add the photo (error ${error.statusCode}).';
    } on SignInExpired {
      return 'Your Ravelry sign-in ended. Sign in again from More.';
    }
    if (!LocalProjects.isLocal(projectId)) {
      // Ravelry takes a few seconds to process a new photo before it lists it.
      await Future<void>.delayed(const Duration(seconds: 4));
      await loadFullRecord(RecordType.project, projectId);
    }
    await _loadFromDatabase();
    notifyListeners();
    return null;
  }

  /// Removes a photo. Returns a message to show if it couldn't.
  Future<String?> deleteProjectPhoto(int projectId, ProjectPicture picture) async {
    try {
      final path = picture.localPath;
      final photoId = picture.ravelryId;
      if (path != null) {
        await photos.deleteFromPhone(projectId: projectId, path: path);
      } else if (photoId != null) {
        await photos.deleteFromRavelry(projectId: projectId, photoId: photoId);
      }
    } on RavelryUnreachable {
      return 'You\'re offline. Delete the photo when you\'re connected.';
    } on RavelryError catch (error) {
      return 'Ravelry couldn\'t delete the photo (error ${error.statusCode}).';
    }
    await _loadFromDatabase();
    notifyListeners();
    return null;
  }

  /// Comments on a project from Ravelry, or null when offline.
  // Other people's comments ----------------------------------------------

  static const _hiddenCommentsSetting = 'hidden_comments';
  static const _mutedAuthorsSetting = 'muted_comment_authors';

  Future<Set<int>> _numbersSetting(String name) async {
    final saved = await database.setting(name);
    return saved == null ? {} : (jsonDecode(saved) as List).cast<int>().toSet();
  }

  Future<Set<String>> _namesSetting(String name) async {
    final saved = await database.setting(name);
    return saved == null ? {} : (jsonDecode(saved) as List).cast<String>().toSet();
  }

  /// Stops showing one comment someone else left on a project. Only on this
  /// device: the comment stays on Ravelry.
  Future<void> hideComment(int commentId) async {
    final hidden = await _numbersSetting(_hiddenCommentsSetting)..add(commentId);
    await database.saveSetting(_hiddenCommentsSetting, jsonEncode(hidden.toList()));
    notifyListeners();
  }

  /// Stops showing every comment from [author], on all projects.
  Future<void> hideCommentsFrom(String author) async {
    final muted = await _namesSetting(_mutedAuthorsSetting)..add(author);
    await database.saveSetting(_mutedAuthorsSetting, jsonEncode(muted.toList()));
    notifyListeners();
  }

  /// Whether any comments or people's comments are hidden.
  Future<bool> hasHiddenComments() async =>
      (await _numbersSetting(_hiddenCommentsSetting)).isNotEmpty ||
      (await _namesSetting(_mutedAuthorsSetting)).isNotEmpty;

  /// Shows every hidden comment again.
  Future<void> showHiddenComments() async {
    await database.saveSetting(_hiddenCommentsSetting, '[]');
    await database.saveSetting(_mutedAuthorsSetting, '[]');
    notifyListeners();
  }

  /// The project's page on Ravelry, where comments can be deleted or
  /// reported.
  Uri? ravelryPageFor(Project project) {
    final username = user?.username;
    if (username == null) return null;
    final projects = 'https://www.ravelry.com/projects/$username';
    final permalink = project.permalink;
    return Uri.parse(permalink == null ? projects : '$projects/$permalink');
  }

  /// Comments on a project, without those the knitter chose to hide.
  Future<List<RavelryComment>?> loadComments(int projectId) async {
    if (!connected || LocalProjects.isLocal(projectId)) return null;
    final username = user?.username;
    final service = comments;
    if (username == null || service == null) return null;
    try {
      final loaded = await service.load(username: username, projectId: projectId);
      final hidden = await _numbersSetting(_hiddenCommentsSetting);
      final muted = await _namesSetting(_mutedAuthorsSetting);
      return [
        for (final comment in loaded)
          if (comment.author == username || (!hidden.contains(comment.id) && !muted.contains(comment.author)))
            comment,
      ];
    } on RavelryUnreachable {
      return null;
    } on RavelryError {
      return null;
    }
  }

  /// Comments from notes that haven't reached Ravelry yet.
  Future<List<ProjectCommentRecord>> unsentComments(int projectId) async =>
      await comments?.unsent(projectId) ?? const [];

  Future<void> cancelComment(ProjectCommentRecord comment) async {
    await comments?.cancel(comment.id);
    notifyListeners();
  }

  /// The comment a note was posted as, if it was.
  Future<ProjectCommentRecord?> commentForNote(int annotationId) async => comments?.forAnnotation(annotationId);

  /// Deletes one of the knitter's comments on Ravelry. Returns a message to
  /// show if it couldn't.
  Future<String?> deleteComment(int ravelryCommentId) async {
    try {
      await comments?.deletePosted(ravelryCommentId);
      notifyListeners();
      return null;
    } on RavelryUnreachable {
      return 'You\'re offline. Delete the comment when you\'re connected.';
    } on RavelryError catch (error) {
      return 'Ravelry couldn\'t delete the comment (error ${error.statusCode}).';
    }
  }

  // Notes backup -------------------------------------------------------------

  Future<bool> isBackupEnabled() async => connected && (await backup?.isEnabled() ?? false);

  /// Whether notes on a project can go to its Ravelry comments.
  bool canCommentOn(int projectId) => connected && !LocalProjects.isLocal(projectId);

  /// Turning the backup off deletes it from Ravelry. Returns a message to
  /// show if that couldn't be done now.
  Future<String?> setBackupEnabled(bool enabled) async {
    try {
      await backup?.setEnabled(enabled);
      if (enabled) await backup?.backUp();
      notifyListeners();
      return null;
    } on RavelryUnreachable {
      return enabled
          ? 'Backup is on. It runs when you\'re connected.'
          : 'Backup is off, but the copy on Ravelry couldn\'t be deleted offline. Turn it on and off again when connected.';
    } on RavelryError catch (error) {
      return 'Ravelry had a problem (error ${error.statusCode}).';
    }
  }

  /// Backs up now, for example when leaving the reader. Quietly does nothing
  /// offline; the next sync tries again.
  Future<void> backUpNotes() async {
    try {
      await backup?.backUp();
    } on Exception {
      return;
    }
  }

  void _moveTo(AppStage next) {
    stage = next;
    notifyListeners();
  }
}
