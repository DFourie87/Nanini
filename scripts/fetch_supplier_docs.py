#!/usr/bin/env python3
"""
Brings supplier invoices, credit notes and statements that arrive by email
(Gmail) into the hub's Suppliers app, to be checked and confirmed there.

    python scripts\\fetch_supplier_docs.py
    python scripts\\fetch_supplier_docs.py --days 120      # look further back
    python scripts\\fetch_supplier_docs.py --since 2026-03-01   # everything since a date
    python scripts\\fetch_supplier_docs.py --dry-run       # show what it would do, change nothing
    python scripts\\fetch_supplier_docs.py --rescan --since 2026-03-01 --supplier "SRT,BF"
                                         # only these suppliers' emails again (not everyone's)

How it works:
  * Reads the suppliers and their email addresses from the app (the supplier's
    Email field; several addresses may be listed, separated by commas, and an
    entry like "@agri.co.za" matches anyone at that domain). A supplier whose
    documents come from no fixed address: an entry "file: NTB Invoice" in its
    Email field -- a PDF whose name has that text is the supplier's, whoever
    sent it (or, for one run, --file "NTB Invoice" --supplier NTB).
  * Reads Gmail READ-ONLY through scripts/gmail_access.py (the Google
    sign-in, or the app password -- same as fetch_gmail_invoices.py; stays
    on this PC only): nothing in Gmail is changed, moved, deleted, labelled,
    sent or even marked as read.
  * Scans (or forwards) of any supplier's documents from our own addresses:
    list them in scripts/scan_senders.txt on this PC (never committed); a PDF
    from them goes to the supplier whose VAT number (or account number) is
    on it, and one naming no supplier is skipped.
  * A scanned PDF (no text in it, e.g. NTB's invoices) is read with OCR:
    run "py -m pip install rapidocr_onnxruntime pymupdf" once on the PC.
  * Only emails FROM a supplier's address with a PDF attached are looked at;
    every other email is skipped and nothing about it is kept.
  * Each PDF is uploaded to the app's private "supplier-docs" storage and
    added to that supplier as "From email -- to check", with what could be
    read from it filled in: invoice, credit note or statement; the date; the
    number; the total (or a statement's closing balance). Nothing counts in
    the supplier's account until someone confirms it in the app.
  * Remembers which emails it has handled (scripts/supplier_gmail_seen.json,
    only Gmail's message numbers), and the same attachment is never added
    twice.

Needs the Supabase secret key (scripts/supabase_secret_key.txt) like the
sales import, and docs/sql/suppliers.sql + suppliers_email.sql run once.
"""
import argparse
import base64
import binascii
import datetime as dt
import email
import email.policy
import email.utils
import json
import pathlib
import re
import sys
import tempfile
import uuid

from gmail_access import GmailProblem, open_gmail
from import_sales_report import SUPABASE_URL, _auth_headers, extract_pages

SCRIPT_DIR = pathlib.Path(__file__).resolve().parent
SEEN_FILE = SCRIPT_DIR / "supplier_gmail_seen.json"
BUCKET = "supplier-docs"
MAX_PDF = 15 * 1024 * 1024


def attachment_parts(msg):
    """An email's attachments, also those inside an attached part of parts
    (Sage One's invoice in a multipart/mixed attachment) or an attached email."""
    for part in msg.iter_attachments():
        if part.is_multipart():
            yield from (p for p in part.walk() if not p.is_multipart())
        elif part.get_content_type() == "message/rfc822":
            inner = part.get_payload()
            for m in inner if isinstance(inner, list) else [inner]:
                if hasattr(m, "iter_attachments"):
                    yield from attachment_parts(m)
        else:
            yield part


def pdf_bytes(raw):
    """The PDF in an attachment's bytes, or None: as it is; with a few bytes
    in front of it (Sage One); or base64-encoded once more ("JVBERi..." is
    "%PDF-" in base64)."""
    start = raw.find(b"%PDF", 0, 65536)
    if start >= 0:
        return raw[start:]
    text = raw.strip()
    at = text.find(b"JVBERi", 0, 65536)
    if at >= 0:
        try:
            inner = base64.b64decode(b"".join(text[at:].split()), validate=False)
        except (ValueError, binascii.Error):
            return None
        start = inner.find(b"%PDF", 0, 1024)
        return inner[start:] if start >= 0 else None
    return None


# ---------------------------------------------------------------------------
# Matching an email to a supplier
# ---------------------------------------------------------------------------

FILE_ENTRY = re.compile(r"\bfile:\s*([^,;]+)", re.I)


def supplier_filenames(email_field):
    """The "file:" entries in a supplier's Email field: what the name of its
    PDF says when it comes from no fixed address ("file: NTB Invoice" ->
    "ntb invoice") -- an email with such a PDF is the supplier's, whoever
    sent it."""
    return [m.group(1).strip().strip('"').lower() for m in FILE_ENTRY.finditer(email_field or "") if m.group(1).strip().strip('"')]


def supplier_addresses(email_field):
    """The addresses (and "@domain" entries) in a supplier's Email field."""
    out = []
    for part in re.split(r"[,;\s]+", FILE_ENTRY.sub(" ", email_field or "")):
        part = part.strip().strip("<>").lower()
        if "@" in part:
            out.append(part)
        elif re.fullmatch(r"(?:www\.)?([a-z0-9-]+(?:\.[a-z0-9-]+)+)", part):
            out.append("@" + re.sub(r"^www\.", "", part))  # a bare domain: "agrico.co.za"
    return out


# Free / ISP mail and billing services: many senders share the domain, so it
# says nothing about who sent it (NTB's ntbswartwater@gmail.com, Twilight's
# @lantic.net; the municipality's statements@billit.co.za, VKB's
# info@infoslipscloud.com) -- only the address itself counts.
FREE_MAIL = re.compile(r"(^|\.)(gmail|googlemail|yahoo|ymail|outlook|hotmail|live|msn|icloud|me|aol|proton|protonmail|mweb|telkomsa|"
                       r"lantic|vodamail|webmail|absamail|iafrica|xsinet|wol|cybersmart|afrihost|vox|global|mail|"
                       r"billit|infoslips|infoslipscloud|sendgrid|mailchimp|mailgun|amazonses|sageone)\.", re.I)


# Our own addresses that scans of any supplier's documents come from (NTB's
# invoices scanned and emailed): kept only on this PC, in
# scripts/scan_senders.txt (in .gitignore), separated by commas or lines.
SCAN_SENDERS_FILE = pathlib.Path(__file__).with_name("scan_senders.txt")
SCAN_SENDERS = set()


def load_scan_senders():
    try:
        text = SCAN_SENDERS_FILE.read_text(encoding="utf-8")
    except OSError:
        return set()
    return {a.strip().strip("<>").lower() for a in re.split(r"[,;\s]+", text) if "@" in a}


def supplier_on_document(text, suppliers):
    """The one supplier whose VAT number (or account number, 6+ characters)
    is on the document -- for scans from our own addresses; None when no
    supplier, or more than one, is."""
    squashed = _squash(text)
    def on(s):
        vat = _squash(str(s.get("vat_no") or ""))
        acc = _squash(str(s.get("account_no") or ""))
        return (len(vat) >= 8 and vat in squashed) or (len(acc) >= 6 and acc in squashed)
    found = [s for s in suppliers if on(s)]
    if len(found) > 1:
        # One VAT number, several accounts (Eskom's): the account number on it decides.
        by_account = [s for s in found if len(_squash(str(s.get("account_no") or ""))) >= 6 and _squash(str(s.get("account_no"))) in squashed]
        found = by_account
    return found[0] if len(found) == 1 else None


# Accounting systems that email invoices for many companies from one address
# (Sage One: mail-service@accounting.sageone.co.za, SRT Fuel's invoices):
# a PDF from one counts only for a supplier it names.
SHARED_SENDER = re.compile(r"@(?:[\w-]+\.)*sageone\.co\.za$", re.I)


NAME_FILLER = {"pty", "ltd", "limited", "cc", "bk", "edms", "bpk", "inc", "the", "and", "co"}


def names_supplier(supplier, text, subject="", filename=""):
    """The PDF (or the email's subject / file name) names [supplier]: its
    name ("SRT Fuel" in "SRT FUEL (PTY) LTD") or its account number."""
    hay = f"{text}\n{subject}\n{filename}"
    if supplier["name"].strip() and re.sub(r"\s+", " ", supplier["name"].strip().lower()) in re.sub(r"\s+", " ", hay.lower()):
        return True
    # Each word of the name, as a word ("SRT Fuels" in "SRT FUEL (PTY) LTD"):
    # a plural "s" either way, without (Pty) Ltd, CC and the like.
    words = [w for w in re.findall(r"[a-z0-9&]+", supplier["name"].lower()) if w not in NAME_FILLER]
    found = set(re.findall(r"[a-z0-9&]+", hay.lower()))
    def has(w):
        return w in found or w + "s" in found or (len(w) > 3 and w.endswith("s") and w[:-1] in found)
    if words and (len(words) > 1 or len(words[0]) >= 4) and all(has(w) for w in words):
        return True
    acc = _squash(str(supplier.get("account_no") or ""))
    vat = _squash(str(supplier.get("vat_no") or ""))
    return (len(acc) >= 4 and acc in _squash(hay)) or (len(vat) >= 8 and vat in _squash(hay))


def company_domain(address):
    """The domain of an address at a company ("agrico.co.za"), None for free mail."""
    domain = address.rsplit("@", 1)[-1].lower()
    return None if not domain or FREE_MAIL.search(domain) else domain


def match_suppliers(sender, suppliers):
    """The suppliers whose Email field lists [sender], else its domain (an
    "@domain" entry, or another address at the same company: Agrico's
    statements come from one address, its invoices from another) --
    several when they share an address (Eskom's accounts, Kanaan/Oorvloed)."""
    sender = (sender or "").strip().lower()
    if "@" not in sender:
        return []
    domain = "@" + sender.split("@", 1)[1]
    exact = [s for s in suppliers if sender in s["addresses"]]
    if exact:
        return exact
    by_entry = [s for s in suppliers if domain in s["addresses"]]
    if by_entry or not company_domain(sender):
        return by_entry
    return [s for s in suppliers if any(company_domain(a) == domain[1:] for a in s["addresses"])]


def listed_sender(sender, suppliers):
    """[sender] is on a supplier's Email field (the address, or "@domain")
    -- not only another address at the same company."""
    sender = (sender or "").strip().lower()
    domain = "@" + sender.split("@", 1)[-1]
    return any(sender in s["addresses"] or domain in s["addresses"] for s in suppliers)


def suppliers_named(text, suppliers):
    """The suppliers [text] names: those whose name starts so; else with a
    word starting so; else whose initials it is ("NTB" -> "Noord Tranvaal
    Boere"); else whose account number it is."""
    t = (text or "").strip().lower()
    if not t:
        return []
    def words(s):
        return [w for w in re.split(r"[^a-z0-9]+", s["name"].lower()) if w]
    for test in (lambda s: s["name"].lower().startswith(t),
                 lambda s: any(w.startswith(t) for w in words(s)),
                 lambda s: "".join(w[0] for w in words(s) if w not in ("pty", "ltd", "edms", "bpk", "cc")).startswith(t.replace(" ", "")),
                 lambda s: _squash(str(s.get("account_no") or "")) == _squash(t)):
        found = [s for s in suppliers if test(s)]
        if found:
            return found
    return []


def match_supplier(sender, suppliers):
    found = match_suppliers(sender, suppliers)
    return found[0] if found else None


def _squash(text):
    return re.sub(r"[\s\-]", "", text or "").lower()


ACCOUNT_NO = re.compile(r"\baccount\s*(?:number|no\.?|nr\.?)\s*:?\s*(\d[\d ]{5,}\d)\b", re.I)


def other_account(supplier, text):
    """The account number printed on the PDF ("Account Number 0011672129")
    when it isn't [supplier]'s -- e.g. the municipality's second account
    while only the first is in the app. None when it's the supplier's, or
    either isn't known."""
    own = _squash(str(supplier.get("account_no") or ""))
    if not own or own in _squash(text):
        return None
    m = ACCOUNT_NO.search(text or "")
    return re.sub(r"\s", "", m.group(1)) if m else None


def pick_supplier(candidates, text, subject="", filename=""):
    """Of suppliers sharing an address, the one this document is for: its
    account number in the PDF (or subject / file name), else its name.
    Returns (supplier, sure)."""
    if len(candidates) == 1:
        return candidates[0], True
    hay = f"{text}\n{subject}\n{filename}"
    squashed = _squash(hay)
    by_account = []
    for c in candidates:
        acc = _squash(str(c.get("account_no") or ""))
        if not acc:
            continue
        # Long numbers can be found even when printed with spaces; short ones
        # (e.g. "302") only as a whole word.
        if (len(acc) >= 6 and acc in squashed) or re.search(rf"(?<![\w]){re.escape(acc)}(?![\w])", hay.lower()):
            by_account.append(c)
    accounts = {_squash(str(c.get("account_no") or "")) for c in by_account}
    if len(accounts) == 1 and len(by_account) == 1:
        return by_account[0], True
    pool = by_account or candidates
    # Its VAT number on the document (OCR runs it together: "Vatno:4490174291").
    by_vat = [c for c in pool if len(_squash(str(c.get("vat_no") or ""))) >= 8 and _squash(str(c.get("vat_no"))) in squashed]
    if len(by_vat) == 1:
        return by_vat[0], True
    by_name = [c for c in pool if c["name"].lower() in hay.lower()]
    if len(by_name) == 1:
        return by_name[0], True
    return (by_name or pool)[0], False


def gmail_query(suppliers, days, since=None):
    # A company's whole domain (its other addresses too); free mail only the address.
    terms = sorted({company_domain(a) or a.lstrip("@") for s in suppliers for a in s["addresses"]} | SCAN_SENDERS)
    files = sorted({f for s in suppliers for f in s.get("files", [])})
    when = f"after:{since:%Y/%m/%d}" if since else f"newer_than:{days}d"
    def by_name(text):
        # Each word of it in the PDF's name (no quotes: the query itself is in quotes).
        words = [w for w in re.split(r"[^a-z0-9]+", text.lower()) if w]
        return " ".join(f"filename:{w}" for w in words) if len(words) == 1 else "(" + " ".join(f"filename:{w}" for w in words) + ")"

    who = ([f"from:({' OR '.join(terms)})"] if terms else []) + [by_name(f) for f in files if re.search(r"[a-z0-9]", f)]
    # Several: any of them ({...} is Gmail's OR).
    return f'"has:attachment filename:pdf {when} {who[0] if len(who) == 1 else "{" + " ".join(who) + "}"}"'


# ---------------------------------------------------------------------------
# Reading the PDF: what it is, its date, number and amount
# ---------------------------------------------------------------------------

MONTHS = {m: i for i, m in enumerate(
    ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"], start=1)}
MONTHS.update({"mei": 5, "okt": 10, "des": 12, "mrt": 3})  # Afrikaans

# A money amount: "R 12 345.67", "12,345.67", "12 345,67", "-1 200.00", "1200.00".
MONEY_RE = re.compile(r"-?\s?R?\s?(?:\d{1,3}(?:[ , .]\d{3})+|\d+)[.,]\d{2}(?!\d)")


def parse_money(text):
    """'R 12 345,67' -> 12345.67 (the last two digits are always the cents)."""
    neg = text.strip().startswith("-") or text.strip().endswith("-")
    digits = re.sub(r"[^\d]", "", text)
    if len(digits) < 3:
        return None
    value = int(digits) / 100
    return -value if neg else value


def amounts_in(line):
    """The amounts on a line; "58,709.12CR", "58,709.12-" and "(58,709.12)" are credits (negative)."""
    out = []
    for m in MONEY_RE.finditer(line):
        v = parse_money(m.group(0))
        if v is None:
            continue
        after = line[m.end():m.end() + 2]
        before = line[:m.start()].rstrip()[-1:]
        # Sage statements (Kalkor): a credit in brackets, "(897.81)".
        if v > 0 and (after.upper() == "CR" or after[:1] in ("-", ")") and (after[:1] == "-" or before == "(")):
            v = -v
        out.append(v)
    return out


# Attachments that aren't invoices or statements (e.g. the leaflet Eskom
# sends with every bill): skipped.
# VKB's "..._AANW_..." is an apportionment statement (shares), not the account.
# Eskom also sends leaflets and IT3(b) interest certificates.
IGNORE_NAMES = re.compile(r"supplementary\s*information|terms\s*(and|&)\s*conditions|newsletter|brochure|price\s*list|tariff"
                          r"|apportionment|(^|[_\W])aanw([_\W]|$)"
                          # Eskom: "Connect 2026" / rooftop solar leaflets, IT3(b) tax certificates
                          r"|(^|[_\W])connect([_\W\d]|$)|rooftop\s*solar|(^|[_\W])it3\s*\(?b"
                          # Not (yet) an invoice: a pro-forma, quote or order
                          r"|pro[\s_-]?forma|quot(e|ation)|kwotasie|bestelvorm|order[\s_-]?form|sales[\s_-]?order", re.I)

# The file name often says what it is (Omnia: "..._ci_..." invoice,
# "..._st_..." statement; "Staat" = statement).
NAME_INVOICE = re.compile(r"(^|[_\W])(ci|inv|invoice|tax\s*invoice|faktuur)([_\W\d]|$)", re.I)
NAME_STATEMENT = re.compile(r"(^|[_\W])(st|stmt|statement|staat)([_\W\d]|$)", re.I)
NAME_CREDIT = re.compile(r"(^|[_\W])(cn|credit\s*note|kredietnota)([_\W\d]|$)", re.I)


# Sage One's statement ("Customer Transactions Report", SRT Fuel): no word
# "statement" on it, only the balance at the start and end of the period.
SAGE_REPORT = re.compile(r"customer\s+transactions\s+report|(opening|closing)\s+balance\s+as\s+at", re.I)
# A tax invoice on a Sage "Customer Transactions Report" (SRT's statement):
# "03/12/2026 INV0005130 Tax Invoice MOGOL SLIP 972050 R 6,852.77 R 6,852.77"
# -- its date, number and amount (the debit, before the running balance).
STATEMENT_INVOICE = re.compile(r"^(\d{2})/(\d{2})/(\d{4})\s+(\S+)\s+Tax\s+Invoice\b.*?R\s?(-?[\d,]+\.\d{2})", re.I | re.M)


# VKB's monthly charges on its statement (the month account, "MD"): the
# interest and the credit insurance premium, no VAT --
# "301126 SKAD IJB-148949 RENTE - MAANDREK 214.11 MD 214.11 50 192.65".
# (Not the security shares' interest: "HF", a credit on another account.)
VKB_CHARGE = re.compile(r"^\W*(\d{2})(\d{2})(\d{2})\s+SKAD\s+(IJB-\d+)\s+(RENTE\b.*?|KREDIETVERSEKERING\w*)\s+(\d{1,3}(?: \d{3})*\.\d{2})\s+MD\b",
                        re.I | re.M)
VKB_CHARGE_NAMES = (("kredietversekering", "Credit insurance premium"), ("rente", "Interest on the month account"))


def statement_charges(text):
    """VKB's interest and credit insurance on its statement, each month:
    [{doc_date, reference, amount, description, vat_amount}]."""
    out = []
    for m in VKB_CHARGE.finditer(text):
        try:
            day = dt.date(2000 + int(m.group(3)), int(m.group(2)), int(m.group(1))).isoformat()
        except ValueError:
            continue
        what = next(n for k, n in VKB_CHARGE_NAMES if m.group(5).lower().startswith(k))
        out.append({"doc_date": day, "reference": m.group(4), "amount": parse_money(m.group(6).replace(" ", "")),
                    "description": what, "vat_amount": 0.0, "charge": True})
    return out


def statement_invoices(text):
    """The tax invoices listed on a statement (Sage's Customer Transactions
    Report) and VKB's monthly charges on its statement (interest, credit
    insurance): [{doc_date, reference, amount}]."""
    if not SAGE_REPORT.search(text):
        return statement_charges(text)
    out = []
    for m in STATEMENT_INVOICE.finditer(text):
        try:
            day = dt.date(int(m.group(3)), int(m.group(2)), int(m.group(1))).isoformat()
        except ValueError:
            continue
        out.append({"doc_date": day, "reference": m.group(4), "amount": parse_money(m.group(5))})
    return out


def guess_kind(text, subject="", filename=""):
    if NAME_CREDIT.search(filename or ""):
        return "credit_note"
    if NAME_INVOICE.search(filename or ""):
        return "invoice"
    if NAME_STATEMENT.search(filename or ""):
        return "statement"
    t = f"{subject}\n{filename}\n{text[:3000]}".lower()
    if SAGE_REPORT.search(text[:3000]):
        return "statement"
    head = text[:300].lower()
    # A tax invoice at the top -- not "staat" in its small print (Nulandis:
    # "... vanaf datum van hierdie staat"); "Tax Invoice / Statement" is one.
    if re.search(r"tax\s*invoice|belastingfaktuur", head) and not re.search(r"statement|staat", head) \
            and "balance b/f" not in t and "brought forward" not in t:
        return "credit_note" if re.search(r"credit\s+note|kredietnota", head) else "invoice"
    if "statement" in t or "staat" in t or "state of account" in t or "balance b/f" in t:
        return "statement"
    if "credit note" in t or "credit memo" in t or "kredietnota" in t:
        return "credit_note"
    return "invoice"


# Labels whose line holds the amount, best first.
STATEMENT_LABELS = ["totaldue", "closing balance", "acc balance", "account balance", "balance due", "amount due", "total due", "total outstanding",
                    "amount payable", "balance owing", "outstanding balance",
                    # Afrikaans (VKB: "TOTALE BALANS VERSKULDIG ...")
                    "balans verskuldig", "bedrag verskuldig", "totaal verskuldig", "uitstaande balans", "balance"]
# "totaldue": Eskom's bills for the bigger accounts run the words together.
INVOICE_LABELS = ["totaldue", "total due", "amount due", "invoice total", "grand total", "total incl", "total (incl",
                  "balance due", "amount payable", "total",
                  # Afrikaans (VKB: "TOTAAL : 1000.87", not "SUBTOTAAL")
                  "bedrag verskuldig", "totaal"]


NUM_DATE = re.compile(r"\b20\d{2}[-/.]\d{1,2}[-/.]\d{1,2}\b|\b\d{1,2}[-/.]\d{1,2}[-/.]20\d{2}\b")


def guess_amount(text, kind):
    labels = STATEMENT_LABELS if kind == "statement" else INVOICE_LABELS
    lines = text.splitlines()
    for label in labels:
        found = None
        for i, line in enumerate(lines):
            low = line.lower()
            plain_total = label in ("total", "totaal")
            if label in low and not (plain_total and ("sub" in low or "vat" in low or "btw" in low)):
                if label == "balance" and re.search(r"opening\s+balance|balance\s+b/?f|brought\s+forward", low):
                    continue  # the balance at the start, not what's owed now
                # Not a date's day with the amount (Novon: "Amount due on 2026/06/30 845.74").
                vals = amounts_in(NUM_DATE.sub(" ", line[low.index(label):]))
                if not vals and i + 1 < len(lines) and AMOUNT_ONLY.match(lines[i + 1]):
                    vals = amounts_in(lines[i + 1])  # Laeveld: "TOTAL OUTSTANDING" with the amount below
                if vals:
                    found = vals[-1]  # the last such line: totals are at the bottom
        if found is not None:
            return round(found, 2)
    if kind == "statement":
        return _age_analysis_total(lines)
    return None


AMOUNT_ONLY = re.compile(r"^\s*R?\s*-?\d{1,3}(?:[ ,]\d{3})*[.,]\d{2}\s*$")


def due_by_buckets(text, statement_date):
    """Laeveld: "Due By 30 Sep 2026  Due By 31 Oct 2026" with the amounts on a
    line below: (already due -- by the statement's date --, the next due
    date with an amount). (None, None) without them."""
    lines = text.splitlines()
    overdue, due, found = 0.0, None, False
    for i, line in enumerate(lines):
        dates = [d for d in (_date_in(m.group(1)) for m in re.finditer(r"due\s+by\s+(\d{1,2}\s+[A-Za-z]{3,9}\s+20\d{2})", line, re.I)) if d]
        if len(dates) < 2:
            continue
        for nxt in lines[i + 1:i + 5]:
            vals = amounts_in(nxt)
            if len(vals) == len(dates) and not re.search(r"[A-Za-z]", nxt):
                found = True
                for d, v in zip(dates, vals):
                    if d <= statement_date:
                        overdue += v
                    elif v > 0.005 and (due is None or d < due):
                        due = d
                break
    if not found:
        return None, None
    return (round(overdue, 2) if overdue > 0.005 else None), due


AGE_COLUMNS = re.compile(r"\b(current|not due|30 days|60 days|90 days|120 days)\b", re.I)


def _age_analysis_total(lines):
    """The Total of the age analysis (Omnia: "Total  Not due  Current  30 days ..."
    with the amounts on the next line; others put Total last)."""
    for i, line in enumerate(lines):
        # Only the headings: another box can sit on the same line
        # ("... 150+ days Settlement discount 0,00").
        m = MONEY_RE.search(line)
        words = (line[:m.start()] if m else line).strip().lower()
        if len(AGE_COLUMNS.findall(words)) < 2:
            continue
        at_start, at_end = words.startswith("total"), words.endswith("total")
        if not (at_start or at_end):
            continue
        for nxt in lines[i + 1:i + 3]:
            vals = amounts_in(nxt)
            if len(vals) >= 2:
                return round(vals[0] if at_start else vals[-1], 2)
    return None


DATE_PATTERNS = [
    (re.compile(r"\b(20\d{2})[-/.](\d{1,2})[-/.](\d{1,2})\b"), "ymd"),
    (re.compile(r"\b(\d{1,2})[-/.](\d{1,2})[-/.](20\d{2})\b"), "dmy"),
    (re.compile(r"\b(\d{1,2})[\s-]+([A-Za-z]{3,9})[,\s-]+(20\d{2})\b"), "d mon y"),
    (re.compile(r"\b([A-Za-z]{3,9})\s+(\d{1,2}),?\s+(20\d{2})\b"), "mon d y"),
]


def _date_in(line):
    for rx, form in DATE_PATTERNS:
        for m in rx.finditer(line):
            try:
                if form == "ymd":
                    y, mo, d = int(m.group(1)), int(m.group(2)), int(m.group(3))
                elif form == "dmy":
                    d, mo, y = int(m.group(1)), int(m.group(2)), int(m.group(3))
                elif form == "d mon y":
                    d, mo, y = int(m.group(1)), MONTHS.get(m.group(2)[:3].lower()), int(m.group(3))
                else:
                    mo, d, y = MONTHS.get(m.group(1)[:3].lower()), int(m.group(2)), int(m.group(3))
                if mo:
                    return dt.date(y, mo, d)
            except ValueError:
                continue
    return None


SHORT_DATE = re.compile(r"\b(\d{1,2})[/.-](\d{1,2})[/.-](\d{2})\b(?![/.-]?\d)")


def _short_date_in(line):
    """dd/mm/yy on a labelled line (Marlo Kwekery: "Date 02/10/26")."""
    for m in SHORT_DATE.finditer(line):
        try:
            return dt.date(2000 + int(m.group(3)), int(m.group(2)), int(m.group(1)))
        except ValueError:
            continue
    return None


COMPACT_DATE = re.compile(r"\b(20\d{2})(\d{2})(\d{2})\b")


def _compact_date_in(line):
    for m in COMPACT_DATE.finditer(line):
        try:
            return dt.date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
        except ValueError:
            continue
    return None


LINE_DATE = re.compile(r"^\s*(20\d{2})[-/.](\d{1,2})[-/.](\d{1,2})\b")


def _statement_month_end(lines):
    """A statement without a printed date (NTB): "Balance B/F" on the
    previous month's last day, then the month's transactions -- it's for
    the month end of the latest transaction, not the B/F date."""
    bf = [i for i, line in enumerate(lines) if LINE_DATE.match(line) and re.search(r"balance\s*b/?f|brought\s+forward", line, re.I)]
    if not bf:
        return None
    latest = None
    for line in lines[bf[0] + 1:]:
        m = LINE_DATE.match(line)
        if m:
            try:
                d = dt.date(int(m.group(1)), int(m.group(2)), int(m.group(3)))
            except ValueError:
                continue
            latest = max(latest, d) if latest else d
    if not latest:
        return None
    nxt = dt.date(latest.year + latest.month // 12, latest.month % 12 + 1, 1)
    return nxt - dt.timedelta(days=1)


def guess_date(text, kind):
    labels = (["statement date", "date of statement", "staatdatum", "closing balance as at", "as at", "period ending"] if kind == "statement" else
              ["invoice date", "tax invoice date", "credit note date", "date of invoice", "document date"]) + ["date"]
    lines = text.splitlines()
    for label in labels:
        for line in lines:
            low = line.lower()
            if label in low and "due date" not in low:
                d = _date_in(line[low.index(label):]) or _short_date_in(line[low.index(label):])
                if d:
                    return d
    # VKB: "STAATDATUM" with the date ("20260831") on the line below.
    for i, line in enumerate(lines[:-1]):
        if "staatdatum" in line.lower():
            d = _date_in(lines[i + 1]) or _compact_date_in(lines[i + 1])
            if d:
                return d
    if kind == "statement":
        d = _statement_month_end(lines)
        if d:
            return d
    for line in lines[:40]:
        d = _date_in(line)
        if d:
            return d
    # VKB invoices: only "20260928" near the top.
    for line in lines[:15]:
        d = _compact_date_in(line)
        if d:
            return d
    return None


REF_RE = re.compile(
    r"(?:tax\s+invoice|invoice|credit\s+note|document)\s*(?:no\.?|number|num|nr\.?|#)\s*[:.\-]?\s*([A-Z0-9][A-Z0-9\-/]{2,})",
    re.IGNORECASE,
)


DUE_LABELS = ["currentduedate", "current due date", "payment due date", "due date", "payment due", "pay by", "due by", "please pay before"]


def guess_due_date(text):
    """The due date printed on the document, if any (e.g. Eskom's "CURRENT
    DUE DATE" -- not the previous bill's, on the "brought forward" line)."""
    lines = [line for line in text.splitlines() if "brought forward" not in line.lower()]
    for label in DUE_LABELS:
        for line in lines:
            low = line.lower()
            if label in low:
                d = _date_in(line[low.index(label):])
                if d:
                    return d
    return None


def _carries_account(text):
    low = text.lower()
    return "brought forward" in low and ("amount due" in low or "total due" in low or "totaldue" in low)


def _brought_forward_unpaid(text):
    """On a bill that carries the account (Eskom): the previous balance
    brought forward less the payments received since -- already owed on the
    previous bill, so not part of this one's amount."""
    bf, paid = None, 0.0
    for line in text.splitlines():
        low = line.lower()
        if "brought forward" in low:
            vals = amounts_in(line[low.index("brought forward"):])
            if vals:
                bf = vals[-1]
        elif "payment" in low and "received" in low:
            vals = amounts_in(line)
            if vals:
                paid += -abs(vals[-1])
    return 0.0 if bf is None else round(bf + paid, 2)


def guess_statement_due(text):
    """On a statement: (what's already due, the date the current part is due).
    VKB: "30 DAE 6 454.81 REEDS BETAALBAAR" lines and "HUIDIG 12 936.91 30/09/2026"."""
    overdue, due = None, None
    for line in text.splitlines():
        low = line.lower()
        if "reeds betaalbaar" in low or "already due" in low:
            vals = amounts_in(line[:low.index("reeds betaalbaar" if "reeds betaalbaar" in low else "already due")])
            if vals:
                overdue = round((overdue or 0) + vals[-1], 2)
        elif due is None and re.search(r"\b(huidig|current)\b", low) and amounts_in(line):
            due = _date_in(line)
        elif due is None and "due on or before" in low:
            # A municipal account: "Total Due on or before 26/10/2026".
            due = _date_in(line[low.index("due on or before"):])
        elif low.startswith("amount due on"):
            # Novon: "Amount due on 2026/06/30 845.74" -- the part due now (the balance is "Acc Balance").
            vals = amounts_in(NUM_DATE.sub(" ", line))
            if vals and _date_in(line):
                overdue = round(vals[-1], 2)
    return overdue, due


# A file named after the document number (VKB: "PBAH199617.pdf", "ERAH833.pdf").
NAME_REF = re.compile(r"^[A-Z]{2,6}-?\d{3,}$")


# Sage's file names start with the document number: "INV98096(NAN003)(Kalkor
# (Pty) Ltd)(2026-03-31) ....pdf", "SIN416324(000472)(Novon ...).pdf" -- the
# number in the text may be our account number (NAN003).
SAGE_NAME = re.compile(r"^\s*([A-Z]{2,6}-?\d[\d-]{3,})\s*\(")  # "SIN408297(...)", Agrico "INV141-067305(NAN005-01-AR)..."


# Sage: "Number: INV0005238" (a line of its own under the heading).
SAGE_NUMBER = re.compile(r"^\s*number\s*:\s*([A-Z]{2,6}\d{4,})\s*$", re.I)


# Nulandis: "1467 Tax Invoice TJ11493" -- the number straight after the heading.
TAX_INVOICE_NO = re.compile(r"\btax\s+invoice\s+([A-Z]{1,4}\d{4,})\b", re.I)


def guess_reference(text, kind, subject="", filename=""):
    if kind == "statement":
        return None
    m = TAX_INVOICE_NO.search(text[:600])
    if m:
        return m.group(1).upper()
    # Laeveld: a row of headings ending "... AGENT INVOICE", the values below
    # ending with the invoice number ("... PIE STEYNVA IPIE103921").
    lines = text.splitlines()
    for i, line in enumerate(lines[:-1]):
        if re.search(r"\binv\s+date\b.*\binvoice\s*$", line, re.I):
            m = re.search(r"\b([A-Z]{2,6}\d{4,})\s*$", lines[i + 1])
            if m:
                return m.group(1)
    # Sage (SRT's older invoices): a "Copy Tax Invoice" / "Tax Invoice" /
    # "Credit Note" heading, then "Number: INV0005238" a few lines down.
    if lines and re.match(r"^\s*(?:copy\s+)?(?:tax\s+invoice|invoice|credit\s+note)\s*$", lines[0], re.I):
        for line in lines[1:12]:
            m = SAGE_NUMBER.match(line)
            if m:
                return m.group(1)
    m = SAGE_NAME.match(pathlib.Path(filename or "").stem)
    if m:
        return m.group(1)
    for src in (text, subject):
        m = REF_RE.search(src or "")
        if m:
            return m.group(1).strip()
    stem = pathlib.Path(filename or "").stem.strip()
    if NAME_REF.match(stem):
        return stem
    return None


_OCR_CACHE = {}
_OCR_SAID = []


def ocr_pages(data):
    """A scanned PDF's text, a page each, read with RapidOCR (offline; "pip
    install rapidocr_onnxruntime pymupdf" once on the PC) -- its words put
    back into lines by their height on the page. [] without it."""
    import hashlib

    key = hashlib.sha1(data).hexdigest()
    if key in _OCR_CACHE:
        return _OCR_CACHE[key]
    try:
        import pymupdf
        from rapidocr_onnxruntime import RapidOCR
    except ImportError:
        if not _OCR_SAID:
            print("  (a scanned PDF can't be read: run \"py -m pip install rapidocr_onnxruntime pymupdf\" once to read scans)")
            _OCR_SAID.append(True)
        return []
    ocr = RapidOCR()
    pages = []
    try:
        doc = pymupdf.open(stream=data, filetype="pdf")
        for page in doc:
            found, _ = ocr(page.get_pixmap(dpi=OCR_DPI).tobytes("png"))
            lines = ocr_rows([(box, text) for box, text, _ in (found or [])])
            _reread_missing(page, lines, ocr)
            pages.append("\n".join(" ".join(w[1] for w in line) for line in lines))
    except Exception:
        pages = []
    _OCR_CACHE[key] = pages
    return pages


OCR_DPI = 300


def ocr_rows(found):
    """The OCR's words [(box, text)] put back into lines: [[(x, text, box)]],
    each line left to right. A scan is often a little slanted -- a line's
    amounts on the right lower than its description on the left -- so the
    page's slant (the words' own) is taken out before words of one height
    are a line, never a line's numbers on the next one's description."""
    import math
    import statistics

    words, angles = [], []
    for box, text in found:
        (x0, y0), (x1, y1), (x2, y2), (x3, y3) = box
        if x1 - x0 > 80:
            angles.append(math.atan2(y1 - y0, x1 - x0))
        words.append((x0, (y0 + y1 + y2 + y3) / 4, abs((y3 + y2) - (y0 + y1)) / 2, text, box))
    if not words:
        return []
    slope = math.tan(statistics.median(angles)) if angles else 0.0
    h = statistics.median(w[2] for w in words) or 10
    lines = []
    for y, x, text, box in sorted((cy - slope * x, x, text, box) for x, cy, _, text, box in words):
        if lines and abs(lines[-1][0] - y) < h * 0.6:
            n = len(lines[-1][1])
            lines[-1][0] = (lines[-1][0] * n + y) / (n + 1)
            lines[-1][1].append((x, text, box))
        else:
            lines.append([y, [(x, text, box)]])
    return [sorted(parts, key=lambda w: w[0]) for _, parts in lines]


def _reread_missing(page, lines, ocr):
    """An item line read without its description (a pen mark over it: only
    "14286 5.00 73.91 ..."): the space between its code and its quantity read
    again on its own, and put in."""
    import pymupdf

    z = OCR_DPI / 72
    for line in lines:
        if len(line) < 2 or not re.fullmatch(r"\W*\d{4,8}", line[0][1]) or not re.fullmatch(r"\d+\.\d{2}", line[1][1]):
            continue
        a, b = line[0][2], line[1][2]
        left, right = max(p[0] for p in a) + 2, min(p[0] for p in b) - 2
        top = min(p[1] for p in a + b) - 6
        bottom = max(p[1] for p in a + b) + 6
        if right - left < 60:
            continue
        try:
            got, _ = ocr(page.get_pixmap(dpi=OCR_DPI, clip=pymupdf.Rect(left / z, top / z, right / z, bottom / z)).tobytes("png"))
        except Exception:
            continue
        text = " ".join(t for _, t, _ in (got or [])).strip()
        if text:
            line.insert(1, (left, text, a))


def read_pages(data):
    """The text of each page, or [] if it can't be read (damaged). A scan
    (no text in it) is read with OCR when that's installed."""
    with tempfile.NamedTemporaryFile(suffix=".pdf", delete=False) as tmp:
        tmp.write(data)
        path = pathlib.Path(tmp.name)
    try:
        pages = extract_pages(str(path))
    except Exception:
        pages = []
    finally:
        path.unlink(missing_ok=True)
    if not any(len(p.strip()) > 30 for p in pages):
        return ocr_pages(data) or pages
    return pages


def read_pdf(data):
    """The PDF's text, or '' if it can't be read (scanned image, damaged)."""
    return "\n".join(read_pages(data))


def _page_pdf(data, index):
    """Page [index] of the PDF as a PDF of its own; None without a PDF library
    (pypdfium2 comes with pdfplumber)."""
    try:
        import io
        import pypdfium2
        src = pypdfium2.PdfDocument(data)
        out = pypdfium2.PdfDocument.new()
        try:
            out.import_pages(src, [index])
            buf = io.BytesIO()
            out.save(buf)
            return buf.getvalue()
        finally:
            out.close()
            src.close()
    except ImportError:
        pass
    try:
        import pymupdf
        src = pymupdf.open(stream=data, filetype="pdf")
        out = pymupdf.open()
        out.insert_pdf(src, from_page=index, to_page=index)
        return out.tobytes()
    except ImportError:
        pass
    try:
        import io
        import pypdf
        writer = pypdf.PdfWriter()
        writer.add_page(pypdf.PdfReader(io.BytesIO(data)).pages[index])
        buf = io.BytesIO()
        writer.write(buf)
        return buf.getvalue()
    except ImportError:
        return None


def image_pdf(data):
    """A photo (JPEG / PNG) as a one-page PDF; None if it can't be read
    (Pillow comes with pdfplumber)."""
    try:
        import io
        from PIL import Image
        img = Image.open(io.BytesIO(data))
        img.thumbnail((2000, 2000))  # a phone photo: small enough, still readable
        buf = io.BytesIO()
        img.convert("RGB").save(buf, "PDF", resolution=150)
        return buf.getvalue()
    except Exception:
        return None


def merge_pdfs(first, extras):
    """[first] with the pages of each PDF in [extras] after it; None without
    a PDF library or if one can't be read."""
    extras = [e for e in extras if e]
    if not extras:
        return None
    try:
        import io
        import pypdfium2
        out = pypdfium2.PdfDocument(first)
        try:
            for e in extras:
                src = pypdfium2.PdfDocument(e)
                out.import_pages(src)
                src.close()
            buf = io.BytesIO()
            out.save(buf)
            return buf.getvalue()
        finally:
            out.close()
    except ImportError:
        pass
    except Exception:
        return None
    try:
        import pymupdf
        out = pymupdf.open(stream=first, filetype="pdf")
        for e in extras:
            out.insert_pdf(pymupdf.open(stream=e, filetype="pdf"))
        return out.tobytes()
    except ImportError:
        return None
    except Exception:
        return None


# A photo sent with the invoice (SRT Fuel's diesel delivery note) -- not the
# small logos in an email's signature.
MIN_PHOTO = 40 * 1024


def is_photo(part):
    """A JPEG or PNG attachment -- also one sent as a plain file
    (application/octet-stream, e.g. Sage One's "FDN15741.jpeg")."""
    if part.get_content_maintype() == "image":
        return part.get_content_subtype().lower() in ("jpeg", "jpg", "png")
    if part.get_content_type() == "application/octet-stream":
        name = (part.get_filename() or "").lower()
        return name.endswith((".jpg", ".jpeg", ".png"))
    return False


def email_photos(msg):
    """The photos attached to the email: [(name, bytes)]."""
    out = []
    for n, part in enumerate(msg.walk()):
        if part.is_multipart() or not is_photo(part):
            continue
        if part.get_content_disposition() != "attachment" and not part.get_filename():
            continue
        data = part.get_payload(decode=True) or b""
        if MIN_PHOTO <= len(data) <= MAX_PDF:
            out.append((part.get_filename() or f"photo-{n + 1}.jpg", data))
    return out


DN_ADDED = "Delivery note added to the PDF"


def documents_in(name, pdf, subject="", sent=None):
    """The documents in one PDF: [(name, pdf, text)]. Several invoices in one
    PDF, a page each (Laeveld Agrochem's "ARInvoice__.pdf"), are each a
    document of their own, named after the invoice; the PDF is split per page
    when a PDF library is there, else each keeps the whole PDF."""
    pages = read_pages(pdf)
    text = "\n".join(pages)
    if len(pages) < 2:
        return [(name, pdf, text)]
    sent = sent or dt.date.today()
    refs = []
    for page in pages:
        g = guess_all(page, "", "", sent)  # the page decides, not the email's subject ("Statement ...")
        if g["kind"] not in ("invoice", "credit_note") or g["amount"] is None or not g.get("reference"):
            return [(name, pdf, text)]
        refs.append(g["reference"])
    if len(set(refs)) != len(refs):
        return [(name, pdf, text)]
    stem = pathlib.Path(name).stem.strip(" _-") or "document"
    return [(f"{stem} {ref}.pdf", _page_pdf(pdf, i) or pdf, page) for i, (ref, page) in enumerate(zip(refs, pages))]


def guess_notice(text):
    """A warning, not an invoice (Eskom's "NOTICE OF DISCONNECTION FOR
    NON-PAYMENT"): what it says, to show in the app."""
    low = text.lower()
    if "notice of disconnection" not in low and "disconnection notice" not in low:
        return None
    overdue = None
    i = low.find("overdue amount")
    if i >= 0:
        vals = amounts_in(text[i:i + 120])
        overdue = vals[0] if vals else None
    by = None
    m = re.search(r"\bby\s+(2\s?0\s?\d\s?\d-\d{2}-\d{2})", text, re.I)
    if m:
        by = _date_in(m.group(1).replace(" ", ""))
    return " ".join(x for x in [
        "DISCONNECTION NOTICE for non-payment:",
        f"R{overdue:,.2f} overdue" if overdue is not None else "an overdue amount",
        f"-- to be paid by {by.isoformat()}, or the supply is cut." if by else "-- the supply will be cut.",
    ])


# A municipality's letter about the property's value (notice of a general or
# supplementary valuation roll, objections) -- not an account.
VALUATION = re.compile(r"valuation\s+roll|notice\s+of\s+(?:the\s+)?(?:general\s+|supplementary\s+)?valuation|"
                       r"valuation\s+(?:notice|certificate|letter)|municipal\s+valuation|property\s+valuation", re.I)


# A delivery note (no amounts): goes with an invoice, not an account document.
DELIVERY_NOTE = re.compile(r"delivery\s*note|afleweringsnota|aflewerings\s*nota|proof\s+of\s+delivery|(^|[_\W])pod([_\W\d]|$)", re.I)


def guess_letter(text, filename=""):
    """A letter, not an invoice or statement (a municipal valuation notice):
    what it is, or None. A municipal account itself (with its market value)
    is not one."""
    if _municipal(text):
        return None
    if VALUATION.search(text or "") or re.search(r"valuation|waardasie", filename or "", re.I):
        return "a valuation letter"
    return None


VAT_WORDS = re.compile(r"\b(vat|btw)\b", re.I)
VAT_SKIP = re.compile(r"\b(reg|no|nr|number|nommer|incl|excl|inclusive|exclusive|total|totaal|subtotal|subtotaal)\b", re.I)


TAX_TOTAL = re.compile(r"^\s*(?:total\s+)?tax\s*:?\s*R?\s*(-?\d[\d ,]*\.\d{2})\s*$", re.I)
# Novon: "Your Ref. 000472 Tax R 0.00" (the VAT total at the end of a line).
TAX_END = re.compile(r"\btax\s+R\s*(-?\d[\d ,]*\.\d{2})\s*$", re.I)


def guess_vat(text, amount):
    """The VAT on the document ("VAT 15% R 727.50", "(PLUS) BTW : 110.99",
    Eskom's "VAT RAISED ON ITEMS AT 15% R 2,383.96", Sage's "Tax 3,060.00"),
    if it fits the amount."""
    vat = None
    for line in text.splitlines():
        low = line.lower()
        t = TAX_TOTAL.match(line) or TAX_END.search(line)
        if t:
            vat = parse_money(t.group(1))
            continue
        m = VAT_WORDS.search(low)
        if not m or (VAT_SKIP.search(low) and "vat raised" not in low and "total vat" not in low):
            continue
        vals = [v for v in amounts_in(line[m.start():]) if v >= 0 or "vat raised" in low]
        if vals:
            vat = vals[-1]
    # It must fit the amount: at most 20% of it, and negative only on a credit (an Eskom rebill).
    if vat is None or amount is None or abs(vat) > abs(amount) * 0.2 + 0.05 or (vat < 0 and amount >= 0):
        return None
    return round(vat, 2)


def guess_adjustments(text):
    """Eskom: the bill's adjustments, e.g. "ADJUSTMENT Interest on overdue
    account R 14.23": [(description, amount)] (no VAT on them)."""
    out = []
    for line in text.splitlines():
        m = re.match(r"^\s*adjustment\s+(.+?)\s+R?\s*(-?\s?[\d ,]+\.\d{2})\s*$", line, re.I)
        if m:
            out.append((m.group(1).strip(), parse_money(m.group(2))))
    return out


# A municipal account (Polokwane): "Tax Invoice / Statement" with the
# opening balance, this month's charges by code ("100014 RATES AGRICULTURAL
# 880000 .00184 134.93", "009009 INTEREST 3.93", "009008 VAT 0.00"), "Sub
# Total" and "Total Due on or before 26/10/2026".
# "30/10/2026 100014 RATES AGRICULTURAL 880000 .00184 134.93"; the amount's
# thousands only in groups of three ("Fee October 2026 42.05" is 42.05, not
# 202 642.05); a credit "413.65-".
MUNICIPAL_LINE = re.compile(r"^\s*(?:\d{2}/\d{2}/\d{4}\s+)?(?P<code>\d{6})\s+(?P<desc>[A-Za-z][A-Za-z &/().-]*?)\s+(?:[\d.,]+\s+)*?"
                            r"(?P<amount>-?(?:\d{1,3}(?:[ ,]\d{3})+|\d+)\.\d{2}-?)\s*$")


def _municipal(text):
    low = text.lower()
    return "opening balance" in low and "tax invoice / statement" in low and re.search(r"^\s*sub\s*total\b", low, re.M) is not None


def municipal_lines(text):
    """[(description, amount)] of this month's charges, the VAT apart: (lines, vat)."""
    lines, vat = [], 0.0
    for line in text.splitlines():
        m = MUNICIPAL_LINE.match(line)
        if not m:
            continue
        desc, amount = m.group("desc").strip(), parse_money(m.group("amount"))
        if amount is None:
            continue
        if re.fullmatch(r"vat", desc, re.I):
            vat = round(vat + amount, 2)
        elif "payment" not in desc.lower() and abs(amount) >= 0.005:
            lines.append((desc.title(), amount))
    return lines, vat


def _municipal_unpaid(text):
    """The opening balance less the payments in the month: already due."""
    bf, paid = None, 0.0
    for line in text.splitlines():
        low = line.lower()
        if low.strip().startswith("opening balance"):
            vals = amounts_in(line)
            bf = vals[-1] if vals else bf
        else:
            m = MUNICIPAL_LINE.match(line)
            if m and "payment" in m.group("desc").lower():
                paid += abs(parse_money(m.group("amount")) or 0)
    return 0.0 if bf is None else round(bf - paid, 2)


def guess_charges(text):
    """Eskom: this bill's charges incl. VAT (charges for the period +
    adjustments such as interest + VAT). A municipal account: its Sub Total."""
    if _municipal(text):
        for line in text.splitlines():
            if re.match(r"^\s*sub\s*total\b", line, re.I):
                vals = amounts_in(line)
                if vals:
                    return round(vals[-1], 2)
        return None
    charges = vat = None
    for line in text.splitlines():
        low = line.lower()
        if "total charges for billing period" in low:
            vals = amounts_in(line[low.index("period"):])
            charges = vals[-1] if vals else charges
        elif "vat raised" in low:
            vals = amounts_in(line[low.index("vat raised"):])
            vat = vals[-1] if vals else vat
    if charges is None:
        return None
    return round(charges + (vat or 0) + sum(a for _, a in guess_adjustments(text)), 2)


def guess_bill_summary(text):
    """Eskom's account summary: the balance brought forward when the bill was
    made out, and the payments received since ([{date, amount}])."""
    bf, paid = None, []
    for line in text.splitlines():
        low = line.lower()
        if low.strip().startswith("opening balance") and _municipal(text):
            vals = amounts_in(line)
            if vals:
                bf = round(vals[-1], 2)
        elif "brought forward" in low:
            vals = amounts_in(line[low.index("brought forward"):])
            if vals:
                bf = round(vals[-1], 2)
        elif "payment" in low and "received" in low:
            vals = amounts_in(line)
            day = _date_in(line)
            if vals:
                paid.append({"date": day.isoformat() if day else None, "amount": round(abs(vals[-1]), 2)})
    return bf, paid


# Eskom's charge lines, e.g.
#   "Energy Charge 3,144 kWh @ R2.429 /kWh R 7,636.78"
#   "Service and Administration Charge @ R26.65 per day for 29 days R 772.85"
#   "Network Capacity Charge 200 kVA @ R56.60 : = R56.60/kVA R 11,320.00"
BILL_CHARGE = re.compile(
    r"^\s*(?P<desc>[A-Za-z][A-Za-z .()&/-]*?)\s+(?:(?P<qty>[\d,]+(?:\.\d+)?)\s*(?P<unit>kwh|kva|kvarh)\s+)?"
    r"@\s*R\s*(?P<rate>[\d.]+)(?P<rest>.*?)\s*R\s*(?P<amount>-?[\d,]+\.\d{2})\s*$", re.I)


def guess_bill_details(text):
    """Eskom: the usage (kWh) and fixed (per day / per kVA) charges of the
    bill, the kWh used, the days and the reading period -- or None."""
    charges = []
    for line in text.splitlines():
        low = line.lower()
        if "rebilled adjustments" in low:
            # A rebill: earlier (estimated) bills reversed -- one line; the
            # details that follow are those earlier bills' charges.
            vals = amounts_in(line[low.index("rebilled adjustments"):])
            if vals:
                charges.append({"description": "Rebilled adjustments (earlier bills corrected)", "kind": "adjustment",
                                "quantity": None, "unit": "", "rate": 0.0, "days": None, "amount": vals[-1]})
            break
        m = BILL_CHARGE.match(line)
        if not m:
            continue
        rest = m.group("rest")
        days = re.search(r"per day for (\d+) days", rest, re.I)
        unit = (m.group("unit") or "").lower()
        if days:
            kind, unit = "fixed", "day"
        elif unit == "kva":
            kind, unit = "fixed", "kVA"
        elif unit in ("kwh", "kvarh"):
            kind, unit = "usage", "kWh" if unit == "kwh" else "kvarh"
        else:
            continue
        charges.append({
            "description": " ".join(m.group("desc").split()),
            "kind": kind,
            "quantity": float(m.group("qty").replace(",", "")) if m.group("qty") else None,
            "unit": unit,
            "rate": float(m.group("rate").rstrip(".")),
            "days": int(days.group(1)) if days else None,
            "amount": parse_money(m.group("amount")),
        })
    if not charges:
        return None
    kwh = days = start = end = reading = None
    for line in text.splitlines():
        low = line.lower()
        m = re.search(r"reading type:\s*(actual|estimate)", low)
        if m and reading is None:
            reading = m.group(1)  # an estimated reading is corrected later (a rebill)
        if ("total energy consumed" in low or "energy consumption all" in low) and kwh is None:
            vals = re.findall(r"[\d,]+\.\d+", line)
            kwh = float(vals[-1].replace(",", "")) if vals else None
        m = re.search(r"no of days:\s*(\d+)", low)
        if m:
            days = int(m.group(1))
        m = re.search(r"(?:reading dates:|consumption details \()\s*(20\d{2})[/-](\d{2})[/-](\d{2})\s*-\s*(20\d{2})[/-](\d{2})[/-](\d{2})", low)
        if m:
            start, end = "-".join(m.group(1, 2, 3)), "-".join(m.group(4, 5, 6))
    if kwh is None:
        kwh = max((c["quantity"] or 0 for c in charges if c["unit"] == "kWh"), default=None) or None
    if days is None:
        # Two tariff periods on one bill (e.g. 98 + 56 days): the first per-day charge's days added up.
        first = next((c["description"] for c in charges if c["days"]), None)
        days = sum(c["days"] for c in charges if c["description"] == first and c["days"]) or None
    if days is None and start and end:
        days = (dt.date.fromisoformat(end) - dt.date.fromisoformat(start)).days
    return {"kwh": kwh, "days": days, "from": start, "to": end, "reading": reading, "charges": charges}


def guess_description(text, filename=""):
    """A few words on what was bought (shown in the purchases report)."""
    low = text.lower()
    m = re.search(r"account\s*month\s+([a-z]+\s+20\d{2})", low)
    if m and "eskom" in low:
        return f"Electricity {m.group(1).title()}"
    # VKB: its items
    items = [i["description"] for i in item_lines(text)] or [
        i["description"] for i in sage_one_lines(text) + price_ex_lines(text) if i["quantity"] is not None]
    if items:
        more = f" +{len(items) - 3} more" if len(items) > 3 else ""
        return ", ".join(items[:3]) + more
    return None


VKB_ITEM = re.compile(r"^\s*(\d{1,7})\s+(.+?)\s+((?:-?\d+\.\d+-?\s+){6}-?\d+\.\d+-?)\s*$")


def _num(token):
    neg = token.startswith("-") or token.endswith("-")
    v = float(token.strip("-"))
    return -v if neg else v


def item_lines(text):
    """VKB's item table: code, description, qty, price, gross, disc%, net,
    VAT, total -- the description may go on below, before "KOSPRYS"."""
    lines = text.splitlines()
    items = []
    for i, line in enumerate(lines):
        m = VKB_ITEM.match(line)
        if not m:
            continue
        nums = [_num(t) for t in m.group(3).split()]
        desc = m.group(2).strip()
        if i + 1 < len(lines) and not VKB_ITEM.match(lines[i + 1]):
            more = re.split(r"\bKOSPRYS\b", lines[i + 1], flags=re.I)[0].strip()
            if more and "kospr" in lines[i + 1].lower():
                desc = f"{desc} {more}"
        items.append({"description": desc, "quantity": nums[0], "excl_amount": round(nums[4], 2), "vat_amount": round(nums[5], 2)})
    return items


# Sage invoices (Oorvloed, Kanaan): "code description ... tax nett", e.g.
# "1000028 04/06 HFC950L na Pta 3,060.00 20,400.00".
SAGE_ITEM = re.compile(r"^\s*(\d{4,8})\s+(.+?)\s+(-?\d{1,3}(?:,\d{3})*\.\d{2})\s+(-?\d{1,3}(?:,\d{3})*\.\d{2})\s*$")


def sage_lines(text):
    out = []
    for line in text.splitlines():
        m = SAGE_ITEM.match(line)
        if m:
            tax, nett = (float(x.replace(",", "")) for x in m.group(3, 4))
            out.append({"description": m.group(2).strip(), "quantity": None, "excl_amount": round(nett, 2), "vat_amount": round(tax, 2)})
    return out


# Sage, a tax rate per line (Marlo Kwekery): "code description qty [unit]
# price rate% nett", e.g. "TLSA Tabak Lugdroog - Sakke 7 ELK 5.0000 15.00% 35.00",
# "2700000 KORTING / AFRONDING 0.00% -0.05" -- between "... Nett Price" and "Sub Total".
SAGE_RATE_ITEM = re.compile(r"^\s*(?P<code>[A-Z0-9]+)\s+(?P<desc>.+?)\s+(?:(?P<qty>[\d,]+(?:\.\d+)?)\s+(?:[A-Za-z]{1,4}\s+)?"
                            r"(?P<price>[\d,]*\.\d+)\s+)?(?P<rate>\d{1,2}(?:\.\d+)?)%\s+(?P<net>-?[\d,]+\.\d{2})\s*$")


# Laeveld: "ITEM DESCRIPTION QTY UNIT PRICE UNIT NET PRICE", e.g.
# "221958 Nutricast - Bulk Bag (Bapsfontein) - 1 M3 8.000 1 381.35 M3 11 050.80".
NET_ITEM = re.compile(r"^\s*(?P<code>[A-Z0-9]{3,10})\s+(?P<desc>.+?)\s+(?P<qty>\d[\d,]*\.\d{3})\s+(?P<price>\d{1,3}(?: \d{3})*\.\d{2})\s+"
                      r"(?P<unit>[A-Za-z0-9]{1,4})\s+(?P<net>-?\d{1,3}(?: \d{3})*\.\d{2})\s*$")


def net_price_lines(text):
    """Items of an invoice with "QTY UNIT PRICE UNIT NET PRICE" columns; the
    invoice's VAT shared over them by their amount."""
    if not re.search(r"qty\s+unit\s+price\s+unit\s+net\s+price", text, re.I):
        return []
    out = []
    for line in text.splitlines():
        m = NET_ITEM.match(line)
        if m:
            out.append({"description": m.group("desc").strip(), "quantity": float(m.group("qty").replace(",", "")),
                        "excl_amount": parse_money(m.group("net")), "vat_amount": 0.0})
    vat = next((amounts_in(l)[-1] for l in text.splitlines() if re.match(r"^\s*vat\s+-?[\d ,]*\d\.\d{2}\s*$", l, re.I)), 0.0)
    total = sum(l["excl_amount"] for l in out)
    if out and vat and total:
        for l in out:
            l["vat_amount"] = round(vat * l["excl_amount"] / total, 2)
        out[-1]["vat_amount"] = round(out[-1]["vat_amount"] + vat - sum(l["vat_amount"] for l in out), 2)
    return out


# Nulandis (AECI): "StockCode Description Qty Unit Price Disc % Amount Excl Vat",
# e.g. "U1706 KICKBACK 700 WP 5KG TJ 20.00 1,088.00 0.00 21,760.00" (TJ: the depot).
DEPOT_ITEM = re.compile(r"^\s*(?P<code>[A-Z]\d{3,6})\s+(?P<desc>.+?)\s+(?P<depot>[A-Z]{2})\s+(?P<qty>\d[\d,]*\.\d{2})\s+"
                        r"(?P<price>\d[\d,]*\.\d{2})\s+(?P<disc>\d+\.\d{2})\s+(?P<amt>-?\d[\d,]*\.\d{2})\s*$")


def depot_lines(text):
    if not re.search(r"stockcode\s+description\s+qty\s+unit\s+price\s+disc", text, re.I):
        return []
    out = []
    for line in text.splitlines():
        m = DEPOT_ITEM.match(line)
        if m:
            out.append({"description": m.group("desc").strip(), "quantity": float(m.group("qty").replace(",", "")),
                        "excl_amount": float(m.group("amt").replace(",", "")), "vat_amount": 0.0})
    m = re.search(r"VAT\s*/\s*BTW\s*R?\s*(-?[\d ,]*\d\.\d{2})", text)
    vat = parse_money(m.group(1)) if m else 0.0
    total = sum(l["excl_amount"] for l in out)
    if out and vat and total:
        for l in out:
            l["vat_amount"] = round(vat * l["excl_amount"] / total, 2)
        out[-1]["vat_amount"] = round(out[-1]["vat_amount"] + vat - sum(l["vat_amount"] for l in out), 2)
    return out


def sage_rate_lines(text):
    lines = text.splitlines()
    start = next((i for i, l in enumerate(lines) if re.search(r"nett\s+price", l, re.I)), None)
    if start is None:
        return []
    out = []
    for line in lines[start + 1:]:
        if re.match(r"^\s*sub\s*total\b", line, re.I):
            break
        m = SAGE_RATE_ITEM.match(line)
        if not m:
            continue
        net = float(m.group("net").replace(",", ""))
        rate = float(m.group("rate"))
        qty = float(m.group("qty").replace(",", "")) if m.group("qty") else None
        out.append({"description": m.group("desc").strip(), "quantity": qty, "excl_amount": round(net, 2),
                    "vat_amount": round(net * rate / 100, 2) + 0.0})
    # A discount or rounding ("KORTING / AFRONDING -0.05"): into the biggest line.
    small = [l for l in out if l["quantity"] is None and re.search(r"korting|afronding|discount|rounding", l["description"], re.I)]
    rest = [l for l in out if l not in small]
    if small and rest:
        big = max(rest, key=lambda l: abs(l["excl_amount"]))
        for l in small:
            big["excl_amount"] = round(big["excl_amount"] + l["excl_amount"], 2)
            big["vat_amount"] = round(big["vat_amount"] + l["vat_amount"], 2) + 0.0
        out = rest
    return out


# Sage One (Accounting) invoices (SRT Fuel): "Description Quantity Unit Price
# Disc % VAT % Excl. Total Incl. Total", e.g. "D50 - D50 DIESEL 3000.00 R31.58
# 0.00% 0.00% R94,740.00 R94,740.00" and "Discount @ R1/L R-3,000.00 0.00%
# 0.00% R-3,000.00 R-3,000.00" (a price, no quantity).
SAGE_ONE_ITEM = re.compile(r"^\s*(?P<desc>.+?)\s+(?:(?P<qty>-?[\d,]+\.\d{1,4})\s+R\s?-?[\d,]+\.\d{2,4}\s+|R\s?-?[\d,]+\.\d{2,4}\s+)?"
                           r"\d+(?:\.\d+)?%\s+(?P<rate>\d+(?:\.\d+)?)%\s+R\s?(?P<excl>-?[\d,]+\.\d{2})\s+R\s?(?P<incl>-?[\d,]+\.\d{2})\s*$")


def sage_one_lines(text):
    lines = text.splitlines()
    start = next((i for i, l in enumerate(lines) if re.search(r"description\s+quantity\s+unit\s+price\s+disc", l, re.I)), None)
    if start is None:
        return []
    out = []
    for line in lines[start + 1:]:
        if re.match(r"^\s*(sub\s*total|total\s+exclusive|total\s+vat|grand\s+total)\b", line, re.I):
            break
        m = SAGE_ONE_ITEM.match(line)
        if not m:
            continue
        excl, incl = (float(m.group(k).replace(",", "")) for k in ("excl", "incl"))
        qty = float(m.group("qty").replace(",", "")) if m.group("qty") else None
        out.append({"description": m.group("desc").strip(), "quantity": qty, "excl_amount": round(excl, 2), "vat_amount": round(incl - excl, 2) + 0.0})
    return out


# BF Fuels: "Item Code Item Description Quantity Price (Ex) Tax Total (Excl)",
# e.g. "DI50 BF Diesel 50ppm 3,000.00 R27.4866 0.00 82,459.80".
PRICE_EX_ITEM = re.compile(r"^\s*(?P<code>[A-Z0-9]{2,10})\s+(?P<desc>.+?)\s+(?P<qty>-?[\d,]+\.\d{2,3})\s+R?\s?[\d,]*\.\d{2,4}\s+"
                           r"(?P<tax>-?[\d,]+\.\d{2})\s+(?P<net>-?[\d,]+\.\d{2})\s*$")


def price_ex_lines(text):
    lines = text.splitlines()
    start = next((i for i, l in enumerate(lines) if re.search(r"item\s+description\s+quantity\s+price\s*\(ex\)\s+tax\s+total", l, re.I)), None)
    if start is None:
        return []
    out = []
    for line in lines[start + 1:]:
        if re.search(r"total\s*\(excl\)", line, re.I):
            break
        m = PRICE_EX_ITEM.match(line)
        if m:
            out.append({"description": m.group("desc").strip(), "quantity": float(m.group("qty").replace(",", "")),
                        "excl_amount": round(float(m.group("net").replace(",", "")), 2), "vat_amount": round(float(m.group("tax").replace(",", "")), 2) + 0.0})
    return out


# Novon: "code description units R price(ex) [disc%] R [tax] R total(incl)", e.g.
# "000204 ALLBUFF-484SL-20L-ZA 1.0000 R 845.57 R R 845.57" (no tax: zero-rated).
NOVON_ITEM = re.compile(r"^\s*(\d{4,8})\s+(.+?)\s+(-?\d+\.\d{4})\s+R\s*(-?[\d ,]*\d\.\d{2})\s+(?:(\d+(?:\.\d+)?)\s+)?R\s*(?:(-?[\d ,]*\d\.\d{2})\s+)?R\s*(-?[\d ,]*\d\.\d{2})\s*$")


def novon_lines(text):
    out = []
    for line in text.splitlines():
        m = NOVON_ITEM.match(line)
        if m:
            tax = parse_money(m.group(6)) if m.group(6) else 0.0
            total = parse_money(m.group(7))
            out.append({"description": m.group(2).strip(), "quantity": float(m.group(3)),
                        "excl_amount": round(total - tax, 2), "vat_amount": round(tax, 2)})
    return out


# Kalkor: "code description unit qty price(ex) disc VAT total(incl)", e.g.
# "B2848lo Phokeng Gips / Gypsum Bulk ton 34.60 395.00 0.00 0.00 13,667.00".
KALKOR_ITEM = re.compile(r"^\s*\S+\s+(.+?)\s+(?:ton|t|kg|ea|each|unit|units|load)\s+(\d+(?:\.\d+)?)\s+([\d,]+\.\d{2})\s+([\d,]+\.\d{2})\s+(-?[\d,]+\.\d{2})\s+(-?[\d,]+\.\d{2})\s*$", re.I)


def kalkor_lines(text):
    out = []
    for line in text.splitlines():
        m = KALKOR_ITEM.match(line)
        if m:
            vat, total = (float(x.replace(",", "")) for x in m.group(5, 6))
            out.append({"description": m.group(1).strip(), "quantity": float(m.group(2)),
                        "excl_amount": round(total - vat, 2), "vat_amount": round(vat, 2)})
    return out


# Omnia: "... UOM qty unit-price gross(excl) VAT net(incl)", e.g.
# "OOK/K6970 POTASSIUM SULPHATE GRAN 50KG Factored Goods TN 2.000 15,622.00 31,244.00 0.00 31,244.00".
# Also "Cash discount 2.00% -210.49 -1,262.94 0.00 -1,262.94" (no quantity).
OMNIA_ITEM = re.compile(r"^\s*(.+?)\s+(?:(\d+\.\d{3})|\d+(?:\.\d+)?%)\s+(-?[\d,]+\.\d{2})\s+(-?[\d,]+\.\d{2})\s+(-?[\d,]+\.\d{2})\s+(-?[\d,]+\.\d{2})\s*$")


def omnia_lines(text):
    out = []
    for line in text.splitlines():
        m = OMNIA_ITEM.match(line)
        if not m:
            continue
        words = m.group(1).split()
        if words and "/" in words[0]:
            words = words[1:]  # the product code
        if words and re.fullmatch(r"[A-Z]{1,3}", words[-1]):
            words = words[:-1]  # the unit (TN, EA)
        gross, vat, net = (float(x.replace(",", "")) for x in m.group(4, 5, 6))
        if abs(gross + vat - net) > 0.05:
            continue
        out.append({"description": " ".join(words), "quantity": float(m.group(2)) if m.group(2) else None,
                    "excl_amount": round(gross, 2), "vat_amount": round(vat, 2)})
    return out


def guess_lines(text, kind, amount, details):
    if kind == "statement" and _municipal(text) and details.get("purchases_amount") is not None:
        # Rates, interest, services: each its own line (to its own account); the VAT on the first service.
        charges, vat = municipal_lines(text)
        if charges and abs(sum(a for _, a in charges) + vat - details["purchases_amount"]) < 0.02:
            out = [{"description": d, "quantity": None, "excl_amount": a, "vat_amount": 0.0} for d, a in charges]
            if vat:
                i = next((n for n, (d, _) in enumerate(charges) if not re.search(r"rates|interest", d, re.I)), 0)
                out[i]["vat_amount"] = vat
            return out
    return _guess_lines(text, kind, amount, details)


def _guess_lines(text, kind, amount, details):
    """The document's lines for the purchases report, each to go against a GL
    account: [{description, quantity, excl_amount, vat_amount}], adding up to
    the document (negative on a credit note). VKB: its items; Eskom: the
    bill's charges; others: the whole document as one line."""
    if kind == "statement":
        p = details.get("purchases_amount")
        if p is None:
            return []
        vat = details.get("vat_amount") or 0
        adjustments = guess_adjustments(text)
        return [{"description": details.get("description") or "Charges", "quantity": None,
                 "excl_amount": round(p - vat - sum(a for _, a in adjustments), 2), "vat_amount": vat}] + [
            {"description": d, "quantity": None, "excl_amount": a, "vat_amount": 0.0} for d, a in adjustments]
    if amount is None:
        return []
    sign = -1 if kind == "credit_note" else 1
    # The first layout whose lines come to the document's amount (another's
    # reading a few of its lines -- Kalkor's three of Omnia's eight -- doesn't stop it).
    def adds_up(items):
        return items and abs(abs(sum(i["excl_amount"] + i["vat_amount"] for i in items)) - abs(amount)) < 1.0

    readers = (ntb_lines, item_lines, novon_lines, kalkor_lines, sage_lines, omnia_lines, sage_rate_lines, net_price_lines, depot_lines,
               sage_one_lines, price_ex_lines)
    items = next((found for found in (r(text) for r in readers) if adds_up(found)), None)
    if items:
        if sign < 0:  # a credit note: every line takes off
            return [dict(i, excl_amount=-abs(i["excl_amount"]), vat_amount=-abs(i["vat_amount"])) for i in items]
        return items  # discounts stay negative
    vat = details.get("vat_amount")
    return [{"description": details.get("description"), "quantity": None,
             "excl_amount": round(sign * (abs(amount) - (vat or 0)), 2), "vat_amount": None if vat is None else sign * vat}]


def guess_details(text, kind, amount, filename=""):
    """VAT, purchases (incl. VAT) and a description for the purchases report."""
    purchases = guess_charges(text) if kind == "statement" else None
    vat = guess_vat(text, purchases if purchases is not None else amount)
    if kind == "statement" and purchases is None:
        vat = None  # an ordinary statement: its purchases are on the invoices
    out = {"vat_amount": vat, "purchases_amount": purchases, "description": guess_description(text, filename)}
    if purchases is not None:
        bf, paid = guess_bill_summary(text)
        out.update(brought_forward=bf, payments_received=paid or None, bill_details=guess_bill_details(text))
    return out


def _iso(d):
    return d.isoformat() if d else None


# NTB (Swartwater Boerebenodighede h/a Noord Transvaal Boere): its tax
# invoice, often a scan read with OCR -- each line "qty unit-price disc% vat%
# nett" (nett incl. VAT: maize meal 0%, the rest 15%), sometimes split over
# two lines by the OCR.
NTB_ITEM = re.compile(r"(\d+\.\d{2})\s+(\d[\d ]*\.\d{2})\s+(\d+\.\d{2})\s?%\s+(\d{1,2})\s?%\s+(\d{1,3}(?: \d{3})*[.:]\d{2}|\d+[.:]\d{2})")


def _ntb(text):
    """NTB's document -- also when the OCR misreads a letter of its name
    ("NOORDTRANEVAALBOERE"): its name, its VAT number or Swartwater
    Boerebenodighede."""
    flat = re.sub(r"\s", "", (text or "").lower())
    return any(k in flat for k in ("noordtransvaalboere", "4490174291", "boerebenodighede", "noordtran"))


def ntb_lines(text):
    """NTB's invoice lines: [{description, quantity, excl_amount, vat_amount}]
    (nett incl. VAT split by the line's rate); [] when it isn't NTB's."""
    if not _ntb(text):
        return []
    flat = re.sub(r"\s+", " ", text)
    start = max(flat.lower().rfind("nett price"), flat.lower().rfind("nettprice"))
    body = flat[start + 10:] if start >= 0 else flat
    out, last = [], 0
    for m in NTB_ITEM.finditer(body):
        descr = _ntb_description(body[last:m.start()])
        last = m.end()
        nett = float(m.group(5).replace(" ", "").replace(":", "."))
        rate = int(m.group(4))
        vat = round(nett * rate / (100 + rate), 2)
        out.append({"description": descr or None, "quantity": float(m.group(1)), "excl_amount": round(nett - vat, 2), "vat_amount": vat})
    return out


def _ntb_description(text):
    """An item's description as the OCR read it, tidied: without its code
    (".14235", "S102" stays -- it's in the name), a zero read as the letter O
    in a size ("8OMM" -> "80MM", "5OOML" -> "500ML"), and marks of a pen
    ("-<-", "<=") left off."""
    d = re.sub(r"^\W*\d{4,8}\s+", "", text.strip())
    d = re.sub(r"[^\x20-\x7e\u00b0\u00b1\u00c0-\u017f]", "", d)  # a pen's arrows; not "\u00b1 400G" or letters
    d = re.sub(r"(?<=\w)'(?=[A-Za-z])", " ", d)  # "20MM'GALV."

    def zeros(m):
        w = m.group(0)
        while True:
            v = re.sub(r"(?<=\d)O|O(?=\d)", "0", w)
            if v == w:
                return w
            w = v
    d = re.sub(r"\S*\d\S*", zeros, d)
    d = re.sub(r"[\s\-_'\"]+$", "", d).strip()
    return d or None


def ntb_invoice(text):
    """What an NTB invoice says: its number, date and total (its lines' nett)
    and VAT; None when it isn't NTB's or no lines were read."""
    if not _ntb(text):
        return None
    lines = ntb_lines(text)
    # Its number after "Document No" -- or anywhere, when the OCR of a
    # slanted scan put it before (ACC122-74071 ... Document No).
    ref = (re.search(r"Document\s?No\.?\s+([A-Z]{2,4}\d{2,4}-?\d+)", text)
           or re.search(r"\b(ACC\d{2,4}-\d{3,})\b", text))
    date = re.search(r"\b(\d{2})/(\d{2})/(20\d{2})", text)
    if not (ref and date):
        return None
    if not lines:
        lines = _ntb_totals_only(text)
        if not lines:
            return None
    try:
        day = dt.date(int(date.group(3)), int(date.group(2)), int(date.group(1)))
    except ValueError:
        return None
    total = round(sum(l["excl_amount"] + l["vat_amount"] for l in lines), 2)
    vat = round(sum(l["vat_amount"] for l in lines), 2)
    # The printed total decides when the OCR mixed up a line (the lines then
    # don't add up to it, and the invoice is one line with its printed VAT).
    printed = [float(m.group(1).replace(" ", "")) for m in re.finditer(r"(?<!Sub )\bTota[l!]\s+(\d{1,3}(?: \d{3})*\.\d{2}|\d+\.\d{2})", text)]
    tax = re.search(r"\bTax\s+(\d{1,3}(?: \d{3})*\.\d{2}|\d+\.\d{2})", text)
    if printed and abs(printed[-1] - total) <= 0.05:
        # Its lines' nett rounded apart: the printed total and VAT decide,
        # the cent or two on its biggest line.
        big = max(lines, key=lambda l: l["excl_amount"] + l["vat_amount"])
        sub = re.search(r"\bSub\s?Tota[l!]\s+(\d{1,3}(?: \d{3})*\.\d{2}|\d+\.\d{2})", text)
        read = (float(tax.group(1).replace(" ", "")) if tax
                else round(printed[-1] - float(sub.group(1).replace(" ", "")), 2) if sub else None)  # no "Tax" read: total less sub total
        new_vat = read if read is not None and abs(read - vat) <= 0.05 else vat
        big["vat_amount"] = round(big["vat_amount"] + new_vat - vat, 2)
        big["excl_amount"] = round(big["excl_amount"] + (printed[-1] - total) - (new_vat - vat), 2)
        total, vat = printed[-1], new_vat
    elif printed and abs(printed[-1] - total) > 0.05:
        total = printed[-1]
        vat = float(tax.group(1).replace(" ", "")) if tax else None
        lines = [{"description": None, "quantity": None, "excl_amount": round(total - (vat or 0), 2), "vat_amount": vat}]
    credit = re.search(r"credit\s*note", text, re.I) is not None
    return {"kind": "credit_note" if credit else "invoice", "reference": ref.group(1), "date": day, "amount": total, "vat": vat, "lines": lines}


def _ntb_totals_only(text):
    """A scan the OCR read too slanted for its lines (NTB's ACC122-74071) and
    its "Total" too ("Tota!", its amount before it): the largest amount, when
    another is its sub total at 15% VAT -- one line of the two."""
    vals = sorted({v for v in amounts_in(text) if v > 0})
    if not vals:
        return []
    total = vals[-1]
    for sub in vals[:-1]:
        if abs(round(sub * 1.15, 2) - total) <= 0.02:
            return [{"description": None, "quantity": None, "excl_amount": sub, "vat_amount": round(total - sub, 2)}]
    return []


# NTB's refund to the account, a till slip: "Sales Type : Refund", "Tax
# Invoice # : ACCREFUND122-3254", "2026/12/14", "Total (Incl VAT) -472.75",
# "VAT Total -61.66".
def ntb_refund(text):
    if not _ntb(text) or not re.search(r"sales\s*type\s*:?\s*refund", text, re.I):
        return None
    ref = re.search(r"#\s*:?\s*(ACCREFUND\d{2,4}-\d+)", text)
    date = re.search(r"\b(20\d{2})/(\d{2})/(\d{2})\b", text)
    total = re.search(r"Total\s*\(Incl\s*VAT\)\s*-?\s*(\d+\.\d{2})", text, re.I)
    vat = re.search(r"VAT\s*Total\s*-?\s*(\d+\.\d{2})", text, re.I)
    if not (ref and date and total):
        return None
    try:
        day = dt.date(int(date.group(1)), int(date.group(2)), int(date.group(3)))
    except ValueError:
        return None
    amount = float(total.group(1))
    v = float(vat.group(1)) if vat else None
    # Its items: "KOPPELSTUK KOMPRESSIE 4 -5 -403.75" (incl. VAT at its rate).
    rate = re.search(r"VAT\s*Rate\s*:?\s*(\d+(?:\.\d+)?)\s*%", text, re.I)
    items = []
    for line in text.splitlines():
        m = re.match(r"^(.+?)\s+-(\d+(?:\.\d+)?)\s+-(\d+\.\d{2})\s*$", line.strip())
        if rate and m and not re.match(r"(?i)\s*(sub\s*)?total", m.group(1)):
            nett = float(m.group(3))
            vat_l = round(nett * float(rate.group(1)) / (100 + float(rate.group(1))), 2)
            items.append({"description": _ntb_description(m.group(1)), "quantity": float(m.group(2)),
                          "excl_amount": round(nett - (vat_l or 0), 2), "vat_amount": vat_l})
    lines = [{"description": None, "quantity": None, "excl_amount": round(amount - (v or 0), 2), "vat_amount": v}]
    if items and v is not None:
        got = round(sum(i["excl_amount"] + i["vat_amount"] for i in items), 2)
        if abs(got - amount) < 0.005:
            lines = items
        elif got < amount:
            # A line the OCR couldn't read: the rest of the total as one more.
            rest_vat = round(v - sum(i["vat_amount"] for i in items), 2)
            lines = items + [{"description": None, "quantity": None, "excl_amount": round(amount - got - rest_vat, 2), "vat_amount": rest_vat}]
    return {"kind": "credit_note", "reference": ref.group(1), "date": day, "amount": amount, "vat": v, "lines": lines}


# BF Fuels (Frans Pieterse Oil Distributors): "Account Date Order No Order
# placed by Our Reference" over "NAN001 29/08/2026 SD0060733 . INV0059741" --
# the invoice's date and number (not the "Order Date" above it).
ACCOUNT_TABLE = re.compile(r"^\s*account\s+date\s+order\s+no\b.*\bour\s+reference\s*$", re.I)


def account_table(text):
    """(date, number) from that table; None without it."""
    lines = text.splitlines()
    for i, line in enumerate(lines[:-1]):
        if ACCOUNT_TABLE.match(line):
            d = _date_in(lines[i + 1])
            ref = re.search(r"([A-Z]{2,5}\d{4,})\s*$", lines[i + 1].strip())
            return (d, ref.group(1) if ref else None) if d else None
    return None


def guess_all(text, subject, filename, sent):
    ntb = ntb_invoice(text) or ntb_refund(text)
    if ntb:
        return {"kind": ntb["kind"], "doc_date": ntb["date"].isoformat(), "amount": ntb["amount"], "reference": ntb["reference"], "due_date": None}
    kind = guess_kind(text, subject, filename)
    table = account_table(text)
    date = (table and table[0]) or guess_date(text, kind) or sent
    if kind == "statement" and sent and date > sent:
        date = sent  # "Closing Balance as at: 30/11/2026" printed on the 19th: the balance on the day it was sent
    overdue = None
    if kind == "statement":
        overdue, due = guess_statement_due(text)
    else:
        due = None if kind == "credit_note" else guess_due_date(text)
    if due and due < date:
        due = None  # a due date before the document's date was misread: the terms decide
    amount = guess_amount(text, kind)
    if kind == "statement" and overdue is None and due is None:
        overdue, due = due_by_buckets(text, date)
    if kind == "credit_note" and amount is not None:
        amount = abs(amount)  # printed as "1 000.87-" on some
    reference = (table and table[1]) or guess_reference(text, kind, subject, filename)
    if kind == "statement" and amount is not None and _municipal(text):
        unpaid = _municipal_unpaid(text)
        overdue = unpaid if 0.005 < unpaid <= amount else None
    if kind == "invoice" and amount is not None and _carries_account(text):
        # Eskom: each bill carries the account (brought forward, payments,
        # this month, total due) -- it's a statement: the latest one is
        # what's owed, its arrears already due, the rest by the due date.
        kind = "statement"
        unpaid = _brought_forward_unpaid(text)
        overdue = unpaid if 0.005 < unpaid <= amount else None
    g = {
        "kind": kind,
        "doc_date": date.isoformat(),
        "amount": amount,
        "reference": reference,
        "due_date": _iso(due),
    }
    if overdue is not None:
        g["overdue_amount"] = overdue
    if kind in ("invoice", "credit_note") and CASH_SALE.search(text):
        g["cash_sale"] = True
        g.update(till_payment(text))
    notice = guess_notice(text)
    if notice:
        g.update(amount=None, reference=None, due_date=None, notice=notice)
    return g


# Paid at the till, not on account (VKB: "KONTANT BELASTINGFAKTUUR",
# "BETALINGSMETODE : KAART").
CASH_SALE = re.compile(r"kontant\s+belastingfaktuur|betalingsmetode\s*:\s*(kaart|kontant|card|cash)|cash\s+(tax\s+)?invoice|cash\s+sale", re.I)
# How a till slip was paid, and what was paid: "BETALINGSMETODE : KAART",
# "BEDRAG BETAALBAAR: 4065.70" (the till's rounding of TOTAAL 4065.79; on
# the last of several slips rung up together, all of theirs).
PAY_METHOD = re.compile(r"betalingsmetode\s*:?\s*(kaart|kontant|card|cash)\b", re.I)
PAID_AMOUNT = re.compile(r"bedrag\s+betaalbaar\s*:?\s*(-?\d[\d ]*\.\d\d-?)", re.I)


def till_payment(text):
    """A till slip's payment: {"paid_by": "card" / "cash", "paid_amount"}
    -- what's printed (nothing when the slip doesn't say)."""
    out = {}
    m = PAY_METHOD.search(text)
    if m:
        out["paid_by"] = "card" if m.group(1).lower() in ("kaart", "card") else "cash"
    m = PAID_AMOUNT.search(text)
    if m:
        out["paid_amount"] = _num(m.group(1).replace(" ", ""))
    return out


def guess_full(text, subject, filename, sent):
    """guess_all plus the purchases-report details (only those found)."""
    g = guess_all(text, subject, filename, sent)
    if not g.get("notice"):
        details = guess_details(text, g["kind"], g["amount"], filename)
        g["lines"] = guess_lines(text, g["kind"], g["amount"], details)
        ntb = ntb_invoice(text) or ntb_refund(text)
        if ntb:  # NTB's: its lines and VAT as read for its total
            sign = -1 if ntb["kind"] == "credit_note" else 1
            g["lines"] = [dict(l, excl_amount=sign * l["excl_amount"], vat_amount=None if l["vat_amount"] is None else sign * l["vat_amount"])
                          for l in ntb["lines"]]
            details["vat_amount"] = ntb["vat"]
        _vat_from_lines(details, g["lines"])
        g.update({k: v for k, v in details.items() if v is not None})
    return g


def _vat_from_lines(details, lines):
    """No VAT total read (Omnia): the lines' VAT."""
    if details.get("vat_amount") is None and lines and all(l["vat_amount"] is not None for l in lines):
        details["vat_amount"] = round(abs(sum(l["vat_amount"] for l in lines)), 2)


# ---------------------------------------------------------------------------
# The app (Supabase): suppliers, upload, add "to check"
# ---------------------------------------------------------------------------

# Columns added by later SQL files (sent only when there's a value).
NEWER_COLUMNS = ("overdue_amount", "vat_amount", "purchases_amount", "description", "brought_forward", "payments_received", "bill_details",
                 "cash_sale", "paid_by", "paid_amount")


class App:
    def __init__(self, dry_run=False):
        import requests

        self.requests = requests
        self.headers = _auth_headers()
        self.dry_run = dry_run

    def suppliers(self):
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/suppliers", params={"select": "id,name,email,account_no,vat_no"},
                              headers=self.headers, timeout=30)
        r.raise_for_status()
        return [dict(s, addresses=supplier_addresses(s.get("email")), files=supplier_filenames(s.get("email"))) for s in r.json()]

    def already_added(self, key):
        """In the app -- or removed there (never again: supplier_doc_ignored)."""
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_docs", params={"select": "id", "email_key": f"eq.{key}"},
                              headers=self.headers, timeout=30)
        r.raise_for_status()
        if r.json():
            return True
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_doc_ignored", params={"select": "email_key", "email_key": f"eq.{key}"},
                              headers=self.headers, timeout=30)
        if r.status_code == 404:
            return False  # suppliers_ignored_docs.sql not run yet
        r.raise_for_status()
        return bool(r.json())

    def why_added(self, key):
        """Why [key] isn't added again: in the app (and its status), or removed there."""
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_docs", params={"select": "status,kind,reference,doc_date", "email_key": f"eq.{key}"},
                              headers=self.headers, timeout=30)
        if r.ok and r.json():
            d = r.json()[0]
            where = "under To check" if d.get("status") == "to_check" else "confirmed"
            return f"already in the app, {where} ({d.get('kind')} {d.get('reference') or ''} {d.get('doc_date') or ''})".replace("  ", " ")
        return "removed in the app earlier -- remembered, so never brought back"

    def add_pages(self, key, pdf, mark):
        """The document from [key] already in the app: its PDF replaced by
        [pdf] (the invoice with its delivery note), once (marked in its notes)."""
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_docs", params={"select": "id,supplier_id,file_path,notes", "email_key": f"eq.{key}"},
                              headers=self.headers, timeout=30)
        r.raise_for_status()
        doc = (r.json() or [None])[0]
        if not doc or not doc.get("file_path") or mark in (doc.get("notes") or "") or self.dry_run:
            return False
        path = f"{doc['supplier_id']}/{uuid.uuid4()}.pdf"
        r = self.requests.post(f"{SUPABASE_URL}/storage/v1/object/{BUCKET}/{path}", data=pdf,
                               headers={**self.headers, "Content-Type": "application/pdf", "x-upsert": "false"}, timeout=120)
        r.raise_for_status()
        notes = " ".join(n for n in [doc.get("notes"), f"{mark}."] if n)
        r = self.requests.patch(f"{SUPABASE_URL}/rest/v1/supplier_docs", params={"id": f"eq.{doc['id']}"},
                                json={"file_path": path, "notes": notes}, headers={**self.headers, "Prefer": "return=minimal"}, timeout=30)
        if not r.ok:
            self.requests.delete(f"{SUPABASE_URL}/storage/v1/object/{BUCKET}/{path}", headers=self.headers, timeout=30)
            r.raise_for_status()
        self.requests.delete(f"{SUPABASE_URL}/storage/v1/object/{BUCKET}/{doc['file_path']}", headers=self.headers, timeout=30)
        # A diesel purchase already linked to the old PDF: to the new one.
        self.requests.patch(f"{SUPABASE_URL}/rest/v1/diesel_purchases", params={"invoice_file": f"eq.{doc['file_path']}"},
                            json={"invoice_file": path}, headers={**self.headers, "Prefer": "return=minimal"}, timeout=30)
        return True

    def unlinked_diesel(self, since):
        """Diesel purchases since [since] without an invoice PDF yet."""
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/diesel_purchases",
                              params={"select": "id,purchase_date,litres,supplier,invoice,invoice_no,cost,invoice_file",
                                      "purchase_date": f"gte.{since.isoformat()}", "invoice_file": "is.null"}, headers=self.headers, timeout=30)
        if r.status_code in (400, 404):
            raise RuntimeError("diesel_purchases has no invoice columns yet -- run docs/sql/diesel_invoices.sql once")
        r.raise_for_status()
        return r.json()

    def linked_invoice_files(self):
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/diesel_purchases", params={"select": "invoice_file", "invoice_file": "not.is.null"},
                              headers=self.headers, timeout=30)
        r.raise_for_status()
        return {x["invoice_file"] for x in r.json()}

    def invoices_between(self, start, end):
        """The invoices (with a PDF) dated [start]..[end], with their supplier's name."""
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_docs",
                              params=[("select", "id,supplier_id,doc_date,amount,reference,file_name,file_path,description"), ("kind", "eq.invoice"),
                                      ("file_path", "not.is.null"), ("doc_date", f"gte.{start.isoformat()}"), ("doc_date", f"lte.{end.isoformat()}")],
                              headers=self.headers, timeout=60)
        r.raise_for_status()
        docs = r.json()
        if not docs:
            return []
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/suppliers", params={"select": "id,name"}, headers=self.headers, timeout=30)
        r.raise_for_status()
        names = {s["id"]: s["name"] for s in r.json()}
        return [dict(d, supplier_name=names.get(d["supplier_id"], "")) for d in docs]

    def link_diesel_purchase(self, purchase_id, fields):
        if self.dry_run:
            return
        r = self.requests.patch(f"{SUPABASE_URL}/rest/v1/diesel_purchases", params={"id": f"eq.{purchase_id}"}, json=fields,
                                headers={**self.headers, "Prefer": "return=minimal"}, timeout=30)
        r.raise_for_status()

    def has_invoice(self, supplier, reference, doc_date=None, amount=None):
        """An invoice of this number on the supplier's account in the app (any
        status) -- or one of that date and amount without a number (emailed,
        its number not read: SRT's INV0005238 brought in twice)."""
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_docs", params={
            "select": "id", "supplier_id": f"eq.{supplier['id']}", "kind": "eq.invoice", "reference": f"eq.{reference}"},
            headers=self.headers, timeout=30)
        r.raise_for_status()
        if r.json():
            return True
        if doc_date is None or amount is None:
            return False
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_docs", params={
            "select": "id,reference", "supplier_id": f"eq.{supplier['id']}", "kind": "eq.invoice",
            "doc_date": f"eq.{doc_date}", "amount": f"eq.{amount}"},
            headers=self.headers, timeout=30)
        r.raise_for_status()
        return any(not (d.get("reference") or "").strip() for d in r.json())

    def same_doc(self, supplier, guess):
        """This supplier's document with the same kind, date, amount (and
        number) already in the app -- the same PDF sent in two emails, or one
        made from a statement before its PDF came -- or else with the same
        kind and number (a bill taken in from Xero): {id, file_name, file_path}.
        None if there isn't one."""
        if guess.get("amount") is None:
            return None
        params = {"select": "id,file_name,file_path", "supplier_id": f"eq.{supplier['id']}", "kind": f"eq.{guess['kind']}",
                  "doc_date": f"eq.{guess['doc_date']}", "amount": f"eq.{guess['amount']}"}
        if guess.get("reference"):
            params["reference"] = f"eq.{guess['reference']}"
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_docs", params=params, headers=self.headers, timeout=30)
        r.raise_for_status()
        found = r.json()
        if not found and guess.get("reference"):
            # Its number already this supplier's (taken in from Xero, or its
            # date or amount read a little differently): the same document.
            r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_docs", params={
                "select": "id,file_name,file_path", "supplier_id": f"eq.{supplier['id']}", "kind": f"eq.{guess['kind']}",
                "reference": f"ilike.{guess['reference']}"}, headers=self.headers, timeout=30)
            r.raise_for_status()
            found = r.json()
        return found[0] if found else None

    def attach_pdf(self, doc, supplier, pdf, filename, sender, sent, key):
        """Puts the PDF on a document that's in the app without one (made from
        the supplier's statement before the invoice came in). Nothing else
        about it changes: its amount, status and lines stay as they are."""
        if self.dry_run:
            return
        path = f"{supplier['id']}/{uuid.uuid4()}.pdf"
        r = self.requests.post(f"{SUPABASE_URL}/storage/v1/object/{BUCKET}/{path}", data=pdf,
                               headers={**self.headers, "Content-Type": "application/pdf", "x-upsert": "false"}, timeout=120)
        r.raise_for_status()
        r = self.requests.patch(f"{SUPABASE_URL}/rest/v1/supplier_docs", params={"id": f"eq.{doc['id']}", "file_path": "is.null"},
                                json={"file_path": path, "file_name": filename, "email_from": sender, "email_date": sent.isoformat()},
                                headers={**self.headers, "Prefer": "return=representation"}, timeout=30)
        r.raise_for_status()
        if not r.json():  # it got a PDF meanwhile: drop the upload
            self.requests.delete(f"{SUPABASE_URL}/storage/v1/object/{BUCKET}/{path}", headers=self.headers, timeout=30)

    def add(self, supplier, pdf, filename, guess, sender, subject, sent, key, note=None):
        if self.dry_run:
            return
        path = None
        if pdf:  # none for a statement read from the email's text
            path = f"{supplier['id']}/{uuid.uuid4()}.pdf"
            r = self.requests.post(f"{SUPABASE_URL}/storage/v1/object/{BUCKET}/{path}", data=pdf,
                                   headers={**self.headers, "Content-Type": "application/pdf", "x-upsert": "false"}, timeout=120)
            r.raise_for_status()
        row = {
            "supplier_id": supplier["id"],
            "kind": guess["kind"],
            "doc_date": guess["doc_date"],
            "amount": guess["amount"] or 0,
            "reference": guess["reference"],
            "file_path": path,
            "file_name": filename,
            # A statement only checks the account: in by itself, nothing to approve
            # (a bill -- Eskom's, the municipality's: invoice and statement in one -- is checked).
            "status": "confirmed" if guess["kind"] == "statement" and guess.get("purchases_amount") is None
                      and guess["amount"] is not None else "to_check",
            "email_from": sender,
            "email_subject": (subject or "")[:300],
            "email_date": sent.isoformat(),
            "email_key": key,
            "due_date": guess.get("due_date"),
            **{k: guess[k] for k in NEWER_COLUMNS if guess.get(k) is not None},
            "notes": " ".join(n for n in [
                guess.get("notice"),
                note,
                None if guess["amount"] is not None or guess.get("notice") else "Amount not found in the PDF -- type it in.",
            ] if n) or None,
        }
        r = self.requests.post(f"{SUPABASE_URL}/rest/v1/supplier_docs", json=row,
                               headers={**self.headers, "Prefer": "return=representation"}, timeout=30)
        if r.status_code == 400 and any(k in row for k in NEWER_COLUMNS):
            # The newer columns' SQL not run yet: add it without them.
            for k in NEWER_COLUMNS:
                row.pop(k, None)
            r = self.requests.post(f"{SUPABASE_URL}/rest/v1/supplier_docs", json=row,
                                   headers={**self.headers, "Prefer": "return=representation"}, timeout=30)
        if not r.ok:
            # Not added: don't leave the PDF behind.
            if path:
                self.requests.delete(f"{SUPABASE_URL}/storage/v1/object/{BUCKET}/{path}", headers=self.headers, timeout=30)
            if r.status_code == 409:
                return  # already there (another run)
            r.raise_for_status()
        try:
            self.add_lines(r.json()[0]["id"], guess.get("lines") or [])
        except RuntimeError as e:
            print(f"  NOTE: {filename} added, but {e} -- fill them in later with --fill-details.")

    def add_lines(self, doc_id, lines):
        """The document's lines for the purchases report (needs
        docs/sql/suppliers_purchases.sql; skipped quietly before that)."""
        if not lines or self.dry_run:
            return
        rows = [{"doc_id": doc_id, "line_no": n + 1, **line} for n, line in enumerate(lines)]
        r = self.requests.post(f"{SUPABASE_URL}/rest/v1/supplier_doc_lines", params={"on_conflict": "doc_id,line_no"}, json=rows,
                               headers={**self.headers, "Prefer": "return=minimal,resolution=ignore-duplicates"}, timeout=30)
        if not r.ok:
            raise RuntimeError(f"the invoice lines weren't saved ({r.status_code}: {r.text[:300]})")

    def docs_without_lines(self):
        """Documents with a PDF but no lines yet (to fill in from the PDF)."""
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_docs",
                              params={"select": "id,supplier_id,kind,amount,doc_date,reference,file_path,file_name,notes,vat_amount,description",
                                      "file_path": "not.is.null"}, headers=self.headers, timeout=60)
        r.raise_for_status()
        # Statements have no invoice lines (an Eskom bill's are read with --reread).
        docs = [d for d in r.json() if d["kind"] != "statement"]
        have = set()
        for offset in range(0, 10_000_000, 1000):  # all of them, 1000 at a time
            r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_doc_lines",
                                  params={"select": "doc_id", "order": "id", "limit": 1000, "offset": offset}, headers=self.headers, timeout=60)
            r.raise_for_status()
            have |= {x["doc_id"] for x in r.json()}
            if len(r.json()) < 1000:
                break
        return [d for d in docs if d["id"] not in have]

    def till_slips_unread(self):
        """Till slips with a PDF whose payment (card or cash, the amount
        paid) isn't read yet. [] before docs/sql/suppliers_till_paid.sql."""
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_docs",
                              params={"select": "id,file_path,file_name,reference,doc_date", "cash_sale": "is.true",
                                      "paid_by": "is.null", "file_path": "not.is.null"}, headers=self.headers, timeout=60)
        if r.status_code == 400:
            return []
        r.raise_for_status()
        return r.json()

    def docs_of(self, name_start):
        """All documents with a PDF of the suppliers whose name starts so
        (e.g. "Eskom - 8441635490"), to read again."""
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/suppliers", params={"select": "id", "name": f"ilike.{name_start}*"},
                              headers=self.headers, timeout=30)
        r.raise_for_status()
        ids = [x["id"] for x in r.json()]
        if not ids:
            return []
        r = self.requests.get(f"{SUPABASE_URL}/rest/v1/supplier_docs",
                              params={"select": "id,supplier_id,kind,amount,doc_date,reference,file_path,file_name,notes,email_date,email_subject,vat_amount,description,status",
                                      "file_path": "not.is.null", "supplier_id": f"in.({','.join(ids)})"}, headers=self.headers, timeout=60)
        r.raise_for_status()
        return r.json()

    def clear_lines(self, doc_id):
        if self.dry_run:
            return
        r = self.requests.delete(f"{SUPABASE_URL}/rest/v1/supplier_doc_lines", params={"doc_id": f"eq.{doc_id}"}, headers=self.headers, timeout=30)
        r.raise_for_status()

    def download(self, path):
        for attempt in (1, 2):  # once more if the connection drops
            try:
                r = self.requests.get(f"{SUPABASE_URL}/storage/v1/object/{BUCKET}/{path}", headers=self.headers, timeout=120)
                r.raise_for_status()
                return r.content
            except self.requests.ConnectionError:
                if attempt == 2:
                    raise

    def update_doc(self, doc_id, fields):
        if self.dry_run or not fields:
            return
        r = self.requests.patch(f"{SUPABASE_URL}/rest/v1/supplier_docs", params={"id": f"eq.{doc_id}"}, json=fields,
                                headers={**self.headers, "Prefer": "return=minimal"}, timeout=30)
        r.raise_for_status()


def fill_details(app, log=print, reread=None):
    """Reads the VAT, purchases, description and lines of the documents
    already in the app from their PDFs (as checked: kind and amount as
    confirmed). [reread]: all documents of the suppliers whose name starts
    so are read again in full -- amount, what's already due, due date and
    lines too (after a fix in reading their layout). Returns (filled, skipped)."""
    filled = skipped = 0
    for d in (app.docs_of(reread) if reread else app.docs_without_lines()):
        # A reread also takes statements read as R0.00 (the amount may be wrong).
        if "NOTICE" in (d.get("notes") or "") or d.get("amount") is None or (not reread and not d.get("amount")):
            skipped += 1
            continue
        try:
            text = read_pdf(app.download(d["file_path"]))
        except Exception as e:
            log(f"  PROBLEM reading {d.get('file_name')}: {e}")
            skipped += 1
            continue
        amount = float(d["amount"])
        fields = {}
        if reread:
            try:
                sent = dt.date.fromisoformat(d.get("email_date") or d["doc_date"])
            except ValueError:
                sent = dt.date.today()
            g = guess_all(text, d.get("email_subject") or "", d.get("file_name") or "", sent)
            if g["kind"] != d["kind"] and d.get("status") == "to_check" and g["amount"] is not None and not g.get("notice"):
                # Read as the wrong kind and not checked yet (SRT Fuel's statement taken for an invoice): the kind too.
                log(f"  {d['doc_date']} {d.get('reference') or d.get('file_name')}: {d['kind']} -> {g['kind']}")
                d = dict(d, kind=g["kind"])
                fields["kind"] = g["kind"]
                if g["kind"] == "statement":
                    fields["reference"] = g["reference"]
            if g["kind"] == d["kind"] and g["amount"] is not None and not g.get("notice"):
                amount = g["amount"]
                fields.update({"amount": amount, "due_date": g["due_date"], "doc_date": g["doc_date"]})
                if g.get("cash_sale"):
                    fields["cash_sale"] = True
                    fields.update({k: g[k] for k in ("paid_by", "paid_amount") if g.get(k) is not None})
                if d["kind"] == "statement":
                    fields["overdue_amount"] = g.get("overdue_amount")
                if g.get("reference") and (not d.get("reference") or (SAGE_NAME.match(pathlib.Path(d.get("file_name") or "").stem)
                                                                      and g["reference"] != d["reference"])):
                    fields["reference"] = g["reference"]
        details = guess_details(text, d["kind"], amount, d.get("file_name") or "")
        lines = guess_lines(text, d["kind"], amount, details)
        _vat_from_lines(details, lines)
        if not lines and not fields:
            skipped += 1
            continue
        fields.update({k: v for k, v in details.items() if v is not None and (reread or d.get(k) is None)})
        app.update_doc(d["id"], fields)
        if reread:
            app.clear_lines(d["id"])
        app.add_lines(d["id"], lines)
        if reread and fields.get("reference") and fields["reference"] != d.get("reference"):
            log(f"  {d['doc_date']} {d.get('reference') or d.get('file_name')}: number -> {fields['reference']}")
        if reread and fields.get("doc_date") and fields["doc_date"] != d["doc_date"]:
            log(f"  {d['doc_date']} {d.get('reference') or d.get('file_name')}: date -> {fields['doc_date']}")
        if reread and "amount" in fields and abs(fields["amount"] - float(d["amount"])) >= 0.01:
            log(f"  {d['doc_date']} {d.get('reference') or d.get('file_name')}: amount R{float(d['amount']):,.2f} -> R{fields['amount']:,.2f}")
        vat = sum(l["vat_amount"] or 0 for l in lines)
        log(f"  {d['doc_date']} {d.get('reference') or d.get('file_name')}: {len(lines)} line(s), VAT R{vat:,.2f}")
        filled += 1
    return filled, skipped


def fill_till_payments(app, log=print):
    """The till slips in the app whose payment isn't read yet: card or cash
    and the amount paid, from their PDFs ("unknown" when the slip doesn't
    say -- the first of several rung up together). Returns how many."""
    n = 0
    for d in app.till_slips_unread():
        try:
            pay = till_payment(read_pdf(app.download(d["file_path"])))
        except Exception as e:
            log(f"  PROBLEM reading {d.get('file_name')}: {e}")
            continue
        app.update_doc(d["id"], {"paid_by": pay.get("paid_by", "unknown"), **({"paid_amount": pay["paid_amount"]} if "paid_amount" in pay else {})})
        paid = "" if "paid_amount" not in pay else f" R{pay['paid_amount']:,.2f}"
        log(f"  Till slip {d.get('reference') or d.get('file_name')} {d.get('doc_date')}: paid by {pay.get('paid_by', 'unknown')}{paid}")
        n += 1
    return n


def email_texts(msg):
    """The email's own text (not its attachments): its HTML and plain
    versions, tags and spacing flattened."""
    import html as htmllib
    out = []
    for kind in ("html", "plain"):
        try:
            part = msg.get_body(preferencelist=(kind,))
            body = part.get_content() if part is not None else ""
        except Exception:
            body = ""
        if kind == "html":
            body = re.sub(r"(?is)<(script|style).*?</\1>", " ", body)
            body = htmllib.unescape(re.sub(r"<[^>]+>", " ", body))
        if body.strip():
            out.append(" ".join(body.split()))
    return out


# A row of open invoices typed in an email (AECI: "TJ11486 NANINI BK A1425088
# R 18,019.30 24/06/2026"): the number, then the amount and the date.
OPEN_ITEM = re.compile(r"\b([A-Z]{1,4}\d{4,})\b\s+(.{0,80}?)\s+R\s*(-?\d[\d ,]*\.\d{2})\s+(\d{1,2}/\d{1,2}/20\d{2})\b")


def open_items_in(text):
    """Invoices still open, typed in an email's text as a table, with their
    total under them: ([(ref, amount, date)], total) -- only when there are
    two or more and they add up to the total printed. None otherwise."""
    rows, end = [], 0
    for m in OPEN_ITEM.finditer(text):
        if DATE_PATTERNS[1][0].search(m.group(2)):
            continue  # ran over into the next row
        d = _date_in(m.group(4))
        amount = parse_money(m.group(3))
        if d and amount is not None:
            rows.append((m.group(1), amount, d))
            end = m.end()
    if len(rows) < 2:
        return None
    total = round(sum(a for _, a, _ in rows), 2)
    m = re.search(r"R\s*(-?\d[\d ,]*\.\d{2})", text[end:end + 200])
    if not m or abs((parse_money(m.group(1)) or 0) - total) >= 0.01:
        return None
    return rows, total


def bring_in_statement_invoices(app, supplier, text, name, key, sender, subject, sent, log=print):
    """The invoices on [supplier]'s statement that the app doesn't have:
    brought in from it, to check (no PDF yet -- the invoice's own PDF is put
    on it when it comes). Returns how many."""
    if not hasattr(app, "has_invoice"):
        return 0
    added = 0
    for inv in statement_invoices(text):
        if inv["amount"] is None or app.has_invoice(supplier, inv["reference"], inv["doc_date"], inv["amount"]):
            continue
        g = {"kind": "invoice", "doc_date": inv["doc_date"], "amount": inv["amount"], "reference": inv["reference"], "due_date": None,
             **{k: inv[k] for k in ("description", "vat_amount") if k in inv}}
        charge = inv.get("charge")
        app.add(supplier, None, f"{inv['reference']} (from the statement)", g, sender, subject, sent, f"{key}:{inv['reference']}",
                note=f"From {supplier['name']}'s statement ({name}): " + (
                    f"{inv['description'].lower()} charged on the account, no VAT." if charge else "its invoice wasn't emailed -- check the amount and VAT."))
        log(f"  {supplier['name']}: {inv['description'].lower() if charge else 'invoice'} {inv['reference']} {inv['doc_date']} R{inv['amount']:,.2f} "
            f"brought in from the statement{'' if charge else ' (to check: it was not emailed)'}.")
        added += 1
    return added


def process_message(raw, msg_id, suppliers, app, log=print):
    """Adds the PDFs of one email from a supplier. Returns how many were added."""
    msg = email.message_from_bytes(raw, policy=email.policy.default)
    sender = email.utils.parseaddr(msg.get("From", ""))[1]
    candidates = match_suppliers(sender, suppliers)
    by_file = False
    from_us = sender.lower() in SCAN_SENDERS
    if from_us:
        candidates = [s for s in suppliers if s.get("vat_no") or s.get("account_no")]
    if not candidates:
        # From no supplier's address: a supplier whose "file:" entry its PDF's name has.
        names = [(part.get_filename() or "").lower() for part in msg.iter_attachments()]
        candidates = [s for s in suppliers if any(f in n for f in s.get("files", []) for n in names)]
        by_file = True
    if not candidates:
        return 0  # not from a supplier: nothing kept
    listed = by_file or from_us or listed_sender(sender, candidates)
    try:
        sent = email.utils.parsedate_to_datetime(msg["Date"]).date()
    except (TypeError, ValueError):
        sent = dt.date.today()
    subject = str(msg.get("Subject", "") or "")
    parts = []
    texts = {}
    for n, part in enumerate(attachment_parts(msg)):
        if is_photo(part):
            continue  # a photo (a delivery note): kept with the invoice, see email_photos
        name = part.get_filename() or f"document-{n + 1}.pdf"
        # A PDF: by its type or its name; a plain file only without another kind of name (an .xls passes by).
        filename = (part.get_filename() or "").lower()
        octet = part.get_content_type() == "application/octet-stream" and (not filename or "." not in filename)
        if part.get_content_type() != "application/pdf" and not octet and not filename.endswith(".pdf"):
            if getattr(app, "dry_run", False):
                log(f"  Passed by {name} from {sender}: {part.get_content_type()}, not a PDF.")
            continue
        if IGNORE_NAMES.search(name):
            if getattr(app, "dry_run", False):
                log(f"  Passed by {name} from {sender}: its name says a leaflet or the like, not an invoice or statement.")
            continue  # a leaflet, not an invoice or statement
        if by_file and not any(f in name.lower() for c in candidates for f in c.get("files", [])):
            continue  # matched by another PDF's name: only those PDFs
        raw = part.get_payload(decode=True) or b""
        pdf = pdf_bytes(raw)
        if pdf is None or len(pdf) > MAX_PDF:
            log(f"  Skipped {name} from {sender} (not a PDF, or over 15 MB: {part.get_content_type()}, "
                f"{len(raw):,} bytes, starts {raw[:24]!r})")
            continue
        docs = documents_in(name, pdf, subject, sent)
        if len(docs) > 1:
            log(f"  {name}: {len(docs)} invoices in one PDF -- each its own document.")
        parts.extend((n, p) for n, p, _ in docs)
        texts.update({len(parts) - len(docs) + j: t for j, (_, _, t) in enumerate(docs)})

    def text_of(i):
        if i not in texts:
            texts[i] = read_pdf(parts[i][1])
        return texts[i]

    # Several PDFs in one email (Kanaan / Oorvloed: the invoice and its
    # scanned delivery note): the ones with an amount.
    priced = set()
    kinds = {}
    if len(parts) > 1:
        for i, (name, _) in enumerate(parts):
            g = guess_all(text_of(i), subject, name, sent)
            kinds[i] = g["kind"]
            if g["amount"] is not None and not g.get("notice"):
                priced.add(i)
    # The delivery note with the invoice (a scanned PDF without an amount, or
    # a photo -- SRT Fuel's for the diesel): kept as pages after the invoice's.
    notes_pdf = [i for i in range(len(parts)) if priced and i not in priced and not _tax_invoice(text_of(i))]
    photos = email_photos(msg)
    invoices = [i for i in (sorted(priced) if priced else range(len(parts)))
                if kinds.get(i, guess_kind(text_of(i), subject, parts[i][0])) == "invoice"]
    target = invoices[0] if len(invoices) == 1 and (notes_pdf or photos) else None
    extra = [x for x in [parts[i][1] for i in notes_pdf] + [image_pdf(b) for _, b in photos] if x] if target is not None else []
    added = 0
    for i, (name, pdf) in enumerate(parts):
        key = f"gmail:{msg_id}:{name}"
        with_notes = merge_pdfs(pdf, extra) if i == target else None
        if app.already_added(key):
            if with_notes and app.add_pages(key, with_notes, DN_ADDED):
                log(f"  {name}: the delivery note in the email added to its PDF in the app.")
            elif getattr(app, "dry_run", False) and hasattr(app, "why_added"):
                log(f"  {name} from {sender}: {app.why_added(key)}.")
            # A statement already in: still the invoices on it the app doesn't have.
            if statement_invoices(text_of(i)):
                t = text_of(i)
                sup = supplier_on_document(t, candidates) if from_us else pick_supplier(candidates, t, subject, name)[0]
                if sup:
                    added += bring_in_statement_invoices(app, sup, t, name, key, sender, subject, sent, log)
            continue
        text = text_of(i)
        if from_us:
            # A scan or forward from our own address: the supplier whose VAT / account number is on it.
            supplier = supplier_on_document(text, candidates)
            if supplier is None:
                log(f"  Skipped {name} from {sender}: no supplier's VAT or account number on it.")
                continue
            sure = True
        else:
            supplier, sure = pick_supplier(candidates, text, subject, name)
        if SHARED_SENDER.search(sender):
            named = [c for c in candidates if names_supplier(c, text, subject, name)]
            if not named:
                log(f"  Skipped {name} from {sender}: sent through an accounting system many companies use, "
                    f"and it doesn't name {' or '.join(c['name'] for c in candidates)}.")
                continue
            if supplier not in named:
                supplier, sure = named[0], len(named) == 1
        note = None
        other = other_account(supplier, text) if sure and len(candidates) == 1 else None
        if other:
            sure = False
            note = (f"The PDF is for account {other}, not {supplier['name']}'s ({supplier['account_no']}) -- "
                    f"another account: add it as its own supplier, with that account number.")
        elif not sure:
            note = "Could be: " + ", ".join(
                f"{c['name']}{' ' + str(c['account_no']) if c.get('account_no') else ''}" for c in candidates) + " -- check the account."
        guess = guess_full(text, subject, name, sent)
        if not listed and (guess["amount"] is None or (guess["kind"] != "statement" and not guess.get("reference"))):
            # From another address at the company (staff: letters, forms, ...):
            # only a clear invoice or statement -- an amount and a number.
            log(f"  Skipped {name} from {sender}: not clearly an invoice or statement (that address isn't on the supplier's Email).")
            continue
        tax_invoice = _tax_invoice(text)
        if guess["amount"] is None and not tax_invoice and (priced - {i} or DELIVERY_NOTE.search(name) or DELIVERY_NOTE.search(text[:2000])):
            kept = target is not None and i in notes_pdf
            log(f"  {supplier['name']}: {name} skipped -- no amount; a delivery note or the like"
                f"{' with the invoice in the same email' if priced - {i} else ''}{' (kept as a page of the invoice)' if kept else ''}.")
            continue
        letter = guess_letter(text, name)
        if letter:
            log(f"  {supplier['name']}: {name} is {letter}, not an account -- not added to the app.")
            continue
        if guess.get("notice"):
            # A disconnection notice isn't a document of the account: only said here.
            log(f"  !! {supplier['name']}: {guess['notice']} ({name}, {guess['doc_date']}) -- not added to the app; check it's paid.")
            continue
        if guess["kind"] == "statement":
            added += bring_in_statement_invoices(app, supplier, text, name, key, sender, subject, sent, log)
        twin = app.same_doc(supplier, guess)
        if twin and not twin.get("file_path") and pdf:
            app.attach_pdf(twin, supplier, pdf, name, sender, sent, key)
            log(f"  {supplier['name']}: {name} -- its PDF put on {guess['reference'] or 'the document'} already in the app "
                f"(made from the statement, without a PDF).")
            continue
        if twin:
            log(f"  {supplier['name']}: {name} is already in the app ({twin.get('file_name') or 'a document'}, from another email) -- not added again.")
            continue
        if with_notes:
            pdf = with_notes
            note = " ".join(n for n in [note, f"{DN_ADDED} ({len(extra)} page(s) after the invoice)."] if n)
        app.add(supplier, pdf, name, guess, sender, subject, sent, key, note=note)
        amount = "amount ?" if guess["amount"] is None else f"R{guess['amount']:,.2f}"
        due = f" due {guess['due_date']}" if guess.get("due_date") else ""
        if guess.get("overdue_amount"):
            due += f" (R{guess['overdue_amount']:,.2f} already due)"
        unsure = "" if sure else "  <-- " + ("" if other else "supplier not sure, ") + note
        log(f"  {supplier['name']}: {guess['kind']} {guess['reference'] or ''} {guess['doc_date']}{due} {amount} ({name}){unsure}")
        added += 1
    added += _statement_in_text(msg, msg_id, candidates, listed, subject, sender, sent, app, log)
    return added


def _tax_invoice(text):
    return re.search(r"tax\s*invoice|belastingfaktuur", text[:300], re.I) is not None


def _statement_in_text(msg, msg_id, candidates, listed, subject, sender, sent, app, log):
    """AECI: the invoices still open typed in the email (a table with their
    total) -- a statement of that day, without a PDF."""
    if not listed:
        return 0
    texts = email_texts(msg)
    found = next((x for x in map(open_items_in, texts) if x), None)
    if not found:
        return 0
    rows, total = found
    key = f"gmail:{msg_id}:text"
    if app.already_added(key):
        return 0
    supplier, _ = pick_supplier(candidates, " ".join(texts), subject, "")
    guess = {"kind": "statement", "doc_date": sent.isoformat(), "amount": total, "reference": None, "due_date": None,
             "lines": [], "description": f"Open invoices: {', '.join(r for r, _, _ in rows)}"}
    if app.same_doc(supplier, guess):
        return 0
    note = "From the email's text (no PDF): " + "; ".join(f"{r} R{a:,.2f} {d:%d/%m/%Y}" for r, a, d in rows)
    app.add(supplier, None, f"{subject or 'Email'} (text).txt", guess, sender, subject, sent, key, note=note[:900])
    log(f"  {supplier['name']}: statement in the email's text {sent} R{total:,.2f} ({len(rows)} open invoices: {subject})")
    return 1


# ---------------------------------------------------------------------------
# Diesel: the invoice (with its delivery note) put on the diesel purchase
# captured for it -- the SARS rebate report's invoice no. and cost.
# ---------------------------------------------------------------------------

DIESEL_WORD = re.compile(r"\bdiesel\b|\bd\s?50\b|\b50\s?ppm\b|\b500\s?ppm\b", re.I)
DIESEL_NOTE = re.compile(r"\b(?:FDN|DN)\s*[-:#]?\s*(\d{3,})\b|delivery[ \t]*note[ \t]*(?:no\.?|number|nr\.?)?[ \t]*[:#]?[ \t]*([A-Z]{0,4}\d{3,})", re.I)
# A fuel supplier by its name.
FUEL_NAME = re.compile(r"fuel|diesel|petrol|oil|engen|shell|sasol|caltex|astron|\bbp\b|total", re.I)


def _digits(text):
    return re.sub(r"\D", "", str(text or "")).lstrip("0")


def diesel_on(text, amount=None):
    """The diesel on an invoice: {litres, delivery_note, cost} (litres None
    if not read; cost the diesel's, discounts included, when there's more on
    it); None when it's not for diesel."""
    if not DIESEL_WORD.search(text or ""):
        return None
    items = next((x for x in (r(text) for r in (sage_one_lines, price_ex_lines, item_lines, sage_rate_lines, net_price_lines, novon_lines)) if x), [])
    fuel = [i for i in items if DIESEL_WORD.search(i["description"] or "") and i["quantity"]]
    litres = sum(i["quantity"] for i in fuel) or None
    if litres is None:
        m = re.search(r"\bdiesel\b[^\n]*?(\d[\d ,]*(?:\.\d+)?)\s*(?:l|lt|ltr|litres?|liters?)\b", text, re.I)
        litres = float(re.sub(r"[ ,]", "", m.group(1))) if m else None
    other = [i for i in items if i not in fuel and not re.search(r"discount|korting|rounding|afronding", i["description"] or "", re.I)]
    cost = amount
    if other and fuel:
        off = sum(i["excl_amount"] + (i["vat_amount"] or 0) for i in items if i not in fuel and i not in other)
        cost = round(sum(i["excl_amount"] + (i["vat_amount"] or 0) for i in fuel) + off, 2)
    m = DIESEL_NOTE.search(text)
    note = None if not m else re.sub(r"[^A-Z0-9]", "", m.group(0).upper()) if m.group(1) else m.group(2).upper()
    return {"litres": litres, "delivery_note": note, "cost": cost}


def link_diesel(app, log=print, today=None, days=150):
    """Each diesel purchase (captured on the phone) without its invoice yet:
    the supplier's invoice for it -- the same delivery note number, else the
    same litres within 3 days -- put on it (invoice no., cost, the PDF with
    the delivery note). Either may come first: done on every run."""
    today = today or dt.date.today()
    purchases = app.unlinked_diesel(today - dt.timedelta(days=days))
    if not purchases:
        return 0
    when = {p["id"]: dt.date.fromisoformat(p["purchase_date"]) for p in purchases}
    docs = app.invoices_between(min(when.values()) - dt.timedelta(days=7), max(when.values()) + dt.timedelta(days=7))
    used = app.linked_invoice_files()
    infos = {}

    def info(d):
        if d["id"] not in infos:
            try:
                infos[d["id"]] = diesel_on(read_pdf(app.download(d["file_path"])), float(d["amount"] or 0) or None)
            except Exception as e:
                log(f"  PROBLEM reading {d.get('file_name')}: {e}")
                infos[d["id"]] = None
        return infos[d["id"]]

    linked = 0
    for p in sorted(purchases, key=lambda p: p["purchase_date"]):
        day = when[p["id"]]
        dn = _digits(p.get("invoice"))
        by_supplier = (p.get("supplier") or "").strip()

        def maybe(d):
            name = d.get("supplier_name") or ""
            return (DIESEL_WORD.search(d.get("description") or "") or FUEL_NAME.search(name)
                    or (by_supplier and names_supplier({"name": by_supplier}, name)))

        found = {0: [], 1: []}
        for d in docs:
            gap = abs((dt.date.fromisoformat(d["doc_date"]) - day).days)
            if d["file_path"] in used or gap > 7 or not maybe(d):
                continue
            x = info(d)
            if not x:
                continue
            if dn and len(dn) >= 3 and _digits(x["delivery_note"]) == dn:
                found[0].append((d, x))
            elif gap <= 3 and x["litres"] and abs(x["litres"] - float(p["litres"])) <= max(20, 0.01 * float(p["litres"])) \
                    and not (dn and x["delivery_note"]):
                found[1].append((d, x))
        best = found[0] or found[1]
        what = f"{p['purchase_date']} {float(p['litres']):,.0f} L{' (delivery note ' + p['invoice'] + ')' if p.get('invoice') else ''}"
        if len(best) > 1:
            log(f"  Diesel {what}: {len(best)} invoices could be it ({', '.join(d.get('reference') or d['file_name'] for d, _ in best)}) -- not linked; "
                f"type the delivery note number on the purchase.")
            continue
        if not best:
            continue
        d, x = best[0]
        fields = {"invoice_file": d["file_path"]}
        if not p.get("invoice_no"):
            fields["invoice_no"] = d.get("reference") or d.get("file_name")
        if p.get("cost") is None and x["cost"]:
            fields["cost"] = x["cost"]
        if not p.get("invoice") and x["delivery_note"]:
            fields["invoice"] = x["delivery_note"]
        app.link_diesel_purchase(p["id"], fields)
        used.add(d["file_path"])
        log(f"  Diesel {what}: invoice {fields.get('invoice_no') or p.get('invoice_no')} from {d.get('supplier_name')}"
            f"{' R' + format(x['cost'], ',.2f') if x['cost'] else ''} put on it (with its delivery note for the SARS rebate).")
        linked += 1
    return linked


def add_pdf(path, app, supplier_name=None, log=print):
    """A PDF from this PC (not by email -- e.g. a bill downloaded from
    Eskom's website): added to the supplier as "to check" like the emailed
    ones. The supplier: [supplier_name] (its start), else the one whose
    account number or name is in the PDF. Returns True when added."""
    import hashlib

    path = pathlib.Path(path)
    pdf = path.read_bytes()
    if not pdf.startswith(b"%PDF"):
        log(f"PROBLEM: {path.name} isn't a PDF.")
        return False
    suppliers = app.suppliers()
    if supplier_name:
        candidates = suppliers_named(supplier_name, suppliers)
    else:
        candidates = suppliers
    if not candidates:
        log(f'PROBLEM: no supplier called "{supplier_name}" in the app.')
        return False
    text = read_pdf(pdf)
    supplier, sure = pick_supplier(candidates, text, "", path.name)
    if not sure and len(candidates) > 1:
        log(f'PROBLEM: not sure which supplier {path.name} is for -- add --supplier "the supplier\'s name".')
        return False
    added = False
    for name, doc_pdf, doc_text in documents_in(path.name, pdf):
        key = "file:" + hashlib.sha256(doc_pdf).hexdigest()[:32] + ("" if name == path.name else f":{name}")
        if app.already_added(key):
            log(f"{name} is already in the app.")
            continue
        guess = guess_full(doc_text, "", name, dt.date.today())
        if guess_letter(doc_text, name):
            log(f"  {supplier['name']}: {name} is {guess_letter(doc_text, name)}, not an account -- not added to the app.")
            continue
        if guess.get("notice"):
            log(f"  !! {supplier['name']}: {guess['notice']} ({name}) -- not added to the app; check it's paid.")
            continue
        app.add(supplier, doc_pdf, name, guess, "", f"Added from {path.name}", dt.date.today(), key)
        amount = "amount ?" if guess["amount"] is None else f"R{guess['amount']:,.2f}"
        log(f"  {supplier['name']}: {guess['kind']} {guess['reference'] or ''} {guess['doc_date']} {amount} ({name})"
            f"{' -- would be added' if app.dry_run else ' -- added to check in the app'}")
        added = True
    return added


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--days", type=int, default=60, help="How far back to look in Gmail (default 60 days).")
    parser.add_argument("--since", type=dt.date.fromisoformat, metavar="YYYY-MM-DD",
                        help="Look at emails from this date on (instead of --days), e.g. 2026-03-01.")
    parser.add_argument("--rescan", action="store_true", help="Check emails again even if an earlier run already handled them.")
    parser.add_argument("--dry-run", action="store_true", help="Only show what would be added; change nothing.")
    parser.add_argument("--show", metavar="PDF", help="Only show the text read from this PDF and what was found in it.")
    parser.add_argument("--fill-details", action="store_true",
                        help="Read the VAT and invoice lines of the documents already in the app from their PDFs (no Gmail).")
    parser.add_argument("--reread", metavar="SUPPLIER",
                        help='With --fill-details: read ALL documents of the suppliers whose name starts so again in full, e.g. "Eskom - 8441635490".')
    parser.add_argument("--add-pdf", metavar="PDF",
                        help="Add a PDF from this PC (not by email), e.g. a bill downloaded from Eskom's website.")
    parser.add_argument("--supplier", help='With --add-pdf or --file: the supplier (the start of its name), e.g. "Eskom - 6426721839". '
                                           'Otherwise: only these suppliers\' emails this run, comma-separated, e.g. --supplier "SRT,BF".')
    parser.add_argument("--file", metavar="TEXT",
                        help='This run only: PDFs whose name has TEXT are --supplier\'s, whoever sent them (as "file: TEXT" in its '
                             'Email field), e.g. --file "NTB Invoice" --supplier NTB.')
    parser.add_argument("--link-diesel", action="store_true",
                        help="Only put the diesel invoices already in the app on their diesel purchases (no Gmail; also done on every run).")
    args = parser.parse_args()
    sys.stdout.reconfigure(line_buffering=True)

    if args.link_diesel:
        try:
            n = link_diesel(App(dry_run=args.dry_run))
        except Exception as e:
            print(f"PROBLEM: {e}")
            return 1
        print(f"Done: {n} diesel purchase(s) {'would get' if args.dry_run else 'got'} their invoice and delivery note.")
        return 0

    if args.add_pdf:
        if not pathlib.Path(args.add_pdf).is_file():
            print(f"No such file: {args.add_pdf}")
            return 1
        try:
            return 0 if add_pdf(args.add_pdf, App(dry_run=args.dry_run), args.supplier) else 1
        except Exception as e:
            print(f"PROBLEM: {e}")
            return 1

    if args.fill_details or args.reread:  # --reread alone means --fill-details --reread
        try:
            filled, skipped = fill_details(App(dry_run=args.dry_run), reread=args.reread)
        except Exception as e:
            print(f"PROBLEM: {e} -- was docs/sql/suppliers_purchases.sql run?")
            return 1
        print(f"Done: {filled} document(s) {'would be ' if args.dry_run else ''}filled in, {skipped} without lines (statements, notices, scans).")
        return 0

    if args.show:
        path = pathlib.Path(args.show)
        if not path.is_file():
            print(f"No such file: {path}\nSave the PDF from Gmail first, then give its real place, e.g.\n"
                  f'  py scripts\\fetch_supplier_docs.py --show "%USERPROFILE%\\Downloads\\{path.name}"')
            return 1
        text = read_pdf(path.read_bytes())
        print(text or "(no text in this PDF -- a scan or a printed copy; the amount must be typed in)")
        print("-" * 60)
        g = guess_full(text, "", path.name, dt.date.today())
        lines = g.pop("lines", [])
        print(g)
        for line in lines:
            print("   ", line)
        return 0

    app = App(dry_run=args.dry_run)
    try:
        suppliers = app.suppliers()
        if args.file:
            # This run only: PDFs named so are this supplier's (as "file: ..." in its Email field).
            match = suppliers_named(args.supplier, suppliers)
            if len(match) != 1:
                print(f'PROBLEM: --file needs --supplier naming one supplier (the start of its name, a word in it, or its initials); '
                      f'{len(match)} match "{args.supplier or ""}"' + (": " + ", ".join(s["name"] for s in match) if match else "") + ".")
                if not match:
                    print("  The suppliers in the app: " + ", ".join(sorted(s["name"] for s in suppliers)))
                return 1
            match[0]["files"] = [*match[0]["files"], args.file.strip().lower()]
            suppliers = match  # only that supplier this run
        elif args.supplier:
            # Only these suppliers this run (a --rescan of one supplier, not everyone's old emails).
            names = [n.strip() for n in args.supplier.split(",") if n.strip()]
            missing = [n for n in names if not suppliers_named(n, suppliers)]
            if missing:
                print(f'PROBLEM: no supplier named "{", ".join(missing)}". The suppliers in the app: ' + ", ".join(sorted(s["name"] for s in suppliers)))
                return 1
            chosen = {s["id"]: s for n in names for s in suppliers_named(n, suppliers)}
            suppliers = list(chosen.values())
            print("Only: " + ", ".join(s["name"] for s in suppliers))
        SCAN_SENDERS.update(load_scan_senders())
        if SCAN_SENDERS and not args.file:
            print(f"Scans from {len(SCAN_SENDERS)} address(es) of ours (scan_senders.txt): to the supplier whose VAT number is on them.")
        suppliers = [s for s in suppliers if s["addresses"] or s["files"] or (SCAN_SENDERS and (s.get("vat_no") or s.get("account_no")))]
    except Exception as e:
        print(f"PROBLEM: could not read the suppliers from the app ({e}). Was docs/sql/suppliers.sql run?")
        return 1
    if not suppliers:
        print("No supplier has an email address in the app yet -- nothing to look for.")
        return 0

    try:
        handled = set(json.loads(SEEN_FILE.read_text(encoding="utf-8")))
    except (OSError, ValueError):
        handled = set()
    # --rescan: these emails checked again; the others stay handled.
    seen = set() if args.rescan else set(handled)

    added = already = failed = 0
    gmail = None
    try:
        # Read-only: nothing in Gmail is changed.
        gmail = open_gmail()
        ids = gmail.search(gmail_query(suppliers, args.days, args.since))
        when = f"since {args.since.isoformat()}" if args.since else f"in the last {args.days} days"
        print(f"{len(ids)} email(s) with PDFs from {len(suppliers)} supplier(s) {when}.")
        for msg_id in ids:
            if msg_id in seen:
                already += 1
                continue
            try:
                added += process_message(gmail.fetch(msg_id), msg_id, suppliers, app)
                if not args.dry_run:
                    seen.add(msg_id)
            except Exception as e:
                failed += 1
                print(f"  PROBLEM with an email ({e}) -- it will be tried again next run.")
    except GmailProblem as e:
        print(f"PROBLEM: {e}")
        return 1
    finally:
        if gmail:
            gmail.close()
        if not args.dry_run:
            SEEN_FILE.write_text(json.dumps(sorted(seen | handled)), encoding="utf-8")

    what = "would be added" if args.dry_run else "added to the app to check"
    print(f"Done: {added} PDF(s) {what}, {already} email(s) already handled, {failed} problem(s).")
    try:
        n = link_diesel(app)
        if n:
            print(f"Diesel: {n} purchase(s) {'would get' if args.dry_run else 'got'} their invoice and delivery note.")
    except Exception as e:
        print(f"Diesel invoices not linked: {e}")
    try:
        n = fill_till_payments(app)
        if n:
            print(f"Till slips: {n} {'would get' if args.dry_run else 'got'} how they were paid (card or cash).")
    except Exception as e:
        print(f"Till slips' payment not read: {e}")
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
