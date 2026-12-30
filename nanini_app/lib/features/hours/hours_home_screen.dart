import 'package:flutter/material.dart';

import '../capture/capture_models.dart';
import '../capture/captured_review_screen.dart';
import '../capture/capture_repository.dart';
import '../../theme/nanini_theme.dart';

import 'package:provider/provider.dart';

import '../../core/auth/app_modules.dart';
import '../../core/auth/session.dart';
import '../../core/auth/admin_gate.dart';
import '../../core/formatters.dart';
import '../../core/run_once.dart';
import '../../core/widgets/toast.dart';
import '../../core/widgets/nanini_app_bar.dart';
import '../employees/employee_list_tab.dart';
import '../employees/employees_models.dart';
import 'hours_data.dart';
import 'hours_models.dart';
import 'hours_repository.dart';
import 'hours_reports_screen.dart';
import 'hours_summary_screen.dart';
import 'payroll_history.dart';
import 'hours_payslip_preview.dart' show showPdfPreview, buildWorkGroupsPdf;
import 'timesheet_pdf.dart';
import 'pay_run.dart';
import 'pickers_models.dart';
import 'pickers_screen.dart';
import 'pay_widgets.dart';

/// Employees (hub tile): Summary -- pay since the last pay per worker and
/// farm, and running payroll -- List (every employee's details, farms and
/// groups) and Reports. The farm managers'
/// check before pay (hours, tariffs, extra pay, deductions) is done on their
/// phones in Nanini Capture > Payslips and arrives in the captured inbox.
class HoursHomeScreen extends StatefulWidget {
  const HoursHomeScreen({super.key});
  @override
  State<HoursHomeScreen> createState() => _HoursHomeScreenState();
}

class _HoursHomeScreenState extends State<HoursHomeScreen> {
  final repo = HoursRepository();
  late final data = HoursData(repo);
  int index = 0;
  String? farmId;

  /// Opened on the user's own farm (once the farms are in); null: all farms.
  bool _farmSet = false;
  DateTime payUpTo = DateTime.now();

  @override
  void initState() {
    super.initState();
    // The Saturday and Sunday tariff chosen in Run payroll, kept on this device.
    loadWeekendTariffs();
  }

  @override
  void dispose() {
    data.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isManager = context.watch<Session>().isAdmin;
    final items = [
      const BottomNavigationBarItem(icon: Icon(Icons.summarize_outlined), label: 'Summary'),
      const BottomNavigationBarItem(icon: Icon(Icons.people_alt_outlined), label: 'List'),
      if (isManager) const BottomNavigationBarItem(icon: Icon(Icons.bar_chart), label: 'Reports'),
    ];
    final safeIndex = index >= items.length ? 0 : index;

    return Scaffold(
      appBar: NaniniAppBar(
        title: 'Employees',
        actions: [
          // Hours are logged on the phones (Nanini Capture > HOURS): no Add hours here.
          // Who is in each of a farm's work groups, to print.
          IconButton(
            tooltip: 'Print work groups',
            icon: const Icon(Icons.groups_outlined),
            onPressed: () => runOnce('hours_home.groups', () => _printWorkGroups(context)),
          ),
          // A month's blank timesheets for a farm, filled in by hand on the farm.
          IconButton(
            tooltip: 'Print timesheets',
            icon: const Icon(Icons.description_outlined),
            onPressed: () => runOnce('hours_home.timesheets', () => _printTimesheets(context)),
          ),
          // Picking per kg (Doornbult): kg rates and the scale sheets.
          IconButton(
            key: const Key('hours_pickers'),
            tooltip: 'Pickers (kg)',
            icon: const Icon(Icons.scale_outlined),
            onPressed: () {
              final farm = data.farms.where((f) => farmPicks(f.name)).firstOrNull;
              if (farm == null) return showToast(context, 'Still loading -- try again in a moment.');
              Navigator.of(context).push(MaterialPageRoute(builder: (_) => PickersScreen(data: data, farm: farm)));
            },
          ),
          // Nothing to approve here: what the phones send goes straight in.
        ],
      ),
      body: safeIndex == 2
          ? HoursReportsScreen(repo: repo)
          : safeIndex == 1
          ? const EmployeeListTab()
          : ListenableBuilder(
              // The Saturday and Sunday tariff chosen in Run payroll: the lines paid at it.
              listenable: Listenable.merge([data, weekendTariffs]),
              builder: (context, _) {
                if (!_farmSet && data.farms.isNotEmpty) {
                  _farmSet = true;
                  farmId ??= usersFarm(myDefaultFarm(context), data.farms, (f) => f.name)?.id;
                }
                // The Members tab (salaries) is for admins only.
                final scope = farmId == kMembersScope && !isManager ? null : farmId;
                // Members are paid once a month (automatically on the last
                // Friday): already paid in pay up to's month, nothing to run.
                final monthStart = '${toDateStr(payUpTo).substring(0, 7)}-01';
                bool paidThisMonth(String id) => (data.payslips ?? const <Payslip>[]).any((p) => p.employeeId == id && p.periodEnd.compareTo(monthStart) >= 0);
                final lines = data.loaded
                    ? withWeekendTariffs(buildPayRun(
                        payUpTo: toDateStr(payUpTo),
                        employees: data.employees!,
                        entries: data.entries!,
                        kgEntries: data.kgEntries!,
                        purchases: data.purchases!,
                        payslips: data.payslips!,
                        extras: data.extras,
                        bankFeeFarms: bankFeeFarmIds(data.farms),
                      ).where((l) => scope == kMembersScope ? l.employee.isMember && !paidThisMonth(l.employee.id) : !l.employee.isMember && (scope == null || l.employee.farmId == scope)).toList(), data.farms, (f) => farmLastPay(data, f))
                    : <PayLine>[];
                final members = isManager ? (data.employees ?? const <Employee>[]).where((e) => e.isMember).toList() : <Employee>[];
                return HoursSummaryScreen(
                  data: data,
                  lines: lines,
                  scopeBar: Column(mainAxisSize: MainAxisSize.min, children: [
                    const _WaitingNote(),
                    PayScopeBar(
                    farms: data.farms,
                    farmId: scope,
                    payUpTo: payUpTo,
                    onFarm: (f) => setState(() => farmId = f),
                    onPayUpTo: (d) => setState(() => payUpTo = d),
                    showMembers: members.isNotEmpty,
                  ),
                  ]),
                  memberInfo: scope == kMembersScope ? members : null,
                  farmId: scope == kMembersScope ? kMembersRunGroup : scope,
                  payUpTo: payUpTo,
                  farmName: scope == null ? null : scope == kMembersScope ? 'Members' : farmShort(data.farms.where((f) => f.id == scope).firstOrNull),
                );
              },
            ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: safeIndex,
        onTap: (i) async {
          if (i == 2 && !isManager) {
            if (!await requireAdmin(context)) return;
          }
          setState(() => index = i);
        },
        items: items,
      ),
    );
  }

  /// The people in each of a farm's work groups (from any farm), and the
  /// farm's people in none, to print with the letterhead.
  Future<void> _printWorkGroups(BuildContext context) async {
    final farms = data.farms;
    final employees = data.employees;
    if (farms.isEmpty || employees == null) {
      showToast(context, 'Still loading -- try again in a moment.');
      return;
    }
    final List<EmployeeGroup> groups;
    try {
      groups = await data.employeesRepo.watchGroups().first;
    } catch (e) {
      if (context.mounted) showToast(context, 'Could not load the work groups: $e', isError: true);
      return;
    }
    var farm = farms.where((f) => f.id == farmId).firstOrNull ?? farms.first;
    if (!context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Print work groups'),
          content: DropdownButtonFormField<String>(
            initialValue: farm.id,
            decoration: const InputDecoration(labelText: 'Farm'),
            items: [for (final f in farms) DropdownMenuItem(value: f.id, child: Text(farmShort(f)))],
            onChanged: (v) => setLocal(() => farm = farms.firstWhere((f) => f.id == v)),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Show')),
          ],
        ),
      ),
    );
    if (ok != true || !context.mounted) return;
    final today = toDateStr(DateTime.now());
    final people = employees.where((e) => !e.hasLeftBy(today) && !e.isMember).toList();
    String surname(Employee e) => ((e.surname ?? '').trim().isNotEmpty ? e.surname! : e.lastName).trim().toLowerCase();
    List<Employee> sorted(Iterable<Employee> list) => list.toList()
      ..sort((a, b) => surname(a) != surname(b) ? surname(a).compareTo(surname(b)) : a.firstName.toLowerCase().compareTo(b.firstName.toLowerCase()));
    final farmGroups = groups.where((g) => g.farmId == farm.id).toList()..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final ids = {for (final g in farmGroups) g.id};
    final groupFarm = {for (final g in groups) g.id: g.farmId};
    final sections = [
      for (final g in farmGroups)
        if (sorted(people.where((e) => e.currentGroupId == g.id)) case final list when list.isNotEmpty) (g.name, list),
      // The farm's people in none of its groups (nor another farm's).
      if (sorted(people.where((e) => e.farmId == farm.id && !ids.contains(e.currentGroupId) && groupFarm[e.currentGroupId] == null))
          case final rest when rest.isNotEmpty)
        ('Not in a work group', rest),
    ];
    await showPdfPreview(
      context,
      () => buildWorkGroupsPdf(
        farmName: farmShort(farm),
        groups: sections,
        paidAt: (e) => farmShort(farms.where((f) => f.id == e.farmId).firstOrNull),
        date: today,
      ),
      title: 'Work groups: ${farmShort(farm)}',
    );
  }

  /// A month's blank timesheets for a farm -- one list, or a sheet per work
  /// group (harvest time) -- to print (nothing is saved).
  Future<void> _printTimesheets(BuildContext context) async {
    final farms = data.farms;
    final employees = data.employees;
    if (farms.isEmpty || employees == null) {
      showToast(context, 'Still loading -- try again in a moment.');
      return;
    }
    final List<EmployeeGroup> groups;
    try {
      groups = await data.employeesRepo.watchGroups().first;
    } catch (e) {
      if (context.mounted) showToast(context, 'Could not load the work groups: $e', isError: true);
      return;
    }
    // This month, or next month from the 20th (printed before it starts).
    final now = DateTime.now();
    var month = now.day >= 20 ? DateTime(now.year, now.month + 1) : DateTime(now.year, now.month);
    var farm = farms.where((f) => f.id == farmId).firstOrNull ?? farms.first;
    // A sheet per work group (e.g. Limpopodraai's potato harvest); else one list.
    var byGroup = false;
    const names = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September', 'October', 'November', 'December'];
    // From the day after the farm's previous payroll to the month's last Friday.
    List<DateTime> sheetDays() =>
        timesheetDays(month, paidUpTo: farmPayEnds(data.payslips ?? const <Payslip>[], farm.id, data.employees ?? const <Employee>[]));
    String dayMonth(DateTime d) => '${d.day} ${names[d.month - 1].substring(0, 3)}';
    if (!context.mounted) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) {
          final sheets = timesheetsFor(farm, employees, groups, month, byGroup: byGroup, paidHereToo: true, hours: data.entries ?? const [], kg: data.kgEntries ?? const []);
          final days = sheetDays();
          return AlertDialog(
            title: const Text('Print timesheets'),
            content: SizedBox(
              width: 380,
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                DropdownButtonFormField<String>(
                  initialValue: farm.id,
                  decoration: const InputDecoration(labelText: 'Farm'),
                  items: [for (final f in farms) DropdownMenuItem(value: f.id, child: Text(farmShort(f)))],
                  onChanged: (v) => setLocal(() => farm = farms.firstWhere((f) => f.id == v)),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<DateTime>(
                  initialValue: month,
                  decoration: const InputDecoration(labelText: 'Month'),
                  items: [
                    for (var i = -1; i <= 2; i++)
                      if (DateTime(now.year, now.month + i) case final m)
                        DropdownMenuItem(value: m, child: Text('${names[m.month - 1]} ${m.year}')),
                  ],
                  onChanged: (v) => setLocal(() => month = v ?? month),
                ),
                const SizedBox(height: 6),
                Text('Days: ${dayMonth(days.first)} to ${dayMonth(days.last)} (${days.length} days)', style: const TextStyle(color: NaniniColors.muted)),
                if (groups.any((g) => g.farmId == farm.id))
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: byGroup,
                    title: const Text('A sheet per work group'),
                    subtitle: const Text('e.g. at potato harvest time'),
                    onChanged: (v) => setLocal(() => byGroup = v),
                  ),
                const SizedBox(height: 12),
                for (final t in sheets) Text('${t.title}: ${t.workers.length} workers', style: const TextStyle(color: NaniniColors.muted)),
              ]),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
              FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Show')),
            ],
          );
        },
      ),
    );
    if (ok != true || !context.mounted) return;
    final label = '${names[month.month - 1]} ${month.year}';
    await showPdfPreview(
      context,
      () => buildTimesheetsPdf(
        farmName: farmShort(farm),
        farmId: farm.id,
        month: month,
        sheets: timesheetsFor(farm, employees, groups, month, byGroup: byGroup, paidHereToo: true, hours: data.entries ?? const [], kg: data.kgEntries ?? const []),
        days: sheetDays(),
        allEmployeeIds: [for (final e in employees) e.id],
      ),
      landscape: true,
      title: 'Timesheets: ${farmShort(farm)} $label',
    );
  }
}

/// Hours, picking and payslip checks sent from the phones but not yet
/// approved aren't in Summary: say so, with the way to the inbox.
class _WaitingNote extends StatelessWidget {
  const _WaitingNote();

  static const _modules = [...CaptureModule.hoursModules];

  @override
  Widget build(BuildContext context) => StreamBuilder<List<CaptureEntry>>(
        stream: CaptureRepository().watchPending(_modules),
        builder: (context, snap) {
          final n = snap.data?.length ?? 0;
          if (n == 0) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
            child: Card(
              color: NaniniColors.amber.withValues(alpha: 0.15),
              margin: EdgeInsets.zero,
              child: ListTile(
                leading: const Icon(Icons.move_to_inbox_outlined, color: NaniniColors.amber),
                title: Text('$n from the phones still to approve'),
                subtitle: const Text('Picking and payslip checks only count here once approved (hours from the phones go in by themselves).'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute(builder: (_) => const CapturedReviewScreen(title: 'Employees', modules: _modules)),
                ),
              ),
            ),
          );
        },
      );
}
