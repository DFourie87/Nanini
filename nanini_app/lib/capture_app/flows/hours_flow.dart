import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import '../../features/capture/capture_models.dart';
import '../../features/employees/employees_models.dart';
import '../../theme/nanini_theme.dart';
import '../capture_store.dart';
import '../capture_widgets.dart';
import '../ref_data.dart';
import 'hours_calendar_flow.dart';
import 'pickers_flow.dart';
import 'work_groups_flow.dart';
import '../../core/run_once.dart';

/// CAPTURE HOURS (a work group, or everyone at the farm) or FIX HOURS
/// (the right hours for a worker on a day, replacing what's captured).
enum _Mode { group, fix }

enum _S { mode, farm, group, day, amount, absent, person, check }

/// Hours on the phone: CAPTURE HOURS for a day (a work group -- e.g. the
/// potato packhouse or field -- or everyone at a farm without groups: all
/// ticked, NONE to tick only some), FIX HOURS to put the right hours for a
/// worker's day in place of what's there (0 takes them off), or HOURS
/// CALENDAR. Rates are never typed on the phone; the hours go straight in.
class HoursFlow extends StatefulWidget {
  const HoursFlow({super.key});
  @override
  State<HoursFlow> createState() => _HoursFlowState();
}

class _HoursFlowState extends State<HoursFlow> {
  _Mode? mode;
  RefItem? farm;
  RefItem? group;
  DateTime? day;
  String amount = '';
  final absent = <String>{};

  /// People from another group or farm who worked with the group today.
  final extra = <String>{};

  /// Group members who worked a different number of hours than the group.
  final otherHours = <String, double>{};

  /// Group members who worked on another farm today: clocked there, not here.
  final movedTo = <String, RefItem>{};

  /// Not clocked with the group: absent, or at another farm.
  bool _out(String id) => absent.contains(id) || movedTo.containsKey(id);

  /// The hours already captured for [id] on the day (any farm), or null.
  double? _captured(String id) => context.read<CaptureStore>().clockedHours(id, dayStr(day ?? DateTime.now()));

  /// [id]'s hours in this capture: their own (tapped), else the hours for
  /// all at the top, else what's already captured that day (0: none).
  double _hoursOf(String id) {
    final h = hmValue(amount) ?? 0;
    return otherHours[id] ?? (h != 0 ? h : _captured(id) ?? 0);
  }

  /// [id] keeps the hours already captured: nothing to send for them.
  bool _unchanged(String id) {
    final c = _captured(id);
    return c != null && (_hoursOf(id) - c).abs() < 0.001;
  }

  /// Those whose hours go in now: at work here, with new or changed hours.
  /// Hours aren't needed for everyone -- without any they're left out, and
  /// those keeping what's captured are left as they are.
  List<RefPerson> _clocked(RefData ref) =>
      _members(ref).where((m) => !_out(m.id) && _hoursOf(m.id) != 0 && !_unchanged(m.id)).toList();

  /// FIX HOURS: people done so far (the right hours for the day), and the one
  /// being typed now.
  final lines = <(RefPerson, double)>[];

  /// Workers who already had hours that day, whose hours are to be changed
  /// to these (the office replaces theirs for that day).
  final replace = <String>{};
  RefPerson? current;
  int i = 0;

  /// The farm first, then group or person by person. A group picks its
  /// work (the group -- only on a farm that has groups; otherwise everyone at
  /// the farm), the day, then one screen: the hours at the top, everyone
  /// ticked below.
  List<_S> get steps => switch (mode) {
        _Mode.group => [_S.farm, _S.mode, if (_farmHasGroups) _S.group, _S.day, _S.absent, _S.check],
        _Mode.fix => const [_S.farm, _S.mode, _S.day, _S.person, _S.amount, _S.check],
        null => const [_S.farm, _S.mode],
      };

  /// Doornbult and Haaskraal have no work groups: Group clocks everyone at
  /// the farm. Other farms choose a group (or make one with WORK GROUPS).
  bool get _farmHasGroups => farmUsesWorkGroups(farm?.name);

  /// What's being clocked: the group, or the whole farm (no groups there).
  String get _groupLabel => group?.name ?? 'Everyone at ${farm?.name ?? 'the farm'}';

  void go(_S s) => setState(() => i = steps.indexOf(s));
  void next() => setState(() => i = (i + 1).clamp(0, steps.length - 1));
  void back() {
    if (i == 0) return Navigator.of(context).pop();
    // Going back from the amount of a second/third person returns to the list.
    if (steps[i] == _S.person && lines.isNotEmpty) return go(_S.check);
    // From the person-by-person list, BACK goes to the day (the list is kept).
    if (steps[i] == _S.check && mode != _Mode.group) return go(_S.day);
    setState(() => i--);
  }

  void _need(String msg) => showNeed(context, msg);

  static const _task = 'Hours';

  /// The farm the work was done on today -- saved with the hours. Workers
  /// move between farms, so anyone can be put on any farm's hours; they're
  /// still paid at their own farm.
  List<RefItem> _farms(RefData ref) => ref.farms;

  List<RefPerson> _people(RefData ref) => ref.people;

  List<RefPerson> _members(RefData ref) {
    final store = context.read<CaptureStore>();
    return ref.people
        .where((p) => (group == null ? p.farmId == farm?.id : store.groupOf(p) == group!.id) || extra.contains(p.id))
        .toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }

  @override
  Widget build(BuildContext context) {
    final ref = context.watch<CaptureStore>().ref;
    final s = steps[i];
    StepPage page(String q, Widget child, {VoidCallback? onNext, String? hint, String nextLabel = 'NEXT', IconData nextIcon = Icons.arrow_forward}) =>
        StepPage(task: _task, step: i + 1, steps: steps.length, question: q, hint: hint, onBack: back, onNext: onNext, nextLabel: nextLabel, nextIcon: nextIcon, child: child);

    switch (s) {
      case _S.mode:
        return page(
          'Hours:',
          ListView(children: [
            BigChoice(
              emoji: '👥',
              label: 'CAPTURE HOURS',
              sub: _farmHasGroups ? 'A work group (packhouse, field, ...)' : 'Everyone at ${farm?.name ?? 'the farm'}',
              selected: mode == _Mode.group,
              onTap: () {
                setState(() {
                  mode = _Mode.group;
                  if (!_farmHasGroups) group = null;
                });
                next();
              },
            ),
            const SizedBox(height: 12),
            // The farm's pay period as a calendar: type each worker's hours per day.
            BigChoice(
              emoji: '🗓️',
              label: 'HOURS CALENDAR',
              sub: farm == null ? null : "Type each day's hours for ${farm!.name}'s pay period",
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => HoursCalendarFlow(farm: farm!))),
            ),
            // A new employee, or one who left: sent to the office at once.
            if (farm != null) ...[
              const SizedBox(height: 12),
              Row(children: [
                Expanded(
                  child: SizedBox(
                    height: 58,
                    child: OutlinedButton.icon(
                      key: const Key('hours_add_employee'),
                      style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6)),
                      onPressed: () => runOnce('hours.add_employee', () => addEmployeeFromHours(context, farm!)),
                      icon: const Icon(Icons.person_add_alt, size: 22),
                      label: const FittedBox(child: Text('ADD EMPLOYEE', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: SizedBox(
                    height: 58,
                    child: OutlinedButton.icon(
                      key: const Key('hours_remove_employee'),
                      style: OutlinedButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 6)),
                      onPressed: () => runOnce('hours.remove_employee', () => removeEmployeeFromHours(context, farm!)),
                      icon: const Icon(Icons.person_remove_alt_1_outlined, size: 22),
                      label: const FittedBox(child: Text('REMOVE EMPLOYEE', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w800))),
                    ),
                  ),
                ),
              ]),
            ],
            // Picking paid per kg: who has which tag (the scale weighs the tag's chip).
            if (farm != null && farmPicks(farm!.name)) ...[
              const SizedBox(height: 12),
              BigChoice(
                key: const Key('hours_pickers'),
                emoji: '🏷️',
                label: 'PICKERS',
                sub: 'Tags for picking per kg',
                onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => PickersFlow(farm: farm!))),
              ),
            ],
          ]),
        );
      case _S.farm:
        final farms = _farms(ref);
        return page(
          'Which farm did you work on?',
          farms.isEmpty
              ? const EmptyListNote()
              : ListView(children: [
                  for (final f in farms)
                    BigChoice(icon: Icons.landscape, label: f.name, selected: farm?.id == f.id, onTap: () {
                      setState(() {
                        if (farm?.id != f.id) group = null;
                        farm = f;
                      });
                      next();
                    }),
                ]),
        );
      case _S.group:
        final store = context.read<CaptureStore>();
        final groups = store.groupsFor(farm?.id);
        return page(
          'What work did you do?',
          ListView(children: [
                  for (final g in groups)
                    BigChoice(
                      icon: Icons.groups,
                      label: g.name,
                      sub: '${ref.people.where((p) => store.groupOf(p) == g.id).length} people',
                      selected: group?.id == g.id,
                      onTap: () {
                        setState(() {
                          if (group?.id != g.id) {
                            absent.clear();
                            otherHours.clear();
                            extra.clear();
                          }
                          group = g;
                        });
                        next();
                      },
                    ),
                  // No groups made yet: clock everyone at the farm.
                  if (groups.isEmpty)
                    BigChoice(
                      icon: Icons.landscape,
                      label: 'Everyone at ${farm?.name ?? 'the farm'}',
                      onTap: () {
                        setState(() => group = null);
                        next();
                      },
                    ),
                  const SizedBox(height: 16),
                  // Put this farm's workers in the groups used to clock a whole group.
                  SizedBox(
                    height: 64,
                    child: OutlinedButton.icon(
                      onPressed: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => WorkGroupsFlow(farm: farm))),
                      icon: const Icon(Icons.groups, size: 30),
                      label: const Text('WORK GROUPS', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ]),
        );
      case _S.day:
        return page('Which day?', DayChoice(selected: day, daysAhead: 60, onPick: (d) {
          setState(() => day = d);
          next();
        }));
      case _S.person:
        // FIX HOURS: the hours typed next replace whatever is there that day.
        Future<void> pick(RefPerson p) async {
          setState(() {
            replace.add(p.id);
            current = p;
            amount = '';
          });
          next();
        }
        // Sent here from another farm's group today: tap to clock them.
        final sent = context
            .read<CaptureStore>()
            .sentToFarm(farm?.id, dayStr(day ?? DateTime.now()))
            .where((s) => !lines.any((l) => l.$1.id == s.employeeId))
            .map((s) => (s, ref.people.where((p) => p.id == s.employeeId).firstOrNull))
            .where((x) => x.$2 != null)
            .toList();
        return page(
          'Whose hours?',
          Column(children: [
            for (final (s, p) in sent)
              BigChoice(
                icon: Icons.swap_horiz,
                color: NaniniColors.amber,
                label: p!.name,
                sub: 'Sent here from ${s.fromFarm} -- clock here',
                onTap: () => runOnce('hours_flow.1', () => pick(p)),
              ),
            Expanded(
              child: PersonPicker(
                farmId: farm?.id,
                people: _people(ref).where((p) => !lines.any((l) => l.$1.id == p.id)).toList(),
                onPick: pick,
              ),
            ),
          ]),
        );
      case _S.amount:
        // FIX HOURS: the right hours for that day (0: none -- takes them off).
        final had = current == null ? null : context.read<CaptureStore>().clockedHours(current!.id, dayStr(day ?? DateTime.now()));
        return page(
          '${current?.name}: right hours for ${_dayLabel(day).toLowerCase()}?',
          NumberPad(value: amount, hm: true, onChanged: (v) => setState(() => amount = v)),
          hint: had == null
              ? 'Nothing captured for that day yet'
              : switch (current == null ? null : _otherFarm(current!)) {
                  final other? => 'Captured now: ${fmtHm(had)} at $other. These go in at ${farm?.name} instead (0 = none).',
                  null => 'Captured now: ${fmtHm(had)}. Type the right hours (0 = none).',
                },
          onNext: () {
            final v = hmValue(amount);
            if (v == null || (v == 0 && amount.trim().isEmpty)) return _need('Type the hours (0 for none)');
            if (v < 0) return _need('Type the hours');
            if (v == 0 && had == null) return _need('Nothing captured that day -- nothing to take off');
            if (v > 24) return _need('More than 24 hours? Check the number');
            if (mode != _Mode.group && current != null) {
              setState(() {
                lines.add((current!, v));
                current = null;
              });
            }
            next();
          },
        );
      case _S.absent:
        final members = _members(ref);
        final h = hmValue(amount) ?? 0;
        final allOwn = _allOwnHours(members);
        // "9h00min captured (at Limpopodraai)": what's in for them that day already.
        String? captured(RefPerson m) {
          final had = _captured(m.id);
          if (had == null) return null;
          final other = _otherFarm(m);
          return '${fmtHm(had)} captured${other == null ? '' : ' at $other'}';
        }
        return page(
          'Who worked?',
          ListView(children: [
                  // The hours at the top, for everyone ticked below.
                  Card(
                    margin: const EdgeInsets.only(bottom: 10),
                    child: InkWell(
                      onTap: () => runOnce('hours_flow.2', () async {
                        final v = await Navigator.of(context).push<double>(MaterialPageRoute(
                          builder: (_) => _OtherHoursPage(
                              name: _groupLabel, question: 'How many hours did ${_groupLabel == group?.name ? 'the group' : 'they'} work?'),
                        ));
                        if (v != null && mounted) setState(() => amount = hmString(v));
                      }),
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(children: [
                          const Icon(Icons.schedule, size: 34, color: NaniniColors.rust),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              h > 0
                                  ? '${fmtHm(h)} each'
                                  : h < 0
                                      ? 'TAKE OFF ${fmtHm(-h)} each'
                                      : allOwn
                                          ? 'Everyone has their own hours'
                                          : 'TAP TO ENTER HOURS FOR ALL',
                              style: TextStyle(fontSize: 22, fontWeight: FontWeight.w800, color: h < 0 ? NaniniColors.red : (h > 0 || allOwn ? NaniniColors.ink : NaniniColors.rust)),
                            ),
                          ),
                          const Icon(Icons.edit, color: NaniniColors.rust),
                        ]),
                      ),
                    ),
                  ),
                  // Nobody put in this group yet (e.g. new workers): add the
                  // farm's people, or anyone, here.
                  if (members.isEmpty) ...[
                    Text('Nobody is in ${group?.name ?? 'this group'} yet. Add the people who worked:',
                        style: const TextStyle(fontSize: 18, color: NaniniColors.muted)),
                    const SizedBox(height: 8),
                    if (ref.people.any((p) => p.farmId == farm?.id))
                      SizedBox(
                        height: 64,
                        child: FilledButton.icon(
                          onPressed: () => setState(() => extra.addAll(ref.people.where((p) => p.farmId == farm?.id).map((p) => p.id))),
                          icon: const Icon(Icons.groups, size: 30),
                          label: Text('EVERYONE FROM ${(farm?.name ?? '').toUpperCase()}',
                              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                        ),
                      ),
                    const SizedBox(height: 8),
                  ],
                  ..._sentHere(ref, members),
                  // Only some worked: NONE unticks everyone, then tap who worked.
                  if (members.length > 1)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 6),
                      child: Row(children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => setState(() => absent.clear()),
                            child: const Text('ALL', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: OutlinedButton(
                            onPressed: () => setState(() {
                              absent.addAll(members.where((m) => !movedTo.containsKey(m.id)).map((m) => m.id));
                              otherHours.clear();
                            }),
                            child: const Text('NONE', style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
                          ),
                        ),
                      ]),
                    ),
                  for (final m in members)
                    () {
                      final isAbsent = absent.contains(m.id);
                      final other = otherHours[m.id];
                      final moved = movedTo[m.id];
                      final had = captured(m);
                      final none = !isAbsent && moved == null && other == null && h == 0 && had == null;
                      final v = other ?? h;
                      return BigChoice(
                        icon: isAbsent
                            ? Icons.cancel
                            : (moved != null ? Icons.swap_horiz : (other != null ? Icons.schedule : (none ? Icons.radio_button_unchecked : Icons.check_circle))),
                        color: isAbsent
                            ? NaniniColors.red
                            : (moved != null || other != null ? NaniniColors.amber : (none ? NaniniColors.muted : NaniniColors.green)),
                        label: m.name,
                        sub: isAbsent
                            ? ['ABSENT', ?had].join(' · ')
                            : moved != null
                                ? 'AT ${moved.name.toUpperCase()}'
                                : other == null && h == 0
                                    // Nothing typed: what's captured stays.
                                    ? had ?? 'no hours'
                                    : [v < 0 ? 'take off ${fmtHm(-v)}' : fmtHm(v), ?had].join(' · '),
                        onTap: () => isAbsent || other != null || moved != null
                            // Back to the group's hours.
                            ? setState(() {
                                absent.remove(m.id);
                                otherHours.remove(m.id);
                                movedTo.remove(m.id);
                              })
                            : _untick(m, ref),
                      );
                    }(),
                  const SizedBox(height: 8),
                  SizedBox(
                    height: 64,
                    child: OutlinedButton.icon(
                      onPressed: () => runOnce('hours_flow.3', () => _addSomeoneElse(ref)),
                      icon: const Icon(Icons.person_add, size: 30),
                      label: const Text('ADD SOMEONE ELSE', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                    ),
                  ),
                ]),
          hint: 'Each starts with the hours already captured. Hours at the top: for all. Tap a name: absent, other hours or another farm.',
          onNext: () {
            // Hours aren't needed for everyone: those without are left out.
            if (h > 24 || h < -24) return _need('More than 24 hours? Check the number');
            final clocked = _clocked(ref);
            if (clocked.isEmpty) return _need('No new or changed hours: enter hours at the top for all, or tap a name');
            // Taking off: never more than someone has on that day.
            final short = _shortOfHours(clocked, h);
            if (short.isNotEmpty) return _need('Not that many hours on that day to take off for: ${short.join(', ')}');
            next();
          },
        );
      case _S.check:
        if (mode == _Mode.group) {
          final present = _clocked(ref);
          final noHours = _members(ref).where((m) => !_out(m.id) && _hoursOf(m.id) == 0).length;
          final kept = _members(ref).where((m) => !_out(m.id) && _hoursOf(m.id) != 0 && _unchanged(m.id)).length;
          return page(
            'Is this right?',
            ListView(children: [
              CheckLine(icon: Icons.groups, text: '$_groupLabel · ${_dayLabel(day)}'),
              for (final m in present)
                CheckLine(
                  icon: otherHours.containsKey(m.id) ? Icons.schedule : Icons.person,
                  text: _hoursOf(m.id) < 0
                      ? '${m.name}: take off ${fmtHm(-_hoursOf(m.id))}'
                      : '${m.name}: ${fmtHm(_hoursOf(m.id))}${_was(m)}',
                  color: _hoursOf(m.id) < 0 ? NaniniColors.red : (otherHours.containsKey(m.id) ? NaniniColors.amber : null),
                ),
              if (kept > 0) CheckLine(icon: Icons.check_circle_outline, text: '$kept keep the hours already captured'),
              if (noHours > 0) CheckLine(icon: Icons.remove_circle_outline, text: '$noHours without hours (left out)'),
              if (absent.isNotEmpty) CheckLine(icon: Icons.cancel, color: NaniniColors.red, text: '${absent.length} absent'),
              for (final e in movedTo.entries)
                CheckLine(
                  icon: Icons.swap_horiz,
                  color: NaniniColors.amber,
                  text: '${ref.people.where((p) => p.id == e.key).firstOrNull?.name ?? ''}: at ${e.value.name} -- clock there',
                ),
            ]),
            hint: 'If something is wrong, press BACK',
            nextLabel: 'SAVE',
            nextIcon: Icons.check,
            onNext: () async {
              // Group: a worker is clocked at one farm a day -- those clocked
              // at another farm are left out. Others with hours that day get
              // these in place of theirs (they were shown on Who worked?).
              if (mode == _Mode.group) {
                final elsewhere = [
                  for (final m in _clocked(ref).where((m) => _hoursOf(m.id) > 0 && _otherFarm(m) != null))
                    if (_captured(m.id) case final h?) (m, h),
                ];
                if (elsewhere.isNotEmpty) {
                  if (await _clockedElsewhere(elsewhere) != true || !mounted) return;
                  setState(() => absent.addAll(elsewhere.map((x) => x.$1.id)));
                  if (_clocked(ref).isEmpty) return _need('Nobody left to clock -- press BACK');
                }
                final short = _shortOfHours(_clocked(ref), hmValue(amount) ?? 0);
                if (short.isNotEmpty) return _need('Not that many hours on that day to take off for: ${short.join(', ')}');
              }
              await _save(ref);
            },
          );
        }
        return page(
          'Is this right?',
          ListView(children: [
            CheckLine(icon: Icons.today, text: _dayLabel(day)),
            for (final (idx, l) in lines.indexed)
              Card(
                child: ListTile(
                  leading: const Icon(Icons.person, size: 32, color: NaniniColors.rust),
                  title: Text(l.$1.name, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                  subtitle: Text(
                      l.$2 == 0
                          ? 'No hours (taken off)'
                          : '${fmtHm(l.$2)}${_was(l.$1)}',
                      style: TextStyle(fontSize: 20, color: l.$2 == 0 ? NaniniColors.red : null, fontWeight: l.$2 == 0 ? FontWeight.w700 : null)),
                  trailing: IconButton(
                    iconSize: 32,
                    icon: const Icon(Icons.delete_outline, color: NaniniColors.red),
                    onPressed: () => setState(() => lines.removeAt(idx)),
                  ),
                ),
              ),
            const SizedBox(height: 8),
            SizedBox(
              height: 64,
              child: OutlinedButton.icon(
                onPressed: () => go(_S.person),
                icon: const Icon(Icons.person_add, size: 30),
                label: const Text('FIX ANOTHER PERSON', style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              ),
            ),
          ]),
          hint: 'These hours replace what was captured that day',
          nextLabel: 'SAVE',
          nextIcon: Icons.check,
          onNext: () => lines.isEmpty ? _need('Add at least one person') : _save(ref),
        );
    }
  }

  /// FIX HOURS: what was captured for [p] that day, e.g. " (was 9)".
  String _was(RefPerson p) {
    final was = context.read<CaptureStore>().clockedHours(p.id, dayStr(day!));
    return was == null ? '' : ' (was ${fmtHm(was)})';
  }

  /// Someone from another group or farm worked with this group today.
  Future<void> _addSomeoneElse(RefData ref) async {
    final members = _members(ref).map((m) => m.id).toSet();
    final p = await Navigator.of(context).push<RefPerson>(MaterialPageRoute(
      builder: (ctx) => StepPage(
        task: _task,
        step: 1,
        steps: 1,
        question: 'Who else worked with ${group?.name ?? 'them'}?',
        onBack: () => Navigator.pop(ctx),
        child: PersonPicker(
          farmId: farm?.id,
          people: ref.people.where((p) => !members.contains(p.id)).toList(),
          onPick: (p) => Navigator.pop(ctx, p),
        ),
      ),
    ));
    if (p != null && mounted) setState(() => extra.add(p.id));
  }

  /// A group member didn't work the group's hours: absent, or other hours.
  /// People another farm's group sent to work here on this day: clock them.
  List<Widget> _sentHere(RefData ref, List<RefPerson> members) {
    final store = context.read<CaptureStore>();
    final sent = store.sentToFarm(farm?.id, dayStr(day ?? DateTime.now()))
        .where((s) => !members.any((m) => m.id == s.employeeId))
        .toList();
    if (sent.isEmpty) return const [];
    return [
      Card(
        color: NaniniColors.paper,
        margin: const EdgeInsets.only(bottom: 10),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Sent to work here -- clock them here:', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: NaniniColors.rust)),
              for (final s in sent)
                Row(children: [
                  Expanded(child: Text('${s.employeeName} (from ${s.fromFarm})', style: const TextStyle(fontSize: 17))),
                  if (ref.people.any((p) => p.id == s.employeeId))
                    TextButton(onPressed: () => setState(() => extra.add(s.employeeId)), child: const Text('ADD', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w800))),
                ]),
            ],
          ),
        ),
      ),
    ];
  }

  /// Which other farm [m] worked on today.
  Future<RefItem?> _pickOtherFarm(RefPerson m, RefData ref) => Navigator.of(context).push<RefItem>(MaterialPageRoute(
        builder: (ctx) => StepPage(
          task: _task,
          step: 1,
          steps: 1,
          question: 'Which farm did ${m.name} work on?',
          onBack: () => Navigator.pop(ctx),
          child: ListView(children: [
            for (final f in ref.farms.where((f) => f.id != farm?.id))
              BigChoice(icon: Icons.landscape, label: f.name, onTap: () => Navigator.pop(ctx, f)),
          ]),
        ),
      ));

  Future<void> _untick(RefPerson m, RefData ref) async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(m.name, style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
              const SizedBox(height: 8),
              BigChoice(icon: Icons.cancel, color: NaniniColors.red, label: 'ABSENT', onTap: () => Navigator.pop(ctx, 'absent')),
              BigChoice(icon: Icons.schedule, color: NaniniColors.amber, label: 'OTHER HOURS', onTap: () => Navigator.pop(ctx, 'other')),
              BigChoice(icon: Icons.swap_horiz, color: NaniniColors.amber, label: 'WORKED ON OTHER FARM', onTap: () => Navigator.pop(ctx, 'farm')),
            ],
          ),
        ),
      ),
    );
    if (!mounted || choice == null) return;
    if (choice == 'absent') return setState(() => absent.add(m.id));
    if (choice == 'farm') {
      final f = await _pickOtherFarm(m, ref);
      if (f != null && mounted) setState(() => movedTo[m.id] = f);
      return;
    }
    final v = await Navigator.of(context).push<double>(MaterialPageRoute(builder: (_) => _OtherHoursPage(name: m.name)));
    if (v != null && mounted) setState(() => otherHours[m.id] = v);
  }

  String _dayLabel(DateTime? d) {
    if (d == null) return '';
    final today = DateTime.now();
    if (d.year == today.year && d.month == today.month && d.day == today.day) return 'Today';
    final y = today.subtract(const Duration(days: 1));
    if (d.year == y.year && d.month == y.month && d.day == y.day) return 'Yesterday';
    return '${d.day}/${d.month}/${d.year}';
  }

  /// Names of [people] who'd end up below 0 hours on the day if [h] (or
  /// their own other hours) is taken off: "Anna Mokoena (has 4 h)".
  /// Everyone at work (not absent or at another farm) has their own hours:
  /// then the group's hours at the top aren't needed.
  bool _allOwnHours(Iterable<RefPerson> people) {
    final present = people.where((m) => !_out(m.id));
    return present.isNotEmpty && present.every((m) => otherHours.containsKey(m.id));
  }

  List<String> _shortOfHours(Iterable<RefPerson> people, double h) {
    final store = context.read<CaptureStore>();
    final date = dayStr(day ?? DateTime.now());
    return [
      for (final m in people)
        if ((otherHours[m.id] ?? h) case final v when v < 0)
          if ((store.clockedHours(m.id, date) ?? 0) + v < -0.001) '${m.name} (has ${fmtHm(store.clockedHours(m.id, date) ?? 0)})',
    ];
  }

  /// The other farm(s) that already clocked [p] that day ("Limpopodraai"),
  /// or null: not clocked, clocked here, or the farm isn't known.
  String? _otherFarm(RefPerson p) {
    if (farm == null) return null;
    return context.read<CaptureStore>().clockedElsewhere(p.id, dayStr(day ?? DateTime.now()), farm!.name);
  }

  /// A worker is clocked at one farm a day: [had] were already clocked at
  /// another farm. Group: true = leave them out, null = back.
  Future<bool?> _clockedElsewhere(List<(RefPerson, double)> had) {
    final when = dayLabel(day ?? DateTime.now());
    return showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clocked at another farm', style: TextStyle(fontSize: 24, fontWeight: FontWeight.w800)),
        content: SingleChildScrollView(
          child: Text(
            [
              'A worker can only be clocked at one farm a day. Already clocked for $when:',
              for (final (p, h) in had) '• ${p.name}: ${fmtHm(h)} (clocked by ${_otherFarm(p)})',
              '',
              if (mode == _Mode.group) 'They are left out of these hours.',
              if (mode != _Mode.group) 'Pick someone else.',
            ].join('\n'),
            style: const TextStyle(fontSize: 19),
          ),
        ),
        actions: [
          if (mode == _Mode.group) ...[
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('BACK', style: TextStyle(fontSize: 18))),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('LEAVE THEM OUT', style: TextStyle(fontSize: 18))),
          ] else
            FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('OK', style: TextStyle(fontSize: 18))),
        ],
      ),
    );
  }

  Future<void> _save(RefData ref) async {
    final store = context.read<CaptureStore>();
    final date = dayStr(day!);
    if (mode == _Mode.group) {
      final h = hmValue(amount) ?? 0;
      final present = _clocked(ref);
      await store.add(
        CaptureModule.hours,
        {
          'mode': 'group',
          'date': date,
          'farm_id': farm!.id,
          'farm_name': farm!.name,
          'group_id': group?.id,
          'group_name': _groupLabel,
          'entries': [for (final m in present) {'employee_id': m.id, 'employee_name': m.name, 'hours': _hoursOf(m.id)}],
          // Already had hours that day: the office replaces them with these.
          if (present.any((m) => _hoursOf(m.id) > 0 && _captured(m.id) != null))
            'replace': [for (final m in present) if (_hoursOf(m.id) > 0 && _captured(m.id) != null) m.id],
          // Worked on another farm today: that farm's phone is told to clock them.
          'moved': [
            for (final e in movedTo.entries)
              {
                'employee_id': e.key,
                'employee_name': ref.people.where((p) => p.id == e.key).firstOrNull?.name ?? '',
                'farm_id': e.value.id,
                'farm_name': e.value.name,
              },
          ],
        },
        h == 0 || _allOwnHours(present) ? '$_groupLabel: own hours × ${present.length}' : '$_groupLabel: ${fmtHm(h)} × ${present.length}',
      );
    } else {
      // FIX HOURS: each worker's hours that day are replaced by these (0: none).
      await store.add(
        CaptureModule.hours,
        {
          'mode': 'individual',
          'fix': true,
          'date': date,
          'farm_id': farm!.id,
          'farm_name': farm!.name,
          'entries': [for (final l in lines) if (l.$2 > 0) {'employee_id': l.$1.id, 'employee_name': l.$1.name, 'hours': l.$2}],
          'replace': [for (final l in lines) l.$1.id],
        },
        'Fix hours: ${lines.map((l) => '${l.$1.name} ${fmtHm(l.$2)}').join(', ')}',
      );
    }
    if (!mounted) return;
    Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => SavedScreen(task: 'hours', another: (_) => const HoursFlow())));
  }
}

/// How many hours one group member worked, when not the group's hours.
class _OtherHoursPage extends StatefulWidget {
  const _OtherHoursPage({required this.name, this.question});
  final String name;
  final String? question;
  @override
  State<_OtherHoursPage> createState() => _OtherHoursPageState();
}

class _OtherHoursPageState extends State<_OtherHoursPage> {
  String value = '';

  @override
  Widget build(BuildContext context) => StepPage(
        task: 'Hours',
        step: 1,
        steps: 1,
        question: widget.question ?? 'How many hours did ${widget.name} work?',
        onBack: () => Navigator.pop(context),
        nextLabel: 'OK',
        nextIcon: Icons.check,
        onNext: () {
          final v = hmValue(value) ?? 0;
          if (v == 0 || v < 0) return showNeed(context, 'Type the hours (or go back and choose ABSENT)');
          if (v > 24 || v < -24) return showNeed(context, 'More than 24 hours? Check the number');
          Navigator.pop(context, v);
        },
        child: NumberPad(value: value, hm: true, onChanged: (v) => setState(() => value = v)),
      );
}

