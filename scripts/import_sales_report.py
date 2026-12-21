#!/usr/bin/env python3
"""
Import market agent account-sales PDFs straight into the Nanini Sales
tables, instead of typing them into the app by hand.

Usage:
    pip install pdfplumber requests
    python3 scripts/import_sales_report.py path/to/invoice.pdf
    python3 scripts/import_sales_report.py path/to/a/folder   # scans recursively for PDFs
    python3 scripts/import_sales_report.py path/to/invoice.pdf --yes   # skip confirmation
    python3 scripts/import_sales_report.py --delete-report 56186011    # fix a bad import, then re-run it

A single PDF can bundle multiple invoices (one per page) — each one found
is parsed, shown, and saved as its own separate Sales report. Pointing the
script at a folder finds every PDF under it (recursively) and processes
them one by one; reports already in the database are skipped automatically
(but if one was saved without box/bag/kg counts, or a Peppadew load with its
rejected fruit as one total, its line items are replaced by the PDF's -- run
once with --rescan to fill in old reports).

Each account sale's deductions are saved line by line too (sales_deductions:
commission, market fees, levies, bank charges, each with its VAT), and the
pallets Green Network paid for (its pallet invoice) as a minus line -- the
Xero invoices are built from them. A report already in Sales without them
gets them the next time its PDF is read (--rescan).

This talks to the same Supabase project the app uses (same URL + publishable
anon key as nanini_app/lib/core/supabase_client.dart), so an insert here
shows up in the app immediately.

Run this from your own computer/network — Supabase isn't reachable from
some sandboxed environments (e.g. Claude's own containers), which is why
this exists as a script you run yourself rather than something Claude runs
for you directly.

Currently supported market agents / layouts:
  - RSA Markagente (Interaction Market Services Tshwane)
  - Wenpro Markagente, CL de Villiers Markagente, Botha Roodt Johannesburg
    and Dapper Agencies (these four share one underlying invoice template,
    in Afrikaans or English)
  - Botha Roodt's account sales from Freshmark's system (since Oct 2026):
    RSA's layout, told apart by Botha Roodt's VAT number
  - Peppadew International (the buyer): a grading report per load, its
    classes by kg and value, red or yellow by the supplier number
  - Green Network Fresh Produce (Grow Green Network): it buys the produce --
    its "Copy Supp. Inv" (Sage) per load: bags at a fixed price, less its
    commission and the VAT on it; its pallet invoice beside it is passed by
  - Universal Leaf South Africa (tobacco) — sub-grades like F2F/F2P/F4P are
    rolled up into their base grade (F1-F6, S1-S4) since that's all the
    app tracks for tobacco

Every finer size/grade split (e.g. a pepper colour's 5kg vs 4kg boxes, or a
tobacco base grade's F2F vs F2P sub-grades) is saved as its own line item,
with its quantity saved in the line item's qty (boxes, bags or kg -- the
Sales summary's box/bag counts come from it) and repeated with the average
price in its description. Pepper box sizes (5kg / 4kg) are saved as the
line's class, the same as a report typed into the app.

Adding support for another market agent: send Claude a sample PDF and ask
it to extend this script. Unknown product/grade codes raise a clear error
naming the code rather than guessing at what they mean.
"""
import argparse
import pathlib
import re
import sys

SUPABASE_URL = "https://nwyizwccmyanbdjmmdds.supabase.co"
SUPABASE_ANON_KEY = "sb_publishable_rJTMVGBh4FleAEBrDPWQzw_QC7c2dxV"

# Since the database lockdown, the public app key above can no longer read or
# write the Sales tables -- this script needs the project's SECRET key. Keep
# it only on this PC: either in the SUPABASE_SECRET_KEY environment variable
# or in scripts/supabase_secret_key.txt next to this script (that file is in
# .gitignore -- never commit it). See scripts/README.md.
SECRET_KEY_FILE = pathlib.Path(__file__).with_name("supabase_secret_key.txt")


def _api_key():
    import os

    key = os.environ.get("SUPABASE_SECRET_KEY", "").strip()
    if not key and SECRET_KEY_FILE.exists():
        key = SECRET_KEY_FILE.read_text(encoding="utf-8").strip()
    if not key:
        print(
            "WARNING: no Supabase secret key found (SUPABASE_SECRET_KEY or scripts/supabase_secret_key.txt) -- "
            "using the public key, which the locked-down database refuses.",
            file=sys.stderr,
        )
        return SUPABASE_ANON_KEY
    return key


def _auth_headers():
    key = _api_key()
    headers = {"apikey": key}
    # New-style secret keys (sb_secret_...) go in apikey only; legacy JWT
    # keys (eyJ...) and the public key also go in Authorization.
    if not key.startswith("sb_secret_"):
        headers["Authorization"] = f"Bearer {key}"
    return headers

REPORT_DB_FIELDS = [
    "category", "agent", "report_number", "report_date",
    "gross_total", "commission_before_vat", "vat", "vat_on_sales", "nett_amount",
]


class ParseError(Exception):
    pass


class AgentDocument(ParseError):
    """A market agent's other document (daily list, detail, summary,
    afrekeningstaat) -- not an account sale, but kept with them."""


class NotTracked(ParseError):
    """An invoice for a crop the farm no longer grows -- skipped quietly, not an error."""


class PalletInvoice(AgentDocument):
    """Green Network's invoice for the pallets alone (no load beside it in
    the PDF): what it paid for them belongs with the load before it."""

    def __init__(self, message, pallets):
        super().__init__(message)
        # [(document no, yyyy-MM-dd, deduction row, its load's delivery note or None)]
        self.pallets = pallets


def _deductions_if_they_add_up(rows, amount, vat):
    """The deduction rows read off an account sale -- only when they come to
    its deductions' total (before VAT, and VAT) to the cent; [] otherwise
    (the Xero invoice then shows them as one line)."""
    rows = [r for r in rows if abs(r["amount"]) >= 0.005 or abs(r["vat"]) >= 0.005]
    if not rows:
        return []
    if abs(sum(r["amount"] for r in rows) - amount) > 0.05 or abs(sum(r["vat"] for r in rows) - vat) > 0.05:
        return []
    return [{**r, "amount": round(r["amount"], 2), "vat": round(r["vat"], 2)} for r in rows]


# RSA's layout (also Farmers Trust and Freshmark's Botha Roodt): a cost per
# line -- "MARKET FEES 10675.00 1601.27 12276.27 GROSS AMOUNT 213500.00".
RSA_DEDUCTION_RE = re.compile(r"^([A-Z][A-Z0-9 .&/()'-]*?[A-Z)])[ \t]+(-?\d+\.\d{2})[ \t]+(-?\d+\.\d{2})[ \t]+(-?\d+\.\d{2})\b", re.MULTILINE)


def rsa_deductions(text, amount, vat):
    """An RSA-layout account sale's costs, line by line (between the sales
    and NETT AMOUNT)."""
    end = text.rfind("NETT AMOUNT")
    # From "** TOTAL SOLD **" (or the DEDUCTION heading) just above the costs.
    start = max(text.rfind("TOTAL SOLD", 0, end), text.rfind("DEDUCTION", 0, end)) if end >= 0 else -1
    if start < 0:
        return []
    rows = [{"label": m.group(1).strip(), "amount": float(m.group(2)), "vat": float(m.group(3))}
            for m in RSA_DEDUCTION_RE.finditer(text[start:end]) if m.group(1).strip() != "DEDUCTION"]
    return _deductions_if_they_add_up(rows, amount, vat)


def wenfam_deductions(text, amount, vat):
    """A Wenpro-family account sale's deductions, line by line: "Agent
    Commission 9.50% 11 501.01 1 725.16", "Bank Charges 20.00 3.00"."""
    head = None
    for head in re.finditer(r"^(?:Deductions|Aftrekkings)\b.*$", text, re.MULTILINE):
        pass
    total = re.search(r"^(?:Total Deductions|Totale Aftrekkings)", text, re.MULTILINE)
    if not head or not total or total.start() < head.end():
        return []
    rows = []
    for line in text[head.end():total.start()].splitlines():
        m = re.match(r"^(.+?)\s+(?:-?[\d.,]+\s?%\s+)?(-?" + NUM_DEC + r")\s+(-?" + NUM_DEC + r")\s*$", line.strip())
        if m:
            rows.append({"label": m.group(1).strip(), "amount": _sa_number(m.group(2)), "vat": _sa_number(m.group(3))})
    return _deductions_if_they_add_up(rows, amount, vat)


def extract_pages(pdf_path):
    import pdfplumber

    try:
        with pdfplumber.open(pdf_path) as pdf:
            return [page.extract_text() or "" for page in pdf.pages]
    except Exception:
        # Some PDFs trip pdfplumber up ("'<' not supported between instances
        # of 'NoneType' and 'str'"): read them with pypdfium2 (comes with
        # pdfplumber) instead.
        import pypdfium2

        doc = pypdfium2.PdfDocument(pdf_path)
        try:
            return [page.get_textpage().get_text_range().replace("\r\n", "\n") for page in doc]
        finally:
            doc.close()


# ---------------------------------------------------------------------------
# RSA Markagente (Interaction Market Services Tshwane)
# ---------------------------------------------------------------------------

RSA_PEPPER_COLOUR_MAP = {"PPRE": "Red", "PPYE": "Yellow", "PPGR": "Green"}
RSA_PEPPER_SIZE_MAP = {"L": "5kg", "M": "4kg"}
RSA_BUTTERNUT_SIZE_MAP = {"L": "10kg", "M": "7kg"}
# Product codes on old invoices for crops not in the app.
RSA_NOT_TRACKED_CODES = set()


# Washed potatoes (POWK ... POTATO MONDIAL (WASHED)): size code = class
# digit + size letter ("1L"). By price on the invoices: L > Z > M > R > S > U
# (U, the smallest, at about half of S, as Baby).
RSA_POTATO_SIZE_MAP = {"L": "Large", "Z": "Large/Medium", "M": "Medium", "R": "Small/Medium", "S": "Small", "U": "Baby", "B": "Baby"}


def potato_bag_kg(pack):
    """The bag weight in a potato's pack code: "7P70" / "PC070" -> 7, "PC100" /
    "PP100" -> 10 (tenths of a kg at the end); Green Network's "7" / "10" as
    it is. None when not known."""
    m = re.search(r"(\d+)$", pack or "")
    if not m:
        return None
    return {70: 7, 100: 10, 7: 7, 10: 10}.get(int(m.group(1)))


def potato_size(size, kg):
    """Medium comes in 7kg and 10kg bags: "Medium 7kg" / "Medium 10kg" (plain
    "Medium" when the bag isn't known). The other sizes have one bag each."""
    return f"Medium {kg}kg" if size == "Medium" and kg in (7, 10) else size


def _classify_rsa_product(code, size_code, pack=None):
    """Returns (category, subcategory, size_label) or raises ParseError.
    [pack]: the pack code after the size ("7P70", "PC100") -- a potato's bag."""
    # POWK (Tshwane) / POWW (Grow Boland, Cape Town): washed potatoes.
    if code in ("POWK", "POWW"):
        m = re.fullmatch(r"(\d)([A-Z]+)", size_code)
        if not m or m.group(2) not in RSA_POTATO_SIZE_MAP:
            raise ParseError(f"Unknown RSA potato size code {size_code!r} — add it to RSA_POTATO_SIZE_MAP.")
        return "potatoes", potato_size(RSA_POTATO_SIZE_MAP[m.group(2)], potato_bag_kg(pack)), f"Class {m.group(1)}"
    if code in RSA_NOT_TRACKED_CODES:
        raise NotTracked(f"Product {code} is no longer grown and isn't tracked in the app -- skipped.")
    if code == "MEWM":  # watermelons
        size = MELON_SIZE_MAP.get(size_code, size_code or "Size unknown")
        return "watermelon", size, size
    if code in RSA_PEPPER_COLOUR_MAP:
        return "peppers", RSA_PEPPER_COLOUR_MAP[code], RSA_PEPPER_SIZE_MAP.get(size_code, size_code)
    if code == "BNUT":
        if size_code not in RSA_BUTTERNUT_SIZE_MAP:
            raise ParseError(f"Unknown RSA butternut size code {size_code!r} — add it to RSA_BUTTERNUT_SIZE_MAP.")
        label = RSA_BUTTERNUT_SIZE_MAP[size_code]
        return "butternut", label, label
    raise ParseError(f"Unknown RSA product code {code!r} — add a mapping for it in _classify_rsa_product.")


# Agents at the Tshwane market whose account sales come from Technofresh in
# RSA's layout -- told apart by the agent's VAT number (and the file name:
# 12683_ACCSALES_PRE.RSA_... / PRE.BT1_...). BT1 prints no name: Farmers Trust.
# Botha Roodt (Joburg) sends the same layout from Freshmark's system
# (data@freshmarksystems.co.za, "Account-Sales_092220_...pdf").
TECHNOFRESH_AGENT_VAT = {"4660115843": "RSA Markagente Pretoria", "4250103472": "Farmers Trust", "4480116831": "Botha Roodt Johannesburg",
                         # Grow Boland Agents, Cape Town market: the same layout (from fourie05@gmail.com).
                         "4490116417": "Grow Boland Kaapstad"}

# Grow Boland (Cape Town market) is part of Grow Green Network: its account
# sales are Green Network's (its customer, paid by Green Network). Green
# Network's own invoice for such a load (IN..., the same delivery note) is
# what it pays: Boland's nett less the transport to Cape Town -- see
# boland_with_green_network_invoice().
BOLAND_AGENT = "Grow Boland Kaapstad"


def technofresh_agent(text, name=None):
    """The Tshwane agent of a Technofresh account sale / payment summary, or None."""
    m = re.search(r"AGENT VAT REGISTRATION NUMBER\s*:\s*(\d+)", text) or re.search(r"VAT Reg\. No\.\s*(\d+)", text)
    if m and m.group(1) in TECHNOFRESH_AGENT_VAT:
        return TECHNOFRESH_AGENT_VAT[m.group(1)]
    if name and re.search(r"_PRE\.BT\d", name.upper()):
        return "Farmers Trust"
    if "RSA MARKAGENTE" in text or "INTERACTION MARKET SERVICES" in text or (name and "_PRE.RSA" in name.upper()):
        return "RSA Markagente Pretoria"
    return None


def split_account_sales(text):
    """An RSA-layout PDF with several account sales in it (Freshmark sends
    a day's account sales as one PDF: ACCOUNT SALES NO 15601, 15602, ...):
    the text of each, in order. A sale's next pages repeating its own number
    stay with it; one account sale: the whole text."""
    # Not "PREVIOUS ACCOUNT SALES NO : 0" in each one's header.
    heads = list(re.finditer(r"(?<!PREVIOUS )ACCOUNT SALES NO\s*:\s*(\d+)", text))
    if len({m.group(1) for m in heads}) <= 1:
        return [text]
    cuts, prev = [], None
    for m in heads:
        if m.group(1) == prev:
            continue
        prev = m.group(1)
        # From the agent's VAT line just above the number (its header), else
        # the number's own line.
        cut = text.rfind("\n", 0, m.start()) + 1
        vat = text.rfind("AGENT VAT REGISTRATION NUMBER", 0, m.start())
        if vat >= 0 and m.start() - vat < 300 and (not cuts or vat > cuts[-1]):
            cut = vat
        cuts.append(cut)
    cuts[0] = 0
    return [text[a:b] for a, b in zip(cuts, cuts[1:] + [len(text)])]


def parse_rsa(text, agent="RSA Markagente Pretoria"):
    if agent == BOLAND_AGENT:
        agent = GREEN_NETWORK_AGENT
    report_number_m = re.search(r"ACCOUNT SALES NO\s*:\s*(\d+)", text)
    date_m = re.search(r"\bDATE\s*:\s*(\d{2})/(\d{2})/(\d{4})", text)
    gross_m = re.search(r"GROSS AMOUNT\s+([\d.]+)", text)
    nett_m = re.search(r"NETT AMOUNT\s+([\d.]+)", text)
    if not (report_number_m and date_m and gross_m and nett_m):
        raise ParseError("Could not find report number / date / gross / nett amount in RSA invoice text.")

    report_date = f"{date_m.group(3)}-{date_m.group(2)}-{date_m.group(1)}"

    # Named deduction rows vary (COLDSTORAGE isn't always present), so rather
    # than enumerate specific labels, take the deductions table's own grand
    # total row: a line of exactly three bare numbers (Amount, VAT, Total),
    # which always appears last, right before NETT AMOUNT.
    grand_total_matches = re.findall(r"^([\d.]+)\s+([\d.]+)\s+([\d.]+)\b", text, re.MULTILINE)
    if not grand_total_matches:
        raise ParseError("Could not find the deductions grand-total row in this RSA invoice.")
    commission_before_vat, vat, _ = (float(x) for x in grand_total_matches[-1])

    detail = {}  # (category, subcategory, class, size_label) -> {"sold": boxes, "value": rand}
    for block in text.split("---"):
        prod_m = re.search(r"PRODUCT\s*:\s*(\S+)\s+(\S+)\s+(\S+)\s+.+?SMAN", block)
        sold_m = re.search(r"SOLD\s*:\s*(\d+)", block)
        value_m = re.search(r"VALUE\s*:\s*([\d.]+)", block)
        if not prod_m or not value_m:
            continue
        code = prod_m.group(1).upper()
        size_code = prod_m.group(2).upper()
        category, subcategory, size_label = _classify_rsa_product(code, size_code, prod_m.group(3).upper())
        value = float(value_m.group(1))
        sold = int(sold_m.group(1)) if sold_m else 0

        # Pepper box size (5kg/4kg) is the app's "Weight" class for peppers;
        # a potato's class (Class 1) its "Class".
        if category == "peppers":
            klass = size_label if size_label in ("5kg", "4kg") else None
        elif category == "potatoes":
            klass = size_label
        else:
            klass = None
        key = (category, subcategory, klass, size_label)
        entry = detail.setdefault(key, {"sold": 0, "value": 0.0})
        entry["sold"] += sold
        entry["value"] += value

    if not detail:
        # Farmers Trust's layout: per product (from "MARKET GRN :") a table of
        # days and prices, its total "55.70 1430 79650.00" (average, quantity,
        # value) just before "QUANTITY OUTSTANDING".
        for block in re.split(r"MARKET GRN\s*:", text)[1:]:
            prod_m = re.search(r"PRODUCT\s*:\s*(\S+)\s+(\S+)\s+(\S+)\s+.+?SMAN", block)
            total_m = re.search(r"^\s*[\d.]+\s+(\d+)\s+([\d.]+)\s*\n\s*QUANTITY OUTSTANDING", block, re.MULTILINE)
            if not prod_m or not total_m:
                continue
            category, subcategory, size_label = _classify_rsa_product(prod_m.group(1).upper(), prod_m.group(2).upper(), prod_m.group(3).upper())
            klass = (size_label if size_label in ("5kg", "4kg") else None) if category == "peppers" else \
                size_label if category == "potatoes" else None
            entry = detail.setdefault((category, subcategory, klass, size_label), {"sold": 0, "value": 0.0})
            entry["sold"] += int(total_m.group(1))
            entry["value"] += float(total_m.group(2))
        if detail and abs(sum(d["value"] for d in detail.values()) - float(gross_m.group(1))) > 0.05:
            raise ParseError("The products don't add up to the gross amount in this account sale.")

    if not detail:
        raise ParseError("Found no product lines in this invoice.")

    return _reports_by_category(
        agent=agent,
        report_number=report_number_m.group(1),
        report_date=report_date,
        gross_total=float(gross_m.group(1)),
        commission_before_vat=round(commission_before_vat, 2),
        vat=round(vat, 2),
        nett_amount=float(nett_m.group(1)),
        detail=detail,
        deductions=rsa_deductions(text, commission_before_vat, vat),
        # Peppers and butternuts in boxes, potatoes in bags, watermelons each.
        unit_name={"potatoes": "bags", "watermelon": "units"},
        # REFNO: our delivery note (Boland's: to find Green Network's invoice for the same load).
        reference=(lambda m: m.group(1) if m else None)(re.search(r"REFNO\s*:\s*(\S+)", text)),
    )


# ---------------------------------------------------------------------------
# Shared template: Wenpro / CL de Villiers / Botha Roodt / Dapper
# (same underlying software, Afrikaans or English labels)
# ---------------------------------------------------------------------------

WENFAM_AGENT_MARKERS = [
    ("WENPRO MARKAGENTE", "Wenpro Markagente"),
    ("CL DE VILLIERS MARKAGENTE", "CL de Villiers Markagente"),
    ("BOTHA ROODT JOHANNESBURG", "Botha Roodt Johannesburg"),
    # Its statements from Freshmark's system (data@freshmarksystems.co.za).
    ("GROW BOTHA ROODT JHB", "Botha Roodt Johannesburg"),
    ("BOTHA ROODT JHB", "Botha Roodt Johannesburg"),
    ("DAPPER AGENCIES", "Dapper Agencies"),
]

NUM_INT = r"\d+(?:\s\d{3})*"
NUM_DEC = r"\d+(?:\s\d{3})*\.\d+"

# grn-no, descriptor (lazy), then 7 numeric columns:
# Lewer/Sent, ReedsBetaal/PrevPaid, Verniet/Discards, BetaalNou/PayNow,
# PrysPer/Price (decimal), Bruto/Gross (decimal), AantalVrd/QtyUnsold
WENFAM_ROW_RE = re.compile(
    r"^(\d+)\s+(.+?)\s+(" + NUM_INT + r")\s+(" + NUM_INT + r")\s+(" + NUM_INT + r")\s+(" + NUM_INT + r")\s+("
    + NUM_DEC + r")\s+(" + NUM_DEC + r")\s+(" + NUM_INT + r")\s*$",
    re.MULTILINE,
)
WENFAM_TOTAAL_RE = re.compile(
    r"^(?:Totaal|Total):\s+(" + NUM_INT + r")\s+(" + NUM_INT + r")\s+(" + NUM_INT + r")\s+(" + NUM_INT + r")\s+("
    + NUM_DEC + r")\s+(" + NUM_DEC + r")\s+(" + NUM_INT + r")\s*$",
    re.MULTILINE,
)

POTATO_SIZE_MAP = {
    "XS": "Baby", "S/M": "Small/Medium", "L/M": "Large/Medium",
    "S": "Small", "M": "Medium", "L": "Large",
}
BUTTERNUT_PACK_MAP = {"100": "10kg", "070": "7kg"}
# Pumpkins and watermelons: the size letter at the end of the product.
MELON_SIZE_MAP = {"XXS": "XX Small", "XS": "Extra Small", "S": "Small", "M": "Medium", "L": "Large", "XL": "Extra Large", "XXL": "XX Large"}


def _sa_number(s):
    return float(s.replace(" ", ""))


def _classify_wenfam_product(prefix, descriptor):
    """Returns (category, subcategory, klass, size_label) or None if unsupported."""
    if prefix == "POTS":
        m = re.search(r"\b(?:CL\s+(\d)|(LOWEST CLASS))\s+(XS|S/M|L/M|S|M|L)\b", descriptor)
        if not m:
            raise ParseError(f"Could not read potato class/size from product description {descriptor!r}.")
        # "LOWEST CLASS": bags regraded down below Class 2 (Dapper).
        klass = f"Class {m.group(1)}" if m.group(1) else "Lowest class"
        size_code = m.group(3)
        pack = re.search(r"\bP[A-Z](\d{2,3})\b", descriptor)  # PC100: 10kg bags, PC070: 7kg
        return "potatoes", potato_size(POTATO_SIZE_MAP[size_code], potato_bag_kg(pack.group(1) if pack else None)), klass, size_code
    if prefix == "BNUT":
        m = re.search(r"PC(\d{3})", descriptor)
        if not m or m.group(1) not in BUTTERNUT_PACK_MAP:
            raise ParseError(f"Unknown butternut pack code in {descriptor!r} — add it to BUTTERNUT_PACK_MAP.")
        return "butternut", BUTTERNUT_PACK_MAP[m.group(1)], None, BUTTERNUT_PACK_MAP[m.group(1)]
    if prefix in ("PEPY", "PEPR", "PEPG"):
        colour = {"PEPY": "Yellow", "PEPR": "Red", "PEPG": "Green"}[prefix]
        m = re.search(r"\bCL\s+\d+\s+([LM])\b", descriptor)
        size_code = m.group(1) if m else "?"
        weight = RSA_PEPPER_SIZE_MAP.get(size_code)  # L -> 5kg, M -> 4kg
        return "peppers", colour, weight, weight or size_code
    if prefix in ("PKS", "MELW"):
        # Pumpkins ("PKS DC EA040 M") and watermelons ("MELW EA060 M"), sold
        # each: the subcategory is the size letter at the end.
        category = "pumpkin" if prefix == "PKS" else "watermelon"
        m = re.search(r"\b(XXS|XXL|XS|XL|S|M|L)\s*$", descriptor.strip())
        size = MELON_SIZE_MAP[m.group(1)] if m else descriptor.split(None, 1)[1] if " " in descriptor else "Size unknown"
        class_m = re.search(r"\bCL\s+(\d)\b", descriptor)
        return category, size, f"Class {class_m.group(1)}" if class_m else None, size
    return None  # unsupported produce -- not a sales category the app tracks


def _wenfam_counts(row_m):
    """The row's descriptor and its four counts (sent, previously paid,
    discards, pay now). Thousands are printed with a space, so "BNUT PC070
    4 350 861 0 3 489" can be read more than one way: the reading where sent
    = previously paid + discards + pay now + unsold, and pay now x price is
    the gross, is the right one. Falls back to the regex's own reading."""
    tokens = " ".join(row_m.group(i) for i in range(2, 7)).split()
    price, gross, unsold = _sa_number(row_m.group(7)), _sa_number(row_m.group(8)), _sa_number(row_m.group(9))

    def splits(rest, n):
        # rest (tokens) as n numbers, each "d{1,3}" followed by any "ddd" groups.
        if n == 0:
            if not rest:
                yield []
            return
        for end in range(1, len(rest) + 1):
            head = rest[:end]
            if not re.fullmatch(r"\d+", head[0]) or not all(re.fullmatch(r"\d{3}", t) for t in head[1:]):
                break
            if len(head) > 1 and len(head[0]) > 3:
                break
            for tail in splits(rest[end:], n - 1):
                yield [int("".join(head))] + tail

    def priced(pay_now):
        return abs(pay_now * price - gross) <= pay_now * price * 0.01 + 0.05

    # Best: the counts add up and pay now x price is the gross. Else (bags
    # regraded from another line: sent 0, pay now 638) just the price.
    for counts_add_up in (True, False):
        for k in range(1, len(tokens)):
            if not all(re.fullmatch(r"\d+", t) for t in tokens[k:]):
                continue
            for sent, prev, discards, pay_now in splits(tokens[k:], 4):
                if priced(pay_now) and (not counts_add_up or sent == prev + discards + pay_now + unsold):
                    return " ".join(tokens[:k]), pay_now
    return row_m.group(2), int(_sa_number(row_m.group(6)))


def wenfam_agent(text):
    """The Wenpro-family agent a page names (any capitals), or None."""
    upper = text.upper()
    return next((name for marker, name in WENFAM_AGENT_MARKERS if marker in upper), None)


def parse_wenfam_page(text):
    agent = wenfam_agent(text)
    if agent is None:
        return None

    report_number_m = re.search(r"(?:Verkope nr|Account Sale no):\s*(\d+)", text)
    date_m = re.search(r"\b(?:Datum|Date):\s*(\d{4})/(\d{2})/(\d{2})", text)
    deductions_m = re.search(
        r"(?:Totale Aftrekkings \(BTW Uitgesluit\)|Total Deductions \(Excluding VAT\))\s+("
        + NUM_DEC + r")\s+(" + NUM_DEC + r")",
        text,
    )
    # Negative when only costs were charged (everything destroyed, nothing sold).
    nett_m = re.search(r"(?:Netto Bedrag|Nett Amount)\s+(-?" + NUM_DEC + r")", text)
    if not (report_number_m and date_m and deductions_m and nett_m):
        return None  # not a full invoice on this page (e.g. a continuation page) — nothing to import

    detail = {}  # (category, subcategory, class, size_label) -> {"sold": units, "value": rand}
    skipped_unsupported = []
    row_gross_sum = 0.0
    for row_m in WENFAM_ROW_RE.finditer(text):
        grn = row_m.group(1)
        # groups: 1=grn 2=descriptor 3=Lewer 4=ReedsBetaal 5=Verniet 6=BetaalNou 7=PrysPer 8=Bruto 9=AantalVrd
        descriptor, pay_now = _wenfam_counts(row_m)
        bruto = row_m.group(8)
        prefix_m = re.match(r"([A-Z]{3,4})\b", descriptor)
        if not prefix_m:
            continue
        prefix = prefix_m.group(1)
        classified = _classify_wenfam_product(prefix, descriptor)
        bruto_val = _sa_number(bruto)
        row_gross_sum += bruto_val
        if classified is None:
            skipped_unsupported.append((grn, descriptor, bruto_val))
            continue
        category, subcategory, klass, size_label = classified
        sold = pay_now  # "Betaal nou" / "Pay now" = units settled this invoice

        key = (category, subcategory, klass, size_label)
        entry = detail.setdefault(key, {"sold": 0, "value": 0.0})
        entry["sold"] += sold
        entry["value"] += bruto_val

    totaal_m = WENFAM_TOTAAL_RE.search(text)
    if totaal_m:
        printed_total = _sa_number(totaal_m.group(6))
        if abs(printed_total - row_gross_sum) > 0.05:
            raise ParseError(
                f"Parsed line items sum to R{row_gross_sum:.2f} but the invoice's printed total is "
                f"R{printed_total:.2f} — row parsing likely missed something; not importing this report."
            )

    if not detail:
        if skipped_unsupported:
            names = ", ".join(sorted({d.split()[0] for _, d, _ in skipped_unsupported}))
            raise ParseError(f"Report {report_number_m.group(1)}: only unsupported produce found ({names}). Skipping.")
        raise ParseError(f"Report {report_number_m.group(1)}: found no product lines.")

    report_date = f"{date_m.group(1)}-{date_m.group(2)}-{date_m.group(3)}"
    commission_before_vat, vat = _sa_number(deductions_m.group(1)), _sa_number(deductions_m.group(2))
    nett = nett_m.group(1)
    nett_amount = -_sa_number(nett[1:]) if nett.startswith("-") else _sa_number(nett)
    gross_total = sum(d["value"] for d in detail.values())

    return _reports_by_category(
        agent=agent,
        report_number=report_number_m.group(1),
        report_date=report_date,
        gross_total=round(gross_total, 2),
        commission_before_vat=round(commission_before_vat, 2),
        vat=round(vat, 2),
        nett_amount=round(nett_amount, 2),
        detail=detail,
        unit_name="units",
        deductions=wenfam_deductions(text, commission_before_vat, vat),
    )


WENFAM_ACCOUNT_SALE_RE = re.compile(r"(?:Verkope nr|Account Sale no):")


def parse_wenfam(pages):
    reports = []
    errors = []
    for page_text in pages:
        try:
            page_reports = parse_wenfam_page(page_text)
        except ParseError as e:
            print(f"  (skipping one invoice on this PDF: {e})", file=sys.stderr)
            errors.append(str(e))
            continue
        if page_reports is not None:
            reports.extend(page_reports)
    if not reports:
        if not any(WENFAM_ACCOUNT_SALE_RE.search(p) for p in pages):
            # The agent's other documents (daily lists, detail and summary
            # pages) -- not an account sale.
            raise AgentDocument("Don't recognise this layout (a market agent's document, but not an account sale) -- skipped.")
        if errors and all("only unsupported produce" in e for e in errors):
            raise NotTracked(f"Only produce the app doesn't track: {errors[0].split(': ', 1)[-1]}")
    return reports


# ---------------------------------------------------------------------------
# Peppadew International (the buyer): a grading report per load
# ---------------------------------------------------------------------------

# Nanini's supplier numbers at Peppadew: one per colour (Piquante red, Remba yellow).
PEPPADEW_SUPPLIERS = {"30ZZ608": "Red", "30ZZ718": "Yellow"}
# Both ways Peppadew writes numbers: "5 116,96" and "2,691.44" (or "1293.2").
PEP_NUM = r"\d+(?:[ \u00a0,]\d{3})*(?:[.,]\d+)?"


def _pep_number(s):
    s = re.sub(r"[ \u00a0]", "", s)
    # With a point, commas are thousands ("2,691.44"); without, the comma is the decimal ("5116,96").
    return float(s.replace(",", "") if "." in s else s.replace(",", "."))


# A reason fruit was rejected, at the start of its line: "Calyx removed 33,8 g 1,62% 106,21kg".
PEPPADEW_REJECT_RE = re.compile(r"^(?!Class |Total )([A-Za-z][A-Za-z /()]*?) [\d ,.]+? ?g [\d,.]+% (" + PEP_NUM + r") ?kg", re.MULTILINE)


# 2021's grading reports: "Under Ripe 20.6 1.05 11.61" -- g, % and kg, without units.
PEPPADEW_2021_REJECT_RE = re.compile(r"^(?!Total)([A-Za-z][A-Za-z /]*?) ([\d.]+) ([\d.]+) ([\d.]+)(?: |$)", re.MULTILINE)
PEPPADEW_2021_GRADES = ["Extra Choice", "Choice", "Standard"]


def parse_peppadew_grading_2021(text):
    """A load graded at Peppadew in the 2021 layout ("Grading No.: 36315"):
    its receiving number as on the payment advice, the kg per grade (Extra
    Choice, Choice, Standard -- before Class 1-4), one amount for what was
    accepted, and the kg rejected per reason."""
    rec_m = re.search(r"Receiving No\.:\s*(\d+)", text)
    date_m = re.search(r"Date Received:\s*(\d{2})-(\d{2})-(\d{4})", text)
    amount_m = re.search(r"Accepted Amount\s*R\s*(\d[\d ]*\.\d{2})", text)
    if not (rec_m and date_m and amount_m):
        raise ParseError("Could not find the receiving number / date / accepted amount in this 2021 Peppadew grading report.")
    supplier_m = re.search(r"Supplier:\s*(\S+)", text)
    fruit_m = re.search(r"Fruit:\s*(.+?)\s+Delivery Note", text)
    colour = PEPPADEW_SUPPLIERS.get(supplier_m.group(1) if supplier_m else "")
    if colour is None:
        fruit = (fruit_m.group(1) if fruit_m else "").lower()
        colour = "Yellow" if ("remba" in fruit or "yellow" in fruit) else "Red" if ("piquante" in fruit or "red" in fruit) else None
    if colour is None:
        raise ParseError(f"Unknown Peppadew supplier number {supplier_m.group(1) if supplier_m else '?'} -- add it to PEPPADEW_SUPPLIERS.")
    amount = float(amount_m.group(1).replace(" ", ""))
    kg = {}
    for grade in PEPPADEW_2021_GRADES:
        # "Choice Grade", not the "Choice Grade" in "Extra Choice Grade".
        m = re.search(r"(?<![A-Za-z])(?<!Extra )" + grade + r" Grade ([\d.]+) ([\d.]+) ([\d.]+)", text)
        if m and float(m.group(3)):
            kg[grade] = float(m.group(3))
    accepted_m = re.search(r"Total: Accepted Fruit ([\d.]+) ([\d.]+) ([\d.]+)", text)
    if not kg or (accepted_m and abs(sum(kg.values()) - float(accepted_m.group(3))) > 1):
        raise ParseError(f"Grading report {rec_m.group(1)}: the grades' kg don't add up to the accepted fruit.")
    # One amount for the load: a grade on its own gets it all; more than one
    # share it by their kg (the report doesn't price each grade).
    accepted = sum(kg.values())
    detail = {}
    left = amount
    for i, (grade, k) in enumerate(kg.items()):
        value = round(amount * k / accepted, 2) if i < len(kg) - 1 else round(left, 2)
        left -= value
        label = grade if len(kg) == 1 else f"{grade} (value shared by kg)"
        detail[("peppadew", colour, grade, label)] = {"sold": k, "value": value}
    rejected_m = re.search(r"Total: Rejected Fruit ([\d.]+) ([\d.]+) ([\d.]+)", text)
    rejected = float(rejected_m.group(3)) if rejected_m else 0.0
    if rejected:
        reasons = {}
        for name, _g, _pct, k in PEPPADEW_2021_REJECT_RE.findall(text):
            if "Grade" not in name and float(k):
                reasons[name.strip()] = reasons.get(name.strip(), 0.0) + float(k)
        if reasons and abs(sum(reasons.values()) - rejected) <= max(1.0, rejected * 0.01):
            for name, k in reasons.items():
                detail[("peppadew", colour, "Rejected", name)] = {"sold": k, "value": 0.0}
        else:
            detail[("peppadew", colour, "Rejected", "Rejected")] = {"sold": rejected, "value": 0.0}
    return [_build_report(
        category="peppadew",
        agent="Peppadew",
        report_number=rec_m.group(1),
        report_date=f"{date_m.group(3)}-{date_m.group(2)}-{date_m.group(1)}",
        gross_total=round(amount, 2),
        commission_before_vat=0.0,
        vat=0.0,
        vat_on_sales=None,
        nett_amount=round(amount, 2),
        detail=detail,
        unit_name="kg",
    )]


def parse_peppadew_grading(text):
    """A load graded at Peppadew: kg and value per class (and the kg
    rejected), as a report under Peppadew -- red or yellow by the supplier number."""
    if re.search(r"Grading No\.:", text) and re.search(r"Receiving No\.:", text):
        return parse_peppadew_grading_2021(text)
    rec_m = re.search(r"RECEIVING NUMBER:\s*(GRV-\d+)", text)
    date_m = re.search(r"Date Received:\s*(?:(\d{4})/(\d{2})/(\d{2})|(\d{2})/(\d{2})/(\d{4}))", text)
    total_m = re.search(r"Total Value\s*R\s*(" + PEP_NUM + r")", text)
    if not (rec_m and date_m and total_m):
        raise ParseError("Could not find the receiving number / date / total value in this Peppadew grading report.")
    supplier_m = re.search(r"Supplier Number:\s*(\S+)", text)
    fruit_m = re.search(r"Fruit:\s*(.+?)\s+Number of Bins", text)
    colour = PEPPADEW_SUPPLIERS.get(supplier_m.group(1) if supplier_m else "")
    if colour is None:
        # Remba = the yellow Peppadews, Piquante the red.
        fruit = (fruit_m.group(1) if fruit_m else "").lower()
        colour = "Yellow" if ("remba" in fruit or "yellow" in fruit) else "Red" if "piquante" in fruit else None
    if colour is None:
        raise ParseError(f"Unknown Peppadew supplier number {supplier_m.group(1) if supplier_m else '?'} -- add it to PEPPADEW_SUPPLIERS.")
    kg = {c: _pep_number(k) for c, k in re.findall(r"Class (\d) [\d ,.]+? ?g [\d,.]+% (" + PEP_NUM + r") ?kg", text)}
    value = {c: _pep_number(v) for c, v in re.findall(r"Class (\d) R\s*(" + PEP_NUM + r")", text)}
    total = _pep_number(total_m.group(1))
    if abs(sum(value.values()) - total) > 0.05:
        raise ParseError(f"The classes add up to R{sum(value.values()):,.2f} but the total value is R{total:,.2f}.")
    detail = {}
    for c in sorted(set(kg) | set(value)):
        if kg.get(c, 0) or value.get(c, 0):
            detail[("peppadew", colour, f"Class {c}", f"Class {c}")] = {"sold": kg.get(c, 0.0), "value": value.get(c, 0.0)}
    rejected_m = re.search(r"Total Rejected Fruit [\d ,.]+? ?g [\d,.]+% (" + PEP_NUM + r") ?kg", text)
    rejected = _pep_number(rejected_m.group(1)) if rejected_m else 0.0
    if rejected:
        # Each reason it was rejected for ("Sun burn 40,2 g 1,93% 126,53kg"),
        # its kg on a line of its own -- when they add up to the total
        # rejected; else just the total.
        reasons = {}
        for name, k in PEPPADEW_REJECT_RE.findall(text):
            if _pep_number(k):
                reasons[name.strip()] = reasons.get(name.strip(), 0.0) + _pep_number(k)
        if reasons and abs(sum(reasons.values()) - rejected) <= max(1.0, rejected * 0.01):
            for name, k in reasons.items():
                detail[("peppadew", colour, "Rejected", name)] = {"sold": k, "value": 0.0}
        else:
            detail[("peppadew", colour, "Rejected", "Rejected")] = {"sold": rejected, "value": 0.0}
    if not detail:
        raise ParseError(f"Grading report {rec_m.group(1)}: no classes found.")
    return [_build_report(
        category="peppadew",
        agent="Peppadew",
        report_number=rec_m.group(1),
        report_date=(f"{date_m.group(1)}-{date_m.group(2)}-{date_m.group(3)}" if date_m.group(1)
                     else f"{date_m.group(6)}-{date_m.group(5)}-{date_m.group(4)}"),
        gross_total=round(total, 2),
        commission_before_vat=0.0,
        vat=0.0,
        vat_on_sales=None,
        nett_amount=round(total, 2),
        detail=detail,
        unit_name="kg",
    )]


# ---------------------------------------------------------------------------
# Universal Leaf South Africa (tobacco)
# ---------------------------------------------------------------------------

TOBACCO_BASE_GRADES = {f"F{i}" for i in range(1, 7)} | {f"S{i}" for i in range(1, 5)}
NUM_COMMA = r"[\d,]+\.\d{2}"


def _comma_number(s):
    return float(s.replace(",", ""))


# Universal Leaf's newer invoices write amounts the South African way --
# "18 261,04" (a space between thousands, a decimal comma), a price as
# "78,4" -- and some deduction amounts letter by letter ("- 2 4 0 , 0 0").
NUM_SPACED = r"-?(?:\d{1,3}(?: \d{3})+|\d+),\d{1,2}"  # kilos without the space too: "1141,40"


def _spaced_number(s):
    return float(s.replace(" ", "").replace(",", "."))


def parse_tobacco_ulsa(text):
    if "Universal Leaf South Africa" not in text and "ULSA" not in text:
        return None

    if re.search(r"Total:\s+\d{1,3}(?: \d{3})*,\d{2}\s", text):
        # "- 1 1 4 1 9 , 2 0" -> "-11419,20"
        text = re.sub(r"(-?) ?((?:\d ){1,9}), (\d) (\d)(?=\s)",
                      lambda m: m.group(1) + m.group(2).replace(" ", "") + "," + m.group(3) + m.group(4), text)
        NUM, num = NUM_SPACED, _spaced_number
    else:
        NUM, num = NUM_COMMA, _comma_number

    report_number_m = re.search(r"TAX INVOICE NO:\s*(\S+)", text)
    date_m = re.search(r"Date Of Sale:\s*(\d{1,2})/(\d{1,2})/(\d{4})", text)
    total_row_m = re.search(
        r"Total:\s+(" + NUM + r")\s+(\d+)\s+(" + NUM + r")\s+(" + NUM + r")\s+(" + NUM + r")",
        text,
    )
    deductions_m = re.search(
        r"Total Deductions:\s+(-?" + NUM + r")\s+(-?" + NUM + r")\s+(-?" + NUM + r")", text
    )
    nett_m = re.search(r"Total Net Payment\s+(" + NUM + r")", text)
    if not (report_number_m and date_m and total_row_m and deductions_m and nett_m):
        raise ParseError("Could not find report number / date / totals in this ULSA tobacco invoice.")

    report_date = f"{date_m.group(3)}-{int(date_m.group(1)):02d}-{int(date_m.group(2)):02d}"

    row_re = re.compile(
        r"^(" + NUM + r")\s+([A-Z0-9]+)\s+(\d+)\s+(" + NUM + r")\s+(" + NUM + r")\s+("
        + NUM + r")\s+(" + NUM + r")\s*$",
        re.MULTILINE,
    )
    detail = {}  # (category, base_grade, class, sub_grade) -> {"sold": kg, "value": rand}
    row_gross_sum = 0.0
    for m in row_re.finditer(text):
        kilos, grade, units, price, excl, vat_amt, total = m.groups()
        if grade == "Total":
            continue
        grade_m = re.match(r"^([FS]\d)([A-Z]?)$", grade)
        if not grade_m or grade_m.group(1) not in TOBACCO_BASE_GRADES:
            raise ParseError(
                f"Unknown tobacco grade {grade!r} — only F1-F6/S1-S4 (and their lettered sub-grades) are supported."
            )
        base_grade = grade_m.group(1)
        excl_val = num(excl)
        kg_val = num(kilos)
        row_gross_sum += excl_val

        key = ("tobacco", base_grade, None, grade)
        entry = detail.setdefault(key, {"sold": 0.0, "value": 0.0})
        entry["sold"] += kg_val
        entry["value"] += excl_val

    printed_total = num(total_row_m.group(3))
    if abs(printed_total - row_gross_sum) > 0.05:
        raise ParseError(
            f"Parsed tobacco grade lines sum to R{row_gross_sum:.2f} but the invoice total is R{printed_total:.2f}."
        )

    if not detail:
        raise ParseError("Found no tobacco grade lines in this invoice.")

    gross_total = num(total_row_m.group(3))
    vat_on_sales = num(total_row_m.group(4))
    vat = abs(num(deductions_m.group(2)))
    # All deductions, VAT off: from the total, so a levy without VAT that isn't
    # in the "Excluding" total (the Studiegroep's 7c a kg) is in too.
    commission_before_vat = round(abs(num(deductions_m.group(3))) - vat, 2)
    nett_amount = num(nett_m.group(1))

    # "Packing Material Universal Leaf South Africa (Pty) Ltd -236.80 -35.52 -272.32"
    # (charge, creditor, before VAT, VAT, total), between "Deductions" and its total.
    head = re.search(r"^Deductions\s*$", text, re.MULTILINE)
    rows = []
    if head:
        for m in re.finditer(r"^(.+?)\s+(-?" + NUM + r")\s+(-?" + NUM + r")\s+(-?" + NUM + r")\s*$",
                             text[head.end():deductions_m.start()], re.MULTILINE):
            label = re.sub(r"\s+Universal Leaf South Africa.*$", "", m.group(1)).strip()
            amount, row_vat = abs(num(m.group(2))), abs(num(m.group(3)))
            if amount < 0.005 and row_vat < 0.005:
                amount = abs(num(m.group(4)))  # "Studiegroep 40 975,20kg x 7c 0,00 0,00 -2 868,26": no VAT
            rows.append({"label": label, "amount": amount, "vat": row_vat})

    return [_build_report(
        category="tobacco",
        agent="Universal Leaf South Africa",
        report_number=report_number_m.group(1),
        report_date=report_date,
        gross_total=round(gross_total, 2),
        commission_before_vat=round(commission_before_vat, 2),
        vat=round(vat, 2),
        vat_on_sales=round(vat_on_sales, 2),
        nett_amount=round(nett_amount, 2),
        detail=detail,
        unit_name="kg",
        deductions=_deductions_if_they_add_up(rows, commission_before_vat, vat),
    )]


# ---------------------------------------------------------------------------
# Green Network Fresh Produce (Grow Green Network, Johannesburg): it buys the
# produce, and sends a supplier-invoice copy per load (Sage): the bags at a
# fixed price, less its commission (and the VAT on the commission).
# ---------------------------------------------------------------------------

GREEN_NETWORK_AGENT = "Grow Green Network"
# POTC1LM10 = potatoes, class 1, Large/Medium, 10kg bags.
GREEN_NETWORK_POTATO_RE = re.compile(r"^POTC(\d)(XS|SM|LM|XL|L|M|S)(\d+)$")
GREEN_NETWORK_SIZE_MAP = {"XS": "Baby", "S": "Small", "SM": "Small/Medium", "M": "Medium", "LM": "Large/Medium", "L": "Large", "XL": "Extra Large"}
GN_MONEY = r"-?\d{1,3}(?:,\d{3})*\.\d{2}"
# POTC1LM10 Potato Class 1 Large Med 10kg 1,760 50.00 0.00% 88,000.00
GREEN_NETWORK_LINE_RE = re.compile(r"^(\S+)\s+(.+?)\s+(\d{1,3}(?:,\d{3})*)\s+(\d+\.\d{2})\s+[\d.]+%\s+(" + GN_MONEY + r")\s*$", re.MULTILINE)


def _gn_money(s):
    return float(s.replace(",", ""))


def _gn_reference(text):
    """The invoice's "Your Reference" (our delivery note: "26107", its
    pallets "26107-PAL")."""
    # Under "Account Your Reference Tax Exempt Tax Reference Sales Code":
    # "NAN001 26107 N Exclusive".
    m = re.search(r"^\S+\s+(\S+)\s+[YN]\s+(?:Exclusive|Inclusive)\b", text, re.MULTILINE)
    return m.group(1) if m else None


def green_network_pallets(text):
    """Green Network's invoice for the pallets it paid for ("31 PALLET @ R65
    INCL"): (document no, yyyy-MM-dd, reference, deduction row -- minus:
    money back), or None when the page isn't one."""
    doc_m = re.search(r"Document No\s+(IN\d+)", text)
    date_m = re.search(r"\bDate\s+(\d{2})/(\d{2})/(\d{2})\b", text)
    excl_m = re.search(r"^Amount Excl Tax\s+(" + GN_MONEY + r")\s*$", text, re.MULTILINE)
    tax_m = re.search(r"^Tax\s+(" + GN_MONEY + r")\s*$", text, re.MULTILINE)
    lines = re.findall(r"^\S+\s+(.*PALLET.*?)\s+[\d.]+%\s+" + GN_MONEY + r"\s*$", text, re.MULTILINE | re.IGNORECASE)
    if not (doc_m and date_m and excl_m and lines):
        return None
    what = "; ".join(lines)
    return (doc_m.group(1), f"20{date_m.group(3)}-{date_m.group(2)}-{date_m.group(1)}", _gn_reference(text),
            {"label": f"Pallets paid for: {what} ({doc_m.group(1)})", "amount": -_gn_money(excl_m.group(1)),
             "vat": -_gn_money(tax_m.group(1)) if tax_m else 0.0, "kind": "pallets"})


def parse_green_network_page(text):
    """One Green Network supplier invoice (a page); None for its pallet invoice."""
    doc_m = re.search(r"Document No\s+(IN\d+)", text)
    date_m = re.search(r"\bDate\s+(\d{2})/(\d{2})/(\d{2})\b", text)
    # The invoice's total: the last "Total" (after "Sub Total").
    total_m = ([None] + list(re.finditer(r"(?<!Sub )\bTotal\s+(" + GN_MONEY + r")\s*$", text, re.MULTILINE)))[-1]
    tax_m = re.search(r"^Tax\s+(" + GN_MONEY + r")\s*$", text, re.MULTILINE)
    if not (doc_m and date_m and total_m):
        return None
    detail = {}
    gross = 0.0
    for m in GREEN_NETWORK_LINE_RE.finditer(text):
        code, descr, qty, value = m.group(1), m.group(2), int(m.group(3).replace(",", "")), _gn_money(m.group(5))
        pot = GREEN_NETWORK_POTATO_RE.match(code)
        if not pot:
            raise ParseError(f"Green Network {doc_m.group(1)}: unknown product {code} ({descr}) -- add it to the Green Network layout.")
        size = potato_size(GREEN_NETWORK_SIZE_MAP[pot.group(2)], potato_bag_kg(pot.group(3)))
        key = ("potatoes", size, f"Class {pot.group(1)}", size)
        entry = detail.setdefault(key, {"sold": 0, "value": 0.0})
        entry["sold"] += qty
        entry["value"] += value
        gross += value
    if not detail:
        if "PALLET" in text.upper():
            return None  # its invoice for the pallets: not a sale of produce
        raise ParseError(f"Green Network {doc_m.group(1)}: found no product lines.")
    commission_m = re.search(r"^\S+\s+(.*Commission.*?)\s+(?:[\d.]+%\s+)?(" + GN_MONEY + r")\s*$", text, re.MULTILINE)
    commission = -_gn_money(commission_m.group(2)) if commission_m else 0.0
    vat = -_gn_money(tax_m.group(1)) if tax_m else 0.0
    nett = _gn_money(total_m.group(1))
    if abs(gross - commission - vat - nett) > 0.05:
        raise ParseError(f"Green Network {doc_m.group(1)}: the lines (R{gross:,.2f}) less commission and VAT don't come to its total R{nett:,.2f}.")
    deductions = [{"label": commission_m.group(1).strip(), "amount": round(commission, 2), "vat": round(vat, 2)}] if commission_m else []
    return _reports_by_category(
        agent=GREEN_NETWORK_AGENT,
        report_number=doc_m.group(1),
        report_date=f"20{date_m.group(3)}-{date_m.group(2)}-{date_m.group(1)}",
        gross_total=round(gross, 2),
        commission_before_vat=round(commission, 2),
        vat=round(vat, 2),
        nett_amount=round(nett, 2),
        detail=detail,
        unit_name="bags",
        deductions=deductions,
        reference=_gn_reference(text),
    )


def parse_green_network(pages):
    """Its loads; the pallets it paid for (its pallet invoice, "26107-PAL")
    go with the load of the same delivery note ("26107") as a minus
    deduction."""
    reports, pallets = [], []
    for page in pages:
        found = parse_green_network_page(page)
        if found:
            reports.extend(found)
            continue
        p = green_network_pallets(page)
        if p:
            pallets.append(p)
    unmatched = []
    for doc_no, date, ref, row in pallets:
        load = ref[:-4] if ref and ref.upper().endswith("-PAL") else None
        report = next((r for r in reports if load and r.get("reference") == load), None)
        if report is None:
            unmatched.append((doc_no, date, row, load))
        else:
            report["deductions"].append(row)
    if not reports:
        raise PalletInvoice("Don't recognise this layout (Green Network's pallet invoice, not a sale) -- skipped.", unmatched)
    for doc_no, _, row, _ in unmatched:
        print(f"  (pallet invoice {doc_no} names no load in this PDF -- not added: {row['label']})", file=sys.stderr)
    return reports


# ---------------------------------------------------------------------------
# Shared report-building / DB helpers
# ---------------------------------------------------------------------------

def _build_report(category, agent, report_number, report_date, gross_total, commission_before_vat,
                   vat, vat_on_sales, nett_amount, detail, unit_name, deductions=(), reference=None):
    """`detail` maps (category, subcategory, class, size_label) -> {"sold": qty, "value": rand}.

    One line item is saved per key (not merged by subcategory alone), so the
    finer size/grade breakdown is visible in the app, not just in this
    script's console output. `size_label` is folded into the description
    when it says something beyond the subcategory itself (e.g. a pepper
    colour's box size, or a tobacco base grade's sub-grade) — for
    potatoes/butternut, where the subcategory already *is* the size, it's
    just the quantity/avg price.
    """
    line_items = []
    # A class can be None next to "5kg" (a pepper line without its box size):
    # sort it as "".
    for (cat, subcat, klass, size_label), info in sorted(detail.items(), key=lambda kv: tuple(x or "" for x in kv[0])):
        sold, value = info["sold"], info["value"]
        avg = value / sold if sold else 0.0
        qty_str = f"{sold:,.2f}" if unit_name == "kg" else f"{int(sold):,}"
        prefix = f"{size_label}: " if size_label and size_label not in (subcat, klass) else ""
        description = f"{prefix}{qty_str} {unit_name} @ R{avg:.2f}/{unit_name}"
        line_items.append({
            "category": cat,
            "subcategory": subcat,
            "class": klass,
            "gross_amount": round(value, 2),
            # Boxes / bags / kg: the Sales summary counts these per subcategory.
            "qty": round(sold, 2) if unit_name == "kg" else int(sold),
            "description": description,
        })

    return {
        "category": category,
        "agent": agent,
        "report_number": report_number,
        "report_date": report_date,
        "gross_total": gross_total,
        "commission_before_vat": commission_before_vat,
        "vat": vat,
        "vat_on_sales": vat_on_sales,
        "nett_amount": nett_amount,
        "line_items": line_items,
        # Each deduction line (label, amount before VAT, VAT); minus with
        # kind "pallets" for pallets the buyer paid for. [] when unknown.
        "deductions": [dict(d) for d in deductions],
        # Green Network's "Your Reference" (our delivery note), to match its pallet invoice.
        "reference": reference,
    }


def _reports_by_category(agent, report_number, report_date, gross_total, commission_before_vat, vat, nett_amount,
                         detail, unit_name, deductions=(), reference=None):
    """One report per crop. An account sale with two crops on it (peppers
    and butternuts) becomes a report for each, numbered "303984 (peppers)",
    its commission, VAT and nett shared by each crop's gross (the last takes
    the cents left, so the reports add up to the account sale)."""
    categories = sorted({k[0] for k in detail})
    if isinstance(unit_name, dict):
        names = unit_name
        unit_name = None
    else:
        names = {}
    if len(categories) == 1:
        unit_name = unit_name or names.get(categories[0], "boxes")
        return [_build_report(
            category=categories[0], agent=agent, report_number=report_number, report_date=report_date,
            gross_total=gross_total, commission_before_vat=commission_before_vat, vat=vat, vat_on_sales=None,
            nett_amount=nett_amount, detail=detail, unit_name=unit_name, deductions=deductions, reference=reference,
        )]
    total = sum(d["value"] for d in detail.values())
    out = []
    left = {"gross": gross_total, "commission": commission_before_vat, "vat": vat, "nett": nett_amount}
    # Each deduction line shared the same way (the last crop takes the cents left).
    ded_left = [dict(d) for d in deductions]
    for i, cat in enumerate(categories):
        part = {k: v for k, v in detail.items() if k[0] == cat}
        share = sum(d["value"] for d in part.values()) / total if total else 0
        last = i == len(categories) - 1
        amounts = {}
        for name, whole in (("gross", gross_total), ("commission", commission_before_vat), ("vat", vat), ("nett", nett_amount)):
            amounts[name] = round(left[name], 2) if last else round(whole * share, 2)
            left[name] -= amounts[name]
        part_deductions = []
        for d, rest in zip(deductions, ded_left):
            row = dict(d)
            for k in ("amount", "vat"):
                row[k] = round(rest[k], 2) if last else round(d[k] * share, 2)
                rest[k] -= row[k]
            part_deductions.append(row)
        out.append(_build_report(
            category=cat, agent=agent, report_number=f"{report_number} ({cat})", report_date=report_date,
            gross_total=amounts["gross"], commission_before_vat=amounts["commission"], vat=amounts["vat"],
            vat_on_sales=None, nett_amount=amounts["nett"], detail=part, unit_name=unit_name or names.get(cat, "boxes"),
            deductions=part_deductions, reference=reference,
        ))
    return out


def detect_and_parse(pages):
    joined = "\n".join(pages)
    if "PEPPADEW" in joined.upper():
        if "GRADING REPORT" in joined:
            return parse_peppadew_grading(joined)
        if "FARMER PAYMENT ADVICE" in joined:
            # Peppadew's payment advice: kept (import_market_payments.py reads it).
            raise AgentDocument("Don't recognise this layout (Peppadew's payment advice, not a grading report) -- skipped.")
    if "RSA MARKAGENTE" in joined or "INTERACTION MARKET SERVICES" in joined:
        return [r for sale in split_account_sales(joined) for r in parse_rsa(sale)]
    # Farmers Trust (BT1), Botha Roodt (Freshmark): RSA's layout without
    # RSA's name -- told apart by the agent's VAT number.
    if "ACCOUNT SALES NO" in joined and technofresh_agent(joined):
        agent = technofresh_agent(joined)
        return [r for sale in split_account_sales(joined) for r in parse_rsa(sale, agent=agent)]
    if "DAILY SALES EMAIL REPORT" in joined.upper():
        # Freshmark's daily sales report (Botha Roodt's "..._STOCK_EMAIL.pdf"):
        # what sold that day at what price, before the agent's deductions --
        # kept with the account sales, but not one.
        raise AgentDocument("Don't recognise this layout (a daily sales report, not an account sale) -- skipped.")
    if wenfam_agent(joined):
        reports = parse_wenfam(pages)
        if not reports:
            raise ParseError("Recognised this as a Wenpro-family invoice but couldn't extract any usable report.")
        return reports
    # Its copy says "Supp. Inv" or, since November 2026, "Supplier Invoice".
    if "GREEN NETWORK FRESH PRODUCE" in joined.upper() and ("SUPP. INV" in joined.upper() or "SUPPLIER INVOICE" in joined.upper()):
        return parse_green_network(pages)
    # The tobacco invoice has its "Date Of Sale" (a SARS report can name
    # Universal Leaf, and "ULSA" turns up inside other words).
    if ("Universal Leaf South Africa" in joined or re.search(r"\bULSA\b", joined)) and "Date Of Sale" in joined:
        return parse_tobacco_ulsa(joined)
    if re.search(r"Your Ref#\s*ULSA\d+", joined) and "Grower No" in joined:
        # Universal Leaf's tax invoice for its packing ("... - Pg 2.pdf"): the
        # same charges are deductions on its tobacco invoice -- not a sale.
        raise AgentDocument("Don't recognise this layout (Universal Leaf's tax invoice for packing, already on its tobacco invoice) -- skipped.")
    if "PAYMENT SUMMARY FOR PAYMENT DATED" in joined:
        # Freshmark's payment summary (e.g. Botha Roodt's 92220_20261125_176_.pdf):
        # kept with the account sales; import_market_payments.py reads it.
        raise AgentDocument("Don't recognise this layout (a payment summary, not an account sale) -- skipped.")
    raise ParseError("Don't recognise this layout (not a known market-agent account sale) -- skipped.")


def report_exists(report_number):
    import requests

    resp = requests.get(
        f"{SUPABASE_URL}/rest/v1/sales_reports",
        params={"report_number": f"eq.{report_number}", "select": "id"},
        headers=_auth_headers(),
        timeout=30,
    )
    resp.raise_for_status()
    return len(resp.json()) > 0


def delete_report(report_number):
    """Deletes a report and its line items by report_number. Returns True if something was deleted."""
    import requests

    headers = _auth_headers()
    resp = requests.get(
        f"{SUPABASE_URL}/rest/v1/sales_reports",
        params={"report_number": f"eq.{report_number}", "select": "id"},
        headers=headers,
        timeout=30,
    )
    resp.raise_for_status()
    rows = resp.json()
    if not rows:
        return False
    report_id = rows[0]["id"]

    resp = requests.delete(
        f"{SUPABASE_URL}/rest/v1/sales_line_items", params={"report_id": f"eq.{report_id}"}, headers=headers, timeout=30
    )
    resp.raise_for_status()
    resp = requests.delete(
        f"{SUPABASE_URL}/rest/v1/sales_reports", params={"id": f"eq.{report_id}"}, headers=headers, timeout=30
    )
    resp.raise_for_status()
    return True


def add_missing_counts(report):
    """A report already in the database whose line items have no box/bag/kg
    count (saved without qty, e.g. "PEPR BX050 CL 1 L"): its line items are
    replaced by this parse's, which carry the counts -- only when both add up
    to the same rand, so nothing else about the report changes. Likewise a
    Peppadew load saved with its rejected fruit as one line: now one line per
    reason. Returns the
    number of lines saved, or 0 when there was nothing to fill in."""
    import requests

    headers = _auth_headers()
    resp = requests.get(
        f"{SUPABASE_URL}/rest/v1/sales_reports",
        params={"report_number": f"eq.{report['report_number']}", "select": "id"},
        headers=headers,
        timeout=30,
    )
    resp.raise_for_status()
    rows = resp.json()
    if not rows:
        return 0
    report_id = rows[0]["id"]
    resp = requests.get(
        f"{SUPABASE_URL}/rest/v1/sales_line_items",
        params={"report_id": f"eq.{report_id}", "select": "id,qty,class,subcategory,description,gross_amount"},
        headers=headers,
        timeout=30,
    )
    resp.raise_for_status()
    saved = resp.json()
    count_in_text = re.compile(r"[0-9][0-9,]*(?:\.[0-9]+)? (?:boxes|bags|kg|units) @")
    counted = all(li["qty"] is not None or count_in_text.search(li["description"] or "") for li in saved)
    # Counts read wrongly before (a space in "3 489" read as two numbers): the
    # lines' rand agree, their counts don't -- now the right ones.
    def counts(lines):
        return sorted((round(float(li["gross_amount"] or 0), 2), float(li["qty"] or 0)) for li in lines)
    miscounted = all(li["qty"] is not None for li in saved) and counts(saved) != counts(report["line_items"]) and \
        sorted(round(float(li["gross_amount"] or 0), 2) for li in saved) == sorted(round(li["gross_amount"], 2) for li in report["line_items"])
    # A Peppadew load saved with its rejected fruit as one total: now each reason.
    reasons_missing = (any(li["class"] == "Rejected" and re.match(r"\d", li["description"] or "") for li in saved)
                       and any(li["class"] == "Rejected" and not re.match(r"\d", li["description"]) for li in report["line_items"]))
    # Potatoes saved as plain "Medium": now "Medium 7kg" / "Medium 10kg" (the bag).
    medium_unsplit = (any(li.get("subcategory") == "Medium" for li in saved)
                      and any((li.get("subcategory") or "").startswith("Medium ") for li in report["line_items"]))
    if not saved or (counted and not reasons_missing and not miscounted and not medium_unsplit):
        return 0
    saved_gross = sum(float(li["gross_amount"] or 0) for li in saved)
    parsed_gross = sum(li["gross_amount"] for li in report["line_items"])
    if abs(saved_gross - parsed_gross) > 0.05:
        print(f"  Its lines have no box count, but they add up to R{saved_gross:,.2f} and this PDF to "
              f"R{parsed_gross:,.2f} -- left as is.")
        return 0

    resp = requests.post(
        f"{SUPABASE_URL}/rest/v1/sales_line_items",
        json=[{**li, "report_id": report_id} for li in report["line_items"]],
        headers={**headers, "Content-Type": "application/json"},
        timeout=30,
    )
    resp.raise_for_status()
    old_ids = ",".join(str(li["id"]) for li in saved)
    resp = requests.delete(
        f"{SUPABASE_URL}/rest/v1/sales_line_items", params={"id": f"in.({old_ids})"}, headers=headers, timeout=30
    )
    resp.raise_for_status()
    return len(report["line_items"])


_DEDUCTIONS_MISSING_SAID = []


def _deductions_table_missing(resp):
    """True (said once) when Supabase has no sales_deductions table yet."""
    if resp.status_code == 404 or (resp.status_code >= 400 and "sales_deductions" in resp.text):
        if not _DEDUCTIONS_MISSING_SAID:
            print("  NOTE: the deduction lines weren't saved -- run nanini_app/docs/sql/sales_deductions.sql in the "
                  "Supabase SQL editor first, then run this again with --rescan.")
            _DEDUCTIONS_MISSING_SAID.append(True)
        return True
    return False


def save_deductions(report_id, rows, start=1):
    """Saves deduction rows for a report. Returns how many were saved (0 when
    the table isn't there yet)."""
    import requests

    if not rows:
        return 0
    body = [{"report_id": report_id, "ord": start + i, "label": r["label"], "amount": r["amount"], "vat": r["vat"],
             "kind": r.get("kind")} for i, r in enumerate(rows)]
    resp = requests.post(f"{SUPABASE_URL}/rest/v1/sales_deductions", json=body,
                         headers={**_auth_headers(), "Content-Type": "application/json"}, timeout=30)
    if _deductions_table_missing(resp):
        return 0
    resp.raise_for_status()
    return len(body)


def _saved_deductions(report_id):
    """The deduction rows saved for a report, or None when the table isn't there yet."""
    import requests

    resp = requests.get(f"{SUPABASE_URL}/rest/v1/sales_deductions", headers=_auth_headers(), timeout=30,
                        params={"report_id": f"eq.{report_id}", "select": "label,amount,vat,kind,ord"})
    if _deductions_table_missing(resp):
        return None
    resp.raise_for_status()
    return resp.json()


def add_missing_deductions(report):
    """For a report already in Sales: saves the deduction lines read off its
    PDF when it has none yet (they must come to its saved commission and VAT),
    and pallets paid for that aren't on it yet. Returns how many were saved."""
    import requests

    rows = report.get("deductions") or []
    if not rows:
        return 0
    resp = requests.get(f"{SUPABASE_URL}/rest/v1/sales_reports", headers=_auth_headers(), timeout=30,
                        params={"report_number": f"eq.{report['report_number']}", "select": "id,commission_before_vat,vat"})
    resp.raise_for_status()
    found = resp.json()
    if not found:
        return 0
    saved_report = found[0]
    saved = _saved_deductions(saved_report["id"])
    if saved is None:
        return 0
    if not saved:
        costs = [r for r in rows if r.get("kind") != "pallets"]
        if costs and (abs(sum(r["amount"] for r in costs) - float(saved_report["commission_before_vat"] or 0)) > 0.05
                      or abs(sum(r["vat"] for r in costs) - float(saved_report["vat"] or 0)) > 0.05):
            print(f"  Its deduction lines don't come to the commission and VAT saved in Sales -- not added.")
            rows = [r for r in rows if r.get("kind") == "pallets"]
        return save_deductions(saved_report["id"], rows)
    labels = {d["label"] for d in saved}
    new = [r for r in rows if r.get("kind") == "pallets" and r["label"] not in labels]
    return save_deductions(saved_report["id"], new, start=max(int(d["ord"] or 0) for d in saved) + 1)


def add_pallet_invoice(doc_no, date, row, load=None):
    """Green Network's pallet invoice on its own: added to its load -- the
    load with its delivery note ([load]: "261122-1" for "261122-1-PAL"),
    else the invoice just before it (IN160835 for IN160836), the same day.
    Returns "added", "there" (already on it) or None (its load isn't in Sales)."""
    import requests

    found = []
    if load:
        resp = requests.get(f"{SUPABASE_URL}/rest/v1/sales_reports", headers=_auth_headers(), timeout=30,
                            params={"delivery_note": f"eq.{load}", "agent": f"eq.{GREEN_NETWORK_AGENT}",
                                    "report_date": f"lte.{date}", "order": "report_date.desc", "limit": "1", "select": "id"})
        found = resp.json() if resp.status_code < 400 else []  # no delivery_note column yet: by number below
    digits = re.sub(r"\D", "", doc_no)
    if not digits:
        return None
    load_no = doc_no[: len(doc_no) - len(digits)] + str(int(digits) - 1).zfill(len(digits))
    if not found:
        resp = requests.get(f"{SUPABASE_URL}/rest/v1/sales_reports", headers=_auth_headers(), timeout=30,
                            params={"report_number": f"eq.{load_no}", "agent": f"eq.{GREEN_NETWORK_AGENT}",
                                    "report_date": f"eq.{date}", "select": "id"})
        resp.raise_for_status()
        found = resp.json()
    if not found:
        # A Boland load: Green Network's invoice became the transport line on Boland's account sale.
        resp = requests.get(f"{SUPABASE_URL}/rest/v1/sales_deductions", headers=_auth_headers(), timeout=30,
                            params={"label": f"like.*({load_no})*", "select": "report_id"})
        found = [{"id": r["report_id"]} for r in resp.json()] if resp.status_code < 400 else []
    if not found:
        return None
    saved = _saved_deductions(found[0]["id"])
    if saved is None:
        return None
    if any(d["label"] == row["label"] for d in saved):
        return "there"
    save_deductions(found[0]["id"], [row], start=max([int(d["ord"] or 0) for d in saved] or [0]) + 1)
    return "added"


def is_green_network_invoice(report_number):
    """Green Network's own invoice (IN160835), not an agent's account sale."""
    return str(report_number).upper().startswith("IN")


def transport_row(boland_nett, gn_nett, gn_number):
    """The transport to Cape Town Green Network keeps back on a Boland load:
    Boland's nett less what Green Network's invoice pays. None when nothing."""
    amount = round(float(boland_nett) - float(gn_nett), 2)
    if amount <= 0:
        return None
    return {"label": f"Transport to Cape Town (Green Network {gn_number})", "amount": amount, "vat": 0.0, "kind": None}


def boland_with_green_network_invoice(report, gn_number, gn_nett, gn_deductions):
    """Boland's account sale ([report], the sale) with Green Network's invoice
    for the same load: the transport goes on as a deduction, Green Network's
    pallet invoices with it, and the nett becomes what Green Network pays."""
    out = dict(report)
    out["deductions"] = [dict(d) for d in report.get("deductions") or []]
    labels = {d["label"] for d in out["deductions"]}
    t = transport_row(report["nett_amount"], gn_nett, gn_number)
    if t and t["label"] not in labels:
        out["deductions"].append(t)
    for d in gn_deductions:
        if d.get("kind") == "pallets" and d["label"] not in labels:
            out["deductions"].append({"label": d["label"], "amount": float(d["amount"]), "vat": float(d.get("vat") or 0), "kind": "pallets"})
    out["nett_amount"] = round(float(gn_nett), 2)
    return out


def green_network_twin(report):
    """The other document of a Boland load already in Sales -- Boland's
    account sale or Green Network's invoice with the same delivery note --
    as {id, report_number, nett_amount}, or None."""
    import requests

    if report.get("agent") != GREEN_NETWORK_AGENT or not report.get("reference"):
        return None
    resp = requests.get(f"{SUPABASE_URL}/rest/v1/sales_reports", headers=_auth_headers(), timeout=30,
                        params={"agent": f"eq.{GREEN_NETWORK_AGENT}", "delivery_note": f"eq.{report['reference']}",
                                "report_number": f"neq.{report['report_number']}", "select": "id,report_number,nett_amount"})
    if resp.status_code >= 400 and "delivery_note" in resp.text:
        print("  NOTE: run nanini_app/docs/sql/sales_reports_delivery_note.sql in Supabase "
              "(Boland's account sales and Green Network's invoices aren't matched without it).")
        return None
    resp.raise_for_status()
    rows = [r for r in resp.json() if is_green_network_invoice(r["report_number"]) != is_green_network_invoice(report["report_number"])]
    return rows[0] if rows else None


def _delete_report_by_id(report_id):
    import requests

    for table, key in (("sales_deductions", "report_id"), ("sales_line_items", "report_id"), ("sales_reports", "id")):
        resp = requests.delete(f"{SUPABASE_URL}/rest/v1/{table}", params={key: f"eq.{report_id}"}, headers=_auth_headers(), timeout=30)
        if not (table == "sales_deductions" and _deductions_table_missing(resp)):
            resp.raise_for_status()


def add_green_network_invoice_to_boland(boland, gn_report):
    """Green Network's invoice for a load whose Boland account sale is in
    Sales: not a sale of its own -- its transport (and pallets) go on
    Boland's, whose nett becomes what Green Network pays. Returns the
    deduction lines added."""
    import requests

    saved = _saved_deductions(boland["id"]) or []
    merged = boland_with_green_network_invoice({"nett_amount": boland["nett_amount"], "deductions": saved},
                                               gn_report["report_number"], gn_report["nett_amount"], gn_report.get("deductions") or [])
    new = merged["deductions"][len(saved):]
    if not new:
        return []
    save_deductions(boland["id"], new, start=max([int(d.get("ord") or 0) for d in saved] or [0]) + 1)
    resp = requests.patch(f"{SUPABASE_URL}/rest/v1/sales_reports", params={"id": f"eq.{boland['id']}"},
                          json={"nett_amount": merged["nett_amount"]}, headers=_auth_headers(), timeout=30)
    resp.raise_for_status()
    return new


def save_report(report):
    import requests

    headers = {
        **_auth_headers(),
        "Content-Type": "application/json",
        "Prefer": "return=representation",
    }
    report_body = {k: report[k] for k in REPORT_DB_FIELDS}
    if report.get("reference"):
        report_body["delivery_note"] = report["reference"]  # sales_reports_delivery_note.sql
    resp = requests.post(f"{SUPABASE_URL}/rest/v1/sales_reports", json=report_body, headers=headers, timeout=30)
    resp.raise_for_status()
    report_id = resp.json()[0]["id"]

    line_items = [{**li, "report_id": report_id} for li in report["line_items"]]
    resp = requests.post(f"{SUPABASE_URL}/rest/v1/sales_line_items", json=line_items, headers=headers, timeout=30)
    resp.raise_for_status()
    save_deductions(report_id, report.get("deductions") or [])
    return report_id


def print_report(report):
    print("Parsed report:")
    print(f"  Category:      {report['category']}")
    print(f"  Agent:         {report['agent']}")
    print(f"  Report number: {report['report_number']}")
    print(f"  Report date:   {report['report_date']}")
    print(f"  Gross total:   R {report['gross_total']:,.2f}")
    print(f"  Commission:    R {report['commission_before_vat']:,.2f}")
    print(f"  VAT:           R {report['vat']:,.2f}")
    if report["vat_on_sales"] is not None:
        print(f"  VAT on sales:  R {report['vat_on_sales']:,.2f}")
    print(f"  Nett amount:   R {report['nett_amount']:,.2f}")
    for d in report.get("deductions") or []:
        print(f"    {d['label']:<40} R {d['amount']:>12,.2f}  VAT R {d['vat']:>10,.2f}")
    print("  Line items (saved to the app, with size/grade breakdown in each description):")
    for li in report["line_items"]:
        klass = f" ({li['class']})" if li["class"] else ""
        print(f"    {li['subcategory']:<14}{klass:<10} R {li['gross_amount']:>12,.2f}  [{li['description']}]")


def process_pdf(pdf_path, args, totals, header):
    """Imports one PDF. Returns True when the file is fully dealt with (saved,
    already in the database, not tracked, or not a market-agent invoice at
    all) so later runs can skip it; False when it should be tried again."""
    # The agents' companion files: Wenpro-family detail (_Det) and summary
    # (_Sum) next to each account sale (_Inv), and RSA's cheque advices
    # (ACCCHEQS) -- not account sales.
    if re.search(r"_(?:Det|Sum)\.pdf$", pdf_path.name, re.IGNORECASE) or "_ACCCHEQS_" in pdf_path.name.upper():
        totals["unrecognised"] += 1
        return True
    try:
        pages = extract_pages(str(pdf_path))
        reports = detect_and_parse(pages)
    except PalletInvoice as e:
        if not e.pallets:
            totals["unrecognised"] += 1
            return True
        done = True
        for doc_no, date, row, load in e.pallets:
            try:
                result = add_pallet_invoice(doc_no, date, row, load)
            except Exception as ex:  # e.g. no internet -- try again next run
                print(f"{header}\n  Could not add pallet invoice {doc_no}: {ex}")
                done = False
                continue
            if result == "added":
                print(f"{header}\n  {row['label']}: added to its load in Sales (R {-row['amount'] - row['vat']:,.2f} incl. VAT).")
                totals["pallets"] += 1
            elif result is None:
                # Its load isn't in Sales yet: tried again on the next runs
                # (for two months, then left).
                import datetime

                recent = datetime.date.fromisoformat(date) >= datetime.date.today() - datetime.timedelta(days=60)
                print(f"{header}\n  {row['label']}: its load (the invoice before it, {date}) isn't in Sales yet"
                      + (" -- tried again next run." if recent else " -- left."))
                done = done and not recent
        return done
    except NotTracked as e:
        print(f"{header}\n  {e}")
        totals["skipped"] += 1
        return True
    except ParseError as e:
        reason = str(e).splitlines()[0]
        if reason.startswith("Don't recognise"):
            # Bank statements, tax returns, supplier invoices... -- the
            # folder holds far more of these than account sales, so they're
            # only counted, not listed.
            totals["unrecognised"] += 1
            return True
        print(f"{header}\n  Could not parse this invoice: {e}")
        totals["failed"] += 1
        totals["failures"].append((pdf_path, reason))
        return False
    except Exception as e:  # a damaged/locked PDF shouldn't stop the whole run
        # Only listed when its name looks like a market document; any other
        # damaged PDF (a supplier's invoice in "Fakture") is just counted.
        if not MARKET_DOC_NAME_RE.search(pdf_path.name):
            totals["unrecognised"] += 1
            return True
        print(f"{header}\n  Could not open this PDF: {e}")
        totals["failed"] += 1
        totals["failures"].append((pdf_path, f"Could not open: {e}"))
        # Reading it again won't help: listed once, and again only when the
        # file changes (a good copy saved over it).
        return True

    print(header)
    done = True
    for i, report in enumerate(reports, 1):
        print(f"  --- Report {i} of {len(reports)} ---")
        print_report(report)

        try:
            if report_exists(report["report_number"]):
                print(f"\n  Report number {report['report_number']} is already in the database — not importing again.")
                filled = add_missing_counts(report)
                if filled:
                    print(f"  Box counts / rejected reasons / Medium bags (7kg, 10kg) added or corrected: its line items replaced by these {filled} (same rand total).")
                    totals["counted"] += 1
                added = add_missing_deductions(report)
                if added:
                    print(f"  Its {added} deduction line(s) added.")
                    totals["deductions"] += 1
                print()
                totals["skipped"] += 1
                continue

            if not args.yes:
                answer = input("\n  Save this report to the live Sales database? [y/N] ").strip().lower()
                if answer != "y":
                    print("  Not saved.\n")
                    totals["skipped"] += 1
                    done = False
                    continue

            twin = green_network_twin(report)
            if twin and is_green_network_invoice(report["report_number"]):
                added = add_green_network_invoice_to_boland(twin, report)
                print(f"\n  Green Network's invoice for Boland's account sale {twin['report_number']} (delivery note {report['reference']}): "
                      f"not a sale of its own -- {len(added)} line(s) added to {twin['report_number']} (transport, pallets); its nett is now R{report['nett_amount']:,.2f}.\n")
                totals["skipped"] += 1
                continue
            if twin:
                gn_deductions = _saved_deductions(twin["id"]) or []
                report = boland_with_green_network_invoice(report, twin["report_number"], twin["nett_amount"], gn_deductions)
                _delete_report_by_id(twin["id"])
                print(f"\n  Boland's account sale replaces Green Network's invoice {twin['report_number']} for the same load "
                      f"(the transport and pallets kept on it; nett R{report['nett_amount']:,.2f}, what Green Network pays).")
            report_id = save_report(report)
        except Exception as e:  # e.g. no internet -- try this file again next run
            print(f"\n  Could not save to the database: {e}\n")
            totals["failed"] += 1
            totals["failures"].append((pdf_path, f"Could not save: {e}"))
            done = False
            continue
        print(f"\n  Saved. Report id: {report_id}\n")
        totals["saved"] += 1
    return done


SEEN_FILE = pathlib.Path(__file__).with_name("import_seen.json")

# File names of the agents' and buyers' documents (a damaged one is listed).
MARKET_DOC_NAME_RE = re.compile(
    r"_(?:Inv|Sum|Det)\.pdf$|ACCSALES|ACCCHEQS|ULSA\d|UNIVERSALLEAF|GradersReport|Grading|30ZZ\d|PEPPADEW|\d+_92220_", re.IGNORECASE)


def parser_version():
    """Changes whenever this importer is updated (a new agent's layout, a
    fix): PDFs it passed by as not an account sale are read again then."""
    import hashlib

    return hashlib.sha1(pathlib.Path(__file__).read_bytes()).hexdigest()[:12]


def seen_entry(stamp, unrecognised, version):
    """What import_seen.json keeps for a PDF dealt with: its stamp; for one
    passed by as not an account sale, also the importer's version."""
    return f"{stamp}|u:{version}" if unrecognised else stamp


def seen_current(entry, stamp, version):
    """True when a PDF needn't be read again: unchanged and, if it was passed
    by as not an account sale, by this same importer."""
    return entry in (stamp, f"{stamp}|u:{version}")


def _file_stamp(path):
    st = path.stat()
    return f"{st.st_size}:{int(st.st_mtime)}"


def _load_seen():
    import json

    try:
        return json.loads(SEEN_FILE.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def _save_seen(seen):
    import json

    try:
        SEEN_FILE.write_text(json.dumps(seen), encoding="utf-8")
    except OSError as e:
        print(f"WARNING: could not save {SEEN_FILE.name} ({e}) -- the next run will read every PDF again.")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("path", nargs="?", help="A single invoice PDF, or a folder to scan recursively for PDFs.")
    parser.add_argument("--yes", action="store_true", help="Skip the confirmation prompt.")
    parser.add_argument("--rescan", action="store_true", help="Read every PDF again, including ones already dealt with.")
    parser.add_argument(
        "--only-folder",
        metavar="NAME",
        help="When scanning a folder, only read PDFs inside subfolders with this name (e.g. BTW), at any depth.",
    )
    parser.add_argument(
        "--delete-report",
        metavar="REPORT_NUMBER",
        help="Delete a report and its line items by report number (e.g. to fix one saved before a parser bug was "
        "corrected, then re-import it). Ignores `path`.",
    )
    args = parser.parse_args()
    # The scheduled task writes to a log file; without this, normal output is
    # held back and ends up out of order with (or missing from) the log.
    sys.stdout.reconfigure(line_buffering=True)
    sys.stderr.reconfigure(line_buffering=True)

    if args.delete_report:
        if not args.yes:
            answer = input(
                f"Permanently delete report {args.delete_report} and all its line items? [y/N] "
            ).strip().lower()
            if answer != "y":
                print("Not deleted.")
                sys.exit(0)
        deleted = delete_report(args.delete_report)
        print(f"Deleted report {args.delete_report}." if deleted else f"Report {args.delete_report} not found.")
        sys.exit(0)

    if not args.path:
        parser.error("path is required unless --delete-report is given")
    target = pathlib.Path(args.path)
    if not target.exists():
        print(
            f"PROBLEM: {target} doesn't exist. If it's on an external, USB or network drive, check that drive is "
            "connected; otherwise check the folder/file name and update run_import_task.bat."
        )
        sys.exit(1)
    if target.is_dir():
        pdf_paths = sorted(target.rglob("*.pdf"))
        if args.only_folder:
            wanted = args.only_folder.lower()
            pdf_paths = [p for p in pdf_paths if any(part.lower() == wanted for part in p.relative_to(target).parts[:-1])]
        if not pdf_paths:
            print(f"No PDFs found under {target}.")
            sys.exit(0)
    else:
        pdf_paths = [target]

    # PDFs already dealt with on an earlier run (same file, unchanged) are
    # skipped, so the daily run only reads new or changed ones. --rescan
    # reads everything again.
    use_seen = target.is_dir()
    seen = _load_seen() if use_seen and not args.rescan else {}
    # PDFs passed by as not an account sale are read again once the importer
    # changes (e.g. a new agent's layout added).
    version = parser_version()
    totals = {"saved": 0, "counted": 0, "deductions": 0, "pallets": 0, "skipped": 0, "failed": 0, "unrecognised": 0,
              "unchanged": 0, "failures": []}
    for n, pdf_path in enumerate(pdf_paths, 1):
        key = str(pdf_path.resolve())
        stamp = _file_stamp(pdf_path)
        if use_seen and seen_current(seen.get(key), stamp, version):
            totals["unchanged"] += 1
            continue
        header = f"\n########## [{n}/{len(pdf_paths)}] {pdf_path} ##########"
        before = totals["unrecognised"]
        if process_pdf(pdf_path, args, totals, header):
            seen[key] = seen_entry(stamp, totals["unrecognised"] > before, version)
            if use_seen and n % 50 == 0:
                _save_seen(seen)
        else:
            seen.pop(key, None)
    if use_seen:
        _save_seen(seen)

    print(
        f"\nDone: {totals['saved']} saved, {totals['skipped']} already imported/skipped, "
        f"{totals['failed']} could not be read, {totals['unrecognised']} not market-agent invoices, "
        f"{totals['unchanged']} unchanged since the last run."
        + (f" Box counts added to {totals['counted']} report(s) saved without them." if totals["counted"] else "")
        + (f" Deduction lines added to {totals['deductions']} report(s) saved without them." if totals["deductions"] else "")
        + (f" {totals['pallets']} pallet invoice(s) added to their loads." if totals["pallets"] else "")
    )

    # Summary for the log: PDFs that ARE market-agent invoices but couldn't be
    # read need a parser fix; unrecognised ones are usually other documents
    # (statements, letters...) in the same folder and can be ignored.
    fixable = totals["failures"]
    if fixable:
        print(f"\nNEEDS A LOOK -- {len(fixable)} PDF(s) look like market-agent invoices (or are damaged) but could not be read. "
              "Send one of each kind to Claude:")
        for p, reason in fixable:
            print(f"  {p}\n      -> {reason}")


if __name__ == "__main__":
    main()
