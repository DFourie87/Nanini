import '../sales/sales_customers_models.dart';
import '../sales/sales_models.dart';
import '../suppliers/suppliers_models.dart';
import 'xero_api.dart';

/// The hub reading back from Xero: every contact's balance beside the hub's,
/// and the supplier payments made in Xero taken into the hub (instead of
/// the bank CSVs).

String _k(String name) => name.trim().toLowerCase();
double _r(double v) => (v * 100).roundToDouble() / 100;

/// A contact's balance in Xero and in the hub (null: not there).
class XeroBalanceRow {
  XeroBalanceRow({required this.name, required this.kind, this.xero, this.hub});
  final String name;

  /// 'Supplier', 'Customer' or 'Only in Xero'.
  final String kind;
  final double? xero;
  final double? hub;
  double get difference => _r((xero ?? 0) - (hub ?? 0));
  bool get differs => difference.abs() >= 0.01;
}

/// Suppliers (what we owe: Xero's accounts payable) and customers (what they
/// owe: accounts receivable), matched by name; a Xero contact that's neither,
/// with a balance, too. Customers first, then suppliers, then the ones only
/// in Xero, each alphabetically.
List<XeroBalanceRow> xeroBalanceRows({
  required List<XeroContactBalance> xero,
  required Map<String, double> suppliersDue,
  required Map<String, double> customersOwed,
}) {
  final byName = {for (final c in xero) _k(c.name): c};
  final used = <String>{};
  final rows = <XeroBalanceRow>[];
  for (final e in suppliersDue.entries) {
    final x = byName[_k(e.key)];
    if (x != null) used.add(_k(e.key));
    rows.add(XeroBalanceRow(name: e.key.trim(), kind: 'Supplier', xero: x == null ? null : _r(x.payable), hub: _r(e.value)));
  }
  for (final e in customersOwed.entries) {
    final x = byName[_k(e.key)];
    if (x != null) used.add(_k(e.key));
    rows.add(XeroBalanceRow(name: e.key.trim(), kind: 'Customer', xero: x == null ? null : _r(x.receivable), hub: _r(e.value)));
  }
  for (final c in xero) {
    if (used.contains(_k(c.name))) continue;
    final v = _r(c.payable - c.receivable);
    if (v.abs() >= 0.01) rows.add(XeroBalanceRow(name: c.name, kind: 'Only in Xero', xero: v));
  }
  rows.removeWhere((r) => (r.xero ?? 0).abs() < 0.01 && (r.hub ?? 0).abs() < 0.01);
  const order = {'Customer': 0, 'Supplier': 1, 'Only in Xero': 2};
  rows.sort((a, b) {
    final k = order[a.kind]!.compareTo(order[b.kind]!);
    return k != 0 ? k : a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return rows;
}

/// A payment made in Xero, to add to a hub supplier.
class XeroPaymentToAdd {
  XeroPaymentToAdd(this.supplier, this.money);
  final Supplier supplier;
  final XeroMoneyOut money;
  String get notes => 'From Xero: ${money.what} (Xero ${money.id})';
}

int _days(String a, String b) => DateTime.parse(a).difference(DateTime.parse(b)).inDays.abs();

/// Which of Xero's payments to suppliers ([out]) the hub doesn't have yet:
/// bill payments, prepayments and overpayments -- spend money only helps
/// recognise a bank payment the hub has.
/// One the hub has already: taken in from Xero before (its Xero id in the
/// notes), or the same payment from the bank -- the same supplier, within 3
/// days, the same amount; a bank payment Xero split over several bills
/// and/or spend money that day counts as one (their total, within R1 for
/// rounding). A payment of a bill that's a till slip in the hub ([docs]:
/// bought at the till, never on the supplier's account) isn't taken in --
/// [tillSlips] says how many. Nor is a payment of a bill the hub doesn't
/// have, for a supplier whose invoices the hub keeps (VKB's bills made
/// only in Xero for till purchases): the hub can't have paid an invoice it
/// doesn't have -- [notInHub] says how many. Payments to contacts that
/// aren't hub suppliers: their totals per contact, to say.
({List<XeroPaymentToAdd> add, int alreadyIn, int tillSlips, int notInHub, Map<String, double> notSuppliers}) xeroSupplierPaymentsToAdd({
  required List<XeroMoneyOut> out,
  required List<Supplier> suppliers,
  required List<SupplierPayment> payments,
  List<SupplierDoc> docs = const [],
}) {
  final tillSlipBills = {
    for (final d in docs)
      if (d.cashSale && d.kind == SupplierDocKind.invoice && (d.reference ?? '').trim().isNotEmpty) 'bill ${d.reference!.trim().toLowerCase()} ${d.supplierId}'
  };
  var tillSlips = 0;
  // Suppliers whose invoices the hub keeps, and each one's document numbers.
  final keepsInvoices = {for (final d in docs) if (d.kind == SupplierDocKind.invoice) d.supplierId};
  final hubNumbers = {
    for (final d in docs)
      if ((d.reference ?? '').trim().isNotEmpty) '${d.reference!.trim().toLowerCase()} ${d.supplierId}'
  };
  var notInHub = 0;
  final byName = {for (final s in suppliers) _k(s.name): s};
  final notSuppliers = <String, double>{};
  final taken = [for (final p in payments) p.notes ?? ''].join('\n');
  var alreadyIn = 0;
  // Per supplier and day.
  final groups = <(String, String), List<XeroMoneyOut>>{};
  for (final m in out) {
    final s = byName[_k(m.contact)];
    if (s == null) {
      notSuppliers[m.contact] = _r((notSuppliers[m.contact] ?? 0) + m.amount);
      continue;
    }
    if (taken.contains('(Xero ${m.id})')) {
      alreadyIn++;
      continue;
    }
    if (tillSlipBills.contains('${m.what.trim().toLowerCase()} ${s.id}')) {
      tillSlips++;
      continue;
    }
    (groups[(s.id, m.date)] ??= []).add(m);
  }
  // "Bill 151983": a bill number (one word; a hub bill without a number
  // goes as "Invoice 02 Sep 2026", so those are left to be taken in). A bill
  // the hub doesn't have still counts in a bank payment's total (Xero splits
  // one bank payment over several bills); only it isn't taken in alone.
  bool notInHubBill(XeroMoneyOut m, String supplierId) {
    final bill = RegExp(r'^Bill (\S+)$').firstMatch(m.what.trim())?.group(1);
    return bill != null && keepsInvoices.contains(supplierId) && !hubNumbers.contains('${bill.toLowerCase()} $supplierId');
  }

  final used = <String>{};
  SupplierPayment? find(String supplierId, String date, double amount, double tolerance) {
    final fits = [
      for (final p in payments)
        if (p.supplierId == supplierId && !used.contains(p.id) && (p.amount - amount).abs() <= tolerance && _days(p.date, date) <= 3) p
    ]..sort((a, b) => _days(a.date, date).compareTo(_days(b.date, date)));
    return fits.isEmpty ? null : fits.first;
  }

  final add = <XeroPaymentToAdd>[];
  final keys = groups.keys.toList()..sort((a, b) => a.$2.compareTo(b.$2));
  for (final key in keys) {
    final ms = groups[key]!;
    final supplier = suppliers.firstWhere((s) => s.id == key.$1);
    if (ms.length > 1) {
      final whole = find(key.$1, key.$2, _r(ms.fold(0.0, (t, m) => t + m.amount)), 1.0);
      if (whole != null) {
        used.add(whole.id);
        alreadyIn += ms.length;
        continue;
      }
    }
    for (final m in ms) {
      final same = find(key.$1, m.date, m.amount, 0.01);
      if (same != null) {
        used.add(same.id);
        alreadyIn++;
      } else if (notInHubBill(m, supplier.id)) {
        notInHub++;
      } else if (m.what != 'Spend money') {
        add.add(XeroPaymentToAdd(supplier, m));
      }
      // Plain spend money that isn't part of a bank payment the hub has: a
      // purchase paid there and then -- never on the supplier's account
      // (not in Xero either), so not a payment of it.
    }
  }
  return (add: add, alreadyIn: alreadyIn, tillSlips: tillSlips, notInHub: notInHub, notSuppliers: notSuppliers);
}

/// Payments a customer made in Xero on one day, to add to the hub as one
/// payment: the account sales they paid, each with what was paid on it.
class XeroCustomerPaymentToAdd {
  XeroCustomerPaymentToAdd(this.customer, this.date, this.items);
  final Customer customer;
  final String date;

  /// Each Xero payment with the hub's account sale number it paid.
  final List<(XeroMoneyIn, String)> items;
  double get amount => _r(items.fold(0.0, (t, x) => t + x.$1.amount));

  /// Kept on the payment: its Xero ids, so it's never taken twice.
  String get fileName => 'Xero: ${[for (final (m, _) in items) m.id].join(',')}';
  List<({String reportNumber, double nett})> get lines => [for (final (m, n) in items) (reportNumber: n, nett: _r(m.amount))];
}

/// The hub's account sale an invoice number in Xero is: as sent ("103593",
/// "303984 (peppers)", or "15060-WEN" when two agents used the number).
String? _hubSale(String invoice, Set<String> numbers) {
  final n = baseReportNumber(invoice.trim());
  if (numbers.contains(n)) return n;
  final m = RegExp(r'^(.+)-[A-Z]{1,3}$').firstMatch(n);
  return m != null && numbers.contains(m.group(1)!) ? m.group(1) : null;
}

/// Which of Xero's customer payments ([incoming]) the hub doesn't have yet,
/// as one payment per customer and day. One the hub has already: taken in
/// from Xero before (its Xero id kept on the payment), or its account sale
/// already paid in the hub (a payment summary). Payments to contacts that
/// aren't hub customers, and of invoices that aren't account sales (e.g.
/// pallet invoices): their totals, to say.
({List<XeroCustomerPaymentToAdd> add, int alreadyIn, Map<String, double> notCustomers, Map<String, double> notSales}) xeroCustomerPaymentsToAdd({
  required List<XeroMoneyIn> incoming,
  required List<Customer> customers,
  required List<SalesReport> reports,
  required List<CustomerPayment> payments,
}) {
  final byName = {for (final c in customers) _k(c.name): c};
  final taken = [for (final p in payments) if ((p.fileName ?? '').startsWith('Xero:')) p.fileName!].join(',');
  final notCustomers = <String, double>{};
  final notSales = <String, double>{};
  var alreadyIn = 0;
  final groups = <(String, String), List<(XeroMoneyIn, String)>>{};
  for (final m in incoming) {
    final c = byName[_k(m.contact)];
    if (c == null) {
      notCustomers[m.contact] = _r((notCustomers[m.contact] ?? 0) + m.amount);
      continue;
    }
    if (taken.contains(m.id)) {
      alreadyIn++;
      continue;
    }
    final numbers = {for (final r in reports) if (r.agent == c.agent) baseReportNumber(r.reportNumber)};
    final sale = _hubSale(m.invoice, numbers);
    if (sale == null) {
      notSales[m.invoice] = _r((notSales[m.invoice] ?? 0) + m.amount);
      continue;
    }
    final paid = {for (final p in payments) if (p.customerId == c.id) for (final l in p.lines) l.reportNumber};
    if (paid.contains(sale)) {
      alreadyIn++;
      continue;
    }
    (groups[(c.id, m.date)] ??= []).add((m, sale));
  }
  final add = [
    for (final e in groups.entries) XeroCustomerPaymentToAdd(customers.firstWhere((c) => c.id == e.key.$1), e.key.$2, e.value),
  ]..sort((a, b) => a.date == b.date ? a.customer.name.compareTo(b.customer.name) : a.date.compareTo(b.date));
  return (add: add, alreadyIn: alreadyIn, notCustomers: notCustomers, notSales: notSales);
}

/// Bills from Xero only from this date on: up to 31 Oct 2026 the VAT
/// period is closed and submitted, so nothing before it is taken in.
const kXeroBillsFrom = '2026-11-01';

/// A document number to compare by: upper case, only letters and digits
/// ("IN 102927", "in102927" and "IN-102927" are one).
String _num(String n) => n.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

/// A bill (or credit note) made only in Xero, to add to the hub.
class XeroBillToAdd {
  XeroBillToAdd(this.supplier, this.bill);
  final Supplier supplier;
  final XeroBillIn bill;
  String get notes => 'From Xero: ${bill.credit ? 'Credit note' : 'Bill'} ${bill.number} (Xero ${bill.id})';
}

/// Which of Xero's bills and credit notes to suppliers ([bills]) the hub
/// doesn't have, never one twice:
/// * the hub has it already -- its number among the supplier's documents
///   (as the hub sent it: its reference, or "Invoice 02/09/2026" without
///   one), or taken from Xero before (its Xero id in the notes);
/// * maybe in the hub ([maybeIn], left out to check by hand) -- the
///   supplier has a document of the same amount within 3 days under another
///   number (a till slip, a number typed differently);
/// * a draft in Xero ([drafts], left out) -- not approved there yet;
/// * dated before [kXeroBillsFrom] -- left out.
/// Bills to contacts that aren't hub suppliers: their totals, to say.
({List<XeroBillToAdd> add, int alreadyIn, List<XeroBillToAdd> maybeIn, int drafts, Map<String, double> notSuppliers}) xeroBillsToAdd({
  required List<XeroBillIn> bills,
  required List<Supplier> suppliers,
  required List<SupplierDoc> docs,
}) {
  final byName = {for (final s in suppliers) _k(s.name): s};
  String asSent(SupplierDoc d) {
    final ref = (d.reference ?? '').trim();
    if (ref.isNotEmpty) return ref;
    final p = d.date.split('-');
    return '${docKindLabel(d.kind)} ${p[2]}/${p[1]}/${p[0]}';
  }

  final numbers = {for (final d in docs) '${d.supplierId} ${_num(asSent(d))}'};
  final taken = [for (final d in docs) d.notes ?? ''].join('\n');
  final add = <XeroBillToAdd>[];
  final maybeIn = <XeroBillToAdd>[];
  final notSuppliers = <String, double>{};
  var alreadyIn = 0;
  var drafts = 0;
  final seen = <String>{};
  for (final b in bills) {
    if (b.date.compareTo(kXeroBillsFrom) < 0) continue;
    final s = byName[_k(b.contact)];
    if (s == null) {
      notSuppliers[b.contact] = _r((notSuppliers[b.contact] ?? 0) + b.total);
      continue;
    }
    if (taken.contains('(Xero ${b.id})') || (b.number.isNotEmpty && numbers.contains('${s.id} ${_num(b.number)}'))) {
      alreadyIn++;
      continue;
    }
    if (b.status == 'DRAFT' || b.status == 'SUBMITTED') {
      drafts++;
      continue;
    }
    // The same bill twice in Xero's answer (two pages): once.
    if (!seen.add(b.id)) continue;
    final x = XeroBillToAdd(s, b);
    final same = docs.any((d) =>
        d.supplierId == s.id && (d.amount.abs() - b.total).abs() <= 0.01 && _days(d.date, b.date) <= 3);
    (same || b.number.isEmpty ? maybeIn : add).add(x);
  }
  int byDate(XeroBillToAdd a, XeroBillToAdd b) =>
      a.bill.date == b.bill.date ? a.supplier.name.compareTo(b.supplier.name) : a.bill.date.compareTo(b.bill.date);
  add.sort(byDate);
  maybeIn.sort(byDate);
  return (add: add, alreadyIn: alreadyIn, maybeIn: maybeIn, drafts: drafts, notSuppliers: notSuppliers);
}
