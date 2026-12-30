import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:nanini_app/features/employees/employees_models.dart';
import 'package:nanini_app/features/hours/hours_models.dart';
import 'package:nanini_app/features/hours/hours_summary_screen.dart';
import 'package:nanini_app/features/hours/pay_run.dart';

// Made-up workers and figures.
final limpo = Farm(id: 'fl', name: 'Farm Limpopodraai - Stockpoort');
final haas = Farm(id: 'fh', name: 'Farm Haaskraal - Swartwater');

Employee worker(String id, Farm farm) => Employee(id: id, firstName: id, lastName: '', farmId: farm.id, ratePerHour: 20);

HoursEntry h(String emp, String date, double hours, {String? farm, double? special, String? group}) => HoursEntry(
      id: '$emp$date',
      employeeId: emp,
      date: date,
      hours: hours,
      rate: 20,
      dailyThreshold: 9,
      otMultiplier: 1.5,
      normalHours: hours,
      otHours: 0,
      gross: hours * 20,
      farmId: farm,
      specialRate: special,
      groupName: group,
    );

void main() {
  test('Weekend hours: the normal tariff on every farm, unless another tariff is chosen for Saturday and Sunday', () {
    // Fri 13, Sat 14, Sun 15 Nov 2026.
    final work = [
      h('anna', '2026-11-13', 8),
      h('anna', '2026-11-14', 6),
      h('anna', '2026-11-15', 4),
      h('ben', '2026-11-14', 6, farm: 'fl'),
      h('cas', '2026-11-21', 2, farm: 'fh', special: 28, group: 'Potatoes'), // a group's own tariff
      h('cas', '2026-11-22', 3, farm: 'fh'),
    ];
    final lines = buildPayRun(
      payUpTo: '2026-11-27',
      employees: [worker('anna', haas), worker('ben', limpo), worker('cas', limpo)],
      entries: work,
      kgEntries: const [],
      purchases: const [],
      payslips: const [],
    );
    final anna = lines.firstWhere((l) => l.employee.id == 'anna');
    // By default: all at the tariff, Haaskraal too -- the weekend's on a line of its own.
    expect((anna.tariffHours, anna.weekendHours, anna.hoursPay), (8.0, 10.0, 18 * 20));
    expect([for (final x in anna.specialHours) (x.description, x.hours, x.rate)], [('Hours worked : Weekend', 10.0, 20.0)]);
    expect([for (final d in anna.weekendDays) (d.day, d.hours, d.rate)], [(DateTime.saturday, 6.0, 20.0), (DateTime.sunday, 4.0, 20.0)]);
    expect((anna.weekendDayHours(DateTime.saturday), anna.weekendDayHours(DateTime.sunday)), (6.0, 4.0));
    // Saturday 1.5 x, Sunday 2 x.
    final a2 = anna.withWeekend(1.5, 2.0);
    expect((a2.tariffHours, a2.weekendHours), (8.0, 10.0));
    expect(a2.hoursPay, 8 * 20 + 6 * 30 + 4 * 40);
    final slip = draftPayslip(a2, upTo: '2026-11-27', paidDate: '2026-11-27');
    expect(slip.gross, 500);
    expect(slip.extras, [
      {'description': 'Hours worked : Saturday', 'hours': 6.0, 'rate': 30.0, 'amount': 180.0},
      {'description': 'Hours worked : Sunday', 'hours': 4.0, 'rate': 40.0, 'amount': 160.0},
    ]);
    // Only Sunday chosen: Saturday stays at the tariff.
    final a3 = anna.withWeekend(1.0, 1.5);
    expect((a3.tariffHours, a3.hoursPay), (8.0, 14 * 20 + 4 * 30));
    // Both days 1.5 x: one weekend line.
    expect([for (final x in anna.withWeekend(1.5, 1.5).specialHours) (x.description, x.hours, x.rate)], [('Hours worked : Weekend', 10.0, 30.0)]);
    final ben = lines.firstWhere((l) => l.employee.id == 'ben').withWeekend(2.0, 2.0);
    expect(ben.hoursPay, 6 * 40);
    // A work group's own tariff on a Saturday: times the group's tariff.
    final cas = lines.firstWhere((l) => l.employee.id == 'cas');
    expect(cas.weekendDayHours(DateTime.saturday), 2.0);
    expect(cas.hoursPay, 2 * 28 + 3 * 20);
    expect([for (final x in cas.specialHours) (x.description, x.hours, x.rate)], [('Hours: Potatoes', 2.0, 28.0), ('Hours worked : Weekend', 3.0, 20.0)]);
    final c2 = cas.withWeekend(1.5, 2.0);
    expect(c2.hoursPay, 2 * 42 + 3 * 40);
    expect([for (final x in c2.specialHours) (x.description, x.hours, x.rate)], [
      ('Hours worked : Sunday', 3.0, 40.0),
      ('Hours: Saturday, Potatoes (1.5 x tariff)', 2.0, 42.0),
    ]);
  });

  test('Group hours captured person by person (no group name) on the one line with the group\'s', () {
    final lines = buildPayRun(
      payUpTo: '2026-11-27',
      employees: [worker('cas', limpo)],
      entries: [
        h('cas', '2026-11-24', 8, farm: 'fl', special: 28, group: 'Potatoes - packhouse'),
        h('cas', '2026-11-25', 8, farm: 'fl', special: 28, group: 'Potatoes - packhouse'),
        h('cas', '2026-11-26', 6, farm: 'fl', special: 28),
      ],
      kgEntries: const [],
      purchases: const [],
      payslips: const [],
    );
    expect([for (final x in lines.single.specialHours) (x.description, x.hours, x.rate)], [('Hours: Potatoes - packhouse', 22.0, 28.0)]);
  });

  test('The Saturday and Sunday tariff chosen in Run payroll is kept per farm while it is open, and the Summary lines are paid at it', () {
    final lines = buildPayRun(
      payUpTo: '2026-11-27',
      employees: [worker('anna', haas), worker('ben', limpo)],
      entries: [h('anna', '2026-11-14', 6), h('ben', '2026-11-15', 4)],
      kgEntries: const [],
      purchases: const [],
      payslips: const [],
      ).toList();
    // Nothing chosen: 1.5 x on every farm.
    weekendTariffs.value = const {};
    var paid = {for (final l in withWeekendTariffs(lines, [limpo, haas], (_) => '')) l.employee.id: l.hoursPay};
    expect(paid, {'anna': 6 * 30, 'ben': 4 * 30});
    // Chosen for Limpopodraai: Sunday 2 x -- kept, Haaskraal's left alone.
    weekendTariffs.value = {'fl': (1.0, 2.0, '')};
    expect(weekendTariffsFor(limpo, ''), (1.0, 2.0));
    // Limpopodraai paid since (here or on another device): back to 1.5 x.
    expect(weekendTariffsFor(limpo, '2026-11-27'), (1.5, 1.5));
    paid = {for (final l in withWeekendTariffs(lines, [limpo, haas], (_) => '')) l.employee.id: l.hoursPay};
    expect(paid, {'anna': 6 * 30, 'ben': 4 * 40});
    weekendTariffs.value = const {};
  });

  test('The chosen weekend tariff is kept on the device when the hub is closed, and read back', () async {
    SharedPreferences.setMockInitialValues({});
    weekendTariffs.value = const {};
    await loadWeekendTariffs();
    weekendTariffs.value = {'fh': (1.5, 2.0, '2026-12-11')};
    await Future<void>.delayed(Duration.zero);
    expect((await SharedPreferences.getInstance()).getString('weekend_tariffs'), '{"fh":[1.5,2.0,"2026-12-11"]}');
    // The hub opened again: read back.
    weekendTariffs.value = const {};
    SharedPreferences.setMockInitialValues({'weekend_tariffs': '{"fh":[1.5,2.0,"2026-12-11"]}'});
    await loadWeekendTariffs();
    expect(weekendTariffsFor(haas, '2026-12-11'), (1.5, 2.0));
    weekendTariffs.value = const {};
  });
}
