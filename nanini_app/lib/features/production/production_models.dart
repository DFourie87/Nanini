import 'dart:math' as math;

import 'package:latlong2/latlong.dart';

import '../../core/formatters.dart';

/// A field, block or nethouse on a farm (Production), with its outline
/// drawn on the farm map.
class ProductionBlock {
  ProductionBlock({
    required this.id,
    required this.farmId,
    required this.name,
    this.kind = 'field',
    this.areaHa,
    this.boundary = const [],
    this.notes,
    this.active = true,
  });
  final String id;
  final String farmId;
  final String name;

  /// 'field', 'block' or 'nethouse'.
  final String kind;
  final double? areaHa;
  final List<LatLng> boundary;
  final String? notes;
  final bool active;

  static const kinds = ['field', 'block', 'nethouse'];
  static String kindLabel(String kind) => switch (kind) { 'block' => 'Block', 'nethouse' => 'Nethouse', _ => 'Field' };

  /// The area typed in, else the area of the outline drawn on the map.
  double? get area => areaHa ?? (boundary.length >= 3 ? polygonAreaHa(boundary) : null);

  factory ProductionBlock.fromJson(Map<String, dynamic> j) => ProductionBlock(
        id: j['id'] as String,
        farmId: j['farm_id'] as String,
        name: j['name'] as String? ?? '',
        kind: j['kind'] as String? ?? 'field',
        areaHa: (j['area_ha'] as num?)?.toDouble(),
        boundary: [
          for (final p in (j['boundary'] as List?) ?? const [])
            if (p is List && p.length >= 2) LatLng((p[0] as num).toDouble(), (p[1] as num).toDouble()),
        ],
        notes: j['notes'] as String?,
        active: j['active'] as bool? ?? true,
      );

  Map<String, dynamic> toRow() => {
        'farm_id': farmId,
        'name': name,
        'kind': kind,
        'area_ha': areaHa,
        'boundary': boundary.isEmpty ? null : [for (final p in boundary) [p.latitude, p.longitude]],
        'notes': notes,
        'active': active,
      };
}

/// The area of an outline on the map, in hectares (small areas: the earth
/// taken as flat around the outline's middle).
double polygonAreaHa(List<LatLng> pts) {
  if (pts.length < 3) return 0;
  const r = 6371008.8; // metres
  final lat0 = pts.map((p) => p.latitude).reduce((a, b) => a + b) / pts.length * math.pi / 180;
  final xy = [for (final p in pts) (p.longitude * math.pi / 180 * r * math.cos(lat0), p.latitude * math.pi / 180 * r)];
  var twice = 0.0;
  for (var i = 0; i < xy.length; i++) {
    final a = xy[i], b = xy[(i + 1) % xy.length];
    twice += a.$1 * b.$2 - b.$1 * a.$2;
  }
  return (twice.abs() / 2) / 10000;
}

/// The middle of an outline (for its label on the map).
LatLng? polygonCentre(List<LatLng> pts) {
  if (pts.isEmpty) return null;
  return LatLng(pts.map((p) => p.latitude).reduce((a, b) => a + b) / pts.length,
      pts.map((p) => p.longitude).reduce((a, b) => a + b) / pts.length);
}

/// Whether [p] is inside the outline [poly] (tapping a block on the map).
bool pointInPolygon(LatLng p, List<LatLng> poly) {
  if (poly.length < 3) return false;
  var inside = false;
  for (var i = 0, j = poly.length - 1; i < poly.length; j = i++) {
    final a = poly[i], b = poly[j];
    if ((a.latitude > p.latitude) != (b.latitude > p.latitude) &&
        p.longitude < (b.longitude - a.longitude) * (p.latitude - a.latitude) / (b.latitude - a.latitude) + a.longitude) {
      inside = !inside;
    }
  }
  return inside;
}

/// A crop in a block: planted, harvest started, harvest ended.
class Planting {
  Planting({
    required this.id,
    required this.blockId,
    required this.crop,
    this.variety,
    this.areaHa,
    this.plantedOn,
    this.harvestStart,
    this.harvestEnd,
    this.notes,
    this.seedSource,
    this.seedBatch,
  });
  final String id;
  final String blockId;
  final String crop;
  final String? variety;
  final double? areaHa;

  /// yyyy-MM-dd
  final String? plantedOn;
  final String? harvestStart;
  final String? harvestEnd;
  final String? notes;

  /// GLOBALG.A.P.: where the seed / plants came from, and their batch or
  /// certificate number.
  final String? seedSource;
  final String? seedBatch;

  String get label => [crop, if ((variety ?? '').trim().isNotEmpty) variety!.trim()].join(' ');

  /// 'planned' (no planting date yet), 'growing', 'harvesting' or 'done'.
  String get stage => harvestEnd != null
      ? 'done'
      : harvestStart != null
          ? 'harvesting'
          : plantedOn != null
              ? 'growing'
              : 'planned';

  static String stageLabel(String stage) =>
      switch (stage) { 'growing' => 'Growing', 'harvesting' => 'Harvesting', 'done' => 'Harvest ended', _ => 'Planned' };

  /// Days since planting (to [today], or to the end of the harvest).
  int? daysIn(DateTime today) {
    final p = parseDateStr(plantedOn);
    if (p == null) return null;
    final end = parseDateStr(harvestEnd) ?? today;
    return end.difference(p).inDays;
  }

  factory Planting.fromJson(Map<String, dynamic> j) => Planting(
        id: j['id'] as String,
        blockId: j['block_id'] as String,
        crop: j['crop'] as String? ?? '',
        variety: j['variety'] as String?,
        areaHa: (j['area_ha'] as num?)?.toDouble(),
        plantedOn: j['planted_on'] as String?,
        harvestStart: j['harvest_start'] as String?,
        harvestEnd: j['harvest_end'] as String?,
        notes: j['notes'] as String?,
        seedSource: j['seed_source'] as String?,
        seedBatch: j['seed_batch'] as String?,
      );

  Map<String, dynamic> toRow() => {
        'block_id': blockId,
        'crop': crop,
        'variety': variety,
        'area_ha': areaHa,
        'planted_on': plantedOn,
        'harvest_start': harvestStart,
        'harvest_end': harvestEnd,
        'notes': notes,
        'seed_source': seedSource,
        'seed_batch': seedBatch,
      };
}

/// The planting in [block] now: the latest one whose harvest hasn't ended,
/// else null.
Planting? currentPlanting(String blockId, List<Planting> plantings) {
  final open = plantings.where((p) => p.blockId == blockId && p.harvestEnd == null).toList()
    ..sort((a, b) => (b.plantedOn ?? '9999').compareTo(a.plantedOn ?? '9999'));
  return open.firstOrNull;
}

/// A chemical (plant protection product) or fertilizer.
class AgroProduct {
  AgroProduct({
    required this.id,
    required this.kind,
    required this.name,
    this.activeIngredient,
    this.registrationNo,
    this.manufacturer,
    this.manufacturerColumn = false,
    this.chemType,
    this.chemTypeColumn = false,
    this.globalGapAs,
    this.globalGapAsColumn = false,
    this.unit = 'L',
    this.phiDays,
    this.phiByCrop = const {},
    this.phiColumn = false,
    this.reiHours,
    this.nutrients,
    this.notes,
    this.active = true,
    this.crops,
    this.organic,
    this.nPct,
    this.pPct,
    this.kPct,
    this.elements = const {},
    this.supplier,
    this.price,
    this.priceDate,
    this.priceSource,
    this.priceManual = false,
    this.inShed = true,
    this.labelPath,
    this.labelName,
  });
  final String id;

  /// 'chemical' or 'fertilizer'.
  final String kind;
  final String name;
  final String? activeIngredient;

  /// Act 36 registration number (L-number / K-number / B-number).
  final String? registrationNo;

  /// 'L' or 'kg'.
  final String unit;

  /// Chemical: who makes it / holds the registration (e.g. Syngenta, Villa,
  /// Adama).
  final String? manufacturer;

  /// The database has the manufacturer column (docs/sql/
  /// production_manufacturer.sql run): it is saved even when emptied.
  final bool manufacturerColumn;

  /// Chemical: fungicide, insecticide, herbicide, foliar (fertilizer) or
  /// other ([kChemTypes]); null: not set yet. The chemical shed groups by it.
  final String? chemType;

  /// The database has the chem_type column (docs/sql/production_chem_type.sql
  /// run): it is saved even when emptied.
  final bool chemTypeColumn;

  /// A chemical sprayed in place of one on the buyer's guide (same active
  /// ingredient): the GLOBAL GAP spray report shows that one's id instead
  /// (Villa Prime -> Syngenta Sorba); the actual report shows this one.
  final String? globalGapAs;

  /// The database has the globalgap_as column
  /// (docs/sql/production_globalgap_as.sql run).
  final bool globalGapAsColumn;

  /// Its group in the chemical shed: [chemType], a chemical with elements
  /// and no type a foliar fertilizer, else null (not set).
  String? get shedGroup => chemType ?? (isFoliarFeed ? 'foliar' : null);

  /// Pre-harvest interval (withholding period), days -- for a crop not in
  /// [phiByCrop].
  final int? phiDays;

  /// The withholding period per crop, as on the label (e.g. Tomatoes 3,
  /// Potatoes 14).
  final Map<String, int> phiByCrop;

  /// The database has phi_by_crop (docs/sql/production_phi_by_crop.sql run):
  /// it is saved even when emptied.
  final bool phiColumn;

  /// The withholding period for [crop]: its own on the label (the longest
  /// when it matches more than one, e.g. Peppers: baby and green peppers),
  /// else [phiDays].
  int? phiFor(String? crop) {
    String norm(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z ]'), ' ').replaceAll(RegExp(r'\s+'), ' ').trim().replaceAll(RegExp(r'(es|s)$'), '');
    final c = norm(crop ?? '');
    if (c.isNotEmpty) {
      final hits = [
        for (final e in phiByCrop.entries)
          if (norm(e.key) case final k when k.isNotEmpty && (k.contains(c) || c.contains(k))) e.value,
      ];
      if (hits.isNotEmpty) return hits.reduce(math.max);
    }
    return phiDays;
  }

  /// "Tomatoes 3, Potatoes 14" (days).
  String get phiByCropText => [for (final e in phiByCrop.entries) '${e.key} ${e.value}'].join(', ');

  /// [phiByCropText] read back: "Tomatoes 3, Potatoes 14".
  static Map<String, int> parsePhiByCrop(String s) => {
        for (final part in s.split(RegExp(r'[,;\n]')))
          if (RegExp(r'^\s*(.*?\S)\s*:?\s+(\d+)\s*(days?)?\s*$', caseSensitive: false).firstMatch(part) case final m?) m.group(1)!: int.parse(m.group(2)!),
      };

  /// Re-entry interval, hours.
  final int? reiHours;

  /// Fertilizer: its nutrients, e.g. "N 28%" or "2:3:4 (30)".
  final String? nutrients;
  final String? notes;
  final bool active;

  /// The crops it is registered for (on the label) -- GLOBALG.A.P.'s list of
  /// approved products.
  final String? crops;

  /// Fertilizer: organic (true) or inorganic (false).
  final bool? organic;

  /// Fertilizer: N, P and K in kg per 100 of its unit (100 kg or 100 L).
  final double? nPct;
  final double? pPct;
  final double? kPct;

  /// Fertilizer: the other elements in it (Ca, Mg, S and the micro
  /// elements), each in kg per 100 of its unit, like N, P and K.
  final Map<String, double> elements;

  /// The supplier whose invoices it came from (docs/sql/production_invoice_items.sql).
  final String? supplier;

  /// Price per L / kg (excl. VAT): from the latest invoice it is on
  /// ([priceSource], [priceDate]), or typed in ([priceManual]).
  final double? price;
  final String? priceDate;
  final String? priceSource;
  final bool priceManual;

  /// Kept in the shed (stock and counts); false: goes straight onto the
  /// lands (Kalkor's gypsum, delivered in bulk).
  final bool inShed;

  /// A chemical that also feeds the plant (a foliar fertilizer, e.g. from
  /// Laeveld): sprayed and kept in the chemical shed, its elements count.
  bool get isFoliarFeed => isChemical && allElements.isNotEmpty;

  /// Its label (a PDF in the "agro-labels" storage bucket), uploaded on the
  /// hub; set apart from the rest (not in [toRow]), so saving the product
  /// never loses it.
  final String? labelPath;
  final String? labelName;
  bool get hasLabel => (labelPath ?? '').isNotEmpty;

  /// A fertilizer's bag size in kg, from its name ("MG SULPHATE 25KG
  /// Specialities" -> 25; the last size in it), or null: not in bags.
  double? get bagKg {
    if (kind != 'fertilizer' || unit.toLowerCase() != 'kg') return null;
    final m = RegExp(r'(\d+(?:[.,]\d+)?)\s*(KG|G)(?![A-Za-z])', caseSensitive: false).allMatches(name).lastOrNull;
    if (m == null) return null;
    final v = double.tryParse(m.group(1)!.replaceAll(',', '.'));
    if (v == null || v <= 0) return null;
    return m.group(2)!.toUpperCase() == 'G' ? v / 1000 : v;
  }

  /// The elements besides N, P and K, as on fertilizer labels.
  static const otherElements = ['Ca', 'Mg', 'S', 'Zn', 'B', 'Fe', 'Mn', 'Cu', 'Mo'];

  /// Every element in it, N, P and K first (kg per 100 of its unit).
  Map<String, double> get allElements => {
        if ((nPct ?? 0) > 0) 'N': nPct!,
        if ((pPct ?? 0) > 0) 'P': pPct!,
        if ((kPct ?? 0) > 0) 'K': kPct!,
        for (final e in otherElements)
          if ((elements[e] ?? 0) > 0) e: elements[e]!,
      };

  bool get isChemical => kind == 'chemical';

  factory AgroProduct.fromJson(Map<String, dynamic> j) => AgroProduct(
        id: j['id'] as String,
        kind: j['kind'] as String? ?? 'chemical',
        name: j['name'] as String? ?? '',
        activeIngredient: j['active_ingredient'] as String?,
        registrationNo: j['registration_no'] as String?,
        manufacturer: j['manufacturer'] as String?,
        manufacturerColumn: j.containsKey('manufacturer'),
        chemType: j['chem_type'] as String?,
        chemTypeColumn: j.containsKey('chem_type'),
        globalGapAs: j['globalgap_as'] as String?,
        globalGapAsColumn: j.containsKey('globalgap_as'),
        unit: j['unit'] as String? ?? 'L',
        phiDays: (j['phi_days'] as num?)?.toInt(),
        phiByCrop: {
          for (final e in ((j['phi_by_crop'] as Map?) ?? const {}).entries)
            if (e.value is num) e.key as String: (e.value as num).toInt(),
        },
        phiColumn: j.containsKey('phi_by_crop'),
        reiHours: (j['rei_hours'] as num?)?.toInt(),
        nutrients: j['nutrients'] as String?,
        notes: j['notes'] as String?,
        active: j['active'] as bool? ?? true,
        crops: j['crops'] as String?,
        organic: j['organic'] as bool?,
        nPct: (j['n_pct'] as num?)?.toDouble(),
        pPct: (j['p_pct'] as num?)?.toDouble(),
        kPct: (j['k_pct'] as num?)?.toDouble(),
        elements: {
          for (final e in ((j['elements'] as Map?) ?? const {}).entries)
            if (e.value is num) e.key as String: (e.value as num).toDouble(),
        },
        supplier: j['supplier'] as String?,
        price: (j['price'] as num?)?.toDouble(),
        priceDate: j['price_date'] as String?,
        priceSource: j['price_source'] as String?,
        priceManual: j['price_manual'] as bool? ?? false,
        inShed: j['in_shed'] as bool? ?? true,
        labelPath: j['label_path'] as String?,
        labelName: j['label_name'] as String?,
      );

  Map<String, dynamic> toRow() => {
        'kind': kind,
        'name': name,
        'active_ingredient': activeIngredient,
        'registration_no': registrationNo,
        if (manufacturerColumn || (manufacturer ?? '').isNotEmpty) 'manufacturer': manufacturer,
        if (chemTypeColumn || chemType != null) 'chem_type': chemType,
        if (globalGapAsColumn || globalGapAs != null) 'globalgap_as': globalGapAs,
        'unit': unit,
        'phi_days': phiDays,
        // docs/sql/production_phi_by_crop.sql: until it's run, not sent.
        if (phiColumn || phiByCrop.isNotEmpty) 'phi_by_crop': phiByCrop,
        'rei_hours': reiHours,
        'nutrients': nutrients,
        'notes': notes,
        'active': active,
        'crops': crops,
        'organic': organic,
        'n_pct': nPct,
        'p_pct': pPct,
        'k_pct': kPct,
        'elements': elements.isEmpty ? null : elements,
        'supplier': supplier,
        'price': price,
        'price_date': priceDate,
        'price_source': priceSource,
        'price_manual': priceManual,
        'in_shed': inShed,
      };
}

/// Stock received into a farm's shed (+), thrown away / returned (-), or a
/// stock count (what was on the shelf that day).
class StockMove {
  StockMove({
    required this.id,
    required this.farmId,
    required this.productId,
    required this.date,
    required this.kind,
    required this.quantity,
    this.supplier,
    this.invoiceNo,
    this.batchNo,
    this.expiryDate,
    this.doneBy,
    this.notes,
    this.orderDate,
    DateTime? createdAt,
  }) : createdAt = createdAt ?? DateTime.now();
  final String id;
  final String farmId;
  final String productId;
  final String date;

  /// 'received', 'disposed' or 'count'.
  final String kind;
  final double quantity;
  final String? supplier;
  final String? invoiceNo;
  final String? batchNo;
  final String? expiryDate;
  final String? doneBy;
  final String? notes;

  /// Received: when it was ordered (the stock sheet's "Order date").
  final String? orderDate;
  final DateTime createdAt;

  static String kindLabel(String kind) => switch (kind) { 'received' => 'Received', 'disposed' => 'Thrown away / returned', _ => 'Stock count' };

  factory StockMove.fromJson(Map<String, dynamic> j) => StockMove(
        id: j['id'] as String,
        farmId: j['farm_id'] as String,
        productId: j['product_id'] as String,
        date: j['move_date'] as String,
        kind: j['kind'] as String,
        quantity: (j['quantity'] as num).toDouble(),
        supplier: j['supplier'] as String?,
        invoiceNo: j['invoice_no'] as String?,
        batchNo: j['batch_no'] as String?,
        expiryDate: j['expiry_date'] as String?,
        doneBy: j['done_by'] as String?,
        notes: j['notes'] as String?,
        orderDate: j['order_date'] as String?,
        createdAt: DateTime.tryParse(j['created_at'] as String? ?? ''),
      );

  Map<String, dynamic> toRow() => {
        'farm_id': farmId,
        'product_id': productId,
        'move_date': date,
        'kind': kind,
        'quantity': quantity,
        'supplier': supplier,
        'invoice_no': invoiceNo,
        'batch_no': batchNo,
        'expiry_date': expiryDate,
        'done_by': doneBy,
        'notes': notes,
        'order_date': orderDate,
      };
}

/// One product on an application, with what went on (in its unit).
class AppProduct {
  AppProduct({required this.productId, required this.quantity, this.rate, this.rateUnit, this.batchNo, this.applicationId = ''});
  final String applicationId;
  final String productId;
  final double quantity;
  final double? rate;
  final String? rateUnit;
  final String? batchNo;

  factory AppProduct.fromJson(Map<String, dynamic> j) => AppProduct(
        applicationId: j['application_id'] as String,
        productId: j['product_id'] as String,
        quantity: (j['quantity'] as num).toDouble(),
        rate: (j['rate'] as num?)?.toDouble(),
        rateUnit: j['rate_unit'] as String?,
        batchNo: j['batch_no'] as String?,
      );

  Map<String, dynamic> toRow(String applicationId) => {
        'application_id': applicationId,
        'product_id': productId,
        'quantity': quantity,
        'rate': rate,
        'rate_unit': rateUnit,
        'batch_no': batchNo,
      };
}

/// The elements (kg) [apps] put on, N, P, K first then the others in
/// label order -- from each product's analysis; a product without one adds
/// nothing.
Map<String, double> elementsKg(Iterable<AgroApplication> apps, Map<String, AgroProduct> products) {
  final out = <String, double>{};
  for (final a in apps) {
    for (final l in a.products) {
      for (final e in (products[l.productId]?.allElements ?? const <String, double>{}).entries) {
        out[e.key] = (out[e.key] ?? 0) + l.quantity * e.value / 100;
      }
    }
  }
  const order = ['N', 'P', 'K', ...AgroProduct.otherElements];
  return {for (final e in order) if (out.containsKey(e)) e: out[e]!};
}

/// What [app]'s products cost (excl. VAT) at their prices, and the names
/// of those with no price yet (not counted).
({double total, List<String> unpriced}) applicationCost(AgroApplication app, Map<String, AgroProduct> products) {
  var total = 0.0;
  final unpriced = <String>[];
  for (final l in app.products) {
    final p = products[l.productId];
    if (p?.price == null) {
      unpriced.add(p?.name ?? '?');
    } else {
      total += l.quantity * p!.price!;
    }
  }
  return (total: total, unpriced: unpriced);
}

/// The applications that put elements on the soil or plant: the fertilizer
/// ones, and sprays with a foliar fertilizer in the tank (only those lines).
List<AgroApplication> feedingApplications(Iterable<AgroApplication> apps, Map<String, AgroProduct> products) {
  final out = <AgroApplication>[];
  for (final a in apps) {
    if (!a.isSpray) {
      out.add(a);
      continue;
    }
    final foliar = a.products.where((l) => products[l.productId]?.isFoliarFeed ?? false).toList();
    if (foliar.isNotEmpty) out.add(a.withProducts(foliar));
  }
  return out;
}

/// A circle (a pivot) as an outline: [n] points [radiusM] metres round
/// [centre] -- so its area and "which block was tapped" work like any other.
List<LatLng> circlePoints(LatLng centre, double radiusM, {int n = 72}) {
  final dLat = radiusM / 111320;
  final dLng = radiusM / (111320 * math.cos(centre.latitude * math.pi / 180));
  return [
    for (var i = 0; i < n; i++)
      LatLng(centre.latitude + dLat * math.sin(2 * math.pi * i / n), centre.longitude + dLng * math.cos(2 * math.pi * i / n)),
  ];
}

/// A block drawn as a circle on the map (a pivot): its outline points all
/// the same distance from the middle.
bool isPivot(ProductionBlock b) {
  final pts = b.boundary;
  if (pts.length < 24) return false;
  final lat = pts.map((p) => p.latitude).reduce((a, b) => a + b) / pts.length;
  final lng = pts.map((p) => p.longitude).reduce((a, b) => a + b) / pts.length;
  final k = math.cos(lat * math.pi / 180);
  final d = [for (final p in pts) math.sqrt(math.pow(p.latitude - lat, 2) + math.pow((p.longitude - lng) * k, 2))];
  final mean = d.reduce((a, b) => a + b) / d.length;
  return mean > 0 && d.every((x) => (x - mean).abs() <= mean * 0.02);
}

/// The most the Vicon RO-M spreader takes in one load (900 - 950 kg).
const kViconMaxKg = 950.0;

/// A pivot spread in two halves with the Vicon RO-M: each half gets the
/// same number of full bags, in loads of at most [kViconMaxKg].
class PivotLoads {
  const PivotLoads({required this.bagKg, required this.bagsPerHalf, required this.loads});
  final double bagKg;
  final int bagsPerHalf;

  /// The bags in each load of a half (e.g. [13, 12]).
  final List<int> loads;

  int get totalBags => bagsPerHalf * 2;
  double get totalKg => totalBags * bagKg;
  double get kgPerHalf => bagsPerHalf * bagKg;

  /// "2 loads: 13 + 12 bags".
  String get loadsText => '${loads.length} ${loads.length == 1 ? 'load' : 'loads'}: ${loads.join(' + ')} ${loads.length == 1 && loads.single == 1 ? 'bag' : 'bags'}';
}

/// [totalKg] for the whole pivot in [bagKg] bags: half each side in full
/// bags (rounded), as few loads as fit [maxKg], the bags shared evenly.
/// Null when it can't be worked out (no kg or no bag size, or one bag is
/// heavier than a load).
PivotLoads? pivotLoads(double totalKg, double? bagKg, {double maxKg = kViconMaxKg}) {
  if (bagKg == null || bagKg <= 0 || totalKg <= 0 || bagKg > maxKg) return null;
  final half = math.max(1, (totalKg / 2 / bagKg).round());
  final perLoad = (maxKg / bagKg).floor();
  final n = (half / perLoad).ceil();
  final base = half ~/ n;
  final extra = half % n;
  return PivotLoads(bagKg: bagKg, bagsPerHalf: half, loads: [for (var i = 0; i < n; i++) base + (i < extra ? 1 : 0)]);
}

/// Only Doornbult is GLOBALG.A.P. registered: only its records and prints
/// refer to GLOBALG.A.P.
bool isGlobalGapFarm(String? farmName) => (farmName ?? '').toLowerCase().contains('doornbult');

/// A spray or fertilizer application on a block -- the GLOBALG.A.P. record.
class AgroApplication {
  AgroApplication({
    required this.id,
    required this.kind,
    required this.farmId,
    required this.blockId,
    required this.date,
    this.plantingId,
    this.startTime,
    this.endTime,
    this.areaHa,
    this.target,
    this.recommendedBy,
    this.operatorId,
    this.operatorName,
    this.equipment,
    this.waterL,
    this.method,
    this.weather,
    this.notes,
    this.captureEntryId,
    this.products = const [],
    this.surplus,
    this.endDate,
    this.safetyWear,
    this.harvestDate,
  });
  final String id;

  /// 'spray' or 'fertilizer'.
  final String kind;
  final String farmId;
  final String blockId;
  final String? plantingId;
  final String date;
  final String? startTime;
  final String? endTime;
  final double? areaHa;

  /// Spray: pest, disease or weed; fertilizer: why.
  final String? target;
  final String? recommendedBy;
  final String? operatorId;
  final String? operatorName;
  final String? equipment;

  /// Spray: the water in the mix (litres).
  final double? waterL;

  /// Fertilizer: how it went on (broadcast, fertigation, side dressing, foliar).
  final String? method;
  final String? weather;
  final String? notes;
  final String? captureEntryId;
  final List<AppProduct> products;

  /// Spray: what was done with the mix left over / the tank washings.
  final String? surplus;

  /// Spray: the last day, when it took more than one day.
  final String? endDate;

  /// Spray: the safety wear worn, as the numbers of [safetyItems] ("1,2,5").
  final String? safetyWear;

  /// Spray: the actual harvest date after it (to show the withholding
  /// period was kept).
  final String? harvestDate;

  bool get isSpray => kind == 'spray';

  /// The safety wear on the spray record, numbered as on the sheet.
  static const safetyItems = ['Goggles', 'Protective clothing', 'Respiratory mask', 'Dust mask', 'Gloves', 'Boots'];

  /// [safetyWear] as numbers 1..6.
  List<int> get safetyNumbers => [
        for (final x in (safetyWear ?? '').split(',')) ?int.tryParse(x.trim()),
      ].where((n) => n >= 1 && n <= safetyItems.length).toList();

  static const fertilizerMethods = ['Broadcast', 'Band / side dressing', 'Fertigation', 'Foliar', 'Incorporated before planting'];

  AgroApplication withProducts(List<AppProduct> p) => AgroApplication(
        id: id,
        kind: kind,
        farmId: farmId,
        blockId: blockId,
        date: date,
        plantingId: plantingId,
        startTime: startTime,
        endTime: endTime,
        areaHa: areaHa,
        target: target,
        recommendedBy: recommendedBy,
        operatorId: operatorId,
        operatorName: operatorName,
        equipment: equipment,
        waterL: waterL,
        method: method,
        weather: weather,
        notes: notes,
        captureEntryId: captureEntryId,
        products: p,
        surplus: surplus,
        endDate: endDate,
        safetyWear: safetyWear,
        harvestDate: harvestDate,
      );

  factory AgroApplication.fromJson(Map<String, dynamic> j) => AgroApplication(
        id: j['id'] as String,
        kind: j['kind'] as String,
        farmId: j['farm_id'] as String,
        blockId: j['block_id'] as String,
        plantingId: j['planting_id'] as String?,
        date: j['applied_on'] as String,
        startTime: j['start_time'] as String?,
        endTime: j['end_time'] as String?,
        areaHa: (j['area_ha'] as num?)?.toDouble(),
        target: j['target'] as String?,
        recommendedBy: j['recommended_by'] as String?,
        operatorId: j['operator_id'] as String?,
        operatorName: j['operator_name'] as String?,
        equipment: j['equipment'] as String?,
        waterL: (j['water_l'] as num?)?.toDouble(),
        method: j['method'] as String?,
        weather: j['weather'] as String?,
        notes: j['notes'] as String?,
        captureEntryId: j['capture_entry_id'] as String?,
        surplus: j['surplus'] as String?,
        endDate: j['end_date'] as String?,
        safetyWear: j['safety_wear'] as String?,
        harvestDate: j['harvest_date'] as String?,
      );

  Map<String, dynamic> toRow() => {
        'kind': kind,
        'farm_id': farmId,
        'block_id': blockId,
        'planting_id': plantingId,
        'applied_on': date,
        'start_time': startTime,
        'end_time': endTime,
        'area_ha': areaHa,
        'target': target,
        'recommended_by': recommendedBy,
        'operator_id': operatorId,
        'operator_name': operatorName,
        'equipment': equipment,
        'water_l': waterL,
        'method': method,
        'weather': weather,
        'notes': notes,
        'capture_entry_id': captureEntryId,
        'surplus': surplus,
        'end_date': endDate,
        'safety_wear': safetyWear,
        'harvest_date': harvestDate,
      };
}

/// An instruction to spray or put fertilizer on (docs/sql/
/// production_instructions.sql): written and printed in the hub, done and
/// marked completed on a phone with the amounts used, approved in the hub
/// (then it is the [AgroApplication] and the stock comes off).
class AgroInstruction {
  AgroInstruction({
    required this.id,
    required this.kind,
    required this.farmId,
    required this.blockId,
    required this.plannedOn,
    this.plantingId,
    this.areaHa,
    this.target,
    this.recommendedBy,
    this.operatorId,
    this.operatorName,
    this.equipment,
    this.waterL,
    this.method,
    this.notes,
    this.products = const [],
    this.status = 'open',
    this.applicationId,
    this.completedOn,
    this.createdAt,
  });
  final String id;

  /// 'spray' or 'fertilizer'.
  final String kind;
  final String farmId;
  final String blockId;
  final String? plantingId;

  /// The day it must be done.
  final String plannedOn;
  final double? areaHa;
  final String? target;
  final String? recommendedBy;
  final String? operatorId;
  final String? operatorName;
  final String? equipment;
  final double? waterL;
  final String? method;
  final String? notes;

  /// What to put on, for the whole block (quantity in the product's unit).
  final List<AppProduct> products;

  /// 'open' (to do), 'submitted' (done on a phone, waiting for approval)
  /// or 'completed'.
  final String status;
  final String? applicationId;
  final String? completedOn;
  final String? createdAt;

  static String statusLabel(String s) => switch (s) {
        'submitted' => 'Done -- waiting for approval',
        'completed' => 'Completed',
        _ => 'Open',
      };

  /// As an application, for the form and the figures (rate, cost, stock).
  AgroApplication toDraft() => AgroApplication(
        id: '',
        kind: kind,
        farmId: farmId,
        blockId: blockId,
        plantingId: plantingId,
        date: plannedOn,
        areaHa: areaHa,
        target: target,
        recommendedBy: recommendedBy,
        operatorId: operatorId,
        operatorName: operatorName,
        equipment: equipment,
        waterL: waterL,
        method: method,
        notes: notes,
        products: products,
      );

  /// From the form's [a] (an instruction's own [id] and [status] kept).
  factory AgroInstruction.fromDraft(AgroApplication a, {String id = '', String status = 'open'}) => AgroInstruction(
        id: id,
        kind: a.kind,
        farmId: a.farmId,
        blockId: a.blockId,
        plantingId: a.plantingId,
        plannedOn: a.date,
        areaHa: a.areaHa,
        target: a.target,
        recommendedBy: a.recommendedBy,
        operatorId: a.operatorId,
        operatorName: a.operatorName,
        equipment: a.equipment,
        waterL: a.waterL,
        method: a.method,
        notes: a.notes,
        products: a.products,
        status: status,
      );

  factory AgroInstruction.fromJson(Map<String, dynamic> j) => AgroInstruction(
        id: j['id'] as String,
        kind: j['kind'] as String,
        farmId: j['farm_id'] as String,
        blockId: j['block_id'] as String,
        plantingId: j['planting_id'] as String?,
        plannedOn: j['planned_on'] as String,
        areaHa: (j['area_ha'] as num?)?.toDouble(),
        target: j['target'] as String?,
        recommendedBy: j['recommended_by'] as String?,
        operatorId: j['operator_id'] as String?,
        operatorName: j['operator_name'] as String?,
        equipment: j['equipment'] as String?,
        waterL: (j['water_l'] as num?)?.toDouble(),
        method: j['method'] as String?,
        notes: j['notes'] as String?,
        products: [
          for (final l in (j['products'] as List?) ?? const [])
            if (l is Map && l['product_id'] is String && l['quantity'] is num)
              AppProduct(productId: l['product_id'] as String, quantity: (l['quantity'] as num).toDouble(), rate: (l['rate'] as num?)?.toDouble(), rateUnit: l['rate_unit'] as String?),
        ],
        status: j['status'] as String? ?? 'open',
        applicationId: j['application_id'] as String?,
        completedOn: j['completed_on'] as String?,
        createdAt: j['created_at'] as String?,
      );

  Map<String, dynamic> toRow() => {
        'kind': kind,
        'farm_id': farmId,
        'block_id': blockId,
        'planting_id': plantingId,
        'planned_on': plannedOn,
        'area_ha': areaHa,
        'target': target,
        'recommended_by': recommendedBy,
        'operator_id': operatorId,
        'operator_name': operatorName,
        'equipment': equipment,
        'water_l': waterL,
        'method': method,
        'notes': notes,
        'products': [
          for (final l in products) {'product_id': l.productId, 'quantity': l.quantity, 'rate': l.rate, 'rate_unit': l.rateUnit},
        ],
      };
}

/// The applications with their products ([lines] by application id).
List<AgroApplication> withLines(List<AgroApplication> apps, List<AppProduct> lines) {
  final by = <String, List<AppProduct>>{};
  for (final l in lines) {
    (by[l.applicationId] ??= []).add(l);
  }
  return [for (final a in apps) a.withProducts(by[a.id] ?? const [])];
}

/// The rate: per hectare ([area]), or per 100 L water for a spray mixed
/// in [waterL] -- null when there is nothing to work it out from.
/// The spreaders a fertilizer is broadcast with (an application's equipment).
const kViconRoM = 'Vicon RO-M Spreader';
const kSpreaders = [kViconRoM];

/// How the farm spreads with the Vicon RO-M: always 18 m wide at 7 km/h.
const kSpreadWidthM = 18.0;
const kSpreadSpeedKmh = 7.0;

/// What must come out of the spreader per minute to put [kgPerHa] on, at
/// [widthM] wide and [speedKmh]: kg/ha x width x speed / 600 (the catch
/// test: run it for a minute, weigh what came out).
double spreadKgPerMin(double kgPerHa, {double widthM = kSpreadWidthM, double speedKmh = kSpreadSpeedKmh}) => kgPerHa * widthM * speedKmh / 600;

(double, String)? applicationRate(double quantity, String unit, {double? area, double? waterL, bool perWater = false}) {
  if (perWater && (waterL ?? 0) > 0) return (quantity / waterL! * 100, '$unit/100 L');
  if ((area ?? 0) > 0) return (quantity / area!, '$unit/ha');
  return null;
}

/// What a chemical's label registers it for: on [crop], against [pest]
/// (a pest, disease or weeds; "Foliar feed" for a foliar fertilizer), at
/// [rateMin] to [rate] [rateUnit], lowest to highest as on the label.
class LabelUse {
  LabelUse({required this.id, required this.productId, required this.crop, required this.pest, this.rateMin, this.rate, this.rateUnit, this.remarks, this.sort = 0});
  final String id;
  final String productId;
  final String crop;
  final String pest;

  /// The lowest rate on the label; null: one rate ([rate]).
  final double? rateMin;

  /// The highest rate on the label (the one filled in on an instruction).
  final double? rate;

  /// 'L/ha', 'L/100 L', 'kg/ha', 'kg/100 L' (the product's unit), or the
  /// label's own ('mL/plant', 'g/100 m row', ...).
  final String? rateUnit;
  final String? remarks;
  final int sort;

  /// A rate the spray instruction can use: per ha (false) or per 100 L
  /// water (true); null: another kind (per plant, per row, ...).
  bool? get perWater => switch (rateUnit) { 'L/ha' || 'kg/ha' => false, 'L/100 L' || 'kg/100 L' => true, _ => null };

  static String _n(double v) => v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toString();

  /// "0.15 - 0.2 L/100 L", or one rate.
  String get rateText {
    if (rate == null) return rateUnit ?? '';
    final low = rateMin != null && rateMin! < rate! ? '${_n(rateMin!)} - ' : '';
    return '$low${_n(rate!)} ${rateUnit ?? ''}'.trim();
  }

  factory LabelUse.fromJson(Map<String, dynamic> j) => LabelUse(
        id: j['id'] as String,
        productId: j['product_id'] as String,
        crop: j['crop'] as String? ?? '',
        pest: j['pest'] as String? ?? '',
        rateMin: (j['rate_min'] as num?)?.toDouble(),
        rate: (j['rate'] as num?)?.toDouble(),
        rateUnit: j['rate_unit'] as String?,
        remarks: j['remarks'] as String?,
        sort: (j['sort'] as num?)?.toInt() ?? 0,
      );
}

/// [p]'s label uses (its pack sizes' too), once each, in label order.
List<LabelUse> labelUsesFor(AgroProduct p, Iterable<AgroProduct> products, List<LabelUse> uses) {
  final ids = p.isChemical ? packIds(p, products) : {p.id};
  final seen = <String>{};
  return [
    for (final u in uses.where((u) => ids.contains(u.productId)).toList()..sort((a, b) => a.sort.compareTo(b.sort)))
      if (seen.add('${u.crop}|${u.pest}|${u.rateMin}|${u.rate}|${u.rateUnit}'.toLowerCase())) u,
  ];
}

/// Crops a label may name otherwise: a Peppadew is a capsicum / pepper.
const _cropKin = [
  {'peppadew', 'piquante', 'capsicum', 'pepper', 'chilli', 'chillies', 'paprika'},
  {'cabbage', 'crucifer', 'cruciferae', 'brassica', 'cauliflower', 'broccoli'},
  {'cucurbit', 'pumpkin', 'butternut', 'squash', 'melon', 'watermelon', 'cucumber'},
];

Set<String> _cropWords(String s) => {
      for (final w in s.toLowerCase().split(RegExp(r'[^a-z]+')))
        if (w.length >= 3) w.endsWith('oes') ? w.substring(0, w.length - 2) : (w.endsWith('s') && !w.endsWith('ss') ? w.substring(0, w.length - 1) : w),
    };

/// The label uses for [crop] (a planting's crop, e.g. "Peppadew"): those
/// naming it, or a crop of its kind, and those for all crops. Empty crop:
/// all of them.
List<LabelUse> labelUsesForCrop(List<LabelUse> uses, String? crop) {
  final c = _cropWords(crop ?? '');
  if (c.isEmpty) return uses;
  final want = {...c};
  for (final kin in _cropKin) {
    final k = _cropWords(kin.join(' '));
    if (k.any(c.contains)) want.addAll(k);
  }
  return [
    for (final u in uses)
      if (_cropWords(u.crop).any(want.contains) || u.crop.toLowerCase().startsWith('all crops')) u,
  ];
}

/// A product on a quotation or order: as it was asked for.
class OrderLine {
  OrderLine({required this.productId, required this.name, required this.quantity, required this.unit, this.active, this.pack});
  final String productId;
  final String name;
  final String? active;
  final double quantity;
  final String unit;

  /// e.g. "20 L", "50 kg bags".
  final String? pack;

  factory OrderLine.fromJson(Map<String, dynamic> j) => OrderLine(
        productId: j['product_id'] as String? ?? '',
        name: j['name'] as String? ?? '',
        active: j['active'] as String?,
        quantity: (j['quantity'] as num?)?.toDouble() ?? 0,
        unit: j['unit'] as String? ?? '',
        pack: j['pack'] as String?,
      );

  Map<String, dynamic> toJson() => {'product_id': productId, 'name': name, 'active': active, 'quantity': quantity, 'unit': unit, 'pack': pack};
}

/// A request for quotation ('quote') or an order ('order') to one
/// supplier, delivered to [farmId]: requested -> ordered -> received.
class AgroOrder {
  AgroOrder({required this.id, required this.kind, required this.supplier, required this.farmId, required this.lines, this.no, this.status = 'requested', this.notes, this.madeOn, this.orderedOn, this.receivedOn});
  final String id;
  final int? no;
  final String kind;
  final String status;
  final String supplier;
  final String farmId;
  final List<OrderLine> lines;
  final String? notes;
  final String? madeOn;
  final String? orderedOn;
  final String? receivedOn;

  bool get isQuote => kind == 'quote';
  String get title => isQuote ? 'Request for quotation' : 'Order';
  String get number => no == null ? '' : '${isQuote ? 'Q' : 'O'}-${no.toString().padLeft(4, '0')}';
  static String statusLabel(String s) => switch (s) { 'ordered' => 'Ordered', 'received' => 'Received', _ => 'Quotation requested' };

  factory AgroOrder.fromJson(Map<String, dynamic> j) => AgroOrder(
        id: j['id'] as String,
        no: (j['no'] as num?)?.toInt(),
        kind: j['kind'] as String? ?? 'quote',
        status: j['status'] as String? ?? 'requested',
        supplier: j['supplier'] as String? ?? '',
        farmId: j['farm_id'] as String,
        lines: [for (final l in (j['lines'] as List?) ?? const []) if (l is Map) OrderLine.fromJson(Map<String, dynamic>.from(l))],
        notes: j['notes'] as String?,
        madeOn: j['made_on'] as String?,
        orderedOn: j['ordered_on'] as String?,
        receivedOn: j['received_on'] as String?,
      );

  Map<String, dynamic> toRow() => {
        'kind': kind,
        'status': status,
        'supplier': supplier,
        'farm_id': farmId,
        'lines': [for (final l in lines) l.toJson()],
        'notes': notes,
        if (madeOn != null) 'made_on': madeOn,
        'ordered_on': orderedOn,
        'received_on': receivedOn,
      };

  AgroOrder moved(String status, String day) => AgroOrder(
        id: id,
        no: no,
        kind: status == 'requested' ? kind : 'order',
        status: status,
        supplier: supplier,
        farmId: farmId,
        lines: lines,
        notes: notes,
        madeOn: madeOn,
        orderedOn: status == 'ordered' ? day : orderedOn,
        receivedOn: status == 'received' ? day : receivedOn,
      );
}

/// Where [p] was last bought (its pack sizes too): the latest of its
/// invoice price ("Laeveld Agrochem invoice ...") and the deliveries captured;
/// else the supplier it first came from. (supplier, date or null).
(String, String?)? lastPurchase(AgroProduct p, Iterable<AgroProduct> products, List<StockMove> moves) {
  final ids = p.isChemical ? packIds(p, products) : {p.id};
  final seen = <(String, String?)>[];
  for (final x in products.where((x) => ids.contains(x.id))) {
    final from = (x.priceSource ?? '').split(RegExp(r'\s+invoice\b', caseSensitive: false)).first.trim();
    if (from.isNotEmpty && x.priceDate != null) seen.add((from, x.priceDate));
  }
  for (final m in moves) {
    if (m.kind == 'received' && ids.contains(m.productId) && (m.supplier ?? '').trim().isNotEmpty) seen.add((m.supplier!.trim(), m.date));
  }
  if (seen.isEmpty) return (p.supplier ?? '').trim().isEmpty ? null : (p.supplier!.trim(), null);
  seen.sort((a, b) => (b.$2 ?? '').compareTo(a.$2 ?? ''));
  return seen.first;
}

/// The active ingredient(s) without amounts or units: "Azoxystrobin 250
/// g/L" -> {azoxystrobin}. Empty: not known.
Set<String> activeKey(String? active) => {
      for (final w in (active ?? '').toLowerCase().split(RegExp(r'[^a-z]+')))
        if (w.length >= 4 && !const {'with', 'and', 'plus', 'liter', 'litre', 'gram', 'grams', 'w/v', 'w/w'}.contains(w)) w,
    };

/// The other chemicals with the same active ingredient(s) as [p] (one per
/// product, pack sizes together), name order.
List<AgroProduct> sameActive(AgroProduct p, Iterable<AgroProduct> products) {
  final key = activeKey(p.activeIngredient);
  if (!p.isChemical || key.isEmpty) return const [];
  final mine = packIds(p, products);
  final seen = <String>{};
  return [
    for (final x in products.toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase())))
      if (x.isChemical && x.active && !mine.contains(x.id) && activeKey(x.activeIngredient).length == key.length && activeKey(x.activeIngredient).containsAll(key) && seen.add(shedName(x.name).toLowerCase())) x,
  ];
}

/// A kept copy of a crop's spray report (made when its last harvest date
/// was entered): 'actual' (every spray) or 'globalgap' (only the chemicals
/// on the buyer's guide).
class SprayReportCopy {
  SprayReportCopy({required this.id, required this.farmId, required this.kind, required this.blockName, required this.crop, required this.periodTo, required this.path, required this.fileName, this.blockId, this.plantingId, this.periodFrom, this.createdAt});
  final String id;
  final String farmId;
  final String? blockId;
  final String? plantingId;
  final String kind;
  final String blockName;
  final String crop;
  final String? periodFrom;
  final String periodTo;
  final String path;
  final String fileName;
  final String? createdAt;

  factory SprayReportCopy.fromJson(Map<String, dynamic> j) => SprayReportCopy(
        id: j['id'] as String,
        farmId: j['farm_id'] as String,
        blockId: j['block_id'] as String?,
        plantingId: j['planting_id'] as String?,
        kind: j['kind'] as String? ?? 'actual',
        blockName: j['block_name'] as String? ?? '',
        crop: j['crop'] as String? ?? '',
        periodFrom: j['period_from'] as String?,
        periodTo: j['period_to'] as String,
        path: j['path'] as String,
        fileName: j['file_name'] as String? ?? 'spray-report.pdf',
        createdAt: j['created_at'] as String?,
      );

  Map<String, dynamic> toRow() => {
        'farm_id': farmId,
        'block_id': blockId,
        'planting_id': plantingId,
        'kind': kind,
        'block_name': blockName,
        'crop': crop,
        'period_from': periodFrom,
        'period_to': periodTo,
        'path': path,
        'file_name': fileName,
      };
}

/// A crop's spray report period: from planting to the last harvest (to
/// [today] while it still grows).
(String?, String) sprayReportPeriod(Planting p, String today) => (p.plantedOn, p.harvestEnd ?? today);

/// The sprays of crop [p]: those recorded on it, and those on its block in
/// its period with no crop given; date order.
List<AgroApplication> plantingSprays(List<AgroApplication> apps, Planting p, String today) {
  final (from, to) = sprayReportPeriod(p, today);
  bool inPeriod(String d) => (from == null || d.compareTo(from) >= 0) && d.compareTo(to) <= 0;
  return [
    for (final a in apps)
      if (a.isSpray && (a.plantingId == p.id || (a.plantingId == null && a.blockId == p.blockId && inPeriod(a.date)))) a,
  ]..sort((a, b) => a.date.compareTo(b.date) != 0 ? a.date.compareTo(b.date) : (a.startTime ?? '').compareTo(b.startTime ?? ''));
}

/// The fertilizer applications of crop [p] -- with the foliar fertilizers
/// sprayed with the chemicals -- from planting to the last harvest (to
/// [today] while it grows): those recorded on it, and those on its block in
/// its period with no crop given; date order.
List<AgroApplication> plantingFeedings(List<AgroApplication> apps, Map<String, AgroProduct> products, Planting p, String today) {
  final (from, to) = sprayReportPeriod(p, today);
  bool inPeriod(String d) => (from == null || d.compareTo(from) >= 0) && d.compareTo(to) <= 0;
  return feedingApplications([
    for (final a in apps)
      if (a.plantingId == p.id || (a.plantingId == null && a.blockId == p.blockId && inPeriod(a.date))) a,
  ], products)
    ..sort((a, b) => a.date.compareTo(b.date) != 0 ? a.date.compareTo(b.date) : (a.startTime ?? '').compareTo(b.startTime ?? ''));
}

/// For the GLOBAL GAP spray report: only the chemicals on the guide
/// [guide] (a spray with none of them left out); a chemical set to be
/// reported as another ([AgroProduct.globalGapAs]: Villa Prime -> Syngenta
/// Sorba) is shown as that one.
List<AgroApplication> onGuideOnly(List<AgroApplication> sprays, List<SprayGuideLine> guide, Map<String, AgroProduct> products) => [
      for (final a in sprays)
        if ([
          for (final l in a.products)
            if (products[l.productId] case final p?)
              if (products[p.globalGapAs] case final shownAs?)
                AppProduct(applicationId: l.applicationId, productId: shownAs.id, quantity: l.quantity, rate: l.rate, rateUnit: l.rateUnit, batchNo: l.batchNo)
              else if (guideLineFor(p, guide) != null)
                l,
        ] case final keep when keep.isNotEmpty)
          a.withProducts(keep),
    ];

/// A line of a buyer's spray guide for a crop on a farm (the Peppadew
/// Plant Protection Guide on Doornbult): a chemical (by its names in the
/// guide) allowed on that crop, with its dose.
class SprayGuideLine {
  SprayGuideLine({required this.id, required this.guide, required this.farmId, required this.crops, required this.products, this.revised, this.problem, this.activeIngredient, this.status, this.dose, this.phiDays, this.sort = 0});
  final String id;
  final String guide;
  final String? revised;
  final String farmId;

  /// The planting's crop contains one of these (lower case).
  final List<String> crops;
  final String? problem;

  /// The names as in the guide: "Aroxy / Amistar / Mirador / Obstructo".
  final String products;
  final String? activeIngredient;
  final String? status;
  final String? dose;
  final int? phiDays;
  final int sort;

  factory SprayGuideLine.fromJson(Map<String, dynamic> j) => SprayGuideLine(
        id: j['id'] as String,
        guide: j['guide'] as String? ?? '',
        revised: j['revised'] as String?,
        farmId: j['farm_id'] as String,
        crops: [for (final c in (j['crops'] as List?) ?? const []) (c as String).toLowerCase()],
        problem: j['problem'] as String?,
        products: j['products'] as String? ?? '',
        activeIngredient: j['active_ingredient'] as String?,
        status: j['status'] as String?,
        dose: j['dose'] as String?,
        phiDays: (j['phi_days'] as num?)?.toInt(),
        sort: (j['sort'] as num?)?.toInt() ?? 0,
      );

  /// Each name in [products], as its words (no notes in brackets, no
  /// formulation code): "Amistar Top / Obstructo Prime / ( stop 7 days ...)"
  /// -> [amistar, top], [obstructo, prime].
  List<List<String>> get names => [
        for (final n in products.replaceAll(RegExp(r'\([^)]*\)?'), ' ').split('/'))
          if (_guideWords(n) case final w when w.isNotEmpty) w,
      ];
}

const _formulations = {'sc', 'ec', 'ew', 'wg', 'wdg', 'wp', 'sp', 'sl', 'se', 'cs', 'gr', 'sg', 'ws', 'me', 'od', 'za'};
List<String> _guideWords(String name) => [
      for (final w in name.toLowerCase().split(RegExp(r'[^a-z0-9]+')))
        if (w.isNotEmpty && !_formulations.contains(w)) w,
    ];

/// The guide that counts for a spray on [farmId]'s [crop]: its lines (none:
/// no guide there).
List<SprayGuideLine> guideFor(List<SprayGuideLine> guide, String farmId, String? crop) {
  final c = (crop ?? '').toLowerCase();
  if (c.isEmpty) return const [];
  return [for (final l in guide) if (l.farmId == farmId && l.crops.any(c.contains)) l];
}

/// [p]'s line in the guide [lines]: one of the line's names is the
/// chemical's name, give or take a strength or formulation code ("Amistar"
/// is "Amistar 250 SC"; "Wetcit" is not "Wetcit Duo", nor "Amistar"
/// "Amistar Top"). Null: not on the guide.
SprayGuideLine? guideLineFor(AgroProduct p, List<SprayGuideLine> lines) {
  final words = _guideWords(p.name);
  SprayGuideLine? best;
  var bestLen = 0;
  for (final l in lines) {
    for (final n in l.names) {
      if (n.length <= bestLen) continue;
      for (var i = 0; i + n.length <= words.length; i++) {
        var ok = true;
        for (var k = 0; k < n.length && ok; k++) {
          ok = words[i + k] == n[k];
        }
        // Anything else in the chemical's name is a strength ("250").
        for (var k = 0; k < words.length && ok; k++) {
          if (k < i || k >= i + n.length) ok = words[k].contains(RegExp(r'\d'));
        }
        if (ok) {
          best = l;
          bestLen = n.length;
          break;
        }
      }
    }
  }
  return best;
}

/// What the spray is mixed in, one fill at a time: the sprayer's tank (the
/// litres in its name, "Jacto Coral AM14 Spray - 2000L"), or for knapsacks
/// the 200 L drum the chemicals are mixed into. Null: not known.
({double litres, String word})? sprayFill(String? equipment) {
  final e = (equipment ?? '').toLowerCase();
  if (e.isEmpty) return null;
  if (e.contains('knapsack')) return (litres: 200, word: 'drum');
  final m = RegExp(r'(\d+(?:[.,]\d+)?)\s*(l|lt|ltr|litres?|liters?)\b').allMatches(e).lastOrNull;
  final l = m == null ? null : double.tryParse(m[1]!.replaceAll(',', '.'));
  return l == null || l <= 0 ? null : (litres: l, word: 'tank');
}

/// [waterL] in fills of [size] L: the full ones and the litres of the
/// last, part one (0: none).
({int full, double rest}) sprayFills(double waterL, double size) {
  final full = (waterL / size + 1e-9).floor();
  final rest = waterL - full * size;
  return (full: full, rest: rest < 0.5 ? 0 : rest);
}

/// "3 tanks of 2 000 L", "4 drums of 200 L + 1 of 100 L", "1 tank of 500 L".
String sprayFillsText(double waterL, ({double litres, String word}) fill) {
  final f = sprayFills(waterL, fill.litres);
  return [
    if (f.full > 0) '${f.full} ${fill.word}${f.full == 1 ? '' : 's'} of ${fmtQty(fill.litres, 'L')}',
    if (f.rest > 0) f.full > 0 ? '1 of ${fmtQty(f.rest, 'L')}' : '1 ${fill.word} of ${fmtQty(f.rest, 'L')}',
  ].join(' + ');
}

/// A spray instruction's chemical, from the label [rate] per ha
/// ([perWater] false) or per 100 L water: the total for the block. Null
/// when the area or the water it needs isn't there.
double? sprayTotal(double rate, {required bool perWater, double? areaHa, double? waterL}) {
  if (perWater) return (waterL ?? 0) > 0 ? rate * waterL! / 100 : null;
  return (areaHa ?? 0) > 0 ? rate * areaHa! : null;
}

/// How much of a chemical goes into each fill: [total] spread over [waterL]
/// -- "1.6 L" a full fill, and what the last, part one takes.
({double perFull, double? last}) sprayPerFill(double total, double waterL, ({double litres, String word}) fill) {
  final f = sprayFills(waterL, fill.litres);
  return (perFull: total / waterL * fill.litres, last: f.rest > 0 && f.full > 0 ? total / waterL * f.rest : null);
}

/// "Per 2 000 L tank: 1.6 L" (+ "last 500 L: 0.4 L").
String sprayPerFillText(double total, String unit, double waterL, ({double litres, String word}) fill) {
  final f = sprayFills(waterL, fill.litres);
  if (f.full == 0) return 'In the ${fill.word} (${fmtQty(waterL, 'L')}): ${fmtQty(total, unit)}';
  final per = sprayPerFill(total, waterL, fill);
  return 'Per ${fmtQty(fill.litres, 'L')} ${fill.word}: ${fmtQty(per.perFull, unit)}${per.last == null ? '' : '; the last ${fmtQty(f.rest, 'L')}: ${fmtQty(per.last, unit)}'}';
}

/// The first day the crop may be harvested after [app]: its (last) date
/// plus the longest pre-harvest interval of its products for [crop] (null
/// when none has one).
String? earliestHarvest(AgroApplication app, Map<String, AgroProduct> products, {String? crop}) {
  final phis = [for (final l in app.products) products[l.productId]?.phiFor(crop)].whereType<int>();
  if (phis.isEmpty) return null;
  final d = parseDateStr(app.endDate ?? app.date);
  if (d == null) return null;
  return toDateStr(d.add(Duration(days: phis.reduce(math.max))));
}

/// The longest re-entry interval of [app]'s products, in hours (null: none).
int? reEntryHours(AgroApplication app, Map<String, AgroProduct> products) {
  final h = [for (final l in app.products) products[l.productId]?.reiHours].whereType<int>();
  return h.isEmpty ? null : h.reduce(math.max);
}

/// The sprays on [blockId] whose withholding period isn't over on [day]
/// (harvesting then breaks it), latest "harvest from" first.
List<(AgroApplication, String)> withholdingOn(String blockId, String day, List<AgroApplication> apps, Map<String, AgroProduct> products, {String? Function(AgroApplication)? cropOf}) {
  final out = <(AgroApplication, String)>[];
  for (final a in apps.where((a) => a.blockId == blockId && a.date.compareTo(day) <= 0)) {
    final from = earliestHarvest(a, products, crop: cropOf?.call(a));
    if (from != null && from.compareTo(day) > 0) out.add((a, from));
  }
  out.sort((x, y) => y.$2.compareTo(x.$2));
  return out;
}

/// One line of a shed's stock card.
class StockLine {
  StockLine({required this.date, required this.what, required this.change, required this.balance, this.counted, this.difference, this.move, this.application});
  final String date;
  final String what;

  /// + in, - out; 0 for a count.
  final double change;

  /// The book stock after this line.
  final double balance;

  /// A count: what was on the shelf, and that less the book stock before it.
  final double? counted;
  final double? difference;
  final StockMove? move;
  final AgroApplication? application;
}

/// The stock card of [productId] in [farmId]'s shed: received (+), used on
/// the applications (-), thrown away (-), and each stock count -- the book
/// stock from then on is what was counted (its difference shown). A count
/// is taken as made at the end of its day.
///
/// [ids]: the product ids that count as this one (a chemical's pack sizes,
/// [packIds]); just [productId] without.
List<StockLine> stockCard(String farmId, String productId, List<StockMove> moves, List<AgroApplication> apps, {Map<String, String>? blockNames, Set<String>? ids}) {
  final these = ids ?? {productId};
  final events = <(String, int, DateTime, StockMove?, AgroApplication?, double)>[];
  for (final m in moves.where((m) => m.farmId == farmId && these.contains(m.productId))) {
    events.add((m.date, m.kind == 'count' ? 2 : 0, m.createdAt, m, null, 0));
  }
  for (final a in apps.where((a) => a.farmId == farmId)) {
    for (final l in a.products.where((l) => these.contains(l.productId))) {
      events.add((a.date, 1, DateTime(2000), null, a, l.quantity));
    }
  }
  events.sort((x, y) {
    final c = x.$1.compareTo(y.$1);
    if (c != 0) return c;
    final k = x.$2.compareTo(y.$2);
    return k != 0 ? k : x.$3.compareTo(y.$3);
  });
  var bal = 0.0;
  final out = <StockLine>[];
  for (final (date, _, _, m, a, used) in events) {
    if (a != null) {
      bal = _r(bal - used);
      final where = blockNames?[a.blockId];
      out.add(StockLine(date: date, what: '${a.isSpray ? 'Sprayed' : 'Applied'}${where == null ? '' : ' on $where'}', change: -used, balance: bal, application: a));
    } else if (m!.kind == 'count') {
      final diff = _r(m.quantity - bal);
      bal = m.quantity;
      out.add(StockLine(date: date, what: 'Stock count', change: 0, balance: bal, counted: m.quantity, difference: diff, move: m));
    } else {
      final ch = m.kind == 'received' ? m.quantity : -m.quantity;
      bal = _r(bal + ch);
      out.add(StockLine(
          date: date,
          what: m.kind == 'received' ? 'Received${(m.supplier ?? '').isEmpty ? '' : ' from ${m.supplier}'}' : 'Thrown away / returned',
          change: ch,
          balance: bal,
          move: m));
    }
  }
  return out;
}

/// A chemical's types, in the chemical shed's order, with their group titles.
const kChemTypes = {
  'fungicide': 'Fungicides',
  'insecticide': 'Insecticides',
  'herbicide': 'Herbicides',
  'nematicide': 'Nematicides',
  'foliar': 'Foliar fertilizers',
  'adjuvant': 'Adjuvants',
  'other': 'Other',
};

/// The Chemical list's buttons, a type each (in [kChemTypes]' order).
const kChemListButtons = {
  'fungicide': ('🍄', 'Fungicide'),
  'insecticide': ('🐛', 'Insecticide'),
  'herbicide': ('🌿', 'Herbicide'),
  'nematicide': ('🪱', 'Nematodes'),
  'foliar': ('💧', 'Foliar fertilizer'),
  'adjuvant': ('🧴', 'Adjuvants'),
  'other': ('📦', 'Others'),
};

final _packSize = RegExp(r'\d+(?:[.,]\d+)?\s*(ML|LTR|LT|L|KG|G)(?![A-Za-z])', caseSensitive: false);

/// A G on the name's first number is its name, not grams ("ALVURAN 100G",
/// granules): marked so the pack sizes leave it (as agro_strip_pack in
/// docs/sql/production_invoice_items.sql).
String _keepNameG(String name) =>
    name.replaceFirstMapped(RegExp(r'^([^0-9]*\d+(?:[.,]\d+)?\s*)(g)(?![a-z])', caseSensitive: false), (m) => '${m[1]}\u0001${m[2]}');

/// A product's name without its pack size, to compare (as agro_base_name in
/// docs/sql/production_invoice_items.sql): "ALLBUFF-484SL-20L-ZA" ->
/// "allbuff 484sl za".
String productBaseName(String name) => _keepNameG(name)
    .replaceAll(_packSize, ' ')
    .replaceAll('\u0001', '')
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
    .trim();

/// A chemical's name in the shed, without its pack size: "GATSKOP 20L" ->
/// "GATSKOP", "ALLBUFF-484SL-20L-ZA" -> "ALLBUFF-484SL-ZA".
String shedName(String name) {
  final s = _keepNameG(name)
      .replaceAll(RegExp(r'\s*' + _packSize.pattern, caseSensitive: false), '')
      .replaceAll('\u0001', '')
      .replaceAllMapped(RegExp(r'([-/_])\s*[-/_]+'), (m) => m.group(1)!)
      .replaceAll(RegExp(r'^[\s\-/_]+|[\s\-/_]+$'), '')
      .replaceAll(RegExp(r'\s+'), ' ');
  return s.isEmpty ? name : s;
}

/// The ids of [p] and its other pack sizes (a chemical with the same name
/// and unit but another size: "GATSKOP 1L", "GATSKOP 20L") -- one product in
/// the chemical shed. A fertilizer: just its own.
Set<String> packIds(AgroProduct p, Iterable<AgroProduct> products) {
  final base = productBaseName(p.name);
  if (!p.isChemical || base.isEmpty) return {p.id};
  return {
    p.id,
    for (final x in products)
      if (x.isChemical && x.unit.toLowerCase() == p.unit.toLowerCase() && productBaseName(x.name) == base) x.id,
  };
}

/// The one of [p]'s pack sizes that stands for them all in the shed: the
/// one with the label, else one still used, else the first by name.
AgroProduct shedProduct(AgroProduct p, Iterable<AgroProduct> products) {
  final ids = packIds(p, products);
  if (ids.length == 1) return p;
  final members = [for (final x in products) if (ids.contains(x.id)) x]
    ..sort((a, b) {
      int rank(AgroProduct x) => x.hasLabel ? 0 : (x.active ? 1 : 2);
      final r = rank(a).compareTo(rank(b));
      if (r != 0) return r;
      final n = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return n != 0 ? n : a.id.compareTo(b.id);
    });
  return members.isEmpty ? p : members.first;
}

/// A product in a farm's shed: the book stock now and the last count. A
/// chemical's pack sizes are one product here ([ids], [name] without the size).
class ShedStock {
  ShedStock({required this.product, required this.book, this.lastCount, this.received = 0, this.used = 0, Set<String>? ids, String? name})
      : ids = ids ?? {product.id},
        name = name ?? product.name;
  final AgroProduct product;
  final Set<String> ids;
  final String name;
  final double book;
  final StockLine? lastCount;

  /// In and out since the last count (or ever, without one).
  final double received;
  final double used;
}

/// Every product of [kind] in [farmId]'s shed that has had stock or use.
List<ShedStock> shedStock(String farmId, String kind, List<AgroProduct> products, List<StockMove> moves, List<AgroApplication> apps) {
  final out = <ShedStock>[];
  final done = <String>{};
  for (final x in products.where((p) => p.kind == kind && p.inShed)) {
    if (done.contains(x.id)) continue;
    final ids = packIds(x, products);
    done.addAll(ids);
    final p = shedProduct(x, products);
    final card = stockCard(farmId, p.id, moves, apps, ids: ids);
    if (card.isEmpty && !products.any((m) => ids.contains(m.id) && m.active)) continue;
    final countAt = card.lastIndexWhere((l) => l.counted != null);
    final since = countAt < 0 ? card : card.sublist(countAt + 1);
    out.add(ShedStock(
      product: p,
      book: card.isEmpty ? 0 : card.last.balance,
      lastCount: countAt < 0 ? null : card[countAt],
      received: _r(since.where((l) => l.change > 0).fold(0.0, (s, l) => s + l.change)),
      used: _r(-since.where((l) => l.change < 0).fold(0.0, (s, l) => s + l.change)),
      ids: ids,
      // The pack size is left out: a chemical's sizes are one product; a
      // fertilizer's bag size shows with its stock ("500 kg (10 x 50 kg)").
      name: p.isChemical || p.bagKg != null ? shedName(p.name) : p.name,
    ));
  }
  out.sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  return out;
}

double _r(double v) => (v * 1000).roundToDouble() / 1000;

/// How [kg] of a fertilizer is made up in its [bagKg] bags: "10 x 50 kg",
/// "24 x 50 kg + 37.5 kg" (an open bag), "open bag 20 kg"; null when there
/// is none (or less than none).
String? fmtBags(double kg, double bagKg) {
  if (kg < 0.0005 || bagKg <= 0) return null;
  var whole = (kg / bagKg + 1e-9).floor();
  var rest = _r(kg - whole * bagKg);
  if (rest >= bagKg - 0.0005) {
    whole++;
    rest = 0;
  }
  final bag = fmtQty(bagKg, 'kg');
  if (whole == 0) return 'open bag ${fmtQty(rest, 'kg')}';
  return rest < 0.0005 ? '$whole x $bag' : '$whole x $bag + ${fmtQty(rest, 'kg')}';
}

/// "12.5 L", "40 kg".
String fmtQty(num? q, String unit) {
  final v = (q ?? 0).toDouble();
  final s = v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(v.abs() < 10 ? 2 : 1);
  return '$s $unit';
}

/// "3.25 ha".
String fmtHa(num? ha) => ha == null ? '' : '${ha.toStringAsFixed(ha < 10 ? 2 : 1)} ha';

/// The N, P and K (kg) a fertilizer application put on, from its products'
/// N/P/K per 100 of their unit (a product without them adds nothing).
({double n, double p, double k}) nutrientsKg(AgroApplication app, Map<String, AgroProduct> products) {
  var n = 0.0, p = 0.0, k = 0.0;
  for (final l in app.products) {
    final pr = products[l.productId];
    if (pr == null) continue;
    n += l.quantity * (pr.nPct ?? 0) / 100;
    p += l.quantity * (pr.pPct ?? 0) / 100;
    k += l.quantity * (pr.kPct ?? 0) / 100;
  }
  return (n: n, p: p, k: k);
}

/// A photo of what a pest, disease or weed does to a crop
/// (docs/sql/production_target_photos.sql): a free one on the web ([url])
/// or our own ([path], in the agro-target-photos bucket).
class TargetPhoto {
  TargetPhoto({required this.id, required this.cropKey, required this.targetKey, this.url, this.path, this.credit, this.createdAt});
  final String id;

  /// The crop and target compared as finderKey does; [cropKey] '' = any crop.
  final String cropKey;
  final String targetKey;
  final String? url;
  final String? path;

  /// Who took it and its licence (free photos).
  final String? credit;
  final DateTime? createdAt;
  bool get isOwn => (path ?? '').isNotEmpty;

  factory TargetPhoto.fromJson(Map<String, dynamic> j) => TargetPhoto(
        id: j['id'] as String,
        cropKey: (j['crop_key'] as String?) ?? '',
        targetKey: j['target_key'] as String,
        url: j['url'] as String?,
        path: j['path'] as String?,
        credit: j['credit'] as String?,
        createdAt: DateTime.tryParse((j['created_at'] as String?) ?? ''),
      );
}

/// The photo to show for [cropKey] and [targetKey]: our own before a free
/// one, the crop's before one for any crop, the newest first.
TargetPhoto? targetPhotoFor(List<TargetPhoto> photos, String cropKey, String targetKey) {
  final mine = [for (final p in photos) if (p.targetKey == targetKey && (p.cropKey == cropKey || p.cropKey.isEmpty)) p];
  if (mine.isEmpty) return null;
  int rank(TargetPhoto p) => (p.isOwn ? 0 : 2) + (p.cropKey == cropKey ? 0 : 1);
  mine.sort((a, b) {
    final r = rank(a).compareTo(rank(b));
    return r != 0 ? r : (b.createdAt ?? DateTime(0)).compareTo(a.createdAt ?? DateTime(0));
  });
  return mine.first;
}
