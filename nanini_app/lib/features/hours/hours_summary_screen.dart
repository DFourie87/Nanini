import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:csv/csv.dart';
import 'package:provider/provider.dart';
import '../../core/auth/app_modules.dart';
import '../../core/auth/session.dart';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import '../../core/auth/admin_gate.dart';
import '../../core/formatters.dart';
import '../../core/widgets/dialog_error.dart';
import '../../core/widgets/toast.dart';
import '../../theme/nanini_theme.dart';
import '../../core/widgets/confirm_dialog.dart';
import '../employees/employees_models.dart';
import 'hours_data.dart';
import 'hours_payslip_preview.dart';
import 'pay_edit.dart';
import 'hours_models.dart';
import 'member_loan.dart';
import 'pay_run.dart';
import 'payroll_warnings.dart';
import 'payroll_history.dart';
import 'pay_widgets.dart';
import '../../core/run_once.dart';

/// The Saturday and Sunday tariff chosen in Run payroll, per farm (its
/// id), with the farm's last pay end when chosen: kept (on this device, also
/// when the hub is closed) until that farm's payroll is run -- here or on
/// another device -- the Summary's lines paid at it. Else the default,
/// 1.5 x ([defaultWeekendFactor]).
final weekendTariffs = ValueNotifier<Map<String, (double, double, String)>>(const {});

const _weekendTariffsKey = 'weekend_tariffs';

/// The kept choices from this device ([weekendTariffs]); from then on each
/// change is kept.
Future<void> loadWeekendTariffs() async {
  final prefs = await SharedPreferences.getInstance();
  if (weekendTariffs.value.isEmpty) {
    try {
      final j = jsonDecode(prefs.getString(_weekendTariffsKey) ?? '{}') as Map<String, dynamic>;
      weekendTariffs.value = {
        for (final e in j.entries)
          if (e.value is List && (e.value as List).length == 3)
            e.key: (((e.value as List)[0] as num).toDouble(), ((e.value as List)[1] as num).toDouble(), '${(e.value as List)[2]}'),
      };
    } catch (_) {
      // Unreadable: start on the default.
    }
  }
  if (!_saving) {
    _saving = true;
    weekendTariffs.addListener(() => prefs.setString(
        _weekendTariffsKey, jsonEncode({for (final e in weekendTariffs.value.entries) e.key: [e.value.$1, e.value.$2, e.value.$3]})));
  }
}

bool _saving = false;

/// The farm's last pay end (yyyy-MM-dd; '' never paid): a choice made
/// before a later payroll no longer counts.
String farmLastPay(HoursData data, String? farmId) =>
    farmPayEnds(data.payslips ?? const [], farmId, data.employees ?? const []).fold('', (a, b) => b.compareTo(a) > 0 ? b : a);

(double, double) weekendTariffsFor(Farm? farm, String lastPay) => switch (weekendTariffs.value[farm?.id ?? '']) {
      (final sat, final sun, final since) when since == lastPay => (sat, sun),
      _ => (defaultWeekendFactor(farm), defaultWeekendFactor(farm)),
    };

/// [lines] paid at their farm's Saturday and Sunday tariff ([weekendTariffs]).
List<PayLine> withWeekendTariffs(List<PayLine> lines, List<Farm> farms, String Function(String? farmId) lastPay) {
  final byId = {for (final f in farms) f.id: f};
  final last = <String?, String>{};
  return [
    for (final l in lines)
      if (l.employee.isMember)
        l
      else
        switch (weekendTariffsFor(byId[l.employee.farmId], last[l.employee.farmId] ??= lastPay(l.employee.farmId))) { (final sat, final sun) => l.withWeekend(sat, sun) },
  ];
}

/// Employees > Summary: the Payslips check (on the capture phones) added up per worker and per
/// farm -- gross, deductions and nett -- and where payroll is run.
class HoursSummaryScreen extends StatelessWidget {
  const HoursSummaryScreen({super.key, required this.data, required this.lines, required this.scopeBar, required this.payUpTo, required this.farmName, this.memberInfo, this.farmId});
  final HoursData data;
  final List<PayLine> lines;
  final Widget scopeBar;
  final DateTime payUpTo;

  /// The farm filter's name, or null for all farms.
  final String? farmName;

  /// The farm on the tab (null: all farms) -- for its last payroll when
  /// nothing is left to pay (on the day the payroll was run).
  final String? farmId;

  /// The Members tab: every member of Nanini 121 CC, for their salary
  /// info; [lines] are then only theirs.
  final List<Employee>? memberInfo;

  @override
  Widget build(BuildContext context) {
    // Members of Nanini 121 CC (only admins get them) are kept apart: not in
    // the farm totals, paid in their own run below.
    final workers = lines.where((l) => !l.employee.isMember).toList();
    final members = membersOf(lines);
    double sum(double Function(PayLine) f, [List<PayLine>? of]) => (of ?? workers).fold<double>(0, (s, l) => s + f(l));
    // Each payroll run: (label, farm, its lines, the members' run?).
    final runs = <(String, Farm?, List<PayLine>, bool)>[
      for (final (farm, farmLines) in byFarm(lines, data.farms)) (farmShort(farm), farm, farmLines, false),
      if (members.isNotEmpty) ('Members', null, members, true),
    ];
    return Column(
      children: [
        scopeBar,
        Expanded(
          child: !data.loaded
              ? const Center(child: CircularProgressIndicator())
              : ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
                  children: [
                    if (memberInfo != null) ...[
                      for (final m in memberInfo!) _MemberCard(m, data: data),
                      if (memberInfo!.isEmpty) const EmptyPayNote(),
                    ],
                    if (lines.isEmpty && memberInfo == null) ...[
                      const EmptyPayNote(),
                      ..._afterPayroll(context),
                    ] else ...[
                      // All farms: the totals per farm on top (with how the
                      // nett is paid out), instead of one card for them all.
                      if (farmName == null && memberInfo == null)
                        _FarmTotals(rows: [
                          for (final (label, _, runLines, _) in runs) (label, runLines),
                        ])
                      else if (workers.isNotEmpty)
                      Card(
                        margin: const EdgeInsets.only(bottom: 12),
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text('${farmName ?? 'All farms'} · ${workers.length} worker${workers.length == 1 ? '' : 's'}',
                                  style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
                              Text('${fmtHours(_r(sum((l) => l.hours)))} worked', style: const TextStyle(color: NaniniColors.muted)),
                              const SizedBox(height: 6),
                              AmountRow('Gross', sum((l) => l.gross)),
                              AmountRow('Deductions', -sum((l) => l.deductions)),
                              const Divider(),
                              AmountRow('Nett to pay', sum((l) => l.nett), bold: true),
                              ..._byMethod(workers),
                            ],
                          ),
                        ),
                      ),
                      for (final (farm, farmLines) in byFarm(lines, data.farms))
                        FarmSection(
                          title: farmShort(farm),
                          totals: 'Nett ${fmtR(sum((l) => l.nett, farmLines))}',
                          children: [
                            for (final l in farmLines)
                              _LineTile(l, farms: data.farms, onTap: () => runOnce('hours_summary_screen.1', () => showPayLineEditor(context, data, l, payUpTo))),
                          ],
                        ),
                      if (members.isNotEmpty)
                        FarmSection(
                          title: 'Members (private)',
                          totals: 'Nett ${fmtR(sum((l) => l.nett, members))}',
                          children: [
                            for (final l in members) _LineTile(l, farms: data.farms, onTap: () => runOnce('hours_summary_screen.5', () => showPayLineEditor(context, data, l, payUpTo))),
                            // Members aren't in the card at the top: their totals here.
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  AmountRow('Members: gross', sum((l) => l.gross, members)),
                                  AmountRow('Deductions', -sum((l) => l.deductions, members)),
                                  AmountRow('Nett', sum((l) => l.nett, members), bold: true),
                                  ..._byMethod(members),
                                ],
                              ),
                            ),
                          ],
                        ),
                      // All farms: no buttons (each farm is paid, and its
                      // Calendar and Summary made, on its own).
                      if (farmName == null && memberInfo == null)
                        const SizedBox.shrink()
                      else ...[
                        const SizedBox(height: 4),
                        // Below the lists, in this order: Calendar, Calendar by
                        // work group, Summary, Run payroll, Export CSV -- per
                        // farm (each farm is paid on its own), and the members.
                        for (final (label, _, runLines, _) in runs) ...[
                          // Hours per worker per day of the month.
                          OutlinedButton.icon(
                            onPressed: () => runOnce('hours_summary_screen.2', () => _showCalendar(context, label, runLines)),
                            icon: const Icon(Icons.calendar_month_outlined),
                            label: Text(runs.length == 1 ? 'Calendar' : 'Calendar -- $label'),
                          ),
                          const SizedBox(height: 8),
                        ],
                        // Work groups span farms (e.g. the potato harvest at Limpopodraai, paid at each worker's own farm).
                        OutlinedButton.icon(
                          onPressed: () => runOnce('hours_summary_screen.10', () => _showGroupCalendar(context)),
                          icon: const Icon(Icons.calendar_month_outlined),
                          label: const Text('Calendar by work group'),
                        ),
                        const SizedBox(height: 8),
                        for (final (label, _, runLines, _) in runs) ...[
                          // The summary page printed with the payslips, before paying.
                          OutlinedButton.icon(
                            onPressed: () => runOnce('hours_summary_screen.3', () => _previewSummary(context, label, runLines)),
                            icon: const Icon(Icons.preview_outlined),
                            label: Text(runs.length == 1 ? 'Summary' : 'Summary -- $label'),
                          ),
                          const SizedBox(height: 8),
                        ],
                        for (final (label, farm, runLines, isMembers) in runs) ...[
                          FilledButton.icon(
                            onPressed: () => runOnce('hours_summary_screen.4',
                                () => isMembers ? _runPayroll(context, null, runLines, label: 'Members') : _runPayroll(context, farm, runLines)),
                            icon: Icon(isMembers ? Icons.lock_outline : Icons.payments_outlined),
                            label: Text('Run payroll -- $label'),
                          ),
                          const SizedBox(height: 8),
                        ],
                        // The runs already done for these farm(s), as in Reports.
                        OutlinedButton.icon(
                          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                            builder: (_) => PreviousPayrollScreen(data: data, groups: {for (final (_, farm, _, isMembers) in runs) isMembers ? kMembersRunGroup : farm?.id}),
                          )),
                          icon: const Icon(Icons.history),
                          label: const Text('Previous payroll'),
                        ),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(onPressed: () => runOnce('hours_summary_screen.9', () => _exportCsv()), icon: const Icon(Icons.download), label: const Text('Export CSV')),
                      ],
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  /// The hours calendar for this pay period (from the earliest day after a
  /// last pay up to the "pay up to" date), by calendar date: every worker's
  /// hours per day.
  Future<void> _showCalendar(BuildContext context, String farmLabel, List<PayLine> farmLines) {
    final upTo = toDateStr(payUpTo);
    final from = farmLines.map((l) => l.periodStart(upTo)).fold<String>(upTo, (a, b) => b.compareTo(a) < 0 ? b : a);
    return showPdfPreview(
      context,
      () => buildCalendarPdf(
        farmName: farmLabel,
        from: parseDateStr(from) ?? payUpTo,
        to: payUpTo,
        employees: [for (final l in farmLines) l.employee],
        entries: data.entries ?? const [],
      ),
      landscape: true,
      title: 'Calendar: $farmLabel',
    );
  }

  /// The hours calendar of one or more work groups, a page each: their
  /// members' hours per day (on any farm), whichever farm pays them.
  /// Nothing left to pay (e.g. on the day the payroll was run): the farm's
  /// last payroll -- its Calendar and Summary + payslips -- the Calendar by
  /// work group and Previous payroll stay to hand.
  List<Widget> _afterPayroll(BuildContext context) {
    final employees = data.employees ?? const <Employee>[];
    final last = farmId == null ? null : runsOf(data, farmId).firstOrNull;
    final name = farmName ?? 'All farms';
    return [
      if (last != null) ...[
        Text('Last payroll: paid ${fmtDateDisplay(last.paidDate)} (${fmtDateDisplay(last.periodStart)} – ${fmtDateDisplay(last.periodEnd)})',
            textAlign: TextAlign.center, style: const TextStyle(color: NaniniColors.muted)),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => runOnce('hours_summary_screen.lastCalendar', () => showRunCalendar(context, last, employees, data.entries ?? const [], name)),
          icon: const Icon(Icons.calendar_month_outlined),
          label: const Text('Calendar'),
        ),
        const SizedBox(height: 8),
      ],
      OutlinedButton.icon(
        onPressed: () => runOnce('hours_summary_screen.10', () => _showGroupCalendar(context)),
        icon: const Icon(Icons.calendar_month_outlined),
        label: const Text('Calendar by work group'),
      ),
      const SizedBox(height: 8),
      if (last != null) ...[
        OutlinedButton.icon(
          onPressed: () => runOnce('hours_summary_screen.lastPayslips', () => showRunPayslips(context, last, employees, name)),
          icon: const Icon(Icons.preview_outlined),
          label: const Text('Summary + payslips'),
        ),
        const SizedBox(height: 8),
      ],
      OutlinedButton.icon(
        onPressed: () => Navigator.of(context).push(MaterialPageRoute(
          builder: (_) => PreviousPayrollScreen(data: data, groups: farmId == null ? null : {farmId}),
        )),
        icon: const Icon(Icons.history),
        label: const Text('Previous payroll'),
      ),
    ];
  }

  Future<void> _showGroupCalendar(BuildContext context) async {
    final List<EmployeeGroup> groups;
    try {
      groups = await data.employeesRepo.watchGroups().first;
    } catch (e) {
      if (context.mounted) showToast(context, 'Could not load the work groups: $e', isError: true);
      return;
    }
    final today = toDateStr(DateTime.now());
    final people = (data.employees ?? const <Employee>[]).where((e) => !e.hasLeftBy(today)).toList();
    List<Employee> members(EmployeeGroup g) => people.where((e) => e.currentGroupId == g.id).toList();
    String farmOf(EmployeeGroup g) => farmShort(data.farms.where((f) => f.id == g.farmId).firstOrNull);
    final withMembers = groups.where((g) => members(g).isNotEmpty).toList()
      ..sort((a, b) => '${farmOf(a)} ${a.name}'.toLowerCase().compareTo('${farmOf(b)} ${b.name}'.toLowerCase()));
    if (withMembers.isEmpty) {
      if (context.mounted) showToast(context, 'No work group has members.');
      return;
    }
    // From the earliest day after a last pay of their members, as the farm calendars.
    final upTo = toDateStr(payUpTo);
    DateTime fromFor(Set<String> ids) {
      final starts = lines.where((l) => ids.contains(l.employee.currentGroupId)).map((l) => l.periodStart(upTo));
      return parseDateStr(starts.fold<String>(upTo, (a, b) => b.compareTo(a) < 0 ? b : a)) ?? payUpTo;
    }

    final picked = <String>{};
    DateTime? from;
    if (!context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final start = from ?? fromFor(picked);
          return AlertDialog(
            title: const Text('Calendar by work group'),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (final g in withMembers)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: picked.contains(g.id),
                        title: Text(g.name),
                        subtitle: Text('${farmOf(g)} · ${members(g).length} workers'),
                        onChanged: (v) => setLocal(() => v == true ? picked.add(g.id) : picked.remove(g.id)),
                      ),
                    const SizedBox(height: 8),
                    OutlinedButton(
                      onPressed: () => runOnce('hours_summary_screen.11', () async {
                        final d = await showDatePicker(context: ctx, initialDate: start, firstDate: DateTime(2020), lastDate: payUpTo);
                        if (d != null) setLocal(() => from = d);
                      }),
                      child: Text('From ${fmtDateDisplay(toDateStr(start))} to ${fmtDateDisplay(upTo)}'),
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(onPressed: picked.isEmpty ? null : () => Navigator.pop(ctx, true), child: const Text('Show')),
            ],
          );
        },
      ),
    );
    if (ok != true || !context.mounted) return;
    final chosen = withMembers.where((g) => picked.contains(g.id)).toList();
    await showPdfPreview(
      context,
      () => buildCalendarsPdf(
        sections: [for (final g in chosen) (g.name, members(g))],
        from: from ?? fromFor(picked),
        to: payUpTo,
        entries: data.entries ?? const [],
      ),
      landscape: true,
      title: 'Calendar: ${chosen.map((g) => g.name).join(', ')}',
    );
  }

  /// Per worker, the tuck shop debt per shop (named after its farm), for the
  /// summary page's tuck shop columns.
  Map<String, List<(String, double)>> _tuckShops(List<PayLine> lines) => {
        for (final l in lines)
          l.employee.id: [for (final (id, amount) in tuckshopByShop(l, data.farms)) (farmShort(data.farms.where((f) => f.id == id).firstOrNull), amount)],
      };

  /// The summary page that's printed with the payslips, as it stands now
  /// (nothing is paid or saved).
  Future<void> _previewSummary(BuildContext context, String farmLabel, List<PayLine> farmLines) {
    final upTo = toDateStr(payUpTo);
    final today = toDateStr(DateTime.now());
    // The ATM access code only if today's is already set (another farm paid
    // today); otherwise Run payroll makes it, so none is shown yet.
    final code = (data.payslips ?? const <Payslip>[]).where((p) => p.paidDate == today && (p.atmAccessCode ?? '').isNotEmpty).firstOrNull?.atmAccessCode;
    final slips = [for (final l in farmLines) (draftPayslip(l, upTo: upTo, paidDate: today, atmCode: code), l.employee)];
    return showPdfPreview(context, () => buildRunPdf(farmName: farmLabel, slips: slips, preview: true, tuckShops: _tuckShops(farmLines)),
        landscape: true, title: 'Summary: $farmLabel');
  }

  /// Pays a farm -- all its workers, or only those ticked (someone paid
  /// earlier or later than the rest is simply left for their own run; each
  /// worker's next pay starts after their own last payslip).
  Future<void> _runPayroll(BuildContext context, Farm? farm, List<PayLine> farmLines, {String? label}) async {
    // An admin, or someone given this farm's payroll (e.g. Haaskraal's) in
    // Manage users. The members' run is for admins only.
    final allowed = farm != null && context.read<Session>().can(farmRight('payroll', farm.name));
    if (!allowed && !await requireAdmin(context)) return;
    if (!context.mounted) return;
    final farmLabel = label ?? farmShort(farm);
    final upTo = toDateStr(payUpTo);
    final picked = {for (final l in farmLines) l.employee.id};
    var paidDate = DateTime.now();
    // ATM card pay: one 6-digit access code per payday, the same for every
    // farm's run that day and new on every other payday.
    String atmCode() => atmCodeFor(toDateStr(paidDate), data.payslips ?? const []);
    var code = atmCode();
    String? error;
    List<(Payslip, Employee)>? done;
    // Pay works once at a time: a second press while the preview opens or
    // the run saves would pay everyone twice.
    var busy = false;
    // The warnings looked at ("I've checked these").
    var checked = false;
    // Hours clocked on a Saturday or a Sunday: paid at 1.5 x unless chosen
    // otherwise here -- kept until the payroll is run, the Summary's lines
    // paid at it; back to 1.5 x once paid.
    final lastPay = farmLastPay(data, farm?.id);
    var (saturday, sunday) = weekendTariffsFor(farm, lastPay);
    void keep() => weekendTariffs.value = {...weekendTariffs.value, farm?.id ?? '': (saturday, sunday, lastPay)};
    final farmNames = {for (final f in data.farms) f.id: farmShort(f)};
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final all = [for (final l in farmLines) l.withWeekend(saturday, sunday)];
          final lines = all.where((l) => picked.contains(l.employee.id)).toList();
          final total = lines.fold<double>(0, (s, l) => s + l.nett);
          // Before paying: what to look at, for the workers ticked.
          final warnings = payrollWarnings(lines, farmNames: farmNames);
          // Weekend hours clocked by the workers ticked, per day.
          (double, int) clocked(int day) {
            final w = [for (final l in lines) if (l.weekendDayHours(day) > 0) l.weekendDayHours(day)];
            return (w.fold<double>(0, (s, h) => s + h), w.length);
          }
          final sat = clocked(DateTime.saturday), sun = clocked(DateTime.sunday);
          final weekend = sat.$2 > 0 || sun.$2 > 0;
          Widget dayTariff(String day, (double, int) c, double value, ValueChanged<double> set) => Padding(
                padding: const EdgeInsets.only(top: 8),
                child: DropdownButtonFormField<double>(
                  key: Key('weekend_$day'),
                  initialValue: value,
                  isExpanded: true,
                  decoration: InputDecoration(labelText: '$day: ${fmtHours(c.$1)} by ${c.$2} ${c.$2 == 1 ? 'worker' : 'workers'}', isDense: true),
                  items: [for (final f in kWeekendFactors) DropdownMenuItem(value: f, child: Text(weekendFactorLabel(f)))],
                  onChanged: (v) => setLocal(() => set(v ?? 1.0)),
                ),
              );
          return AlertDialog(
            title: dialogTitleWithError('Run payroll -- $farmLabel', error),
            content: SizedBox(
              width: 420,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (warnings.isNotEmpty || weekend) ...[
                      Material(
                        color: NaniniColors.amber.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(8),
                        child: Padding(
                        padding: const EdgeInsets.fromLTRB(10, 8, 10, 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text('Check before paying (${warnings.length + (weekend ? 1 : 0)})', style: const TextStyle(fontWeight: FontWeight.w700)),
                            const Text('Tap one to fix it (then Run payroll again), or untick the worker.', style: TextStyle(color: NaniniColors.muted, fontSize: 12)),
                            if (weekend) ...[
                              const ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(Icons.warning_amber, color: NaniniColors.amber),
                                title: Text('Hours on a weekend were clocked', style: TextStyle(fontWeight: FontWeight.w600)),
                                subtitle: Text('What should the tariff be? (Times each hour\'s tariff: the worker\'s, or the work group\'s.)'),
                              ),
                              if (sat.$2 > 0) dayTariff('Saturday', sat, saturday, (v) {
                                saturday = v;
                                keep();
                              }),
                              if (sun.$2 > 0) dayTariff('Sunday', sun, sunday, (v) {
                                sunday = v;
                                keep();
                              }),
                              const SizedBox(height: 4),
                            ],
                            for (final w in warnings)
                              ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: Icon(w.blocking ? Icons.error : Icons.warning_amber, color: w.blocking ? NaniniColors.red : NaniniColors.amber),
                                title: Text(w.line.employee.displayName, style: const TextStyle(fontWeight: FontWeight.w600)),
                                subtitle: Text(w.text),
                                trailing: const Icon(Icons.chevron_right),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  showPayLineEditor(context, data, w.line, payUpTo);
                                },
                              ),
                            if (weekend || warnings.any((w) => !w.blocking))
                              CheckboxListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                value: checked,
                                onChanged: (v) => setLocal(() => checked = v ?? false),
                                title: const Text("I've checked these", style: TextStyle(fontWeight: FontWeight.w600)),
                              ),
                          ],
                        ),
                        ),
                      ),
                      const SizedBox(height: 10),
                    ],
                    Text('${lines.length} of ${farmLines.length} workers · ${fmtR(total)} nett, for work since their last pay up to ${fmtDateDisplay(upTo)}.'),
                    const SizedBox(height: 10),
                    const Text('Untick employees not paid now', style: TextStyle(fontWeight: FontWeight.w600)),
                    Row(
                      children: [
                        TextButton(onPressed: () => setLocal(() => picked.addAll(farmLines.map((l) => l.employee.id))), child: const Text('All')),
                        TextButton(onPressed: () => setLocal(picked.clear), child: const Text('None')),
                      ],
                    ),
                    for (final l in all)
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        value: picked.contains(l.employee.id),
                        onChanged: (v) => setLocal(() => v == true ? picked.add(l.employee.id) : picked.remove(l.employee.id)),
                        title: Text(l.employee.displayName),
                        secondary: Text(fmtR(l.nett), style: const TextStyle(fontWeight: FontWeight.w700)),
                      ),
                    const SizedBox(height: 8),
                    InkWell(
                      onTap: () => runOnce('hours_summary_screen.10', () async {
                        final d = await showDatePicker(context: ctx, initialDate: paidDate, firstDate: DateTime(2020), lastDate: DateTime(2100));
                        if (d != null) {
                          setLocal(() {
                            paidDate = d;
                            code = atmCode();
                          });
                        }
                      }),
                      child: InputDecorator(
                        decoration: const InputDecoration(labelText: 'Payment date'),
                        child: Text(fmtDateDisplay(toDateStr(paidDate))),
                      ),
                    ),
                    if (lines.any((l) => l.employee.paymentMethod == PaymentMethod.atm)) ...[
                      const SizedBox(height: 10),
                      InputDecorator(
                        decoration: const InputDecoration(labelText: 'ATM access code for this payday'),
                        child: Text(code, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w800, letterSpacing: 3)),
                      ),
                      const Padding(
                        padding: EdgeInsets.only(top: 4),
                        child: Text('Printed on the payslips of those paid by ATM. The same for everyone paid on this day.',
                            style: TextStyle(color: NaniniColors.muted, fontSize: 12)),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
              FilledButton(
                onPressed: busy
                    ? null
                    : () => runOnce('hours_summary_screen.11', () async {
                  setLocal(() => busy = true);
                  try {
                  if (lines.isEmpty) return setLocal(() => error = 'Tick at least one worker.');
                  final noPhone = lines
                      .where((l) => l.employee.paymentMethod == PaymentMethod.atm && (l.employee.phoneNumber ?? '').trim().isEmpty)
                      .map((l) => l.employee.displayName)
                      .toList();
                  if (noPhone.isNotEmpty) {
                    // The ATM payment goes to the phone: no number, no pay run.
                    const why = 'Paid by ATM, but no phone number -- add it (Employees > List, tap the name), or untick them:';
                    setLocal(() => error = '$why ${noPhone.join(', ')}.');
                    return await showDialog<void>(
                      context: ctx,
                      builder: (c) => AlertDialog(
                        title: const Text('Payroll NOT run', style: TextStyle(color: NaniniColors.red)),
                        content: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(why),
                              const SizedBox(height: 8),
                              for (final n in noPhone) Text('• $n', style: const TextStyle(fontWeight: FontWeight.w700)),
                            ],
                          ),
                        ),
                        actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
                      ),
                    );
                  }
                  final noTariff = lines.where((l) => l.hours > 0 && l.tariff <= 0).map((l) => l.employee.displayName).toList();
                  if (noTariff.isNotEmpty) return setLocal(() => error = 'Set a tariff first (tap the worker in Summary) for: ${noTariff.join(', ')}.');
                  if ((weekend || warnings.any((w) => !w.blocking)) && !checked) {
                    return setLocal(() => error = "Look at the warnings at the top, then tick \"I've checked these\" (or untick those workers).");
                  }
                  final drafts = [
                    for (final l in lines)
                      (
                        draftPayslip(l, upTo: upTo, paidDate: toDateStr(paidDate), atmCode: code),
                        l.purchases.map((p) => p.id).toList(),
                        l.extras.map((x) => x.id).toList(),
                      ),
                  ];
                  // First the summary and payslips as they'll be printed:
                  // approve to pay, or back to this window to change things.
                  final slips = [for (var n = 0; n < drafts.length; n++) (drafts[n].$1, lines[n].employee)];
                  final approved = await confirmPdfPreview(
                    ctx,
                    () => buildRunPdf(farmName: farmLabel, slips: slips, tuckShops: _tuckShops(lines)),
                    title: 'Payroll $farmLabel: ${lines.length} workers, ${fmtR(total)} nett',
                    approveLabel: 'Approve and run payroll',
                  );
                  if (!approved || !ctx.mounted) return;
                  try {
                    await data.repo.runPayroll(drafts);
                    done = [for (var n = 0; n < drafts.length; n++) (drafts[n].$1, lines[n].employee)];
                    if (ctx.mounted) Navigator.pop(ctx);
                  } catch (e) {
                    final why = friendlyDbError(e);
                    setLocal(() => error = why);
                    // Clearly not paid: say so, not just the red line above.
                    if (ctx.mounted) {
                      await showDialog<void>(
                        context: ctx,
                        builder: (c) => AlertDialog(
                          title: const Text('Payroll NOT run', style: TextStyle(color: NaniniColors.red)),
                          content: Text('Nothing was saved -- nobody is marked as paid.\n\n$why'),
                          actions: [FilledButton(onPressed: () => Navigator.pop(c), child: const Text('OK'))],
                        ),
                      );
                    }
                  }
                  } finally {
                    busy = false;
                    if (ctx.mounted) setLocal(() {});
                  }
                }),
                child: Text(busy ? 'Paying...' : 'Pay ${lines.length}'),
              ),
            ],
          );
        },
      ),
    );
    // Paid: the next payroll starts on 1.5 x again. Not paid (Cancel, or a
    // warning tapped to fix a worker): the choice stays.
    if (done != null) weekendTariffs.value = {...weekendTariffs.value}..remove(farm?.id ?? '');
    final slips = done;
    if (slips == null || !context.mounted) return;
    final total = slips.fold<double>(0, (s, p) => s + p.$1.nett);
    showToast(context, 'Payroll run for $farmLabel: ${slips.length} workers, ${fmtR(total)} nett');
    final print = await confirmDialog(
      context,
      title: 'Print payslips?',
      message: 'A summary page for $farmLabel followed by every payslip. (Also later under Reports > Payslip history.)',
      confirmLabel: 'Print',
    );
    if (print && context.mounted) {
      await showPdfPreview(context, () => buildRunPdf(farmName: farmLabel, slips: slips, tuckShops: _tuckShops(farmLines)),
          title: 'Payslips: $farmLabel', print: () => buildRunPdf(farmName: farmLabel, slips: slips, tuckShops: _tuckShops(farmLines), twoPerPage: true));
    }
  }

  Future<void> _exportCsv() async {
    final rows = <List<dynamic>>[
      ['Farm', 'Employee', 'Since', 'Hours', 'Tariff/hr', 'Hours pay', 'Kg picked', 'Kg pay', 'Extra pay', 'Gross', 'PAYE', 'UIF', 'Rent', 'Loan', 'Tuck shop', 'Bank fee', 'Other deductions', 'Total deductions', 'Nett'],
      for (final (farm, farmLines) in byFarm(lines, data.farms))
        for (final l in farmLines)
          [
            farmShort(farm),
            l.employee.displayName,
            l.since ?? '',
            _r(l.hours),
            l.tariff,
            _r(l.hoursPay),
            _r(l.kg),
            _r(l.kgPay),
            _r(l.extraPay),
            _r(l.gross),
            _r(l.paye),
            _r(l.uif),
            l.rent,
            l.loan,
            _r(l.tuckshop),
            l.bankFee,
            _r(l.extraDeductions),
            _r(l.deductions),
            _r(l.nett),
          ],
    ];
    await Share.share(const ListToCsvConverter().convert(rows), subject: 'hours-summary-${toDateStr(payUpTo)}.csv');
  }
}

/// A member's salary info: monthly salary, PAYE and UIF on it, nett, how
/// they're paid and when last paid. Set in List (the member's details).
class _MemberCard extends StatelessWidget {
  const _MemberCard(this.m, {required this.data});
  final Employee m;
  final HoursData data;

  @override
  Widget build(BuildContext context) {
    final salary = m.monthlySalary ?? 0;
    final paye = calcMonthlyPAYE(salary);
    final uifOn = m.uifDeducted;
    final uif = uifOn ? calcUIF(salary) : 0.0;
    final farm = data.farms.where((f) => f.id == m.farmId).firstOrNull;
    final paid = (data.payslips ?? const <Payslip>[]).where((p) => p.employeeId == m.id).map((p) => p.paidDate).fold<String?>(
        null, (a, b) => a == null || b.compareTo(a) > 0 ? b : a);
    // Members are all paid by bank transfer.
    final account = [m.bankName, m.bankAccountNo].where((v) => (v ?? '').trim().isNotEmpty).join(' ');
    final method = 'Paid by bank transfer${account.isEmpty ? '' : ' ($account)'}';
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(m.displayName, style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            Text([if (farm != null) farmShort(farm), if (!m.onPayroll) 'not on payroll', method].join(' · '),
                style: const TextStyle(color: NaniniColors.muted)),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => runOnce('member_bank', () => editMemberBank(context, m)),
                icon: const Icon(Icons.account_balance_outlined, size: 18),
                label: Text(account.isEmpty ? 'Add bank account' : 'Bank account'),
              ),
            ),
            if (m.onPayroll) ...[
              const SizedBox(height: 6),
              AmountRow('Monthly salary', salary),
              if (paye > 0) AmountRow('PAYE', -paye),
              if (uif > 0) AmountRow('UIF', -uif),
              const Divider(),
              AmountRow('Nett salary', salary - paye - uif, bold: true),
              Text(paid == null ? 'Not paid here yet' : 'Last paid ${fmtDateDisplay(paid)}', style: const TextStyle(color: NaniniColors.muted)),
            ],
            // Members loan repayments: recorded here, never on payroll.
            MemberLoanSection(m, key: ValueKey('loan-${m.id}')),
          ],
        ),
      ),
    );
  }
}

class _LineTile extends StatefulWidget {
  const _LineTile(this.l, {this.farms = const [], this.onTap});
  final PayLine l;

  /// For naming each tuck shop's line (by its farm).
  final List<Farm> farms;

  /// Office correction of this worker's tariff, rent, loan or extra pay.
  final VoidCallback? onTap;

  @override
  State<_LineTile> createState() => _LineTileState();
}

/// Name and nett; tap the name to see how the pay is worked out.
class _LineTileState extends State<_LineTile> {
  bool open = false;

  /// The tuck shop debt per shop ([tuckshopByShop]): one shop, a plain "Tuck
  /// shop"; more, each named after its farm.
  List<(String, double)> _tuckByShop(PayLine l) {
    final owed = tuckshopByShop(l, widget.farms);
    if (owed.length <= 1) return [('Tuck shop', l.tuckshop)];
    return [for (final (id, amount) in owed) ('Tuck shop ${farmShort(widget.farms.where((f) => f.id == id).firstOrNull)}', amount)];
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.l;
    const muted = NaniniColors.muted;
    // One line per step of the sum: + pay, − deductions, = totals.
    Widget line(String sign, String label, double amount, {bool bold = false, Color? color}) {
      final style = TextStyle(fontSize: 14, fontWeight: bold ? FontWeight.w700 : FontWeight.w400, color: color);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 18,
              child: Text(sign, style: style.copyWith(fontWeight: FontWeight.w700)),
            ),
            Expanded(child: Text(label, style: style, softWrap: true)),
            const SizedBox(width: 8),
            Text(fmtR(amount), style: style),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 2, 4, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: () => setState(() => open = !open),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        Icon(open ? Icons.expand_less : Icons.expand_more, size: 20, color: NaniniColors.muted),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(l.employee.displayName, style: Theme.of(context).textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700)),
                        ),
                        Text(
                          fmtR(l.nett),
                          style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: l.nett < 0 ? NaniniColors.red : NaniniColors.ink),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              if (widget.onTap != null)
                IconButton(tooltip: 'Change tariff, rent, loan or extra pay', icon: const Icon(Icons.edit_outlined, size: 20), onPressed: widget.onTap),
            ],
          ),
          if (open)
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 12, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (l.tariffHours > 0) line('+', '${fmtHours(_r(l.tariffHours))} × ${fmtRCents(l.tariff)}', l.tariffHours * l.tariff),
                  // Saturday's and Sunday's at the worker's own tariff: each its hours and tariff.
                  for (final d in l.weekendDays) line('+', '${fmtHours(_r(d.hours))} × ${fmtRCents(d.rate)}', d.hours * d.rate),
                  for (final x in l.specialHours.where((x) => !x.description.startsWith('Hours worked : ')))
                    line('+', '${x.description}: ${fmtHours(_r(x.hours))} × ${fmtRCents(x.rate)}', x.pay),
                  // A line per kg rate (a new rate from a date in the period).
                  for (final k in l.kgLines)
                    line('+', '${k['days']} ${k['days'] == 1 ? 'day' : 'days'}, ${_r(k['kg'] as double)} kg × ${fmtRCents(k['rate'] as double)}', k['amount'] as double),
                  for (final x in l.payExtras)
                    line(
                      '+',
                      x.hours != null && x.hours! > 0 ? '${x.description}: ${fmtHours(_r(x.hours!))} × ${fmtRCents(x.rate ?? 0)}' : x.description,
                      x.amount,
                    ),
                  if (l.salary > 0) line('+', 'Salary', l.salary),
                  line('=', 'Gross', l.gross, bold: true),
                  if (l.paye > 0) line('−', 'PAYE', l.paye, color: muted),
                  if (l.uif > 0) line('−', 'UIF', l.uif, color: muted),
                  if (l.rent > 0) line('−', 'Rent', l.rent, color: muted),
                  if (l.loan > 0) line('−', 'Loan', l.loan, color: muted),
                  // A line per shop owed at (Limpopodraai, Haaskraal), like the phones' Payslips.
                  for (final (shop, amount) in _tuckByShop(l))
                    if (amount.abs() > 0.005) line('−', shop, amount, color: muted),
                  if (l.bankFee > 0) line('−', 'Bank fee', l.bankFee, color: muted),
                  for (final x in l.deductionExtras) line('−', x.description, x.amount, color: muted),
                  if (l.atmCarry > 0) line('−', 'ATM rounding from last pay', l.atmCarry, color: muted),
                  if (l.deductions > 0) line('=', 'Nett', l.nett, bold: true, color: l.nett < 0 ? NaniniColors.red : null),
                  // Paid by ATM: rounded up to the next R20; the extra comes off the next pay.
                  if (l.paidByAtm && l.nett > 0) line('', 'ATM pays (next R20)', l.atmPay, bold: true),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// How the nett is paid out -- an allocation of it, so each is shown
/// negative and together they come to exactly the nett shown above: by bank
/// transfer, in cash and by ATM. Every worker is in exactly one. The amounts
/// are whole rands like the nett, so any rand lost to rounding goes to the
/// biggest one.
List<Widget> _byMethod(List<PayLine> lines) {
  final split = payoutSplit(lines);
  return [
    AmountRow('  by bank transfer', -split[PaymentMethod.bank]!, color: NaniniColors.muted),
    AmountRow('  in cash', -split[PaymentMethod.cash]!, color: NaniniColors.muted),
    AmountRow('  by ATM', -split[PaymentMethod.atm]!, color: NaniniColors.muted),
  ];
}

/// The nett of [lines] per way of paying, in whole rands that add up to the
/// nett rounded to the rand.
@visibleForTesting
Map<PaymentMethod, double> payoutSplit(List<PayLine> lines) {
  double of(PaymentMethod m) => lines.where((l) => l.employee.paymentMethod == m).fold<double>(0, (s, l) => s + l.nett);
  final exact = {for (final m in PaymentMethod.values) m: of(m)};
  final rounded = {for (final e in exact.entries) e.key: e.value.roundToDouble()};
  final total = exact.values.fold<double>(0, (a, b) => a + b).roundToDouble();
  final diff = total - rounded.values.fold<double>(0, (a, b) => a + b);
  if (diff != 0) {
    final biggest = rounded.keys.reduce((a, b) => exact[a]!.abs() >= exact[b]!.abs() ? a : b);
    rounded[biggest] = rounded[biggest]! + diff;
  }
  return rounded;

}

double _r(double v) => (v * 100).roundToDouble() / 100;

/// All farms: a table of each farm's (and the members') workers, hours,
/// gross, deductions and nett, with the total.
class _FarmTotals extends StatelessWidget {
  const _FarmTotals({required this.rows});
  final List<(String, List<PayLine>)> rows;

  @override
  Widget build(BuildContext context) {
    double sum(List<PayLine> l, double Function(PayLine) f) => l.fold<double>(0, (s, x) => s + f(x));
    final all = [for (final (_, l) in rows) ...l];
    final head = Theme.of(context).textTheme.labelMedium?.copyWith(fontWeight: FontWeight.w700, color: NaniniColors.rustDark);
    const bold = TextStyle(fontWeight: FontWeight.w700);
    Widget cell(String t, {TextStyle? style, bool left = false}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          child: Text(t, textAlign: left ? TextAlign.left : TextAlign.right, style: style, softWrap: false),
        );
    TableRow row(String name, List<PayLine> l, {bool total = false}) => TableRow(
          decoration: total ? const BoxDecoration(border: Border(top: BorderSide(color: NaniniColors.line, width: 2))) : null,
          children: [
            cell(name, style: total ? bold : null, left: true),
            cell('${l.length}', style: total ? bold : null),
            cell(fmtHours(_r(sum(l, (x) => x.hours))), style: total ? bold : null),
            cell(fmtR(sum(l, (x) => x.gross)), style: total ? bold : null),
            cell(fmtR(-sum(l, (x) => x.deductions)), style: total ? bold : null),
            cell(fmtR(sum(l, (x) => x.nett)), style: bold),
            // How the nett is paid out.
            for (final m in const [PaymentMethod.cash, PaymentMethod.atm, PaymentMethod.bank]) cell(fmtR(payoutSplit(l)[m]), style: total ? bold : null),
          ],
        );
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Totals per farm', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Table(
                defaultColumnWidth: const IntrinsicColumnWidth(),
                children: [
                  TableRow(
                    decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: NaniniColors.line))),
                    children: [
                      for (final (t, left) in [
                        ('Farm', true), ('Workers', false), ('Hours', false), ('Gross', false), ('Deductions', false), ('Nett', false),
                        ('Cash', false), ('ATM', false), ('EFT', false),
                      ])
                        cell(t, style: head, left: left),
                    ],
                  ),
                  for (final (name, l) in rows) row(name, l),
                  if (rows.length > 1) row('Total', all, total: true),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

