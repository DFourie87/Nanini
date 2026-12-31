import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nanini_app/features/xero/xero_balances_page.dart';
import 'package:nanini_app/features/suppliers/suppliers_models.dart';
import 'package:nanini_app/features/xero/xero_api.dart';
import 'package:nanini_app/features/xero/xero_sync.dart';

XeroMoneyOut out(String id, String date, double amount, String contact, [String what = 'Bill']) =>
    XeroMoneyOut(id: id, date: date, amount: amount, contact: contact, what: what);

SupplierPayment pay(String id, String supplier, String date, double amount, [String? notes]) =>
    SupplierPayment(id: id, supplierId: supplier, date: date, amount: amount, notes: notes);

void main() {
  test('Xero dates: DateString, or the /Date(ms)/ form', () {
    expect(xeroDate({'DateString': '2026-10-06T00:00:00'}), '2026-10-06');
    expect(xeroDate({'Date': '/Date(1791244800000+0000)/'}), '2026-10-06');
    expect(xeroDate({'Date': 'nonsense'}), isNull);
  });

  test('bill payments and spend money read from Xero; deleted ones and other payments left out', () {
    final bills = xeroBillPayments([
      {'PaymentID': 'p1', 'PaymentType': 'ACCPAYPAYMENT', 'Status': 'AUTHORISED', 'DateString': '2026-10-06T00:00:00', 'Amount': 108415.10,
        'Invoice': {'InvoiceNumber': 'IN002886', 'Contact': {'Name': 'Drip Irrigation'}}},
      {'PaymentID': 'p2', 'PaymentType': 'ACCRECPAYMENT', 'Status': 'AUTHORISED', 'DateString': '2026-10-06T00:00:00', 'Amount': 5},
      {'PaymentID': 'p3', 'PaymentType': 'ACCPAYPAYMENT', 'Status': 'DELETED', 'DateString': '2026-10-06T00:00:00', 'Amount': 5},
    ]);
    expect([for (final b in bills) (b.id, b.date, b.amount, b.contact, b.what)], [('p1', '2026-10-06', 108415.10, 'Drip Irrigation', 'Bill IN002886')]);
    final spend = xeroSpendMoney([
      {'BankTransactionID': 't1', 'Type': 'SPEND-OVERPAYMENT', 'Status': 'AUTHORISED', 'DateString': '2026-11-08T00:00:00', 'Total': 11172.76, 'Contact': {'Name': 'SRT Fuel'}},
      {'BankTransactionID': 't2', 'Type': 'RECEIVE', 'Status': 'AUTHORISED', 'DateString': '2026-11-08T00:00:00', 'Total': 9, 'Contact': {'Name': 'X'}},
      {'BankTransactionID': 't3', 'Type': 'SPEND', 'Status': 'AUTHORISED', 'DateString': '2026-11-08T00:00:00', 'Total': 50, 'Contact': {'Name': ''}},
    ]);
    expect([for (final s in spend) (s.id, s.what, s.amount)], [('t1', 'Overpayment', 11172.76)]);
  });

  test('bills and credit notes read from Xero: lines excl. VAT, inclusive or exclusive; deleted and voided ones left out', () {
    final bills = xeroBillsIn([
      {'InvoiceID': 'b1', 'Type': 'ACCPAY', 'Status': 'AUTHORISED', 'InvoiceNumber': 'TW100', 'DateString': '2026-12-20T00:00:00',
        'DueDateString': '2027-01-19T00:00:00', 'Total': 1150.0, 'TotalTax': 150.0, 'LineAmountTypes': 'Inclusive', 'Contact': {'Name': 'Twilight'},
        'LineItems': [{'Description': 'Parts', 'LineAmount': 1150.0, 'TaxAmount': 150.0, 'AccountCode': '5000'}]},
      {'InvoiceID': 'b2', 'Type': 'ACCPAY', 'Status': 'PAID', 'InvoiceNumber': 'D200', 'DateString': '2026-12-21T00:00:00', 'Total': 230.0, 'TotalTax': 30.0,
        'LineAmountTypes': 'Exclusive', 'Contact': {'Name': 'Drip'}, 'LineItems': [{'LineAmount': 200.0, 'TaxAmount': 30.0}]},
      {'InvoiceID': 'b3', 'Type': 'ACCPAY', 'Status': 'VOIDED', 'InvoiceNumber': 'X', 'DateString': '2026-12-21T00:00:00', 'Total': 5.0},
      {'InvoiceID': 'b4', 'Type': 'ACCREC', 'Status': 'AUTHORISED', 'InvoiceNumber': 'S1', 'DateString': '2026-12-21T00:00:00', 'Total': 5.0},
    ]);
    expect([for (final b in bills) (b.id, b.number, b.date, b.dueDate, b.total, b.vat, b.status)],
        [('b1', 'TW100', '2026-12-20', '2027-01-19', 1150.0, 150.0, 'AUTHORISED'), ('b2', 'D200', '2026-12-21', null, 230.0, 30.0, 'PAID')]);
    expect([for (final l in bills[0].lines) (l.description, l.excl, l.vat, l.account)], [('Parts', 1000.0, 150.0, '5000')]);
    expect([for (final l in bills[1].lines) (l.description, l.excl, l.vat, l.account)], [(null, 200.0, 30.0, null)]);
    final credits = xeroBillsIn([
      {'CreditNoteID': 'c1', 'Type': 'ACCPAYCREDIT', 'Status': 'AUTHORISED', 'CreditNoteNumber': 'CN1', 'DateString': '2026-12-22T00:00:00', 'Total': 115.0, 'TotalTax': 15.0},
    ], credit: true);
    expect([for (final c in credits) (c.id, c.credit, c.number, c.total)], [('c1', true, 'CN1', 115.0)]);
  });

  test('bills made only in Xero: taken in once; the hub\'s own, maybe-doubles, drafts and the closed period left out', () {
    final tw = Supplier(id: 't', name: 'Twilight');
    final drip = Supplier(id: 'd', name: 'Drip');
    XeroBillIn bill(String id, String contact, String number, String date, double total, {String status = 'AUTHORISED', bool credit = false}) =>
        XeroBillIn(id: id, credit: credit, contact: contact, number: number, date: date, total: total, vat: 0, status: status);
    final r = xeroBillsToAdd(
      suppliers: [tw, drip],
      docs: [
        SupplierDoc(id: '1', supplierId: 't', kind: SupplierDocKind.invoice, date: '2026-12-01', amount: 500, reference: 'TW 090'),
        SupplierDoc(id: '2', supplierId: 'd', kind: SupplierDocKind.invoice, date: '2026-12-10', amount: 777, reference: 'D150', cashSale: true),
        SupplierDoc(id: '3', supplierId: 'd', kind: SupplierDocKind.invoice, date: '2026-12-05', amount: 50, notes: 'From Xero: Bill D140 (Xero x9)'),
        SupplierDoc(id: '4', supplierId: 't', kind: SupplierDocKind.invoice, date: '2026-11-02', amount: 60),
      ],
      bills: [
        bill('x1', 'Twilight', 'TW100', '2026-12-20', 1150),
        bill('x2', 'Twilight', 'tw-090', '2026-12-01', 500), // the hub's own (sent from the hub)
        bill('x3', 'Drip', 'D151', '2026-12-11', 777), // the same amount a day from the hub's D150: maybe in
        bill('x9', 'Drip', 'D140B', '2026-12-05', 50), // taken from Xero before
        bill('x4', 'Drip', 'D160', '2026-12-15', 99, status: 'DRAFT'),
        bill('x5', 'Drip', 'D099', '2026-10-30', 10), // the closed VAT period
        bill('x6', 'Other', 'O1', '2026-12-15', 40),
        bill('x7', 'Twilight', 'Invoice 02/11/2026', '2026-11-02', 60), // the hub's without a number, as it sent it
        bill('x8', 'Drip', 'DC1', '2026-12-16', 23, credit: true),
      ],
    );
    expect([for (final b in r.add) b.bill.id], ['x8', 'x1']); // by date
    expect([for (final b in r.maybeIn) b.bill.id], ['x3']);
    expect((r.alreadyIn, r.drafts), (3, 1));
    expect(r.notSuppliers, {'Other': 40.0});
    expect(r.add.firstWhere((b) => b.bill.id == 'x1').notes, 'From Xero: Bill TW100 (Xero x1)');
  });

  test('balances side by side: differences first; a Xero contact with a balance that isn\'t in the hub too', () {
    final rows = xeroBalanceRows(
      xero: [
        XeroContactBalance('Laeveld Agrochem', 110228, 0),
        XeroContactBalance('Omnia', 81637.50, 0),
        XeroContactBalance('Botha Roodt Johannesburg', 0, 553016.07),
        XeroContactBalance('PXD Plastics (Pty) Ltd', 12753.95, 0),
        XeroContactBalance('Empty', 0, 0),
      ],
      suppliersDue: {'Laeveld Agrochem': 58793, 'Omnia ': 81637.50, 'Polokwane Municipality - 0000000885': -21829.85},
      customersOwed: {'Botha Roodt Johannesburg': 553016.07},
    );
    // Customers, then suppliers, then only in Xero; each alphabetically.
    expect([for (final r in rows) (r.name, r.kind, r.xero, r.hub, r.differs)], [
      ('Botha Roodt Johannesburg', 'Customer', 553016.07, 553016.07, false),
      ('Laeveld Agrochem', 'Supplier', 110228.0, 58793.0, true),
      ('Omnia', 'Supplier', 81637.50, 81637.50, false),
      ('Polokwane Municipality - 0000000885', 'Supplier', null, -21829.85, true),
      ('PXD Plastics (Pty) Ltd', 'Only in Xero', 12753.95, null, true),
    ]);
    expect(rows[1].difference, 51435.0);
  });

  test('supplier payments from Xero: the ones the bank already brought are left out, also when Xero split them', () {
    final eskom = Supplier(id: 'e', name: 'Eskom - 5851646746');
    final vkb = Supplier(id: 'v', name: 'VKB');
    final srt = Supplier(id: 's', name: 'SRT Fuel');
    final novon = Supplier(id: 'n', name: 'Novon');
    final r = xeroSupplierPaymentsToAdd(
      out: [
        // Eskom 28 Sep: one bank payment, in Xero part bill, part spend money.
        out('a', '2026-09-28', 5373.34, 'Eskom - 5851646746'),
        out('b', '2026-09-28', 4840.01, 'Eskom - 5851646746', 'Spend money'),
        // VKB 7 Sep: many bills, R0.55 short of the bank payment (rounding).
        out('c', '2026-09-07', 29000.00, 'VKB'),
        out('d', '2026-09-07', 873.45, 'VKB'),
        // SRT's overpayment: in the bank a day later.
        out('e', '2026-11-08', 11172.76, 'srt fuel', 'Overpayment'),
        // Taken in from Xero before.
        out('f', '2026-11-10', 500, 'Novon'),
        // New: paid in Xero, not in the hub.
        out('g', '2026-11-12', 845.57, 'Novon'),
        // Spend money at the supplier (a purchase paid there and then): never on its account.
        out('j', '2026-09-26', 979.20, 'Novon', 'Spend money'),
        // Not a hub supplier.
        out('h', '2026-11-12', 2000, 'Wages'),
        out('i', '2026-11-13', 1000, 'Wages'),
      ],
      suppliers: [eskom, vkb, srt, novon],
      payments: [
        pay('1', 'e', '2026-09-28', 10213.35),
        pay('2', 'v', '2026-09-07', 29874.00),
        pay('3', 's', '2026-11-09', 11172.76),
        pay('4', 'n', '2026-11-10', 500, 'From Xero: Bill X (Xero f)'),
      ],
    );
    expect([for (final p in r.add) (p.supplier.name, p.money.id, p.money.amount)], [('Novon', 'g', 845.57)]);
    expect(r.add.single.notes, 'From Xero: Bill (Xero g)');
    expect(r.alreadyIn, 6);
    expect(r.notSuppliers, {'Wages': 3000.0});
  });

  test('supplier payments from Xero: a bill that is a till slip in the hub (never on the account) is not taken in', () {
    // Made-up figures.
    final vkb = Supplier(id: 'v', name: 'VKB');
    final r = xeroSupplierPaymentsToAdd(
      out: [out('a', '2026-11-02', 150.00, 'VKB', 'Bill K100'), out('b', '2026-11-20', 900.00, 'VKB', 'Bill A200')],
      suppliers: [vkb],
      payments: const [],
      docs: [
        SupplierDoc(id: 't', supplierId: 'v', kind: SupplierDocKind.invoice, date: '2026-11-01', amount: 150, reference: 'K100', cashSale: true),
        SupplierDoc(id: 'i', supplierId: 'v', kind: SupplierDocKind.invoice, date: '2026-10-20', amount: 900, reference: 'A200'),
      ],
    );
    expect([for (final p in r.add) p.money.id], ['b']);
    expect(r.tillSlips, 1);
  });

  test('supplier payments from Xero: a bill the hub does not have, for a supplier whose invoices it keeps, is not taken in', () {
    // Made-up figures.
    final vkb = Supplier(id: 'v', name: 'VKB');
    final novon = Supplier(id: 'n', name: 'Novon');
    final r = xeroSupplierPaymentsToAdd(
      out: [
        // Made only in Xero (a till purchase): not on the account.
        out('a', '2026-10-11', 750.00, 'VKB', 'Bill 470001'),
        // In the hub.
        out('b', '2026-11-20', 900.00, 'VKB', 'Bill A200'),
        // A hub bill without a number: taken in.
        out('c', '2026-11-21', 80.00, 'VKB', 'Bill Invoice 02 Sep 2026'),
        // The hub keeps no invoices for Novon: its bills' payments are taken in.
        out('d', '2026-11-22', 500.00, 'Novon', 'Bill N9'),
      ],
      suppliers: [vkb, novon],
      payments: const [],
      docs: [SupplierDoc(id: 'i', supplierId: 'v', kind: SupplierDocKind.invoice, date: '2026-10-20', amount: 900, reference: 'A200')],
    );
    expect([for (final p in r.add) p.money.id], ['b', 'c', 'd']);
    expect(r.notInHub, 1);
  });

  test('supplier payments from Xero: a bank payment Xero split over bills the hub has and bills it does not is already in', () {
    // Made-up figures. The bank paid R1,000 on the account; Xero matched it
    // to a bill in the hub (R600) and one made only in Xero (R400).
    final vkb = Supplier(id: 'v', name: 'VKB');
    final r = xeroSupplierPaymentsToAdd(
      out: [out('a', '2026-09-07', 600.00, 'VKB', 'Bill A200'), out('b', '2026-09-07', 400.00, 'VKB', 'Bill 470002')],
      suppliers: [vkb],
      payments: [pay('1', 'v', '2026-09-07', 1000.00)],
      docs: [SupplierDoc(id: 'i', supplierId: 'v', kind: SupplierDocKind.invoice, date: '2026-08-20', amount: 600, reference: 'A200')],
    );
    expect(r.add, isEmpty);
    expect((r.alreadyIn, r.notInHub), (2, 0));
  });

  testWidgets('the page: balances side by side, and Xero\'s new supplier payments taken in once', (tester) async {
    final client = MockClient((req) async {
      final path = req.url.path;
      if (path.endsWith('/Contacts')) {
        return http.Response(jsonEncode({
          'Contacts': [
            {'Name': 'Laeveld Agrochem', 'Balances': {'AccountsPayable': {'Outstanding': 110228.0}}},
            {'Name': 'Novon', 'Balances': {'AccountsPayable': {'Outstanding': 11552.46}}},
          ]
        }), 200);
      }
      if (path.endsWith('/Payments')) {
        return http.Response(jsonEncode({
          'Payments': [
            {'PaymentID': 'p9', 'PaymentType': 'ACCPAYPAYMENT', 'Status': 'AUTHORISED', 'DateString': '2026-11-12T00:00:00', 'Amount': 845.57,
              'Invoice': {'InvoiceNumber': 'OBC-NOVON', 'Contact': {'Name': 'Novon'}}},
          ]
        }), 200);
      }
      return http.Response(jsonEncode({'BankTransactions': []}), 200);
    });
    final api = XeroApi(
        client: client,
        store: MemoryXeroStore()
          ..connection = XeroConnection(
              clientId: 'c', accessToken: 'a', refreshToken: 'r', expiresAt: DateTime.utc(2030), tenantId: 't', tenantName: 'Nanini'),
        wait: (_) async {});
    final novon = Supplier(id: 'n', name: 'Novon');
    final added = <XeroPaymentToAdd>[];
    await tester.pumpWidget(MaterialApp(
        home: XeroBalancesPage(
      api: api,
      loadHub: () async => XeroHubSide(
          suppliersDue: {'Laeveld Agrochem': 58793, 'Novon': 11552.46}, customersOwed: const {}, suppliers: [novon], payments: const []),
      addPayment: (p) async => added.add(p),
    )));
    await tester.pumpAndSettle();
    expect(find.text('1 differ'), findsOneWidget);
    expect(find.text('Suppliers -- 1 differ'), findsOneWidget);
    expect(find.byKey(const Key('xero_heading_Customer')), findsNothing);
    expect(find.textContaining('R51 435.00'), findsOneWidget);
    await tester.tap(find.byKey(const Key('xero_take_payments')));
    await tester.pumpAndSettle();
    expect(find.text('Take 1 payment(s) from Xero?'), findsOneWidget);
    await tester.tap(find.text('Take them in'));
    await tester.pumpAndSettle();
    expect([for (final p in added) (p.supplier.id, p.money.date, p.money.amount)], [('n', '2026-11-12', 845.57)]);
  });

  testWidgets('the page: a bill made only in Xero taken in once, after a confirm', (tester) async {
    final asked = <String>[];
    final client = MockClient((req) async {
      final path = req.url.path;
      if (path.endsWith('/Contacts')) return http.Response(jsonEncode({'Contacts': []}), 200);
      if (path.endsWith('/Invoices')) {
        asked.add(req.url.queryParameters['where'] ?? '');
        return http.Response(jsonEncode({
          'Invoices': [
            {'InvoiceID': 'b1', 'Type': 'ACCPAY', 'Status': 'AUTHORISED', 'InvoiceNumber': 'TW100', 'DateString': '2026-12-20T00:00:00', 'Total': 1150.0,
              'TotalTax': 150.0, 'LineAmountTypes': 'Exclusive', 'Contact': {'Name': 'Twilight'}, 'LineItems': [{'LineAmount': 1000.0, 'TaxAmount': 150.0, 'AccountCode': '5000'}]},
          ]
        }), 200);
      }
      return http.Response(jsonEncode({'CreditNotes': []}), 200);
    });
    final api = XeroApi(
        client: client,
        store: MemoryXeroStore()
          ..connection = XeroConnection(
              clientId: 'c', accessToken: 'a', refreshToken: 'r', expiresAt: DateTime.utc(2030), tenantId: 't', tenantName: 'Nanini'),
        wait: (_) async {});
    final added = <XeroBillToAdd>[];
    await tester.pumpWidget(MaterialApp(
        home: XeroBalancesPage(
      api: api,
      loadHub: () async => XeroHubSide(suppliersDue: const {}, customersOwed: const {}, suppliers: [Supplier(id: 't', name: 'Twilight')], payments: const []),
      addBill: (b) async => added.add(b),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('xero_take_bills')));
    await tester.pumpAndSettle();
    expect(asked, ['Type=="ACCPAY" && Date>=DateTime(2026,11,1)']);
    expect(find.text('Take 1 bill(s) from Xero?'), findsOneWidget);
    await tester.tap(find.text('Take them in'));
    await tester.pumpAndSettle();
    expect([for (final b in added) (b.supplier.id, b.bill.number, b.bill.total, b.bill.vat)], [('t', 'TW100', 1150.0, 150.0)]);
  });
}
