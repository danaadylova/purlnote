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
    this.needleSizes = const [],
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
      needleSizes: [
        for (final needle in (json['needle_sizes'] as List<dynamic>? ?? const []).whereType<Map<String, dynamic>>())
          if (NeedleSize.fromJson(needle) case final size?) size,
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

  /// Needles and hooks used. Only on the project's own page, not in the
  /// project list.
  final List<NeedleSize> needleSizes;

  /// Their names, such as "US 6 - 4.0 mm".
  List<String> get needles => [for (final size in needleSizes) size.name];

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

/// A needle or hook size, such as "US 6 - 4.0 mm". Ravelry's [id] is what
/// a project edit sends; sizes typed on a phone-only project have none.
class NeedleSize {
  const NeedleSize({this.id, required this.name, this.metric, this.us, this.hook});

  /// Null when there's nothing to name it by.
  static NeedleSize? fromJson(Map<String, dynamic> json) {
    final metric = (json['metric'] as num?)?.toDouble();
    final us = _text(json['us']);
    final hook = _text(json['hook']);
    final name = _text(json['name']) ??
        _text(json['pretty_name']) ??
        (metric == null && us == null
            ? null
            : [if (us != null) 'US $us', if (metric != null) '${_mm(metric)} mm'].join(' - '));
    if (name == null) return null;
    return NeedleSize(id: (json['id'] as num?)?.toInt(), name: name, metric: metric, us: us, hook: hook);
  }

  final int? id;
  final String name;
  final double? metric;
  final String? us;

  /// The crochet hook letter for this size, such as "G-6", if there is one.
  final String? hook;

  /// How a project record stores it, so a phone-only project or an unsent
  /// edit shows the same as one from Ravelry.
  Map<String, Object?> toJson() => {'id': id, 'name': name, 'metric': metric, 'us': us, 'hook': hook};

  @override
  bool operator ==(Object other) =>
      other is NeedleSize && (id != null && other.id != null ? id == other.id : name == other.name);

  @override
  int get hashCode => id?.hashCode ?? name.hashCode;
}

/// Common knitting needle sizes, for when Ravelry's list can't be loaded
/// (offline before it was ever loaded, or without Ravelry).
const commonNeedleSizes = [
  NeedleSize(name: 'US 0 - 2.0 mm', metric: 2.0, us: '0'),
  NeedleSize(name: 'US 1 - 2.25 mm', metric: 2.25, us: '1'),
  NeedleSize(name: '2.5 mm', metric: 2.5),
  NeedleSize(name: 'US 2 - 2.75 mm', metric: 2.75, us: '2'),
  NeedleSize(name: '3.0 mm', metric: 3.0),
  NeedleSize(name: 'US 3 - 3.25 mm', metric: 3.25, us: '3'),
  NeedleSize(name: 'US 4 - 3.5 mm', metric: 3.5, us: '4'),
  NeedleSize(name: 'US 5 - 3.75 mm', metric: 3.75, us: '5'),
  NeedleSize(name: 'US 6 - 4.0 mm', metric: 4.0, us: '6'),
  NeedleSize(name: 'US 7 - 4.5 mm', metric: 4.5, us: '7'),
  NeedleSize(name: 'US 8 - 5.0 mm', metric: 5.0, us: '8'),
  NeedleSize(name: 'US 9 - 5.5 mm', metric: 5.5, us: '9'),
  NeedleSize(name: 'US 10 - 6.0 mm', metric: 6.0, us: '10'),
  NeedleSize(name: 'US 10.5 - 6.5 mm', metric: 6.5, us: '10.5'),
  NeedleSize(name: '7.0 mm', metric: 7.0),
  NeedleSize(name: 'US 11 - 8.0 mm', metric: 8.0, us: '11'),
  NeedleSize(name: 'US 13 - 9.0 mm', metric: 9.0, us: '13'),
  NeedleSize(name: 'US 15 - 10.0 mm', metric: 10.0, us: '15'),
  NeedleSize(name: 'US 17 - 12.0 mm', metric: 12.0, us: '17'),
  NeedleSize(name: 'US 19 - 15.0 mm', metric: 15.0, us: '19'),
];

/// Common crochet hook sizes, used the same way.
const commonHookSizes = [
  NeedleSize(name: 'B-1 - 2.25 mm', metric: 2.25, hook: 'B-1'),
  NeedleSize(name: 'C-2 - 2.75 mm', metric: 2.75, hook: 'C-2'),
  NeedleSize(name: 'D-3 - 3.25 mm', metric: 3.25, hook: 'D-3'),
  NeedleSize(name: 'E-4 - 3.5 mm', metric: 3.5, hook: 'E-4'),
  NeedleSize(name: 'F-5 - 3.75 mm', metric: 3.75, hook: 'F-5'),
  NeedleSize(name: 'G-6 - 4.0 mm', metric: 4.0, hook: 'G-6'),
  NeedleSize(name: '7 - 4.5 mm', metric: 4.5, hook: '7'),
  NeedleSize(name: 'H-8 - 5.0 mm', metric: 5.0, hook: 'H-8'),
  NeedleSize(name: 'I-9 - 5.5 mm', metric: 5.5, hook: 'I-9'),
  NeedleSize(name: 'J-10 - 6.0 mm', metric: 6.0, hook: 'J-10'),
  NeedleSize(name: 'K-10.5 - 6.5 mm', metric: 6.5, hook: 'K-10.5'),
  NeedleSize(name: 'L-11 - 8.0 mm', metric: 8.0, hook: 'L-11'),
  NeedleSize(name: 'M/N-13 - 9.0 mm', metric: 9.0, hook: 'M/N-13'),
  NeedleSize(name: 'N/P-15 - 10.0 mm', metric: 10.0, hook: 'N/P-15'),
];

String _mm(double metric) => metric == metric.roundToDouble() ? metric.toStringAsFixed(1) : metric.toString();

/// One yarn used in a project (a "pack" on Ravelry).
class ProjectYarn {
  const ProjectYarn({
    required this.name,
    this.company,
    this.colorway,
    this.skeins,
    this.grams,
    this.packId,
    this.stashId,
    this.yarnId,
  });

  /// Null when Ravelry's pack has no yarn name at all.
  static ProjectYarn? fromPack(Map<String, dynamic> pack) {
    final yarn = pack['yarn'] as Map<String, dynamic>?;
    final name = _text(yarn?['name']) ?? _text(pack['yarn_name']) ?? _text(pack['personal_name']);
    if (name == null) return null;
    return ProjectYarn(
      name: name,
      company: _text(yarn?['yarn_company_name']) ?? _text(yarn?['company_name']),
      colorway: _text(pack['colorway']),
      skeins: _number(pack['skeins']),
      grams: _number(pack['total_grams']),
      packId: (pack['id'] as num?)?.toInt(),
      stashId: (pack['stash_id'] as num?)?.toInt(),
      yarnId: (pack['yarn_id'] as num?)?.toInt() ?? (yarn?['id'] as num?)?.toInt(),
    );
  }

  /// Ravelry's ID for this yarn in this project, used to change or remove it.
  /// Negative on a phone-only project.
  final int? packId;

  /// The stash entry it was taken from, if any.
  final int? stashId;

  /// Ravelry's yarn, if it's linked to one.
  final int? yarnId;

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

/// A yarn from Ravelry's yarn search.
class YarnResult {
  const YarnResult({required this.id, required this.name, this.company, this.weightName, this.photoUrl});

  factory YarnResult.fromJson(Map<String, dynamic> json) {
    final photo = json['first_photo'] as Map<String, dynamic>?;
    return YarnResult(
      id: json['id'] as int,
      name: _text(json['name']) ?? 'Unnamed yarn',
      company: _text(json['yarn_company_name']),
      weightName: _text((json['yarn_weight'] as Map<String, dynamic>?)?['name']),
      photoUrl: photo == null ? null : _text(photo['square_url']) ?? _text(photo['small_url']),
    );
  }

  final int id;
  final String name;
  final String? company;
  final String? weightName;
  final String? photoUrl;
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
    this.yarnId,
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
      yarnId: (json['yarn_id'] as num?)?.toInt() ?? (yarn?['id'] as num?)?.toInt(),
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

  /// Ravelry's yarn this stash entry is, if it's linked to one.
  final int? yarnId;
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
/// A number Ravelry may send as a number or as text ("3.5").
double? _number(Object? value) {
  if (value is num) return value.toDouble();
  if (value is String) return double.tryParse(value.trim());
  return null;
}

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
