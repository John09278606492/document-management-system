"""A photo-like scan of a filled-in Request Slip (the paper copy of the form
made by make-real-form.py), for OCR and template-fill tests.
    python tests/fixtures/make-filled-scan.py <out.jpg> [--code F-AQA-QAS-022]
"""
import random
import sys
from PIL import Image, ImageDraw, ImageFilter, ImageFont

out = sys.argv[1]
code = sys.argv[sys.argv.index("--code") + 1] if "--code" in sys.argv else "F-AQA-QAS-022"
W, H = 1275, 1950  # 150 dpi long bond
img = Image.new("RGB", (W, H), (250, 249, 245))
d = ImageDraw.Draw(img)


def font(size, bold=False):
    for name in (["arialbd.ttf", "DejaVuSans-Bold.ttf"] if bold else ["arial.ttf", "DejaVuSans.ttf"]):
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            pass
    return ImageFont.load_default()


def hand(size):
    for name in ["segoepr.ttf", "comic.ttf", "arial.ttf"]:
        try:
            return ImageFont.truetype(name, size)
        except OSError:
            pass
    return ImageFont.load_default()


def center(y, text, f):
    w = d.textlength(text, font=f)
    d.text(((W - w) / 2, y), text, fill=(20, 20, 20), font=f)


center(90, "Republic of the Philippines", font(22))
center(122, "BOHOL ISLAND STATE UNIVERSITY", font(30, True))
center(162, "Balilihan Campus", font(22))
center(240, "REQUEST SLIP", font(34, True))

ink = (25, 40, 120)
y = 330
for label, value in [
    ("Name:", "Maria Santos"),
    ("Office / College:", "College of Computing and Information Sciences"),
    ("Purpose:", "Transcript of Records"),
    ("Date requested:", "October 6, 2026"),
]:
    d.text((120, y), label, fill=(20, 20, 20), font=font(26, True))
    x = 120 + d.textlength(label, font=font(26, True)) + 14
    d.line((x, y + 32, x + 640, y + 32), fill=(60, 60, 60), width=2)
    d.text((x + 10, y - 4), value, fill=ink, font=hand(28))
    y += 70

# Table: No. | Document requested | Copies
top, left = y + 40, 120
cols = [left, left + 110, left + 820, left + 1040]
rows = [("No.", "Document requested", "Copies"), ("1", "Transcript of Records", "2"), ("2", "Certificate of Grades", "1"), ("3", "", "")]
for r, row in enumerate(rows):
    ry = top + r * 56
    for c, text in enumerate(row):
        f = font(24, r == 0) if (r == 0 or c == 0) else hand(26)
        d.text((cols[c] + 12, ry + 12), text, fill=(20, 20, 20) if (r == 0 or c == 0) else ink, font=f)
for r in range(len(rows) + 1):
    d.line((cols[0], top + r * 56, cols[-1], top + r * 56), fill=(30, 30, 30), width=2)
for x in cols:
    d.line((x, top, x, top + len(rows) * 56), fill=(30, 30, 30), width=2)

sy = top + len(rows) * 56 + 120
d.text((120, sy), "Requested by:", fill=(20, 20, 20), font=font(24))
d.text((700, sy), "Received by:", fill=(20, 20, 20), font=font(24))
d.text((140, sy + 50), "Maria Santos", fill=ink, font=hand(30))
d.text((120, sy + 100), "Signature over printed name", fill=(20, 20, 20), font=font(20))
d.text((700, sy + 100), "Signature over printed name", fill=(20, 20, 20), font=font(20))

d.text((120, H - 110), f"{code}  |  Rev. 0  |  11/05/24  |  Page 1 of 1", fill=(20, 20, 20), font=font(18))

# Photo feel: slight rotation, blur and noise.
random.seed(4)
img = img.rotate(0.6, expand=False, fillcolor=(235, 233, 228), resample=Image.BICUBIC)
img = img.filter(ImageFilter.GaussianBlur(0.6))
px = img.load()
for _ in range(25000):
    x, yy = random.randrange(W), random.randrange(H)
    v = random.randint(-18, 18)
    r, g, b = px[x, yy]
    px[x, yy] = (max(0, min(255, r + v)), max(0, min(255, g + v)), max(0, min(255, b + v)))
img.save(out, quality=88)
print(out)
