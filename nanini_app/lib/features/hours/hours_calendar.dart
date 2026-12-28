import '../../core/formatters.dart';

/// The hours calendar of one farm for its pay period, to type the hours in:
/// a row per worker, a box per day. Used by the phones (Hours > HOURS
/// CALENDAR).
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
