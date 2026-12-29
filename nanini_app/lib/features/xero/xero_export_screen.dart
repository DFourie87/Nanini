import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:csv/csv.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/auth/session.dart';
import '../../core/formatters.dart';
import '../../core/live_rows.dart';
import '../../core/run_once.dart';
import '../../core/supabase_client.dart';
import '../../core/widgets/confirm_dialog.dart';
import '../../core/widgets/date_pick.dart';
import '../../core/widgets/dialog_error.dart';
import '../../core/widgets/nanini_app_bar.dart';
import '../../core/widgets/toast.dart';
import '../../theme/nanini_theme.dart';
import '../delivery/delivery_repository.dart';
import '../petty_cash/cash_slip_models.dart' show kPettyCashCode, pettyCashAccount;
import '../petty_cash/cash_slip_repository.dart';
import '../sales/sales_customers_models.dart';
import '../sales/sales_models.dart';
import '../sales/sales_repository.dart';
import '../suppliers/suppliers_models.dart';
import '../suppliers/suppliers_repository.dart';
import 'xero_api.dart';
import 'xero_balances_page.dart';
import 'xero_export.dart';

/// Financials > Xero export: the account sales as Xero sales invoices (at
/// nett) and the supplier invoices as Xero bills (a line per item), for a
/// period from Xero's conversion date on, and the customers and suppliers as
/// Xero contacts -- each saved as the CSV Xero imports. For all customers
/// and suppliers at once, or for one customer and/or one supplier.
class XeroExportScreen extends StatefulWidget {
  const XeroExportScreen({super.key, this.save, this.loadCustomers, this.loadSuppliers, this.loadSent, this.markSent, this.xero});

  /// Saves a file (name, bytes); null: asks where (tests pass their own).
  final Future<bool> Function(String name, Uint8List bytes)? save;

  /// The customers / suppliers to pick from; null: from the database.
  final Future<List<Customer>> Function()? loadCustomers;
  final Future<List<Supplier>> Function()? loadSuppliers;

  /// What's already sent to Xero ([table] -> document id -> sent) and
  /// marking sent; null: the database (tests pass their own).
  final Future<Map<String, XeroSent>?> Function(String table)? loadSent;
  final Future<bool> Function(String table, Map<String, double> totals)? markSent;

  /// Straight to Xero through its API; null: this PC's own link on Windows
  /// (none elsewhere -- the sign-in comes back to the PC).
  final XeroApi? xero;

  @override
  State<XeroExportScreen> createState() => _XeroExportScreenState();
}

class _XeroExportScreenState extends State<XeroExportScreen> {
  late DateTime from;
  late DateTime to;

  /// Only this customer's account sales and contact; null: all customers.
  Customer? customer;

  /// Only this supplier's invoices and contact; null: all suppliers.
  Supplier? supplier;

  /// Only the account sales / supplier invoices not sent to Xero yet (and
  /// they're marked sent once saved), so nothing goes to Xero twice.
  bool newOnlyInvoices = true;
  bool newOnlyBills = true;

  late final XeroApi? _api = widget.xero ?? (Platform.isWindows ? XeroApi() : null);

  /// This PC's link to Xero; null: not connected.
  XeroConnection? _xero;

  @override
  void initState() {
    super.initState();
    _api?.connection().then((c) {
      if (mounted) setState(() => _xero = c);
    }).catchError((_) {});
    final (f, t) = xeroDefaultPeriod(DateTime.now());
    from = f;
    to = t;
  }

  Future<void> _pick(bool isFrom) async {
    final first = DateTime.parse(kXeroFrom);
    // A double-click on a day chooses it straight away.
    final picked = await pickDate(
      context,
      initialDate: isFrom ? from : to,
      firstDate: first,
      lastDate: DateTime(2100),
      helpText: isFrom ? 'From' : 'To',
    );
    if (picked == null) return;
    setState(() {
      if (isFrom) {
        from = picked;
        if (to.isBefore(from)) to = from;
      } else {
        to = picked;
        if (from.isAfter(to)) from = to;
      }
    });
  }

  String get _period => '${toDateStr(from)} to ${toDateStr(to)}';

  /// " - Dapper Agencies" in a file name for one customer or supplier.
  String _who(String? name) => name == null ? '' : ' - ${name.trim().replaceAll(RegExp(r'[\\/:*?"<>|]'), '')}';

  Future<void> _pickCustomer() async {
    try {
      final list = await (widget.loadCustomers ?? SalesRepository().fetchCustomers)();
      if (!mounted) return;
      final picked = await _pickOne(context, title: 'Customer', all: 'All customers', items: list, name: (c) => c.name);
      if (picked != null && mounted) setState(() => customer = picked.$1);
    } catch (e) {
      if (mounted) await showProblem(context, friendlyDbError(e), title: 'Could not load the customers');
    }
  }

  Future<void> _pickSupplier() async {
    try {
      final list = await (widget.loadSuppliers ?? SuppliersRepository().fetchSuppliers)();
      if (!mounted) return;
      final picked = await _pickOne(context, title: 'Supplier', all: 'All suppliers', items: list, name: (s) => s.name);
      if (picked != null && mounted) setState(() => supplier = picked.$1);
    } catch (e) {
      if (mounted) await showProblem(context, friendlyDbError(e), title: 'Could not load the suppliers');
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = context.watch<Session>();
    final text = Theme.of(context).textTheme;
    Widget card(
            {required String title,
            required String body,
            required String button,
            required Future<void> Function() onSave,
            required String key,
            Widget? option,
            IconData icon = Icons.download,
            String? send,
            Future<void> Function()? onSend}) =>
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: text.titleMedium),
              const SizedBox(height: 6),
              Text(body, style: const TextStyle(color: NaniniColors.muted)),
              ?option,
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (send != null && onSend != null)
                  FilledButton.icon(
                    key: Key('${key}_send'),
                    onPressed: () => runOnce('${key}_send', onSend),
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: Text(send),
                  ),
                (send != null && onSend != null ? OutlinedButton.icon : FilledButton.icon)(
                  key: Key(key),
                  onPressed: () => runOnce(key, onSave),
                  icon: Icon(icon),
                  label: Text(button),
                ),
              ]),
            ]),
          ),
        );
    return Scaffold(
      backgroundColor: NaniniColors.paper,
      appBar: const NaniniAppBar(title: 'Xero export'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (session.hasModule('sales') || session.hasModule('suppliers'))
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
              child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
                const Text('Period:', style: TextStyle(color: NaniniColors.muted)),
                OutlinedButton(key: const Key('xero_from'), onPressed: () => _pick(true), child: Text('From ${fmtDateDisplay(toDateStr(from))}')),
                OutlinedButton(key: const Key('xero_to'), onPressed: () => _pick(false), child: Text('To ${fmtDateDisplay(toDateStr(to))}')),
              ]),
            ),
          if (_api != null && (session.hasModule('sales') || session.hasModule('suppliers'))) _xeroCard(text),
          // For everyone at once (as before), or one customer / supplier.
          if (session.hasModule('sales'))
            _whoRow('Customer:', customer?.name ?? 'All customers', const Key('xero_customer'), () => runOnce('xero_customer', _pickCustomer)),
          if (session.hasModule('suppliers'))
            _whoRow('Supplier:', supplier?.name ?? 'All suppliers', const Key('xero_supplier'), () => runOnce('xero_supplier', _pickSupplier)),
          if (session.hasModule('sales'))
            card(
              key: 'xero_invoices',
              title: 'Sales invoices',
              body: 'Every account sale in the period, one invoice each at the nett '
                  'the agent pays: the produce (gross), less the commission, market fees, levies and bank charges with their VAT '
                  '(each to its expense), plus pallets paid for. In Xero: Business > Invoices > Import -- no address update, Tax Exclusive.',
              button: customer == null ? 'Save invoices CSV' : 'Save invoices CSV: ${customer!.name}',
              onSave: _saveInvoices,
              send: _xero == null ? null : (customer == null ? 'Send to Xero' : 'Send to Xero: ${customer!.name}'),
              onSend: () => _saveInvoices(direct: true),
              option: _newOnly(const Key('xero_invoices_new_only'), newOnlyInvoices, 'account sales', (v) => setState(() => newOnlyInvoices = v)),
            ),
          if (session.hasModule('suppliers'))
            card(
              key: 'xero_bills',
              title: 'Supplier invoices',
              body: 'Every confirmed supplier invoice, credit note and bill in the period, one bill each with a line per item against '
                  'its account (as in Expenses > Purchases) and its VAT. In Xero: Business > Bills to pay > Import -- no address update, '
                  'Tax Exclusive.',
              button: supplier == null ? 'Save supplier invoices CSV' : 'Save supplier invoices CSV: ${supplier!.name}',
              onSave: _saveBills,
              send: _xero == null ? null : (supplier == null ? 'Send to Xero' : 'Send to Xero: ${supplier!.name}'),
              onSend: () => _saveBills(direct: true),
              option: _newOnly(const Key('xero_bills_new_only'), newOnlyBills, 'supplier invoices', (v) => setState(() => newOnlyBills = v)),
            ),
          if (session.hasModule('sales'))
            card(
              key: 'xero_payments',
              title: 'Payments to match in Xero',
              body: 'Each agent\'s payment in the period (from its payment summary) with the invoices it paid -- '
                  'in Xero: Reconcile, the receipt > Find & Match, tick these invoices. Shows any not in Xero yet (save the sales invoices first).',
              button: customer == null ? 'Show payments' : 'Show payments: ${customer!.name}',
              icon: Icons.list_alt,
              onSave: _showPayments,
            ),
          if (_xero != null && (session.hasModule('sales') || session.hasModule('suppliers')))
            card(
              key: 'xero_balances',
              title: 'Balances in Xero',
              body: 'Every customer\'s and supplier\'s balance in Xero beside the hub\'s, the differences first -- and the supplier '
                  'payments made in Xero taken into the hub (instead of the bank CSV).',
              button: 'Compare with the hub',
              icon: Icons.compare_arrows,
              onSave: () async {
                await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => XeroBalancesPage(api: _api!)));
              },
            ),
          if (session.hasModule('sales'))
            card(
              key: 'xero_customers',
              title: 'Customers',
              body: 'Sales > Customers as Xero contacts (name, account number, contact person). In Xero: Contacts > Import.',
              button: customer == null ? 'Save customers CSV' : 'Save customer CSV: ${customer!.name}',
              onSave: _saveCustomers,
            ),
          if (session.hasModule('suppliers'))
            card(
              key: 'xero_suppliers',
              title: 'Suppliers',
              body: 'The suppliers as Xero contacts, with address, VAT number, bank details and payment terms. In Xero: Contacts > Import. '
                  'The file holds bank details: keep it private and delete it once imported.',
              button: supplier == null ? 'Save suppliers CSV' : 'Save supplier CSV: ${supplier!.name}',
              onSave: _saveSuppliers,
            ),
          if (!session.hasModule('sales') && !session.hasModule('suppliers'))
            const Padding(padding: EdgeInsets.all(24), child: Text('Sales or Suppliers must be enabled for your account.', style: TextStyle(color: NaniniColors.muted))),
        ],
      ),
    );
  }

  Future<void> _saveInvoices({bool direct = false}) async {
    try {
      final one = customer;
      final reports = [
        for (final r in await _reports(toDateStr(from), toDateStr(to)))
          if (one == null || (r.agent ?? '').trim() == one.agent.trim()) r,
      ];
      if (reports.isEmpty) {
        if (mounted) showToast(context, 'No account sales${one == null ? '' : ' for ${one.name}'} from ${fmtDateDisplay(toDateStr(from))} to ${fmtDateDisplay(toDateStr(to))}.');
        return;
      }
      final ids = [for (final r in reports) r.id!];
      final lines = <String, List<SalesLineItem>>{};
      final deductions = <String, List<XeroDeduction>>{};
      for (var i = 0; i < ids.length; i += 100) {
        final part = ids.sublist(i, i + 100 > ids.length ? ids.length : i + 100);
        for (final li in await SalesRepository().fetchLineItemsForReports(part)) {
          lines.putIfAbsent(li.reportId ?? '', () => []).add(li);
        }
        try {
          final rows = await sb.from('sales_deductions').select().inFilter('report_id', part);
          for (final r in rows as List) {
            final d = XeroDeduction.fromJson(r as Map<String, dynamic>);
            deductions.putIfAbsent(d.reportId, () => []).add(d);
          }
        } catch (_) {
          // No sales_deductions table yet: one "Commission and charges" line each.
        }
      }
      final all = xeroInvoices(reports: reports, lineItems: lines, deductions: deductions, customers: await SalesRepository().fetchCustomers());
      String idOf(XeroInvoice i) => i.report.id!;
      final split = await _notSentYet('sales_reports', all, idOf, (i) => i.total, newOnlyInvoices, addOn: (i) => i.isPallets);
      if (split == null || !mounted) return;
      final invoices = split.fresh;
      if (invoices.isEmpty) {
        await _nothingNew('account sales', split.alreadySent, _changes('sales_reports', split.changed, (i) => '${i.number} (${i.contact})', idOf, (i) => i.total));
        return;
      }
      if (direct) {
        await _sendToXero('sales_reports', 'account sales', invoices, xeroInvoiceDraft, _changes('sales_reports', split.changed, (i) => '${i.number} (${i.contact})', idOf, (i) => i.total),
            sentBefore: split.sentBefore);
        return;
      }
      final saved = await _save('Xero sales invoices${_who(one?.name)} $_period.csv', xeroInvoiceRows(invoices));
      if (!saved || !mounted) return;
      final marked = await _markSent('sales_reports', xeroSentTotals(xeroTotalsByDoc(invoices, idOf, (i) => i.total), split.sentBefore));
      if (!mounted) return;
      final nett = invoices.fold(0.0, (s, i) => s + i.total);
      final oneLine = invoices.where((i) => !i.deductionsByLine).length;
      showToast(context, 'Saved ${invoices.length} invoices, nett ${fmtRCents(nett)}'
          '${oneLine == 0 ? '' : ' -- $oneLine with the deductions as one line (not read line by line yet)'}'
          '${split.alreadySent == 0 ? '' : ' -- ${split.alreadySent} already in Xero left out'}'
          '${marked ? '' : ' -- NOT marked as sent (run docs/sql/xero_sent.sql)'}');
      await _changedSinceSent(_changes('sales_reports', split.changed, (i) => '${i.number} (${i.contact})', idOf, (i) => i.total));
    } catch (e) {
      if (mounted) await showProblem(context, friendlyDbError(e), title: 'Could not export');
    }
  }

  /// The payments in the period with the invoices each paid, to match in Xero.
  Future<void> _showPayments() async {
    try {
      final payments = await SalesRepository().fetchCustomerPayments();
      final customers = await SalesRepository().fetchCustomers();
      final sent = <String>{};
      for (var at = 0;; at += 1000) {
        final rows = await sb.from('sales_reports').select('report_number').not('xero_sent_at', 'is', null).order('id').range(at, at + 999);
        sent.addAll([for (final r in rows as List) '${r['report_number']}'.trim()]);
        if (rows.length < 1000) break;
      }
      final items = xeroPaymentsToMatch(
          payments: payments, customers: customers, sentReportNumbers: sent, from: toDateStr(from), to: toDateStr(to), customerId: customer?.id);
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => XeroPaymentsPage(items: items, period: _period)));
    } catch (e) {
      if (mounted) await showProblem(context, friendlyDbError(e), title: 'Could not load the payments');
    }
  }

  Future<void> _saveBills({bool direct = false}) async {
    try {
      final repo = SuppliersRepository();
      final suppliers = await repo.fetchSuppliers();
      final docs = await repo.fetchDocs();
      final payments = await repo.fetchPayments();
      Future<List<Map<String, dynamic>>> rows(String table, String orderBy, [String key = 'id']) async {
        try {
          return await fetchAllRows(table, orderBy: orderBy, key: key);
        } catch (_) {
          return const []; // the purchases tables not there yet: each document as one line
        }
      }

      final chart = (await rows('gl_accounts', 'code', 'code')).map(GlAccount.fromJson).toList();
      final docLines = (await rows('supplier_doc_lines', 'doc_id')).map(DocLine.fromJson).toList();
      final rules = (await rows('supplier_gl_rules', 'item')).map(GlRule.fromJson).toList();
      final one = supplier;
      final accounts = [for (final s in suppliers) if (one == null || s.id == one.id) SupplierAccount(s, docs, payments)];
      final allBills = xeroBills(purchasesFor(accounts, docLines, rules, toDateStr(from), toDateStr(to), chart: chart));
      String idOf(XeroBill b) => b.doc.id;
      final split = allBills.isEmpty ? (fresh: allBills, changed: <XeroBill>[], alreadySent: 0, sentBefore: <String, double>{}) : await _notSentYet('supplier_docs', allBills, idOf, (b) => b.total, newOnlyBills);
      if (split == null || !mounted) return;
      final bills = split.fresh;
      if (allBills.isNotEmpty && bills.isEmpty) {
        await _nothingNew('supplier invoices', split.alreadySent, _changes('supplier_docs', split.changed, (b) => '${b.number} (${b.supplier.name})', idOf, (b) => b.total));
        return;
      }
      if (bills.isEmpty) {
        showToast(context, 'No supplier invoices${one == null ? '' : ' for ${one.name}'} from ${fmtDateDisplay(toDateStr(from))} to ${fmtDateDisplay(toDateStr(to))}.');
        return;
      }
      final unallocated = [for (final b in bills) for (final l in b.lines) if ((l.account ?? '').isEmpty) (b, l)];
      if (unallocated.isNotEmpty) {
        // Per supplier, most first: setting a supplier's "Supplier of" account allocates all its lines at once.
        final per = <String, int>{};
        for (final (b, _) in unallocated) {
          per[b.supplier.name] = (per[b.supplier.name] ?? 0) + 1;
        }
        final list = per.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
        final go = await confirmDialog(
          context,
          title: '${unallocated.length} line(s) without an account',
          message: '${list.take(10).map((e) => '${e.key}: ${e.value}').join('\n')}${list.length > 10 ? '\n...' : ''}\n\n'
              'Save them on $kXeroSuspense (Suspense) and put them against the right account in Xero later -- or Cancel, '
              "and give the supplier a \"Supplier of\" account in Suppliers (all its lines go there), or put lines against an "
              'account in Expenses > Purchases (tap the line), then save again.',
          confirmLabel: 'Save, on Suspense',
        );
        if (!go || !mounted) return;
      }
      if (direct) {
        // Till slips (paid at the till): as purchases already paid; the rest as bills.
        final till = [for (final b in bills) if (b.doc.cashSale && b.total > 0) b];
        final asBills = [...bills.where((b) => !till.contains(b)), ...await _sendTillSlips(till)];
        if (asBills.isNotEmpty) {
          await _sendToXero('supplier_docs', 'supplier invoices', asBills, (b, t) => xeroBillDraft(b, t), _changes('supplier_docs', split.changed, (b) => '${b.number} (${b.supplier.name})', idOf, (b) => b.total));
        }
        return;
      }
      if (!await _save('Xero supplier invoices${_who(one?.name)} $_period.csv', xeroBillRows(bills, fallbackAccount: kXeroSuspense)) || !mounted) return;
      final marked = await _markSent('supplier_docs', xeroTotalsByDoc(bills, idOf, (b) => b.total));
      if (!mounted) return;
      final total = bills.fold(0.0, (s, b) => s + b.total);
      final noVat = [for (final b in bills) for (final l in b.lines) if (l.vat == null) l].length;
      showToast(context, 'Saved ${bills.length} supplier invoices, ${fmtRCents(total)}'
          '${unallocated.isEmpty ? '' : ' -- ${unallocated.length} line(s) on Suspense'}'
          '${noVat == 0 ? '' : ' -- $noVat line(s) with no VAT read: No VAT in Xero, check them'}'
          '${split.alreadySent == 0 ? '' : ' -- ${split.alreadySent} already in Xero left out'}'
          '${marked ? '' : ' -- NOT marked as sent (run docs/sql/xero_sent.sql)'}');
      await _changedSinceSent(_changes('supplier_docs', split.changed, (b) => '${b.number} (${b.supplier.name})', idOf, (b) => b.total));
    } catch (e) {
      if (mounted) await showProblem(context, friendlyDbError(e), title: 'Could not export');
    }
  }

  /// The link to Xero: connect (sign in in the browser) or disconnect.
  Widget _xeroCard(TextTheme text) {
    final c = _xero;
    return Card(
      key: const Key('xero_connection'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Xero connection', style: text.titleMedium),
          const SizedBox(height: 6),
          Text(
              c == null
                  ? 'Not connected: the invoices go to Xero as CSV files. Connect, and "Send to Xero" sends them straight to Xero '
                      'as drafts -- leaving out what Xero already has.'
                  : 'Connected to ${c.tenantName}. "Send to Xero" sends the invoices as drafts (approve them in Xero); '
                      'what Xero already has is left out.',
              style: const TextStyle(color: NaniniColors.muted)),
          const SizedBox(height: 12),
          c == null
              ? FilledButton.icon(
                  key: const Key('xero_connect'),
                  onPressed: () => runOnce('xero_connect', _connectXero),
                  icon: const Icon(Icons.link),
                  label: const Text('Connect to Xero'),
                )
              : OutlinedButton.icon(
                  key: const Key('xero_disconnect'),
                  onPressed: () => runOnce('xero_disconnect', _disconnectXero),
                  icon: const Icon(Icons.link_off),
                  label: const Text('Disconnect'),
                ),
        ]),
      ),
    );
  }

  Future<void> _connectXero() async {
    final api = _api;
    if (api == null) return;
    final id = TextEditingController(text: await api.store.lastClientId() ?? '');
    if (!mounted) return;
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Connect to Xero'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Once: at developer.xero.com > My Apps > New app, choose "Mobile or desktop app" and give it the redirect URI '
                '$kXeroRedirect. Copy its Client ID here.\n\nThe browser then opens: sign in to Xero, allow the hub and pick Nanini.'),
            const SizedBox(height: 12),
            TextField(key: const Key('xero_client_id'), controller: id, decoration: const InputDecoration(labelText: 'Client ID')),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.of(ctx).pop(false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.of(ctx).pop(true), child: const Text('Sign in')),
        ],
      ),
    );
    if (go != true || !mounted) return;
    try {
      showToast(context, 'Sign in to Xero in the browser...');
      final c = await api.connect(id.text);
      if (mounted) {
        setState(() => _xero = c);
        showToast(context, 'Connected to ${c.tenantName}');
      }
    } catch (e) {
      if (mounted) await showProblem(context, '$e', title: 'Not connected to Xero');
    }
  }

  Future<void> _disconnectXero() async {
    if (!await confirmDialog(context, message: 'Disconnect this PC from Xero? The invoices then go as CSV files again.')) return;
    await _api?.disconnect();
    if (mounted) setState(() => _xero = null);
  }

  /// Sends [items] straight to Xero as drafts: those Xero already has are
  /// left out (and marked sent), the rest sent; only what Xero accepted is
  /// marked sent. Says what Xero refused, and why.
  Future<void> _sendToXero<T>(String table, String what, List<T> items, XeroDraft Function(T, Map<String, String>) build, _Changed changed,
      {Map<String, double> sentBefore = const {}}) async {
    final api = _api!;
    try {
      final taxTypes = await api.taxTypes();
      final drafts = [for (final i in items) build(i, taxTypes)];
      final have = await api.existingKeys(kXeroFrom);
      final already = [for (final d in drafts) if (have.contains(d.key)) d];
      final results = await api.send([for (final d in drafts) if (!have.contains(d.key)) d]);
      final refused = [for (final r in results) if (!r.ok) r];
      final badIds = {for (final r in refused) r.draft.id};
      final totals = <String, double>{};
      for (final d in [...already, for (final r in results) if (r.ok) r.draft]) {
        if (!badIds.contains(d.id)) totals[d.id] = (totals[d.id] ?? 0) + d.total;
      }
      final marked = totals.isEmpty || await _markSent(table, xeroSentTotals(totals, sentBefore));
      if (!mounted) return;
      final sent = results.length - refused.length;
      final total = [for (final r in results) if (r.ok) r.draft.total].fold(0.0, (s, v) => s + v);
      await showProblem(
        context,
        '${sent == 0 ? 'Nothing sent' : 'Sent $sent $what to Xero, ${fmtRCents(total)}, as drafts: approve them in Xero (Business > ${table == 'sales_reports' ? 'Invoices' : 'Bills to pay'} > Draft).'}'
        '${already.isEmpty ? '' : '\n\n${already.length} were in Xero already: not sent again, now marked as sent.'}'
        '${refused.isEmpty ? '' : '\n\nXero refused ${refused.length} (not marked sent -- fix and send again):\n${refused.take(15).map((r) => '- ${r.draft.label}: ${r.error}').join('\n')}${refused.length > 15 ? '\n...' : ''}'}'
        '${marked ? '' : '\n\nNOT marked as sent in the hub (run docs/sql/xero_sent.sql).'}',
        title: refused.isEmpty ? 'Sent to Xero' : 'Sent to Xero, with problems',
      );
      await _changedSinceSent(changed);
    } on XeroProblem catch (e) {
      if (mounted) await showProblem(context, e.message, title: 'Xero');
    }
  }

  /// Till slips (VKB's "kontant belastingfaktuur", paid at the till) to
  /// Xero, already paid: paid by card (the bank shows the card payment, or
  /// the slip says KAART) as a bill to the supplier, paid from ABSA, with the
  /// till's rounding so it equals the bank line; paid with notes and coins
  /// as spend money from Petty cash. Returns the slips that can't go that
  /// way (no Petty cash account in Xero): sent as bills instead.
  Future<List<XeroBill>> _sendTillSlips(List<XeroBill> till) async {
    if (till.isEmpty) return const [];
    final api = _api!;
    try {
      final banks = await api.bankAccounts();
      final cash = pettyCashAccount(banks);
      final lines = await CashSlipRepository().fetchBankLines();
      final plans = tillSlipPlans(till, lines);
      final byCard = [for (final p in plans) if (p.byCard) p];
      final byCash = [for (final p in plans) if (!p.byCard) p];
      final absa = byCard.isEmpty ? null : await _absaAccount(api);
      if (!mounted) return const [];
      final asBills = cash == null ? [for (final p in byCash) p.bill] : <XeroBill>[];
      final taxTypes = await api.taxTypes();
      final totals = <String, double>{};
      final refused = <String>[];
      final notPaid = <String>[];
      var fromAbsa = 0, notInBank = 0, fromCash = 0;
      if (absa != null && byCard.isNotEmpty) {
        final results = await api.sendPaidBills([
          for (final p in byCard)
            (
              bill: xeroTillSlipBillJson(p.bill, taxTypes, fallbackAccount: kXeroSuspense, rounding: p.rounding),
              amount: p.bill.total + p.rounding,
              accountId: absa.id,
            ),
        ]);
        for (var i = 0; i < byCard.length; i++) {
          final (p, r) = (byCard[i], results[i]);
          final b = p.bill;
          if (r.id == null) {
            refused.add('${b.number} (${b.supplier.name}): ${r.error}');
            continue;
          }
          totals[b.doc.id] = b.total;
          if (!r.paid) notPaid.add('${b.number} (${b.supplier.name}): ${r.error}');
          p.line != null ? fromAbsa++ : notInBank++;
        }
      }
      if (cash != null && byCash.isNotEmpty) {
        final results = await api.sendBankTransactions([for (final p in byCash) xeroTillSlipJson(p.bill, taxTypes, cash.id, fallbackAccount: kXeroSuspense)]);
        for (var i = 0; i < byCash.length; i++) {
          final b = byCash[i].bill;
          final r = results[i];
          if (r.id == null) {
            refused.add('${b.number} (${b.supplier.name}): ${r.error}');
            continue;
          }
          totals[b.doc.id] = b.total;
          fromCash++;
        }
      }
      final marked = totals.isEmpty || await _markSent('supplier_docs', totals);
      final sentTotal = totals.values.fold<double>(0, (t, v) => t + v);
      if (!mounted) return asBills;
      await showProblem(
        context,
        [
          if (totals.isNotEmpty) 'Sent ${totals.length} till slip(s) to Xero, already paid, ${fmtRCents(sentTotal)}:',
          if (fromAbsa > 0)
            '- $fromAbsa paid by card: a bill to the supplier, paid from ${absa!.name}. In Reconcile, Xero suggests each payment against its bank line -- press OK '
                '(slips paid with one card payment: Find & Match the bank line to their payments).',
          if (notInBank > 0) '- $notInBank paid by card: a bill to the supplier, paid from ${absa!.name}, the bank line not in the hub yet: match them in Reconcile.',
          if (fromCash > 0) '- $fromCash paid with cash, from ${cash!.name}: nothing to match.',
          if (byCard.isNotEmpty && absa == null) '\n${byCard.length} paid by card NOT sent: no ABSA bank account picked -- send again and pick it.',
          if (notPaid.isNotEmpty) '\nIn Xero as bills, but NOT paid (pay them from ABSA in Xero):\n${notPaid.take(15).map((r) => '- $r').join('\n')}',
          if (refused.isNotEmpty) '\nXero refused ${refused.length} (not marked sent -- fix and send again):\n${refused.take(15).map((r) => '- $r').join('\n')}',
          if (!marked) '\nNOT marked as sent in the hub (run docs/sql/xero_sent.sql).',
          if (asBills.isNotEmpty) '\n${asBills.length} paid with cash sent as bills instead: Xero has no Petty cash bank account (code $kPettyCashCode).',
        ].join('\n'),
        title: refused.isEmpty && notPaid.isEmpty ? 'Till slips sent to Xero' : 'Till slips sent to Xero, with problems',
      );
      return asBills;
    } on XeroProblem catch (e) {
      if (mounted) await showProblem(context, e.message, title: 'Xero');
      return const [];
    }
  }

  /// Xero's ABSA bank account: the one picked before, else the one named
  /// ABSA, else asked (by its name and number), and kept for next time.
  Future<({String id, String name, String code})?> _absaAccount(XeroApi api) async {
    const key = 'xero_absa_account_id';
    final prefs = await SharedPreferences.getInstance();
    final banks = await api.bankAccountsWithNumber();
    final kept = prefs.getString(key);
    final found = banks.where((b) => b.id == kept).firstOrNull ?? banks.where((b) => b.name.toLowerCase().contains('absa')).firstOrNull;
    if (found != null) return (id: found.id, name: found.name, code: found.code);
    if (!mounted || banks.isEmpty) return null;
    String last4(String n) {
      final d = n.replaceAll(RegExp(r'\D'), '');
      return d.length <= 4 ? d : d.substring(d.length - 4);
    }
    final picked = await showDialog<({String id, String name, String code, String number})>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Which Xero bank account is ABSA?'),
        children: [
          const Padding(
            padding: EdgeInsets.fromLTRB(24, 0, 24, 8),
            child: Text('Till slips paid by card are paid from it. Asked once.', style: TextStyle(color: NaniniColors.muted)),
          ),
          for (final b in banks)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, b),
              child: Text([b.name, if (b.code.isNotEmpty) b.code, if (last4(b.number).isNotEmpty) '...${last4(b.number)}'].join('  ·  ')),
            ),
        ],
      ),
    );
    if (picked == null) return null;
    await prefs.setString(key, picked.id);
    return (id: picked.id, name: picked.name, code: picked.code);
  }

  Future<void> _saveCustomers() async {
    try {
      final one = customer;
      final customers = [for (final c in await SalesRepository().fetchCustomers()) if (one == null || c.id == one.id) c];
      final recipients = await DeliveryRepository().fetchMarketAgents();
      if (await _save('Xero customers${_who(one?.name)}.csv', xeroCustomerRows(customers, recipients)) && mounted) {
        showToast(context, one == null ? 'Saved ${customers.length} customers' : 'Saved ${one.name}');
      }
    } catch (e) {
      if (mounted) await showProblem(context, friendlyDbError(e), title: 'Could not export');
    }
  }

  Future<void> _saveSuppliers() async {
    try {
      final one = supplier;
      final suppliers = [for (final s in await SuppliersRepository().fetchSuppliers()) if (one == null || s.id == one.id) s];
      if (await _save('Xero suppliers${_who(one?.name)}.csv', xeroSupplierRows(suppliers)) && mounted) {
        showToast(context, one == null ? 'Saved ${suppliers.length} suppliers' : 'Saved ${one.name}');
      }
    } catch (e) {
      if (mounted) await showProblem(context, friendlyDbError(e), title: 'Could not export');
    }
  }

  Widget _newOnly(Key key, bool value, String what, ValueChanged<bool> onChanged) => CheckboxListTile(
        key: key,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: value,
        onChanged: (v) => onChanged(v ?? true),
        title: const Text('Only what is not in Xero yet'),
        subtitle: Text(value
            ? 'The $what already sent are left out; these are marked sent once saved'
            : 'Every one in the period -- also those already in Xero (they would be there twice)'),
      );

  /// Which of [items] to save: those not sent yet (when [newOnly]), else all.
  /// Null when the sent marks can't be read (docs/sql/xero_sent.sql not run).
  Future<({List<T> fresh, List<T> changed, int alreadySent, Map<String, double> sentBefore})?> _notSentYet<T>(
      String table, List<T> items, String Function(T) idOf, double Function(T) totalOf, bool newOnly, {bool Function(T)? addOn}) async {
    if (!newOnly) return (fresh: items, changed: <T>[], alreadySent: 0, sentBefore: <String, double>{});
    final sent = await (widget.loadSent ?? _loadSent)(table);
    if (sent == null) {
      if (mounted) {
        await showProblem(context,
            'The hub doesn\'t know yet what is already in Xero: run nanini_app/docs/sql/xero_sent.sql in the Supabase SQL editor once. '
            'Or untick "Only what is not in Xero yet" to save every one in the period.',
            title: 'Not set up yet');
      }
      return null;
    }
    return xeroNotSentYet(items, idOf, totalOf, sent, addOn: addOn);
  }

  /// Document id -> when sent and the total, for [table]; null without the columns.
  static Future<Map<String, XeroSent>?> _loadSent(String table) async {
    try {
      final out = <String, XeroSent>{};
      for (var at = 0;; at += 1000) {
        final rows = await sb.from(table).select('id, xero_sent_at, xero_sent_total').not('xero_sent_at', 'is', null).order('id').range(at, at + 999);
        for (final r in rows as List) {
          out[r['id'] as String] = XeroSent.fromJson(r as Map<String, dynamic>);
        }
        if (rows.length < 1000) return out;
      }
    } catch (_) {
      return null;
    }
  }

  /// Marks the documents saved for Xero as sent, with their totals. False if it couldn't.
  Future<bool> _markSent(String table, Map<String, double> totals) async {
    if (widget.markSent != null) return widget.markSent!(table, totals);
    try {
      final now = DateTime.now().toUtc().toIso8601String();
      final ids = totals.keys.toList();
      for (var i = 0; i < ids.length; i += 20) {
        await Future.wait([
          for (final id in ids.skip(i).take(20)) sb.from(table).update({'xero_sent_at': now, 'xero_sent_total': totals[id]}).eq('id', id),
        ]);
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _nothingNew(String what, int alreadySent, _Changed changed) async {
    if (!mounted) return;
    if (changed.labels.isEmpty) {
      showToast(context, alreadySent == 0 ? 'Nothing to save.' : 'Nothing new: all $alreadySent $what in the period are in Xero already.');
      return;
    }
    await _changedSinceSent(changed, nothingNew: true);
  }

  /// Sent to Xero before, changed in the hub since: not sent again (it would be
  /// there twice) -- fix it in Xero by hand.
  /// "Fixed in Xero": their totals now are taken as what Xero has, so they
  /// come off the list.
  Future<void> _changedSinceSent(_Changed changed, {bool nothingNew = false}) async {
    if (changed.labels.isEmpty || !mounted) return;
    if (!await showChangedSinceSent(context, changed.labels, nothingNew: nothingNew) || !mounted) return;
    final ok = await _markSent(changed.table, changed.totals);
    if (!mounted) return;
    if (ok) {
      showToast(context, '${changed.labels.length} marked as fixed in Xero: off the list');
    } else {
      await showProblem(context, 'Could not mark them as fixed (run docs/sql/xero_sent.sql).', title: 'Not marked');
    }
  }

  Widget _whoRow(String label, String value, Key key, VoidCallback onTap) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 12),
        child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(label, style: const TextStyle(color: NaniniColors.muted)),
          OutlinedButton.icon(key: key, onPressed: onTap, icon: const Icon(Icons.arrow_drop_down), label: Text(value)),
        ]),
      );

  /// The account sales dated [from] to [to] (yyyy-MM-dd), all pages.
  Future<List<SalesReport>> _reports(String from, String to) async {
    final out = <SalesReport>[];
    for (var at = 0;; at += 1000) {
      final rows = await sb.from('sales_reports').select().gte('report_date', from).lte('report_date', to).order('report_date').order('id').range(at, at + 999);
      out.addAll((rows as List).map((r) => SalesReport.fromJson(r as Map<String, dynamic>)));
      if (rows.length < 1000) return out;
    }
  }

  /// Saves [rows] as a CSV called [name]. True when saved.
  Future<bool> _save(String name, List<List<String>> rows) async {
    final bytes = Uint8List.fromList(utf8.encode(const ListToCsvConverter().convert(rows)));
    if (widget.save != null) return widget.save!(name, bytes);
    final path = await FilePicker.platform.saveFile(
      dialogTitle: 'Save $name',
      fileName: name,
      type: FileType.custom,
      allowedExtensions: const ['csv'],
      bytes: bytes,
    );
    if (path == null) return false;
    // Windows and the desktop only give the path: write it here.
    if (!Platform.isAndroid && !Platform.isIOS) await File(path).writeAsBytes(bytes);
    return true;
  }
}

/// Picks one of [items] (with a search box), or [all]: (null) for all,
/// (item) for one; null when cancelled.
Future<(T?,)?> _pickOne<T>(BuildContext context, {required String title, required String all, required List<T> items, required String Function(T) name}) {
  final sorted = [...items]..sort((a, b) => name(a).toLowerCase().compareTo(name(b).toLowerCase()));
  var query = '';
  return showDialog<(T?,)>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setLocal) {
        final q = query.trim().toLowerCase();
        final shown = [for (final x in sorted) if (q.isEmpty || name(x).toLowerCase().contains(q)) x];
        return AlertDialog(
          title: Text(title),
          content: SizedBox(
            width: 420,
            height: 460,
            child: Column(children: [
              TextField(
                key: const Key('xero_pick_search'),
                autofocus: true,
                decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search'),
                onChanged: (v) => setLocal(() => query = v),
              ),
              const SizedBox(height: 8),
              Expanded(
                child: ListView(children: [
                  if (q.isEmpty)
                    ListTile(
                      leading: const Icon(Icons.groups_outlined),
                      title: Text(all, style: const TextStyle(fontWeight: FontWeight.w700)),
                      onTap: () => Navigator.pop(ctx, (null,)),
                    ),
                  for (final x in shown) ListTile(title: Text(name(x)), onTap: () => Navigator.pop(ctx, (x,))),
                  if (shown.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('None found', style: TextStyle(color: NaniniColors.muted))),
                ]),
              ),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel'))],
        );
      },
    ),
  );
}

/// Payments to match in Xero: per payment (newest first) the receipt and the
/// invoices to tick in Find & Match.
class XeroPaymentsPage extends StatelessWidget {
  const XeroPaymentsPage({super.key, required this.items, required this.period});
  final List<XeroPaymentToMatch> items;
  final String period;

  @override
  Widget build(BuildContext context) {
    final missing = items.where((i) => !i.allInXero).length;
    return Scaffold(
      backgroundColor: NaniniColors.paper,
      appBar: const NaniniAppBar(title: 'Payments to match'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
              'In Xero: Accounting > Bank accounts > ABSA > Reconcile. For each receipt below: Find & Match, then tick its invoices. '
              '$period.${missing == 0 ? '' : ' $missing payment${missing == 1 ? ' has' : 's have'} invoices not in Xero yet (red): save the sales invoices first.'}',
              style: const TextStyle(color: NaniniColors.muted)),
          const SizedBox(height: 12),
          if (items.isEmpty) const Padding(padding: EdgeInsets.all(16), child: Text('No payment summaries in this period.')),
          for (final p in items)
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Row(children: [
                    Expanded(child: Text('${fmtDateDisplay(p.date)} · ${p.customer}', style: Theme.of(context).textTheme.titleSmall)),
                    Text(fmtRCents(p.payment.amount), style: const TextStyle(fontWeight: FontWeight.w700)),
                  ]),
                  Text(
                      p.payment.bankDate == null
                          ? 'Payment summary of ${fmtDateDisplay(p.payment.date)} (not found in the bank yet)'
                          : 'In the bank ${fmtDateDisplay(p.payment.bankDate)} · tick ${p.invoices.length} invoice${p.invoices.length == 1 ? '' : 's'}',
                      style: const TextStyle(color: NaniniColors.muted, fontSize: 12)),
                  const SizedBox(height: 6),
                  for (final i in p.invoices)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(children: [
                        Icon(i.inXero ? Icons.check_box_outline_blank : Icons.error_outline, size: 18, color: i.inXero ? NaniniColors.muted : NaniniColors.red),
                        const SizedBox(width: 8),
                        Expanded(
                          child: SelectableText(
                              '${i.number}${i.inXero ? '' : '  (not in Xero yet)'}${i.loans.abs() < 0.005 ? '' : '  · less loans ${fmtRCents(i.loans)}'}',
                              style: TextStyle(color: i.inXero ? null : NaniniColors.red)),
                        ),
                        Text(fmtRCents(i.nett)),
                      ]),
                    ),
                ]),
              ),
            ),
        ],
      ),
    );
  }
}

/// Documents sent to Xero before and changed in the hub since: their
/// [labels] to show, and each one's total now (by id) for [table].
typedef _Changed = ({String table, Set<String> labels, Map<String, double> totals});

_Changed _changes<T>(String table, List<T> items, String Function(T) label, String Function(T) idOf, double Function(T) totalOf) =>
    (table: table, labels: items.map(label).toSet(), totals: xeroTotalsByDoc(items, idOf, totalOf));

/// Sent to Xero before, changed in the hub since: not sent again (it would be
/// there twice) -- fix it in Xero by hand. True when "Fixed in Xero" is
/// pressed (take them off the list), false for OK.
Future<bool> showChangedSinceSent(BuildContext context, Set<String> labels, {bool nothingNew = false}) async {
  const title = 'Changed since sent to Xero';
  final message = '${nothingNew ? 'Nothing new to save. ' : ''}'
      'These were sent to Xero before and have changed in the hub since, so they are not sent again -- change them in Xero by hand:\n\n'
      '${labels.take(15).join('\n')}${labels.length > 15 ? '\n... and ${labels.length - 15} more' : ''}\n\n'
      'Once they are right in Xero, press "Fixed in Xero" and they come off this list.';
  final fixed = await showDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text(title),
      content: copyableMessage(message),
      actions: [
        CopyTextButton('$title\n\n$message'),
        OutlinedButton(key: const Key('xero_changed_fixed'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Fixed in Xero')),
        FilledButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('OK')),
      ],
    ),
  );
  return fixed == true;
}

/// The Xero export's period at first: the start of the financial year
/// (1 March), not before the conversion date ([kXeroFrom]), to today.
(DateTime, DateTime) xeroDefaultPeriod(DateTime now) {
  final today = DateTime(now.year, now.month, now.day);
  final yearStart = DateTime(now.month >= 3 ? now.year : now.year - 1, 3, 1);
  final first = DateTime.parse(kXeroFrom);
  final from = yearStart.isBefore(first) ? first : yearStart;
  return (from, today.isBefore(from) ? from : today);
}
