import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../core/formatters.dart';
import 'game_breeding_models.dart';

/// Rows on a page: tall, to write in easily in the field.
const kMeasureRowsPerPage = 12;
const _rowHeight = 39.0;

/// At least this many empty rows at the end, for an animal not on the list
/// (more to fill the last page).
const kMeasureBlankRows = 4;

/// Empty rows after [animals] animals: at least [kMeasureBlankRows], up to a full last page.
int measureBlankRows(int animals) {
  final rows = animals + kMeasureBlankRows;
  final pages = (rows / kMeasureRowsPerPage).ceil();
  return pages * kMeasureRowsPerPage - animals;
}

/// The sheet's columns, as written in the field.
const kMeasureColumns = ['Tag', 'Birth date', 'RW', 'Tip-Tip', 'Inner Tip-Tip', 'Boss L', 'Boss R', 'SCI', 'Microchip nr'];

/// "2019-03-04" -> "4 Mar 2019"; a year ("2019") as it is.
String measureBorn(String? born) {
  final b = (born ?? '').trim();
  return b.length == 10 ? fmtDateDisplay(b) : b;
}

/// The PDF's built-in font has Latin-1 only.
String _latin(String s) => s.replaceAll(RegExp('[–—−]'), '-').replaceAll(RegExp('[^\u0000-ÿ]'), '?');

/// A sheet to take into the field and write the buffalo's horn measurements
/// on: each animal of [herdName] with its tag, birth date and microchip
/// filled in (a microchip not known yet: written in), and empty boxes for
/// RW, Tip-Tip, Inner Tip-Tip, Boss L, Boss R and SCI. [animals] in the
/// herd's order; a few empty rows at the end. A4 landscape.
Future<pw.Document> buildMeasureSheet({required String herdName, required List<GameAnimal> animals, bool naniniLogo = true}) async {
  final doc = pw.Document();
  final logo = naniniLogo ? pw.MemoryImage((await rootBundle.load('assets/images/hub-logo-print-green.png')).buffer.asUint8List()) : null;
  const ink = PdfColors.black;
  final muted = PdfColor.fromInt(0xFF545454);
  final shade = PdfColor.fromInt(0xFFEAF0EA);

  pw.Widget cell(String t, {bool bold = false, bool center = false}) => pw.Container(
        height: bold ? null : _rowHeight,
        padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        alignment: center ? pw.Alignment.center : pw.Alignment.centerLeft,
        child: pw.Text(_latin(t), style: pw.TextStyle(fontSize: bold ? 10 : 11, fontWeight: bold ? pw.FontWeight.bold : null, color: ink)),
      );

  pw.TableRow row(GameAnimal? a) => pw.TableRow(children: [
        cell(a?.tag ?? '', bold: false),
        cell(measureBorn(a?.born)),
        for (var i = 0; i < 6; i++) cell(''),
        cell(a?.microchip ?? ''),
      ]);

  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4.landscape,
    margin: const pw.EdgeInsets.all(24),
    header: (ctx) => pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 8),
      child: pw.Row(crossAxisAlignment: pw.CrossAxisAlignment.center, children: [
        if (logo != null) ...[pw.Image(logo, height: 34), pw.SizedBox(width: 12)],
        pw.Expanded(
          child: pw.Text(_latin('BUFFALO MEASUREMENTS  --  ${herdName.toUpperCase()}'),
              style: pw.TextStyle(fontSize: 14, fontWeight: pw.FontWeight.bold, color: ink)),
        ),
        pw.Text('Date: ________________    Measured by: ______________________', style: pw.TextStyle(fontSize: 10, color: ink)),
      ]),
    ),
    footer: (ctx) => pw.Align(
      alignment: pw.Alignment.centerRight,
      child: pw.Text('Page ${ctx.pageNumber} of ${ctx.pagesCount}  ·  RW: Rowland Ward  ·  SCI: Tip-Tip + Boss L + Boss R',
          style: pw.TextStyle(fontSize: 7, color: muted)),
    ),
    build: (ctx) => [
      pw.Table(
        border: pw.TableBorder.all(color: ink, width: 0.6),
        columnWidths: const {
          0: pw.FlexColumnWidth(1.3),
          1: pw.FlexColumnWidth(1.3),
          2: pw.FlexColumnWidth(1),
          3: pw.FlexColumnWidth(1),
          4: pw.FlexColumnWidth(1.2),
          5: pw.FlexColumnWidth(1),
          6: pw.FlexColumnWidth(1),
          7: pw.FlexColumnWidth(1),
          8: pw.FlexColumnWidth(2.2),
        },
        children: [
          pw.TableRow(
            repeat: true,
            decoration: pw.BoxDecoration(color: shade),
            children: [for (final c in kMeasureColumns) cell(c, bold: true, center: c != 'Tag' && c != 'Microchip nr')],
          ),
          for (final a in animals) row(a),
          for (var i = 0; i < measureBlankRows(animals.length); i++) row(null),
        ],
      ),
    ],
  ));
  return doc;
}
