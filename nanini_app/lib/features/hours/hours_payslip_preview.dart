import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import '../../core/formatters.dart';
import '../employees/employees_models.dart';
import 'hours_models.dart';
import 'pdf_view_page.dart';

const _companyName = 'NANINI 121 CC T/A NANINI BOERDERY';
const _companyContact = [
  'E-MAIL: fourie05@gmail.com',
  'TEL: 082 790 7808 / 082 442 4329',
  'REG: 2000/026925/23',
  'VAT: 4840191854',
];
const _logoAssetPath = 'assets/images/hub-logo-print.png';
const _logoAspectRatio = 966 / 700;
const _headerBlockHeight = 92.0;

final _rust = PdfColor.fromInt(0xFFEC1F24);
final _rustDark = PdfColor.fromInt(0xFFC41A1E);
final _muted = PdfColor.fromInt(0xFF4A4A4A);
final _line = PdfColor.fromInt(0xFFE4D6C3);
final _ink = PdfColor.fromInt(0xFF2B2B2B);

// Ink-friendly: headings and table headers are outlined in red with red
// text on white, instead of solid red blocks.
pw.BoxDecoration _headDeco() => pw.BoxDecoration(border: pw.Border(bottom: pw.BorderSide(color: _rust, width: 1.5)));
pw.BoxDecoration _boxDeco() => pw.BoxDecoration(border: pw.Border.all(color: _rust, width: 1.5), borderRadius: pw.BorderRadius.circular(6));

/// Cash needs nothing extra on the payslip; bank transfer needs the bank
/// name and account number; ATM needs the phone number and that payday's
/// access code (kept on the payslip).
List<pw.Widget> _paymentLines(Employee employee, Payslip payslip, {double scale = 1}) {
  final style = pw.TextStyle(fontSize: 10 * scale);
  switch (employee.paymentMethod) {
    case PaymentMethod.bank:
      return [
        pw.Text('Bank transfer', style: style),
        pw.Text('Bank: ${employee.bankName ?? '-'}', style: style),
        pw.Text('Account: ${employee.bankAccountNo ?? '-'}', style: style),
      ];
    case PaymentMethod.atm:
      return [
        pw.Text('ATM', style: style),
        pw.Text('Phone number: ${employee.phoneNumber ?? '-'}', style: pw.TextStyle(fontSize: 11 * scale, fontWeight: pw.FontWeight.bold)),
        pw.Text('ATM access code: ${payslip.atmAccessCode ?? '-'}', style: pw.TextStyle(fontSize: 11 * scale, fontWeight: pw.FontWeight.bold)),
      ];
    case PaymentMethod.cash:
      return [pw.Text('Cash', style: style)];
  }
}

Future<pw.MemoryImage> _loadLogo() async => pw.MemoryImage((await rootBundle.load(_logoAssetPath)).buffer.asUint8List());

Future<pw.Document> buildPayslipPdf(Payslip payslip, Employee employee) async {
  final doc = pw.Document();
  _addPayslipPage(doc, payslip, employee, await _loadLogo());
  return doc;
}

pw.Widget _letterhead(pw.MemoryImage logo) => pw.Column(
      children: [
        pw.Row(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            pw.Image(logo, height: _headerBlockHeight * 0.7, width: _headerBlockHeight * 0.7 * _logoAspectRatio),
            pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.end,
              children: [
                pw.Text(_companyName, style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
                for (final l in _companyContact) pw.Text(l, style: pw.TextStyle(fontSize: 8, color: _muted)),
              ],
            ),
          ],
        ),
        pw.SizedBox(height: 8),
        pw.Container(height: 3, color: _rust),
        pw.SizedBox(height: 12),
      ],
    );

pw.Widget _titleBar(String title) => pw.Container(
      width: double.infinity,
      padding: const pw.EdgeInsets.symmetric(vertical: 8),
      decoration: _boxDeco(),
      child: pw.Center(child: pw.Text(title, style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold, color: _rustDark))),
    );

pw.Widget _table(List<String> headers, List<List<String>> rows, {List<String>? footer, Set<int> left = const {0}}) => pw.TableHelper.fromTextArray(
      headers: headers,
      data: [...rows, ?footer],
      headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, color: _rustDark, fontSize: 8),
      headerDecoration: _headDeco(),
      cellStyle: const pw.TextStyle(fontSize: 8),
      oddRowDecoration: pw.BoxDecoration(color: PdfColor.fromInt(0xFFFBF6EF)),
      border: pw.TableBorder.all(color: _line, width: 0.5),
      cellPadding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
      cellAlignment: pw.Alignment.centerRight,
      cellAlignments: {for (final i in left) i: pw.Alignment.centerLeft},
    );

/// A payroll run printed: a landscape summary page first (every worker's
/// names and ID, how the gross is made up, each deduction, nett and a column
/// for their signature, with totals), then each worker's payslip.
///
/// [preview]: before payroll is run -- the summary page only, marked so.
/// [twoPerPage]: the payslips 2 to an A4 page, to print (on a screen they're
/// one to a page, easier to read).
/// [tuckShops]: per employee id, the tuck shop debt per shop (name, amount)
/// -- a column per shop when the run has more than one.
Future<pw.Document> buildRunPdf({
  required String farmName,
  required List<(Payslip, Employee)> slips,
  bool preview = false,
  bool twoPerPage = false,
  Map<String, List<(String, double)>> tuckShops = const {},
}) async {
  final doc = pw.Document();
  final logo = await _loadLogo();
  // By surname, then name (the summary's first columns).
  final sorted = [...slips]
    ..sort((a, b) {
      final c = _surname(a.$2).toLowerCase().compareTo(_surname(b.$2).toLowerCase());
      return c != 0 ? c : a.$2.displayName.toLowerCase().compareTo(b.$2.displayName.toLowerCase());
    });
  final ps = sorted.map((s) => s.$1).toList();
  double sum(double Function(Payslip) f) => ps.fold<double>(0, (a, p) => a + f(p));
  final first = ps.map((p) => p.periodStart).reduce((a, b) => a.compareTo(b) <= 0 ? a : b);

  // One column per item of gross pay and per deduction; an item nobody in
  // this run has (e.g. kg, rent) is left out.
  double extraOf(Payslip p, String key) => p.extras
      .where((x) => '${x['description'] ?? ''}'.trim().toLowerCase() == key)
      .fold<double>(0, (a, x) => a + ((x['amount'] as num?)?.toDouble() ?? 0));
  final extraKeys = <String, String>{
    for (final p in ps)
      for (final x in p.extras) '${x['description'] ?? ''}'.trim().toLowerCase(): '${x['description'] ?? ''}'.trim(),
  };
  // A work group's line ("Hours: Potatoes - packhouse") as a short heading: "Packhouse".
  String groupLabel(String description) {
    final g = description.replaceFirst(RegExp(r'^Hours:\s*'), '').replaceFirst(RegExp(r'^Potatoes\s*-\s*', caseSensitive: false), '').trim();
    return g.isEmpty ? description : '${g[0].toUpperCase()}${g.substring(1)}';
  }

  // Extra pay lines with hours (a work group's tariff): their hours.
  double extraHoursOf(Payslip p, String key) => p.extras
      .where((x) => '${x['description'] ?? ''}'.trim().toLowerCase() == key)
      .fold<double>(0, (a, x) => a + ((x['hours'] as num?)?.toDouble() ?? 0));
  final hoursKeys = {
    for (final p in ps)
      for (final x in p.extras)
        if (((x['hours'] as num?)?.toDouble() ?? 0) > 0 && '${x['description'] ?? ''}'.trim().startsWith('Hours'))
          '${x['description'] ?? ''}'.trim().toLowerCase(),
  };
  // The tuck shops owed at in this run, in order of first appearance.
  final shops = <String>{
    for (final p in ps)
      for (final (shop, _) in tuckShops[p.employeeId] ?? const <(String, double)>[]) shop,
  }.toList();
  double shopOf(Payslip p, String shop) =>
      (tuckShops[p.employeeId] ?? const <(String, double)>[]).where((x) => x.$1 == shop).fold<double>(0, (a, x) => a + x.$2);
  double salaryOf(Payslip p) {
    final rest = p.gross - p.hoursWorked * p.hourlyRate - p.kgWorked * p.kgRate - p.extras.fold<double>(0, (a, x) => a + ((x['amount'] as num?)?.toDouble() ?? 0));
    return rest.abs() >= 0.5 ? rest : 0;
  }
  String hrs(double v) => v == 0 ? '' : v.toStringAsFixed(1);
  String r(double v) => v.abs() < 0.005 ? '' : fmtR(v);
  final cols = <_Col>[
    _Col('Surname', 0.9, (p, e) => _or(_surname(e)), text: true),
    _Col('Name', 0.9, (p, e) => _or(e.firstName), text: true),
    _Col('Full names', 1.3, (p, e) => _or(e.fullNames), text: true),
    _Col('ID / Passport', 1.25, (p, e) => _or(e.idOrPassport), text: true),
    if (sorted.any((x) => (x.$2.phoneNumber ?? '').trim().isNotEmpty))
      _Col('Phone', 1.05, (p, e) => (e.phoneNumber ?? '').trim(), text: true),
    if (ps.any((p) => p.hoursWorked > 0)) ...[
      _Col('Hours', 0.6, (p, e) => hrs(p.hoursWorked), total: hrs(sum((p) => p.hoursWorked)), kind: _Kind.gross),
      _Col('Tariff /h', 0.75, (p, e) => p.hoursWorked > 0 ? fmtRCents(p.hourlyRate) : '', kind: _Kind.gross),
      _Col('Hours pay', 0.8, (p, e) => r(p.hoursWorked * p.hourlyRate), total: r(sum((p) => p.hoursWorked * p.hourlyRate)), kind: _Kind.gross),
    ],
    if (ps.any((p) => p.kgWorked > 0)) ...[
      _Col('Kg picked', 0.65, (p, e) => hrs(p.kgWorked), total: hrs(sum((p) => p.kgWorked)), kind: _Kind.gross),
      _Col('Kg pay', 0.8, (p, e) => r(p.kgWorked * p.kgRate), total: r(sum((p) => p.kgWorked * p.kgRate)), kind: _Kind.gross),
    ],
    for (final MapEntry(:key, :value) in extraKeys.entries) ...[
      // Hours at a work group's tariff (the potatoes): their hours and rate
      // too, like the own hours.
      if (hoursKeys.contains(key)) ...[
        _Col('${groupLabel(value)} hours', 1.0, (p, e) => hrs(extraHoursOf(p, key)),
            total: hrs(sum((p) => extraHoursOf(p, key))), kind: _Kind.gross),
        _Col('Rate /h', 0.65, (p, e) => extraHoursOf(p, key) > 0 ? fmtRCents(extraOf(p, key) / extraHoursOf(p, key)) : '', kind: _Kind.gross),
      ],
      _Col(value.isEmpty ? 'Extra' : (hoursKeys.contains(key) ? '${groupLabel(value)} pay' : value), 1.0,
          (p, e) => r(extraOf(p, key)), total: r(sum((p) => extraOf(p, key))), kind: _Kind.gross),
    ],
    if (ps.any((p) => salaryOf(p) != 0))
      _Col('Salary', 0.8, (p, e) => r(salaryOf(p)), total: r(sum(salaryOf)), kind: _Kind.gross),
    _Col('Gross pay', 0.85, (p, e) => fmtR(p.gross), total: fmtR(sum((p) => p.gross)), kind: _Kind.gross, strong: true),
    if (ps.any((p) => p.paye > 0)) _Col('PAYE', 0.7, (p, e) => r(p.paye), total: r(sum((p) => p.paye)), kind: _Kind.deduction),
    if (ps.any((p) => p.uif > 0)) _Col('UIF', 0.65, (p, e) => r(p.uif), total: r(sum((p) => p.uif)), kind: _Kind.deduction),
    if (ps.any((p) => p.rent > 0)) _Col('Rent', 0.7, (p, e) => r(p.rent), total: r(sum((p) => p.rent)), kind: _Kind.deduction),
    if (ps.any((p) => p.loan > 0)) _Col('Loan', 0.7, (p, e) => r(p.loan), total: r(sum((p) => p.loan)), kind: _Kind.deduction),
    // A column per tuck shop when the run owes at more than one.
    if (shops.length > 1)
      for (final shop in shops)
        _Col('Tuck shop $shop', 1.15, (p, e) => r(shopOf(p, shop)), total: r(sum((p) => shopOf(p, shop))), kind: _Kind.deduction)
    else if (ps.any((p) => p.tuckshopDeduction > 0))
      _Col('Tuck shop', 0.75, (p, e) => r(p.tuckshopDeduction), total: r(sum((p) => p.tuckshopDeduction)), kind: _Kind.deduction),
    if (ps.any((p) => p.extraDeductions > 0))
      _Col('Other deductions', 0.95, (p, e) => r(p.extraDeductions), total: r(sum((p) => p.extraDeductions)), kind: _Kind.deduction),
    if (ps.any((p) => p.atmCarry > 0)) _Col('ATM rounding from last pay', 0.9, (p, e) => r(p.atmCarry), total: r(sum((p) => p.atmCarry)), kind: _Kind.deduction),
    if (ps.any((p) => p.bankFee > 0)) _Col('Bank fee', 0.7, (p, e) => r(p.bankFee), total: r(sum((p) => p.bankFee)), kind: _Kind.deduction),
    _Col('Total deductions', 0.95, (p, e) => r(p.totalDeductions), total: r(sum((p) => p.totalDeductions)), kind: _Kind.deduction, strong: true),
    _Col('Nett pay', 0.9, (p, e) => fmtR(p.nett), total: fmtR(sum((p) => p.nett)), kind: _Kind.nett, strong: true),
    // Paid by ATM: what the ATM pays (rounded up to the next R20).
    if (ps.any((p) => p.atmAccessCode != null))
      _Col('ATM pays', 0.8, (p, e) => p.atmAccessCode != null && p.nett > 0 ? fmtR(p.atmPay) : '', total: fmtR(sum((p) => p.atmAccessCode != null && p.nett > 0 ? p.atmPay : 0)), kind: _Kind.nett),
    // How this worker's nett is paid.
    _Col('Paid by', 0.75, (p, e) => _paidBy(e), text: true),
    _Col('Signature', 1.3, (p, e) => '', text: true),
  ];
  final cellFont = cols.length > 18 ? 6.5 : 7.5;
  // Each column as wide as its amounts and total need on one line (names:
  // their longest, within reason) -- a long heading gets most of its width,
  // and shrinks a little to fit on one line rather than wrap. When it's all
  // wider than the page, every column gives up the same share.
  double need(String t, {bool bold = false}) => t.length * (bold ? 0.62 : 0.56) * cellFont + 6;
  final widths = [
    for (final (i, c) in cols.indexed)
      [
        need(c.header, bold: true) * 0.75,
        need(i == 0 ? 'TOTAL' : i == 1 ? '${ps.length} workers' : c.total ?? '', bold: true),
        if (c.text) c.flex * 40,
        for (final (p, e) in sorted) c.text ? need(c.value(p, e)).clamp(0, c.flex * 70) : need(c.value(p, e), bold: c.strong),
      ].reduce((a, b) => a > b ? a : b).toDouble(),
  ];
  pw.Widget cellOf(String v, _Col c, {bool total = false}) => pw.Container(
        padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 6),
        alignment: c.text ? pw.Alignment.centerLeft : pw.Alignment.centerRight,
        constraints: c.header == 'Signature' && !total ? const pw.BoxConstraints(minHeight: 26) : null,
        child: _text(
            v,
            pw.TextStyle(
              fontSize: cellFont,
              fontWeight: c.strong || total ? pw.FontWeight.bold : pw.FontWeight.normal,
              color: c.kind == _Kind.nett ? _rustDark : null,
            ),
            oneLine: total || !c.text,
            left: c.text),
      );
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(24),
      build: (ctx) => [
        _letterheadCentred(logo),
        _titleBar('PAYSLIPS SUMMARY -- ${farmName.toUpperCase()}${preview ? ' (PREVIEW)' : ''}'),
        pw.SizedBox(height: 6),
        pw.Text(
            preview
                ? 'PREVIEW -- payroll not run yet. Work up to ${fmtDateDisplay(ps.first.periodEnd)} (from ${fmtDateDisplay(first)}) · ${ps.length} workers'
                : 'Work up to ${fmtDateDisplay(ps.first.periodEnd)} (from ${fmtDateDisplay(first)}) · paid ${fmtDateDisplay(ps.first.paidDate)} · ${ps.length} workers',
            style: pw.TextStyle(fontSize: 9, color: preview ? _rustDark : _muted, fontWeight: preview ? pw.FontWeight.bold : null)),
        // Paid by ATM: the payday's access code, once (the same for all).
        if (ps.map((p) => p.atmAccessCode).whereType<String>().firstOrNull case final code?) ...[
          pw.SizedBox(height: 4),
          pw.Text('ATM access code for this payday: $code', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: _rustDark)),
        ],
        pw.SizedBox(height: 8),
        pw.Table(
          border: pw.TableBorder.all(color: _line, width: 0.5),
          columnWidths: {for (final (i, w) in widths.indexed) i: pw.FlexColumnWidth(w)},
          defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
          children: [
            pw.TableRow(
              repeat: true,
              verticalAlignment: pw.TableCellVerticalAlignment.full,
              children: [
                for (final c in cols)
                  pw.Container(
                    decoration: _headDeco(),
                    padding: const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 5),
                    alignment: c.text ? pw.Alignment.centerLeft : pw.Alignment.centerRight,
                    child: _text(
                        c.header,
                        pw.TextStyle(
                          fontSize: cellFont,
                          fontWeight: pw.FontWeight.bold,
                          color: switch (c.kind) { _Kind.deduction => _rustDark, _Kind.nett => PdfColor.fromInt(0xFF8F1215), _Kind.gross => _rust, _ => _ink },
                        ),
                        oneLine: true,
                        left: c.text),
                  ),
              ],
            ),
            for (final (i, (p, e)) in sorted.indexed)
              pw.TableRow(
                decoration: i.isOdd ? pw.BoxDecoration(color: PdfColor.fromInt(0xFFFBF6EF)) : null,
                children: [for (final c in cols) cellOf(c.value(p, e), c)],
              ),
            pw.TableRow(
              decoration: pw.BoxDecoration(color: PdfColor.fromInt(0xFFF3E7D8)),
              children: [
                for (final (i, c) in cols.indexed)
                  cellOf(i == 0 ? 'TOTAL' : i == 1 ? '${ps.length} workers' : c.total ?? '', c, total: true),
              ],
            ),
          ],
        ),
        pw.SizedBox(height: 6),
        pw.Text('Gross pay columns in red, deductions in dark red. Tariff is per hour.', style: pw.TextStyle(fontSize: 7, color: _muted)),
        pw.SizedBox(height: 30),
        pw.Row(
          mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
          children: [
            for (final label in ['PREPARED BY', 'APPROVED BY'])
              pw.Column(children: [pw.Container(width: 180, height: 1, color: _line), pw.SizedBox(height: 4), pw.Text(label, style: pw.TextStyle(fontSize: 9, color: _muted))]),
          ],
        ),
      ],
    ),
  );
  // Then the payslips: one to a page (to read on a screen), or 2 to a page
  // ([twoPerPage]: to print).
  if (!preview && twoPerPage) {
    _addPayslipPages2(doc, sorted, logo);
  } else if (!preview) {
    for (final (p, e) in sorted) {
      _addPayslipPage(doc, p, e, logo);
    }
  }
  return doc;
}

/// A table cell's text; [oneLine]: never wrapped -- shrunk to fit the cell
/// when it's too long (headings and totals).
pw.Widget _text(String t, pw.TextStyle style, {bool oneLine = false, bool left = false, bool centre = false}) => oneLine && t.isNotEmpty
    ? pw.FittedBox(
        fit: pw.BoxFit.scaleDown,
        alignment: left ? pw.Alignment.centerLeft : (centre ? pw.Alignment.center : pw.Alignment.centerRight),
        child: pw.Text(t, style: style, softWrap: false, maxLines: 1),
      )
    : pw.Text(t, style: style);

/// "Cash", "ATM" or "Bank" (no bank name on the summary).
String _paidBy(Employee e) => switch (e.paymentMethod) {
      PaymentMethod.cash => 'Cash',
      PaymentMethod.atm => 'ATM',
      PaymentMethod.bank => 'Bank',
    };

/// The surname as on the ID, else the last name typed in Employees > List.
String _surname(Employee e) => ((e.surname ?? '').trim().isNotEmpty ? e.surname! : e.lastName).trim();

String _or(String? v) => (v ?? '').trim().isEmpty ? '-' : v!.trim();

enum _Kind { info, gross, deduction, nett }

/// One column of the payslips summary.
class _Col {
  const _Col(this.header, this.flex, this.value, {this.total, this.kind = _Kind.info, this.text = false, this.strong = false});
  final String header;
  final double flex;
  final String Function(Payslip, Employee) value;
  final String? total;
  final _Kind kind;
  final bool text;
  final bool strong;
}

/// The letterhead with the logo in the middle (landscape summary).
pw.Widget _letterheadCentred(pw.MemoryImage logo) => pw.Column(
      children: [
        pw.Center(child: pw.Image(logo, height: 54, width: 54 * _logoAspectRatio)),
        pw.SizedBox(height: 4),
        pw.Text(_companyName, style: pw.TextStyle(fontSize: 10, fontWeight: pw.FontWeight.bold)),
        pw.Text(_companyContact.join('   ·   '), style: pw.TextStyle(fontSize: 8, color: _muted)),
        pw.SizedBox(height: 6),
        pw.Container(height: 3, color: _rust),
        pw.SizedBox(height: 8),
      ],
    );

/// Hours calendar for a farm and a pay period ([from] to [to]): a row per
/// worker (surname, name, ID/passport -- sorted by surname, as the
/// summary), a column per calendar date with the
/// hours logged that day -- headed by the actual date (day of the month,
/// month where it starts or changes, and weekday) -- and totals per worker,
/// per day and overall. Same look as the payslips summary.
Future<pw.Document> buildCalendarPdf({
  required String farmName,
  required DateTime from,
  required DateTime to,
  required List<Employee> employees,
  required List<HoursEntry> entries,
}) =>
    buildCalendarsPdf(sections: [(farmName, employees)], from: from, to: to, entries: entries);

/// The hours calendar for several lists of workers (e.g. a work group
/// each), one after the other: each [sections] entry is (title, workers).
Future<pw.Document> buildCalendarsPdf({
  required List<(String, List<Employee>)> sections,
  required DateTime from,
  required DateTime to,
  required List<HoursEntry> entries,
}) async {
  final doc = pw.Document();
  final logo = await _loadLogo();
  for (final (title, workers) in sections) {
    _addCalendar(doc, logo, farmName: title, from: from, to: to, employees: workers, entries: entries);
  }
  return doc;
}

void _addCalendar(
  pw.Document doc,
  pw.MemoryImage logo, {
  required String farmName,
  required DateTime from,
  required DateTime to,
  required List<Employee> employees,
  required List<HoursEntry> entries,
}) {
  String key(DateTime d) => toDateStr(d);
  // At most 6 weeks fit across the page: the last ones up to [to].
  var start = DateTime(from.year, from.month, from.day);
  final end = DateTime(to.year, to.month, to.day);
  if (end.difference(start).inDays > 41) start = end.subtract(const Duration(days: 41));
  final dates = [for (var d = start; !d.isAfter(end); d = DateTime(d.year, d.month, d.day + 1)) d];
  final days = dates.length;
  final inRange = {for (final d in dates) key(d)};
  final ids = {for (final e in employees) e.id};
  // Hours per worker per day.
  final byDay = <String, Map<String, double>>{};
  for (final h in entries) {
    if (!ids.contains(h.employeeId)) continue;
    if (!inRange.contains(h.date)) continue;
    final m = byDay.putIfAbsent(h.employeeId, () => {});
    m[h.date] = (m[h.date] ?? 0) + h.hours;
  }
  final sorted = [...employees]
    ..sort((a, b) {
      final c = _surname(a).toLowerCase().compareTo(_surname(b).toLowerCase());
      return c != 0 ? c : a.displayName.toLowerCase().compareTo(b.displayName.toLowerCase());
    });
  String h(double v) => v == 0 ? '' : (v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(1));
  double rowTotal(Employee e) => (byDay[e.id] ?? const {}).values.fold<double>(0, (a, b) => a + b);
  double dayTotal(DateTime d) => sorted.fold<double>(0, (a, e) => a + (byDay[e.id]?[key(d)] ?? 0));
  final grand = sorted.fold<double>(0, (a, e) => a + rowTotal(e));
  const weekdays = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
  final shade = PdfColor.fromInt(0xFFFBF6EF);
  final weekend = PdfColor.fromInt(0xFFF3E7D8);
  const font = 6.5;
  // [oneLine]: the headings and totals never wrap -- shrunk to fit instead.
  pw.Widget cell(String t, {bool bold = false, bool left = false, PdfColor? color, PdfColor? bg, bool oneLine = false}) => pw.Container(
        color: bg,
        padding: const pw.EdgeInsets.symmetric(horizontal: 2, vertical: 5),
        alignment: left ? pw.Alignment.centerLeft : pw.Alignment.center,
        child: _text(t, pw.TextStyle(fontSize: font, fontWeight: bold ? pw.FontWeight.bold : null, color: color), oneLine: oneLine, left: left, centre: !left),
      );
  bool isWeekend(DateTime d) => d.weekday == DateTime.saturday || d.weekday == DateTime.sunday;
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4.landscape,
      margin: const pw.EdgeInsets.all(20),
      build: (ctx) => [
        _letterheadCentred(logo),
        _titleBar('HOURS CALENDAR -- ${farmName.toUpperCase()} -- ${fmtDateDisplay(key(start)).toUpperCase()} TO ${fmtDateDisplay(key(end)).toUpperCase()}'),
        pw.SizedBox(height: 6),
        pw.Text('Hours logged per day · ${sorted.length} workers · ${h(grand).isEmpty ? '0' : h(grand)} hours in total',
            style: pw.TextStyle(fontSize: 9, color: _muted)),
        pw.SizedBox(height: 8),
        pw.Table(
          border: pw.TableBorder.all(color: _line, width: 0.5),
          columnWidths: {
            0: const pw.FlexColumnWidth(2.2),
            1: const pw.FlexColumnWidth(2.2),
            2: const pw.FlexColumnWidth(2.8),
            for (var i = 0; i < days; i++) 3 + i: const pw.FlexColumnWidth(0.62),
            3 + days: const pw.FlexColumnWidth(1.2),
          },
          defaultVerticalAlignment: pw.TableCellVerticalAlignment.middle,
          children: [
            pw.TableRow(
              repeat: true,
              verticalAlignment: pw.TableCellVerticalAlignment.full,
              decoration: _headDeco(),
              children: [
                for (final t in ['Surname', 'Name', 'ID / Passport']) cell(t, bold: true, left: true, color: _rustDark, oneLine: true),
                // The calendar date on one line: the day of the month and the
                // weekday (the months are in the title; the 1st starts a new one).
                for (final d in dates) cell('${d.day} ${weekdays[d.weekday - 1]}', bold: true, color: _rustDark, bg: isWeekend(d) ? weekend : null, oneLine: true),
                cell('Total', bold: true, color: _rustDark, oneLine: true),
              ],
            ),
            for (final (i, e) in sorted.indexed)
              pw.TableRow(
                verticalAlignment: pw.TableCellVerticalAlignment.full,
                decoration: i.isOdd ? pw.BoxDecoration(color: shade) : null,
                children: [
                  cell(_or(_surname(e)), left: true),
                  cell(_or(e.firstName), left: true),
                  cell(_or(e.idOrPassport), left: true),
                  for (final d in dates) cell(h(byDay[e.id]?[key(d)] ?? 0), bg: isWeekend(d) ? weekend : null),
                  cell(h(rowTotal(e)), bold: true, color: _rustDark),
                ],
              ),
            pw.TableRow(
              verticalAlignment: pw.TableCellVerticalAlignment.full,
              decoration: pw.BoxDecoration(color: weekend),
              children: [
                cell('TOTAL', bold: true, left: true, oneLine: true),
                cell('${sorted.length} workers', left: true, oneLine: true),
                cell(''),
                for (final d in dates) cell(h(dayTotal(d)), bold: true, oneLine: true),
                cell(h(grand), bold: true, color: _rustDark, oneLine: true),
              ],
            ),
          ],
        ),
      ],
    ),
  );
}

/// Pay for all farms for a calendar month (by paid date), per farm and in
/// total, with the month's EMP201 figures for SARS.
Future<pw.Document> buildMonthPdf({
  required String monthLabel,
  required List<(String farm, List<String> cells)> farmRows,
  required List<String> totalRow,
  required List<(String, String)> emp201,
  required String dueLine,
}) async {
  final doc = pw.Document();
  final logo = await _loadLogo();
  doc.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(28),
      build: (ctx) => [
        _letterhead(logo),
        _titleBar('PAY SUMMARY -- ${monthLabel.toUpperCase()} -- ALL FARMS'),
        pw.SizedBox(height: 10),
        _table(
          ['Farm', 'Workers', 'Hours', 'Gross', 'PAYE', 'UIF', 'Rent', 'Loan', 'Tuck shop', 'Bank fee', 'Other', 'Nett'],
          [for (final (farm, cells) in farmRows) [farm, ...cells]],
          footer: ['ALL FARMS', ...totalRow],
        ),
        pw.SizedBox(height: 24),
        _titleBar('EMP201 -- $monthLabel'.toUpperCase()),
        pw.SizedBox(height: 10),
        pw.TableHelper.fromTextArray(
          data: [for (final (k, v) in emp201) [k, v]],
          cellStyle: const pw.TextStyle(fontSize: 10),
          border: pw.TableBorder.all(color: _line, width: 0.5),
          cellPadding: const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 6),
          cellAlignments: {0: pw.Alignment.centerLeft, 1: pw.Alignment.centerRight},
        ),
        pw.SizedBox(height: 8),
        pw.Text(dueLine, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: _rustDark)),
      ],
    ),
  );
  return doc;
}

/// The employee's name on a payslip: full names and surname as on the ID,
/// with the name they're known by in brackets when that's different.
String payslipName(Employee e) {
  final legal = e.legalName;
  final nick = e.firstName.trim();
  if (legal == e.displayName || nick.isEmpty) return legal;
  final words = legal.toLowerCase().split(RegExp(r'\s+'));
  return words.contains(nick.toLowerCase()) ? legal : '$legal ($nick)';
}

/// One payslip on a full A4 page (a payslip opened on its own).
void _addPayslipPage(pw.Document doc, Payslip payslip, Employee employee, pw.MemoryImage logo) => doc.addPage(
      pw.Page(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(28),
        build: (ctx) => _payslip(payslip, employee, logo),
      ),
    );

/// The payslips of a pay run, 2 to an A4 page: one above the other (each
/// half the page, in the compact layout -- shrunk a little only when a
/// payslip has more lines than fit), with a light dashed line between to cut
/// along.
void _addPayslipPages2(pw.Document doc, List<(Payslip, Employee)> slips, pw.MemoryImage logo) {
  const margin = 14.0, pad = 14.0;
  const format = PdfPageFormat.a4;
  final cellW = format.width - 2 * margin, cellH = (format.height - 2 * margin) / 2;
  final cut = pw.BorderSide(color: _line, width: 0.8, style: pw.BorderStyle.dashed);
  for (var i = 0; i < slips.length; i += 2) {
    final page = slips.sublist(i, i + 2 > slips.length ? slips.length : i + 2);
    doc.addPage(pw.Page(
      pageFormat: format,
      margin: const pw.EdgeInsets.all(margin),
      build: (ctx) => pw.Column(children: [
        for (var r = 0; r < 2; r++)
          pw.Container(
            width: cellW,
            height: cellH,
            padding: const pw.EdgeInsets.all(pad),
            decoration: pw.BoxDecoration(border: pw.Border(bottom: r == 0 ? cut : pw.BorderSide.none)),
            alignment: pw.Alignment.topCenter,
            child: r < page.length
                ? pw.FittedBox(
                    fit: pw.BoxFit.scaleDown,
                    alignment: pw.Alignment.topCenter,
                    child: pw.SizedBox(width: cellW - 2 * pad, child: _payslip(page[r].$1, page[r].$2, logo, small: true, scale: 0.9)),
                  )
                : pw.SizedBox(),
          ),
      ]),
    ));
  }
}

/// A payslip: full page, or [small] -- the compact layout for 2 to a page,
/// its text [scale] x the full page's.
pw.Widget _payslip(Payslip payslip, Employee employee, pw.MemoryImage logo, {bool small = false, double scale = 0.76}) {
  final p = payslip;
  // Sizes: the full page's, or the compact one's.
  final k = small ? scale : 1.0;
  double fs(double full) => full * k;
  double gap(double full) => small ? full * 0.3 : full;
  final extrasTotal = p.extras.fold<double>(0, (a, x) => a + ((x['amount'] as num?)?.toDouble() ?? 0));
  final rest = p.gross - p.hoursWorked * p.hourlyRate - p.kgWorked * p.kgRate - extrasTotal;
  // (description, hours (kg for picking), rate, amount)
  final earnings = <(String, String, String, double)>[
    if (p.hoursWorked > 0) ('Hours worked', '${p.hoursWorked.toStringAsFixed(1)} h', '${fmtRCents(p.hourlyRate)} /h', p.hoursWorked * p.hourlyRate),
    // A line per rate when the rate changed in the period.
    if (p.kgLines.length > 1)
      for (final l in p.kgLines)
        (
          'Kg picked from ${fmtDateDisplay('${l['from']}')} (${l['days']} ${l['days'] == 1 ? 'day' : 'days'})',
          '${((l['kg'] as num?) ?? 0).toStringAsFixed(2)} kg',
          '${fmtRCents(l['rate'] as num?)} /kg',
          ((l['amount'] as num?) ?? 0).toDouble(),
        )
    else if (p.kgWorked > 0)
      (p.kgDays > 0 ? 'Kg picked (${p.kgDays} ${p.kgDays == 1 ? 'day' : 'days'})' : 'Kg picked', '${p.kgWorked.toStringAsFixed(2)} kg', '${fmtRCents(p.kgRate)} /kg', p.kgWorked * p.kgRate),
    for (final x in p.extras)
      (
        '${x['description'] ?? 'Extra pay'}',
        (x['hours'] as num?) != null && (x['hours'] as num) > 0 ? '${(x['hours'] as num).toStringAsFixed(1)} h' : '',
        (x['hours'] as num?) != null && (x['hours'] as num) > 0 ? '${fmtRCents(x['rate'] as num?)} /h' : '',
        (x['amount'] as num?)?.toDouble() ?? 0,
      ),
    if (rest.abs() >= 0.5) ((employee.monthlySalary ?? 0) > 0 ? 'Salary' : 'Other pay', '', '', rest),
  ];
  final deductions = <(String, double)>[
    if (p.paye > 0) ('PAYE', p.paye),
    if (p.uif > 0) ('UIF (1%)', p.uif),
    if (p.rent > 0) ('Rent', p.rent),
    if (p.loan > 0) ('Loan repayment', p.loan),
    if (p.tuckshopDeduction > 0) ('Tuck shop', p.tuckshopDeduction),
    if (p.bankFee > 0) ('Bank fee (cash pay)', p.bankFee),
    for (final x in p.deductionLines) ('${x['description'] ?? 'Other deduction'}', (x['amount'] as num?)?.toDouble() ?? 0),
    if (p.atmCarry > 0) ('ATM rounding from last pay', p.atmCarry),
  ];

  final shade = PdfColor.fromInt(0xFFFBF6EF);
  final sectionBg = PdfColor.fromInt(0xFFF3E7D8);
  final body = pw.TextStyle(fontSize: fs(10));
  final strong = pw.TextStyle(fontSize: fs(10), fontWeight: pw.FontWeight.bold);
  pw.Widget c(String t, {pw.TextStyle? style, bool right = false}) => pw.Container(
        padding: small ? const pw.EdgeInsets.symmetric(horizontal: 3, vertical: 2.5) : const pw.EdgeInsets.symmetric(horizontal: 6, vertical: 6),
        alignment: right ? pw.Alignment.centerRight : pw.Alignment.centerLeft,
        child: pw.Text(t, style: style ?? body),
      );
  pw.TableRow section(String title) => pw.TableRow(
        decoration: pw.BoxDecoration(color: sectionBg),
        children: [c(title, style: pw.TextStyle(fontSize: fs(10), fontWeight: pw.FontWeight.bold, color: _rustDark)), c(''), c(''), c('')],
      );
  pw.TableRow totalRow(String label, String amount) => pw.TableRow(
        children: [c(label, style: strong), c(''), c(''), c(amount, style: strong, right: true)],
      );
  final logoH = small ? 30.0 : _headerBlockHeight;

  return pw.Column(
    mainAxisSize: small ? pw.MainAxisSize.min : pw.MainAxisSize.max,
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.Center(child: pw.Image(logo, height: logoH, width: logoH * _logoAspectRatio)),
      pw.SizedBox(height: gap(12)),
      pw.Container(height: small ? 1.5 : 3, color: _rust),
      pw.SizedBox(height: gap(16)),
      pw.Container(
        width: double.infinity,
        padding: pw.EdgeInsets.symmetric(vertical: small ? 3 : 10),
        decoration: _boxDeco(),
        child: pw.Center(
          child: pw.Text('PAYSLIP', style: pw.TextStyle(fontSize: small ? 11 : 20, fontWeight: pw.FontWeight.bold, color: _rustDark)),
        ),
      ),
      pw.SizedBox(height: gap(16)),
      pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Expanded(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('EMPLOYEE', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: fs(10), color: _rustDark)),
                pw.SizedBox(height: gap(4)),
                pw.Text(payslipName(employee), style: pw.TextStyle(fontSize: fs(12))),
                if ((employee.idOrPassport ?? '').isNotEmpty) pw.Text('ID/Passport: ${employee.idOrPassport}', style: pw.TextStyle(fontSize: fs(10))),
              ],
            ),
          ),
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              pw.Text('PAY PERIOD', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: fs(10), color: _rustDark)),
              pw.SizedBox(height: gap(4)),
              pw.Text('${fmtDateDisplay(p.periodStart)} to ${fmtDateDisplay(p.periodEnd)}', style: pw.TextStyle(fontSize: fs(10))),
              pw.Text('Paid: ${fmtDateDisplay(p.paidDate)}', style: pw.TextStyle(fontSize: fs(10))),
            ],
          ),
        ],
      ),
      pw.SizedBox(height: gap(16)),
      pw.Table(
        border: pw.TableBorder.all(color: _line, width: 0.5),
        columnWidths: const {0: pw.FlexColumnWidth(3), 1: pw.FlexColumnWidth(1.2), 2: pw.FlexColumnWidth(1.3), 3: pw.FlexColumnWidth(1.4)},
        children: [
          pw.TableRow(
            decoration: _headDeco(),
            children: [
              for (final (h, right) in [('Description', false), ('Hours', true), ('Rate', true), ('Amount', true)])
                c(h, style: pw.TextStyle(fontSize: fs(10), fontWeight: pw.FontWeight.bold, color: _rustDark), right: right),
            ],
          ),
          section('GROSS PAY'),
          for (final (i, (d, q, r, amt)) in earnings.indexed)
            pw.TableRow(
              decoration: i.isOdd ? pw.BoxDecoration(color: shade) : null,
              children: [c(d), c(q, right: true), c(r, right: true), c(fmtRCents(amt), right: true)],
            ),
          totalRow('Total gross pay', fmtRCents(p.gross)),
          section('DEDUCTIONS'),
          if (deductions.isEmpty)
            pw.TableRow(children: [c('None', style: pw.TextStyle(fontSize: fs(10), color: _muted)), c(''), c(''), c('')]),
          for (final (i, (d, amt)) in deductions.indexed)
            pw.TableRow(
              decoration: i.isOdd ? pw.BoxDecoration(color: shade) : null,
              children: [c(d), c(''), c(''), c('- ${fmtRCents(amt)}', right: true)],
            ),
          totalRow('Total deductions', '- ${fmtRCents(p.totalDeductions)}'),
          pw.TableRow(
            decoration: pw.BoxDecoration(border: pw.Border(top: pw.BorderSide(color: _rust, width: 1.5), bottom: pw.BorderSide(color: _rust, width: 1.5))),
            children: [
              c('NETT PAY', style: pw.TextStyle(fontSize: fs(12), fontWeight: pw.FontWeight.bold, color: _rustDark)),
              c(''),
              c(''),
              c(fmtRCents(p.nett), style: pw.TextStyle(fontSize: fs(12), fontWeight: pw.FontWeight.bold, color: _rustDark), right: true),
            ],
          ),
          // Paid by ATM: rounded up to the next R20 (no R10 notes in the ATM).
          if (employee.paymentMethod == PaymentMethod.atm && p.nett > 0)
            pw.TableRow(
              children: [
                c('ATM PAYS (next R20)', style: pw.TextStyle(fontSize: fs(12), fontWeight: pw.FontWeight.bold, color: _rustDark)),
                c(''),
                c(''),
                c(fmtRCents(p.atmPay), style: pw.TextStyle(fontSize: fs(12), fontWeight: pw.FontWeight.bold, color: _rustDark), right: true),
              ],
            ),
        ],
      ),
      if (employee.paymentMethod == PaymentMethod.atm && p.atmRounding > 0) ...[
        pw.SizedBox(height: gap(4)),
        pw.Text('The ${fmtRCents(p.atmRounding)} rounded up is taken off the next pay.', style: pw.TextStyle(fontSize: fs(9), color: _muted)),
      ],
      pw.SizedBox(height: gap(16)),
      pw.Text('PAYMENT', style: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: fs(10), color: _rustDark)),
      pw.SizedBox(height: gap(4)),
      ..._paymentLines(employee, payslip, scale: k),
      // Room to sign above the lines.
      if (small) pw.SizedBox(height: 38) else pw.Expanded(child: pw.SizedBox()),
      pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          for (final label in ['NANINI BOERDERY', 'EMPLOYEE'])
            pw.Column(
              children: [
                pw.Container(width: small ? 100 : 180, height: 1, color: _line),
                pw.SizedBox(height: gap(4)),
                pw.Text(label, style: pw.TextStyle(fontSize: fs(9), color: _muted)),
              ],
            ),
        ],
      ),
    ],
  );
}

Future<void> showPayslipPreview(BuildContext context, Payslip payslip, Employee employee) =>
    showPdfPreview(context, () => buildPayslipPdf(payslip, employee), title: 'Payslip: ${employee.displayName}');

/// The PDF to look over before going ahead, full screen: true when
/// [approveLabel] is pressed, false for "Back to edit" (or going back).
Future<bool> confirmPdfPreview(BuildContext context, Future<pw.Document> Function() build,
    {required String title, required String approveLabel}) async {
  final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (ctx) => PdfViewPage(
      title: title,
      pdf: () async => (await build()).save(),
      share: false,
      bottom: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
        child: Wrap(
          alignment: WrapAlignment.end,
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: () => Navigator.pop(ctx, false),
              icon: const Icon(Icons.edit_outlined),
              label: const Text('Back to edit'),
            ),
            FilledButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.check),
              label: Text(approveLabel),
            ),
          ],
        ),
      ),
    ),
  ));
  return ok == true;
}

/// The PDF full screen (payslips, summary, calendar, reports), with print
/// and share: a page at a time, pinch or double-tap to zoom; [landscape]
/// pages (summary, calendar) open with the screen turned sideways.
/// [print]: what the Print button prints, when not the PDF shown.
Future<void> showPdfPreview(BuildContext context, Future<pw.Document> Function() build,
        {bool landscape = false, String title = 'Preview', Future<pw.Document> Function()? print}) =>
    Navigator.of(context).push<void>(MaterialPageRoute(
      fullscreenDialog: true,
      builder: (ctx) => PdfViewPage(
        title: title,
        pdf: () async => (await build()).save(),
        printPdf: print == null ? null : () async => (await print()).save(),
        landscape: landscape,
        fileName: '${title.replaceAll(RegExp(r'[^A-Za-z0-9]+'), '-').toLowerCase()}.pdf',
      ),
    ));

/// The people in a farm's work groups, to print: per group ([groups]: title
/// and its people), a table -- name, surname, ID/passport and the farm
/// they're paid at ([paidAt]) -- under the letterhead.
Future<pw.Document> buildWorkGroupsPdf({
  required String farmName,
  required List<(String, List<Employee>)> groups,
  required String Function(Employee) paidAt,
  required String date,
}) async {
  final doc = pw.Document();
  final logo = await _loadLogo();
  final total = groups.fold<int>(0, (n, g) => n + g.$2.length);
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(28),
    build: (ctx) => [
      _letterhead(logo),
      _titleBar('WORK GROUPS -- ${farmName.toUpperCase()}'),
      pw.SizedBox(height: 4),
      pw.Text('As on ${fmtDateDisplay(date)}  ·  $total people in ${groups.length} groups', style: pw.TextStyle(fontSize: 9, color: _muted)),
      for (final (title, people) in groups) ...[
        pw.SizedBox(height: 14),
        pw.Text('$title  (${people.length})', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: _rustDark)),
        pw.SizedBox(height: 4),
        _table(
          ['#', 'Name', 'Surname', 'ID / passport', 'Paid at'],
          [
            for (final (i, e) in people.indexed) ['${i + 1}', _or(e.firstName), _or(_surname(e)), _or(e.idOrPassport), paidAt(e)],
          ],
          left: const {0, 1, 2, 3, 4},
        ),
      ],
    ],
  ));
  return doc;
}
