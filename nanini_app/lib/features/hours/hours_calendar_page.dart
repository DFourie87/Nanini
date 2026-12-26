import 'package:flutter/material.dart';

import '../../core/formatters.dart';
import '../../core/run_once.dart';
import '../../core/widgets/confirm_dialog.dart';
import '../../core/widgets/dialog_error.dart';
import '../../core/widgets/nanini_app_bar.dart';
import '../../core/widgets/toast.dart';
import '../../theme/nanini_theme.dart';
import '../employees/employees_models.dart';
import 'hours_calendar.dart';
import 'hours_data.dart';
import 'pay_widgets.dart';

const _nameW = 120.0;
const _dayW = 46.0;
const _totalW = 64.0;
const _rowH = 34.0;
const _weekdays = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];

/// Employees > Summary > Type hours: [farm]'s hours calendar for the pay
/// period up to [payUpTo] -- a row per worker, a box per day to type the
/// hours in. The boxes show the hours already in; a changed box replaces
/// that day's hours at the farm when saved. Paid days and days at another
/// farm are locked.
class HoursCalendarPage extends StatefulWidget {
  const HoursCalendarPage({super.key, required this.data, required this.farm, required this.payUpTo});
  final HoursData data;
  final Farm farm;
  final DateTime payUpTo;

  @override
  State<HoursCalendarPage> createState() => _HoursCalendarPageState();
}

class _HoursCalendarPageState extends State<HoursCalendarPage> {
  /// (employee id, day) -> the hours typed (0: none), not saved yet.
  final changes = <(String, String), double>{};

  /// Boxes that can't be read as hours.
  final bad = <(String, String)>{};
  final added = <String>[];
  final _boxes = <(String, String), TextEditingController>{};
  final _fillHours = TextEditingController();
  String? _fillFrom, _fillTo;
  bool _weekdaysOnly = true;
  bool _overwrite = false;
  bool _saving = false;
  late ({HoursCalendar calendar, List<Employee> rows}) _grid;

  @override
  void initState() {
    super.initState();
    _grid = _build();
    widget.data.addListener(_reload);
  }

  @override
  void dispose() {
    widget.data.removeListener(_reload);
    for (final c in _boxes.values) {
      c.dispose();
    }
    _fillHours.dispose();
    super.dispose();
  }

  ({HoursCalendar calendar, List<Employee> rows}) _build() => hubHoursCalendar(
        farmId: widget.farm.id,
        payUpTo: toDateStr(widget.payUpTo),
        employees: widget.data.employees ?? const [],
        entries: widget.data.entries ?? const [],
        payslips: widget.data.payslips ?? const [],
        farmNames: {for (final f in widget.data.farms) f.id: farmShort(f)},
        added: added,
      );

  /// The hours came in afresh (saved here, or from the phones): the boxes
  /// not being changed show them.
  void _reload() {
    if (!mounted) return;
    setState(() {
      _grid = _build();
      for (final e in _boxes.entries) {
        if (changes.containsKey(e.key) || bad.contains(e.key)) continue;
        final t = fmtCalendarHours(_grid.calendar.hoursAt(e.key.$1, e.key.$2));
        if (e.value.text != t) e.value.text = t;
      }
    });
  }

  TextEditingController _box(String id, String day) =>
      _boxes.putIfAbsent((id, day), () => TextEditingController(text: fmtCalendarHours(changes[(id, day)] ?? _grid.calendar.hoursAt(id, day))));

  void _typed(String id, String day, String text) {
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
      if (((_grid.calendar.hoursAt(id, day) ?? 0) - h).abs() < 0.001) {
        changes.remove(k);
      } else {
        changes[k] = h;
      }
    });
  }

  void _fill() {
    final h = parseCalendarHours(_fillHours.text);
    final days = _grid.calendar.days;
    final from = _fillFrom ?? days.first, to = _fillTo ?? days.last;
    if (h == null || h.isNaN || h <= 0) return showToast(context, 'Type the hours for all first (e.g. 8½).', isError: true);
    if (from.compareTo(to) > 0) return showToast(context, 'The "from" day is after the "to" day.', isError: true);
    final next = fillSameHours(
      calendar: _grid.calendar,
      employeeIds: _grid.rows.map((e) => e.id),
      changes: changes,
      hours: h,
      from: from,
      to: to,
      weekdaysOnly: _weekdaysOnly,
      overwrite: _overwrite,
    );
    setState(() {
      for (final k in {...changes.keys, ...next.keys}) {
        bad.remove(k);
        _box(k.$1, k.$2).text = fmtCalendarHours(next[k] ?? _grid.calendar.hoursAt(k.$1, k.$2));
      }
      changes
        ..clear()
        ..addAll(next);
    });
  }

  Future<void> _save() async {
    if (bad.isNotEmpty) return showProblem(context, 'Some boxes are not hours (in red): type a number like 8 or 8½, or leave it empty.');
    final data = widget.data;
    final byId = {for (final e in data.employees ?? const <Employee>[]) e.id: e};
    final entries = data.entries ?? const [];
    final todo = Map.of(changes);
    setState(() => _saving = true);
    final ok = await trySave(context, () async {
      final settings = await data.repo.fetchSettings();
      for (final e in todo.entries) {
        final (id, day) = e.key;
        final emp = byId[id];
        if (emp == null || _grid.calendar.locked(id, day)) continue;
        // Clocked with a work group that day: it stays the group's.
        final group = entries
            .where((h) => h.employeeId == id && h.date == day && (h.farmId ?? emp.farmId) == widget.farm.id && (h.groupName ?? '').trim().isNotEmpty)
            .map((h) => h.groupName!)
            .firstOrNull;
        await data.repo.replaceFarmDay(
          employeeId: id,
          date: day,
          farmId: widget.farm.id,
          ownFarm: emp.farmId == widget.farm.id,
          hours: e.value,
          rate: emp.ratePerHour ?? 0,
          settings: settings,
          groupName: group,
        );
        changes.remove(e.key);
      }
    });
    if (!mounted) return;
    setState(() => _saving = false);
    if (ok) showToast(context, '${todo.length} ${todo.length == 1 ? 'box' : 'boxes'} saved.');
  }

  @override
  Widget build(BuildContext context) {
    final cal = _grid.calendar;
    final rows = _grid.rows;
    final days = cal.days;
    final title = 'Type hours -- ${farmShort(widget.farm)}';
    if (days.isEmpty) {
      return Scaffold(appBar: NaniniAppBar(title: title), body: const Center(child: Text('No days to show: the pay up to date is before the last pay.')));
    }
    final n = changes.length;
    return PopScope(
      canPop: n == 0,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        final leave = await confirmDialog(context,
            title: 'Leave without saving?', message: '$n ${n == 1 ? 'box is' : 'boxes are'} changed and not saved.', confirmLabel: 'Leave', danger: true);
        if (leave && context.mounted) Navigator.of(context).pop();
      },
      child: Scaffold(
        appBar: NaniniAppBar(title: title),
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
              child: Text(
                'Pay period: ${fmtDateDisplay(days.first)} to ${fmtDateDisplay(days.last)} · type the hours in a box · empty = not worked · '
                'locked: paid days, and days at another farm',
                style: const TextStyle(color: NaniniColors.muted),
              ),
            ),
            _fillBar(days),
            Expanded(
              child: Scrollbar(
                thumbVisibility: true,
                notificationPredicate: (n) => n.depth == 0,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SizedBox(
                    width: _nameW * 2 + _dayW * days.length + _totalW + 26,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Column(
                        children: [
                          _header(days),
                          Expanded(
                            child: ListView.builder(
                              key: const Key('hours_calendar_rows'),
                              itemCount: rows.length + 1,
                              itemBuilder: (_, i) => i < rows.length ? _row(rows[i], cal) : _addRow(rows),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        bad.isNotEmpty ? '${bad.length} ${bad.length == 1 ? 'box is' : 'boxes are'} not hours (in red).' : 'Changed boxes have a red line until saved.',
                        style: TextStyle(color: bad.isNotEmpty ? NaniniColors.red : NaniniColors.muted),
                      ),
                    ),
                    FilledButton.icon(
                      key: const Key('hours_calendar_save'),
                      onPressed: n == 0 || _saving ? null : () => runOnce('hours_calendar.save', _save),
                      icon: const Icon(Icons.save_outlined),
                      label: Text(n == 0 ? 'Nothing changed' : 'Save $n ${n == 1 ? 'change' : 'changes'}'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fillBar(List<String> days) {
    DropdownMenuItem<String> item(String d) => DropdownMenuItem(value: d, child: Text(_dayLabel(d)));
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Wrap(
          spacing: 12,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('Same hours for all:', style: TextStyle(fontWeight: FontWeight.w700)),
            SizedBox(
              width: 80,
              child: TextField(
                key: const Key('fill_hours'),
                controller: _fillHours,
                textAlign: TextAlign.center,
                decoration: const InputDecoration(isDense: true, hintText: '8½'),
              ),
            ),
            const Text('hours from'),
            DropdownButton<String>(key: const Key('fill_from'), value: _fillFrom ?? days.first, items: [for (final d in days) item(d)], onChanged: (v) => setState(() => _fillFrom = v)),
            const Text('to'),
            DropdownButton<String>(key: const Key('fill_to'), value: _fillTo ?? days.last, items: [for (final d in days) item(d)], onChanged: (v) => setState(() => _fillTo = v)),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Checkbox(key: const Key('fill_weekdays'), value: _weekdaysOnly, onChanged: (v) => setState(() => _weekdaysOnly = v ?? true)),
              const Text('Monday to Friday only'),
            ]),
            Row(mainAxisSize: MainAxisSize.min, children: [
              Checkbox(key: const Key('fill_overwrite'), value: _overwrite, onChanged: (v) => setState(() => _overwrite = v ?? false)),
              const Text('Also over boxes already filled in'),
            ]),
            FilledButton(key: const Key('fill_all'), onPressed: _fill, child: const Text('Fill for all workers')),
          ],
        ),
      ),
    );
  }

  static String _dayLabel(String d) {
    final x = parseDateStr(d)!;
    return '${_weekdays[x.weekday - 1]} ${fmtDateDisplay(d)}';
  }

  Widget _cell(double width, Widget child, {Color? color, BoxBorder? border}) => Container(
        width: width,
        height: _rowH,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: color,
          border: border ?? const Border(right: BorderSide(color: NaniniColors.line), bottom: BorderSide(color: NaniniColors.line)),
        ),
        child: child,
      );

  static Color _weekend() => NaniniColors.disabledBg.withValues(alpha: 0.6);

  Widget _header(List<String> days) {
    const head = TextStyle(fontWeight: FontWeight.w700);
    return Container(
      decoration: const BoxDecoration(border: Border(top: BorderSide(color: NaniniColors.line), left: BorderSide(color: NaniniColors.line))),
      child: Row(children: [
        _cell(_nameW, const Align(alignment: Alignment.centerLeft, child: Padding(padding: EdgeInsets.only(left: 6), child: Text('Surname', style: head)))),
        _cell(_nameW, const Align(alignment: Alignment.centerLeft, child: Padding(padding: EdgeInsets.only(left: 6), child: Text('Name', style: head)))),
        for (final d in days)
          Container(
            width: _dayW,
            height: 44,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: isWeekendDay(d) ? _weekend() : null,
              border: const Border(right: BorderSide(color: NaniniColors.line), bottom: BorderSide(color: NaniniColors.line)),
            ),
            child: Text(
              '${parseDateStr(d)!.day}${parseDateStr(d)!.day == 1 || d == days.first ? '\n${fmtDateDisplay(d).split(' ')[1]}' : ''}\n${_weekdays[parseDateStr(d)!.weekday - 1]}',
              textAlign: TextAlign.center,
              style: const TextStyle(color: NaniniColors.rustDark, fontSize: 11, height: 1.1),
            ),
          ),
        _cell(_totalW, const Text('Total', style: head)),
      ]),
    );
  }

  Widget _row(Employee e, HoursCalendar cal) {
    double total = 0;
    final cells = <Widget>[];
    for (final d in cal.days) {
      final k = (e.id, d);
      final weekend = isWeekendDay(d) ? _weekend() : null;
      final other = cal.otherFarm(e.id, d);
      if (cal.paid(e.id, d)) {
        final h = cal.hoursAt(e.id, d);
        total += h ?? 0;
        cells.add(_cell(
          _dayW,
          Tooltip(message: 'Paid: can not be changed', child: Text('🔒${fmtCalendarHours(h)}', style: const TextStyle(fontSize: 11, color: NaniniColors.muted))),
          color: NaniniColors.disabledBg,
        ));
        continue;
      }
      if (other != null) {
        cells.add(_cell(
          _dayW,
          Tooltip(
            message: 'At ${other.$1} that day (${fmtCalendarHours(other.$2)} h): one farm a day',
            child: Text('${other.$1.substring(0, other.$1.length < 2 ? other.$1.length : 2)} ${fmtCalendarHours(other.$2)}',
                style: const TextStyle(fontSize: 11, color: NaniniColors.amber, fontWeight: FontWeight.w600)),
          ),
          color: NaniniColors.amber.withValues(alpha: 0.1),
        ));
        continue;
      }
      final changed = changes.containsKey(k);
      final isBad = bad.contains(k);
      total += changes[k] ?? cal.hoursAt(e.id, d) ?? 0;
      cells.add(_cell(
        _dayW,
        TextField(
          key: Key('box_${e.id}_$d'),
          controller: _box(e.id, d),
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: isBad ? NaniniColors.red : null, fontWeight: isBad ? FontWeight.w700 : null),
          decoration: const InputDecoration.collapsed(hintText: ''),
          onChanged: (t) => _typed(e.id, d, t),
        ),
        color: changed || isBad ? NaniniColors.rust.withValues(alpha: 0.05) : weekend,
        border: changed || isBad ? Border.all(color: isBad ? NaniniColors.red : NaniniColors.rust, width: 2) : null,
      ));
    }
    Widget name(String t) => _cell(_nameW, Align(alignment: Alignment.centerLeft, child: Padding(padding: const EdgeInsets.only(left: 6), child: Text(t, overflow: TextOverflow.ellipsis))));
    return Container(
      decoration: const BoxDecoration(border: Border(left: BorderSide(color: NaniniColors.line))),
      child: Row(children: [
        name(calendarSurname(e)),
        name(e.firstName.trim()),
        ...cells,
        _cell(_totalW, Text(fmtCalendarHours(total).isEmpty ? '0' : fmtCalendarHours(total), key: Key('total_${e.id}'), style: const TextStyle(fontWeight: FontWeight.w700))),
      ]),
    );
  }

  /// The last row: type a name and pick the employee -- another farm's
  /// worker too -- to type their hours here.
  Widget _addRow(List<Employee> rows) {
    final on = {for (final e in rows) e.id};
    final farms = {for (final f in widget.data.farms) f.id: farmShort(f)};
    String label(Employee e) => [
          if (calendarSurname(e).isNotEmpty) calendarSurname(e),
          e.firstName.trim(),
          if (e.farmId != widget.farm.id && farms[e.farmId] != null) '(${farms[e.farmId]})',
        ].join(' ');
    final choices = [for (final e in widget.data.employees ?? const <Employee>[]) if (e.onPayroll && !e.isMember && !on.contains(e.id) && e.leftOn == null) e];
    return Padding(
      padding: const EdgeInsets.only(top: 6, bottom: 80),
      child: Align(
        alignment: Alignment.centerLeft,
        child: SizedBox(
          width: _nameW * 2 + 40,
          child: Autocomplete<Employee>(
            key: ValueKey('add_worker_${added.length}'),
            displayStringForOption: label,
            optionsBuilder: (v) {
              final q = v.text.trim().toLowerCase();
              if (q.isEmpty) return const [];
              return choices.where((e) => label(e).toLowerCase().contains(q)).take(12);
            },
            onSelected: (e) => setState(() {
              added.add(e.id);
              _grid = _build();
            }),
            fieldViewBuilder: (context, ctl, focus, onSubmit) => TextField(
              key: const Key('add_worker'),
              controller: ctl,
              focusNode: focus,
              decoration: const InputDecoration(isDense: true, labelText: 'Add a worker: type a name', prefixIcon: Icon(Icons.person_add_alt)),
            ),
          ),
        ),
      ),
    );
  }
}
