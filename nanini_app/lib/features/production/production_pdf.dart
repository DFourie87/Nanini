import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/formatters.dart';
import 'production_data.dart';
import 'production_models.dart';

/// The GLOBALG.A.P. v6 records, laid out like the sheets used for Peppadew
/// (document control box at the top, the same columns). The document
/// numbers are those sheets'.
class ProductionDocs {
  static const spray = 'REC-FV-32.02';
  static const fertilizer = 'REC-FV-29.01';
  static const fertilizerStock = 'REC-FV-20.04.01';
  static const version = '6';
  static const revision = '0';
}

const _ink = PdfColors.black;
final _muted = PdfColor.fromInt(0xFF6B6B6B);
final _shade = PdfColor.fromInt(0xFFE6E6E6);
final _rust = PdfColor.fromInt(0xFFEC1F24); // the letterhead red
final _rustDark = PdfColor.fromInt(0xFFC41A1E);

Future<pw.MemoryImage> _logo() async => pw.MemoryImage((await rootBundle.load('assets/images/hub-logo-print.png')).buffer.asUint8List());

/// Only characters the built-in PDF font has.
String _safe(String s) => s
    .replaceAll(RegExp('[\u2013\u2014]'), '-')
    .replaceAll(RegExp('[\u2018\u2019]'), "'")
    .replaceAll(RegExp('[\u201C\u201D]'), '"')
    .replaceAll('\u2026', '...')
    .replaceAll(RegExp(r'[^\x09\x0A\x0D\x20-\x7E\xA0-\xFF]'), '?');

pw.Widget _t(String s, {double size = 8, bool bold = false, PdfColor? color, pw.TextAlign? align}) =>
    pw.Text(_safe(s), textAlign: align, style: pw.TextStyle(fontSize: size, fontWeight: bold ? pw.FontWeight.bold : null, color: color ?? _ink));

pw.Widget _cell(String s, {bool bold = false, PdfColor? bg, double size = 8, bool center = false, String? sub}) => pw.Container(
      color: bg,
      padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 4),
      alignment: center ? pw.Alignment.center : pw.Alignment.topLeft,
      child: pw.Column(crossAxisAlignment: center ? pw.CrossAxisAlignment.center : pw.CrossAxisAlignment.start, children: [
        _t(s, size: size, bold: bold, align: center ? pw.TextAlign.center : null),
        if (sub != null && sub.isNotEmpty) _t(sub, size: 6.5, color: _muted),
      ]),
    );

pw.Widget _head(String s) => pw.Container(
      padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 4),
      alignment: pw.Alignment.bottomCenter,
      child: _t(s, bold: true, align: pw.TextAlign.center),
    );

/// The document control box: logo, company, document no., GLOBALG.A.P.
/// version, revision, document name, authorised by / date.
pw.Widget _docBox(pw.MemoryImage logo, {required String docNo, required String name, required bool globalGap}) {
  pw.Widget lbl(String s) => pw.Container(color: _shade, padding: const pw.EdgeInsets.all(4), child: _t(s, bold: true));
  pw.Widget val(String s, {bool bold = false}) => pw.Container(padding: const pw.EdgeInsets.all(4), alignment: pw.Alignment.center, child: _t(s, bold: bold));
  final border = pw.TableBorder.all(color: _muted, width: 0.5);
  return pw.Column(children: [
    pw.Table(border: border, columnWidths: const {0: pw.FlexColumnWidth(2), 1: pw.FlexColumnWidth(2.2), 2: pw.FlexColumnWidth(2.6)}, children: [
      pw.TableRow(children: [
        pw.Container(height: 62, padding: const pw.EdgeInsets.all(4), alignment: pw.Alignment.center, child: pw.Image(logo, height: 52)),
        pw.Container(
          height: 62,
          alignment: pw.Alignment.center,
          child: pw.Column(mainAxisAlignment: pw.MainAxisAlignment.center, children: [
            _t('NANINI 121 CC', size: 11, bold: true),
            pw.SizedBox(height: 2),
            _t('Food Safety Management System', size: 8, bold: true),
          ]),
        ),
        pw.Table(border: pw.TableBorder.symmetric(inside: pw.BorderSide(color: _muted, width: 0.5)), columnWidths: const {0: pw.FlexColumnWidth(1.3), 1: pw.FlexColumnWidth(1)}, children: [
          pw.TableRow(children: [lbl('Document No:'), val(docNo, bold: true)]),
          // Only on a GLOBALG.A.P. registered farm's records (Doornbult).
          if (globalGap) pw.TableRow(children: [lbl('GLOBALG.A.P. VERSION'), val(ProductionDocs.version, bold: true)]),
          pw.TableRow(children: [lbl('Revision No:'), val(ProductionDocs.revision)]),
          pw.TableRow(children: [lbl('Revision Date:'), val('')]),
        ]),
      ]),
    ]),
    pw.Table(border: border, columnWidths: const {0: pw.FlexColumnWidth(2), 1: pw.FlexColumnWidth(2.2), 2: pw.FlexColumnWidth(0.8), 3: pw.FlexColumnWidth(1.8)}, children: [
      pw.TableRow(children: [lbl('Document Name:'), pw.Container(padding: const pw.EdgeInsets.all(4), child: _t(name, bold: true)), pw.SizedBox(), pw.SizedBox()]),
      pw.TableRow(children: [lbl('Authorised by:'), pw.SizedBox(), lbl('Date:'), pw.SizedBox()]),
    ]),
  ]);
}

/// "CROP: Peppadew   BLOCK / ORCHARD NUMBER: Block 3" under the box.
pw.Widget _subject(List<(String, String)> parts, {String? right}) => pw.Padding(
      padding: const pw.EdgeInsets.only(top: 8, bottom: 6),
      child: pw.Row(children: [
        for (final (k, v) in parts) ...[
          _t('$k: ', size: 9, bold: true),
          pw.Container(
            padding: const pw.EdgeInsets.only(right: 24, bottom: 1),
            decoration: const pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(width: 0.5))),
            child: _t(v, size: 9),
          ),
          pw.SizedBox(width: 20),
        ],
        pw.Spacer(),
        if (right != null) _t(right, size: 7, color: _muted),
      ]),
    );

String _period(String from, String to) => '${fmtDateDisplay(from)} to ${fmtDateDisplay(to)}';

String _stamp() {
  final n = DateTime.now();
  return '${fmtDateDisplay(toDateStr(n))} ${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';
}

pw.Widget _pageFoot(pw.Context ctx, String farmName, pw.Widget? last) => pw.Column(children: [
      if (last != null && ctx.pageNumber == ctx.pagesCount) ...[pw.SizedBox(height: 10), last],
      pw.SizedBox(height: 4),
      pw.Align(alignment: pw.Alignment.centerRight, child: _t('$farmName  -  page ${ctx.pageNumber} of ${ctx.pagesCount}  -  printed ${_stamp()}', size: 6.5, color: _muted)),
    ]);

pw.Widget _signBox(String label) => pw.SizedBox(
      width: 230,
      child: pw.Table(border: pw.TableBorder.all(color: _muted, width: 0.5), columnWidths: const {0: pw.FlexColumnWidth(1), 1: pw.FlexColumnWidth(1)}, children: [
        pw.TableRow(children: [pw.Padding(padding: const pw.EdgeInsets.all(3), child: _t(label, size: 7)), pw.Padding(padding: const pw.EdgeInsets.all(3), child: _t('DATE:', size: 7))]),
        pw.TableRow(children: [pw.SizedBox(height: 14), pw.SizedBox(height: 14)]),
      ]),
    );

/// The applications of [kind] on [farmId] in [from]..[to], grouped by
/// block and crop (each its own sheet), blocks by name, oldest first.
List<((ProductionBlock?, Planting?), List<AgroApplication>)> _groups(ProductionData data, String kind, String farmId, String from, String to) {
  final inPeriod = data.applications.where((a) => a.farmId == farmId && a.date.compareTo(from) >= 0 && a.date.compareTo(to) <= 0);
  // The fertilizer record also has the foliar fertilizers sprayed with the chemicals.
  final apps = (kind == 'fertilizer' ? feedingApplications(inPeriod, data.productsById) : inPeriod.where((a) => a.kind == kind)).toList()
    ..sort((a, b) => a.date.compareTo(b.date) != 0 ? a.date.compareTo(b.date) : (a.startTime ?? '').compareTo(b.startTime ?? ''));
  final by = <String, List<AgroApplication>>{};
  for (final a in apps) {
    (by['${a.blockId}|${a.plantingId ?? ''}'] ??= []).add(a);
  }
  final out = [for (final list in by.values) ((data.block(list.first.blockId), data.planting(list.first.plantingId)), list)];
  out.sort((x, y) {
    final c = (x.$1.$1?.name ?? '').toLowerCase().compareTo((y.$1.$1?.name ?? '').toLowerCase());
    return c != 0 ? c : (x.$1.$2?.plantedOn ?? '').compareTo(y.$1.$2?.plantedOn ?? '');
  });
  return out;
}

pw.Widget _empty(String what) => pw.Padding(padding: const pw.EdgeInsets.all(20), child: _t(what, size: 10, color: _muted));

/// The quantity column: per 100 L water (spray mixed in water) or per ha,
/// with the total under it.
(String, String) _quantity(AgroApplication a, AppProduct l, AgroProduct? p) {
  final unit = p?.unit ?? '';
  final per = (a.isSpray ? applicationRate(l.quantity, unit, waterL: a.waterL, perWater: true) : null) ?? applicationRate(l.quantity, unit, area: a.areaHa);
  final total = 'Total ${fmtQty(l.quantity, unit)}${a.areaHa == null ? '' : ' on ${fmtHa(a.areaHa)}'}';
  return per == null ? (fmtQty(l.quantity, unit), a.areaHa == null ? '' : 'on ${fmtHa(a.areaHa)}') : (fmtQty(per.$1, per.$2), total);
}

String _dates(AgroApplication a) {
  final d = fmtDateDisplay(a.date);
  return a.endDate == null ? d : '$d -\n${fmtDateDisplay(a.endDate)}';
}

String _times(AgroApplication a) => [a.startTime, a.endTime].whereType<String>().where((t) => t.isNotEmpty).join(' - ');

/// The chemical spraying record (REC-FV-32.02): one sheet per block and
/// crop, a row per product in the tank mix.
Future<pw.Document> buildSprayRegister({required ProductionData data, required String farmId, required String farmName, required String from, required String to}) async {
  final doc = pw.Document();
  final logo = await _logo();
  final groups = _groups(data, 'spray', farmId, from, to);
  for (final ((block, planting), apps) in groups.isEmpty ? [((null, null), <AgroApplication>[])] : groups) {
    _sprayPages(doc, logo, data,
        farmName: farmName,
        name: 'CHEMICAL SPRAYING RECORD',
        globalGap: isGlobalGapFarm(farmName),
        crop: planting?.label ?? (block == null ? '' : 'No crop'),
        plantingCrop: planting?.crop,
        blockName: block?.name ?? '',
        right: _period(from, to),
        apps: apps,
        empty: 'No sprays on $farmName from ${_period(from, to)}.');
  }
  return doc;
}

/// Whether crop [p] on [farmName] has a GLOBAL GAP spray report too: a
/// GLOBAL GAP farm (Doornbult) and a buyer's guide for the crop there.
bool hasGlobalGapSprayReport(ProductionData data, String farmName, Planting p) =>
    isGlobalGapFarm(farmName) && guideFor(data.sprayGuide, data.block(p.blockId)?.farmId ?? '', p.crop).isNotEmpty;

/// The spray report of one field / block / nethouse and crop: every spray
/// from planting to the last harvest (to today while it still grows). With
/// [globalGap] (Doornbult): only the chemicals on the buyer's guide (the
/// Peppadew Plant Protection Guide); else every spray -- on Doornbult
/// called the actual spray report.
Future<pw.Document> buildPlantingSprayReport({required ProductionData data, required String farmName, required Planting planting, bool globalGap = false, String? today}) async {
  final doc = pw.Document();
  final logo = await _logo();
  final day = today ?? todayStr();
  final block = data.block(planting.blockId);
  final (from, to) = sprayReportPeriod(planting, day);
  final guide = guideFor(data.sprayGuide, block?.farmId ?? '', planting.crop);
  var apps = plantingSprays(data.applications, planting, day);
  if (globalGap) apps = onGuideOnly(apps, guide, data.productsById);
  final period = '${from == null ? 'Not planted yet' : 'Planted ${fmtDateDisplay(from)}'} to ${planting.harvestEnd == null ? 'today ${fmtDateDisplay(to)} (still growing)' : 'last harvest ${fmtDateDisplay(to)}'}';
  final gg = isGlobalGapFarm(farmName);
  _sprayPages(doc, logo, data,
      farmName: farmName,
      name: globalGap ? 'CHEMICAL SPRAYING RECORD' : (gg ? 'CHEMICAL SPRAYING RECORD -- ACTUAL' : 'CHEMICAL SPRAYING RECORD'),
      globalGap: globalGap,
      crop: planting.label,
      plantingCrop: planting.crop,
      blockName: block?.name ?? '',
      right: period,
      note: globalGap
          ? 'Only the chemicals on the ${guide.isEmpty ? 'buyer\'s guide' : guide.first.guide}${guide.isEmpty || guide.first.revised == null ? '' : ' (revised ${guide.first.revised})'}.'
          : (gg ? 'Every spray, as done.' : null),
      apps: apps,
      empty: 'No sprays on ${block?.name ?? 'this block'} for the ${planting.label}${globalGap ? ' with a chemical on the guide' : ''}.');
  return doc;
}

void _sprayPages(pw.Document doc, pw.MemoryImage logo, ProductionData data,
    {required String farmName,
    required String name,
    required bool globalGap,
    required String crop,
    required String? plantingCrop,
    required String blockName,
    required String right,
    required List<AgroApplication> apps,
    required String empty,
    String? note}) {
  final products = data.productsById;
  const widths = {
    0: pw.FlexColumnWidth(1.25),
    1: pw.FlexColumnWidth(1.25),
    2: pw.FlexColumnWidth(1.35),
    3: pw.FlexColumnWidth(1.3),
    4: pw.FlexColumnWidth(1.45),
    5: pw.FlexColumnWidth(1.1),
    6: pw.FlexColumnWidth(0.8),
    7: pw.FlexColumnWidth(0.8),
    8: pw.FlexColumnWidth(1.1),
    9: pw.FlexColumnWidth(1.25),
    10: pw.FlexColumnWidth(1.25),
    11: pw.FlexColumnWidth(1.1),
  };
  final header = pw.TableRow(repeat: true, children: [
    for (final h in [
      'Date\n(start and end dates)',
      'Product trade name',
      'Active ingredient / Beneficial organism',
      'Quantity (per 100L water) or per ha.',
      'Justification /reason',
      'Equipment used',
      'Pre-\nharvest\ndays',
      'Safety\nwear',
      'Weather',
      'Operator (full name)',
      'Authorised by (full name)',
      'Actual harvest date',
    ])
      _head(h),
  ]);
  pw.Widget legend() => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        _t([for (final (i, s) in AgroApplication.safetyItems.indexed) '${i + 1}. ${s.toUpperCase()}'].join('      '), size: 7.5),
        pw.SizedBox(height: 4),
        _signBox('REVISED BY:'),
      ]);
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4.landscape,
    margin: const pw.EdgeInsets.all(22),
    header: (ctx) => pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
      _docBox(logo, docNo: ProductionDocs.spray, name: name, globalGap: globalGap),
      _subject([('CROP', crop), ('BLOCK / ORCHARD NUMBER', blockName)], right: right),
      if (note != null) pw.Padding(padding: const pw.EdgeInsets.only(bottom: 4), child: _t(note, size: 8, bold: true)),
    ]),
    footer: (ctx) => _pageFoot(ctx, farmName, legend()),
    build: (ctx) => [
      if (apps.isEmpty)
        _empty(empty)
      else
        pw.Table(border: pw.TableBorder.all(color: _ink, width: 0.6), columnWidths: widths, children: [
          header,
          for (final a in apps)
            for (final (i, l) in (a.products.isEmpty ? [AppProduct(applicationId: a.id, productId: '', quantity: 0)] : a.products).indexed)
              _sprayRow(a, l, products[l.productId], first: i == 0, products: products, crop: plantingCrop),
        ]),
    ],
  ));
}

pw.TableRow _sprayRow(AgroApplication a, AppProduct l, AgroProduct? p, {required bool first, required Map<String, AgroProduct> products, String? crop}) {
  final (q, total) = _quantity(a, l, p);
  final reg = (p?.registrationNo ?? '').isEmpty ? null : 'Reg. ${p!.registrationNo}';
  final harvest = earliestHarvest(a, products, crop: crop);
  final phi = p?.phiFor(crop);
  final late = a.harvestDate != null && harvest != null && a.harvestDate!.compareTo(harvest) < 0;
  return pw.TableRow(verticalAlignment: pw.TableCellVerticalAlignment.top, children: [
    first ? _cell(_dates(a), sub: _times(a)) : _cell(''),
    _cell(p?.name ?? '?', bold: true, sub: reg),
    _cell(p?.activeIngredient ?? ''),
    _cell(q, sub: total),
    first ? _cell(a.target ?? '', sub: a.surplus == null ? null : 'Left-over mix: ${a.surplus}') : _cell(''),
    first ? _cell(a.equipment ?? '', sub: a.waterL == null ? null : '${fmtQty(a.waterL, 'L')} water') : _cell(''),
    _cell(phi == null ? '' : '$phi', center: true, sub: p?.reiHours == null ? null : 'REI ${p!.reiHours} h'),
    first ? _cell(a.safetyNumbers.join(', '), center: true) : _cell(''),
    first ? _cell(a.weather ?? '') : _cell(''),
    first ? _cell(a.operatorName ?? '') : _cell(''),
    first ? _cell(a.recommendedBy ?? '') : _cell(''),
    first ? _cell(a.harvestDate == null ? '' : fmtDateDisplay(a.harvestDate), sub: harvest == null ? null : '${late ? 'BEFORE' : 'Not before'} ${fmtDateDisplay(harvest)}') : _cell(''),
  ]);
}

String _tons(double kg) => (kg / 1000).toStringAsFixed(3);

const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];

/// The fertilizer application record (REC-FV-29.01): one sheet per block
/// and crop, a row per fertilizer, with the N, P and K (tons) it put on and
/// a total for each month.
Future<pw.Document> buildFertilizerRegister({required ProductionData data, required String farmId, required String farmName, required String from, required String to}) async {
  final doc = pw.Document();
  final logo = await _logo();
  final products = data.productsById;
  final groups = _groups(data, 'fertilizer', farmId, from, to);
  const widths = {
    0: pw.FlexColumnWidth(1),
    1: pw.FlexColumnWidth(1.6),
    2: pw.FlexColumnWidth(1.4),
    3: pw.FlexColumnWidth(1.4),
    4: pw.FlexColumnWidth(1.4),
    5: pw.FlexColumnWidth(1),
    6: pw.FlexColumnWidth(1.1),
    7: pw.FlexColumnWidth(1.1),
    8: pw.FlexColumnWidth(1.1),
  };
  final header = pw.TableRow(repeat: true, children: [
    for (final h in [
      'Date',
      'Product trade name',
      'Quantity (per 100L water) or per ha.',
      'Operator',
      'Authorized by:',
      'Organic /Inorganic',
      'Total N used per month(tons)',
      'Total P used per month(tons)',
      'Total K used per month(tons)',
    ])
      _head(h),
  ]);
  for (final ((block, planting), apps) in groups.isEmpty ? [((null, null), <AgroApplication>[])] : groups) {
    final rows = <pw.TableRow>[header];
    String? month;
    var n = 0.0, p = 0.0, k = 0.0;
    void total() {
      if (month == null) return;
      final m = int.parse(month.substring(5, 7));
      rows.add(pw.TableRow(decoration: pw.BoxDecoration(color: _shade), children: [
        _cell('Total ${_months[m - 1]} ${month.substring(0, 4)}', bold: true),
        for (var i = 0; i < 5; i++) _cell(''),
        _cell(_tons(n), bold: true, center: true),
        _cell(_tons(p), bold: true, center: true),
        _cell(_tons(k), bold: true, center: true),
      ]));
      n = p = k = 0;
    }

    for (final a in apps) {
      final m = a.date.substring(0, 7);
      if (m != month) {
        total();
        month = m;
      }
      for (final (i, l) in a.products.indexed) {
        final pr = products[l.productId];
        final (q, sub) = _quantity(a, l, pr);
        final kg = nutrientsKg(a.withProducts([l]), products);
        n += kg.n;
        p += kg.p;
        k += kg.k;
        bool has(double? v) => (v ?? 0) > 0;
        rows.add(pw.TableRow(verticalAlignment: pw.TableCellVerticalAlignment.top, children: [
          i == 0 ? _cell(fmtDateDisplay(a.date), sub: a.isSpray ? 'Foliar (in the spray)' : a.method) : _cell(''),
          _cell(pr?.name ?? '?', bold: true, sub: (pr?.nutrients ?? '').isEmpty ? null : pr!.nutrients!),
          _cell(q, sub: sub),
          i == 0 ? _cell(a.operatorName ?? '') : _cell(''),
          i == 0 ? _cell(a.recommendedBy ?? '') : _cell(''),
          _cell(pr?.organic == null ? '' : (pr!.organic! ? 'Organic' : 'Inorganic'), center: true),
          _cell(has(pr?.nPct) ? _tons(kg.n) : '', center: true),
          _cell(has(pr?.pPct) ? _tons(kg.p) : '', center: true),
          _cell(has(pr?.kPct) ? _tons(kg.k) : '', center: true),
        ]));
      }
    }
    total();
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(22),
      header: (ctx) => pw.Column(children: [
        _docBox(logo, docNo: ProductionDocs.fertilizer, name: 'FERTILIZER APPLICATION RECORD', globalGap: isGlobalGapFarm(farmName)),
        _subject([('CROP TYPE', planting?.label ?? (block == null ? '' : 'No crop')), ('BLOCK/FIELD/GREENHOUSE/ORCHARD NUMBER', block?.name ?? '')], right: _period(from, to)),
      ]),
      footer: (ctx) => _pageFoot(ctx, farmName, pw.Align(alignment: pw.Alignment.centerLeft, child: _signBox('Reviewed by:'))),
      build: (ctx) => [
        if (apps.isEmpty)
          _empty('No fertilizer applications on $farmName from ${_period(from, to)}.')
        else
          pw.Table(border: pw.TableBorder.all(color: _ink, width: 0.6), columnWidths: widths, children: rows),
      ],
    ));
  }
  return doc;
}

/// The stock sheet (REC-FV-20.04.01 for the fertilizer shed): a sheet per
/// product in [shed] with every movement in [from]..[to] -- Date, Incoming,
/// Outgoing, Balance, Order date, Signature -- from the balance brought
/// forward. Stock counts show what was counted and the difference.
Future<pw.Document> buildStockSheet({
  required ProductionData data,
  required String farmId,
  required String farmName,
  required String kind,
  required String from,
  required String to,
}) async {
  final doc = pw.Document();
  final logo = await _logo();
  final chem = kind == 'chemical';
  final names = data.blockNames;
  // A chemical's pack sizes are one product (one sheet, the name without the size).
  final products = [for (final p in data.products.where((p) => p.kind == kind)) if (shedProduct(p, data.products).id == p.id) p]
    ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  const widths = {0: pw.FlexColumnWidth(1), 1: pw.FlexColumnWidth(2), 2: pw.FlexColumnWidth(1.6), 3: pw.FlexColumnWidth(1.4), 4: pw.FlexColumnWidth(1.1), 5: pw.FlexColumnWidth(1.6)};
  final header = pw.TableRow(repeat: true, children: [for (final h in ['Date', 'Incoming', 'Outgoing', 'Balance', 'Order date', 'Signature']) _head(h)]);
  final sheets = <(AgroProduct, double, List<StockLine>)>[];
  for (final p in products) {
    final card = stockCard(farmId, p.id, data.moves, data.applications, blockNames: names, ids: packIds(p, data.products));
    final before = card.where((l) => l.date.compareTo(from) < 0).toList();
    final inside = card.where((l) => l.date.compareTo(from) >= 0 && l.date.compareTo(to) <= 0).toList();
    if (inside.isEmpty && (before.isEmpty || before.last.balance.abs() < 0.0005)) continue;
    sheets.add((p, before.isEmpty ? 0 : before.last.balance, inside));
  }
  final docName = chem ? 'CHEMICAL STOCK SHEET' : 'FERTILIZER STOCK SHEET';
  for (final (p, opening, lines) in sheets.isEmpty ? [(null, 0.0, <StockLine>[])] : sheets.map((s) => (s.$1 as AgroProduct?, s.$2, s.$3))) {
    final unit = p?.unit ?? '';
    doc.addPage(pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(22),
      header: (ctx) => pw.Column(children: [
        _docBox(logo, docNo: chem ? '' : ProductionDocs.fertilizerStock, name: docName, globalGap: isGlobalGapFarm(farmName)),
        _subject([('PRODUCT', p == null ? '' : '${chem ? shedName(p.name) : p.name} ($unit)'), ('STORE', '$farmName ${chem ? 'chemical' : 'fertilizer'} shed')], right: _period(from, to)),
      ]),
      footer: (ctx) => _pageFoot(ctx, farmName, null),
      build: (ctx) => [
        if (p == null)
          _empty('No ${chem ? 'chemicals' : 'fertilizers'} in the $farmName shed from ${_period(from, to)}.')
        else
          pw.Table(border: pw.TableBorder.all(color: _ink, width: 0.6), columnWidths: widths, children: [
            header,
            pw.TableRow(children: [_cell(fmtDateDisplay(from), sub: 'Brought forward'), _cell(''), _cell(''), _cell(fmtQty(opening, unit), bold: true), _cell(''), _cell('')]),
            for (final l in lines) _stockRow(l, unit),
          ]),
      ],
    ));
  }
  return doc;
}

pw.TableRow _stockRow(StockLine l, String unit) {
  final m = l.move;
  final a = l.application;
  final inc = l.change > 0.0005;
  final out = l.change < -0.0005;
  final detail = [
    if ((m?.invoiceNo ?? '').isNotEmpty) 'Inv. ${m!.invoiceNo}',
    if ((m?.expiryDate ?? '').isNotEmpty) 'Expires ${fmtDateDisplay(m!.expiryDate)}',
    if (a != null && (a.operatorName ?? '').isNotEmpty) a.operatorName!,
    if (m != null && (m.doneBy ?? '').isNotEmpty) m.doneBy!,
  ].join('  ');
  return pw.TableRow(verticalAlignment: pw.TableCellVerticalAlignment.top, children: [
    _cell(fmtDateDisplay(l.date)),
    inc ? _cell(fmtQty(l.change, unit), bold: true, sub: '${l.what}${detail.isEmpty ? '' : '\n$detail'}') : _cell(''),
    out ? _cell(fmtQty(-l.change, unit), bold: true, sub: '${l.what}${detail.isEmpty ? '' : '\n$detail'}') : _cell(''),
    l.counted != null
        ? _cell(fmtQty(l.balance, unit), bold: true, sub: 'Counted${(l.difference ?? 0).abs() < 0.0005 ? ', no difference' : ', difference ${l.difference! > 0 ? '+' : ''}${fmtQty(l.difference, unit)}'}${detail.isEmpty ? '' : '\n$detail'}')
        : _cell(fmtQty(l.balance, unit)),
    _cell(m?.orderDate == null ? '' : fmtDateDisplay(m!.orderDate)),
    _cell(''),
  ]);
}

/// The list of chemicals approved for use (GLOBALG.A.P. v6): trade name,
/// active ingredient, registration no., the crops it is registered for,
/// withholding and re-entry periods.
Future<pw.Document> buildApprovedChemicals({required ProductionData data, required String farmName}) async {
  final doc = pw.Document();
  final logo = await _logo();
  final list = data.products.where((p) => p.isChemical && p.active).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  const widths = {0: pw.FlexColumnWidth(1.6), 1: pw.FlexColumnWidth(1.3), 2: pw.FlexColumnWidth(2), 3: pw.FlexColumnWidth(1.1), 4: pw.FlexColumnWidth(2.4), 5: pw.FlexColumnWidth(0.9), 6: pw.FlexColumnWidth(0.9)};
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4.landscape,
    margin: const pw.EdgeInsets.all(22),
    header: (ctx) => pw.Padding(padding: const pw.EdgeInsets.only(bottom: 8), child: _docBox(logo, docNo: '', name: 'APPROVED CHEMICALS LIST', globalGap: isGlobalGapFarm(farmName))),
    footer: (ctx) => _pageFoot(ctx, farmName, pw.Align(alignment: pw.Alignment.centerLeft, child: _signBox('Reviewed by:'))),
    build: (ctx) => [
      if (list.isEmpty)
        _empty('No chemicals on the list yet.')
      else
        pw.Table(border: pw.TableBorder.all(color: _ink, width: 0.6), columnWidths: widths, children: [
          pw.TableRow(repeat: true, children: [for (final h in ['Product trade name', 'Manufacturer', 'Active ingredient / Beneficial organism', 'Registration no.', 'Registered for the crops', 'Pre-harvest days', 'Re-entry (hours)']) _head(h)]),
          for (final p in list)
            pw.TableRow(children: [
              _cell(p.name, bold: true),
              _cell(p.manufacturer ?? ''),
              _cell(p.activeIngredient ?? ''),
              _cell(p.registrationNo ?? ''),
              _cell(p.crops ?? ''),
              _cell(p.phiByCrop.isNotEmpty ? p.phiByCropText : (p.phiDays?.toString() ?? ''), center: p.phiByCrop.isEmpty),
              _cell(p.reiHours?.toString() ?? '', center: true),
            ]),
        ]),
    ],
  ));
  return doc;
}


/// A request for quotation or an order to one supplier: who it's from,
/// the farm to deliver to, and each product with its pack size and
/// quantity.
Future<pw.Document> buildOrderPdf({required AgroOrder order, required String farmName}) async {
  final doc = pw.Document();
  final logo = await _logo();
  final quote = order.isQuote;
  pw.Widget field(String k, String v) => pw.Padding(
        padding: const pw.EdgeInsets.only(bottom: 3),
        child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          pw.SizedBox(width: 80, child: _t(k, size: 9, bold: true)),
          pw.Expanded(child: _t(v, size: 10)),
        ]),
      );
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.fromLTRB(32, 28, 32, 28),
    header: (ctx) => pw.Column(children: [
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
        pw.Image(logo, height: 48),
        pw.SizedBox(width: 14),
        pw.Expanded(
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            _t(quote ? 'REQUEST FOR QUOTATION' : 'ORDER', size: 18, bold: true, color: _rustDark),
            _t('Nanini Boerdery  -  NANINI 121 CC', size: 10, color: _muted),
          ]),
        ),
        pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
          _t(order.number, size: 13, bold: true),
          _t(fmtDateDisplay(order.madeOn ?? todayStr()), size: 9, color: _muted),
        ]),
      ]),
      pw.SizedBox(height: 8),
      pw.Container(height: 3, color: _rust),
      pw.SizedBox(height: 10),
    ]),
    footer: (ctx) => pw.Align(alignment: pw.Alignment.centerRight, child: _t('Page ${ctx.pageNumber} of ${ctx.pagesCount}', size: 7, color: _muted)),
    build: (ctx) => [
      field('To', order.supplier),
      field('From', 'Nanini Boerdery (NANINI 121 CC)'),
      field('Deliver to', farmName),
      pw.SizedBox(height: 10),
      pw.Table(
        border: pw.TableBorder.all(color: _ink, width: 0.6),
        columnWidths: const {0: pw.FixedColumnWidth(22), 1: pw.FlexColumnWidth(2.4), 2: pw.FlexColumnWidth(2.2), 3: pw.FlexColumnWidth(1.2), 4: pw.FlexColumnWidth(1.1)},
        children: [
          pw.TableRow(decoration: pw.BoxDecoration(color: _shade), children: [for (final h in ['#', 'Product', 'Active ingredient', 'Pack size', 'Quantity']) _head(h)]),
          for (final (i, l) in order.lines.indexed)
            pw.TableRow(children: [
              _cell('${i + 1}', center: true, size: 9),
              _cell(l.name, bold: true, size: 9),
              _cell(l.active ?? '', size: 9),
              _cell(l.pack ?? '', size: 9),
              _cell(fmtQty(l.quantity, l.unit), bold: true, size: 9),
            ]),
        ],
      ),
      if ((order.notes ?? '').trim().isNotEmpty) ...[pw.SizedBox(height: 10), field('Notes', order.notes!.trim())],
      pw.SizedBox(height: 14),
      _t(quote ? 'Please send your quotation for the above.' : 'Please deliver the above.', size: 10),
    ],
  ));
  return doc;
}
