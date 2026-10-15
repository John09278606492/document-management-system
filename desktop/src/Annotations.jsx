// Marked changes on a document: numbered boxes over a page, and (while a
// reviewer is drawing) drag on a page to mark a part that needs revising.
// Boxes are stored as fractions of the page, so they stay in place at any
// zoom. Viewers put an <AnnotationLayer page={n} /> over each page; the Word
// viewer, which renders in a frame, uses attachFrameAnnotations.
import React, { createContext, useContext, useEffect, useRef, useState } from "react";

export const AnnotationContext = createContext(null);
export const useAnnotations = () => useContext(AnnotationContext);

const clamp = (v) => Math.max(0, Math.min(1, v));
const pct = (v) => `${(v * 100).toFixed(3)}%`;
const boxOf = (d) => ({
  x: Math.min(d.x0, d.x1),
  y: Math.min(d.y0, d.y1),
  w: Math.abs(d.x1 - d.x0),
  h: Math.abs(d.y1 - d.y0),
});
const bigEnough = (b) => b.w > 0.01 && b.h > 0.006;

/** Boxes on one page of a viewer; drag to add one while drawing. */
export function AnnotationLayer({ page }) {
  const ctx = useAnnotations();
  const ref = useRef(null);
  const [draft, setDraft] = useState(null);
  const focused = useRef(null);
  useEffect(() => {
    if (ctx?.focus && focused.current) focused.current.scrollIntoView({ block: "center", behavior: "smooth" });
  }, [ctx?.focus]);
  if (!ctx) return null;
  const items = ctx.items.filter((i) => i.page === page && i.w);
  const point = (e) => {
    const r = ref.current.getBoundingClientRect();
    return { x: clamp((e.clientX - r.left) / r.width), y: clamp((e.clientY - r.top) / r.height) };
  };
  return (
    <div
      ref={ref}
      className={`annot-layer ${ctx.drawing ? "drawing" : ""}`}
      onPointerDown={
        ctx.drawing
          ? (e) => {
              if (e.button !== 0) return;
              e.preventDefault();
              ref.current.setPointerCapture?.(e.pointerId);
              const p = point(e);
              setDraft({ x0: p.x, y0: p.y, x1: p.x, y1: p.y });
            }
          : undefined
      }
      onPointerMove={draft ? (e) => setDraft((d) => ({ ...d, x1: point(e).x, y1: point(e).y })) : undefined}
      onPointerUp={
        draft
          ? () => {
              const box = boxOf(draft);
              setDraft(null);
              if (bigEnough(box)) ctx.onDraw(page, box);
            }
          : undefined
      }
    >
      {items.map((i) => (
        <button
          type="button"
          key={i.id}
          ref={ctx.focus === i.id ? focused : undefined}
          className={`annot-box ${i.status || "open"} ${ctx.focus === i.id ? "focused" : ""}`}
          style={{ left: pct(i.x), top: pct(i.y), width: pct(i.w), height: pct(i.h) }}
          title={`${i.number}. ${i.text || ""}`}
          aria-label={`Change ${i.number}${i.text ? `: ${i.text}` : ""}`}
          onPointerDown={(e) => e.stopPropagation()}
          onClick={() => ctx.onSelect?.(i.id)}
        >
          <span>{i.number}</span>
        </button>
      ))}
      {draft && (
        <div
          className="annot-box draft"
          style={(() => {
            const b = boxOf(draft);
            return { left: pct(b.x), top: pct(b.y), width: pct(b.w), height: pct(b.h) };
          })()}
        />
      )}
    </div>
  );
}

// Styles for boxes inside the Word viewer's frame (it has its own document).
export const FRAME_ANNOTATION_CSS = `
.annot-layer{position:absolute;inset:0;pointer-events:none;z-index:5}
.annot-layer.drawing{pointer-events:auto;cursor:crosshair}
.annot-box{position:absolute;border:2.5px solid #c0392b;background:rgba(192,57,43,.08);border-radius:3px;pointer-events:auto;cursor:pointer;padding:0;font:inherit}
.annot-box.resolved{border-color:#17803a;border-style:dashed;background:rgba(23,128,58,.08)}
.annot-box.accepted,.annot-box.waived{border-color:#8f89a1;border-style:dotted;background:transparent}
.annot-box.focused{box-shadow:0 0 0 4px rgba(248,197,11,.85)}
.annot-box.draft{border-style:dashed;pointer-events:none}
.annot-box span{position:absolute;top:0;left:0;min-width:22px;height:22px;padding:0 5px;border-radius:0 0 8px 0;background:#c0392b;color:#fff;font:700 12px/22px Arial,sans-serif;text-align:center}
.annot-box.resolved span{background:#17803a}
.annot-box.accepted span,.annot-box.waived span{background:#8f89a1}
`;

/**
 * Boxes over pages that live in another document (the Word viewer's frame):
 * plain DOM, redrawn whenever the annotations change. Returns a cleanup.
 */
export function attachFrameAnnotations(doc, pages, ctx) {
  const layers = [];
  pages.forEach((pageEl, index) => {
    const page = index + 1;
    if (getComputedStyle(pageEl).position === "static") pageEl.style.position = "relative";
    const layer = doc.createElement("div");
    layer.className = `annot-layer ${ctx.drawing ? "drawing" : ""}`;
    for (const i of ctx.items.filter((x) => x.page === page && x.w)) {
      const b = doc.createElement("button");
      b.type = "button";
      b.className = `annot-box ${i.status || "open"} ${ctx.focus === i.id ? "focused" : ""}`;
      Object.assign(b.style, { left: pct(i.x), top: pct(i.y), width: pct(i.w), height: pct(i.h) });
      b.title = `${i.number}. ${i.text || ""}`;
      b.setAttribute("aria-label", `Change ${i.number}${i.text ? `: ${i.text}` : ""}`);
      const tag = doc.createElement("span");
      tag.textContent = String(i.number);
      b.appendChild(tag);
      b.addEventListener("pointerdown", (e) => e.stopPropagation());
      b.addEventListener("click", () => ctx.onSelect?.(i.id));
      layer.appendChild(b);
      if (ctx.focus === i.id) setTimeout(() => b.scrollIntoView({ block: "center", behavior: "smooth" }), 50);
    }
    if (ctx.drawing) {
      let draft = null;
      let el = null;
      const point = (e) => {
        const r = layer.getBoundingClientRect();
        return { x: clamp((e.clientX - r.left) / r.width), y: clamp((e.clientY - r.top) / r.height) };
      };
      const show = () => {
        const b = boxOf(draft);
        Object.assign(el.style, { left: pct(b.x), top: pct(b.y), width: pct(b.w), height: pct(b.h) });
      };
      layer.addEventListener("pointerdown", (e) => {
        if (e.button !== 0) return;
        e.preventDefault();
        layer.setPointerCapture?.(e.pointerId);
        const p = point(e);
        draft = { x0: p.x, y0: p.y, x1: p.x, y1: p.y };
        el = doc.createElement("div");
        el.className = "annot-box draft";
        layer.appendChild(el);
        show();
      });
      layer.addEventListener("pointermove", (e) => {
        if (!draft) return;
        const p = point(e);
        draft.x1 = p.x;
        draft.y1 = p.y;
        show();
      });
      layer.addEventListener("pointerup", () => {
        if (!draft) return;
        const box = boxOf(draft);
        draft = null;
        el.remove();
        if (bigEnough(box)) ctx.onDraw(page, box);
      });
    }
    pageEl.appendChild(layer);
    layers.push(layer);
  });
  return () => layers.forEach((l) => l.remove());
}
