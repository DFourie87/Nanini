import 'package:flutter_test/flutter_test.dart';
import 'package:nanini_app/features/hours/hours_calendar.dart';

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
}
