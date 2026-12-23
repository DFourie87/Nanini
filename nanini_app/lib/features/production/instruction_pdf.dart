import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/formatters.dart';
import 'production_data.dart';
import 'production_models.dart';

// The farm's own instruction sheet (not a GLOBALG.A.P. record): the hub's
// letterhead, ink-friendly red outlines.
final _rust = PdfColor.fromInt(0xFFEC1F24);
final _rustDark = PdfColor.fromInt(0xFFC41A1E);
final _muted = PdfColor.fromInt(0xFF4A4A4A);
final _red = PdfColor.fromInt(0xFFC81E1E); // NaniniColors.red
final _line = PdfColor.fromInt(0xFFE4D6C3);
final _ink = PdfColor.fromInt(0xFF2B2B2B);

/// Only characters the built-in PDF font has.
String _safe(String s) => s
    .replaceAll(RegExp('[\u2013\u2014]'), '-')
    .replaceAll(RegExp('[\u2018\u2019]'), "'")
    .replaceAll(RegExp('[\u201C\u201D]'), '"')
    .replaceAll('\u2026', '...')
    .replaceAll(RegExp(r'[^\x09\x0A\x0D\x20-\x7E\xA0-\xFF]'), '?');

pw.Widget _t(String s, {double size = 10, bool bold = false, PdfColor? color}) =>
    pw.Text(_safe(s), style: pw.TextStyle(fontSize: size, fontWeight: bold ? pw.FontWeight.bold : null, color: color ?? _ink));

/// A section: its heading underlined in red, then [children].
pw.Widget _section(String title, List<pw.Widget> children) => pw.Padding(
      padding: const pw.EdgeInsets.only(top: 12),
      child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.stretch, children: [
        pw.Container(
          padding: const pw.EdgeInsets.only(bottom: 3),
          decoration: pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: _rust, width: 1.5))),
          child: _t(title.toUpperCase(), size: 10, bold: true, color: _rustDark),
        ),
        pw.SizedBox(height: 5),
        ...children,
      ]),
    );

/// Label and value boxes, [perRow] to a row.
pw.Widget _grid(List<(String, String)> items, {int perRow = 3}) {
  pw.Widget box((String, String) e) => pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 5),
        decoration: pw.BoxDecoration(border: pw.Border.all(color: _line, width: 0.8), borderRadius: pw.BorderRadius.circular(4)),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          _t(e.$1, size: 7.5, color: _muted),
          pw.SizedBox(height: 2),
          _t(e.$2.isEmpty ? '-' : e.$2, size: 11, bold: true),
        ]),
      );
  final rows = <pw.Widget>[];
  for (var i = 0; i < items.length; i += perRow) {
    final part = items.sublist(i, (i + perRow).clamp(0, items.length));
    rows.add(pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 5),
      child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
        for (var k = 0; k < perRow; k++) ...[
          if (k > 0) pw.SizedBox(width: 5),
          pw.Expanded(child: k < part.length ? box(part[k]) : pw.SizedBox()),
        ],
      ]),
    ));
  }
  return pw.Column(children: rows);
}

/// A line to write on: label, then a ruled space.
pw.Widget _fill(String label) => pw.Expanded(
      child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.end, children: [
        _t(label, size: 9, color: _muted),
        pw.SizedBox(width: 4),
        pw.Expanded(child: pw.Container(height: 16, decoration: pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: _ink, width: 0.6))))),
      ]),
    );

/// The pivot cut in half: each half's loads and the full bags in each.
pw.Widget _pivot(AgroProduct p, PivotLoads? l) {
  final name = shedName(p.name);
  if (l == null) return _t('$name: no bag size in its name (e.g. 50KG) -- the bags per load can\'t be worked out.', bold: true, color: _rustDark);
  pw.Widget half(String title) => pw.Padding(
        padding: const pw.EdgeInsets.symmetric(horizontal: 6),
        child: pw.Column(mainAxisAlignment: pw.MainAxisAlignment.center, children: [
          _t(title, size: 9, bold: true, color: _rustDark),
          pw.SizedBox(height: 3),
          _t('${l.loads.length} ${l.loads.length == 1 ? 'load' : 'loads'}', size: 12, bold: true),
          for (final (i, b) in l.loads.indexed) _t('Load ${i + 1}: $b bags', size: 9),
          _t(fmtQty(l.kgPerHalf, 'kg'), size: 8, color: _muted),
        ]),
      );
  return pw.Padding(
    padding: const pw.EdgeInsets.only(top: 8),
    child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
      pw.Container(
        width: 140,
        height: 140,
        decoration: pw.BoxDecoration(shape: pw.BoxShape.circle, border: pw.Border.all(color: _rust, width: 1.5)),
        child: pw.Row(children: [
          pw.Expanded(child: half('HALF 1')),
          pw.Container(width: 1.5, color: _rust),
          pw.Expanded(child: half('HALF 2')),
        ]),
      ),
      pw.SizedBox(width: 16),
      pw.Expanded(
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          _t(name, size: 11, bold: true),
          _t('${fmtQty(l.bagKg, 'kg')} bags: ${l.bagsPerHalf} bags a half, ${l.totalBags} bags in all (${fmtQty(l.totalKg, 'kg')}).'),
          _t('A load: at most ${fmtQty(kViconMaxKg, 'kg')}. Full bags only.', size: 9, color: _muted),
        ]),
      ),
    ]),
  );
}

/// The instruction to take to the field: where and when, what and how much,
/// how, who; room to write what was used, then marked completed on the phone.
Future<pw.Document> buildInstructionPdf({required ProductionData data, required AgroInstruction instruction, required String farmName}) async {
  final doc = pw.Document();
  final logo = pw.MemoryImage((await rootBundle.load('assets/images/hub-logo-print.png')).buffer.asUint8List());
  final i = instruction;
  final a = i.toDraft();
  final spray = i.kind == 'spray';
  final products = data.productsById;
  final block = data.block(i.blockId);
  final planting = data.planting(i.plantingId);
  final harvest = spray ? earliestHarvest(a, products, crop: planting?.crop) : null;
  final rei = spray ? reEntryHours(a, products) : null;
  final area = i.areaHa ?? 0;
  final setup = !spray && i.method == 'Broadcast' && i.equipment == kViconRoM && area > 0;
  final pivot = pivotPlan(data, a);
  // A spray: mixed one tank (or, for knapsacks, one 200 L drum) at a time.
  final fill = spray && (i.waterL ?? 0) > 0 ? sprayFill(i.equipment) : null;
  final n = DateTime.now();
  final printed = '${fmtDateDisplay(toDateStr(n))} ${n.hour.toString().padLeft(2, '0')}:${n.minute.toString().padLeft(2, '0')}';

  pw.Widget head(String s) => pw.Padding(padding: const pw.EdgeInsets.all(5), child: _t(s, size: 8.5, bold: true, color: _rustDark));
  pw.Widget cell(String s, {bool bold = false, String? sub, String? warn}) => pw.Padding(
        padding: const pw.EdgeInsets.all(5),
        child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
          _t(s, size: 10, bold: bold),
          if (sub != null && sub.isNotEmpty) _t(sub, size: 7.5, color: _muted),
          if (warn != null) _t(warn, size: 7.5, bold: true, color: _red),
        ]),
      );
  // The buyer's spray guide for this farm and crop (Peppadew on Doornbult).
  final guide = spray ? guideFor(data.sprayGuide, i.farmId, planting?.crop) : const <SprayGuideLine>[];

  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.fromLTRB(32, 28, 32, 24),
    header: (ctx) => pw.Column(children: [
      pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
        pw.Image(logo, height: 48),
        pw.SizedBox(width: 14),
        pw.Expanded(
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
            _t(spray ? 'SPRAY INSTRUCTION' : 'FERTILIZER INSTRUCTION', size: 18, bold: true, color: _rustDark),
            pw.SizedBox(height: 2),
            _t('Nanini Boerdery  -  $farmName', size: 10, color: _muted),
          ]),
        ),
        pw.Container(
          padding: const pw.EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: pw.BoxDecoration(border: pw.Border.all(color: _rust, width: 1.5), borderRadius: pw.BorderRadius.circular(6)),
          child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
            _t('TO BE DONE ON', size: 7.5, bold: true, color: _rustDark),
            pw.SizedBox(height: 2),
            _t(fmtDateDisplay(i.plannedOn), size: 13, bold: true),
          ]),
        ),
      ]),
      pw.SizedBox(height: 8),
      pw.Container(height: 3, color: _rust),
    ]),
    footer: (ctx) => pw.Align(
      alignment: pw.Alignment.centerRight,
      child: _t('Printed $printed  -  page ${ctx.pageNumber} of ${ctx.pagesCount}', size: 7, color: _muted),
    ),
    build: (ctx) => [
      _section('Where', [
        _grid([
          ('Field / block', block?.name ?? '?'),
          ('Area', i.areaHa == null ? '' : fmtHa(i.areaHa)),
          ('Crop', planting?.label ?? 'No crop'),
        ]),
      ]),
      _section(spray ? 'What to spray' : 'What to put on', [
        pw.Table(
          border: pw.TableBorder(horizontalInside: pw.BorderSide(color: _line, width: 0.6), bottom: pw.BorderSide(color: _line, width: 0.6)),
          columnWidths: fill == null
              ? const {0: pw.FlexColumnWidth(2.3), 1: pw.FlexColumnWidth(1.9), 2: pw.FlexColumnWidth(1.3), 3: pw.FlexColumnWidth(1.4), 4: pw.FlexColumnWidth(1.3)}
              : const {0: pw.FlexColumnWidth(2.1), 1: pw.FlexColumnWidth(1.6), 2: pw.FlexColumnWidth(1.2), 3: pw.FlexColumnWidth(1.2), 4: pw.FlexColumnWidth(1.5), 5: pw.FlexColumnWidth(1.0)},
          children: [
            pw.TableRow(
              decoration: pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: _rust, width: 1.5))),
              children: [
                head(spray ? 'Chemical' : 'Fertilizer'),
                head(spray ? 'Active ingredient' : 'Nutrients'),
                head('Rate'),
                head('Total for the block'),
                if (fill != null) head('Per ${fmtQty(fill.litres, 'L')} ${fill.word}'),
                head('Used'),
              ],
            ),
            for (final l in i.products)
              () {
                final p = products[l.productId];
                final unit = p?.unit ?? '';
                final perWater = spray ? applicationRate(l.quantity, unit, waterL: i.waterL, perWater: true) : null;
                final perHa = applicationRate(l.quantity, unit, area: i.areaHa);
                return pw.TableRow(children: [
                  () {
                    final g = p == null || guide.isEmpty ? null : guideLineFor(p, guide);
                    final as = guide.isEmpty ? null : products[p?.globalGapAs];
                    return cell(
                      p == null ? '?' : (p.isChemical ? p.name : shedName(p.name)),
                      bold: true,
                      sub: [
                        if (spray && (p?.registrationNo ?? '').isNotEmpty) 'Reg. ${p!.registrationNo}',
                        if (as != null) 'GLOBAL GAP spray report: shown as ${as.name}' else if (g != null) '${g.guide}: ${g.dose ?? ''}',
                      ].join('\n'),
                      warn: guide.isNotEmpty && g == null && as == null ? 'NOT ON THE ${guide.first.guide.toUpperCase()} -- banned for GLOBAL GAP' : null,
                    );
                  }(),
                  cell(spray ? (p?.activeIngredient ?? '') : (p?.nutrients ?? '')),
                  cell([if (perWater != null) fmtQty(perWater.$1, perWater.$2), if (perHa != null) fmtQty(perHa.$1, perHa.$2)].join('\n')),
                  cell(fmtQty(l.quantity, unit), bold: true),
                  if (fill != null)
                    () {
                      final f = sprayFills(i.waterL!, fill.litres);
                      final per = sprayPerFill(l.quantity, i.waterL!, fill);
                      return f.full == 0
                          ? cell(fmtQty(l.quantity, unit), bold: true, sub: 'all in ${fmtQty(f.rest, 'L')}')
                          : cell(fmtQty(per.perFull, unit), bold: true, sub: per.last == null ? null : 'last ${fmtQty(f.rest, 'L')}: ${fmtQty(per.last, unit)}');
                    }(),
                  cell(''),
                ]);
              }(),
          ],
        ),
      ]),
      _section('How', [
        _grid([
          (spray ? 'Reason (pest, disease, weed)' : 'Why', i.target ?? ''),
          if (!spray) ('How it goes on', i.method ?? ''),
          (spray ? 'Sprayer' : 'Spreader / equipment', i.equipment ?? ''),
          if (spray) ('Water, total', i.waterL == null ? '' : fmtQty(i.waterL, 'L')),
          if (fill != null) (fill.word == 'drum' ? 'Mix in' : 'Tanks', sprayFillsText(i.waterL!, fill)),
        ]),
        if (setup)
          pw.Container(
            margin: const pw.EdgeInsets.only(top: 2),
            padding: const pw.EdgeInsets.all(8),
            decoration: pw.BoxDecoration(border: pw.Border.all(color: _line, width: 0.8), borderRadius: pw.BorderRadius.circular(4)),
            child: pw.Column(crossAxisAlignment: pw.CrossAxisAlignment.start, children: [
              _t('Vicon RO-M setup: ${fmtQty(kSpreadWidthM, 'm')} wide at ${fmtQty(kSpreadSpeedKmh, 'km/h')}', bold: true),
              for (final l in i.products)
                _t('${shedName(products[l.productId]?.name ?? '?')}: ${fmtQty(l.quantity / area, 'kg')}/ha -- ${fmtQty(spreadKgPerMin(l.quantity / area), 'kg')} a minute must come out'),
              _t('Check: run the spreader for 1 minute and weigh what came out.', size: 9, color: _muted),
            ]),
          ),
      ]),
      if (pivot != null) _section('Pivot: spread in two halves', [for (final (p, l) in pivot) _pivot(p, l)]),
      if (spray && (harvest != null || (rei ?? 0) > 0))
        _section('Safety', [
          if (harvest != null) _t('No harvest before ${fmtDateDisplay(harvest)} (if sprayed on ${fmtDateDisplay(i.plannedOn)}).', bold: true),
          if ((rei ?? 0) > 0) _t('Nobody in the block for $rei hours after spraying.', bold: true),
          _t('Wear the safety wear on the label.', size: 9, color: _muted),
        ]),
      _section('Who', [
        _grid([('Who must do it', i.operatorName ?? ''), ('Authorised by', i.recommendedBy ?? '')], perRow: 2),
      ]),
      if ((i.notes ?? '').isNotEmpty) _section('Notes', [_t(i.notes!)]),
      _section('When it is done', [
        pw.Row(children: [_fill('Done on'), pw.SizedBox(width: 14), _fill(spray ? 'Started' : 'Done by'), if (spray) ...[pw.SizedBox(width: 14), _fill('Finished')]]),
        pw.SizedBox(height: 10),
        pw.Row(children: [if (spray) ...[_fill('Done by'), pw.SizedBox(width: 14)], _fill('Signature')]),
        pw.SizedBox(height: 10),
        _t('Write what was used in the Used column, then mark it completed on the phone (Spray & fertilizer) with the amounts used.', size: 9, color: _muted),
      ]),
    ],
  ));
  return doc;
}
