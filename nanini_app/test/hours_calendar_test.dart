import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nanini_app/features/employees/employees_models.dart';
import 'package:nanini_app/features/hours/hours_calendar.dart';
import 'package:nanini_app/features/hours/hours_calendar_page.dart';
import 'package:nanini_app/features/hours/hours_data.dart';
import 'package:nanini_app/features/hours/hours_models.dart';
import 'package:nanini_app/features/hours/hours_repository.dart';
import 'package:nanini_app/theme/nanini_theme.dart';

final farmA = Farm(id: 'fa', name: 'Farm Testvlei');
final farmB = Farm(id: 'fb', name: 'Farm Proefplaas');

Employee emp(String id, String name, String farm, {String surname = ''}) =>
    Employee(id: id, firstName: name, lastName: '', surname: surname, farmId: farm, ratePerHour: 30);

HoursEntry hrs(String emp, String date, double h, {String? farm, String? group}) => HoursEntry(
      id: '$emp$date${farm ?? ''}',
      employeeId: emp,
      date: date,
      hours: h,
      rate: 30,
      dailyThreshold: 9,
      otMultiplier: 1.5,
      normalHours: h,
      otHours: 0,
      gross: h * 30,
      farmId: farm,
      groupName: group,
    );

Payslip paid(String emp, String farm, String end) => Payslip(
      id: 'p$emp$end',
      employeeId: emp,
      farmId: farm,
      periodStart: '2026-11-01',
      periodEnd: end,
      paidDate: end,
      gross: 0,
      paye: 0,
      uif: 0,
      rent: 0,
      loan: 0,
      tuckshopDeduction: 0,
      nett: 0,
      createdAt: DateTime(2026),
    );

/// Keeps what the calendar saves.
class _Repo extends HoursRepository {
  final saved = <(String, String, String, bool, double, String?)>[];
  @override
  Future<HoursSettings> fetchSettings() async => HoursSettings();
  @override
  Future<void> replaceFarmDay({
    required String employeeId,
    required String date,
    required String farmId,
    required bool ownFarm,
    required double hours,
    required double rate,
    required HoursSettings settings,
    String? groupName,
  }) async =>
      saved.add((employeeId, date, farmId, ownFarm, hours, groupName));
}

void main() {
  test('Hours in a box: 8½, 8.5, 8,5 and 8h30 are 8.5; empty is none; not hours is NaN', () {
    for (final t in ['8½', '8.5', '8,5', '8h30', ' 8 ½ ']) {
      expect(parseCalendarHours(t), 8.5, reason: t);
    }
    expect(parseCalendarHours(''), isNull);
    expect(parseCalendarHours('-'), isNull);
    expect(parseCalendarHours('½'), 0.5);
    expect(parseCalendarHours('A')!.isNaN, isTrue);
    expect(parseCalendarHours('25')!.isNaN, isTrue);
    expect([fmtCalendarHours(8), fmtCalendarHours(8.5), fmtCalendarHours(7.25), fmtCalendarHours(0), fmtCalendarHours(null)], ['8', '8½', '7.25', '', '']);
    // The phones: decimals, never halves.
    expect([fmtCalendarHours(8.5, decimal: true), fmtCalendarHours(10.5, decimal: true), fmtCalendarHours(8, decimal: true)], ['8.5', '10.5', '8']);
    expect(calendarDays('2026-11-29', '2026-12-02'), ['2026-11-29', '2026-11-30', '2026-12-01', '2026-12-02']);
  });

  test('The hub calendar: the pay period from the first day not paid; the farm\'s hours; paid and other-farm days locked', () {
    final g = hubHoursCalendar(
      farmId: 'fa',
      payUpTo: '2026-12-06',
      employees: [emp('a', 'Anna', 'fa', surname: 'Zeta'), emp('b', 'Ben', 'fa', surname: 'Alpha'), emp('c', 'Carl', 'fb'), emp('d', 'Dora', 'fb')],
      entries: [
        hrs('a', '2026-11-30', 8.5, farm: 'fa'),
        hrs('a', '2026-12-01', 8), // no farm: her own (fa)
        hrs('b', '2026-12-02', 9, farm: 'fb'), // at the other farm
        hrs('c', '2026-12-03', 6, farm: 'fa'), // another farm's worker, here
        hrs('a', '2026-11-20', 8, farm: 'fa'), // before the period
      ],
      payslips: [paid('a', 'fa', '2026-11-28'), paid('b', 'fa', '2026-11-30')],
      farmNames: {'fa': 'Testvlei', 'fb': 'Proefplaas'},
    );
    final c = g.calendar;
    // The farm last paid up to 30 Nov; Anna's 30 Nov is not paid yet.
    expect(c.days.first, '2026-11-30');
    expect(c.days.last, '2026-12-06');
    // Sorted by surname (no surname first); Carl worked here, Dora didn't.
    expect(g.rows.map((e) => e.firstName), ['Carl', 'Ben', 'Anna']);
    expect(c.hoursAt('a', '2026-11-30'), 8.5);
    expect(c.hoursAt('a', '2026-12-01'), 8);
    expect(c.hoursAt('c', '2026-12-03'), 6);
    expect(c.paid('b', '2026-11-30'), isTrue);
    expect(c.paid('a', '2026-11-30'), isFalse);
    expect(c.otherFarm('b', '2026-12-02'), ('Proefplaas', 9.0));
    expect(c.locked('b', '2026-12-02'), isTrue);
  });

  test('The hub calendar: a worker last paid months ago with nothing owing does not move the period', () {
    ({HoursCalendar calendar, List<Employee> rows}) cal(List<HoursEntry> entries) => hubHoursCalendar(
          farmId: 'fa',
          payUpTo: '2026-12-27',
          employees: [emp('a', 'Anna', 'fa'), emp('z', 'Zed', 'fa')],
          entries: entries,
          payslips: [paid('a', 'fa', '2026-12-23'), paid('z', 'fa', '2026-08-14')],
          farmNames: {'fa': 'Testvlei'},
        );
    expect(cal(const []).calendar.days.first, '2026-12-24');
    // Zed back with hours on 20 Dec not paid: from then.
    expect(cal([hrs('z', '2026-12-20', 8, farm: 'fa')]).calendar.days.first, '2026-12-20');
  });

  test('Same hours for all: Monday to Friday, empty boxes only unless over them; locked skipped', () {
    final c = HoursCalendar(
      farmId: 'fa',
      days: calendarDays('2026-12-04', '2026-12-08'), // Fri .. Tue
      here: {('a', '2026-12-04'): 5},
      paidUpTo: {'b': '2026-12-04'},
      elsewhere: {('b', '2026-12-07'): ('Proefplaas', 8)},
    );
    final ids = ['a', 'b'];
    final f = fillSameHours(calendar: c, employeeIds: ids, changes: const {}, hours: 8, from: '2026-12-04', to: '2026-12-08', weekdaysOnly: true, overwrite: false);
    expect(f, {('a', '2026-12-07'): 8.0, ('a', '2026-12-08'): 8.0, ('b', '2026-12-08'): 8.0});
    final o = fillSameHours(calendar: c, employeeIds: ids, changes: const {}, hours: 8, from: '2026-12-04', to: '2026-12-06', weekdaysOnly: false, overwrite: true);
    expect(o, {('a', '2026-12-04'): 8.0, ('a', '2026-12-05'): 8.0, ('a', '2026-12-06'): 8.0, ('b', '2026-12-05'): 8.0, ('b', '2026-12-06'): 8.0});
    // Filling back what is in already is no change.
    expect(fillSameHours(calendar: c, employeeIds: ['a'], changes: const {}, hours: 5, from: '2026-12-04', to: '2026-12-04', weekdaysOnly: true, overwrite: true), isEmpty);
  });

  testWidgets('Type hours: a box typed, same hours for all, saved -- this farm\'s day replaced, group kept, paid locked', (tester) async {
    tester.view.physicalSize = const Size(1800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final repo = _Repo();
    final data = HoursData.forTest(
      repo,
      employees: [emp('a', 'Anna', 'fa'), emp('b', 'Ben', 'fa'), emp('c', 'Carl', 'fb', surname: 'Visitor')],
      // Anna's 30 Nov not paid yet: the period starts there.
      entries: [hrs('a', '2026-11-30', 8, farm: 'fa'), hrs('a', '2026-12-01', 8, farm: 'fa', group: 'Packhouse')],
      payslips: [paid('a', 'fa', '2026-11-29'), paid('b', 'fa', '2026-11-30')],
      farms: [farmA, farmB],
    );
    await tester.pumpWidget(MaterialApp(theme: NaniniTheme.light, home: HoursCalendarPage(data: data, farm: farmA, payUpTo: DateTime(2026, 12, 4))));
    await tester.pumpAndSettle();
    expect(find.textContaining('30 Nov 2026 to 4 Dec 2026'), findsOneWidget);
    // Ben's 30 Nov is paid: no box.
    expect(find.byKey(const Key('box_b_2026-11-30')), findsNothing);
    expect(find.byKey(const Key('box_a_2026-11-30')), findsOneWidget);
    // Anna's 1 Dec shows the 8 in; changed to 7½.
    expect(tester.widget<TextField>(find.byKey(const Key('box_a_2026-12-01'))).controller!.text, '8');
    await tester.enterText(find.byKey(const Key('box_a_2026-12-01')), '7½');
    await tester.pump();
    expect(find.text('Save 1 change'), findsOneWidget);
    // Not hours: red, can't save.
    await tester.enterText(find.byKey(const Key('box_a_2026-12-02')), 'x');
    await tester.pump();
    expect(find.textContaining('not hours'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('box_a_2026-12-02')), '');
    await tester.pump();
    // Same hours for all: 8 on Wed 2 to Fri 4 Dec, empty boxes only.
    await tester.enterText(find.byKey(const Key('fill_hours')), '8');
    await tester.tap(find.byKey(const Key('fill_from')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('W 2 Dec 2026').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('fill_all')));
    await tester.pump();
    expect(tester.widget<TextField>(find.byKey(const Key('box_b_2026-12-03'))).controller!.text, '8');
    expect(find.text('Save 7 changes'), findsOneWidget); // Anna 1 Dec + 2 workers x 3 days
    expect(find.byKey(const Key('total_b')), findsOneWidget);
    // Another farm's worker added to type their hours here.
    await tester.enterText(find.byKey(const Key('add_worker')), 'visi');
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('Visitor Carl').last);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('box_c_2026-12-01')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('box_c_2026-12-01')), '4');
    await tester.pump();
    await tester.tap(find.byKey(const Key('hours_calendar_save')));
    await tester.pumpAndSettle();
    expect(repo.saved, contains(('a', '2026-12-01', 'fa', true, 7.5, 'Packhouse')));
    expect(repo.saved, contains(('b', '2026-12-04', 'fa', true, 8.0, null)));
    expect(repo.saved, contains(('c', '2026-12-01', 'fa', false, 4.0, null)));
    expect(repo.saved.length, 8);
    expect(find.text('Nothing changed'), findsOneWidget);
  });
}
