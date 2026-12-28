import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nanini_app/features/employees/employees_models.dart';
import 'package:nanini_app/features/hours/hours_data.dart';
import 'package:nanini_app/features/hours/hours_models.dart';
import 'package:nanini_app/features/hours/hours_repository.dart';
import 'package:nanini_app/features/hours/pay_run.dart';
import 'package:nanini_app/features/hours/pickers_models.dart';
import 'package:nanini_app/features/hours/pickers_screen.dart';

// Made-up pickers, chips, tags and figures.
final farm = Farm(id: 'fd', name: 'Farm Doornbult');

/// A small .xlsx like the scale's: a weight_report sheet (and another one first).
Uint8List scaleXlsx(List<List<Object>> rows) {
  final strings = <String>[];
  int si(String s) {
    final i = strings.indexOf(s);
    if (i >= 0) return i;
    strings.add(s);
    return strings.length - 1;
  }

  String cells(List<Object> r, int n) => [
        for (final (i, v) in r.indexed)
          v is num ? '<c r="${String.fromCharCode(65 + i)}$n"><v>$v</v></c>' : '<c r="${String.fromCharCode(65 + i)}$n" t="s"><v>${si('$v')}</v></c>',
      ].join();
  const head = ['date', 'block', 'activity', 'attendee_rfid', 'attendee_ref', 'attendee_name', 'weight_total', 'units'];
  final data = [head, ...rows];
  final sheet = '<worksheet><sheetData>${[for (final (i, r) in data.indexed) '<row r="${i + 1}">${cells(r, i + 1)}</row>'].join()}</sheetData></worksheet>';
  final other = '<worksheet><sheetData><row r="1">${cells(['PIVOT'], 1)}</row></sheetData></worksheet>';
  final shared = '<sst>${[for (final s in strings) '<si><t>$s</t></si>'].join()}</sst>';
  final a = Archive();
  void add(String name, String text) {
    final b = utf8.encode(text);
    a.addFile(ArchiveFile(name, b.length, b));
  }

  add('xl/workbook.xml',
      '<workbook xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="PIVOT" sheetId="2" r:id="rId2"/><sheet name="weight_report (45)" sheetId="1" r:id="rId1"/></sheets></workbook>');
  add('xl/_rels/workbook.xml.rels',
      '<Relationships><Relationship Id="rId1" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Target="worksheets/sheet2.xml"/></Relationships>');
  add('xl/worksheets/sheet1.xml', sheet);
  add('xl/worksheets/sheet2.xml', other);
  add('xl/sharedStrings.xml', shared);
  return Uint8List.fromList(ZipEncoder().encode(a)!);
}

final tags = [
  PickerTag(id: 't1', farmId: 'fd', tagNo: '101', employeeId: 'thandi', givenOn: '2027-03-01'),
  // Lost on 12 Mar: 102 until the 11th, then 145.
  PickerTag(id: 't2', farmId: 'fd', tagNo: '102', employeeId: 'piet', givenOn: '2027-03-01', endedOn: '2027-03-11', endReason: 'lost'),
  PickerTag(id: 't3', farmId: 'fd', tagNo: '145', employeeId: 'piet', givenOn: '2027-03-12'),
  // Given last season, never returned: not theirs any more.
  PickerTag(id: 't4', farmId: 'fd', tagNo: '70', employeeId: 'grace', givenOn: '2026-02-01'),
];
final rates = [
  KgRate(id: 'r1', farmId: 'fd', fromDate: '2027-01-15', ratePerKg: 1.7),
  KgRate(id: 'r2', farmId: 'fd', fromDate: '2027-03-12', ratePerKg: 1.9),
];

void main() {
  test('Scale sheet: the weight_report read (Excel day numbers, tag numbers), the other sheets skipped', () {
    // 46449 = 3 Mar 2027.
    final rows = parseScaleXlsx(scaleXlsx([
      [46449, 'Block 01', 'Peppadew', 'EA5F000001', 101, 'Thandi Example 0720000001', 85.34, 10],
      [46449, 'Block 02', 'Peppadew', '5A79000002', '0102', 'Piet Voorbeeld 0820000002', 108.19, 12],
    ]));
    expect([for (final r in rows) (r.date, r.block, r.chip, normTag(r.tagRef), r.kg, r.crates)], [
      ('2027-03-03', 'Block 01', 'EA5F000001', '101', 85.34, 10),
      ('2027-03-03', 'Block 02', '5A79000002', '102', 108.19, 12),
    ]);
    expect(() => parseScaleXlsx(Uint8List.fromList([1, 2, 3])), throwsA(isA<ScaleSheetError>()));
  });

  test('Matched by the tag held that day, at that day\'s rate; a tag no one had, a day already saved: refused', () {
    ScaleRow row(String date, String tag, double kg) => ScaleRow(date: date, block: 'Block 01', activity: 'Peppadew', chip: 'C$tag', tagRef: tag, name: '', kg: kg);
    final m = matchScaleRows(
      rows: [
        row('2027-03-11', '102', 100), // Piet's old tag, the day before it was lost
        row('2027-03-12', '145', 100), // his new one, at the new rate
        row('2027-03-12', '102', 50), // lost: no one's
        row('2027-03-12', '70', 40), // last season's
        row('2027-03-10', '101', 60), // already saved
      ],
      farmId: 'fd',
      tags: tags,
      rates: rates,
      saved: [KgEntry(id: 'k', employeeId: 'thandi', date: '2027-03-10', kg: 60, ratePerKg: 1.7, gross: 102, farmId: 'fd', tagNo: '101')],
    );
    expect([for (final x in m) (x.employeeId, x.rate, x.pay, x.problem)], [
      ('piet', 1.7, 170.0, null),
      ('piet', 1.9, 190.0, null),
      (null, null, 0.0, 'Tag 102 not given to anyone on 2027-03-12'),
      (null, null, 0.0, 'Tag 70 not given to anyone on 2027-03-12'),
      ('thandi', null, 0.0, 'Already saved (this sheet was loaded before)'),
    ]);
    expect(pickerSeasonEnd('2027-05-31'), '2027-05-31');
    expect(pickerSeasonEnd('2027-06-01'), '2028-05-31');
  });

  test('ATM pay rounded up to the next R20 (never R10); the extra comes off the next pay', () {
    expect([atmRoundUp(1234.56), atmRoundUp(1240), atmRoundUp(1240.01), atmRoundUp(0), atmRoundUp(-5)], [1240.0, 1240.0, 1260.0, 0.0, 0.0]);
    final emp = Employee(id: 'thandi', firstName: 'Thandi', lastName: '', farmId: 'fd', paymentMethod: PaymentMethod.atm, phoneNumber: '0720000001');
    final cash = Employee(id: 'cash', firstName: 'Cas', lastName: '', farmId: 'fd', paymentMethod: PaymentMethod.cash);
    final kg = [
      KgEntry(id: 'a', employeeId: 'thandi', date: '2027-03-10', kg: 100, ratePerKg: 1.7, gross: 170, farmId: 'fd'),
      KgEntry(id: 'b', employeeId: 'thandi', date: '2027-03-11', kg: 50.5, ratePerKg: 1.7, gross: 85.85, farmId: 'fd'),
      KgEntry(id: 'c', employeeId: 'thandi', date: '2027-03-12', kg: 10, ratePerKg: 1.9, gross: 19, farmId: 'fd'),
      KgEntry(id: 'd', employeeId: 'cash', date: '2027-03-12', kg: 10, ratePerKg: 1.9, gross: 19, farmId: 'fd'),
    ];
    final last = Payslip(
        id: 'p0', employeeId: 'thandi', farmId: 'fd', periodStart: '2027-02-01', periodEnd: '2027-02-28', paidDate: '2027-03-01', gross: 500,
        paye: 0, uif: 0, rent: 0, loan: 0, tuckshopDeduction: 0, nett: 494.94, atmRounding: 5.06, createdAt: DateTime(2027, 3, 1));
    final lines = buildPayRun(payUpTo: '2027-03-31', employees: [emp, cash], entries: const [], kgEntries: kg, purchases: const [], payslips: [last]);
    final t = lines.firstWhere((l) => l.employee.id == 'thandi');
    expect(t.atmCarry, 5.06);
    expect(t.kgLines, [
      {'from': '2027-03-10', 'days': 2, 'kg': 150.5, 'rate': 1.7, 'amount': 255.85},
      {'from': '2027-03-12', 'days': 1, 'kg': 10.0, 'rate': 1.9, 'amount': 19.0},
    ]);
    expect(t.nett, closeTo(274.85 - 5.06, 0.001));
    expect(t.atmPay, 280);
    expect(t.atmRounding, 10.21);
    final slip = draftPayslip(t, upTo: '2027-03-31', paidDate: '2027-04-01', atmCode: '123456');
    expect(slip.toInsert(), containsPair('atm_rounding', 10.21));
    expect(slip.toInsert(), containsPair('atm_carry', 5.06));
    expect(slip.toInsert()['kg_days'], 3);
    expect(slip.atmPay, closeTo(280, 0.001));
    // Not ATM: as it was.
    final c = lines.firstWhere((l) => l.employee.id == 'cash');
    expect((c.atmPay, c.atmRounding, c.atmCarry), (19.0, 0.0, 0.0));
  });

  testWidgets('Employees > Pickers: kg rates, the scale sheet checked (red: can\'t be saved, at the top)', (tester) async {
    tester.view.physicalSize = const Size(1600, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final data = HoursData.forTest(
      HoursRepository(),
      employees: [
        Employee(id: 'thandi', firstName: 'Thandi', lastName: '', surname: 'Example', farmId: 'fd'),
        Employee(id: 'piet', firstName: 'Piet', lastName: '', surname: 'Voorbeeld', farmId: 'fd'),
      ],
      entries: const [],
    );
    final bytes = scaleXlsx([
      [46456, 'Block 01', 'Peppadew', 'EA5F000001', 101, 'Thandi', 85.34, 10], // 10 Mar
      [46456, 'Block 01', 'Peppadew', 'FAB5000003', 70, 'Grace', 87.89, 10],
    ]);
    await tester.pumpWidget(MaterialApp(
      home: PickersScreen(data: data, farm: farm, tags: tags, rates: rates, pickFile: () async => ('weight_report.xlsx', bytes)),
    ));
    await tester.pumpAndSettle();
    expect(find.text('R1.70/kg'), findsOneWidget);
    expect(find.text('R1.90/kg'), findsOneWidget);
    await tester.tap(find.byKey(const Key('scale_upload')));
    await tester.pumpAndSettle();
    expect(find.text('Tag 70 not given to anyone on 10 Mar'), findsOneWidget);
    // The red one first.
    expect(find.descendant(of: find.byKey(const Key('scale_row_0')), matching: find.text('70')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('scale_row_1')), matching: find.text('Thandi Example')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('scale_row_1')), matching: find.text('R145.08')), findsOneWidget);
    expect(find.textContaining('2 rows, 173.2 kg -- 1 can\'t be saved'), findsOneWidget);
  });
}
