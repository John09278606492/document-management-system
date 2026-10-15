"""Draws numbered labels, highlight boxes and arrows on the guide screenshots.

Reads raw/shots.json written by capture.cjs (element boxes in CSS pixels)
and writes annotated images to annotated/.
"""
import json
import math
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).parent
RAW = HERE / "raw"
OUT = HERE / "annotated"
OUT.mkdir(exist_ok=True)

ACCENT = (225, 29, 72)        # bright red-pink: stands out from violet/gold UI
ACCENT_DARK = (159, 18, 57)
WHITE = (255, 255, 255)
FONT_BOLD = "C:/Windows/Fonts/segoeuib.ttf"


def font(size):
    return ImageFont.truetype(FONT_BOLD, size)


def overlaps(a, b, pad=6):
    return not (a[2] + pad <= b[0] or b[2] + pad <= a[0] or a[3] + pad <= b[1] or b[3] + pad <= a[1])


def inside(r, w, h, margin=4):
    return r[0] >= margin and r[1] >= margin and r[2] <= w - margin and r[3] <= h - margin


def arrow(draw, start, end, width, color):
    draw.line([start, end], fill=color, width=width)
    angle = math.atan2(end[1] - start[1], end[0] - start[0])
    size = width * 4.2
    left = (end[0] - size * math.cos(angle - 0.45), end[1] - size * math.sin(angle - 0.45))
    right = (end[0] - size * math.cos(angle + 0.45), end[1] - size * math.sin(angle + 0.45))
    draw.polygon([end, left, right], fill=color)


def edge_point(box, toward):
    """Point on the box border facing `toward` (centre of the label)."""
    x0, y0, x1, y1 = box
    cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
    dx, dy = toward[0] - cx, toward[1] - cy
    if dx == 0 and dy == 0:
        return cx, y0
    sx = (x1 - x0) / 2 / abs(dx) if dx else float("inf")
    sy = (y1 - y0) / 2 / abs(dy) if dy else float("inf")
    s = min(sx, sy)
    return cx + dx * s, cy + dy * s


def annotate(shot):
    img = Image.open(RAW / shot["file"]).convert("RGB")
    w, h = img.size
    scale = shot["dpr"]
    # Size callouts relative to the screenshot so phone shots stay readable.
    # Labels must stay readable when the screenshot is shrunk to A4 width.
    unit = max(1.0, w / 1440) * 1.55 if scale == 1 else scale * 0.92
    overlay = Image.new("RGBA", img.size, (0, 0, 0, 0))
    od = ImageDraw.Draw(overlay)
    draw = ImageDraw.Draw(img)
    f_num = font(int(17 * unit))
    f_txt = font(int(15 * unit))
    stroke = max(2, int(3 * unit))

    boxes, marks = [], []
    for m in shot["marks"]:
        x, y, bw, bh = (v * scale for v in m["box"])
        pad = 4 * unit
        b = (max(0, x - pad), max(0, y - pad), min(w - 1, x + bw + pad), min(h - 1, y + bh + pad))
        visible = (b[2] - b[0]) * (b[3] - b[1])
        if b[2] <= b[0] or b[3] <= b[1] or visible < 0.6 * (bw + 2 * pad) * (bh + 2 * pad):
            print(f"  WARNING {shot['file']}: mark {m['n']} '{m['label']}' is off-screen or cut off")
            if b[2] <= b[0] or b[3] <= b[1]:
                continue
        boxes.append(b)
        marks.append(m)

    # Soft highlight inside each target.
    for b in boxes:
        od.rounded_rectangle(b, radius=int(8 * unit), fill=(225, 29, 72, 28))
    img.paste(Image.alpha_composite(img.convert("RGBA"), overlay).convert("RGB"))
    draw = ImageDraw.Draw(img)
    for b in boxes:
        draw.rounded_rectangle(b, radius=int(8 * unit), outline=ACCENT, width=stroke)

    placed = []
    for m, b in zip(marks, boxes):
        num = str(m["n"])
        text = m["label"]
        tw = draw.textlength(text, font=f_txt)
        circle = int(30 * unit)
        lw = circle + int(10 * unit) + tw + int(14 * unit)
        lh = circle + int(6 * unit)
        gap = int(40 * unit)
        cx, cy = (b[0] + b[2]) / 2, (b[1] + b[3]) / 2
        best, best_score = None, None
        # Search positions in rings around the target; score each one.
        for dist in (gap, gap * 1.8, gap * 2.8, gap * 4, gap * 5.5):
            for ang in range(0, 360, 20):
                rad = math.radians(ang)
                # Anchor the label so its nearest edge is `dist` from the box.
                ax = cx + math.cos(rad) * ((b[2] - b[0]) / 2 + dist)
                ay = cy + math.sin(rad) * ((b[3] - b[1]) / 2 + dist)
                lx = ax - lw / 2 + math.cos(rad) * lw / 2
                ly = ay - lh / 2 + math.sin(rad) * lh / 2
                r = (lx, ly, lx + lw, ly + lh)
                if not inside(r, w, h):
                    continue
                score = dist * 0.02
                score += sum(1000 for p2 in placed if overlaps(r, p2, 10))
                score += sum(400 for ob in boxes if overlaps(r, ob, 6))
                tip = edge_point(b, ((r[0] + r[2]) / 2, (r[1] + r[3]) / 2))
                start = edge_point(r, tip)
                for k in range(1, 12):
                    t = k / 12
                    px, py = start[0] + (tip[0] - start[0]) * t, start[1] + (tip[1] - start[1]) * t
                    for ob in boxes:
                        if ob is not b and ob[0] <= px <= ob[2] and ob[1] <= py <= ob[3]:
                            score += 25
                    for p2 in placed:
                        if p2[0] <= px <= p2[2] and p2[1] <= py <= p2[3]:
                            score += 40
                # Prefer horizontal placement (reads naturally) slightly.
                score += abs(math.sin(rad)) * 3
                if best_score is None or score < best_score:
                    best, best_score = r, score
        if not best:
            lx = min(max(4, b[2] + gap), w - lw - 4)
            ly = min(max(4, cy - lh / 2), h - lh - 4)
            best = (lx, ly, lx + lw, ly + lh)
        placed.append(best)

        lcx, lcy = (best[0] + best[2]) / 2, (best[1] + best[3]) / 2
        tip = edge_point(b, (lcx, lcy))
        # Arrow from the label edge to the target border.
        start = edge_point(best, tip)
        arrow(draw, start, tip, stroke, ACCENT)
        # Label: white pill with red border, red number disc, dark text.
        draw.rounded_rectangle(best, radius=int(lh / 2), fill=WHITE, outline=ACCENT, width=stroke)
        disc = (best[0] + 3 * unit, best[1] + 3 * unit, best[0] + 3 * unit + circle, best[1] + 3 * unit + circle)
        draw.ellipse(disc, fill=ACCENT)
        draw.text(((disc[0] + disc[2]) / 2, (disc[1] + disc[3]) / 2), num, font=f_num, fill=WHITE, anchor="mm")
        draw.text((disc[2] + 8 * unit, lcy), text, font=f_txt, fill=ACCENT_DARK, anchor="lm")

    img.save(OUT / shot["file"], optimize=True)


def main():
    shots = json.loads((RAW / "shots.json").read_text(encoding="utf8"))
    for s in shots:
        annotate(s)
        print("annotated", s["file"])


if __name__ == "__main__":
    main()
