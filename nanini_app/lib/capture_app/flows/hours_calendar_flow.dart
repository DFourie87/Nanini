import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/formatters.dart';
import '../../core/run_once.dart';
import '../../features/capture/capture_models.dart';
import '../../features/hours/hours_calendar.dart';
import '../../theme/nanini_theme.dart';
import '../capture_store.dart';
import '../capture_widgets.dart';
import '../ref_data.dart';

const _task = 'Hours';
const _weekdays = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

/// The phone's hours calendar of [farmId], from the day after the farm's
/// earliest last pay among its workers (each worker's own, else the farm's
/// last pay run) up to [today]: the hours already in at the farm -- with
/// this phone's hours not yet in the office's -- paid days, and days at
/// another farm. Rows: the farm's workers, anyone else with hours here in
/// the period, and [added].
({HoursCalendar calendar, List<RefPerson> rows}) phoneHoursCalendar({
  required RefData ref,
  required String farmId,
  required String today,
  Iterable<String> added = const [],
  Iterable<CaptureEntry> pending = const [],
}) {
  final own = ref.people.where((p) => p.farmId == farmId).toList();
  final todayD = parseDateStr(today)!;
  // The office sends the last ten weeks of hours: not further back.
  final earliest = toDateStr(todayD.subtract(const Duration(days: 70)));
  final starts = [
    for (final p in own)
      if ((ref.payEnds[p.id] ?? ref.farmPayEnds[farmId]) case final s?) toDateStr(parseDateStr(s)!.add(const Duration(days: 1))),
  ]..sort();
  var from = starts.isEmpty ? toDateStr(todayD.subtract(const Duration(days: 27))) : starts.first;
  if (from.compareTo(earliest) < 0) from = earliest;
  if (from.compareTo(today) > 0) from = today;
  final days = calendarDays(from, today);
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
  final ids = {
    for (final p in own) p.id,
    for (final e in here.entries) if (e.value.abs() > 0.001 && byId.containsKey(e.key.$1)) e.key.$1,
    for (final id in added) if (byId.containsKey(id)) id,
  };
  final rows = [for (final id in ids) byId[id]!]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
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
  final added = <String>[];
  final _boxes = <(String, String), TextEditingController>{};
  int? week;

  String get _today => widget.today ?? todayStr();

  ({HoursCalendar calendar, List<RefPerson> rows}) _grid(CaptureStore store) => phoneHoursCalendar(
        ref: store.ref,
        farmId: widget.farm.id,
        today: _today,
        added: added,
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

  Future<void> _back() async {
    if (changes.isEmpty) return Navigator.of(context).pop();
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Leave without sending?', style: TextStyle(fontSize: 22)),
        content: Text('${changes.length} ${changes.length == 1 ? 'box is' : 'boxes are'} changed and not sent.', style: const TextStyle(fontSize: 18)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('STAY', style: TextStyle(fontSize: 18))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('LEAVE', style: TextStyle(fontSize: 18))),
        ],
      ),
    );
    if (leave == true && mounted) Navigator.of(context).pop();
  }

  Future<void> _sameForAll(HoursCalendar cal, List<RefPerson> rows) async {
    final r = await Navigator.of(context).push<_Fill>(MaterialPageRoute(builder: (_) => _SameHoursPage(days: cal.days, workers: rows.length)));
    if (r == null || !mounted) return;
    final next = fillSameHours(
      calendar: cal,
      employeeIds: rows.map((p) => p.id),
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

  Future<void> _addWorker(RefData ref, List<RefPerson> rows) async {
    final on = {for (final p in rows) p.id};
    final p = await Navigator.of(context).push<RefPerson>(MaterialPageRoute(
      builder: (ctx) => StepPage(
        task: _task,
        step: 1,
        steps: 1,
        question: 'Who else worked at ${widget.farm.name}?',
        onBack: () => Navigator.pop(ctx),
        child: PersonPicker(farmId: widget.farm.id, people: ref.people.where((p) => !on.contains(p.id)).toList(), onPick: (p) => Navigator.pop(ctx, p)),
      ),
    ));
    if (p != null && mounted) setState(() => added.add(p.id));
  }

  Future<void> _send(CaptureStore store, List<RefPerson> rows) async {
    if (bad.isNotEmpty) return showNeed(context, 'Some boxes are not hours (in red): type a number like 8 or 8.5, or leave it empty.');
    final names = {for (final p in store.ref.people) p.id: p.name};
    final lines = [
      for (final e in changes.entries.toList()..sort((a, b) => a.key.$2.compareTo(b.key.$2)))
        {'employee_id': e.key.$1, 'employee_name': names[e.key.$1] ?? '', 'date': e.key.$2, 'hours': e.value},
    ];
    final people = {for (final l in lines) l['employee_id']}.length;
    await store.add(
      CaptureModule.timesheet,
      {
        'kind': 'calendar',
        'checked': {'farm_id': widget.farm.id, 'farm_name': widget.farm.name, 'new_workers': const [], 'lines': lines},
      },
      'Hours calendar ${widget.farm.name}: ${lines.length} ${lines.length == 1 ? 'day' : 'days'}, $people ${people == 1 ? 'worker' : 'workers'}',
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
    final w = (week ?? weeks.length - 1).clamp(0, weeks.isEmpty ? 0 : weeks.length - 1);
    final n = changes.length;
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
                if (!typing) ...[
                const SizedBox(height: 6),
                SizedBox(
                  height: 54,
                  child: OutlinedButton(
                    key: const Key('same_for_all'),
                    onPressed: () => runOnce('hours_calendar.fill', () => _sameForAll(cal, g.rows)),
                    child: const Text('SAME HOURS FOR ALL', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                  ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  height: 54,
                  child: OutlinedButton.icon(
                    key: const Key('add_a_worker'),
                    onPressed: () => runOnce('hours_calendar.add', () => _addWorker(store.ref, g.rows)),
                    icon: const Icon(Icons.person_add_alt, size: 26),
                    label: const Text('ADD A WORKER', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w800)),
                  ),
                ),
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
                              child: Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: const TextStyle(fontSize: 15, height: 1.1)),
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

typedef _Fill = ({double hours, String from, String to, bool weekdaysOnly, bool overwrite});

/// SAME HOURS FOR ALL: the hours, from and to which day, Monday to Friday
/// only, and whether over boxes already filled in.
class _SameHoursPage extends StatefulWidget {
  const _SameHoursPage({required this.days, required this.workers});
  final List<String> days;
  final int workers;
  @override
  State<_SameHoursPage> createState() => _SameHoursPageState();
}

class _SameHoursPageState extends State<_SameHoursPage> {
  final hours = TextEditingController();
  late String from = widget.days.first, to = widget.days.last;
  bool weekdaysOnly = true, overwrite = false;

  @override
  void dispose() {
    hours.dispose();
    super.dispose();
  }

  String _label(String d) => '${const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][parseDateStr(d)!.weekday - 1]} ${fmtDateDisplay(d)}';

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
                items: [for (final d in widget.days) DropdownMenuItem(value: d, child: Text(_label(d)))],
                onChanged: (v) => setState(() => set(v!)),
              ),
            ),
          ]),
        );
    return StepPage(
      task: _task,
      step: 1,
      steps: 1,
      question: 'Same hours for all workers:',
      onBack: () => Navigator.pop(context),
      nextLabel: 'FILL FOR ALL ${widget.workers}',
      nextIcon: Icons.done_all,
      onNext: () {
        final h = parseCalendarHours(hours.text);
        if (h == null || h.isNaN || h <= 0) return showNeed(context, 'Type the hours first (e.g. 8 or 8.5).');
        if (from.compareTo(to) > 0) return showNeed(context, 'The "from" day is after the "to" day.');
        Navigator.pop<_Fill>(context, (hours: h, from: from, to: to, weekdaysOnly: weekdaysOnly, overwrite: overwrite));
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
        CheckboxListTile(
          key: const Key('same_weekdays'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: weekdaysOnly,
          onChanged: (v) => setState(() => weekdaysOnly = v ?? true),
          title: const Text('Monday to Friday only', style: big),
        ),
        CheckboxListTile(
          key: const Key('same_overwrite'),
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: overwrite,
          onChanged: (v) => setState(() => overwrite = v ?? false),
          title: const Text('Also over boxes already filled in', style: big),
        ),
        const Text('Paid days and days at another farm are skipped. Change any box after filling.', style: TextStyle(fontSize: 16, color: NaniniColors.muted)),
      ]),
    );
  }
}
