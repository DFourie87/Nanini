enum GameEventType { birth, death, sale, purchase, weighing, measurement, health, campMove }

String gameEventTypeLabel(GameEventType t) => switch (t) {
      GameEventType.birth => 'Birth',
      GameEventType.death => 'Death',
      GameEventType.sale => 'Sale',
      GameEventType.purchase => 'Purchase',
      GameEventType.weighing => 'Weighing',
      GameEventType.measurement => 'Measurement',
      GameEventType.health => 'Health',
      GameEventType.campMove => 'Camp Move',
    };

/// Event types where the camp an animal is in gets recorded -- its first
/// camp (birth/purchase) or a later move between camps.
bool gameEventCarriesCamp(GameEventType t) => t == GameEventType.birth || t == GameEventType.purchase || t == GameEventType.campMove;

/// A birth year at the end of a reference: "-21" (or "-2021").
final _yearEnd = RegExp(r'\s*-\s*(\d{2}|\d{4})$');

/// The ear tag number in a reference: "TT16-16" -> "TT16" (its birth year off).
String earTagOf(String tag) => tag.trim().replaceFirst(_yearEnd, '');

/// The last two digits of the year in [born] ("2016", "2016-10-01"): "16".
String? birthYearSuffix(String? born) {
  final m = RegExp(r'^(\d{4})').firstMatch((born ?? '').trim());
  return m?.group(1)!.substring(2);
}

/// An animal's reference: its tag number and birth year -- "TT16-16" -- so
/// two calves of the same bull and cow (both "Lvs1O54") are told apart by
/// the year they were born (Lvs1O54-20, Lvs1O54-21). Left as it is when it
/// already ends in a year, when the birth year isn't known, or for a name
/// without a number (Tornado, Eben).
String withBirthYear(String tag, String? born) {
  final t = tag.trim();
  final yy = birthYearSuffix(born);
  if (yy == null || !RegExp(r'\d').hasMatch(t) || _yearEnd.hasMatch(t)) return t;
  return '$t-$yy';
}

/// A calf's tag number the way the herd's are made: its sire's initial and
/// its dam's tag number (Tornado x T16 -> TT16); the dam's birth year (the
/// -21 of D²SJ26-21) isn't the calf's, so it's left off. Its reference adds
/// the calf's own birth [born] year (TT16-26); when that's taken (a second
/// calf of the pair in one year), 2, 3 ... in front (2TT16). Empty without a dam.
String suggestCalfTag({String? sire, String? dam, required Iterable<String> taken, String? born}) {
  final d = earTagOf(dam ?? '');
  if (d.isEmpty) return '';
  final initial = RegExp(r'[A-Za-z0-9]').firstMatch((sire ?? '').trim())?.group(0)?.toUpperCase() ?? '';
  final base = '$initial$d';
  final used = {for (final t in taken) t.trim().toLowerCase()};
  bool free(String tag) => !used.contains(withBirthYear(tag, born).toLowerCase());
  if (free(base)) return base;
  for (var n = 2;; n++) {
    if (free('$n$base')) return '$n$base';
  }
}

GameEventType gameEventTypeFromString(String? s) =>
    GameEventType.values.firstWhere((t) => t.name == s, orElse: () => GameEventType.health);

class GameEvent {
  GameEvent({
    this.id,
    required this.species,
    this.tagNumber,
    required this.eventType,
    required this.eventDate,
    this.weightKg,
    this.sireTag,
    this.damTag,
    this.camp,
    this.notes,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();

  final String? id;
  final String species;
  final String? tagNumber;
  final GameEventType eventType;
  final String eventDate;
  final double? weightKg;

  /// Only meaningful on a birth event -- the parents' tag numbers, used to
  /// walk the bloodline back through earlier birth events.
  final String? sireTag;
  final String? damTag;

  /// Which camp the animal was in as of this event (birth/purchase/camp
  /// move) -- an animal's current camp is whichever of these is most recent.
  final String? camp;
  final String? notes;
  final DateTime createdAt;

  factory GameEvent.fromJson(Map<String, dynamic> j) => GameEvent(
        id: j['id'] as String,
        species: j['species'] as String,
        tagNumber: j['tag_number'] as String?,
        eventType: gameEventTypeFromString(j['event_type'] as String?),
        eventDate: j['event_date'] as String,
        weightKg: (j['weight_kg'] as num?)?.toDouble(),
        sireTag: j['sire_tag'] as String?,
        damTag: j['dam_tag'] as String?,
        camp: j['camp'] as String?,
        notes: j['notes'] as String?,
        createdAt: DateTime.parse(j['created_at'] as String? ?? DateTime.now().toIso8601String()),
      );

  Map<String, dynamic> toInsert() => {
        'species': species,
        'tag_number': tagNumber,
        'event_type': eventType.name,
        'event_date': eventDate,
        'weight_kg': weightKg,
        'sire_tag': sireTag,
        'dam_tag': damTag,
        'camp': camp,
        'notes': notes,
      };
}

/// The Dept. of Agriculture "Registration of Land for the Keeping of
/// Buffalo" -- unlike the Hunting module's P3 exemption certificates, this
/// registration doesn't expire, so it's just reference data. One per farm
/// (each property registered to keep buffalo has its own registration
/// number), not per species.
class BuffaloRegistration {
  BuffaloRegistration({
    required this.farmId,
    this.registrationNumber,
    this.holderName,
    this.farmDescription,
    this.applicationDate,
    this.certifiedDate,
    this.spifStatus,
    this.fmdStatus,
    this.corridorDiseaseStatus,
  });
  final String farmId;
  final String? registrationNumber;
  final String? holderName;
  final String? farmDescription;
  final String? applicationDate;
  final String? certifiedDate;
  final String? spifStatus;
  final String? fmdStatus;
  final String? corridorDiseaseStatus;

  factory BuffaloRegistration.fromJson(Map<String, dynamic> j) => BuffaloRegistration(
        farmId: j['farm_id'] as String,
        registrationNumber: j['registration_number'] as String?,
        holderName: j['holder_name'] as String?,
        farmDescription: j['farm_description'] as String?,
        applicationDate: j['application_date'] as String?,
        certifiedDate: j['certified_date'] as String?,
        spifStatus: j['spif_status'] as String?,
        fmdStatus: j['fmd_status'] as String?,
        corridorDiseaseStatus: j['corridor_disease_status'] as String?,
      );

  Map<String, dynamic> toUpsert() => {
        'farm_id': farmId,
        'registration_number': registrationNumber,
        'holder_name': holderName,
        'farm_description': farmDescription,
        'application_date': applicationDate,
        'certified_date': certifiedDate,
        'spif_status': spifStatus,
        'fmd_status': fmdStatus,
        'corridor_disease_status': corridorDiseaseStatus,
      };
}

/// The most recent camp-carrying event (birth/purchase/camp move) for
/// `tag`, or null if the animal's camp was never recorded.
String? currentCampFor(String tag, Iterable<GameEvent> events) {
  final campEvents = events.where((e) => e.tagNumber == tag && gameEventCarriesCamp(e.eventType) && (e.camp ?? '').isNotEmpty).toList()
    ..sort((a, b) {
      final byDate = a.eventDate.compareTo(b.eventDate);
      return byDate != 0 ? byDate : a.createdAt.compareTo(b.createdAt);
    });
  return campEvents.isEmpty ? null : campEvents.last.camp;
}

/// An animal in the herd register (Bloodline > Herd): on the farm -- ours
/// or kept here for someone else -- or an ancestor known only from the
/// pedigrees. Its parents by tag, so the family tree walks back past
/// animals never born here.
class GameAnimal {
  GameAnimal({
    this.id,
    required this.species,
    required this.tag,
    this.name,
    this.sex,
    this.born,
    this.owner,
    this.onFarm = true,
    this.status = 'alive',
    this.sire,
    this.dam,
    this.horns,
    this.microchip,
    this.notes,
    this.camp,
    this.subspecies,
    this.bloodline,
    this.sci,
    this.measured,
    this.inCalfTo,
    this.source,
    this.dna,
    this.photo,
    this.focusX,
    this.focusY,
    this.bossL,
    this.bossR,
    this.hasBossColumns = false,
  });
  final String? id;
  final String species;
  final String tag;

  /// The bosses' size (e.g. 7 2/8"), as on the latest measurement.
  final String? bossL;
  final String? bossR;

  /// The register has the boss columns (game_measurements.sql run): they're
  /// sent even when empty (to clear one).
  final bool hasBossColumns;

  /// "7 2/8\" / 7\"" (L / R), or null when neither is known.
  String? get bosses => (bossL ?? '').isEmpty && (bossR ?? '').isEmpty ? null : '${(bossL ?? '').isEmpty ? '?' : bossL} / ${(bossR ?? '').isEmpty ? '?' : bossR}';
  final String? name;

  /// 'F', 'M', or null (not known yet).
  final String? sex;

  /// A year ("2019") or a date (yyyy-MM-dd).
  final String? born;

  /// Whose it is: 'Nanini', or whoever owns an animal kept here.
  final String? owner;

  /// False: an ancestor from the pedigrees, never on the farm.
  final bool onFarm;

  /// 'alive', 'dead' or 'sold'.
  final String status;
  final String? sire;
  final String? dam;
  final String? horns;
  final String? microchip;
  final String? notes;
  final String? camp;

  /// 'African', 'East African' or a cross.
  final String? subspecies;
  final String? bloodline;

  /// "75.75 (61.75 + 7 + 7)": tip to tip + boss L + boss R.
  final String? sci;

  /// When the horns were last measured (yyyy-MM-dd).
  final String? measured;
  final String? inCalfTo;

  /// Where it came from (auction, lot) or "Bred on farm".
  final String? source;
  final String? dna;

  /// Its photo in the game-photos storage bucket.
  final String? photo;

  /// Where the head is on [photo] (-1 left/top .. 1 right/bottom); photos are
  /// cropped around it. Null: the upper middle, where head and horns usually are.
  final double? focusX;
  final double? focusY;

  /// The photo's crop centre (x, y), each -1..1.
  (double, double) get focus => (focusX ?? 0, focusY ?? -0.25);

  /// Not pure African (East African or a cross): outside the African breeding plan.
  bool get notAfrican => (subspecies ?? '').isNotEmpty && subspecies != 'African';

  bool get isAlive => status == 'alive';

  /// "Kyle × R65", "Kyle × ?", or null when neither parent is known.
  String? get parents => (sire ?? '').isEmpty && (dam ?? '').isEmpty ? null : '${(sire ?? '').isEmpty ? '?' : sire} × ${(dam ?? '').isEmpty ? '?' : dam}';

  /// The number on its ear tag: its reference without the birth year (TT16-16 -> TT16).
  String get earTag => earTagOf(tag);

  /// The tag, with the name when it's not the same: "Eben", "SPO20".
  String get label => (name ?? '').isEmpty || name == tag ? tag : '$tag ($name)';

  factory GameAnimal.fromJson(Map<String, dynamic> j) => GameAnimal(
        id: j['id'] as String?,
        species: j['species'] as String? ?? 'Buffalo',
        tag: j['tag'] as String,
        name: j['name'] as String?,
        sex: j['sex'] as String?,
        born: j['born'] as String?,
        owner: j['owner'] as String?,
        onFarm: j['on_farm'] as bool? ?? true,
        status: j['status'] as String? ?? 'alive',
        sire: j['sire'] as String?,
        dam: j['dam'] as String?,
        horns: j['horns'] as String?,
        microchip: j['microchip'] as String?,
        notes: j['notes'] as String?,
        camp: j['camp'] as String?,
        subspecies: j['subspecies'] as String?,
        bloodline: j['bloodline'] as String?,
        sci: j['sci'] as String?,
        measured: j['measured'] as String?,
        inCalfTo: j['in_calf_to'] as String?,
        source: j['source'] as String?,
        dna: j['dna'] as String?,
        photo: j['photo'] as String?,
        focusX: (j['photo_focus_x'] as num?)?.toDouble(),
        focusY: (j['photo_focus_y'] as num?)?.toDouble(),
        bossL: j['boss_l'] as String?,
        bossR: j['boss_r'] as String?,
        hasBossColumns: j.containsKey('boss_l'),
      );

  Map<String, dynamic> toUpsert() => {
        'species': species,
        'tag': tag,
        'name': name,
        'sex': sex,
        'born': born,
        'owner': owner,
        'on_farm': onFarm,
        'status': status,
        'sire': sire,
        'dam': dam,
        'horns': horns,
        'microchip': microchip,
        'notes': notes,
        'camp': camp,
        'subspecies': subspecies,
        'bloodline': bloodline,
        'sci': sci,
        'measured': measured,
        'in_calf_to': inCalfTo,
        'source': source,
        'dna': dna,
        // Never the photo: it's set and removed on its own (usePhoto,
        // removePhoto) -- saving the animal's details must not clear it.
        // Only once the register has them (else saving would fail).
        if (hasBossColumns || bossL != null) 'boss_l': bossL,
        if (hasBossColumns || bossR != null) 'boss_r': bossR,
      };
}

/// Inches as typed in the field: 30 4/8, 30-4/8, 30 4/8", 30.5 or 30,5.
/// Null when it isn't a number.
double? parseInches(String? s) {
  final t = (s ?? '').replaceAll('"', '').replaceAll("''", '').trim();
  if (t.isEmpty) return null;
  final m = RegExp(r'^(\d+(?:[.,]\d+)?)?(?:[\s-]*(\d+)/(\d+))?$').firstMatch(t);
  if (m == null || (m.group(1) == null && m.group(2) == null)) return null;
  final whole = m.group(1) == null ? 0.0 : double.parse(m.group(1)!.replaceAll(',', '.'));
  final den = m.group(3) == null ? 0 : int.parse(m.group(3)!);
  if (m.group(2) != null && den == 0) return null;
  return whole + (m.group(2) == null ? 0 : int.parse(m.group(2)!) / den);
}

/// Inches the way the register writes them, to the nearest eighth: 30 4/8".
String fmtInches(double v) {
  final e = (v * 8).round();
  final whole = e ~/ 8, rest = e % 8;
  return rest == 0 ? '$whole"' : '$whole $rest/8"';
}

/// A plain number for the SCI line: 75.75, 7.
String _plain(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(3).replaceFirst(RegExp(r'0+$'), '');

/// One horn measurement of an animal (game_measurements.sql), in inches.
class GameMeasurement {
  GameMeasurement({
    this.id,
    required this.species,
    required this.tag,
    required this.date,
    this.rw,
    this.tipTip,
    this.innerTipTip,
    this.bossL,
    this.bossR,
    this.sci,
    this.notes,
  });
  final String? id;
  final String species;
  final String tag;

  /// yyyy-MM-dd.
  final String date;
  final double? rw;
  final double? tipTip;
  final double? innerTipTip;
  final double? bossL;
  final double? bossR;
  final double? sci;
  final String? notes;

  /// SCI as typed; when left open, Tip-Tip + Boss L + Boss R (the register's
  /// "75.75 (61.75 + 7 + 7)").
  static double? sciOf({double? sci, double? tipTip, double? bossL, double? bossR}) =>
      sci ?? (tipTip != null && bossL != null && bossR != null ? tipTip + bossL + bossR : null);

  /// The register's SCI text: "75.75 (61.75 + 7 + 7)", or just "75.75".
  String? get sciText {
    if (sci == null) return null;
    final parts = tipTip != null && bossL != null && bossR != null && (tipTip! + bossL! + bossR! - sci!).abs() < 0.01;
    return parts ? '${_plain(sci!)} (${_plain(tipTip!)} + ${_plain(bossL!)} + ${_plain(bossR!)})' : _plain(sci!);
  }

  /// The measurements, by name, that were taken.
  List<(String, double)> get values => [
        if (rw != null) ('RW', rw!),
        if (tipTip != null) ('Tip-Tip', tipTip!),
        if (innerTipTip != null) ('Inner Tip-Tip', innerTipTip!),
        if (bossL != null) ('Boss L', bossL!),
        if (bossR != null) ('Boss R', bossR!),
        if (sci != null) ('SCI', sci!),
      ];

  factory GameMeasurement.fromJson(Map<String, dynamic> j) {
    double? n(String k) => (j[k] as num?)?.toDouble();
    return GameMeasurement(
      id: j['id'] as String?,
      species: j['species'] as String? ?? 'Buffalo',
      tag: j['tag'] as String,
      date: j['measured_on'] as String,
      rw: n('rw'),
      tipTip: n('tip_tip'),
      innerTipTip: n('inner_tip_tip'),
      bossL: n('boss_l'),
      bossR: n('boss_r'),
      sci: n('sci'),
      notes: j['notes'] as String?,
    );
  }

  Map<String, dynamic> toInsert() => {
        'species': species,
        'tag': tag,
        'measured_on': date,
        'rw': rw,
        'tip_tip': tipTip,
        'inner_tip_tip': innerTipTip,
        'boss_l': bossL,
        'boss_r': bossR,
        'sci': sci,
        'notes': notes,
      };

  /// What the herd register shows after this measurement: Spread (RW),
  /// SCI, the bosses and Last measured -- only what was measured.
  Map<String, dynamic> registerChanges() => {
        'measured': date,
        if (rw != null) 'horns': fmtInches(rw!),
        if (sciText != null) 'sci': sciText,
        if (bossL != null) 'boss_l': fmtInches(bossL!),
        if (bossR != null) 'boss_r': fmtInches(bossR!),
      };
}

/// Mating guide: a cow and bull, the calf's inbreeding (Wright's F, %) and
/// whether that mating is best, acceptable or to be avoided.
class GameMating {
  GameMating({required this.cowTag, required this.bullTag, required this.calfInbreeding, required this.advice, this.shared, this.note});
  final String cowTag;
  final String bullTag;
  final double calfInbreeding;

  /// 'best', 'acceptable' or 'avoid'.
  final String advice;

  /// Ancestors the cow and bull share.
  final String? shared;
  final String? note;

  factory GameMating.fromJson(Map<String, dynamic> j) => GameMating(
        cowTag: j['cow_tag'] as String,
        bullTag: j['bull_tag'] as String,
        calfInbreeding: (j['calf_inbreeding'] as num).toDouble(),
        advice: j['advice'] as String,
        shared: j['shared'] as String?,
        note: j['note'] as String?,
      );
}

/// Each tag's parents (sire, dam): the herd register's, with a logged birth
/// winning where both have them.
Map<String, (String?, String?)> parentsByTag(Iterable<GameAnimal> animals, Iterable<GameEvent> events) => {
      for (final a in animals) a.tag: (a.sire, a.dam),
      for (final e in events)
        if (e.eventType == GameEventType.birth && (e.tagNumber ?? '').isNotEmpty && ((e.sireTag ?? '').isNotEmpty || (e.damTag ?? '').isNotEmpty))
          e.tagNumber!: (e.sireTag, e.damTag),
    };

/// When an animal was born and its age on [today], as the herd lists it:
/// "30/01/15 (11Y8M)"; a year only: "2019 (7Y)"; null when not known.
String? bornWithAge(String? born, DateTime today) {
  if ((born ?? '').isEmpty) return null;
  final d = born!.length == 10 ? DateTime.tryParse(born) : null;
  if (d == null) {
    final y = int.tryParse(born);
    return y == null ? born : '$born (${today.year - y < 0 ? 0 : today.year - y}Y)';
  }
  var months = (today.year - d.year) * 12 + today.month - d.month - (today.day < d.day ? 1 : 0);
  if (months < 0) months = 0;
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)}/${two(d.year % 100)} (${months ~/ 12}Y${months % 12}M)';
}

/// [cow]'s calves, oldest first: the register's animals with her as dam,
/// and births logged in the app that aren't in the register yet.
List<GameAnimal> calvesOf(GameAnimal cow, Iterable<GameAnimal> animals, Iterable<GameEvent> events) {
  final calves = [for (final a in animals) if (a.dam == cow.tag && a.tag != cow.tag) a];
  final known = {for (final c in calves) c.tag};
  for (final e in events) {
    final tag = e.tagNumber ?? '';
    if (e.eventType != GameEventType.birth || e.damTag != cow.tag || tag.isEmpty || known.contains(tag)) continue;
    known.add(tag);
    calves.add(GameAnimal(species: cow.species, tag: tag, born: e.eventDate, owner: cow.owner, sire: e.sireTag, dam: cow.tag, camp: e.camp, notes: e.notes));
  }
  // A year ("2019") sorts before that year's dates; unknown last.
  return calves..sort((x, y) => (x.born ?? '9999').compareTo(y.born ?? '9999'));
}

/// Inbreeding from the pedigrees (Wright): a calf's inbreeding is the
/// kinship of its sire and dam, traced through every shared ancestor.
/// Unknown parents count as unrelated (so the true figure can only be
/// higher). [parents]: tag -> (sire, dam).
class Pedigree {
  Pedigree(this.parents);
  final Map<String, (String?, String?)> parents;
  final _ancestors = <String, Set<String>>{};
  final _kinship = <String, double>{};

  (String?, String?) _of(String tag) {
    final (s, d) = parents[tag] ?? (null, null);
    return ((s ?? '').isEmpty ? null : s, (d ?? '').isEmpty ? null : d);
  }

  /// Every ancestor of [tag].
  Set<String> ancestors(String tag) => _ancestors[tag] ??= () {
        final out = <String>{};
        final todo = [tag];
        while (todo.isNotEmpty) {
          final (s, d) = _of(todo.removeLast());
          for (final p in [s, d]) {
            if (p != null && out.add(p)) todo.add(p);
          }
        }
        return out;
      }();

  /// The kinship of [a] and [b]: the inbreeding of a calf of theirs.
  double kinship(String? a, String? b, [int depth = 0]) {
    if (a == null || b == null || depth > 40) return 0;
    if (a == b) {
      final (s, d) = _of(a);
      return 0.5 * (1 + kinship(s, d, depth + 1));
    }
    // Follow back the one that isn't an ancestor of the other.
    if (ancestors(b).contains(a)) (a, b) = (b, a);
    final key = '$a|$b';
    final known = _kinship[key];
    if (known != null) return known;
    final (s, d) = _of(a);
    return _kinship[key] = 0.5 * (kinship(s, b, depth + 1) + kinship(d, b, depth + 1));
  }

  /// [tag]'s own inbreeding (its sire and dam's kinship).
  double inbreeding(String tag) {
    final (s, d) = _of(tag);
    return kinship(s, d);
  }

  /// The ancestors [a] and [b] share (or one of them, if it's behind the
  /// other) -- the nearest ones only, not those behind them.
  List<String> shared(String a, String b) {
    final common = ({a, ...ancestors(a)}).intersection({b, ...ancestors(b)});
    return [for (final c in common) if (!common.any((o) => o != c && ancestors(o).contains(c))) c]..sort();
  }
}
