import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:nanini_app/capture_app/capture_store.dart';
import 'package:nanini_app/capture_app/flows/production_flow.dart';
import 'package:nanini_app/capture_app/ref_data.dart';
import 'package:nanini_app/core/formatters.dart';
import 'package:nanini_app/features/capture/capture_models.dart';
import 'package:nanini_app/features/capture/captured_review_screen.dart' show captureDetailLines;
import 'package:nanini_app/features/employees/employees_models.dart';
import 'package:nanini_app/features/production/application_form.dart';
import 'package:nanini_app/features/production/chemical_finder.dart';
import 'package:nanini_app/features/production/farm_map.dart';
import 'package:nanini_app/features/production/fields_tab.dart';
import 'package:nanini_app/features/production/orders.dart';
import 'package:nanini_app/features/production/production_data.dart';
import 'package:nanini_app/features/production/production_home_screen.dart';
import 'package:nanini_app/features/production/production_models.dart';
import 'package:nanini_app/features/production/instruction_pdf.dart';
import 'package:nanini_app/features/production/label_uses.dart';
import 'package:nanini_app/features/production/production_pdf.dart';
import 'package:nanini_app/features/production/production_repository.dart';
import 'package:nanini_app/features/production/spray_reports.dart';
import 'package:nanini_app/features/production/stock_tab.dart';
import 'package:nanini_app/theme/nanini_theme.dart';
import 'package:provider/provider.dart';

// Made-up farm, blocks, products and people.
final _blocks = [
  ProductionBlock(id: 'b1', farmId: 'f1', name: 'Block 3', kind: 'block', areaHa: 2),
  ProductionBlock(id: 'b2', farmId: 'f1', name: 'Nethouse 1', kind: 'nethouse', areaHa: 0.5),
];
final _plantings = [Planting(id: 'pl1', blockId: 'b1', crop: 'Peppers', variety: 'Test Red', plantedOn: '2026-09-01', seedSource: 'Test Nursery', seedBatch: 'B-77')];
final _products = [
  AgroProduct(id: 'c1', kind: 'chemical', name: 'Testacide 500 SC', activeIngredient: 'testazole 500 g/L', registrationNo: 'L0001', unit: 'L', phiDays: 7, reiHours: 24, crops: 'Peppers, tomatoes'),
  AgroProduct(id: 'c2', kind: 'chemical', name: 'Weedaway', unit: 'L', phiDays: 14, crops: 'Maize'),
  AgroProduct(id: 'fz1', kind: 'fertilizer', name: 'LAN 28', unit: 'kg', nPct: 28, organic: false),
  AgroProduct(id: 'fz2', kind: 'fertilizer', name: '2:3:4 (30)', unit: 'kg', nPct: 6.7, pPct: 10, kPct: 13.3, organic: false),
];

ProductionData _data({List<AgroApplication> apps = const [], List<StockMove> moves = const []}) => ProductionData(listen: false)
  ..set(
    farms: [Farm(id: 'f1', name: 'Testfarm')],
    employees: [Employee(id: 'e1', firstName: 'Anna', lastName: 'Test', farmId: 'f1')],
    blocks: _blocks,
    plantings: _plantings,
    products: _products,
    moves: moves,
    applications: apps,
  );

AgroApplication _spray({String id = 'a1', String date = '2026-12-10', String? endDate, String? harvestDate, double qty = 3}) => AgroApplication(
      id: id,
      kind: 'spray',
      farmId: 'f1',
      blockId: 'b1',
      plantingId: 'pl1',
      date: date,
      endDate: endDate,
      startTime: '07:30',
      endTime: '09:00',
      areaHa: 2,
      waterL: 1000,
      target: 'Aphids',
      equipment: 'Boom sprayer',
      operatorName: 'Anna Test',
      recommendedBy: 'T. Adviser',
      weather: 'Calm, 24 C',
      safetyWear: '1,2,5',
      harvestDate: harvestDate,
      products: [AppProduct(applicationId: id, productId: 'c1', quantity: qty, batchNo: 'X1')],
    );

AgroApplication _fert(String id, String date, List<(String, double)> lines) => AgroApplication(
      id: id,
      kind: 'fertilizer',
      farmId: 'f1',
      blockId: 'b1',
      plantingId: 'pl1',
      date: date,
      areaHa: 2,
      method: 'Broadcast',
      operatorName: 'Anna Test',
      recommendedBy: 'T. Adviser',
      products: [for (final (p, q) in lines) AppProduct(applicationId: id, productId: p, quantity: q)],
    );

/// Hands out a made-up label PDF.
class _LabelRepo extends ProductionRepository {
  final downloaded = <String>[];
  @override
  Future<Uint8List> downloadLabel(String path) async {
    downloaded.add(path);
    return Uint8List.fromList(List.filled(10, 0));
  }
}

class _InstructionRepo extends ProductionRepository {
  final saved = <AgroInstruction>[];
  @override
  Future<void> saveInstruction(AgroInstruction i) async => saved.add(i);
}

class _ReportRepo extends ProductionRepository {
  final kept = <(SprayReportCopy, int)>[];
  @override
  Future<void> keepSprayReport(SprayReportCopy c, Uint8List pdf) async => kept.add((c, pdf.length));
}

class _OrderRepo extends ProductionRepository {
  final saved = <AgroOrder>[];
  @override
  Future<AgroOrder> saveOrder(AgroOrder o) async {
    final n = AgroOrder.fromJson({...o.toRow(), 'id': 'o${saved.length + 1}', 'no': saved.length + 1});
    saved.add(n);
    return n;
  }
}

AgroInstruction _instruction({String id = 'i1', String status = 'open'}) => AgroInstruction(
      id: id,
      kind: 'spray',
      farmId: 'f1',
      blockId: 'b1',
      plantingId: 'pl1',
      plannedOn: '2026-12-23',
      areaHa: 2,
      target: 'Aphids',
      equipment: 'Jacto Condor M12 Spray - 800L',
      waterL: 600,
      operatorId: 'e1',
      operatorName: 'Anna Test',
      recommendedBy: 'Test Manager',
      products: [AppProduct(productId: 'c1', quantity: 3)],
      status: status,
    );

int _pages(List<int> bytes) => RegExp(r'/Type\s*/Page[^s]').allMatches(String.fromCharCodes(bytes)).length;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('A drawn 100 m x 100 m block is 1 ha', () {
    // ~100 m: 0.0009 degrees of latitude; longitude scaled at -23.9.
    const lat = -23.9, lng = 29.45;
    final dLat = 100 / 111320, dLng = 100 / (111320 * 0.9143);
    final square = [const LatLng(lat, lng), LatLng(lat + dLat, lng), LatLng(lat + dLat, lng + dLng), LatLng(lat, lng + dLng)];
    expect(polygonAreaHa(square), closeTo(1, 0.02));
    expect(pointInPolygon(LatLng(lat + dLat / 2, lng + dLng / 2), square), isTrue);
    expect(pointInPolygon(LatLng(lat - dLat, lng), square), isFalse);
  });

  test('Stock card: received less sprayed, a count sets the balance and shows the difference', () {
    final moves = [
      StockMove(id: 'm1', farmId: 'f1', productId: 'c1', date: '2026-12-01', kind: 'received', quantity: 10, orderDate: '2026-11-25'),
      StockMove(id: 'm2', farmId: 'f1', productId: 'c1', date: '2026-12-15', kind: 'count', quantity: 6),
    ];
    final card = stockCard('f1', 'c1', moves, [_spray()]);
    expect([for (final l in card) l.balance], [10, 7, 6]);
    expect(card.last.difference, -1);
    final shed = shedStock('f1', 'chemical', _products, moves, [_spray()]);
    expect(shed.firstWhere((s) => s.product.id == 'c1').book, 6);
  });

  test('Withholding counts from the last spray day; harvest inside it is flagged', () {
    final products = {for (final p in _products) p.id: p};
    expect(earliestHarvest(_spray(), products), '2026-12-17');
    expect(earliestHarvest(_spray(endDate: '2026-12-12'), products), '2026-12-19');
    expect(reEntryHours(_spray(), products), 24);
    expect(withholdingOn('b1', '2026-12-15', [_spray()], products), hasLength(1));
    expect(withholdingOn('b1', '2026-12-17', [_spray()], products), isEmpty);
    expect(withholdingOn('b2', '2026-12-15', [_spray()], products), isEmpty);
    expect(_spray().safetyNumbers, [1, 2, 5]);
  });

  test('N, P and K from the fertilizer analysis', () {
    final products = {for (final p in _products) p.id: p};
    final k = nutrientsKg(_fert('f', '2026-12-01', [('fz1', 100), ('fz2', 200)]), products);
    expect(k.n, closeTo(28 + 13.4, 0.001));
    expect(k.p, closeTo(20, 0.001));
    expect(k.k, closeTo(26.6, 0.001));
  });

  test('A spray captured on the phone becomes an application with its rate and safety wear', () {
    final e = CaptureEntry(
      id: 'ce1',
      module: CaptureModule.spray,
      summary: 'Spray',
      capturedAt: DateTime(2026, 12, 10),
      deviceName: 'Test phone',
      payload: {
        'block_id': 'b1',
        'block_name': 'Block 3',
        'crop': 'Peppers',
        'date': '2026-12-10',
        'target': 'Aphids',
        'water_l': 800,
        'safety_wear': '1,5,6',
        'employee_id': 'e1',
        'employee_name': 'Anna Test',
        'products': [
          {'product_id': 'c1', 'product_name': 'Testacide 500 SC', 'unit': 'L', 'quantity': 4},
        ],
      },
    );
    final a = applicationFromCapture(e, blocks: _blocks, plantings: _plantings, products: _products);
    expect(a.kind, 'spray');
    expect(a.plantingId, 'pl1');
    expect(a.safetyNumbers, [1, 5, 6]);
    expect(a.products.single.rate, 2);
    expect(a.products.single.rateUnit, 'L/ha');
    expect(a.captureEntryId, 'ce1');
    final lines = captureDetailLines(e);
    expect(lines, contains('Testacide 500 SC: 4 L'));
    expect(lines, contains('Safety wear: Goggles, Gloves, Boots'));
  });

  test('The printed records: spray and fertilizer report per crop (month totals), stock sheets, approved list', () async {
    final data = _data(
      apps: [
        _spray(harvestDate: '2026-12-20'),
        _spray(id: 'a2', date: '2026-12-12', qty: 2),
        _fert('f1a', '2026-11-20', [('fz1', 100)]),
        _fert('f1b', '2026-12-01', [('fz1', 100), ('fz2', 200)]),
      ],
      moves: [
        StockMove(id: 'm1', farmId: 'f1', productId: 'c1', date: '2026-11-01', kind: 'received', quantity: 10, orderDate: '2026-10-28', invoiceNo: 'INV1'),
        StockMove(id: 'm2', farmId: 'f1', productId: 'fz1', date: '2026-11-01', kind: 'received', quantity: 500),
        StockMove(id: 'm3', farmId: 'f1', productId: 'c1', date: '2026-12-15', kind: 'count', quantity: 5),
      ],
    );
    final out = Platform.environment['PRODUCTION_OUT'];
    Future<int> save(String name, Future<dynamic> doc) async {
      final bytes = await (await doc).save() as List<int>;
      if (out != null) File('$out/$name.pdf').writeAsBytesSync(bytes);
      return _pages(bytes);
    }

    final crop = _plantings.first;
    expect(await save('spray', buildPlantingSprayReport(data: data, farmName: 'Testfarm', planting: crop, today: '2026-12-31')), 1);
    expect(await save('fertilizer', buildPlantingFertilizerReport(data: data, farmName: 'Testfarm', planting: crop, today: '2026-12-31')), 1);
    // Planting to today: the November and December fertilizers both in.
    expect(plantingFeedings(data.applications, data.productsById, crop, '2026-12-31').map((a) => a.id), ['f1a', 'f1b']);
    // A sheet per product that had stock: Testacide and LAN.
    expect(await save('chem_stock', buildStockSheet(data: data, farmId: 'f1', farmName: 'Testfarm', kind: 'chemical', from: '2026-12-01', to: '2026-12-31')), 1);
    expect(await save('fert_stock', buildStockSheet(data: data, farmId: 'f1', farmName: 'Testfarm', kind: 'fertilizer', from: '2026-11-01', to: '2026-12-31')), 2);
    expect(await save('approved', buildApprovedChemicals(data: data, farmName: 'Testfarm')), 1);
    // A crop with nothing on it: still one sheet, saying so.
    final old = Planting(id: 'old', blockId: 'b1', crop: 'Peppers', plantedOn: '2025-01-01', harvestEnd: '2025-01-31');
    expect(await save('none', buildPlantingSprayReport(data: data, farmName: 'Testfarm', planting: old)), 1);
    expect(await save('none_fert', buildPlantingFertilizerReport(data: data, farmName: 'Testfarm', planting: old)), 1);
    expect(ProductionDocs.spray, 'REC-FV-32.02');
  });

  test('Elements applied: N, P, K and the micro elements from each product\'s analysis', () {
    final zinc = AgroProduct(id: 'zn', kind: 'fertilizer', name: 'Zinc mix', unit: 'kg', nPct: 10, elements: {'Zn': 5, 'B': 0.5});
    final products = {for (final p in [..._products, zinc]) p.id: p};
    final kg = elementsKg([
      _fert('x1', '2026-12-01', [('fz1', 100)]),
      _fert('x2', '2026-12-05', [('zn', 20)]),
    ], products);
    expect(kg.keys.toList(), ['N', 'Zn', 'B']);
    expect(kg['N'], closeTo(28 + 2, 0.001));
    expect(kg['Zn'], closeTo(1, 0.001));
    expect(kg['B'], closeTo(0.1, 0.001));
    final back = AgroProduct.fromJson({'id': 'zn', 'kind': 'fertilizer', 'name': 'Zinc mix', ...zinc.toRow()});
    expect(AgroProduct.fromJson({'id': 'o1', 'kind': 'fertilizer', 'name': 'POTASSIUM SULPHATE GRAN 50KG', 'supplier': 'Omnia'}).toRow()['supplier'], 'Omnia');
    expect(back.elements, {'Zn': 5, 'B': 0.5});
  });

  testWidgets('Fertilizer: the N, P, K and elements report per crop, planting to last harvest', (tester) async {
    final data = _data(apps: [
      _fert('x1', '2026-12-01', [('fz1', 100)]),
      _fert('x2', '2026-12-05', [('fz2', 200)]),
    ]);
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: NutrientReportPage(data: data, farmId: 'f1', farmName: 'Testfarm')));
    await tester.pumpAndSettle();
    expect(find.text('Block 3 -- ${_plantings.first.label}'), findsOneWidget);
    expect(find.textContaining('Planted 1 Sep 2026'), findsOneWidget);
    expect(find.textContaining('2 applications'), findsOneWidget);
    // N: 28 + 13.4 kg on 2 ha.
    expect(find.text('41.4 kg'), findsOneWidget);
    expect(find.text('20.7 kg/ha'), findsOneWidget);
    expect(find.text('P'), findsOneWidget);
    expect(find.text('K'), findsOneWidget);
    expect(find.text('Zn'), findsNothing);
  });

  test('Gypsum (Kalkor) is a fertilizer but not in the shed: no stock for it', () {
    final gypsum = AgroProduct(id: 'gy', kind: 'fertilizer', name: 'Phokeng Gips / Gypsum Bulk', unit: 'kg', inShed: false, price: 0.395);
    final moves = [StockMove(id: 'm', farmId: 'f1', productId: 'fz1', date: '2026-12-01', kind: 'received', quantity: 100)];
    final shed = shedStock('f1', 'fertilizer', [..._products, gypsum], moves, const []);
    expect(shed.map((s) => s.product.id), isNot(contains('gy')));
    expect(AgroProduct.fromJson({'id': 'gy', 'kind': 'fertilizer', 'name': 'x', 'in_shed': false}).inShed, isFalse);
    expect(applicationCost(_fert('g', '2026-12-01', [('gy', 34600)]), {'gy': gypsum}).total, closeTo(13667, 0.01));
    // Its Ca and S (from its analysis) count in the elements applied, though it isn't in the shed.
    final analysed = AgroProduct(id: 'gy', kind: 'fertilizer', name: 'Gypsum', unit: 'kg', inShed: false, elements: {'Ca': 20, 'S': 15});
    final kg = elementsKg(feedingApplications([_fert('g', '2026-12-01', [('gy', 1000)])], {'gy': analysed}), {'gy': analysed});
    expect(kg, {'Ca': 200, 'S': 150});
  });

  test('Price of an application: the amounts applied at the products\' prices; foliar feeds count as fertilizer', () {
    final priced = {
      for (final p in [
        AgroProduct(id: 'c1', kind: 'chemical', name: 'Testacide 500 SC', unit: 'L', price: 45),
        AgroProduct(id: 'gk', kind: 'chemical', name: 'GATSKOP 1L', unit: 'L', price: 90, nPct: 5, elements: {'Zn': 2}),
        AgroProduct(id: 'fz1', kind: 'fertilizer', name: 'LAN 28', unit: 'kg', nPct: 28),
      ])
        p.id: p,
    };
    final spray = _spray(qty: 3).withProducts([AppProduct(productId: 'c1', quantity: 3), AppProduct(productId: 'gk', quantity: 2)]);
    final c = applicationCost(spray, priced);
    expect(c.total, 3 * 45 + 2 * 90);
    expect(c.unpriced, isEmpty);
    final f = applicationCost(_fert('x', '2026-12-01', [('fz1', 100)]), priced);
    expect(f.total, 0);
    expect(f.unpriced, ['LAN 28']);
    expect(priced['gk']!.isFoliarFeed, isTrue);
    expect(priced['c1']!.isFoliarFeed, isFalse);
    // The spray's foliar feed counts: only its line.
    final feeding = feedingApplications([spray, _fert('x', '2026-12-01', [('fz1', 100)])], priced);
    expect(feeding, hasLength(2));
    expect(feeding.first.products.single.productId, 'gk');
    final kg = elementsKg(feeding, priced);
    expect(kg['N'], closeTo(0.1 + 28, 0.001));
    expect(kg['Zn'], closeTo(0.04, 0.001));
  });

  test('A pivot drawn as a circle: 300 m radius is about 28.3 ha', () {
    final c = circlePoints(const LatLng(-23.79, 29.44), 300);
    expect(c, hasLength(72));
    expect(polygonAreaHa(c), closeTo(3.14159 * 300 * 300 / 10000, 0.1));
    expect(pointInPolygon(const LatLng(-23.79, 29.44), c), isTrue);
  });

  testWidgets('Drawing a pivot: tap the centre, type the radius, save the circle', (tester) async {
    tester.view.physicalSize = const Size(1400, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    List<LatLng>? saved;
    await tester.pumpWidget(MaterialApp(
      theme: NaniniTheme.light,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async => saved = await Navigator.of(context).push<List<LatLng>>(
                MaterialPageRoute(builder: (_) => const BlockDrawPage(name: 'Pivot 1', kind: 'field', tiles: false, centre: LatLng(-23.79, 29.44)))),
            child: const Text('draw'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('draw'));
    await tester.pumpAndSettle();
    // Satellite only: no Map / Satellite switch.
    expect(find.text('Satellite'), findsNothing);
    await tester.tap(find.text('Circle (pivot)'));
    await tester.pumpAndSettle();
    expect(find.text('Tap the centre of the pivot.'), findsOneWidget);
    await tester.tapAt(const Offset(700, 300));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('draw_radius')), '300');
    await tester.pumpAndSettle();
    expect(find.textContaining('Radius 300 m'), findsOneWidget);
    await tester.tap(find.byKey(const Key('draw_save')));
    await tester.pumpAndSettle();
    expect(saved, hasLength(72));
    expect(polygonAreaHa(saved!), closeTo(28.27, 0.2));
  });

  test('Each farm\'s map opens on the farm (when its point is known)', () {
    expect(farmPoint('Limpopodraai'), const LatLng(-23.355041661264437, 27.578083324438964));
    expect(farmPoint('Farm Limpopodraai - Stockpoort'), isNotNull);
    expect(farmPoint('Haaskraal'), const LatLng(-22.915568686018542, 28.09370030110356));
    expect(farmPoint('Doornbult'), const LatLng(-23.790491850960464, 29.440924096864556));
    expect(farmPoint('Testfarm'), isNull);
  });

  test('Only Doornbult is GLOBALG.A.P. registered', () async {
    expect(isGlobalGapFarm('Doornbult'), isTrue);
    expect(isGlobalGapFarm('Haaskraal'), isFalse);
    expect(isGlobalGapFarm('Limpopodraai'), isFalse);
    final out = Platform.environment['PRODUCTION_OUT'];
    for (final farm in ['Doornbult', 'Haaskraal']) {
      final bytes = await (await buildPlantingSprayReport(data: _data(apps: [_spray()]), farmName: farm, planting: _plantings.first, today: '2026-12-31')).save();
      if (out != null) File('$out/spray_$farm.pdf').writeAsBytesSync(bytes);
    }
  });

  Future<void> pumpHub(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(1600, 1100);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: Scaffold(body: child)));
    await tester.pumpAndSettle();
  }

  testWidgets('Spray tab: the month\'s sprays and the ones without a harvest date', (tester) async {
    final data = _data(apps: [_spray(date: toMonthDay(0)), _spray(id: 'a2', date: toMonthDay(0), harvestDate: toMonthDay(0))]);
    await pumpHub(tester, RegisterTab(data: data, farmId: 'f1', farmName: 'Testfarm', kind: 'spray'));
    expect(find.textContaining('Block 3'), findsNWidgets(2));
    expect(find.text('1 spray has no actual harvest date yet.'), findsOneWidget);
    // No print for a period: the reports run per crop, planting to last harvest.
    expect(find.byKey(const Key('print_spray')), findsNothing);
    expect(find.byKey(const Key('spray_reports')), findsOneWidget);
    expect(find.byKey(const Key('chemical_finder')), findsOneWidget);
  });

  testWidgets('Fertilizer tab: reports per crop, no print for a period', (tester) async {
    await pumpHub(tester, RegisterTab(data: _data(apps: [_fert('x1', toMonthDay(0), [('fz1', 100)])]), farmId: 'f1', farmName: 'Testfarm', kind: 'fertilizer'));
    expect(find.byKey(const Key('print_fertilizer')), findsNothing);
    expect(find.byKey(const Key('fertilizer_reports')), findsOneWidget);
    expect(find.byKey(const Key('nutrient_report')), findsOneWidget);
    expect(find.byKey(const Key('chemical_finder')), findsNothing);
  });

  testWidgets('Stock tab: the shed\'s products with their book stock', (tester) async {
    final data = _data(apps: [_spray()], moves: [StockMove(id: 'm1', farmId: 'f1', productId: 'c1', date: '2026-12-01', kind: 'received', quantity: 10)]);
    await pumpHub(tester, StockTab(data: data, farmId: 'f1', farmName: 'Testfarm'));
    expect(find.text('Testacide 500 SC'), findsOneWidget);
    expect(find.textContaining('7 L'), findsWidgets);
  });

  test('Fertilizer bags: the bag size from the name, the stock in bags', () {
    AgroProduct f(String name, {String kind = 'fertilizer', String unit = 'kg'}) => AgroProduct(id: 'x', kind: kind, name: name, unit: unit);
    expect(f('MG SULPHATE 25KG Specialities').bagKg, 25);
    expect(f('2:3:4(30)+0,50%Zn 50KG Granulars').bagKg, 50);
    expect(f('LAN 28').bagKg, isNull);
    expect(f('Bacstim 100 20Lit Specialities', unit: 'L').bagKg, isNull);
    expect(f('KICKBACK 700 WP 5KG', kind: 'chemical').bagKg, isNull);
    expect(fmtBags(500, 50), '10 x 50 kg');
    expect(fmtBags(1237.5, 50), '24 x 50 kg + 37.5 kg');
    expect(fmtBags(25, 25), '1 x 25 kg');
    expect(fmtBags(20, 50), 'open bag 20 kg');
    expect(fmtBags(0, 50), isNull);
    expect(fmtBags(-50, 50), isNull);
  });

  testWidgets('Fertilizer shed: the book stock in bags as well', (tester) async {
    final bagged = AgroProduct(id: 'fz3', kind: 'fertilizer', name: '1:0:1(36) 50KG Granulars', unit: 'kg');
    final data = ProductionData(listen: false)
      ..set(farms: [Farm(id: 'f1', name: 'Testfarm')], employees: const [], blocks: _blocks, plantings: _plantings, products: [..._products, bagged],
          moves: [StockMove(id: 'm1', farmId: 'f1', productId: 'fz3', date: '2026-12-01', kind: 'received', quantity: 1000)],
          applications: [_fert('f', '2026-12-05', [('fz3', 500)])]);
    await pumpHub(tester, StockTab(data: data, farmId: 'f1', farmName: 'Testfarm'));
    await tester.tap(find.text('Fertilizer shed'));
    await tester.pumpAndSettle();
    expect(find.text('1:0:1(36) Granulars'), findsOneWidget); // the bag size shows with the stock
    expect(find.text('500 kg'), findsOneWidget);
    expect(find.text('(10 x 50 kg)'), findsOneWidget);
  });

  testWidgets('Chemical shed: clicking a chemical opens its label; none yet: upload it; the stock card from the tile', (tester) async {
    final labelled = AgroProduct(id: 'c3', kind: 'chemical', name: 'Labelcide 250 EC', unit: 'L', labelPath: 'c3/x.pdf', labelName: 'Labelcide label.pdf');
    final repo = _LabelRepo();
    final data = ProductionData(repo: repo, listen: false)
      ..set(farms: [Farm(id: 'f1', name: 'Testfarm')], employees: const [], blocks: _blocks, plantings: _plantings, products: [..._products, labelled],
          moves: [
            StockMove(id: 'm1', farmId: 'f1', productId: 'c1', date: '2026-12-01', kind: 'received', quantity: 10),
            StockMove(id: 'm2', farmId: 'f1', productId: 'c3', date: '2026-12-01', kind: 'received', quantity: 5),
          ],
          applications: const []);
    await pumpHub(tester, StockTab(data: data, farmId: 'f1', farmName: 'Testfarm'));
    expect(find.text('No label yet'), findsNWidgets(2)); // Testacide and Weedaway
    expect(find.text('Click for the label'), findsOneWidget);
    // No label: asks to upload one.
    await tester.tap(find.text('Testacide 500 SC'));
    await tester.pumpAndSettle();
    expect(find.text('No label for Testacide 500 SC yet'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    // The label.
    await tester.tap(find.text('Labelcide 250 EC'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('label_view')), findsOneWidget);
    expect(repo.downloaded, ['c3/x.pdf']);
    expect(find.text('Replace label'), findsOneWidget);
    await tester.tap(find.byKey(const Key('label_stock_card')));
    await tester.pumpAndSettle();
    expect(find.byType(StockCardPage), findsOneWidget);
    Navigator.of(tester.element(find.byType(StockCardPage))).pop();
    await tester.pumpAndSettle();
    // The stock card straight from the tile.
    await tester.tap(find.byKey(const Key('stock_card_c1')));
    await tester.pumpAndSettle();
    expect(find.byType(StockCardPage), findsOneWidget);
    expect(AgroProduct.fromJson({'id': 'x', 'kind': 'chemical', 'name': 'x', 'label_path': 'x/y.pdf'}).hasLabel, isTrue);
    expect(labelled.toRow().containsKey('label_path'), isFalse);
  });

  testWidgets('Chemical shed: the pack sizes are one product, under one name', (tester) async {
    expect(shedName('GATSKOP 20L'), 'GATSKOP');
    expect(shedName('ALLBUFF-484SL-20L-ZA'), 'ALLBUFF-484SL-ZA');
    expect(shedName('KICKBACK 700 WP 5KG'), 'KICKBACK 700 WP');
    expect(shedName('Testacide 500 SC'), 'Testacide 500 SC');
    expect(shedName('TESTURAN 100G 25KG'), 'TESTURAN 100G'); // the G is its name (granules)
    expect(shedName('Testuran 100G'), 'Testuran 100G');
    expect(shedName('TESTACE 750 SP 750G'), 'TESTACE 750 SP');
    expect(productBaseName('TESTURAN 100G 25KG'), productBaseName('Testuran 100G'));
    final small = AgroProduct(id: 'g1', kind: 'chemical', name: 'GATSKOP 1L', unit: 'L');
    final big = AgroProduct(id: 'g20', kind: 'chemical', name: 'GATSKOP 20L', unit: 'L', labelPath: 'g20/l.pdf');
    final products = [..._products, small, big];
    expect(packIds(small, products), {'g1', 'g20'});
    expect(packIds(_products.first, products), {'c1'});
    expect(shedProduct(small, products).id, 'g20'); // the one with the label
    final moves = [
      StockMove(id: 'm1', farmId: 'f1', productId: 'g1', date: '2026-12-01', kind: 'received', quantity: 4),
      StockMove(id: 'm2', farmId: 'f1', productId: 'g20', date: '2026-12-02', kind: 'received', quantity: 40),
    ];
    final spray = AgroApplication(id: 's', kind: 'spray', farmId: 'f1', blockId: 'b1', date: '2026-12-03',
        products: [AppProduct(applicationId: 's', productId: 'g1', quantity: 2)]);
    final shed = shedStock('f1', 'chemical', products, moves, [spray]);
    final g = shed.singleWhere((r) => r.ids.contains('g1'));
    expect(g.name, 'GATSKOP');
    expect(g.book, 42);
    expect(shed.where((r) => r.name == 'GATSKOP').length, 1);
    final data = ProductionData(listen: false)
      ..set(farms: [Farm(id: 'f1', name: 'Testfarm')], employees: const [], blocks: _blocks, plantings: _plantings, products: products, moves: moves, applications: [spray]);
    await pumpHub(tester, StockTab(data: data, farmId: 'f1', farmName: 'Testfarm'));
    expect(find.text('GATSKOP'), findsOneWidget);
    expect(find.text('GATSKOP 1L'), findsNothing);
    expect(find.text('42 L'), findsOneWidget);
    // Received: one GATSKOP to pick.
    await tester.tap(find.byKey(const Key('stock_receive')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('move_product')));
    await tester.pumpAndSettle();
    expect(find.text('GATSKOP'), findsWidgets);
    expect(find.text('GATSKOP 20L'), findsNothing);
  });

  testWidgets('Fields on a phone: after tapping a block, a swipe on its card scrolls down to the buttons', (tester) async {
    final data = _data();
    await pumpHub(tester, FieldsTab(data: data, farmId: 'f1', mapTiles: false));
    tester.view.physicalSize = const Size(390, 700);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Block 3').last);
    await tester.pumpAndSettle();
    final panel = find.byType(BlockPanel);
    double bottom() => tester.getBottomLeft(panel).dy;
    expect(bottom(), greaterThan(700)); // its last buttons: off the screen
    await tester.dragFrom(Offset(195, tester.getTopLeft(panel).dy + 60), const Offset(0, -600)); // a swipe on the card
    await tester.pumpAndSettle();
    expect(bottom(), lessThanOrEqualTo(700)); // on the screen now
  });

  testWidgets('Chemical shed: grouped by type -- fungicides, insecticides, herbicides, foliar fertilizers, other, not set', (tester) async {
    final products = [
      AgroProduct(id: 't1', kind: 'chemical', name: 'Testkill', chemType: 'insecticide'),
      AgroProduct(id: 't2', kind: 'chemical', name: 'Testfung', chemType: 'fungicide'),
      AgroProduct(id: 't3', kind: 'chemical', name: 'Testweed', chemType: 'herbicide'),
      AgroProduct(id: 't4', kind: 'chemical', name: 'Testfeed', kPct: 5.67, elements: const {'Ca': 3.33}), // elements, no type: foliar
      AgroProduct(id: 't5', kind: 'chemical', name: 'Testkelp', chemType: 'foliar'),
      AgroProduct(id: 't6', kind: 'chemical', name: 'Testwet', chemType: 'other'),
      AgroProduct(id: 't7', kind: 'chemical', name: 'Testnew'),
    ];
    expect(products[3].shedGroup, 'foliar');
    expect(products[6].shedGroup, isNull);
    final data = ProductionData(listen: false)
      ..set(farms: [Farm(id: 'f1', name: 'Testfarm')], employees: const [], blocks: _blocks, plantings: _plantings, products: products, moves: const [], applications: const []);
    await pumpHub(tester, StockTab(data: data, farmId: 'f1', farmName: 'Testfarm'));
    tester.view.physicalSize = const Size(1400, 6000); // every group on screen
    await tester.pumpAndSettle();
    double y(Finder f) => tester.getTopLeft(f).dy;
    final heads = [for (final t in ['fungicide', 'insecticide', 'herbicide', 'foliar', 'other', 'none']) find.byKey(Key('shed_group_$t'))];
    for (final h in heads) {
      expect(h, findsOneWidget);
    }
    for (var i = 1; i < heads.length; i++) {
      expect(y(heads[i - 1]), lessThan(y(heads[i])));
    }
    expect(find.text('Foliar fertilizers (2)'), findsOneWidget);
    expect(find.text('Type not set (1)'), findsOneWidget);
    for (final (name, i) in [('Testfung', 0), ('Testkill', 1), ('Testweed', 2), ('Testfeed', 3), ('Testkelp', 3), ('Testwet', 4), ('Testnew', 5)]) {
      expect(y(find.text(name)), greaterThan(y(heads[i])), reason: name);
      if (i + 1 < heads.length) expect(y(find.text(name)), lessThan(y(heads[i + 1])), reason: name);
    }
  });

  test('A chemical\'s type: read, and saved once the database has it', () {
    final p = AgroProduct.fromJson({'id': 'x', 'kind': 'chemical', 'name': 'Testfung 250 SC', 'chem_type': 'fungicide'});
    expect(p.chemType, 'fungicide');
    expect(p.chemTypeColumn, isTrue);
    expect(p.toRow()['chem_type'], 'fungicide');
    final old = AgroProduct.fromJson({'id': 'y', 'kind': 'chemical', 'name': 'Testold'});
    expect(old.toRow().containsKey('chem_type'), isFalse); // the column isn't there yet
    final cleared = AgroProduct.fromJson({'id': 'z', 'kind': 'chemical', 'name': 'Testz', 'chem_type': null});
    expect(cleared.toRow().containsKey('chem_type'), isTrue);
  });

  testWidgets('Chemical form: has the type', (tester) async {
    final data = _data();
    await pumpHub(tester, Builder(builder: (context) => TextButton(onPressed: () => showProductForm(context, data, kind: 'chemical', existing: _products.firstWhere((p) => p.isChemical)), child: const Text('go'))));
    await tester.tap(find.text('go'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('product_chem_type')), findsOneWidget);
    expect(find.text('Not set'), findsOneWidget);
  });

  testWidgets('Spray form: the safety wear is needed; the label check warns for a crop not on it', (tester) async {
    final data = _data();
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: ApplicationForm(data: data, kind: 'spray', farmId: 'f1', blockId: 'b1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('app_product_0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Weedaway').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('app_qty_0')), '2');
    await tester.pumpAndSettle();
    expect(find.textContaining('not registered for Peppers'), findsOneWidget);
    expect(find.textContaining('Withholding period: harvest from'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('app_operator')), 'Anna Test');
    // The sprayer from the list.
    await tester.tap(find.byKey(const Key('app_equipment')));
    await tester.pumpAndSettle();
    for (final s in kSprayers) {
      expect(find.text(s), findsWidgets);
    }
    await tester.tap(find.text('Jacto Condor M12 Spray - 800L').last);
    await tester.pumpAndSettle();
    expect(find.text('Jacto Condor M12 Spray - 800L'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('app_save')));
    await tester.tap(find.byKey(const Key('app_save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('the safety wear'), findsOneWidget);
  });

  testWidgets('Fertilizer broadcast: the spreader from the list; the Vicon RO-M setup at 18 m and 7 km/h', (tester) async {
    expect(spreadKgPerMin(200), closeTo(42, 0.0001)); // 200 x 18 x 7 / 600
    final data = _data();
    tester.view.physicalSize = const Size(1400, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: ApplicationForm(data: data, kind: 'fertilizer', farmId: 'f1', blockId: 'b1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app_spreader')), findsNothing);
    await tester.tap(find.text('How it went on'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Broadcast').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('app_spreader')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(kViconRoM).last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('app_product_0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('LAN 28').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('app_qty_0')), '400'); // on Block 3's 2 ha: 200 kg/ha
    await tester.pumpAndSettle();
    final setup = tester.widget<Text>(find.descendant(of: find.byKey(const Key('spread_setup')), matching: find.byType(Text)).first).data!;
    expect(setup, contains('18 m wide at 7 km/h'));
    expect(setup, contains('LAN 28: 200 kg/ha -- 42 kg a minute must come out'));
  });

  testWidgets('Phone: a spray with two chemicals, safety wear and who sprayed', (tester) async {
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final store = CaptureStore.forTest(RefData(
      farms: const [RefItem('f1', 'Testfarm')],
      people: const [RefPerson(id: 'e1', name: 'Anna Test', farmId: 'f1')],
      groups: const [],
      tanks: const [],
      vehicles: const [],
      activities: const [],
      shopItems: const [],
      blocks: const [RefBlock(id: 'b1', name: 'Block 3', farmId: 'f1', kind: 'block', crop: 'Peppers Test Red', plantingId: 'pl1')],
      agroProducts: const [RefAgroProduct(id: 'c1', name: 'Testacide 500 SC', kind: 'chemical'), RefAgroProduct(id: 'c2', name: 'Weedaway', kind: 'chemical'), RefAgroProduct(id: 'fz1', name: 'LAN 28', kind: 'fertilizer', unit: 'kg')],
    ));
    await tester.pumpWidget(ChangeNotifierProvider.value(value: store, child: const MaterialApp(home: ProductionFlow())));
    await tester.pumpAndSettle();
    Future<void> tap(String t) async {
      final f = find.text(t, findRichText: true);
      await tester.ensureVisible(f.first);
      await tester.tap(f.first);
      await tester.pumpAndSettle();
    }

    await tap('SPRAY (CHEMICAL)');
    await tap('TODAY');
    await tap('Block 3');
    // Only chemicals for a spray.
    expect(find.text('LAN 28'), findsNothing);
    await tap('Testacide 500 SC');
    await tap('4');
    await tap('NEXT');
    await tap('YES, ADD ANOTHER');
    await tap('Weedaway');
    await tap('1');
    await tap(',');
    await tap('5');
    await tap('NEXT');
    expect(find.text('Testacide 500 SC: 4 L'), findsOneWidget);
    await tap('NO, THAT IS ALL');
    await tester.enterText(find.byType(TextField), 'Aphids');
    await tap('NEXT');
    await tap('6');
    await tap('0');
    await tap('0');
    await tap('NEXT');
    await tap('NEXT');
    // Safety wear is needed.
    expect(find.text('What safety wear was worn?'), findsOneWidget);
    expect(find.text('Tap the safety wear that was worn'), findsOneWidget);
    ScaffoldMessenger.of(tester.element(find.byType(ProductionFlow))).removeCurrentSnackBar();
    await tester.pumpAndSettle();
    await tap('1. GOGGLES');
    await tap('5. GLOVES');
    await tap('NEXT');
    await tap('Anna Test');
    expect(find.text('Is this right?'), findsOneWidget);
    await tap('SAVE');
    expect(find.text('SAVED'), findsOneWidget);
    final e = store.queue.single;
    expect(e.module, CaptureModule.spray);
    expect(e.payload['block_id'], 'b1');
    expect(e.payload['planting_id'], 'pl1');
    expect(e.payload['safety_wear'], '1,5');
    expect(e.payload['water_l'], 600);
    expect(e.payload['employee_id'], 'e1');
    expect([for (final l in e.payload['products'] as List) (l as Map)['quantity']], [4, 1.5]);
  });

  instructionTests();
  pivotTests();
  phiTests();
  manufacturerTests();
}

void manufacturerTests() {
  test('A chemical\'s manufacturer: read, and saved once the database has it', () {
    final p = AgroProduct.fromJson({'id': 'x', 'kind': 'chemical', 'name': 'Testacide 500 SC', 'manufacturer': 'Test Crop Co'});
    expect(p.manufacturer, 'Test Crop Co');
    expect(p.toRow()['manufacturer'], 'Test Crop Co');
    expect(AgroProduct(id: 'y', kind: 'chemical', name: 'Y').toRow().containsKey('manufacturer'), isFalse);
    expect(AgroProduct.fromJson({'id': 'y', 'kind': 'chemical', 'name': 'Y', 'manufacturer': null}).toRow().containsKey('manufacturer'), isTrue);
  });

  test('The approved chemicals list has the manufacturer column', () async {
    final data = _data()..set(products: [AgroProduct(id: 'c1', kind: 'chemical', name: 'Testacide 500 SC', manufacturer: 'Test Crop Co', unit: 'L')]);
    final pdf = await (await buildApprovedChemicals(data: data, farmName: 'Testfarm')).save();
    expect(_pages(pdf), 1);
  });
}

void phiTests() {
  test('Withholding per crop: the planting\'s crop, else the product\'s PHI', () {
    final p = AgroProduct(id: 'ab', kind: 'chemical', name: 'Testmectin 18 EW', unit: 'L', phiDays: 21, phiByCrop: const {'Potatoes': 14, 'Tomatoes': 3, 'Cabbage crops (Cruciferae)': 3});
    expect(p.phiFor('Potato'), 14);
    expect(p.phiFor('Tomatoes'), 3);
    expect(p.phiFor('Cabbage'), 3);
    expect(p.phiFor('Peppers'), 21);
    final actara = AgroProduct(id: 'ac', kind: 'chemical', name: 'Test 240 SC', phiByCrop: const {'Baby peppers (chillies, piquante peppers)': 45, 'Green peppers': 41, 'Tomatoes': 28});
    expect(actara.phiFor('Peppers'), 45);
    expect(actara.phiFor('Green peppers'), 41);
    expect(p.phiFor(null), 21);
    expect(p.phiByCropText, 'Potatoes 14, Tomatoes 3, Cabbage crops (Cruciferae) 3');
    expect(AgroProduct.parsePhiByCrop('Tomatoes 3, Potatoes 14 days; Cabbage crops (Cruciferae): 3'), {'Tomatoes': 3, 'Potatoes': 14, 'Cabbage crops (Cruciferae)': 3});
    final a = AgroApplication(id: 'a', kind: 'spray', farmId: 'f1', blockId: 'b1', date: '2026-12-10', products: [AppProduct(productId: 'ab', quantity: 1)]);
    expect(earliestHarvest(a, {'ab': p}, crop: 'Tomatoes'), '2026-12-13');
    expect(earliestHarvest(a, {'ab': p}, crop: 'Potatoes'), '2026-12-24');
    // Not sent until the database has the column; then always (so it can be emptied).
    expect(p.toRow()['phi_by_crop'], isNotNull);
    expect(AgroProduct(id: 'x', kind: 'chemical', name: 'X').toRow().containsKey('phi_by_crop'), isFalse);
    expect(AgroProduct.fromJson({'id': 'x', 'kind': 'chemical', 'name': 'X', 'phi_by_crop': {}}).toRow().containsKey('phi_by_crop'), isTrue);
  });
}

void pivotTests() {
  test('Pivot loads: full bags, half each side, no load over 950 kg', () {
    final a = pivotLoads(2480, 50)!; // 1 240 kg a half -> 25 bags
    expect((a.bagsPerHalf, a.totalBags, a.totalKg), (25, 50, 2500.0));
    expect(a.loads, [13, 12]);
    expect(a.loadsText, '2 loads: 13 + 12 bags');
    final b = pivotLoads(6000, 50)!; // 60 bags a half, 19 bags (950 kg) the most a load
    expect(b.loads, [15, 15, 15, 15]);
    expect(pivotLoads(1900, 50)!.loads, [19]); // 950 kg: one load
    expect(pivotLoads(1000, 40)!.loads, [13]); // 12.5 -> 13 bags, 520 kg
    expect(pivotLoads(500, null), isNull);
    for (final l in [a, b]) {
      expect(l.loads.every((n) => n * l.bagKg <= kViconMaxKg), isTrue);
    }
  });

  testWidgets('Limpopodraai pivot, broadcast with the Vicon RO-M: the circle in two halves', (tester) async {
    tester.view.physicalSize = const Size(1400, 2800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final pivot = ProductionBlock(id: 'pv', farmId: 'lp', name: 'Pivot 1', kind: 'field', areaHa: 12.4, boundary: circlePoints(const LatLng(-23.35, 27.57), 200));
    expect(isPivot(pivot), isTrue);
    expect(isPivot(_blocks.first), isFalse);
    final data = ProductionData(listen: false)
      ..set(
        farms: [Farm(id: 'lp', name: 'Limpopodraai')],
        blocks: [pivot],
        plantings: const [],
        products: [AgroProduct(id: 'lan', kind: 'fertilizer', name: 'LAN 28 50KG', unit: 'kg', nPct: 28)],
      );
    final i = AgroInstruction(id: 'i1', kind: 'fertilizer', farmId: 'lp', blockId: 'pv', plannedOn: '2026-12-23', areaHa: 12.4, method: 'Broadcast', equipment: kViconRoM, products: [AppProduct(productId: 'lan', quantity: 2480)]);
    expect(pivotPlan(data, i.toDraft())!.single.$2!.loads, [13, 12]);
    // Not on Limpopodraai, or not the Vicon RO-M: no sketch.
    expect(pivotPlan(ProductionData(listen: false)..set(farms: [Farm(id: 'lp', name: 'Haaskraal')], blocks: [pivot], products: data.products), i.toDraft()), isNull);
    expect(pivotPlan(data, AgroInstruction(id: 'x', kind: 'fertilizer', farmId: 'lp', blockId: 'pv', plannedOn: '2026-12-23', method: 'Broadcast', equipment: 'Other spreader').toDraft()), isNull);
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: ApplicationForm(data: data, kind: 'fertilizer', farmId: 'lp', blockId: 'pv', instruction: i, asInstruction: true)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('pivot_sketch_lan')), findsOneWidget);
    expect(find.text('Load 1: 13 bags'), findsNWidgets(2));
    expect(find.text('Load 2: 12 bags'), findsNWidgets(2));
    expect(find.textContaining('25 bags a half, 50 bags in all (2500 kg)'), findsOneWidget);
    final pdf = await (await buildInstructionPdf(data: data, instruction: i, farmName: 'Limpopodraai')).save();
    expect(_pages(pdf), 1);
  });
}

void instructionTests() {
  test('An instruction reads and writes its row; as a draft it has the products', () {
    final row = _instruction().toRow();
    expect(row['planned_on'], '2026-12-23');
    expect(row['products'], [
      {'product_id': 'c1', 'quantity': 3.0, 'rate': null, 'rate_unit': null},
    ]);
    final back = AgroInstruction.fromJson({...row, 'id': 'i1', 'status': 'submitted'});
    expect(back.products.single.quantity, 3);
    expect(back.status, 'submitted');
    expect(AgroInstruction.statusLabel('submitted'), 'Done -- waiting for approval');
    final d = back.toDraft();
    expect((d.blockId, d.date, d.operatorName, d.products.single.productId), ('b1', '2026-12-23', 'Anna Test', 'c1'));
  });

  testWidgets('Instruction on a phone: worded as still to be done; Save above the navigation bar', (tester) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 2.75;
    tester.view.padding = const FakeViewPadding(top: 66, bottom: 132);
    tester.view.viewPadding = const FakeViewPadding(top: 66, bottom: 132);
    addTearDown(tester.view.reset);
    final data = _data();
    for (final kind in ['spray', 'fertilizer']) {
      await tester.pumpWidget(MaterialApp(key: Key(kind), theme: NaniniTheme.light, home: ApplicationForm(data: data, kind: kind, farmId: 'f1', blockId: 'b1', asInstruction: true)));
      await tester.pumpAndSettle();
      expect(find.text(kind == 'spray' ? 'What to spray' : 'What fertilizer to put on'), findsOneWidget);
      expect(find.text('What was sprayed'), findsNothing);
      expect(find.text('What fertilizer went on'), findsNothing);
      if (kind == 'fertilizer') {
        expect(find.widgetWithText(InputDecorator, 'How to put it on'), findsOneWidget);
        expect(find.text('Used (L / kg)'), findsNothing);
      }
      await tester.drag(find.byType(ListView).first, const Offset(0, -20000));
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byKey(const Key('app_save'))).bottom, lessThanOrEqualTo(2340 / 2.75 - 132 / 2.75));
    }
  });

  testWidgets('Hub: a new spray instruction -- no times, safety wear, weather or harvest date; saved as open', (tester) async {
    tester.view.physicalSize = const Size(1400, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _InstructionRepo();
    final data = ProductionData(repo: repo, listen: false)
      ..set(
        farms: [Farm(id: 'f1', name: 'Testfarm')],
        employees: [Employee(id: 'e1', firstName: 'Anna', lastName: 'Test', farmId: 'f1')],
        blocks: _blocks,
        plantings: _plantings,
        products: _products,
      );
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: ApplicationForm(data: data, kind: 'spray', farmId: 'f1', blockId: 'b1', asInstruction: true)));
    await tester.pumpAndSettle();
    expect(find.textContaining('New spray instruction', findRichText: true), findsOneWidget);
    expect(find.byKey(const Key('app_safety_1')), findsNothing);
    expect(find.byKey(const Key('app_harvest')), findsNothing);
    expect(find.widgetWithText(TextField, 'Weather (wind, temperature)'), findsNothing);
    expect(find.widgetWithText(TextField, 'Start (07:30)'), findsNothing);
    expect(find.textContaining('To be done on'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Who must do it (full name)'), findsOneWidget);
    await tester.tap(find.byKey(const Key('app_product_0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Testacide 500 SC').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('app_qty_0')), '3');
    await tester.enterText(find.widgetWithText(TextField, 'Justification / reason (pest, disease, weed)'), 'Aphids');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('app_save')));
    await tester.pumpAndSettle();
    final i = repo.saved.single;
    expect((i.id, i.status, i.kind, i.blockId, i.target, i.areaHa), ('', 'open', 'spray', 'b1', 'Aphids', 2.0));
    // 3 is the label rate per ha: 6 L for the 2 ha.
    expect((i.products.single.quantity, i.products.single.rate, i.products.single.rateUnit), (6.0, 3.0, 'L/ha'));
  });

  test('Label uses: per product (its pack sizes too), the range, per ha / per 100 L, for a crop and its kin', () {
    LabelUse u(String id, String pid, String crop, String pest, double? lo, double hi, String unit, {int sort = 0}) =>
        LabelUse(id: id, productId: pid, crop: crop, pest: pest, rateMin: lo, rate: hi, rateUnit: unit, sort: sort);
    final uses = [
      u('1', 'c1', 'Tomatoes', 'Whitefly', 0.2, 0.4, 'L/100 L', sort: 1),
      u('2', 'c1', 'Capsicums', 'Aphids', null, 0.02, 'L/100 L', sort: 0),
      u('3', 'c1', 'All crops', 'Surfactant', 0.015, 0.05, 'L/100 L', sort: 2),
      u('4', 'c1', 'Potatoes', 'Late blight', 1, 1.5, 'L/ha', sort: 3),
      u('5', 'c1', 'Apples', 'Woolly aphid', null, 0.5, 'g/tree', sort: 4),
      u('6', 'c2', 'Maize', 'Weeds', 2, 3, 'L/ha'),
    ];
    final p = _products.first;
    expect(labelUsesFor(p, _products, uses).map((x) => x.id), ['2', '1', '3', '4', '5']);
    expect((uses[0].rateText, uses[1].rateText, uses[4].rateText), ('0.2 - 0.4 L/100 L', '0.02 L/100 L', '0.5 g/tree'));
    expect((uses[0].perWater, uses[3].perWater, uses[4].perWater), (true, false, null));
    // A Peppadew is a capsicum / pepper; all crops always.
    expect(labelUsesForCrop(labelUsesFor(p, _products, uses), 'Peppadew').map((x) => x.id), ['2', '3']);
    expect(labelUsesForCrop(uses, 'Tomato').map((x) => x.id), ['1', '3']);
    expect(labelUsesForCrop(uses, null).length, 6);
    final j = LabelUse.fromJson({'id': 'x', 'product_id': 'c1', 'crop': 'Beans', 'pest': 'Rust', 'rate_min': 1, 'rate': 2, 'rate_unit': 'L/ha'});
    expect((j.rateMin, j.rate, j.rateText), (1.0, 2.0, '1 - 2 L/ha'));
  });

  test('Find a chemical: the labels\' crops and pests one by one', () {
    final st = finderStandalone(['Aphids', 'Diamondback moth', 'Rust', 'Potatoes', 'Groundnuts']);
    expect(finderNames('Table and wine grapes', st), ['Table grapes', 'Wine grapes']);
    expect(finderNames('Early and late leaf spot', st), ['Early leaf spot', 'Late leaf spot']);
    expect(finderNames('Bud, flat, grey and red mites', st), ['Bud mites', 'Flat mites', 'Grey mites', 'Red mites']);
    expect(finderNames('Aphids, diamondback and greater cabbage moth larvae', st), ['Aphids', 'Diamondback moth larvae', 'Greater cabbage moth larvae']);
    expect(finderNames('Potatoes, groundnuts and other crops', st), ['Potatoes', 'Groundnuts']);
    expect(finderNames('Pome fruit (apples, pears), Western Cape', st), ['Pome fruit']);
    expect(finderNames('Pome fruit (apples, pears)', st, inBrackets: true), ['Pome fruit', 'Apples', 'Pears']);
    expect(finderNames('Vegetables: tomatoes, eggplants', st), ['Tomatoes', 'Eggplants']);
    // Written otherwise, the same: the larvae, a hyphen, the old name.
    expect(finderKey('Diamond-back moth larvae'), finderKey('Diamondback moth'));
    expect(finderKey('American bollworm'), finderKey('African bollworm'));
    expect(finderKey('Soya beans'), finderKey('Soybeans'));
  });

  test('Find a chemical: a crop gets its own label lines, its group\'s and all crops\' -- the pest picks from them', () {
    LabelUse u(String id, String pid, String crop, String pest) => LabelUse(id: id, productId: pid, crop: crop, pest: pest, rate: 1, rateUnit: 'L/ha');
    final uses = [
      u('1', 'c1', 'Cruciferae (broccoli, cabbage)', 'Diamond back moth larvae'),
      u('2', 'c2', 'Cabbage', 'Diamondback moth, aphids'),
      u('3', 'c1', 'Cucumbers', 'Powdery mildew'),
      u('4', 'c2', 'All crops', 'Surfactant'),
      u('5', 'c1', 'Table and wine grapes', 'Early and late blight'),
      u('6', 'c2', 'Beans', 'Rust'),
      u('7', 'c1', 'Soybeans', 'Soybean rust'),
    ];
    expect(finderCrops(uses), ['Beans', 'Cabbage', 'Cruciferae', 'Cucumbers', 'Soybeans', 'Table grapes', 'Wine grapes']);
    // Cabbage: the Cruciferae label covers it; a cucumber label doesn't cover pumpkins.
    expect(finderUsesForCrop(uses, 'Cabbage').map((x) => x.id), ['1', '2', '4']);
    expect(finderUsesForCrop(uses, 'Pumpkins').map((x) => x.id), ['4']);
    expect(finderUsesForCrop(uses, 'Wine grapes').map((x) => x.id), ['4', '5']);
    expect(finderUsesForCrop(uses, 'Soybeans').map((x) => x.id), ['4', '7']);
    final st = finderStandalone(uses.map((x) => x.pest));
    expect(finderPests(finderUsesForCrop(uses, 'Cabbage'), st), ['Aphids', 'Diamondback moth', 'Surfactant']);
    expect(finderUsesForPest(finderUsesForCrop(uses, 'Cabbage'), 'Diamondback moth', st).map((x) => x.id), ['1', '2']);
    expect(finderPests(finderUsesForCrop(uses, 'Table grapes'), st), ['Early blight', 'Late blight', 'Surfactant']);
  });

  testWidgets('Find a chemical: pick the crop and pest; the chemicals in the shed first, with rate, withholding and active', (tester) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final peppers = AgroProduct(id: 'c3', kind: 'chemical', name: 'Aphidout 20L', activeIngredient: 'testamid 200 g/L', unit: 'L', phiByCrop: const {'Peppers': 3});
    final data = _data(moves: [StockMove(id: 'm1', farmId: 'f1', productId: 'c1', date: '2026-12-01', kind: 'received', quantity: 10)])
      ..set(products: [..._products, peppers], labelUses: [
        LabelUse(id: '1', productId: 'c3', crop: 'Peppers (sweet, chilli)', pest: 'Aphids, whitefly', rate: 0.5, rateUnit: 'L/ha', remarks: 'Every 7 days'),
        LabelUse(id: '2', productId: 'c1', crop: 'Capsicums', pest: 'Aphids', rateMin: 0.02, rate: 0.04, rateUnit: 'L/100 L'),
        LabelUse(id: '3', productId: 'c2', crop: 'Maize', pest: 'Weeds', rate: 2, rateUnit: 'L/ha'),
      ]);
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: ChemicalFinderPage(data: data, farmId: 'f1', farmName: 'Testfarm')));
    await tester.pumpAndSettle();
    Future<void> pick(String key, String value) async {
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(value).last);
      await tester.pumpAndSettle();
    }

    await pick('finder_crop', 'Peppers');
    await tester.tap(find.byWidgetPredicate((w) => w is DropdownMenu<String> && w.label is Text && (w.label as Text).data == 'Pest, disease or weeds'));
    await tester.pumpAndSettle();
    expect(find.text('Weeds'), findsNothing); // maize only
    await tester.tap(find.text('Aphids').last);
    await tester.pumpAndSettle();
    // Testacide is in the shed (10 L): first. Its capsicum label covers peppers.
    final first = tester.getTopLeft(find.byKey(const Key('finder_pick_c1'))).dy;
    expect(first, lessThan(tester.getTopLeft(find.byKey(const Key('finder_pick_c3'))).dy));
    expect(find.text('In the shed: 10 L'), findsOneWidget);
    expect(find.text('Not in the shed'), findsOneWidget);
    expect(find.text('Aphidout'), findsOneWidget);
    expect(find.text('testamid 200 g/L'), findsOneWidget);
    expect(find.text('0.02 - 0.04 L/100 L'), findsOneWidget);
    expect(find.text('Every 7 days'), findsOneWidget);
    expect(find.text('Withholding: 3 days'), findsOneWidget);
    expect(find.text('Withholding: 7 days'), findsOneWidget); // Testacide: 7 days, not per crop
    expect(find.byKey(const Key('finder_pick_c2')), findsNothing);
  });

  testWidgets('Label rates: the shed tile opens them per crop; on a spray instruction the pest fills in the highest rate', (tester) async {
    tester.view.physicalSize = const Size(1400, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final uses = [
      LabelUse(id: 'u1', productId: 'c1', crop: 'Peppers', pest: 'Thrips', rateMin: 0.15, rate: 0.2, rateUnit: 'L/100 L', remarks: 'Every 7 days'),
      LabelUse(id: 'u2', productId: 'c1', crop: 'Peppers', pest: 'Leaf spot', rateMin: 1, rate: 1.5, rateUnit: 'L/ha', sort: 1),
      LabelUse(id: 'u3', productId: 'c1', crop: 'Peppers', pest: 'Damping-off', rate: 2, rateUnit: 'mL/plant', sort: 2),
      LabelUse(id: 'u4', productId: 'c1', crop: 'Wheat', pest: 'Rust', rate: 1, rateUnit: 'L/ha', sort: 3),
    ];
    final data = ProductionData(repo: _InstructionRepo(), listen: false)
      ..set(
        farms: [Farm(id: 'f1', name: 'Testfarm')],
        employees: [Employee(id: 'e1', firstName: 'Anna', lastName: 'Test', farmId: 'f1')],
        blocks: _blocks,
        plantings: _plantings,
        products: _products,
        moves: [
          StockMove(id: 'm1', farmId: 'f1', productId: 'c1', date: '2026-12-01', kind: 'received', quantity: 10),
          StockMove(id: 'm2', farmId: 'f1', productId: 'c2', date: '2026-12-01', kind: 'received', quantity: 10),
        ],
        labelUses: uses,
      );
    // The shed: only a chemical with rates has the button.
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: Scaffold(body: StockTab(data: data, farmId: 'f1', farmName: 'Testfarm'))));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stock_rates_c1')), findsOneWidget);
    expect(find.byKey(const Key('stock_rates_c2')), findsNothing);
    await tester.tap(find.byKey(const Key('stock_rates_c1')));
    await tester.pumpAndSettle();
    expect(find.byType(LabelUsesPage), findsOneWidget);
    expect(find.byKey(const Key('label_crop_Peppers')), findsOneWidget);
    expect(find.byKey(const Key('label_crop_Wheat')), findsOneWidget);
    expect(find.text('0.15 - 0.2 L/100 L'), findsOneWidget);
    expect(find.text('Every 7 days'), findsOneWidget);

    // The spray instruction (block b1: Peppers): only the Peppers uses.
    await tester.pumpWidget(MaterialApp(key: const Key('form'), theme: NaniniTheme.light, home: ApplicationForm(data: data, kind: 'spray', farmId: 'f1', blockId: 'b1', asInstruction: true)));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('app_label_use_0')), findsNothing);
    await tester.tap(find.byKey(const Key('app_product_0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Testacide 500 SC').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('app_label_use_0')));
    await tester.pumpAndSettle();
    expect(find.text('Wheat: Rust'), findsNothing);
    await tester.tap(find.text('Peppers: Thrips').last);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('app_qty_0'))).controller!.text, '0.2');
    expect(tester.widget<DropdownButtonFormField<bool>>(find.byKey(const Key('app_rate_basis_0'))).initialValue, isTrue);
    expect(find.text('Label: 0.15 - 0.2 L/100 L  (Every 7 days)'), findsOneWidget);
    // Per ha.
    await tester.tap(find.byKey(const Key('app_label_use_0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Peppers: Leaf spot').last);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('app_qty_0'))).controller!.text, '1.5');
    expect(find.text('Label: 1 - 1.5 L/ha'), findsOneWidget);
    // Per plant: not a rate the form works with -- left to fill in.
    await tester.tap(find.byKey(const Key('app_label_use_0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Peppers: Damping-off').last);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('app_qty_0'))).controller!.text, '1.5');
    expect(find.text('Label: 2 mL/plant -- fill in the rate'), findsOneWidget);
  });

  test('Spray guide: a chemical is on it by its name in the guide (the most words first); only for its farm and crop', () {
    SprayGuideLine g(String id, String products, {String dose = 'x'}) =>
        SprayGuideLine(id: id, guide: 'Test Guide', farmId: 'f1', crops: const ['peppadew', 'capsicum'], products: products, dose: dose);
    final guide = [
      g('a', 'Aroxy /Amistar /Mirador / Obstructo (14 days waiting period )', dose: '400ml/ha'),
      g('b', 'Amistar Top / Obstructo Prime / ( stop 7 days before harvest )', dose: '580 ml/ha'),
      g('c', 'Luton 240 / Spiromat 240'),
      g('d', 'Karate EC'),
    ];
    expect(guide[1].names, [['amistar', 'top'], ['obstructo', 'prime']]);
    AgroProduct c(String name) => AgroProduct(id: name, kind: 'chemical', name: name);
    expect(guideLineFor(c('Amistar 250 SC'), guide)?.id, 'a');
    expect(guideLineFor(c('Amistar Top'), guide)?.id, 'b');
    expect(guideLineFor(c('Mirador 250 SC'), guide)?.id, 'a');
    expect(guideLineFor(c('Luton 240 SC'), guide)?.id, 'c');
    expect(guideLineFor(c('Karate 50 EC'), guide)?.id, 'd');
    expect(guideLineFor(c('Bravo 720 SC'), guide), isNull);
    expect(guideLineFor(c('Testamistarol'), guide), isNull);
    // Another product with more to its name: not on the guide.
    expect(guideLineFor(c('Wetcit Duo'), [...guide, g('e', 'Wetcit')]), isNull);
    expect(guideLineFor(c('Wetcit'), [...guide, g('e', 'Wetcit')])?.id, 'e');
    expect(guideLineFor(c('Amistar Top'), [guide[0]]), isNull);
    expect(guideFor(guide, 'f1', 'Peppadew (Piquanté)'), hasLength(4));
    expect(guideFor(guide, 'f1', 'Potatoes'), isEmpty);
    expect(guideFor(guide, 'f2', 'Peppadew'), isEmpty);
    expect(guideFor(guide, 'f1', null), isEmpty);
  });

  testWidgets('Spray guide on the form: the dose for a chemical on it, a red warning for one not on it', (tester) async {
    tester.view.physicalSize = const Size(1400, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final data = _data()
      ..set(
        plantings: [Planting(id: 'pl1', blockId: 'b1', crop: 'Peppadew')],
        sprayGuide: [SprayGuideLine(id: 'g1', guide: 'Test Guide', farmId: 'f1', crops: const ['peppadew'], products: 'Testacide', dose: '20 ml/100L')],
      );
    final i = AgroInstruction(id: 'i1', kind: 'spray', farmId: 'f1', blockId: 'b1', plantingId: 'pl1', plannedOn: '2026-12-23', areaHa: 2,
        products: [AppProduct(productId: 'c1', quantity: 2, rate: 1, rateUnit: 'L/ha'), AppProduct(productId: 'c2', quantity: 2, rate: 1, rateUnit: 'L/ha')]);
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: ApplicationForm(data: data, kind: 'spray', farmId: 'f1', instruction: i, asInstruction: true)));
    await tester.pumpAndSettle();
    expect(find.text('Test Guide: 20 ml/100L'), findsOneWidget);
    expect(find.text('Not on the Test Guide -- banned for GLOBAL GAP'), findsOneWidget);
    final pdf = await (await buildInstructionPdf(data: data, instruction: i, farmName: 'Testfarm')).save();
    expect(pdf.length, greaterThan(1000));
  });

  test('A crop\'s spray report: its sprays from planting to the last harvest; GLOBAL GAP only the guide\'s chemicals, Prime shown as Sorba', () {
    final crop = Planting(id: 'pl1', blockId: 'b1', crop: 'Peppadew', plantedOn: '2026-09-01', harvestEnd: '2026-12-20');
    final apps = [
      _spray(id: 'a1', date: '2026-10-01'),
      _spray(id: 'a2', date: '2026-11-01').withProducts([AppProduct(applicationId: 'a2', productId: 'c2', quantity: 1)]),
      AgroApplication(id: 'a3', kind: 'spray', farmId: 'f1', blockId: 'b1', date: '2026-11-15', products: [AppProduct(applicationId: 'a3', productId: 'pr', quantity: 0.5)]), // no crop given, in the period
      AgroApplication(id: 'a4', kind: 'spray', farmId: 'f1', blockId: 'b1', date: '2026-08-01', products: const []), // before planting
      AgroApplication(id: 'a5', kind: 'spray', farmId: 'f1', blockId: 'b1', plantingId: 'pl9', date: '2026-11-01', products: const []), // another crop
      AgroApplication(id: 'a6', kind: 'fertilizer', farmId: 'f1', blockId: 'b1', plantingId: 'pl1', date: '2026-11-01', products: const []),
    ];
    expect([for (final a in plantingSprays(apps, crop, '2026-12-31')) a.id], ['a1', 'a2', 'a3']);
    expect(sprayReportPeriod(crop, '2026-12-31'), ('2026-09-01', '2026-12-20'));
    expect(sprayReportPeriod(Planting(id: 'x', blockId: 'b1', crop: 'Peppadew', plantedOn: '2026-09-01'), '2026-12-31'), ('2026-09-01', '2026-12-31'));
    final products = {
      for (final p in [
        ..._products,
        AgroProduct(id: 'pr', kind: 'chemical', name: 'Testprime 50 EC', activeIngredient: 'lufenuron', globalGapAs: 'so'),
        AgroProduct(id: 'so', kind: 'chemical', name: 'Testsorba 50 EC', activeIngredient: 'lufenuron'),
      ])
        p.id: p,
    };
    final guide = [SprayGuideLine(id: 'g', guide: 'Test Guide', farmId: 'f1', crops: const ['peppadew'], products: 'Testacide')];
    final gg = onGuideOnly(plantingSprays(apps, crop, '2026-12-31'), guide, products);
    // a1 Testacide (on the guide); a2 Weedaway only: left out; a3 Testprime shown as Testsorba.
    expect([for (final a in gg) '${a.id}:${a.products.map((l) => l.productId).join(',')}'], ['a1:c1', 'a3:so']);
    expect(gg.last.products.single.quantity, 0.5);
    expect(AgroProduct.fromJson({'id': 'x', 'kind': 'chemical', 'name': 'X', 'globalgap_as': 'so'}).toRow()['globalgap_as'], 'so');
    expect(AgroProduct.fromJson({'id': 'x', 'kind': 'chemical', 'name': 'X'}).toRow().containsKey('globalgap_as'), isFalse);
  });

  testWidgets('Spray reports: Doornbult has the actual and the GLOBAL GAP one; an ended crop keeps a copy of each', (tester) async {
    tester.view.physicalSize = const Size(1400, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _ReportRepo();
    final data = ProductionData(repo: repo, listen: false)
      ..set(
        farms: [Farm(id: 'f1', name: 'Doornbult')],
        employees: const [],
        blocks: _blocks,
        plantings: [
          Planting(id: 'pl1', blockId: 'b1', crop: 'Peppadew', plantedOn: '2026-09-01', harvestEnd: '2026-12-20'),
          Planting(id: 'pl2', blockId: 'b2', crop: 'Potatoes', plantedOn: '2026-10-01'),
        ],
        products: _products,
        applications: [_spray()],
        sprayGuide: [SprayGuideLine(id: 'g', guide: 'Test Guide', farmId: 'f1', crops: const ['peppadew'], products: 'Testacide')],
      );
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: SprayReportsPage(data: data, farmId: 'f1')));
    await tester.pumpAndSettle();
    // Still growing first: the potatoes (no guide) -- the actual report only.
    expect(tester.getTopLeft(find.byKey(const Key('spray_reports_pl2'))).dy, lessThan(tester.getTopLeft(find.byKey(const Key('spray_reports_pl1'))).dy));
    expect(find.byKey(const Key('spray_report_actual_pl2')), findsOneWidget);
    expect(find.byKey(const Key('spray_report_globalgap_pl2')), findsNothing);
    expect(find.byKey(const Key('spray_report_keep_pl2')), findsNothing);
    // The peppadew: both, ended without a copy yet.
    expect(find.text('Actual spray report'), findsNWidgets(2));
    expect(find.byKey(const Key('spray_report_globalgap_pl1')), findsOneWidget);
    await tester.tap(find.byKey(const Key('spray_report_keep_pl1')));
    await tester.pumpAndSettle();
    expect([for (final (c, _) in repo.kept) (c.kind, c.plantingId, c.periodFrom, c.periodTo, c.blockName)],
        [('actual', 'pl1', '2026-09-01', '2026-12-20', 'Block 3'), ('globalgap', 'pl1', '2026-09-01', '2026-12-20', 'Block 3')]);
    expect(repo.kept.every((k) => k.$2 > 1000), isTrue);
    expect(repo.kept.last.$1.fileName, startsWith('globalgap-spray-report-block-3-peppadew-2026-12-20'));
    // Kept: the copy is what opens.
    data.set(sprayReports: [
      for (final (c, _) in repo.kept)
        SprayReportCopy(id: c.kind, farmId: 'f1', plantingId: 'pl1', kind: c.kind, blockName: c.blockName, crop: c.crop, periodTo: c.periodTo, path: 'x/${c.kind}.pdf', fileName: c.fileName),
    ]);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('spray_report_keep_pl1')), findsNothing);
    expect(find.text('GLOBAL GAP spray report (kept copy)'), findsOneWidget);
    for (final gg in [false, true]) {
      final pdf = await (await buildPlantingSprayReport(data: data, farmName: 'Doornbult', planting: data.plantings.first, globalGap: gg)).save();
      expect(pdf.length, greaterThan(1000));
    }
  });

  testWidgets('Fertilizer reports: per crop, planting to last harvest; an ended crop keeps a copy', (tester) async {
    tester.view.physicalSize = const Size(1400, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _ReportRepo();
    final data = ProductionData(repo: repo, listen: false)
      ..set(
        farms: [Farm(id: 'f1', name: 'Testfarm')],
        employees: const [],
        blocks: _blocks,
        plantings: [Planting(id: 'pl1', blockId: 'b1', crop: 'Peppers', plantedOn: '2026-09-01', harvestEnd: '2026-12-20')],
        products: _products,
        applications: [_fert('f1', '2026-10-01', [('fz1', 100)]), _fert('f2', '2026-11-01', [('fz2', 50)]), _spray()],
      );
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: SprayReportsPage(data: data, farmId: 'f1', fertilizer: true)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Fertilizer reports', findRichText: true), findsOneWidget);
    expect(find.textContaining('2 applications'), findsOneWidget);
    expect(find.text('Fertilizer report'), findsOneWidget);
    await tester.tap(find.byKey(const Key('fertilizer_report_keep_pl1')));
    await tester.pumpAndSettle();
    expect([for (final (c, _) in repo.kept) (c.kind, c.periodFrom, c.periodTo)], [('fertilizer', '2026-09-01', '2026-12-20')]);
    expect(repo.kept.single.$1.fileName, startsWith('fertilizer-report-block-3-peppers-2026-12-20'));
  });

  test('Quotations & orders: where a product was last bought; the chemicals with the same active ingredient', () {
    final products = [
      AgroProduct(id: 'x1', kind: 'chemical', name: 'Testazox 250 SC', activeIngredient: 'Azoxystrobin 250 g/L', supplier: 'First Co', priceSource: 'Test Agro invoice T100', priceDate: '2026-10-01'),
      AgroProduct(id: 'x2', kind: 'chemical', name: 'Teststrob 250 SC', activeIngredient: 'azoxystrobin 250g/l'),
      AgroProduct(id: 'x3', kind: 'chemical', name: 'Testmix', activeIngredient: 'azoxystrobin 200 g/L + difenoconazole 125 g/L'),
      AgroProduct(id: 'x4', kind: 'chemical', name: 'Testold 250 SC', activeIngredient: 'Azoxystrobin', active: false),
      AgroProduct(id: 'x5', kind: 'chemical', name: 'Testnone'),
    ];
    final moves = [StockMove(id: 'm1', farmId: 'f1', productId: 'x1', date: '2026-11-05', kind: 'received', quantity: 20, supplier: 'Later Co')];
    expect(lastPurchase(products[0], products, moves), ('Later Co', '2026-11-05'));
    expect(lastPurchase(products[0], products, const []), ('Test Agro', '2026-10-01'));
    expect(lastPurchase(products[4], products, const []), isNull);
    expect(lastPurchase(AgroProduct(id: 'y', kind: 'fertilizer', name: 'LAN', supplier: 'Omnia'), const [], const []), ('Omnia', null));
    expect(activeKey('Azoxystrobin 250 g/L'), {'azoxystrobin'});
    expect([for (final x in sameActive(products[0], products)) x.name], ['Teststrob 250 SC']);
    expect(sameActive(products[4], products), isEmpty);
    final o = AgroOrder.fromJson({'id': 'o1', 'no': 7, 'kind': 'quote', 'status': 'requested', 'supplier': 'Test Agro', 'farm_id': 'f1', 'lines': [OrderLine(productId: 'x1', name: 'Testazox 250 SC', quantity: 40, unit: 'L', pack: '20 L').toJson()]});
    expect((o.number, o.title, o.lines.single.pack), ('Q-0007', 'Request for quotation', '20 L'));
    final ordered = o.moved('ordered', '2026-12-23');
    expect((ordered.kind, ordered.status, ordered.orderedOn, ordered.number), ('order', 'ordered', '2026-12-23', 'O-0007'));
    expect(ordered.moved('received', '2026-12-30').receivedOn, '2026-12-30');
  });

  testWidgets('Quotations & orders: a form with two suppliers makes one each; last bought and the same active show', (tester) async {
    tester.view.physicalSize = const Size(1400, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _OrderRepo();
    final data = ProductionData(repo: repo, listen: false)
      ..set(
        farms: [Farm(id: 'f1', name: 'Testfarm'), Farm(id: 'f2', name: 'Otherfarm')],
        employees: const [],
        blocks: _blocks,
        plantings: _plantings,
        products: [
          ..._products,
          AgroProduct(id: 'x1', kind: 'chemical', name: 'Testazox 250 SC', unit: 'L', activeIngredient: 'Azoxystrobin 250 g/L', priceSource: 'Test Agro invoice T1', priceDate: '2026-10-01'),
          AgroProduct(id: 'x2', kind: 'chemical', name: 'Teststrob 250 SC', unit: 'L', activeIngredient: 'azoxystrobin 250 g/L'),
        ],
        moves: const [],
      );
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: OrderFormPage(data: data, farmId: 'f1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('order_product_0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Testazox 250 SC').last);
    await tester.pumpAndSettle();
    expect(find.text('Last bought from Test Agro on ${fmtDateDisplay('2026-10-01')}'), findsOneWidget);
    expect(find.text('Same active (Azoxystrobin 250 g/L): Teststrob 250 SC'), findsOneWidget);
    expect(tester.widget<TextField>(find.byKey(const Key('order_supplier_0'))).controller!.text, 'Test Agro');
    await tester.enterText(find.byKey(const Key('order_qty_0')), '40');
    await tester.enterText(find.byKey(const Key('order_pack_0')), '20 L');
    await tester.tap(find.text('Add another product'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('order_product_1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('LAN 28 (fertilizer)').last);
    await tester.pumpAndSettle();
    expect(find.text('Not bought before (no invoice or delivery for it yet).'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('order_qty_1')), '1000');
    await tester.tap(find.byKey(const Key('order_save')));
    await tester.pumpAndSettle();
    expect(find.text('Fill in the supplier for LAN 28.'), findsOneWidget);
    await tester.tap(find.text('OK').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('order_supplier_1')), 'Test Fert');
    await tester.tap(find.byKey(const Key('order_farm')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Otherfarm').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('order_save')));
    await tester.pumpAndSettle();
    expect([for (final o in repo.saved) '${o.supplier}|${o.kind}|${o.status}|${o.farmId}|${o.lines.map((l) => '${l.name} ${l.quantity} ${l.unit} ${l.pack}').join(';')}'], [
      'Test Agro|quote|requested|f2|Testazox 250 SC 40.0 L 20 L',
      'Test Fert|quote|requested|f2|LAN 28 1000.0 kg null',
    ]);
    data.set(orders: [...repo.saved]);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: OrdersPage(data: data, farmId: 'f1')));
    await tester.pumpAndSettle();
    expect(find.text('Q-0001  Request for quotation -- Test Agro'), findsOneWidget);
    await tester.tap(find.byKey(const Key('order_ordered_o1')));
    await tester.pumpAndSettle();
    expect((repo.saved.last.kind, repo.saved.last.status, repo.saved.last.supplier), ('order', 'ordered', 'Test Agro'));
    final pdf = await (await buildOrderPdf(order: repo.saved.first, farmName: 'Otherfarm')).save();
    expect(pdf.length, greaterThan(1000));
  });

  test('Spray fills: the Jacto tanks, the 200 L drum for knapsacks; the chemical per fill', () {
    expect(sprayFill('Jacto Coral AM14 Spray - 2000L'), (litres: 2000.0, word: 'tank'));
    expect(sprayFill('Jacto Condor M12 Spray - 800L'), (litres: 800.0, word: 'tank'));
    expect(sprayFill('Knapsack - 16L'), (litres: 200.0, word: 'drum'));
    expect(sprayFill(null), isNull);
    expect(sprayFill('Some sprayer'), isNull);
    const jacto = (litres: 2000.0, word: 'tank');
    const drum = (litres: 200.0, word: 'drum');
    // A pivot: 12.3 ha, 3 tanks of 2000 L.
    expect(sprayFillsText(6000, jacto), '3 tanks of 2000 L');
    expect(sprayFillsText(6500, jacto), '3 tanks of 2000 L + 1 of 500 L');
    expect(sprayFillsText(500, jacto), '1 tank of 500 L');
    expect(sprayFillsText(800, drum), '4 drums of 200 L');
    expect(sprayTotal(0.5, perWater: false, areaHa: 12.3), closeTo(6.15, 1e-9));
    expect(sprayTotal(0.2, perWater: true, waterL: 6000), closeTo(12, 1e-9));
    expect(sprayTotal(0.2, perWater: true), isNull);
    expect(sprayTotal(0.5, perWater: false), isNull);
    expect(sprayPerFillText(6.15, 'L', 6000, jacto), 'Per 2000 L tank: 2.05 L');
    expect(sprayPerFillText(13, 'L', 6500, jacto), 'Per 2000 L tank: 4 L; the last 500 L: 1 L');
    expect(sprayPerFillText(8, 'L', 800, drum), 'Per 200 L drum: 2 L');
    expect(sprayPerFillText(1, 'L', 500, jacto), 'In the tank (500 L): 1 L');
  });

  testWidgets('Hub: a spray instruction from the label rate per 100 L -- the total, the tanks and per tank', (tester) async {
    tester.view.physicalSize = const Size(1400, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _InstructionRepo();
    final data = ProductionData(repo: repo, listen: false)
      ..set(
        farms: [Farm(id: 'f1', name: 'Testfarm')],
        employees: [Employee(id: 'e1', firstName: 'Anna', lastName: 'Test', farmId: 'f1')],
        blocks: _blocks,
        plantings: _plantings,
        products: _products,
      );
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: ApplicationForm(data: data, kind: 'spray', farmId: 'f1', blockId: 'b1', asInstruction: true)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('app_product_0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Testacide 500 SC').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('app_qty_0')), '0.2');
    await tester.tap(find.byKey(const Key('app_rate_basis_0')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('per 100 L water').last);
    await tester.pumpAndSettle();
    expect(find.text('Fill in the water for the total'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('app_water')), '6500');
    await tester.pumpAndSettle();
    expect(find.text('Total: 13 L'), findsOneWidget);
    expect(find.text('Pick the sprayer to see the tanks / drums'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('app_equipment')));
    await tester.tap(find.byKey(const Key('app_equipment')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Jacto Coral AM14 Spray - 2000L').last);
    await tester.pumpAndSettle();
    expect(find.text('= 3 tanks of 2000 L + 1 of 500 L'), findsOneWidget);
    expect(find.text('Per 2000 L tank: 4 L; the last 500 L: 1 L'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'Justification / reason (pest, disease, weed)'), 'Aphids');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('app_save')));
    await tester.pumpAndSettle();
    final l = repo.saved.single.products.single;
    expect(l.quantity, closeTo(13, 1e-9));
    expect((l.rate, l.rateUnit), (0.2, 'L/100 L'));
    expect(repo.saved.single.waterL, 6500);
    // Opened again: the rate per 100 L, as typed.
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: ApplicationForm(key: const Key('again'), data: data, kind: 'spray', farmId: 'f1', instruction: repo.saved.single, asInstruction: true)));
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(find.byKey(const Key('app_qty_0'))).controller!.text, '0.2');
    expect(find.text('Total: 13 L'), findsOneWidget);
    final pdf = await (await buildInstructionPdf(data: data, instruction: repo.saved.single, farmName: 'Testfarm')).save();
    expect(pdf.length, greaterThan(1000));
  });

  testWidgets('Hub: the instructions still to do show on the Spray tab, the print builds', (tester) async {
    tester.view.physicalSize = const Size(1400, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final data = _data()..set(instructions: [_instruction(), _instruction(id: 'i2', status: 'submitted'), _instruction(id: 'i3', status: 'completed')]);
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: Scaffold(body: RegisterTab(data: data, farmId: 'f1', farmName: 'Testfarm', kind: 'spray'))));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('new_instruction_spray')), findsOneWidget);
    expect(find.text('Instructions to do (2)'), findsOneWidget);
    expect(find.byKey(const Key('instruction_i1')), findsOneWidget);
    expect(find.byKey(const Key('instruction_i3')), findsNothing);
    expect(find.textContaining('Testacide 500 SC 3 L · by Anna Test · Open'), findsOneWidget);
    expect(find.textContaining('Done -- waiting for approval'), findsOneWidget);
    final pdf = await (await buildInstructionPdf(data: data, instruction: _instruction(), farmName: 'Testfarm')).save();
    expect(_pages(pdf), 1);
  });

  testWidgets('Phone: an instruction marked completed with the amount used', (tester) async {
    tester.view.physicalSize = const Size(1080, 2280);
    tester.view.devicePixelRatio = 2.75;
    addTearDown(tester.view.reset);
    final store = CaptureStore.forTest(RefData(
      farms: const [RefItem('f1', 'Testfarm')],
      people: const [RefPerson(id: 'e1', name: 'Anna Test', farmId: 'f1')],
      groups: const [],
      tanks: const [],
      vehicles: const [],
      activities: const [],
      shopItems: const [],
      blocks: const [RefBlock(id: 'b1', name: 'Block 3', farmId: 'f1', kind: 'block', crop: 'Peppers Test Red', plantingId: 'pl1')],
      agroProducts: const [RefAgroProduct(id: 'c1', name: 'Testacide 500 SC', kind: 'chemical')],
      instructions: [RefInstruction.fromJson({..._instruction().toRow(), 'id': 'i1'})],
    ));
    await tester.pumpWidget(ChangeNotifierProvider.value(value: store, child: const MaterialApp(home: ProductionFlow())));
    await tester.pumpAndSettle();
    Future<void> tap(String t) async {
      final f = find.text(t, findRichText: true);
      await tester.ensureVisible(f.first);
      await tester.tap(f.first);
      await tester.pumpAndSettle();
    }

    expect(find.text('Is it an instruction?'), findsOneWidget);
    await tap('SPRAY: Block 3');
    await tap('TODAY');
    expect(find.text('How much Testacide 500 SC was used?'), findsOneWidget);
    await tap('⌫');
    await tap('2');
    await tap(',');
    await tap('5');
    await tap('NEXT');
    await tap('Anna Test');
    expect(find.text('Testacide 500 SC: 2,5 L used (instruction 3 L)'), findsOneWidget);
    await tap('SAVE');
    expect(find.text('SAVED'), findsOneWidget);
    final e = store.queue.single;
    expect(e.module, CaptureModule.spray);
    expect((e.payload['instruction_id'], e.payload['block_id'], e.payload['target'], e.payload['water_l'], e.payload['recommended_by']), ('i1', 'b1', 'Aphids', 600, 'Test Manager'));
    expect([for (final l in e.payload['products'] as List) (l as Map)['quantity']], [2.5]);
    expect(e.payload.containsKey('safety_wear'), isFalse);
    // Done on this phone: not offered again.
    expect(store.openInstructions, isEmpty);
    // Approved in the hub: the record has who authorised it and the sprayer.
    final app = applicationFromCapture(e, blocks: _blocks, plantings: _plantings, products: _products);
    expect((app.recommendedBy, app.equipment, app.products.single.quantity), ('Test Manager', 'Jacto Condor M12 Spray - 800L', 2.5));
  });

  testWidgets('Chemical list: a button per type opens only its chemicals', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final data = ProductionData(listen: false)
      ..set(farms: [Farm(id: 'f1', name: 'Testfarm')], products: [
        AgroProduct(id: 'n1', kind: 'chemical', name: 'Wormaway 10 GR', unit: 'kg', chemType: 'nematicide'),
        AgroProduct(id: 'a1', kind: 'chemical', name: 'Wetmix', unit: 'L', chemType: 'adjuvant'),
        AgroProduct(id: 'o1', kind: 'chemical', name: 'Ratblock', unit: 'kg', chemType: 'other'),
        AgroProduct(id: 'u1', kind: 'chemical', name: 'Mystery 100', unit: 'L'),
      ]);
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: ProductsPage(data: data, kind: 'chemical', farmName: 'Testfarm')));
    for (final k in ['fungicide', 'insecticide', 'herbicide', 'nematicide', 'foliar', 'adjuvant', 'other', 'none']) {
      expect(find.byKey(Key('chem_group_$k')), findsOneWidget);
    }
    expect(find.text('Wetmix'), findsNothing);
    await tester.tap(find.byKey(const Key('chem_group_adjuvant')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Chemicals: Adjuvants', findRichText: true), findsOneWidget);
    expect(find.text('Wetmix'), findsOneWidget);
    expect(find.text('Ratblock'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('chem_group_nematicide')));
    await tester.pumpAndSettle();
    expect(find.text('Wormaway 10 GR'), findsOneWidget);
    expect(find.text('Wetmix'), findsNothing);
  });


  test('targetPhotoFor: our own before a free one, the crop before any crop', () {
    TargetPhoto ph(String id, String crop, {bool own = false, String t = 'aphid'}) =>
        TargetPhoto(id: id, cropKey: crop, targetKey: t, url: own ? null : 'https://x/$id.jpg', path: own ? 'p/$id.jpg' : null);
    expect(targetPhotoFor([ph('a', ''), ph('b', 'pepper')], 'pepper', 'aphid')!.id, 'b');
    expect(targetPhotoFor([ph('b', 'pepper'), ph('c', '', own: true)], 'pepper', 'aphid')!.id, 'c');
    expect(targetPhotoFor([ph('c', '', own: true), ph('d', 'pepper', own: true)], 'pepper', 'aphid')!.id, 'd');
    expect(targetPhotoFor([ph('e', 'maize')], 'pepper', 'aphid'), isNull);
    expect(targetPhotoFor([ph('f', 'pepper', t: 'whitefly')], 'pepper', 'aphid'), isNull);
  });

  testWidgets('Recommendation: crop, then target with its photo, then the chemicals and rates', (tester) async {
    tester.view.physicalSize = const Size(1200, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final peppers = AgroProduct(id: 'c3', kind: 'chemical', name: 'Aphidout 20L', unit: 'L', chemType: 'insecticide');
    final data = _data(moves: [StockMove(id: 'm1', farmId: 'f1', productId: 'c1', date: '2026-12-01', kind: 'received', quantity: 10)])
      ..set(products: [..._products, peppers], labelUses: [
        LabelUse(id: '1', productId: 'c3', crop: 'Peppers (sweet, chilli)', pest: 'Aphids, whitefly', rate: 0.5, rateUnit: 'L/ha', remarks: 'Every 7 days'),
        LabelUse(id: '2', productId: 'c1', crop: 'Capsicums', pest: 'Aphids', rateMin: 0.02, rate: 0.04, rateUnit: 'L/100 L'),
        LabelUse(id: '3', productId: 'c2', crop: 'Maize', pest: 'Weeds', rate: 2, rateUnit: 'L/ha'),
      ], targetPhotos: [
        TargetPhoto(id: 'tp1', cropKey: '', targetKey: 'aphid', url: 'https://example.invalid/aphid.jpg', credit: 'A. Tester, CC BY 4.0'),
      ]);
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: ProductsPage(data: data, kind: 'chemical', farmName: 'Testfarm', farmId: 'f1')));
    await tester.tap(find.byKey(const Key('chem_recommendation')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rec_crop_maize')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('rec_crop_search')), 'pep');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rec_crop_maize')), findsNothing);
    await tester.tap(find.byKey(const Key('rec_crop_pepper')));
    await tester.pumpAndSettle();
    // Aphids has a photo; whitefly none yet: Add photo. Weeds is maize only.
    expect(find.descendant(of: find.byKey(const Key('rec_photo_aphid')), matching: find.byType(Image)), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('rec_photo_whitefly')), matching: find.text('Add photo')), findsOneWidget);
    expect(find.byKey(const Key('rec_target_weed')), findsNothing);
    await tester.tap(find.byKey(const Key('rec_photo_aphid')));
    await tester.pumpAndSettle();
    expect(find.text('Aphids on Peppers'), findsOneWidget);
    expect(find.textContaining('A. Tester, CC BY 4.0'), findsOneWidget);
    expect(find.text('Replace with our photo'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Aphids'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Peppers: Aphids', findRichText: true), findsOneWidget);
    expect(find.byKey(const Key('finder_pick_c1')), findsOneWidget);
    expect(find.byKey(const Key('finder_pick_c3')), findsOneWidget);
    expect(find.text('0.02 - 0.04 L/100 L'), findsOneWidget);
    expect(find.text('In the shed: 10 L'), findsOneWidget);
  });

}

/// A day in the current month (so the Spray tab, which opens on this month, shows it).
String toMonthDay(int _) {
  final n = DateTime.now();
  return '${n.year}-${n.month.toString().padLeft(2, '0')}-01';
}
