import '../features/employees/employees_models.dart';
import 'pay_ref.dart';
/// The pick-lists the capture app works from offline, refreshed from the
/// hub on every Wi-Fi sync.
class RefItem {
  const RefItem(this.id, this.name, {this.farmId, this.unit, this.lastReading, this.lastReadingAt});
  final String id;
  final String name;
  final String? farmId;

  /// Vehicles only: 'hours' or 'km'.
  final String? unit;

  /// Vehicles only: the latest meter reading written down, and when.
  final String? lastReading;
  final DateTime? lastReadingAt;

  factory RefItem.fromJson(Map<String, dynamic> j) => RefItem(
        j['id'] as String,
        j['name'] as String,
        farmId: j['farm_id'] as String?,
        unit: j['unit'] as String?,
        lastReading: j['last_reading'] as String?,
        lastReadingAt: DateTime.tryParse(j['last_reading_at'] as String? ?? ''),
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'farm_id': farmId,
        'unit': unit,
        if (lastReading != null) 'last_reading': lastReading,
        if (lastReadingAt != null) 'last_reading_at': lastReadingAt!.toUtc().toIso8601String(),
      };
}

class RefPerson {
  const RefPerson({
    required this.id,
    required String name,
    this.farmId,
    this.groupId,
    this.fullNames,
    this.surname,
    this.hasId = false,
    this.idOrPassport,
    this.paymentMethod,
    this.bankName,
    this.bankAccountNo,
    this.phoneNumber,
  }) : knownName = name;
  final String id;

  /// The name everyone knows them by (as typed in Employees > List).
  final String knownName;

  /// Name and surname, shown everywhere -- several workers share a name.
  String get name => nameWithSurname(knownName, surname);
  final String? farmId;
  final String? groupId;

  /// Names as on the ID, and whether the office has an ID/passport number.
  final String? fullNames;
  final String? surname;
  final bool hasId;

  /// The number itself -- only sent to phones with the Employee details task.
  final String? idOrPassport;

  /// How they're paid ('cash', 'bank', 'atm') and the details for it -- like
  /// the ID number, only on phones with the Employee details task.
  final String? paymentMethod;
  final String? bankName;
  final String? bankAccountNo;
  final String? phoneNumber;

  factory RefPerson.fromJson(Map<String, dynamic> j) => RefPerson(
        id: j['id'] as String,
        name: j['name'] as String,
        farmId: j['farm_id'] as String?,
        groupId: j['group_id'] as String?,
        fullNames: j['full_names'] as String?,
        surname: j['surname'] as String?,
        hasId: j['has_id'] == true,
        idOrPassport: j['id_or_passport'] as String?,
        paymentMethod: j['payment_method'] as String?,
        bankName: j['bank_name'] as String?,
        bankAccountNo: j['bank_account_no'] as String?,
        phoneNumber: j['phone_number'] as String?,
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'name': knownName,
        'farm_id': farmId,
        'group_id': groupId,
        'full_names': fullNames,
        'surname': surname,
        'has_id': hasId,
        'id_or_passport': idOrPassport,
        'payment_method': ?paymentMethod,
        'bank_name': ?bankName,
        'bank_account_no': ?bankAccountNo,
        'phone_number': ?phoneNumber,
      };
}

class RefShopItem {
  const RefShopItem({required this.id, required this.name, this.farmId, required this.price, required this.stock});
  final String id;
  final String name;
  final String? farmId;
  final double price;
  final double stock;

  factory RefShopItem.fromJson(Map<String, dynamic> j) => RefShopItem(
        id: j['id'] as String,
        name: j['name'] as String,
        farmId: j['farm_id'] as String?,
        price: (j['price'] as num).toDouble(),
        stock: (j['stock'] as num).toDouble(),
      );
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'farm_id': farmId, 'price': price, 'stock': stock};
}

/// Someone a group on another farm clocked as "worked on other farm": the
/// farm they went to should clock them there.
class RefMove {
  const RefMove({required this.employeeId, required this.employeeName, required this.farmId, required this.fromFarm, required this.date});
  final String employeeId;
  final String employeeName;
  final String? farmId;
  final String fromFarm;
  final String date;

  factory RefMove.fromJson(Map<String, dynamic> j) => RefMove(
        employeeId: j['employee_id'] as String,
        employeeName: j['employee_name'] as String? ?? '',
        farmId: j['farm_id'] as String?,
        fromFarm: farmDisplayName(j['from_farm_name'] as String? ?? ''),
        date: j['date'] as String? ?? '',
      );
  Map<String, dynamic> toJson() =>
      {'employee_id': employeeId, 'employee_name': employeeName, 'farm_id': farmId, 'from_farm_name': fromFarm, 'date': date};
}

/// Production: a field, block or nethouse, with what is planted in it now.
class RefBlock {
  const RefBlock({required this.id, required this.name, this.farmId, this.kind = 'field', this.areaHa, this.crop, this.plantingId});
  final String id;
  final String name;
  final String? farmId;
  final String kind;
  final double? areaHa;
  final String? crop;
  final String? plantingId;

  factory RefBlock.fromJson(Map<String, dynamic> j) => RefBlock(
        id: j['id'] as String,
        name: j['name'] as String? ?? '',
        farmId: j['farm_id'] as String?,
        kind: j['kind'] as String? ?? 'field',
        areaHa: (j['area_ha'] as num?)?.toDouble(),
        crop: j['crop'] as String?,
        plantingId: j['planting_id'] as String?,
      );
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'farm_id': farmId, 'kind': kind, 'area_ha': areaHa, 'crop': crop, 'planting_id': plantingId};
}

/// Production: a chemical or fertilizer ('chemical' / 'fertilizer'), in L or kg.
class RefAgroProduct {
  const RefAgroProduct({required this.id, required this.name, required this.kind, this.unit = 'L'});
  final String id;
  final String name;
  final String kind;
  final String unit;

  factory RefAgroProduct.fromJson(Map<String, dynamic> j) =>
      RefAgroProduct(id: j['id'] as String, name: j['name'] as String? ?? '', kind: j['kind'] as String? ?? 'chemical', unit: j['unit'] as String? ?? 'L');
  Map<String, dynamic> toJson() => {'id': id, 'name': name, 'kind': kind, 'unit': unit};
}

/// Production: an open instruction to spray / put fertilizer on (the hub
/// wrote it), to mark completed with the amounts used.
class RefInstruction {
  const RefInstruction({
    required this.id,
    required this.kind,
    required this.blockId,
    required this.plannedOn,
    this.plantingId,
    this.target,
    this.method,
    this.equipment,
    this.waterL,
    this.recommendedBy,
    this.operatorId,
    this.operatorName,
    this.notes,
    this.products = const [],
  });
  final String id;

  /// 'spray' or 'fertilizer'.
  final String kind;
  final String blockId;
  final String plannedOn;
  final String? plantingId;
  final String? target;
  final String? method;
  final String? equipment;
  final double? waterL;
  final String? recommendedBy;
  final String? operatorId;
  final String? operatorName;
  final String? notes;

  /// (product id, quantity for the whole block).
  final List<(String, double)> products;

  factory RefInstruction.fromJson(Map<String, dynamic> j) => RefInstruction(
        id: j['id'] as String,
        kind: j['kind'] as String? ?? 'spray',
        blockId: j['block_id'] as String,
        plannedOn: j['planned_on'] as String? ?? '',
        plantingId: j['planting_id'] as String?,
        target: j['target'] as String?,
        method: j['method'] as String?,
        equipment: j['equipment'] as String?,
        waterL: (j['water_l'] as num?)?.toDouble(),
        recommendedBy: j['recommended_by'] as String?,
        operatorId: j['operator_id'] as String?,
        operatorName: j['operator_name'] as String?,
        notes: j['notes'] as String?,
        products: [
          for (final l in (j['products'] as List?) ?? const [])
            if (l is Map && l['product_id'] is String && l['quantity'] is num) (l['product_id'] as String, (l['quantity'] as num).toDouble()),
        ],
      );
  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind,
        'block_id': blockId,
        'planned_on': plannedOn,
        'planting_id': plantingId,
        'target': target,
        'method': method,
        'equipment': equipment,
        'water_l': waterL,
        'recommended_by': recommendedBy,
        'operator_id': operatorId,
        'operator_name': operatorName,
        'notes': notes,
        'products': [for (final (id, q) in products) {'product_id': id, 'quantity': q}],
      };
}

class RefData {
  RefData({
    required this.farms,
    required this.people,
    required this.groups,
    required this.tanks,
    required this.vehicles,
    required this.activities,
    required this.shopItems,
    this.suppliers = const [],
    this.payJson,
    this.moved = const [],
    this.clocked = const {},
    this.clockedFarms = const {},
    this.payEnds = const {},
    this.farmPayEnds = const {},
    this.calendarHours = const {},
    this.unpaidFrom = const {},
    this.pickerTags = const [],
    this.members = const [],
    this.blocks = const [],
    this.agroProducts = const [],
    this.instructions = const [],
  });
  factory RefData.empty() => RefData(farms: [], people: [], groups: [], tanks: [], vehicles: [], activities: [], shopItems: []);

  final List<RefItem> farms;
  final List<RefPerson> people;
  final List<RefItem> groups;
  final List<RefItem> tanks;
  final List<RefItem> vehicles;
  final List<RefItem> activities;
  final List<RefShopItem> shopItems;

  /// The Suppliers task: the suppliers to pick from (only on phones that have it).
  final List<RefItem> suppliers;

  /// The Spray & fertilizer task: the fields / blocks / nethouses and the
  /// chemicals and fertilizers (only on phones that have it).
  final List<RefBlock> blocks;
  final List<RefAgroProduct> agroProducts;
  final List<RefInstruction> instructions;

  /// Members of Nanini 121 CC: names only -- on every farm's "Who filled the
  /// diesel?" list. Never in [people] (hours, pay, tuck shop).
  final List<RefPerson> members;

  /// [people] plus the members, listed on [farmId] (every farm's list).
  List<RefPerson> peopleWithMembers(String? farmId) => [
        ...people,
        for (final m in members) RefPerson(id: m.id, name: m.knownName, surname: m.surname, farmId: farmId),
      ];

  /// People sent to work on another farm in the last days (see [RefMove]).
  final List<RefMove> moved;

  /// Hours the office already has (or are on their way) per worker per day,
  /// for the last weeks: "employeeId|yyyy-MM-dd" -> hours.
  final Map<String, double> clocked;

  /// The farm(s) that clocked those hours ("Limpopodraai"), same keys.
  final Map<String, String> clockedFarms;

  /// The Hours calendar (docs/sql/hours_calendar_phone.sql): each worker's
  /// last day on a payslip, each farm's last pay run, and the hours in per
  /// worker, day and farm ("employeeId|yyyy-MM-dd|farmId" -> hours) for the
  /// last weeks.
  final Map<String, String> payEnds;
  final Map<String, String> farmPayEnds;
  final Map<String, double> calendarHours;

  /// Each worker's first day with hours not paid yet (after their last
  /// payslip): REMOVE EMPLOYEE only once all is paid.
  final Map<String, String> unpaidFrom;

  /// The pickers' tags given out now (docs/sql/pickers_kg.sql): Hours > PICKERS.
  final List<RefPickerTag> pickerTags;

  /// Pay data for the Payslips task (only sent to phones that have it).
  final Map<String, dynamic>? payJson;
  late final PayRef? pay = payJson == null ? null : PayRef.fromJson(_withSurnames(payJson!));

  /// The pay lists' employees with their surnames from [people], so the
  /// Payslips task shows name and surname too.
  Map<String, dynamic> _withSurnames(Map<String, dynamic> j) {
    final surnames = {for (final p in people) p.id: p.surname};
    return {
      ...j,
      'employees': [
        for (final e in (j['employees'] as List?) ?? const [])
          if (e is Map) {...e.cast<String, dynamic>(), 'surname': e['surname'] ?? surnames[e['id']]} else e,
      ],
    };
  }

  bool get isEmpty => farms.isEmpty && people.isEmpty && tanks.isEmpty;

  /// Farms with a tuck shop, same rule as the hub's Tuck Shop app.
  List<RefItem> get shopFarms => farms.where((f) => f.name.contains('Limpopodraai') || f.name.contains('Haaskraal')).toList();

  factory RefData.fromJson(Map<String, dynamic> j) {
    List<T> list<T>(String key, T Function(Map<String, dynamic>) f) =>
        ((j[key] as List?) ?? const []).map((e) => f((e as Map).cast<String, dynamic>())).toList();
    return RefData(
      farms: list('farms', (f) => RefItem.fromJson({...f, 'name': farmDisplayName(f['name'] as String)})),
      people: list('people', RefPerson.fromJson),
      members: list('members', RefPerson.fromJson),
      groups: list('groups', RefItem.fromJson),
      tanks: list('tanks', RefItem.fromJson),
      vehicles: list('vehicles', RefItem.fromJson),
      activities: list('activities', RefItem.fromJson),
      shopItems: list('shop_items', RefShopItem.fromJson),
      suppliers: list('suppliers', RefItem.fromJson),
      blocks: [for (final b in ((j['production'] as Map?)?['blocks'] as List?) ?? const []) RefBlock.fromJson((b as Map).cast<String, dynamic>())],
      agroProducts: [for (final b in ((j['production'] as Map?)?['products'] as List?) ?? const []) RefAgroProduct.fromJson((b as Map).cast<String, dynamic>())],
      instructions: [for (final b in ((j['production'] as Map?)?['instructions'] as List?) ?? const []) RefInstruction.fromJson((b as Map).cast<String, dynamic>())],
      payJson: (j['pay'] as Map?)?.cast<String, dynamic>(),
      moved: list('moved', RefMove.fromJson),
      clocked: {
        for (final c in (j['clocked'] as List?) ?? const [])
          if (c is Map) '${c['employee_id']}|${c['date']}': (c['hours'] as num?)?.toDouble() ?? 0,
      },
      clockedFarms: {
        for (final c in (j['clocked'] as List?) ?? const [])
          if (c is Map && c['farms'] is String && (c['farms'] as String).isNotEmpty) '${c['employee_id']}|${c['date']}': c['farms'] as String,
      },
      payEnds: {
        for (final c in ((j['hours_calendar'] as Map?)?['paid'] as List?) ?? const [])
          if (c is Map && c['employee_id'] != null && c['date'] != null) '${c['employee_id']}': '${c['date']}'.substring(0, 10),
      },
      farmPayEnds: {
        for (final c in ((j['hours_calendar'] as Map?)?['farm_paid'] as List?) ?? const [])
          if (c is Map && c['farm_id'] != null && c['date'] != null) '${c['farm_id']}': '${c['date']}'.substring(0, 10),
      },
      calendarHours: {
        for (final c in ((j['hours_calendar'] as Map?)?['hours'] as List?) ?? const [])
          if (c is Map && c['employee_id'] != null && c['date'] != null)
            '${c['employee_id']}|${'${c['date']}'.substring(0, 10)}|${c['farm_id'] ?? ''}': (c['hours'] as num?)?.toDouble() ?? 0,
      },
      unpaidFrom: {
        for (final c in ((j['hours_calendar'] as Map?)?['unpaid'] as List?) ?? const [])
          if (c is Map && c['employee_id'] != null && c['from'] != null) '${c['employee_id']}': '${c['from']}'.substring(0, 10),
      },
      pickerTags: [
        for (final c in (j['picker_tags'] as List?) ?? const [])
          if (c is Map && c['tag_no'] != null && c['employee_id'] != null) RefPickerTag.fromJson(c.cast<String, dynamic>()),
      ],
    );
  }

  Map<String, dynamic> toJson() => {
        'farms': farms.map((e) => e.toJson()).toList(),
        'people': people.map((e) => e.toJson()).toList(),
        'members': members.map((e) => e.toJson()).toList(),
        'groups': groups.map((e) => e.toJson()).toList(),
        'tanks': tanks.map((e) => e.toJson()).toList(),
        'vehicles': vehicles.map((e) => e.toJson()).toList(),
        'activities': activities.map((e) => e.toJson()).toList(),
        'shop_items': shopItems.map((e) => e.toJson()).toList(),
        'suppliers': suppliers.map((e) => e.toJson()).toList(),
        if (blocks.isNotEmpty || agroProducts.isNotEmpty)
          'production': {
            'blocks': blocks.map((e) => e.toJson()).toList(),
            'products': agroProducts.map((e) => e.toJson()).toList(),
            'instructions': instructions.map((e) => e.toJson()).toList(),
          },
        'moved': moved.map((e) => e.toJson()).toList(),
        'clocked': [
          for (final e in clocked.entries)
            {'employee_id': e.key.split('|').first, 'date': e.key.split('|').last, 'hours': e.value, 'farms': ?clockedFarms[e.key]},
        ],
        'pay': ?payJson,
        'hours_calendar': {
          'paid': [for (final e in payEnds.entries) {'employee_id': e.key, 'date': e.value}],
          'farm_paid': [for (final e in farmPayEnds.entries) {'farm_id': e.key, 'date': e.value}],
          'hours': [
            for (final e in calendarHours.entries)
              {'employee_id': e.key.split('|')[0], 'date': e.key.split('|')[1], 'farm_id': e.key.split('|')[2], 'hours': e.value},
          ],
          'unpaid': [for (final e in unpaidFrom.entries) {'employee_id': e.key, 'from': e.value}],
        },
        'picker_tags': pickerTags.map((e) => e.toJson()).toList(),
      };
}

/// A picker's tag (the number written on it) given out now.
class RefPickerTag {
  const RefPickerTag({required this.farmId, required this.tagNo, required this.employeeId, this.givenOn});
  final String farmId;
  final String tagNo;
  final String employeeId;
  final String? givenOn;

  factory RefPickerTag.fromJson(Map<String, dynamic> j) => RefPickerTag(
        farmId: '${j['farm_id'] ?? ''}',
        tagNo: '${j['tag_no']}',
        employeeId: '${j['employee_id']}',
        givenOn: j['given_on'] == null ? null : '${j['given_on']}'.substring(0, 10),
      );
  Map<String, dynamic> toJson() => {'farm_id': farmId, 'tag_no': tagNo, 'employee_id': employeeId, 'given_on': givenOn};
}
