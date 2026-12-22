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

Needs pdfplumber (pip install pdfplumber), as the other scripts.
"""

import re
import sys
from pathlib import Path

import pdfplumber

ROOT = Path(__file__).resolve().parent.parent
DEFAULT_FOLDER = ROOT / "Chemical List"
OUT_NAME = "labels_text.txt"


def tidy(text: str) -> str:
    """The label's text without dot leaders, repeated spaces or empty lines."""
    text = re.sub(r"[.\u2026_]{4,}", " ... ", text)
    text = re.sub(r"[ \t\u00a0]+", " ", text)
    lines = [line.strip() for line in text.splitlines()]
    return "\n".join(line for line in lines if line)


def label_text(pdf: Path) -> str:
    with pdfplumber.open(pdf) as doc:
        return tidy("\n".join(page.extract_text() or "" for page in doc.pages))


def main(argv: list[str]) -> int:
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
        except Exception as e:  # a damaged or locked PDF: say so, go on
            failed.append(f"{name} ({e})")
            continue
        if len(text) < 200:
            scanned.append(name)
            continue
        blocks.append(f"===== LABEL: {name}\n{text}\n")
    out = folder / OUT_NAME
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
    print(f"Send {OUT_NAME}.")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
