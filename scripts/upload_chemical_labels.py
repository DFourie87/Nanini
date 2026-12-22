"""Puts the chemical labels in "Chemical List" on the chemicals in the hub.

Each label PDF goes to the "agro-labels" store and is linked to the
chemical it is for (by its file name: the chemical's name in it) -- every pack size ("Bravo 720 SC - 20 L", "... - 5 L").
Tapping the chemical in the shed then opens its label. Another maker's
product of the same kind (Metribuzin-480SC, Paraquat-200SL, Allbuff-484SL)
is left out. A chemical that already has a label keeps it,
unless --replace. Safe to run again.

    cd C:\\Claude
    py scripts\\upload_chemical_labels.py --dry-run     (only shows what goes where)
    py scripts\\upload_chemical_labels.py
    py scripts\\upload_chemical_labels.py "D:\\Some folder" --replace

Needs docs/sql/production_labels.sql run in Supabase first.
"""
import argparse
import re
import sys
import time
import uuid
from pathlib import Path

import requests

from import_sales_report import SUPABASE_URL, _auth_headers

BUCKET = "agro-labels"
ROOT = Path(__file__).resolve().parent.parent
DEFAULT_FOLDER = ROOT / "Chemical List"

# The label's file name (a part of it) -> the products it is for: a pattern
# on the product name (lower case), a pattern that rules a name out, and
# whether only chemicals (False: a fertilizer-group product, any kind).
LABELS = [
    ("acclima", r"acclima", None, True),
    ("ace 750", r"^ace 750", None, True),
    ("actara", r"^actara", None, True),
    ("metribuzin", r"^ag.?metribuzin", None, True),
    ("agadi", r"agadi", None, True),
    ("alexin", r"alexin", None, False),
    ("allbuff", r"^allbuff$", None, True),
    ("methamidofos", r"^methamidophos", None, True),
    ("alvuran", r"alvuran", None, True),
    ("amicor", r"amicor", None, True),
    ("amistar_top", r"amistar.*top", None, True),
    ("amistar_commercial", r"amistar", r"top", True),
    ("antracol", r"antracol", None, True),
    ("aqua-right", r"aqua.?right", None, True),
    ("aroxy", r"aroxy", None, True),
    ("sipermetrin", r"sipermetrin", None, True),
    ("biocult", r"biocult", None, False),
    ("blist-a-sist", r"blist", None, True),
    ("bravo", r"bravo", None, True),
    ("paraquat", r"^adama paraquat", None, True),
    ("abamectin", r"^adama abamectin", None, True),
    ("agil_100", r"^agil", None, True),
    ("abashield", r"abashield", None, True),
    ("acephate", r"^acephate", None, True),
    ("apex", r"^apex", None, True),
    ("avocet", r"avocet", None, True),
]


def call(method, url, **kw):
    """requests.<method>, tried again (4 times, waiting longer each time) when
    the connection drops -- Supabase sometimes closes it mid-run."""
    for attempt in range(4):
        try:
            return requests.request(method, url, **kw)
        except (requests.ConnectionError, requests.Timeout):
            if attempt == 3:
                raise
            time.sleep(2 ** (attempt + 1))


def rule_for(pdf_name):
    n = pdf_name.lower()
    for rule in LABELS:
        if rule[0] in n:
            return rule
    return None


def products_for(rule, products):
    _, pattern, not_pattern, chemical_only = rule
    out = []
    for p in products:
        name = p["name"].lower()
        if chemical_only and p["kind"] != "chemical":
            continue
        if name.endswith("-za"):
            continue
        if re.search(pattern, name) and not (not_pattern and re.search(not_pattern, name)):
            out.append(p)
    return out


def link(p, pdf, data, headers):
    """Uploads [data] as [p]'s label and links it (the label it had goes)."""
    path = f"{p['id']}/{uuid.uuid4()}.pdf"
    up = call("POST", f"{SUPABASE_URL}/storage/v1/object/{BUCKET}/{path}", data=data,
              headers={**headers, "Content-Type": "application/pdf", "x-upsert": "true"}, timeout=180)
    if up.status_code in (400, 404) and "not found" in up.text.lower():
        sys.exit("The label store isn't there yet: run docs/sql/production_labels.sql in Supabase first.")
    up.raise_for_status()
    res = call("PATCH", f"{SUPABASE_URL}/rest/v1/agro_products", params={"id": f"eq.{p['id']}"},
               json={"label_path": path, "label_name": pdf.name},
               headers={**headers, "Prefer": "return=minimal"}, timeout=30)
    if not res.ok:
        call("DELETE", f"{SUPABASE_URL}/storage/v1/object/{BUCKET}/{path}", headers=headers, timeout=30)
        res.raise_for_status()
    old = p.get("label_path")
    if old:  # the label it had (with --replace): no longer used
        call("DELETE", f"{SUPABASE_URL}/storage/v1/object/{BUCKET}/{old}", headers=headers, timeout=30)
    p["label_path"] = path


# Formulation codes and the like: not enough to tell a chemical by.
_NOT_A_NAME = {"sc", "ec", "ew", "wg", "wdg", "wp", "sp", "sl", "se", "cs", "gr", "sg", "ws", "me", "od", "za",
               "ghs", "label", "english", "eng", "final", "pdf", "ov", "commercial"}


def _key(text):
    return re.sub(r"[^a-z0-9]", "", text.lower())


def match_by_name(pdf_name, products):
    """The chemicals a label not in LABELS is for, by name: the most of the
    chemical's name (its words in a row, spaces and dashes aside) found in
    the file name -- "Rappid K GHS Final.pdf" -> Rappid K, "Label_Harvest_
    Difenoconazole_250.pdf" -> Harvest Difenoconazole 250 EC. A whole name
    beats part of one; a part needs a real word in it (not "SC", "EC" ...).
    Nothing that fits: []."""
    fk = _key(Path(pdf_name).stem)
    best, best_score = [], None
    for p in products:
        if p["kind"] != "chemical":
            continue
        words = [w for w in re.split(r"[^a-z0-9]+", p["name"].lower()) if w]
        found = None
        for n in range(len(words), 0, -1):
            for i in range(len(words) - n + 1):
                run = words[i:i + n]
                k = "".join(run)
                whole = n == len(words) and len(k) >= 5  # "Flo-Gyp": the whole name, short words
                if len(k) >= 4 and k in fk and (whole or any(len(w) >= 4 and w.isalpha() and w not in _NOT_A_NAME for w in run)):
                    found = (n == len(words), len(k))
                    break
            if found:
                break
        if found is None:
            continue
        if best_score is None or found > best_score:
            best, best_score = [p], found
        elif found == best_score:
            best.append(p)
    return best


def main(argv=None):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("folder", nargs="?", default=str(DEFAULT_FOLDER))
    ap.add_argument("--dry-run", action="store_true", help="only show what goes where")
    ap.add_argument("--replace", action="store_true", help="also replace labels already on a chemical")
    args = ap.parse_args(argv)

    folder = Path(args.folder)
    pdfs = sorted(p for p in folder.glob("*") if p.suffix.lower() == ".pdf")
    if not pdfs:
        sys.exit(f"No PDFs in {folder}")

    headers = _auth_headers()
    r = call("GET", f"{SUPABASE_URL}/rest/v1/agro_products", params={"select": "id,name,kind,label_path"}, headers=headers, timeout=30)
    if r.status_code == 400 and "label_path" in r.text:
        sys.exit("Run docs/sql/production_labels.sql in Supabase first.")
    r.raise_for_status()
    products = r.json()

    linked = kept = 0
    no_rule, no_product, failed = [], [], []
    for pdf in pdfs:
        rule = rule_for(pdf.name)
        targets = products_for(rule, products) if rule else match_by_name(pdf.name, products)
        if rule is None and not targets:
            no_rule.append(pdf.name)
            continue
        if not targets:
            no_product.append(pdf.name)
            continue
        todo = [p for p in targets if args.replace or not p.get("label_path")]
        for p in targets:
            if p not in todo:
                print(f"  {p['name']}: has a label already (kept)")
                kept += 1
        if not todo:
            continue
        print(f"{pdf.name} -> " + ", ".join(p["name"] for p in todo))
        if args.dry_run:
            linked += len(todo)
            continue
        data = pdf.read_bytes()
        for p in todo:
            try:
                link(p, pdf, data, headers)
                linked += 1
            except requests.RequestException as e:  # this one failed: say so, go on
                failed.append(f"{pdf.name} -> {p['name']} ({e.__class__.__name__})")

    verb = "would get" if args.dry_run else "got"
    print(f"\n{linked} chemicals {verb} their label; {kept} kept the label they had.")
    if no_product:
        print("No chemical in the hub for these labels (check the names):")
        for n in no_product:
            print(f"  {n}")
    if failed:
        print("Not saved (the connection dropped) -- run this again, it does only these:")
        for n in failed:
            print(f"  {n}")
    if no_rule:
        print("No chemical found by its name for these labels (send the list):")
        for n in no_rule:
            print(f"  {n}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
