/// The parts of Ravelry's records that the Notebook shows.
///
/// Each model keeps only the fields the screens use. The full JSON is kept in
/// the local database, so adding a field later needs no new sync.
library;

import '../app_paths.dart';

/// The signed-in knitter.
class RavelryUser {
  const RavelryUser({required this.id, required this.username, this.firstName, this.photoUrl});

  factory RavelryUser.fromJson(Map<String, dynamic> json) {
    return RavelryUser(
      id: json['id'] as int,
      username: json['username'] as String,
      firstName: _text(json['first_name']),
      photoUrl: _text(json['small_photo_url']) ?? _text(json['photo_url']),
    );
  }

  final int id;
  final String username;
  final String? firstName;
  final String? photoUrl;

  /// What to call the knitter on screen.
  String get displayName => firstName ?? username;
}

/// One knitting or crochet project.
class Project {
  const Project({
    required this.id,
    required this.name,
    this.permalink,
    this.patternName,
    this.statusName,
    this.craftName,
    this.progressPercent,
    this.started,
    this.completed,
    this.photoUrl,
    this.updatedAt,
    this.statusId,
    this.size,
    this.notes,
    this.patternId,
    this.notesLoaded = false,
    this.pictures = const [],
    this.needles = const [],
    this.yarns = const [],
  });

  factory Project.fromJson(Map<String, dynamic> json) {
    final photo = json['first_photo'] as Map<String, dynamic>?;
    return Project(
      id: json['id'] as int,
      name: _text(json['name']) ?? 'Untitled project',
      permalink: _text(json['permalink']),
      patternName: _text(json['pattern_name']),
      statusName: _text(json['status_name']),
      craftName: _text(json['craft_name']),
      progressPercent: (json['progress'] as num?)?.toInt(),
      started: _date(json['started']),
      completed: _date(json['completed']),
      photoUrl: photo == null ? null : _text(photo['small_url']) ?? _text(photo['square_url']),
      updatedAt: _date(json['updated_at']),
      statusId: (json['project_status_id'] as num?)?.toInt(),
      size: _text(json['size']),
      notes: _text(json['notes']),
      patternId: (json['pattern_id'] as num?)?.toInt(),
      // Ravelry's project list leaves notes out; the project's own page and
      // projects kept on the phone have them (even when empty).
      notesLoaded: json.containsKey('notes') || (json['id'] as int) < 0,
      pictures: ProjectPicture.listFrom(json),
      needles: [
        for (final needle in (json['needle_sizes'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>())
          if (_needleName(needle) case final name?) name,
      ],
      yarns: [
        for (final pack in (json['packs'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>())
          if (ProjectYarn.fromPack(pack) case final yarn?) yarn,
      ],
    );
  }

  final int id;
  final String name;
  final String? permalink;
  final String? patternName;

  /// Ravelry's status, such as "In progress", "Finished" or "Hibernating".
  final String? statusName;
  final String? craftName;

  /// 0 to 100, or null if the knitter never set it.
  final int? progressPercent;
  final DateTime? started;
  final DateTime? completed;
  final String? photoUrl;
  final DateTime? updatedAt;

  /// Ravelry's ID for [statusName]; what an edit sends.
  final int? statusId;

  /// Only on the project's own page, not in the project list.
  final String? size;

  /// Public project notes. Only on the project's own page.
  final String? notes;

  /// The Ravelry pattern being knitted, if it's in Ravelry's catalogue.
  final int? patternId;

  /// Whether [notes] is the real notes field, not just missing because only
  /// the project list has been loaded. Notes are only changed when it is.
  final bool notesLoaded;

  /// Every photo, first one first. Ravelry's list has only the first photo;
  /// the project's own page has them all.
  final List<ProjectPicture> pictures;

  /// Needles and hooks used, such as "US 6 - 4.0 mm". Only on the
  /// project's own page, not in the project list.
  final List<String> needles;

  /// Yarns used. Only on the project's own page.
  final List<ProjectYarn> yarns;

  /// Each needle on its own line, or null when none are recorded.
  String? get needlesText => needles.isEmpty ? null : needles.join('\n');

  /// Each yarn with its colour and amount underneath, or null when none.
  String? get yarnsText {
    if (yarns.isEmpty) return null;
    return yarns.map((yarn) => [yarn.fullName, if (yarn.details case final details?) details].join('\n')).join('\n\n');
  }

  bool get isOnTheNeedles => statusName == 'In progress';

  bool get isFinished => statusName == 'Finished';

  /// Kept on this phone only, not on Ravelry (see LocalProjects).
  bool get isOnPhoneOnly => id < 0;
}

/// A needle or hook size as Ravelry names it ("US 6 - 4.0 mm"), or built
/// from its parts when the name is missing.
String? _needleName(Map<String, dynamic> needle) {
  final name = _text(needle['name']) ?? _text(needle['pretty_name']);
  if (name != null) return name;
  final metric = (needle['metric'] as num?)?.toString();
  final us = _text(needle['us']);
  if (metric == null && us == null) return null;
  return [if (us != null) 'US $us', if (metric != null) '$metric mm'].join(' - ');
}

/// One yarn used in a project (a "pack" on Ravelry).
class ProjectYarn {
  const ProjectYarn({required this.name, this.company, this.colorway, this.skeins, this.grams});

  /// Null when Ravelry's pack has no yarn name at all.
  static ProjectYarn? fromPack(Map<String, dynamic> pack) {
    final yarn = pack['yarn'] as Map<String, dynamic>?;
    final name = _text(yarn?['name']) ?? _text(pack['yarn_name']) ?? _text(pack['personal_name']);
    if (name == null) return null;
    return ProjectYarn(
      name: name,
      company: _text(yarn?['yarn_company_name']) ?? _text(yarn?['company_name']),
      colorway: _text(pack['colorway']),
      skeins: (pack['skeins'] as num?)?.toDouble(),
      grams: (pack['total_grams'] as num?)?.toDouble(),
    );
  }

  final String name;
  final String? company;
  final String? colorway;
  final double? skeins;
  final double? grams;

  /// "Drops Alpaca" or "Sandnes Garn Tynn Merinoull", without repeating the
  /// company when the yarn's name already starts with it.
  String get fullName {
    final maker = company;
    if (maker == null || name.toLowerCase().startsWith(maker.toLowerCase())) return name;
    return '$maker $name';
  }

  /// "Grey heather · 3 skeins · 150 g", or null when nothing is known.
  String? get details {
    String amount(double value) => value == value.roundToDouble() ? value.toInt().toString() : value.toString();
    final parts = [
      if (colorway != null) colorway!,
      if (skeins != null && skeins! > 0) '${amount(skeins!)} ${skeins == 1 ? 'skein' : 'skeins'}',
      if (grams != null && grams! > 0) '${amount(grams!)} g',
    ];
    return parts.isEmpty ? null : parts.join(' · ');
  }
}

/// One photo of a project: on Ravelry (with its ID and address) or, for a
/// project kept on the phone, a file on the phone.
class ProjectPicture {
  const ProjectPicture({this.ravelryId, this.url, this.thumbnailUrl, this.localPath});

  /// Ravelry's photos (all of them from the project's own page, or only the
  /// first from the project list), then any photos kept on the phone.
  static List<ProjectPicture> listFrom(Map<String, dynamic> json) {
    final photos = json['photos'] as List<dynamic>?;
    final first = json['first_photo'] as Map<String, dynamic>?;
    final fromRavelry = photos != null
        ? [for (final photo in photos) ProjectPicture._fromRavelry(photo as Map<String, dynamic>)]
        : [if (first != null) ProjectPicture._fromRavelry(first)];
    final local = (json['local_photos'] as List<dynamic>? ?? const []).cast<String>();
    return [...fromRavelry, for (final path in local) ProjectPicture(localPath: AppPaths.resolve(path))];
  }

  factory ProjectPicture._fromRavelry(Map<String, dynamic> photo) {
    return ProjectPicture(
      ravelryId: (photo['id'] as num?)?.toInt(),
      url: _text(photo['medium_url']) ?? _text(photo['small_url']) ?? _text(photo['square_url']),
      thumbnailUrl: _text(photo['square_url']) ?? _text(photo['small_url']) ?? _text(photo['thumbnail_url']),
    );
  }

  final int? ravelryId;
  final String? url;
  final String? thumbnailUrl;
  final String? localPath;
}

/// A pattern the knitter has queued to make later.
class QueuedProject {
  const QueuedProject({required this.id, required this.patternName, this.position, this.patternId});

  factory QueuedProject.fromJson(Map<String, dynamic> json) {
    return QueuedProject(
      id: json['id'] as int,
      patternName:
          _text(json['short_pattern_name']) ?? _text(json['pattern_name']) ?? _text(json['name']) ?? 'Queued pattern',
      position: (json['position_in_queue'] as num?)?.toInt(),
      patternId: (json['pattern_id'] as num?)?.toInt(),
    );
  }

  final int id;
  final String patternName;

  /// 1 is the top of the queue.
  final int? position;
  final int? patternId;
}

/// One yarn in the knitter's stash.
class StashYarn {
  const StashYarn({
    required this.id,
    required this.name,
    this.colorway,
    this.weightName,
    this.companyName,
    this.location,
    this.notes,
    this.dyeLot,
    this.status = StashStatus.inStash,
  });

  factory StashYarn.fromJson(Map<String, dynamic> json) {
    final yarn = json['yarn'] as Map<String, dynamic>?;
    // Ravelry sends the status as an object; an edit on the phone stores the ID.
    final statusId = (json['stash_status_id'] as num?)?.toInt() ??
        ((json['stash_status'] as Map<String, dynamic>?)?['id'] as num?)?.toInt();
    return StashYarn(
      id: json['id'] as int,
      name: _text(yarn?['name']) ?? _text(json['name']) ?? 'Unnamed yarn',
      colorway: _text(json['colorway_name']),
      weightName: _text(json['yarn_weight_name']),
      companyName: _text(yarn?['yarn_company_name']),
      location: _text(json['location']),
      notes: _text(json['notes']),
      dyeLot: _text(json['dye_lot']),
      status: StashStatus.fromId(statusId),
    );
  }

  final int id;
  final String name;
  final String? colorway;
  final String? weightName;
  final String? companyName;

  /// Where the yarn is kept, such as "Blue bin under the bed".
  final String? location;
  final String? notes;
  final String? dyeLot;
  final StashStatus status;
}

/// A stash yarn's status. Ravelry's IDs are fixed, so they live here.
enum StashStatus {
  inStash(1, 'In stash'),
  usedUp(2, 'Used up'),
  forTradeOrSale(3, 'Will trade or sell'),
  gone(4, 'Gone or sold');

  const StashStatus(this.ravelryId, this.label);

  final int ravelryId;
  final String label;

  /// Unknown or missing IDs count as "In stash".
  static StashStatus fromId(int? id) {
    return values.firstWhere((status) => status.ravelryId == id, orElse: () => inStash);
  }
}

/// A project status Ravelry knows, such as "Hibernating". Synced from Ravelry
/// because the list and its IDs belong to Ravelry.
class ProjectStatus {
  const ProjectStatus({required this.id, required this.name});

  factory ProjectStatus.fromJson(Map<String, dynamic> json) {
    return ProjectStatus(id: json['id'] as int, name: _text(json['name']) ?? 'Status ${json['id']}');
  }

  final int id;
  final String name;
}

/// Ravelry sends empty strings for many unset fields; treat them as missing.
String? _text(Object? value) {
  if (value is! String) return null;
  final trimmed = value.trim();
  return trimmed.isEmpty ? null : trimmed;
}

/// Ravelry dates look like "2026/11/04" or "2026/11/04 13:37:23 -0500".
DateTime? _date(Object? value) {
  final text = _text(value);
  if (text == null) return null;
  final match = RegExp(r'^(\d{4})[/-](\d{2})[/-](\d{2})').firstMatch(text);
  if (match == null) return null;
  return DateTime(
    int.parse(match.group(1)!),
    int.parse(match.group(2)!),
    int.parse(match.group(3)!),
  );
}
