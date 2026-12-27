import '../../core/formatters.dart';
import '../employees/employees_models.dart';
import 'hours_models.dart';

/// The hours calendar of one farm for its pay period, to type the hours in:
/// a row per worker, a box per day. Used by the hub (Employees > Summary >
/// Type hours) and the phones (Hours > HOURS CALENDAR).
///
/// Each box holds the worker's hours at [farmId] that day. A box is locked
/// when the day is already on a payslip ([paidUpTo]), or when the worker was
/// clocked at another farm that day ([elsewhere]): one farm a day.
class HoursCalendar {
  HoursCalendar({required this.farmId, required this.days, required this.here, this.paidUpTo = const {}, this.elsewhere = const {}});

  final String farmId;

  /// The pay period's days, 'yyyy-MM-dd', in order.
  final List<String> days;

  /// (employee id, day) -> hours at [farmId].
  final Map<(String, String), double> here;

  /// Employee id -> the last day on a payslip.
  final Map<String, String> paidUpTo;

  /// (employee id, day) -> where else and how much, e.g. ('Limpopodraai', 8).
  final Map<(String, String), (String, double)> elsewhere;

  double? hoursAt(String employeeId, String day) => here[(employeeId, day)];

  bool paid(String employeeId, String day) {
    final p = paidUpTo[employeeId];
    return p != null && day.compareTo(p) <= 0;
  }

  (String, double)? otherFarm(String employeeId, String day) => elsewhere[(employeeId, day)];

  bool locked(String employeeId, String day) => paid(employeeId, day) || otherFarm(employeeId, day) != null;
}

/// The days from [from] to [to] ('yyyy-MM-dd'), both in.
List<String> calendarDays(String from, String to) {
  final a = parseDateStr(from), b = parseDateStr(to);
  if (a == null || b == null || b.isBefore(a)) return const [];
  return [for (var d = a; !d.isAfter(b); d = DateTime(d.year, d.month, d.day + 1)) toDateStr(d)];
}

bool isWeekendDay(String day) {
  final d = parseDateStr(day);
  return d != null && (d.weekday == DateTime.saturday || d.weekday == DateTime.sunday);
}

/// A typed box as hours: null when empty (not worked), NaN when it isn't a
/// number of hours (0 to 24). "8½", "8.5", "8,5" and "8h30" all mean 8.5.
double? parseCalendarHours(String text) {
  var t = text.trim().toLowerCase().replaceAll(' ', '').replaceAll(',', '.');
  if (t.isEmpty || t == '-') return null;
  if (t.endsWith('½')) t = '${t.substring(0, t.length - 1).isEmpty ? '0' : t.substring(0, t.length - 1)}.5';
  final hm = RegExp(r'^(\d{1,2})h(\d{1,2})?(min)?$').firstMatch(t);
  double? v;
  if (hm != null) {
    final m = int.parse(hm.group(2) ?? '0');
    v = m > 59 ? null : int.parse(hm.group(1)!) + m / 60;
  } else {
    v = double.tryParse(t);
  }
  return v == null || v < 0 || v > 24 ? double.nan : v;
}

/// Hours as in a box: 8 -> "8", 8.5 -> "8½" ([decimal]: "8.5"), 7.25 ->
/// "7.25"; 0 or none -> "".
String fmtCalendarHours(double? h, {bool decimal = false}) {
  if (h == null || h.abs() < 0.001) return '';
  final whole = h.truncate();
  if ((h - whole).abs() < 0.001) return '$whole';
  if (!decimal && (h - whole - 0.5).abs() < 0.001) return '$whole½';
  return h.toStringAsFixed(2).replaceFirst(RegExp(r'0$'), '');
}

/// "Same hours for all": [hours] in every worker's box from [from] to [to]
/// ([weekdaysOnly]: Monday to Friday), on top of [changes] (the boxes
/// changed so far). Locked boxes are skipped; boxes that already have hours
/// (in, or changed) only with [overwrite]. Returns the new changes.
Map<(String, String), double> fillSameHours({
  required HoursCalendar calendar,
  required Iterable<String> employeeIds,
  required Map<(String, String), double> changes,
  required double hours,
  required String from,
  required String to,
  required bool weekdaysOnly,
  required bool overwrite,
}) {
  final out = {...changes};
  for (final day in calendar.days) {
    if (day.compareTo(from) < 0 || day.compareTo(to) > 0) continue;
    if (weekdaysOnly && isWeekendDay(day)) continue;
    for (final id in employeeIds) {
      if (calendar.locked(id, day)) continue;
      final now = out.containsKey((id, day)) ? out[(id, day)] : calendar.hoursAt(id, day);
      if (!overwrite && (now ?? 0) > 0.001) continue;
      out[(id, day)] = hours;
    }
  }
  // A "change" back to what is in already isn't one.
  out.removeWhere((k, v) => ((calendar.hoursAt(k.$1, k.$2) ?? 0) - v).abs() < 0.001);
  return out;
}

/// The surname shown on the calendar (as on the printed timesheet).
String calendarSurname(Employee e) => ((e.surname ?? '').trim().isNotEmpty ? e.surname! : e.lastName).trim();

/// The hub's calendar for [farmId]: the pay period runs from the day after
/// the farm's last pay run -- or earlier, from a worker's first day not paid
/// yet -- up to [payUpTo]. Rows: the farm's workers on
/// the payroll (not members, not those who left and were paid out), anyone
/// else with hours at the farm in the period, and [added].
({HoursCalendar calendar, List<Employee> rows}) hubHoursCalendar({
  required String farmId,
  required String payUpTo,
  required List<Employee> employees,
  required List<HoursEntry> entries,
  required List<Payslip> payslips,
  required Map<String, String> farmNames,
  Iterable<String> added = const [],
}) {
  String? latest(String? a, String b) => a == null || b.compareTo(a) > 0 ? b : a;
  final members = {for (final e in employees) if (e.isMember) e.id};
  final paid = <String, String>{};
  final farmPaid = <String, String>{};
  for (final p in payslips) {
    paid[p.employeeId] = latest(paid[p.employeeId], p.periodEnd)!;
    if (p.farmId != null && !members.contains(p.employeeId)) farmPaid[p.farmId!] = latest(farmPaid[p.farmId!], p.periodEnd)!;
  }
  final byId = {for (final e in employees) e.id: e};
  bool paidOut(Employee e) => e.leftOn != null && paid[e.id] != null && paid[e.id]!.compareTo(e.leftOn!) >= 0;
  final own = [for (final e in employees) if (e.farmId == farmId && e.onPayroll && !e.isMember && !paidOut(e)) e];
  // From the day after the farm's last pay run -- or earlier, from a
  // worker's first day not paid yet. A worker with nothing to pay (e.g.
  // not worked for months) doesn't move it.
  final ownIds = {for (final e in own) e.id};
  final unpaid = <String, String>{};
  for (final h in entries) {
    if (!ownIds.contains(h.employeeId) || h.hours <= 0.001 || h.date.compareTo(payUpTo) > 0) continue;
    final p = paid[h.employeeId];
    if (p != null && h.date.compareTo(p) <= 0) continue;
    if (unpaid[h.employeeId] == null || h.date.compareTo(unpaid[h.employeeId]!) < 0) unpaid[h.employeeId] = h.date;
  }
  final up = parseDateStr(payUpTo)!;
  final starts = [
    if (farmPaid[farmId] case final s?) toDateStr(parseDateStr(s)!.add(const Duration(days: 1))) else toDateStr(up.subtract(const Duration(days: 27))),
    ...unpaid.values,
  ]..sort();
  var from = starts.first;
  if (from.compareTo(payUpTo) > 0) from = payUpTo;
  final days = calendarDays(from, payUpTo);
  final inPeriod = days.toSet();
  // Where the day was worked: the entry's farm, else the worker's own.
  String? farmOf(HoursEntry h) => h.farmId ?? byId[h.employeeId]?.farmId;
  final here = <(String, String), double>{};
  final other = <(String, String), double>{};
  final otherName = <(String, String), String>{};
  for (final h in entries) {
    if (!inPeriod.contains(h.date)) continue;
    final k = (h.employeeId, h.date);
    if (farmOf(h) == farmId) {
      here[k] = (here[k] ?? 0) + h.hours;
    } else {
      other[k] = (other[k] ?? 0) + h.hours;
      otherName[k] = farmNames[farmOf(h)] ?? 'another farm';
    }
  }
  final rowIds = {
    for (final e in own) e.id,
    for (final e in here.entries) if (e.value.abs() > 0.001 && byId.containsKey(e.key.$1)) e.key.$1,
    for (final id in added) if (byId.containsKey(id)) id,
  };
  final rows = [for (final id in rowIds) byId[id]!]
    ..sort((a, b) {
      final c = calendarSurname(a).toLowerCase().compareTo(calendarSurname(b).toLowerCase());
      return c != 0 ? c : a.firstName.toLowerCase().compareTo(b.firstName.toLowerCase());
    });
  return (
    calendar: HoursCalendar(
      farmId: farmId,
      days: days,
      here: here,
      paidUpTo: {for (final id in rowIds) if (paid[id] != null) id: paid[id]!},
      elsewhere: {for (final e in other.entries) if (e.value > 0.001) e.key: (otherName[e.key]!, e.value)},
    ),
    rows: rows,
  );
}
