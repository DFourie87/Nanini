import '../../core/formatters.dart';
import '../employees/employees_models.dart';
import '../tuckshop/tuckshop_models.dart';
import 'hours_models.dart';

/// The bank's fee for drawing a worker's pay in cash, taken off the pay of
/// Haaskraal's workers paid in cash (as chosen on the Summary tab).
const kBankFee = 110.0;

/// The farms whose workers pay the bank fee: Haaskraal.
Set<String> bankFeeFarmIds(Iterable<Farm> farms) => {for (final f in farms) if (f.name.toLowerCase().contains('haaskraal')) f.id};

/// What hours on a Saturday or a Sunday can be paid at, times the hour's
/// tariff (the worker's, or a work group's own): chosen per day in Run
/// payroll when weekend hours were clocked. Normal tariff by default
/// (Haaskraal: 1.5 x, see [defaultWeekendFactor]).
const kWeekendFactors = [1.0, 1.5, 2.0];

/// The Saturday and Sunday tariff Run payroll starts on: 1.5 x at
/// Haaskraal, the normal tariff on the other farms. Can still be changed.
double defaultWeekendFactor(Farm? farm) => farm != null && farm.name.toLowerCase().contains('haaskraal') ? 1.5 : 1.0;

String weekendFactorLabel(double f) => f == 1.0 ? 'Normal tariff' : '${f == 1.5 ? '1.5' : f.toStringAsFixed(0)} x tariff';

/// DateTime.saturday or DateTime.sunday, else null.
int? _weekendDay(String date) {
  final d = DateTime.tryParse(date);
  return d != null && (d.weekday == DateTime.saturday || d.weekday == DateTime.sunday) ? d.weekday : null;
}

/// One employee's pay since their last payslip, up to the "pay up to" date --
/// what Payslips (capture phones) checks and the Summary tab totals and pays.
class PayLine {
  PayLine({
    required this.employee,
    required this.since,
    required this.entries,
    required this.kgEntries,
    required this.purchases,
    this.extras = const [],
    this.bankFeeFarm = false,
    this.saturdayFactor = 1.0,
    this.sundayFactor = 1.0,
    this.atmCarry = 0,
  });
  final Employee employee;

  /// The extra the last ATM pay was rounded up by ([Payslip.atmRounding]):
  /// taken off this pay.
  final double atmCarry;

  /// Hours on a Saturday / a Sunday are paid at this many times the tariff
  /// ([kWeekendFactors]), as chosen in Run payroll; 1: the normal tariff.
  final double saturdayFactor;
  final double sundayFactor;

  /// [l] with hours on a Saturday and a Sunday paid at these factors.
  PayLine withWeekend(double saturday, double sunday) => PayLine(
        employee: employee,
        since: since,
        entries: entries,
        kgEntries: kgEntries,
        purchases: purchases,
        extras: extras,
        bankFeeFarm: bankFeeFarm,
        saturdayFactor: saturday,
        sundayFactor: sunday,
        atmCarry: atmCarry,
      );

  /// [e] was clocked on a Saturday ([DateTime.saturday]) or a Sunday: what
  /// the weekend choice is for (at the worker's or a work group's tariff).
  bool onWeekend(HoursEntry e, int day) => _weekendDay(e.date) == day;

  double weekendDayHours(int day) => entries.where((e) => onWeekend(e, day)).fold<double>(0, (s, e) => s + e.hours);

  double _factor(int day) => day == DateTime.saturday ? saturdayFactor : sundayFactor;

  /// [e] is weekend work at a work group's tariff paid at another factor
  /// than the tariff.
  bool atWeekendRate(HoursEntry e) =>
      e.specialRate != null && switch (_weekendDay(e.date)) { final d? => _factor(d) != 1.0, null => false };

  /// [e] is weekend work at the worker's own tariff: a line of its own.
  bool ownWeekend(HoursEntry e) => e.specialRate == null && _weekendDay(e.date) != null;

  /// Hours on a Saturday and a Sunday at the worker's own tariff.
  double get weekendHours => entries.where(ownWeekend).fold<double>(0, (s, e) => s + e.hours);

  /// The worker's own-tariff hours on Saturday and on Sunday, each at its
  /// tariff (the tariff times the day's factor): the Summary's lines.
  List<({int day, double hours, double rate})> get weekendDays => [
        for (final day in const [DateTime.saturday, DateTime.sunday])
          if (entries.where((e) => e.specialRate == null && onWeekend(e, day)).fold<double>(0, (s, e) => s + e.hours) case final h when h > 0)
            (day: day, hours: h, rate: tariff * _factor(day)),
      ];

  /// On a farm whose workers pay the bank fee (Haaskraal).
  final bool bankFeeFarm;

  /// Hours and kg dated after this day count (the last pay's end date);
  /// null when this employee (and their farm) has never been paid here.
  final String? since;
  final List<HoursEntry> entries;
  final List<KgEntry> kgEntries;

  /// Tuck shop purchases not yet taken off a payslip.
  final List<TuckshopPurchase> purchases;

  /// Extra pay not yet paid (bonus, hours at another rate...), and extra
  /// deductions not yet taken ([PayExtra.isDeduction]).
  final List<PayExtra> extras;
  List<PayExtra> get payExtras => extras.where((x) => !x.isDeduction).toList();
  List<PayExtra> get deductionExtras => extras.where((x) => x.isDeduction).toList();
  double get extraPay => payExtras.fold<double>(0, (s, x) => s + x.amount);

  /// Extra deductions: taken off the pay, not off the gross (PAYE and UIF
  /// are on the gross).
  double get extraDeductions => deductionExtras.fold<double>(0, (s, x) => s + x.amount);

  double get hours => entries.fold<double>(0, (s, e) => s + e.hours);

  /// The employee's tariff (rate per hour on their record) -- checked in the
  /// Tariff step and used for the whole period.
  double get tariff => employee.ratePerHour ?? 0;

  /// Hours paid at the tariff on a weekday: all but those at a work group's
  /// own tariff and the weekend's ([weekendDays], a line of their own).
  double get tariffHours => entries.where((e) => e.specialRate == null && !ownWeekend(e)).fold<double>(0, (s, e) => s + e.hours);

  /// What hours at a work group's tariff are paid at: the group's tariff,
  /// or the worker's own when that's higher (potatoes: R28.00, or more).
  double groupRate(HoursEntry e) => e.specialRate! < tariff ? tariff : e.specialRate!;

  /// Hours at a work group's own tariff (e.g. the potato harvest at
  /// Limpopodraai), per rate, with the group they were clocked in.
  List<SpecialHours> get specialHours {
    final byRate = <double, SpecialHours>{};
    final names = <double, Set<String>>{};
    for (final e in entries.where((e) => e.specialRate != null && !atWeekendRate(e))) {
      final rate = groupRate(e);
      final s = byRate[rate];
      byRate[rate] = SpecialHours(rate: rate, hours: (s?.hours ?? 0) + e.hours);
      // Hours without a group name (captured person by person) count with the group's.
      if ((e.groupName ?? '').trim().isNotEmpty) (names[rate] ??= {}).add(e.groupName!.trim());
    }
    for (final r in byRate.keys.toList()) {
      final n = names[r];
      if (n != null && n.length == 1) byRate[r] = SpecialHours(rate: r, hours: byRate[r]!.hours, group: n.single);
    }
    // Weekend hours at the worker's tariff: a line each for Saturday and
    // Sunday when their tariffs differ, else one for the weekend.
    final days = weekendDays;
    final weekend = <SpecialHours>[
      if (days.length == 2 && days[0].rate == days[1].rate)
        SpecialHours(rate: days[0].rate, hours: days[0].hours + days[1].hours, label: 'Hours worked : Weekend')
      else if (saturdayFactor == sundayFactor)
        for (final d in days) SpecialHours(rate: d.rate, hours: d.hours, label: 'Hours worked : Weekend')
      else
        for (final d in days) SpecialHours(rate: d.rate, hours: d.hours, label: 'Hours worked : ${d.day == DateTime.saturday ? 'Saturday' : 'Sunday'}'),
    ];
    // At a work group's tariff, a chosen factor: per day and group tariff.
    for (final (day, name) in [(DateTime.saturday, 'Saturday'), (DateTime.sunday, 'Sunday')]) {
      final f = _factor(day);
      if (f == 1.0) continue;
      final group = <double, (double, Set<String>)>{};
      for (final e in entries.where((e) => onWeekend(e, day) && e.specialRate != null)) {
        final g = group[groupRate(e)];
        group[groupRate(e)] = ((g?.$1 ?? 0) + e.hours, {...?g?.$2, if ((e.groupName ?? '').trim().isNotEmpty) e.groupName!.trim()});
      }
      for (final r in group.keys.toList()..sort()) {
        final (h, names) = group[r]!;
        final what = names.length == 1 ? names.single : 'group tariff';
        weekend.add(SpecialHours(rate: r * f, hours: h, label: 'Hours: $name, $what (${weekendFactorLabel(f)})'));
      }
    }
    return [
      ...byRate.values.toList()..sort((a, b) => a.rate.compareTo(b.rate)),
      ...weekend,
    ];
  }

  double get specialPay => specialHours.fold<double>(0, (s, x) => s + x.pay);
  double get hoursPay => tariffHours * tariff + specialPay;

  double get kg => kgEntries.fold<double>(0, (s, k) => s + k.kg);
  double get kgPay => kgEntries.fold<double>(0, (s, k) => s + k.gross);
  double get kgRate => kg > 0 ? kgPay / kg : 0;

  /// Days with kg picked.
  int get kgDays => {for (final k in kgEntries) k.date}.length;

  /// The kg per rate (a new rate from a date in the period: a line each),
  /// in date order: {from, days, kg, rate, amount}.
  List<Map<String, dynamic>> get kgLines {
    final out = <Map<String, dynamic>>[];
    for (final k in kgEntries) {
      final last = out.lastOrNull;
      if (last != null && ((last['rate'] as double) - k.ratePerKg).abs() < 0.00001) {
        last['kg'] = (last['kg'] as double) + k.kg;
        last['amount'] = (last['amount'] as double) + k.gross;
        (last['_days'] as Set<String>).add(k.date);
      } else {
        out.add({'from': k.date, 'kg': k.kg, 'rate': k.ratePerKg, 'amount': k.gross, '_days': {k.date}});
      }
    }
    return [for (final l in out) {'from': l['from'], 'days': (l['_days'] as Set).length, 'kg': l['kg'], 'rate': l['rate'], 'amount': l['amount']}];
  }

  /// A member's fixed salary for this pay run.
  double get salary => employee.monthlySalary ?? 0;

  double get gross => hoursPay + kgPay + extraPay + salary;

  /// PAYE when the pay is over the tax threshold (the SARS tables).
  double get paye => calcMonthlyPAYE(gross);

  /// UIF: always on the EMP201; else as chosen in Payslips, until chosen
  /// when an ID/passport is on file (see [Employee.uifDeducted]).
  bool get deductsUif => employee.uifDeducted;
  double get uif => deductsUif ? calcUIF(gross) : 0;
  double get rent => employee.rentDeduction ?? 0;
  double get loan => employee.loanDeduction ?? 0;
  double get tuckshop => purchases.fold<double>(0, (s, p) => s + p.revenue);

  /// The bank fee ([kBankFee]): Haaskraal, as chosen (else when paid in cash).
  double get bankFee => bankFeeFarm && !employee.isMember && employee.bankFeeDeducted ? kBankFee : 0;
  double get deductions => paye + uif + rent + loan + tuckshop + bankFee + extraDeductions + atmCarry;
  double get nett => gross - deductions;

  bool get paidByAtm => employee.paymentMethod == PaymentMethod.atm;

  /// Paid by ATM: the nett rounded up to the next R20 (the ATMs have no R10
  /// notes); the extra ([atmRounding]) comes off the next pay. Else the nett.
  double get atmPay => paidByAtm ? atmRoundUp(nett) : nett;
  double get atmRounding => paidByAtm ? double.parse((atmPay - nett).toStringAsFixed(2)) : 0;

  /// Logged at a rate other than today's tariff (e.g. before a raise).
  bool get tariffDiffers => entries.any((e) => e.specialRate == null && e.rate > 0 && (e.rate - tariff).abs() > 0.005);

  /// First day this payslip covers: the day after the last pay, else the
  /// earliest day with hours, kg or a tuck shop purchase.
  String periodStart(String payUpTo) {
    final s = parseDateStr(since);
    if (s != null) return toDateStr(s.add(const Duration(days: 1)));
    final dates = [...entries.map((e) => e.date), ...kgEntries.map((k) => k.date), ...purchases.map((p) => p.date), ...extras.map((x) => x.date)]..sort();
    return dates.isEmpty ? payUpTo : dates.first;
  }
}

/// [nett] rounded up to the next R20 (exactly R20s: as is); nothing when
/// there's nothing to pay.
double atmRoundUp(double nett) {
  if (nett <= 0) return 0;
  final cents = (nett * 100).round();
  return ((cents + 1999) ~/ 2000) * 20.0;
}

/// Hours at a work group's own tariff on a pay line.
class SpecialHours {
  SpecialHours({required this.rate, required this.hours, this.group, this.label});
  final double rate;
  final double hours;

  /// The work group they were clocked in, when all were in the same one.
  final String? group;
  double get pay => hours * rate;
  /// The line's own name (weekend hours: "Hours worked : Weekend").
  final String? label;

  String get description => label ?? ((group ?? '').trim().isEmpty ? 'Hours at group tariff' : 'Hours: ${group!.trim()}');

  /// As a payslip pay line (like extra pay at an hourly rate).
  Map<String, dynamic> toLine() => {'description': description, 'hours': hours, 'rate': rate, 'amount': pay};
}

/// Pay for every employee since their last pay, up to and including
/// [payUpTo] (yyyy-MM-dd). "Last pay" is the employee's latest payslip end
/// date; someone never paid here falls back to their farm's latest pay run
/// (the workers' -- never the members' salary run, see [farmPayEnds]), so old
/// history isn't pulled in. Employees with nothing to pay or deduct are
/// left out, unless [includeAll] (the Payslips check lists every worker, so
/// someone with no hours logged yet still shows). Workers on
/// [bankFeeFarms] (Haaskraal, see [bankFeeFarmIds]) may pay the bank fee.
List<PayLine> buildPayRun({
  required String payUpTo,
  required List<Employee> employees,
  required List<HoursEntry> entries,
  required List<KgEntry> kgEntries,
  required List<TuckshopPurchase> purchases,
  required List<Payslip> payslips,
  List<PayExtra> extras = const [],
  bool includeAll = false,
  Set<String> bankFeeFarms = const {},
}) {
  String? latest(Iterable<String> dates) => dates.isEmpty ? null : dates.reduce((a, b) => a.compareTo(b) >= 0 ? a : b);

  final members = {for (final e in employees) if (e.isMember) e.id};
  final paidByEmployee = <String, String>{};
  final paidByFarm = <String, String>{};
  // Each employee's latest payslip: its ATM rounding comes off this pay.
  final lastSlip = <String, Payslip>{};
  for (final p in payslips) {
    final l = lastSlip[p.employeeId];
    if (l == null || p.periodEnd.compareTo(l.periodEnd) > 0 || (p.periodEnd == l.periodEnd && p.createdAt.isAfter(l.createdAt))) lastSlip[p.employeeId] = p;
    paidByEmployee[p.employeeId] = latest([p.periodEnd, ?paidByEmployee[p.employeeId]])!;
    if (p.farmId != null && !members.contains(p.employeeId)) paidByFarm[p.farmId!] = latest([p.periodEnd, ?paidByFarm[p.farmId!]])!;
  }

  final lines = <PayLine>[];
  for (final emp in employees.where((e) => e.onPayroll)) {
    final since = paidByEmployee[emp.id] ?? paidByFarm[emp.farmId];
    bool inPeriod(String date) => date.compareTo(payUpTo) <= 0 && (since == null || date.compareTo(since) > 0);
    final line = PayLine(
      employee: emp,
      since: since,
      entries: entries.where((e) => e.employeeId == emp.id && inPeriod(e.date)).toList()..sort((a, b) => a.date.compareTo(b.date)),
      kgEntries: kgEntries.where((k) => k.employeeId == emp.id && inPeriod(k.date)).toList()..sort((a, b) => a.date.compareTo(b.date)),
      // Unpaid tuck shop debt, however old -- it stays owing until deducted.
      purchases: purchases.where((p) => p.employeeId == emp.id && p.payslipId == null && p.date.compareTo(payUpTo) <= 0).toList()
        ..sort((a, b) => a.date.compareTo(b.date)),
      // Extra pay not yet paid, however old -- like tuck shop debt.
      extras: extras.where((x) => x.employeeId == emp.id && x.payslipId == null && x.date.compareTo(payUpTo) <= 0).toList()
        ..sort((a, b) => a.date.compareTo(b.date)),
      bankFeeFarm: bankFeeFarms.contains(emp.farmId),
      atmCarry: lastSlip[emp.id]?.atmRounding ?? 0,
    );
    final somethingToPay = line.hours > 0 || line.kg > 0 || line.tuckshop > 0 || line.extras.isNotEmpty || line.salary > 0;
    // Left and paid up to the day they left (paid out): no longer listed, unless something is still owed.
    final paidOut = emp.leftOn != null && paidByEmployee[emp.id] != null && paidByEmployee[emp.id]!.compareTo(emp.leftOn!) >= 0;
    if (somethingToPay || (includeAll && !paidOut)) lines.add(line);
  }
  lines.sort((a, b) => a.employee.displayName.toLowerCase().compareTo(b.employee.displayName.toLowerCase()));
  return lines;
}

/// [l]'s tuck shop debt per shop (the shop's farm id), the worker's own
/// farm's first: the purchase's shop, else -- an item sold before shops were
/// saved -- Limpopodraai's, else the worker's own farm. Only shops owed at.
List<(String?, double)> tuckshopByShop(PayLine l, List<Farm> farms) {
  final limpo = farms.where((f) => f.name.toLowerCase().contains('limpopodraai')).firstOrNull?.id;
  final byShop = <String?, double>{};
  for (final p in l.purchases) {
    final shop = p.farmId ?? (p.itemId != null ? (limpo ?? l.employee.farmId) : l.employee.farmId);
    byShop[shop] = (byShop[shop] ?? 0) + p.revenue;
  }
  final own = l.employee.farmId;
  final owed = [for (final e in byShop.entries) if (e.value.abs() > 0.005) (e.key, e.value)];
  String name(String? id) => farms.where((f) => f.id == id).firstOrNull?.name ?? '';
  return owed..sort((a, b) => a.$1 == own ? -1 : (b.$1 == own ? 1 : name(a.$1).compareTo(name(b.$1))));
}

/// The end dates of [farmId]'s pay runs for its workers: the members of
/// Nanini 121 CC are paid in their own monthly run (their payslips may carry
/// a farm), which isn't the farm's payroll.
List<String> farmPayEnds(Iterable<Payslip> payslips, String? farmId, Iterable<Employee> employees) {
  final members = {for (final e in employees) if (e.isMember) e.id};
  return [for (final p in payslips) if (p.farmId == farmId && !members.contains(p.employeeId)) p.periodEnd];
}

/// Lines grouped by farm, in the farms' usual order ("No farm" last).
/// Members of Nanini 121 CC are left out -- see [membersOf].
List<(Farm?, List<PayLine>)> byFarm(List<PayLine> lines, List<Farm> farms) {
  final workers = lines.where((x) => !x.employee.isMember).toList();
  final out = <(Farm?, List<PayLine>)>[];
  for (final f in farms) {
    final l = workers.where((x) => x.employee.farmId == f.id).toList();
    if (l.isNotEmpty) out.add((f, l));
  }
  final none = workers.where((x) => !farms.any((f) => f.id == x.employee.farmId)).toList();
  if (none.isNotEmpty) out.add((null, none));
  return out;
}

/// The members' lines (only admins ever get them), paid in their own run.
List<PayLine> membersOf(List<PayLine> lines) => lines.where((x) => x.employee.isMember).toList();

/// [l] as a payslip (not saved): what Run payroll pays and the summary shows.
/// [periodStart]: instead of the day after the last pay (the members'
/// monthly run).
Payslip draftPayslip(PayLine l, {required String upTo, required String paidDate, String? atmCode, String? periodStart}) => Payslip(
      id: '',
      employeeId: l.employee.id,
      farmId: l.employee.farmId,
      periodStart: periodStart ?? l.periodStart(upTo),
      periodEnd: upTo,
      paidDate: paidDate,
      gross: l.gross,
      hoursWorked: l.tariffHours,
      hourlyRate: l.tariff,
      kgWorked: l.kg,
      kgRate: l.kgRate,
      kgDays: l.kgDays,
      kgLines: l.kgLines,
      // A member's salary, and hours at a work group's tariff, are shown as
      // pay lines of their own.
      extraPay: l.extraPay + l.salary + l.specialPay,
      extras: [
        if (l.salary > 0) {'description': 'Monthly salary', 'amount': l.salary},
        for (final x in l.specialHours) x.toLine(),
        ...l.payExtras.map((x) => x.toLine()),
      ],
      paye: l.paye,
      uif: l.uif,
      rent: l.rent,
      loan: l.loan,
      tuckshopDeduction: l.tuckshop,
      bankFee: l.bankFee,
      extraDeductions: l.extraDeductions,
      deductionLines: [for (final x in l.deductionExtras) {'description': x.description, 'amount': x.amount}],
      atmCarry: l.atmCarry,
      atmRounding: l.atmRounding,
      atmAccessCode: l.employee.paymentMethod == PaymentMethod.atm ? atmCode : null,
      nett: l.nett,
      createdAt: DateTime.now(),
    );
