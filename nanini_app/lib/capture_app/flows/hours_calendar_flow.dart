import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/formatters.dart';
import '../../core/run_once.dart';
import '../../features/capture/capture_models.dart';
import '../../features/employees/employees_models.dart';
import '../../features/hours/hours_calendar.dart';
import '../../theme/nanini_theme.dart';
import '../capture_store.dart';
import '../capture_widgets.dart';
import '../ref_data.dart';

const _task = 'Hours';
const _weekdays = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

/// The phone's hours calendar of [farmId], its current pay period: from
/// the day after the farm's last pay run -- or earlier, from a worker's
/// first day not paid yet (a worker with nothing to pay, e.g. not worked for
/// months, doesn't move it) -- up to the end of [today]'s month (hours can
/// be typed ahead, e.g. on 20 January up to 31 January): the hours already in at the farm -- with
/// this phone's hours not yet in the office's -- paid days, and days at
/// another farm. Rows: the farm's workers, anyone else with hours here in
/// the period, then [newWorkers] (added on this phone, not sent yet).
/// Workers this phone sent as left are not shown.
({HoursCalendar calendar, List<RefPerson> rows}) phoneHoursCalendar({
  required RefData ref,
  required String farmId,
  required String today,
  List<RefPerson> newWorkers = const [],
  Iterable<CaptureEntry> pending = const [],
}) {
  final own = ref.people.where((p) => p.farmId == farmId).toList();
  final todayD = parseDateStr(today)!;
  // The office sends the last ten weeks of hours: not further back.
  final earliest = toDateStr(todayD.subtract(const Duration(days: 70)));
  String dayAfter(String d) => toDateStr(parseDateStr(d)!.add(const Duration(days: 1)));
  // Each worker's first day not paid yet: from the office, and this
  // phone's hours at the farm not yet in the office's. A worker with
  // nothing to pay (e.g. not worked for months) doesn't move the period.
  final unpaid = <String, String>{...ref.unpaidFrom};
  for (final e in pending) {
    final c = e.payload['checked'];
    final lines = e.module == CaptureModule.timesheet && c is Map && c['farm_id'] == farmId
        ? [for (final l in ((c['lines'] as List?) ?? const []).cast<Map>()) (id: '${l['employee_id']}', date: '${l['date']}', h: (l['hours'] as num?)?.toDouble() ?? 0)]
        : e.module == CaptureModule.hours && e.payload['farm_id'] == farmId
            ? [for (final l in ((e.payload['entries'] as List?) ?? const []).cast<Map>()) (id: '${l['employee_id']}', date: '${e.payload['date']}', h: (l['hours'] as num?)?.toDouble() ?? 0)]
            : const <({String id, String date, double h})>[];
    for (final l in lines) {
      final paid = ref.payEnds[l.id];
      if (l.h <= 0.001 || (paid != null && l.date.compareTo(paid) <= 0)) continue;
      if (unpaid[l.id] == null || l.date.compareTo(unpaid[l.id]!) < 0) unpaid[l.id] = l.date;
    }
  }
  final farmPaid = ref.farmPayEnds[farmId];
  final starts = [
    farmPaid != null ? dayAfter(farmPaid) : toDateStr(todayD.subtract(const Duration(days: 27))),
    for (final p in own) ?unpaid[p.id],
  ]..sort();
  var from = starts.first;
  if (from.compareTo(earliest) < 0) from = earliest;
  if (from.compareTo(today) > 0) from = today;
  // Ahead of today: up to the end of this month.
  final days = calendarDays(from, toDateStr(DateTime(todayD.year, todayD.month + 1, 0)));
  final inPeriod = days.toSet();
  final farmNames = {for (final f in ref.farms) f.id: f.name};
  final here = <(String, String), double>{};
  final other = <(String, String), double>{};
  final otherName = <(String, String), String>{};
  for (final e in ref.calendarHours.entries) {
    final [id, day, farm] = e.key.split('|');
    if (!inPeriod.contains(day)) continue;
    if (farm == farmId) {
      here[(id, day)] = (here[(id, day)] ?? 0) + e.value;
    } else if (e.value > 0.001) {
      other[(id, day)] = (other[(id, day)] ?? 0) + e.value;
      otherName[(id, day)] = farmNames[farm] ?? 'another farm';
    }
  }
  // This phone's hours not yet in the office's.
  for (final e in pending) {
    if (e.module == CaptureModule.timesheet && e.payload['checked'] is Map) {
      final c = (e.payload['checked'] as Map).cast<String, dynamic>();
      if (c['farm_id'] != farmId) continue;
      for (final l in ((c['lines'] as List?) ?? const []).cast<Map>()) {
        final day = '${l['date']}';
        if (inPeriod.contains(day)) here[('${l['employee_id']}', day)] = (l['hours'] as num?)?.toDouble() ?? 0;
      }
    } else if (e.module == CaptureModule.hours) {
      final day = '${e.payload['date']}';
      if (!inPeriod.contains(day)) continue;
      final replace = ((e.payload['replace'] as List?) ?? const []).map((x) => '$x').toSet();
      final farm = e.payload['farm_id'];
      for (final l in ((e.payload['entries'] as List?) ?? const []).cast<Map>()) {
        final k = ('${l['employee_id']}', day);
        final h = (l['hours'] as num?)?.toDouble() ?? 0;
        if (farm == farmId) {
          here[k] = replace.contains(k.$1) ? h : (here[k] ?? 0) + h;
        } else if (h > 0) {
          other[k] = (other[k] ?? 0) + h;
          otherName[k] = farmNames[farm] ?? 'another farm';
        }
      }
    }
  }
  final byId = {for (final p in ref.people) p.id: p};
  final left = {
    for (final e in pending)
      if (e.module == CaptureModule.employee && e.payload['action'] == 'left') '${e.payload['employee_id']}',
  };
  final ids = {
    for (final p in own) p.id,
    for (final e in here.entries) if (e.value.abs() > 0.001 && byId.containsKey(e.key.$1)) e.key.$1,
  }..removeAll(left);
  final rows = [for (final id in ids) byId[id]!]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  rows.addAll(newWorkers);
  return (
    calendar: HoursCalendar(
      farmId: farmId,
      days: days,
      here: here,
      paidUpTo: {for (final id in ids) if (ref.payEnds[id] != null) id: ref.payEnds[id]!},
      elsewhere: {for (final e in other.entries) if (e.value > 0.001) e.key: (otherName[e.key]!, e.value)},
    ),
    rows: rows,
  );
}

/// A worker's first day with hours not paid yet: from the office (all
/// farms, all time), this phone's hours not yet in, and boxes changed here
/// not sent. Null: all their hours are paid.
String? phoneUnpaidFrom({
  required RefData ref,
  required HoursCalendar calendar,
  required Map<(String, String), double> changes,
  required String employeeId,
}) {
  final paid = ref.payEnds[employeeId];
  bool after(String day) => paid == null || day.compareTo(paid) > 0;
  final days = [
    ?ref.unpaidFrom[employeeId],
    for (final e in calendar.here.entries)
      if (e.key.$1 == employeeId && e.value > 0.001 && after(e.key.$2) && !changes.containsKey(e.key)) e.key.$2,
    for (final e in calendar.elsewhere.entries)
      if (e.key.$1 == employeeId && after(e.key.$2)) e.key.$2,
    for (final e in changes.entries)
      if (e.key.$1 == employeeId && e.value > 0.001 && after(e.key.$2)) e.key.$2,
  ]..sort();
  return days.firstOrNull;
}

/// "Fri 4 Dec 2026".
String _dayLabel(String d) => '${const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][parseDateStr(d)!.weekday - 1]} ${fmtDateDisplay(d)}';

/// Hours in a phone box: decimals (8.5), never halves.
String _fmt(double? h) => fmtCalendarHours(h, decimal: true);

/// The pay period's days a week (Monday to Sunday) at a time.
List<List<String>> calendarWeeks(List<String> days) {
  final weeks = <List<String>>[];
  for (final d in days) {
    if (weeks.isEmpty || parseDateStr(d)!.weekday == DateTime.monday) weeks.add([]);
    weeks.last.add(d);
  }
  return weeks;
}

/// Hours > HOURS CALENDAR: [farm]'s pay period, a week at a time -- a row
/// per worker, a box per day to type the hours in. The boxes start with the
/// hours already in; SEND sends only the changed boxes, which replace that
/// day's hours at the farm. Paid days and days at another farm are locked.
class HoursCalendarFlow extends StatefulWidget {
  const HoursCalendarFlow({super.key, required this.farm, this.today});
  final RefItem farm;

  /// For tests: the day taken as today.
  final String? today;

  @override
  State<HoursCalendarFlow> createState() => _HoursCalendarFlowState();
}

class _HoursCalendarFlowState extends State<HoursCalendarFlow> {
  final changes = <(String, String), double>{};
  final bad = <(String, String)>{};
  /// New employees added here (ADD A WORKER): their details, with a key
  /// ("new:1") their hours are sent under.
  final newWorkers = <Map<String, dynamic>>[];
  final _boxes = <(String, String), TextEditingController>{};
  int? week;

  String get _today => widget.today ?? todayStr();

  ({HoursCalendar calendar, List<RefPerson> rows}) _grid(CaptureStore store) => phoneHoursCalendar(
        ref: store.ref,
        farmId: widget.farm.id,
        today: _today,
        newWorkers: [
          for (final w in newWorkers) RefPerson(id: w['key'] as String, name: '${w['name']} ${w['surname'] ?? ''}'.trim(), farmId: widget.farm.id),
        ],
        pending: [...store.queue, ...store.sent.where((e) => e.status == 'pending' || e.status == 'approving')],
      );

  @override
  void dispose() {
    for (final c in _boxes.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _box(HoursCalendar cal, String id, String day) =>
      _boxes.putIfAbsent((id, day), () => TextEditingController(text: _fmt(changes[(id, day)] ?? cal.hoursAt(id, day))));

  void _typed(HoursCalendar cal, String id, String day, String text) {
    final k = (id, day);
    final v = parseCalendarHours(text);
    setState(() {
      if (v != null && v.isNaN) {
        bad.add(k);
        changes.remove(k);
        return;
      }
      bad.remove(k);
      final h = v ?? 0;
      if (((cal.hoursAt(id, day) ?? 0) - h).abs() < 0.001) {
        changes.remove(k);
      } else {
        changes[k] = h;
      }
    });
  }

  int get _changeCount => changes.length + newWorkers.length;

  Future<void> _back() async {
    if (_changeCount == 0) return Navigator.of(context).pop();
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Leave without sending?', style: TextStyle(fontSize: 22)),
        content: Text(
            '${[
              if (changes.isNotEmpty) '${changes.length} ${changes.length == 1 ? 'box is' : 'boxes are'} changed',
              if (newWorkers.isNotEmpty) '${newWorkers.length} new ${newWorkers.length == 1 ? 'employee is' : 'employees are'} added',
            ].join(' and ')}, not sent.',
            style: const TextStyle(fontSize: 18)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('STAY', style: TextStyle(fontSize: 18))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('LEAVE', style: TextStyle(fontSize: 18))),
        ],
      ),
    );
    if (leave == true && mounted) Navigator.of(context).pop();
  }

  Future<void> _sameForAll(HoursCalendar cal, List<RefPerson> rows) async {
    final r = await Navigator.of(context).push<_Fill>(MaterialPageRoute(builder: (_) => _SameHoursPage(farm: widget.farm, days: cal.days, workers: rows, today: _today)));
    if (r == null || !mounted) return;
    final next = fillSameHours(
      calendar: cal,
      employeeIds: r.ids,
      changes: changes,
      hours: r.hours,
      from: r.from,
      to: r.to,
      weekdaysOnly: r.weekdaysOnly,
      overwrite: r.overwrite,
    );
    setState(() {
      for (final k in {...changes.keys, ...next.keys}) {
        bad.remove(k);
        _box(cal, k.$1, k.$2).text = _fmt(next[k] ?? cal.hoursAt(k.$1, k.$2));
      }
      changes
        ..clear()
        ..addAll(next);
    });
  }

  /// ADD A WORKER: a new employee at the farm, as in Employees > List.
  Future<void> _addWorker(RefData ref) async {
    final w = await Navigator.of(context).push<Map<String, dynamic>>(MaterialPageRoute(
      builder: (_) => _NewEmployeePage(farm: widget.farm, ref: ref, alsoNew: newWorkers),
    ));
    if (w == null || !mounted) return;
    var n = newWorkers.length + 1;
    while (newWorkers.any((x) => x['key'] == 'new:$n')) {
      n++;
    }
    setState(() => newWorkers.add({'key': 'new:$n', ...w}));
  }

  /// REMOVE EMPLOYEE: someone of the farm whose hours are all paid.
  Future<void> _removeEmployee(CaptureStore store, HoursCalendar cal, List<RefPerson> rows) async {
    final gone = await Navigator.of(context).push<String>(MaterialPageRoute(
      builder: (_) => _RemoveEmployeePage(
        farm: widget.farm,
        today: _today,
        workers: [for (final p in rows) if (p.farmId == widget.farm.id && !p.id.startsWith('new:')) p],
        paidUpTo: (id) => store.ref.payEnds[id],
        unpaidFrom: (id) => phoneUnpaidFrom(ref: store.ref, calendar: cal, changes: changes, employeeId: id),
      ),
    ));
    if (gone == null || !mounted) return;
    // Their boxes changed here (to nothing -- all paid) go with them.
    setState(() {
      changes.removeWhere((k, _) => k.$1 == gone);
      bad.removeWhere((k) => k.$1 == gone);
    });
  }

  Future<void> _send(CaptureStore store, List<RefPerson> rows) async {
    if (bad.isNotEmpty) return showNeed(context, 'Some boxes are not hours (in red): type a number like 8 or 8.5, or leave it empty.');
    final names = {
      for (final p in store.ref.people) p.id: p.name,
      for (final w in newWorkers) w['key']: '${w['name']} ${w['surname'] ?? ''}'.trim(),
    };
    final lines = [
      for (final e in changes.entries.toList()..sort((a, b) => a.key.$2.compareTo(b.key.$2)))
        {'employee_id': e.key.$1, 'employee_name': names[e.key.$1] ?? '', 'date': e.key.$2, 'hours': e.value},
    ];
    final people = {for (final l in lines) l['employee_id']}.length;
    await store.add(
      CaptureModule.timesheet,
      {
        'kind': 'calendar',
        'checked': {'farm_id': widget.farm.id, 'farm_name': widget.farm.name, 'new_workers': newWorkers, 'lines': lines},
      },
      [
        'Hours calendar ${widget.farm.name}: ${lines.length} ${lines.length == 1 ? 'day' : 'days'}, $people ${people == 1 ? 'worker' : 'workers'}',
        if (newWorkers.isNotEmpty) '${newWorkers.length} new ${newWorkers.length == 1 ? 'employee' : 'employees'}',
      ].join(', '),
    );
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => SavedScreen(task: 'hours', another: (_) => HoursCalendarFlow(farm: widget.farm))));
  }

  @override
  Widget build(BuildContext context) {
    final store = context.watch<CaptureStore>();
    final g = _grid(store);
    final cal = g.calendar;
    final weeks = calendarWeeks(cal.days);
    // Opened on this week (the month's later weeks ahead).
    final thisWeek = weeks.indexWhere((x) => x.contains(_today));
    final w = (week ?? (thisWeek >= 0 ? thisWeek : weeks.length - 1)).clamp(0, weeks.isEmpty ? 0 : weeks.length - 1);
    final n = _changeCount;
    // The keyboard up (typing hours): the buttons below stay away, not over the calendar.
    final typing = MediaQuery.viewInsetsOf(context).bottom > 0;
    return StepPage(
      task: _task,
      step: 1,
      steps: 1,
      question: "Type each day's hours:",
      hint: cal.days.isEmpty ? null : 'Pay period ${fmtDateDisplay(cal.days.first)} to ${fmtDateDisplay(cal.days.last)} · a week at a time',
      onBack: () => runOnce('hours_calendar.back', _back),
      onNext: n == 0 ? null : () => runOnce('hours_calendar.send', () => _send(store, g.rows)),
      nextLabel: 'SEND $n ${n == 1 ? 'CHANGE' : 'CHANGES'}',
      nextIcon: Icons.send,
      roomWhileTyping: true,
      child: weeks.isEmpty
          ? const Center(child: Text('No days to show yet.', style: TextStyle(fontSize: 20, color: NaniniColors.muted)))
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(children: [
                  IconButton(
                    key: const Key('week_back'),
                    iconSize: 40,
                    color: NaniniColors.rust,
                    onPressed: w == 0 ? null : () => setState(() => week = w - 1),
                    icon: const Icon(Icons.chevron_left),
                  ),
                  Expanded(
                    child: Text(
                      '${fmtDateDisplay(weeks[w].first).replaceAll(RegExp(r' \d{4}$'), '')} to ${fmtDateDisplay(weeks[w].last).replaceAll(RegExp(r' \d{4}$'), '')}',
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    key: const Key('week_next'),
                    iconSize: 40,
                    color: NaniniColors.rust,
                    onPressed: w == weeks.length - 1 ? null : () => setState(() => week = w + 1),
                    icon: const Icon(Icons.chevron_right),
                  ),
                ]),
                Expanded(child: LayoutBuilder(builder: (context, box) => _grid7(cal, g.rows, weeks[w], box.maxWidth))),
                // Typing: the number pad down again (the hours stay as typed).
                if (typing) ...[
                  const SizedBox(height: 6),
                  SizedBox(
                    height: 50,
                    child: FilledButton.icon(
                      key: const Key('calendar_done_typing'),
                      onPressed: () => FocusScope.of(context).unfocus(),
                      icon: const Icon(Icons.keyboard_hide_outlined),
                      label: const Text('DONE', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                    ),
                  ),
                ],
                if (!typing) ...[
                const SizedBox(height: 6),
                SizedBox(
                  height: 54,
                  child: OutlinedButton(
                    key: const Key('same_for_all'),
                    onPressed: () => runOnce('hours_calendar.fill', () => _sameForAll(cal, g.rows)),
                    child: const Text('SAME HOURS', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                  ),
                ),
                const SizedBox(height: 6),
                Row(children: [
                  Expanded(
                    child: SizedBox(
                      height: 54,
                      child: OutlinedButton.icon(
                        key: const Key('add_a_worker'),
                        style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6)),
                        onPressed: () => runOnce('hours_calendar.add', () => _addWorker(store.ref)),
                        icon: const Icon(Icons.person_add_alt, size: 22),
                        label: const FittedBox(child: Text('ADD A WORKER', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: SizedBox(
                      height: 54,
                      child: OutlinedButton.icon(
                        key: const Key('remove_employee'),
                        style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6)),
                        onPressed: () => runOnce('hours_calendar.remove', () => _removeEmployee(store, cal, g.rows)),
                        icon: const Icon(Icons.person_remove_alt_1_outlined, size: 22),
                        label: const FittedBox(child: Text('REMOVE EMPLOYEE', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
                      ),
                    ),
                  ),
                ]),
                ],
              ],
            ),
    );
  }

  /// One week: a name column and a box per day (7 columns).
  Widget _grid7(HoursCalendar cal, List<RefPerson> rows, List<String> days, double width) {
    const nameW = 88.0;
    final cellW = ((width - nameW) / 7).floorToDouble();
    // A week cut by the pay period: its days in the right weekday columns.
    final firstCol = parseDateStr(days.first)!.weekday - 1;
    final cols = <String?>[for (var c = 0; c < 7; c++) c >= firstCol && c - firstCol < days.length ? days[c - firstCol] : null];
    Widget cell(Widget child, {Color? color, Border? border, double? w}) => Container(
          width: w ?? cellW,
          height: 52,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: color,
            border: border ?? const Border(right: BorderSide(color: NaniniColors.line), bottom: BorderSide(color: NaniniColors.line)),
          ),
          child: child,
        );
    final weekend = NaniniColors.disabledBg.withValues(alpha: 0.6);
    final header = Row(children: [
      cell(const Align(alignment: Alignment.centerLeft, child: Text(' Worker', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15))), w: nameW),
      for (var c = 0; c < 7; c++)
        cell(
          Text(cols[c] == null ? '' : '${parseDateStr(cols[c]!)!.day}\n${_weekdays[c]}',
              textAlign: TextAlign.center, style: const TextStyle(color: NaniniColors.rustDark, fontSize: 14, height: 1.1, fontWeight: FontWeight.w700)),
          color: c >= 5 ? weekend : null,
        ),
    ]);
    return Column(children: [
      Container(decoration: const BoxDecoration(border: Border(top: BorderSide(color: NaniniColors.line), left: BorderSide(color: NaniniColors.line))), child: header),
      Expanded(
        child: rows.isEmpty
            ? const Center(child: Text('No workers on this farm yet: ADD A WORKER.', textAlign: TextAlign.center, style: TextStyle(fontSize: 20, color: NaniniColors.muted)))
            : ListView(
                key: const Key('calendar_rows'),
                children: [
                  for (final p in rows)
                    Container(
                      decoration: const BoxDecoration(border: Border(left: BorderSide(color: NaniniColors.line))),
                      child: Row(children: [
                        cell(
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: const EdgeInsets.only(left: 4),
                              child: Text.rich(
                                TextSpan(children: [
                                  TextSpan(text: p.name),
                                  if (p.id.startsWith('new:'))
                                    const TextSpan(text: '\nNEW', style: TextStyle(fontSize: 11, color: NaniniColors.rustDark, fontWeight: FontWeight.w800)),
                                ]),
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 15, height: 1.1),
                              ),
                            ),
                          ),
                          w: nameW,
                        ),
                        for (var c = 0; c < 7; c++) _day(cal, p, cols[c], c >= 5 ? weekend : null, cell),
                      ]),
                    ),
                ],
              ),
      ),
    ]);
  }

  Widget _day(HoursCalendar cal, RefPerson p, String? day, Color? weekend, Widget Function(Widget, {Color? color, Border? border, double? w}) cell) {
    if (day == null) return cell(const SizedBox.shrink(), color: NaniniColors.disabledBg);
    if (cal.paid(p.id, day)) {
      // Paid: not to be changed -- the box coloured, its hours shown.
      return cell(
        FittedBox(fit: BoxFit.scaleDown, child: Text(_fmt(cal.hoursAt(p.id, day)), style: const TextStyle(fontSize: 15, color: NaniniColors.muted))),
        color: NaniniColors.line,
      );
    }
    final other = cal.otherFarm(p.id, day);
    if (other != null) {
      final short = farmShortName(other.$1);
      return cell(
        FittedBox(
          fit: BoxFit.scaleDown,
          child: Text('${short.substring(0, short.length < 2 ? short.length : 2)}\n${_fmt(other.$2)}',
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 13, color: NaniniColors.amber, fontWeight: FontWeight.w700, height: 1.1)),
        ),
        color: NaniniColors.amber.withValues(alpha: 0.1),
      );
    }
    final k = (p.id, day);
    final changed = changes.containsKey(k), isBad = bad.contains(k);
    return cell(
      TextField(
        key: Key('cal_${p.id}_$day'),
        controller: _box(cal, p.id, day),
        textAlign: TextAlign.center,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        // The pad's tick: the pad down (or DONE below the calendar).
        textInputAction: TextInputAction.done,
        // The box typed in kept above the number pad.
        scrollPadding: const EdgeInsets.only(bottom: 60),
        // Small enough for "10.5" to show whole in the narrowest box.
        style: TextStyle(fontSize: 15, letterSpacing: -0.3, color: isBad ? NaniniColors.red : NaniniColors.ink, fontWeight: isBad || changed ? FontWeight.w800 : FontWeight.w500),
        decoration: const InputDecoration.collapsed(hintText: ''),
        onChanged: (t) => _typed(cal, p.id, day, t),
      ),
      color: changed || isBad ? NaniniColors.rust.withValues(alpha: 0.06) : weekend,
      border: changed || isBad ? Border.all(color: isBad ? NaniniColors.red : NaniniColors.rust, width: 2) : null,
    );
  }
}

typedef _Fill = ({double hours, String from, String to, bool weekdaysOnly, bool overwrite, List<String> ids});

/// SAME HOURS: the hours, from and to which day, Monday to Friday only,
/// whether over boxes already filled in, and the workers who get them
/// (all ticked at first).
class _SameHoursPage extends StatefulWidget {
  const _SameHoursPage({required this.farm, required this.days, required this.workers, required this.today});
  final RefItem farm;
  final String today;
  final List<String> days;
  final List<RefPerson> workers;
  @override
  State<_SameHoursPage> createState() => _SameHoursPageState();
}

class _SameHoursPageState extends State<_SameHoursPage> {
  final hours = TextEditingController();
  // Up to today at first: the days ahead only when chosen.
  late String from = widget.days.first, to = widget.days.contains(widget.today) ? widget.today : widget.days.last;
  bool weekdaysOnly = true, overwrite = false;
  late final ticked = {for (final p in widget.workers) p.id};

  @override
  void dispose() {
    hours.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const big = TextStyle(fontSize: 19);
    Widget day(String label, String value, ValueChanged<String> set, Key key) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Row(children: [
            SizedBox(width: 70, child: Text(label, style: big)),
            Expanded(
              child: DropdownButton<String>(
                key: key,
                isExpanded: true,
                value: value,
                style: big.copyWith(color: NaniniColors.ink),
                items: [for (final d in widget.days) DropdownMenuItem(value: d, child: Text(_dayLabel(d)))],
                onChanged: (v) => setState(() => set(v!)),
              ),
            ),
          ]),
        );
    Widget tick(Key key, String label, bool value, ValueChanged<bool> set) => CheckboxListTile(
          key: key,
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: value,
          onChanged: (v) => setState(() => set(v ?? false)),
          title: Text(label, style: big),
        );
    final n = ticked.length;
    return StepPage(
      task: _task,
      step: 1,
      steps: 1,
      question: 'Same hours for:',
      onBack: () => Navigator.pop(context),
      nextLabel: 'FILL FOR $n ${n == 1 ? 'WORKER' : 'WORKERS'}',
      nextIcon: Icons.done_all,
      onNext: () {
        final h = parseCalendarHours(hours.text);
        if (h == null || h.isNaN || h <= 0) return showNeed(context, 'Type the hours first (e.g. 8 or 8.5).');
        if (from.compareTo(to) > 0) return showNeed(context, 'The "from" day is after the "to" day.');
        if (ticked.isEmpty) return showNeed(context, 'Tick the workers who get these hours.');
        Navigator.pop<_Fill>(context, (
          hours: h,
          from: from,
          to: to,
          weekdaysOnly: weekdaysOnly,
          overwrite: overwrite,
          ids: [for (final p in widget.workers) if (ticked.contains(p.id)) p.id],
        ));
      },
      child: ListView(children: [
        Row(children: [
          const SizedBox(width: 70, child: Text('Hours:', style: big)),
          SizedBox(
            width: 120,
            child: TextField(
              key: const Key('same_hours'),
              controller: hours,
              autofocus: true,
              textAlign: TextAlign.center,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700),
            ),
          ),
        ]),
        const SizedBox(height: 14),
        day('From:', from, (v) => from = v, const Key('same_from')),
        day('To:', to, (v) => to = v, const Key('same_to')),
        tick(const Key('same_weekdays'), 'Monday to Friday only', weekdaysOnly, (v) => weekdaysOnly = v),
        tick(const Key('same_overwrite'), 'Also over boxes already filled in', overwrite, (v) => overwrite = v),
        const Text('Paid days and days at another farm are skipped. Change any box after filling.', style: TextStyle(fontSize: 16, color: NaniniColors.muted)),
        const SizedBox(height: 14),
        Row(children: [
          Expanded(child: Text('Workers (${widget.farm.name})', style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800))),
          TextButton(key: const Key('same_all'), onPressed: () => setState(() => ticked.addAll(widget.workers.map((p) => p.id))), child: const Text('ALL', style: TextStyle(fontSize: 17))),
          TextButton(key: const Key('same_none'), onPressed: () => setState(ticked.clear), child: const Text('NONE', style: TextStyle(fontSize: 17))),
        ]),
        for (final p in widget.workers)
          tick(Key('same_worker_${p.id}'), p.name, ticked.contains(p.id), (v) => v ? ticked.add(p.id) : ticked.remove(p.id)),
      ]),
    );
  }
}

/// ADD A WORKER: a new employee at the farm, with what Employees > List in
/// the hub has for one. Pops {name, surname, full_names, id_or_passport,
/// income_tax_no, group_id, group_name, payment_method, bank_name,
/// bank_account_no, phone_number}; in the list once the hours are sent.
class _NewEmployeePage extends StatefulWidget {
  const _NewEmployeePage({required this.farm, required this.ref, required this.alsoNew});
  final RefItem farm;
  final RefData ref;

  /// Added already, not sent yet.
  final List<Map<String, dynamic>> alsoNew;
  @override
  State<_NewEmployeePage> createState() => _NewEmployeePageState();
}

class _NewEmployeePageState extends State<_NewEmployeePage> {
  final name = TextEditingController();
  final fullNames = TextEditingController();
  final surname = TextEditingController();
  final idNo = TextEditingController();
  final taxNo = TextEditingController();
  final bank = TextEditingController();
  final account = TextEditingController();
  final phone = TextEditingController();
  String? groupId;
  String? method;

  late final groups = farmUsesWorkGroups(widget.farm.name) ? [for (final g in widget.ref.groups) if (g.farmId == widget.farm.id) g] : const <RefItem>[];

  @override
  void dispose() {
    for (final c in [name, fullNames, surname, idNo, taxNo, bank, account, phone]) {
      c.dispose();
    }
    super.dispose();
  }

  Widget _field(String label, TextEditingController c, Key key, {TextInputType? keyboard}) => Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: TextField(
          key: key,
          controller: c,
          keyboardType: keyboard,
          textCapitalization: keyboard == null ? TextCapitalization.words : TextCapitalization.none,
          style: const TextStyle(fontSize: 20),
          decoration: InputDecoration(labelText: label),
        ),
      );

  void _confirm() {
    final problem = employeeDetailsProblem(name: name.text, idOrPassport: idNo.text, fullNames: fullNames.text, surname: surname.text);
    if (problem != null) return showNeed(context, problem);
    if (method == null) return showNeed(context, 'How are they paid? Bank, ATM or Cash');
    if (method == 'atm' && phone.text.trim().isEmpty) return showNeed(context, 'Paid by ATM: type their phone number');
    final id = idNo.text.replaceAll(' ', '').toUpperCase();
    if (id.isNotEmpty) {
      final same = widget.ref.people.where((p) => (p.idOrPassport ?? '').replaceAll(' ', '').toUpperCase() == id).firstOrNull;
      if (same != null) return showNeed(context, 'That ID / passport number is already ${same.name}\'s.');
      if (widget.alsoNew.any((w) => '${w['id_or_passport'] ?? ''}'.toUpperCase() == id)) return showNeed(context, 'That ID / passport number is already added.');
    }
    String? t(TextEditingController c) => c.text.trim().isEmpty ? null : c.text.trim();
    Navigator.pop(context, <String, dynamic>{
      'name': name.text.trim(),
      'surname': t(surname),
      'full_names': t(fullNames),
      'id_or_passport': id.isEmpty ? null : id,
      'income_tax_no': taxNo.text.replaceAll(' ', '').isEmpty ? null : taxNo.text.replaceAll(' ', ''),
      'group_id': groupId,
      'group_name': groups.where((g) => g.id == groupId).firstOrNull?.name,
      'payment_method': method,
      'bank_name': method == 'bank' ? t(bank) : null,
      'bank_account_no': method == 'bank' ? t(account) : null,
      'phone_number': method == 'atm' ? t(phone) : null,
    });
  }

  @override
  Widget build(BuildContext context) => StepPage(
        task: 'New employee',
        step: 1,
        steps: 1,
        question: 'New employee at ${widget.farm.name}',
        hint: 'As on their ID. They go in Employees > List when the hours are sent.',
        onBack: () => Navigator.of(context).pop(),
        onNext: _confirm,
        nextLabel: 'CONFIRM',
        nextIcon: Icons.check,
        child: ListView(children: [
          _field('Known as *', name, const Key('new_name')),
          _field('Full names (as on ID)', fullNames, const Key('new_full_names')),
          _field('Surname', surname, const Key('new_surname')),
          _field('ID / passport no.', idNo, const Key('new_id'), keyboard: TextInputType.text),
          _field('Income tax no.', taxNo, const Key('new_tax_no'), keyboard: TextInputType.number),
          if (groups.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: DropdownButtonFormField<String?>(
                key: const Key('new_group'),
                initialValue: groupId,
                isExpanded: true,
                style: const TextStyle(fontSize: 20, color: NaniniColors.ink),
                decoration: const InputDecoration(labelText: 'Group'),
                items: [
                  const DropdownMenuItem(value: null, child: Text('No group')),
                  for (final g in groups) DropdownMenuItem(value: g.id, child: Text(g.name, overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) => setState(() => groupId = v),
              ),
            ),
          const Text('Paid by', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            key: const Key('new_paid_by'),
            segments: const [
              ButtonSegment(value: 'bank', label: Text('Bank', style: TextStyle(fontSize: 18))),
              ButtonSegment(value: 'atm', label: Text('ATM', style: TextStyle(fontSize: 18))),
              ButtonSegment(value: 'cash', label: Text('Cash', style: TextStyle(fontSize: 18))),
            ],
            emptySelectionAllowed: true,
            selected: {?method},
            onSelectionChanged: (v) => setState(() => method = v.firstOrNull),
            showSelectedIcon: false,
            style: SegmentedButton.styleFrom(selectedBackgroundColor: NaniniColors.rust, selectedForegroundColor: Colors.white),
          ),
          const SizedBox(height: 12),
          if (method == 'bank') ...[
            _field('Bank', bank, const Key('new_bank')),
            _field('Account no.', account, const Key('new_account'), keyboard: TextInputType.number),
          ],
          if (method == 'atm') _field('Phone number *', phone, const Key('new_phone'), keyboard: TextInputType.phone),
        ]),
      );
}

/// REMOVE EMPLOYEE: the farm's workers; only one whose hours are all paid
/// can be tapped, then the day they left (their last paid day at first)
/// and REMOVE: sent as left, marked so in Employees > List at once. Pops
/// the id of the one removed.
class _RemoveEmployeePage extends StatelessWidget {
  const _RemoveEmployeePage({
    required this.farm,
    required this.today,
    required this.workers,
    required this.paidUpTo,
    required this.unpaidFrom,
  });
  final RefItem farm;
  final String today;
  final List<RefPerson> workers;
  final String? Function(String id) paidUpTo;
  final String? Function(String id) unpaidFrom;

  Future<void> _remove(BuildContext context, RefPerson p) async {
    final paid = paidUpTo(p.id);
    final todayD = parseDateStr(today)!;
    var start = paid ?? toDateStr(todayD.subtract(const Duration(days: 27)));
    final earliest = toDateStr(todayD.subtract(const Duration(days: 60)));
    if (start.compareTo(earliest) < 0) start = earliest;
    final days = [if (paid != null && paid.compareTo(start) < 0) paid, ...calendarDays(start.compareTo(today) > 0 ? today : start, today)];
    var left = paid ?? today;
    if (!days.contains(left)) left = days.last;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: Text('Remove ${p.name}?', style: const TextStyle(fontSize: 22)),
          content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Day they left:', style: TextStyle(fontSize: 18)),
            DropdownButton<String>(
              key: const Key('left_on'),
              isExpanded: true,
              value: left,
              style: const TextStyle(fontSize: 18, color: NaniniColors.ink),
              items: [for (final d in days.reversed) DropdownMenuItem(value: d, child: Text('${_dayLabel(d)}${d == paid ? ' (last paid day)' : ''}'))],
              onChanged: (v) => setState(() => left = v!),
            ),
            const SizedBox(height: 10),
            const Text('Marked as left in Employees > List at once. Their payslips and history stay.', style: TextStyle(fontSize: 16, color: NaniniColors.muted)),
          ]),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('CANCEL', style: TextStyle(fontSize: 18))),
            FilledButton(key: const Key('remove_confirm'), onPressed: () => Navigator.pop(ctx, true), child: const Text('REMOVE', style: TextStyle(fontSize: 18))),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    await context.read<CaptureStore>().add(
      CaptureModule.employee,
      {'action': 'left', 'employee_id': p.id, 'employee_name': p.name, 'farm_id': farm.id, 'farm_name': farm.name, 'left_on': left},
      '${p.name} has left ${farm.name} (${fmtDateDisplay(left)})',
    );
    if (context.mounted) Navigator.pop(context, p.id);
  }

  @override
  Widget build(BuildContext context) => StepPage(
        task: 'Remove employee',
        step: 1,
        steps: 1,
        question: 'Who has left ${farm.name}?',
        hint: 'Only workers with all their hours paid',
        onBack: () => Navigator.pop(context),
        child: workers.isEmpty
            ? const Center(child: Text('No workers on this farm.', style: TextStyle(fontSize: 20, color: NaniniColors.muted)))
            : ListView(children: [
                for (final p in workers)
                  Builder(builder: (context) {
                    final unpaid = unpaidFrom(p.id), paid = paidUpTo(p.id);
                    return Card(
                      key: Key('remove_${p.id}'),
                      color: unpaid == null ? null : NaniniColors.disabledBg,
                      child: ListTile(
                        enabled: unpaid == null,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                        title: Text(p.name, style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, color: unpaid == null ? NaniniColors.ink : NaniniColors.muted)),
                        subtitle: Text(
                          unpaid != null
                              ? 'Hours from ${fmtDateDisplay(unpaid).replaceAll(RegExp(r' \d{4}$'), '')} not paid yet: pay first'
                              : paid != null
                                  ? 'Paid up to ${_dayLabel(paid)}'
                                  : 'No hours to pay',
                          style: TextStyle(fontSize: 16, color: unpaid == null ? NaniniColors.muted : NaniniColors.rustDark),
                        ),
                        onTap: unpaid == null ? () => runOnce('hours_calendar.remove_one', () => _remove(context, p)) : null,
                      ),
                    );
                  }),
              ]),
      );
}
