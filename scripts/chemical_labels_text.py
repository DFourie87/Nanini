"""The text of every chemical label in a folder, in one file to send.

    cd C:\\Claude
    py scripts\\chemical_labels_text.py                 (the "Chemical List" folder)
    py scripts\\chemical_labels_text.py "D:\\Some folder"

Reads each PDF in the folder (and its sub-folders) and writes
labels_text.txt in that folder: one block per label, the dot leaders and
extra spaces taken out so it stays small. Send that one file; the label
details (manufacturer, registration no., active ingredient, crops,
withholding per crop, re-entry) are then filled in from it.

A scanned label (a picture, no text in it) is listed at the end: those
still need to be sent as PDFs.

    py scripts\\chemical_labels_text.py --rates

writes labels_rates.txt instead: only the pages with the application
rates, the tables row by row ("crop | pest | rate | remarks") and the
other pages with their columns kept apart, so each crop, pest and rate
can be read off the label.

Needs pdfplumber (pip install pdfplumber), as the other scripts.
"""

import re
import sys
from pathlib import Path

import pdfplumber

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_FOLDER = ROOT / "Chemical List"
OUT_NAME = "labels_text.txt"
RATES_NAME = "labels_rates.txt"


def tidy(text: str) -> str:
    """The label's text without dot leaders, repeated spaces or empty lines."""
    text = re.sub(r"[.\u2026_]{4,}", " ... ", text)
    text = re.sub(r"[ \t\u00a0]+", " ", text)
    lines = [line.strip() for line in text.splitlines()]
    return "\n".join(line for line in lines if line)


def label_text(pdf: Path) -> str:
    with pdfplumber.open(pdf) as doc:
        return tidy("\n".join(page.extract_text() or "" for page in doc.pages))


RATE = re.compile(
    r"\d\s*(?:m[l\u2113]|\u2113|l|g|kg|cc)\s*(?:/|per)\s*(?:ha|100|plant|tree|vine|m|seedling)",
    re.I,
)


def _cell(c) -> str:
    return re.sub(r"\s+", " ", (c or "").replace("\n", " ")).strip()


def _layout(page) -> str:
    """The page's text with its columns where they are on the page; spaces
    beyond the first two kept as they are, so a table's columns line up."""
    text = page.extract_text(layout=True) or ""
    lines = [line.rstrip() for line in text.splitlines()]
    out, blank = [], False
    for line in lines:
        if not line.strip():
            if not blank:
                out.append("")
            blank = True
            continue
        blank = False
        out.append(line)
    return "\n".join(out).strip("\n")


def _two_columns(page) -> bool:
    """Text set in two columns: hardly a word crosses the middle and
    both halves have text."""
    words = page.extract_words()
    if len(words) < 40:
        return False
    mid = page.width / 2
    across = sum(1 for w in words if w["x0"] < mid - 2 and w["x1"] > mid + 2)
    left = sum(1 for w in words if w["x1"] <= mid)
    right = sum(1 for w in words if w["x0"] >= mid)
    return across <= len(words) * 0.02 and left > 15 and right > 15


def rates_text(pdf: Path) -> str:
    """The pages with application rates: tables row by row, other text with
    its columns kept apart."""
    parts = []
    with pdfplumber.open(pdf) as doc:
        for n, page in enumerate(doc.pages, 1):
            plain = page.extract_text() or ""
            if not RATE.search(plain):
                continue
            rows = []
            for table in page.extract_tables():
                for row in table:
                    cells = [_cell(c) for c in row]
                    if any(cells):
                        rows.append(" | ".join(cells))
            if rows and RATE.search("\n".join(rows)):
                parts.append(f"--- page {n} (table)\n" + "\n".join(rows))
                continue
            if _two_columns(page):
                mid = page.width / 2
                for side, box in (("left", (0, 0, mid, page.height)), ("right", (mid, 0, page.width, page.height))):
                    half = _layout(page.crop(box))
                    if half.strip():
                        parts.append(f"--- page {n} ({side} column)\n{half}")
            else:
                parts.append(f"--- page {n}\n{_layout(page)}")
    return "\n".join(parts)


def main(argv: list[str]) -> int:
    rates = "--rates" in argv
    argv = [a for a in argv if a != "--rates"]
    folder = Path(argv[1]) if len(argv) > 1 else DEFAULT_FOLDER
    if not folder.is_dir():
        print(f"No folder {folder}")
        return 1
    pdfs = sorted(p for p in folder.rglob("*") if p.suffix.lower() == ".pdf")
    if not pdfs:
        print(f"No PDFs in {folder}")
        return 1
    blocks, scanned, failed = [], [], []
    for pdf in pdfs:
        name = pdf.relative_to(folder).as_posix()
        try:
            text = label_text(pdf)
            if len(text) >= 200 and rates:
                text = rates_text(pdf) or "(no rates found on this label)"
            elif len(text) < 200:
                scanned.append(name)
                continue
        except Exception as e:  # a damaged or locked PDF: say so, go on
            failed.append(f"{name} ({e})")
            continue
        blocks.append(f"===== LABEL: {name}\n{text}\n")
    out = folder / (RATES_NAME if rates else OUT_NAME)
    tail = []
    if scanned:
        tail.append("===== NO TEXT (scanned -- send these as PDFs):\n" + "\n".join(scanned))
    if failed:
        tail.append("===== COULD NOT BE READ:\n" + "\n".join(failed))
    out.write_text("\n".join(blocks + tail) + "\n", encoding="utf-8")
    print(f"{len(blocks)} labels -> {out} ({out.stat().st_size // 1024} KB)")
    if scanned:
        print(f"{len(scanned)} scanned (no text): send these as PDFs:")
        for s in scanned:
            print(f"  {s}")
    if failed:
        print(f"{len(failed)} could not be read:")
        for f in failed:
            print(f"  {f}")
    print(f"Send {out.name}.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
