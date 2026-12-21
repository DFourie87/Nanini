"""Green Network Fresh Produce: its supplier-invoice copy per load (into Sales).

    python -m unittest scripts/test_green_network.py
"""
import pathlib
import sys
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))

from import_sales_report import AgentDocument, ParseError, detect_and_parse  # noqa: E402

# A page as pdfplumber reads it (address and bank lines left out).
INVOICE = """Copy Supp. Inv
Date 22/10/26
Page 1
Document No IN160835
Green Network Fresh Produce (Pty) Ltd.
Deliver to
Nanini Boerdery
Account Your Reference Tax Exempt Tax Reference Sales Code
NAN001 26107 N Exclusive
Code Description Quantity Unit Unit Price Disc% Tax Nett Price
POTC1LM10 Potato Class 1 Large Med 10kg 1,760 50.00 0.00% 88,000.00
POTC1L10 Potato Class 1 Large 10kg 1,540 55.00 0.00% 84,700.00
POTC2L10 Potato Class 2 Large 10kg 110 50.00 0.00% 5,500.00
0180410 GN Commission @ 10% 15.00% -17,820.00
LOADED ON FARM
R6.50 DEDUCTED FOR TRSP
Sub Total 160,380.00
Discount @ 0.00% 0.00
Amount Excl Tax 160,380.00
Received in good order
Tax -2,673.00
Signed___________________ Date__________________ Total 157,707.00
"""

PALLETS = """Copy Supp. Inv
Date 22/10/26
Document No IN160836
Green Network Fresh Produce (Pty) Ltd.
NAN001 26107-PAL N Exclusive
Code Description Quantity Unit Unit Price Disc% Tax Nett Price
0196100 31 PALLET @ R65 INCL 15.00% 1,752.17
Sub Total 1,752.17
Amount Excl Tax 1,752.17
Tax 262.83
Signed___________________ Date__________________ Total 2,015.00
"""


class GreenNetworkTest(unittest.TestCase):
    def test_a_load_into_sales(self):
        reports = detect_and_parse([INVOICE, PALLETS])
        self.assertEqual(len(reports), 1)  # the pallet invoice isn't a sale
        r = reports[0]
        self.assertEqual(
            (r["category"], r["agent"], r["report_number"], r["report_date"], r["gross_total"], r["commission_before_vat"], r["vat"], r["nett_amount"]),
            ("potatoes", "Grow Green Network", "IN160835", "2026-10-22", 178200.0, 17820.0, 2673.0, 157707.0),
        )
        lines = {(li["subcategory"], li["class"]): (li["qty"], li["gross_amount"]) for li in r["line_items"]}
        self.assertEqual(lines, {
            ("Large/Medium", "Class 1"): (1760, 88000.0),
            ("Large", "Class 1"): (1540, 84700.0),
            ("Large", "Class 2"): (110, 5500.0),
        })

    def test_only_the_pallet_invoice_is_not_a_sale(self):
        with self.assertRaises(AgentDocument):
            detect_and_parse([PALLETS])

    def test_an_unknown_product_is_named_not_guessed(self):
        with self.assertRaises(ParseError) as e:
            detect_and_parse([INVOICE.replace("POTC2L10 Potato", "BNUT07 Butternut")])
        self.assertIn("BNUT07", str(e.exception))

    def test_totals_that_dont_add_up_are_not_imported(self):
        with self.assertRaises(ParseError):
            detect_and_parse([INVOICE.replace("Total 157,707.00", "Total 157,000.00")])


class FreshmarkDailyReportTest(unittest.TestCase):
    def test_botha_roodts_daily_sales_report_is_not_an_account_sale(self):
        daily = """BOTHA ROODT DAILY SALES EMAIL REPORT FOR 22 Oct 2026 TO 22 Oct 2026
SUPPLIER : 092220 NANINI 121 BK (NANINI BOERDERY) RUN ON 22 Oct 2026 AT 15:01:06
SUMMARY PER PRODUCT
POWK PC100 CL1 L * RED 1320 59.67 78770.00 0
"""
        with self.assertRaises(AgentDocument):
            detect_and_parse([daily])


# Since November 2026 its copy says "Supplier Invoice" (not "Copy Supp. Inv").
NEW_INVOICE = """Supplier Invoice
Date 18/11/26
Page 1
Document No IN100958
Green Network Fresh Produce (Pty) Ltd.
Deliver to
Nanini Boerdery
Account Your Reference Tax Exempt Tax Reference Sales Code
NAN001 99130-3 N Exclusive
Code Description Quantity Unit Unit Price Disc% Tax Nett Price
POTC1M7 Potato Class 1 Med 7kg 500 40.00 0.00% 20,000.00
0180410 GN Commission @ 10% 15.00% -2,000.00
Sub Total 18,000.00
Discount @ 0.00% 0.00
Amount Excl Tax 18,000.00
Received in good order
Tax -300.00
Signed___________________ Date__________________ Total 17,700.00
"""

NEW_PALLETS = """Supplier Invoice
Date 18/11/26
Page 1
Document No IN100960
Green Network Fresh Produce (Pty) Ltd.
Account Your Reference Tax Exempt Tax Reference Sales Code
NAN001 99130-3-PAL N Exclusive
Code Description Quantity Unit Unit Price Disc% Tax Nett Price
0196100 4 PALLETS @ R65 INCL 15.00% 226.09
Sub Total 226.09
Discount @ 0.00% 0.00
Amount Excl Tax 226.09
Received in good order
Tax 33.91
Signed___________________ Date__________________ Total 260.00
"""


class GreenNetworkSupplierInvoiceTest(unittest.TestCase):
    def test_the_new_heading_is_read(self):
        reports = detect_and_parse([NEW_INVOICE, NEW_PALLETS])
        self.assertEqual(len(reports), 1)
        r = reports[0]
        self.assertEqual((r["report_number"], r["report_date"], r["gross_total"], r["commission_before_vat"], r["vat"], r["nett_amount"]),
                         ("IN100958", "2026-11-18", 20000.0, 2000.0, 300.0, 17700.0))
        self.assertEqual([(d["label"], d["amount"], d["vat"]) for d in r["deductions"]][1],
                         ("Pallets paid for: 4 PALLETS @ R65 INCL (IN100960)", -226.09, -33.91))

    def test_its_pallet_invoice_on_its_own_names_its_load(self):
        from import_sales_report import PalletInvoice
        with self.assertRaises(PalletInvoice) as e:
            detect_and_parse([NEW_PALLETS])
        (doc_no, _, _, load), = e.exception.pallets
        self.assertEqual((doc_no, load), ("IN100960", "99130-3"))


if __name__ == "__main__":
    unittest.main()


class FreshmarkPaymentSummaryTest(unittest.TestCase):
    def test_a_payment_summary_is_an_agent_document_not_an_unknown_layout(self):
        summary = """PAYMENT SUMMARY FOR PAYMENT DATED : 25/11/2026 11:05:25
SUPPLIER : 000001 - TEST FARM
ACC/SL DELIV.NO SUPPL REFNO SALES DEDUCTS VALUE QTYPAID CHEQ/TFER
11111 222222 33333 1000.00 100.00 900.00 10 Transfer
1000.00 100.00 900.00 10
"""
        with self.assertRaises(AgentDocument):
            detect_and_parse([summary])

    def test_universal_leafs_packing_tax_invoice_is_an_agent_document(self):
        page2 = """TAX INVOICE
Date: 26 Nov 2026
Test Farm
Grower No: 1 Your VAT# 1234567890
Your Ref# ULSA000001
Description Quantity Price Per Unit Amount Excl. VAT @ 15% Total
Packing Material 10,00 3,20 32,00 4,80 36,80
32,00 4,80 36,80
"""
        with self.assertRaises(AgentDocument):
            detect_and_parse([page2])

