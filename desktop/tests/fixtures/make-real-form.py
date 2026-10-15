"""A realistic BISU blank form (Word): logo header, title, label lines with
underscored blanks, a bordered table with fixed column widths, a signature
block and the official footer. Used for phone preview and template-fill tests.
    python tests/fixtures/make-real-form.py <out.docx> [--filled]
"""
import sys
from pathlib import Path
from docx import Document
from docx.enum.table import WD_TABLE_ALIGNMENT
from docx.enum.text import WD_ALIGN_PARAGRAPH
from docx.shared import Pt, Cm

out = Path(sys.argv[1])
seal = Path(__file__).resolve().parents[2] / "public" / "app-icon.png"

doc = Document()
section = doc.sections[0]
section.page_width, section.page_height = Cm(21.59), Cm(33.02)  # long bond
section.left_margin = section.right_margin = Cm(2)

header = section.header.paragraphs[0]
header.alignment = WD_ALIGN_PARAGRAPH.CENTER
if seal.exists():
    import io
    from PIL import Image
    small = io.BytesIO()
    Image.open(seal).convert("RGB").resize((160, 160)).save(small, "PNG")
    small.seek(0)
    header.add_run().add_picture(small, width=Cm(1.6))
for line, size, bold in [
    ("Republic of the Philippines", 9, False),
    ("BOHOL ISLAND STATE UNIVERSITY", 12, True),
    ("Balilihan Campus", 9, False),
]:
    p = section.header.add_paragraph()
    p.alignment = WD_ALIGN_PARAGRAPH.CENTER
    r = p.add_run(line)
    r.font.size, r.bold = Pt(size), bold

footer = section.footer.paragraphs[0]
r = footer.add_run("F-AQA-QAS-022  |  Rev. 0  |  11/05/24  |  Page 1 of 1")
r.font.size = Pt(8)

t = doc.add_paragraph()
t.alignment = WD_ALIGN_PARAGRAPH.CENTER
r = t.add_run("REQUEST SLIP")
r.bold, r.font.size = True, Pt(14)

for label in ["Name", "Office / College", "Purpose", "Date requested"]:
    p = doc.add_paragraph()
    p.add_run(f"{label}: ").bold = True
    p.add_run("_" * 48)

doc.add_paragraph()
table = doc.add_table(rows=4, cols=3)
table.style = "Table Grid"
table.alignment = WD_TABLE_ALIGNMENT.CENTER
widths = [Cm(1.5), Cm(10), Cm(5)]
for i, h in enumerate(["No.", "Document requested", "Copies"]):
    table.rows[0].cells[i].text = h
for row in table.rows:
    for i, w in enumerate(widths):
        row.cells[i].width = w
for n in range(1, 4):
    table.rows[n].cells[0].text = str(n)

doc.add_paragraph()
sig = doc.add_table(rows=2, cols=2)
sig.rows[0].cells[0].text = "Requested by:"
sig.rows[0].cells[1].text = "Received by:"
sig.rows[1].cells[0].text = "Signature over printed name"
sig.rows[1].cells[1].text = "Signature over printed name"

doc.save(out)
print(out)
