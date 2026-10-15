// In-app viewers for Excel (.xlsx) and PowerPoint (.pptx) files.
// Both formats are zip packages of XML parts; they are read locally with
// JSZip and drawn with React, so nothing is sent to an online service.
import React, { useEffect, useMemo, useRef, useState } from "react";
import { AnnotationLayer } from "./Annotations";
import {
  usePreviewBytes,
  PreviewMessage,
  columnName,
  isStaleAppError,
  STALE_APP_MESSAGE,
} from "./DocumentPreview";

const REL_NS =
  "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
const xml = (text) => new DOMParser().parseFromString(text, "application/xml");
const kids = (el, name) =>
  el ? [...el.children].filter((c) => c.localName === name) : [];
const kid = (el, name) => kids(el, name)[0];
const all = (el, name) => (el ? [...el.getElementsByTagNameNS("*", name)] : []);
const relId = (el, name = "id") =>
  el?.getAttributeNS(REL_NS, name) || el?.getAttribute(`r:${name}`) || "";

// Resolve a relationship target against the folder of the part that owns it.
function resolvePart(base, target) {
  if (target.startsWith("/")) return target.slice(1);
  const parts = base.split("/").slice(0, -1);
  for (const piece of target.split("/")) {
    if (piece === "..") parts.pop();
    else if (piece !== ".") parts.push(piece);
  }
  return parts.join("/");
}
async function readXml(zip, name) {
  const file = zip.file(name);
  return file ? xml(await file.async("string")) : null;
}
async function readRels(zip, part) {
  const folder = part.split("/").slice(0, -1).join("/");
  const file = part.split("/").pop();
  const doc = await readXml(zip, `${folder}/_rels/${file}.rels`);
  const rels = {};
  for (const r of all(doc, "Relationship"))
    rels[r.getAttribute("Id")] = {
      target:
        r.getAttribute("TargetMode") === "External"
          ? null
          : resolvePart(part, r.getAttribute("Target")),
      type: r.getAttribute("Type").split("/").pop(),
    };
  return rels;
}
async function openZip(bytes) {
  const { default: JSZip } = await import("jszip").catch((e) => {
    throw isStaleAppError(e) ? new Error(STALE_APP_MESSAGE) : e;
  });
  return JSZip.loadAsync(bytes);
}
function useOffice(preview, parse) {
  const { bytes, error: loadError } = usePreviewBytes(preview);
  const [state, setState] = useState({ value: null, error: "" });
  useEffect(() => {
    if (!bytes) return;
    let current = true;
    const cleanup = [];
    parse(bytes, cleanup)
      .then((value) => current && setState({ value, error: "" }))
      .catch((e) => {
        console.error("Office preview failed:", e);
        if (current) setState({ value: null, error: e.message || "failed" });
      });
    return () => {
      current = false;
      cleanup.forEach((url) => URL.revokeObjectURL(url));
    };
  }, [bytes, parse]);
  return { value: state.value, error: loadError || state.error };
}

/* ------------------------------ Excel ------------------------------ */

const MAX_ROWS = 1000;
const MAX_COLS = 60;
const builtinDateFormats = new Set([
  14, 15, 16, 17, 18, 19, 20, 21, 22, 27, 30, 36, 45, 46, 47, 50, 57,
]);
function cellIndex(ref) {
  const m = /^([A-Z]+)(\d+)$/.exec(ref || "");
  if (!m) return null;
  let col = 0;
  for (const ch of m[1]) col = col * 26 + ch.charCodeAt(0) - 64;
  return { row: Number(m[2]) - 1, col: col - 1 };
}
function formatNumber(raw, format) {
  const n = Number(raw);
  if (!Number.isFinite(n)) return raw;
  if (format?.date) {
    const date = new Date(Math.round((n - 25569) * 86400000));
    if (!Number.isNaN(date.getTime()))
      return new Intl.DateTimeFormat("en-PH", {
        timeZone: "UTC",
        year: "numeric",
        month: "short",
        day: "numeric",
        ...(n % 1 ? { hour: "2-digit", minute: "2-digit" } : {}),
      }).format(date);
  }
  if (format?.percent) return `${+(n * 100).toFixed(2)}%`;
  const decimals = format?.decimals;
  if (decimals != null)
    return n.toLocaleString("en-PH", {
      minimumFractionDigits: decimals,
      maximumFractionDigits: decimals,
      useGrouping: !!format.grouping,
    });
  return String(+n.toPrecision(15));
}
function describeFormat(id, code = "") {
  const clean = code.replace(/"[^"]*"|\[[^\]]*\]|\\./g, "");
  const date =
    builtinDateFormats.has(id) || (/[dmyhs]/i.test(clean) && !/0|#/.test(clean));
  const decimals = /0\.(0+)/.exec(clean)?.[1].length ?? (/0/.test(clean) ? 0 : null);
  return {
    date,
    percent: id === 9 || id === 10 || clean.includes("%"),
    decimals: id === 2 || id === 4 ? 2 : id === 1 || id === 3 ? 0 : decimals,
    grouping: id === 3 || id === 4 || clean.includes(","),
  };
}

async function parseWorkbook(bytes) {
  const zip = await openZip(bytes);
  const workbook = await readXml(zip, "xl/workbook.xml");
  if (!workbook) throw new Error("This is not a valid Excel workbook.");
  const rels = await readRels(zip, "xl/workbook.xml");
  const sharedDoc = await readXml(zip, "xl/sharedStrings.xml");
  const shared = all(sharedDoc, "si").map((si) =>
    all(si, "t")
      .filter((t) => t.parentElement?.localName !== "rPh")
      .map((t) => t.textContent)
      .join(""),
  );
  const styles = await readXml(zip, "xl/styles.xml");
  const customFormats = {};
  for (const f of all(styles, "numFmt"))
    customFormats[f.getAttribute("numFmtId")] = f.getAttribute("formatCode");
  const cellFormats = kids(kid(styles?.documentElement, "cellXfs"), "xf").map(
    (xf) => {
      const id = Number(xf.getAttribute("numFmtId") || 0);
      return describeFormat(id, customFormats[id]);
    },
  );
  const sheets = [];
  for (const sheet of all(workbook, "sheet")) {
    if (sheet.getAttribute("state") === "hidden") continue;
    const target = rels[relId(sheet)]?.target;
    const doc = target && (await readXml(zip, target));
    if (!doc) continue;
    const cells = new Map();
    let rows = 0,
      cols = 0,
      truncated = false;
    for (const c of all(doc, "c")) {
      const at = cellIndex(c.getAttribute("r"));
      if (!at) continue;
      if (at.row >= MAX_ROWS || at.col >= MAX_COLS) {
        truncated = true;
        continue;
      }
      const type = c.getAttribute("t");
      const v = kid(c, "v")?.textContent ?? "";
      let text;
      if (type === "s") text = shared[Number(v)] ?? "";
      else if (type === "inlineStr")
        text = all(c, "t").map((t) => t.textContent).join("");
      else if (type === "b") text = v === "1" ? "TRUE" : "FALSE";
      else if (type === "str" || type === "e") text = v;
      else if (v === "") continue;
      else text = formatNumber(v, cellFormats[Number(c.getAttribute("s") || 0)]);
      if (text === "") continue;
      cells.set(`${at.row}:${at.col}`, {
        text,
        numeric: !type || type === "n",
      });
      rows = Math.max(rows, at.row + 1);
      cols = Math.max(cols, at.col + 1);
    }
    const merges = new Map();
    const covered = new Set();
    for (const m of all(doc, "mergeCell")) {
      const [a, b] = (m.getAttribute("ref") || "").split(":").map(cellIndex);
      if (!a || !b || a.row >= MAX_ROWS || a.col >= MAX_COLS) continue;
      const rowSpan = Math.min(b.row, MAX_ROWS - 1) - a.row + 1;
      const colSpan = Math.min(b.col, MAX_COLS - 1) - a.col + 1;
      merges.set(`${a.row}:${a.col}`, { rowSpan, colSpan });
      for (let r = a.row; r < a.row + rowSpan; r++)
        for (let k = a.col; k < a.col + colSpan; k++)
          if (r !== a.row || k !== a.col) covered.add(`${r}:${k}`);
      rows = Math.max(rows, a.row + rowSpan);
      cols = Math.max(cols, a.col + colSpan);
    }
    const widths = {};
    for (const col of all(doc, "col")) {
      const width = Number(col.getAttribute("width"));
      for (
        let i = Number(col.getAttribute("min")) - 1;
        i < Math.min(Number(col.getAttribute("max")), MAX_COLS);
        i++
      )
        widths[i] = Math.max(40, Math.min(480, Math.round(width * 7.5)));
    }
    sheets.push({
      name: sheet.getAttribute("name"),
      cells,
      merges,
      covered,
      widths,
      rows: Math.max(rows, 1),
      cols: Math.max(cols, 1),
      truncated,
    });
  }
  if (!sheets.length) throw new Error("This workbook has no visible sheets.");
  return sheets;
}

export function SheetPreview({ preview }) {
  const { value: sheets, error } = useOffice(preview, parseWorkbook);
  const [index, setIndex] = useState(0);
  if (error)
    return (
      <PreviewMessage role="alert">
        Unable to display this Excel file. Use Save copy to open the original.
      </PreviewMessage>
    );
  if (!sheets) return <PreviewMessage>Loading spreadsheet…</PreviewMessage>;
  const sheet = sheets[Math.min(index, sheets.length - 1)];
  return (
    <div className="sheet-preview">
      <div className="sheet-scroll">
        <table className="sheet-table">
          <thead>
            <tr>
              <th className="sheet-corner" />
              {Array.from({ length: sheet.cols }, (_, c) => (
                <th
                  key={c}
                  style={sheet.widths[c] ? { minWidth: sheet.widths[c] } : null}
                >
                  {columnName(c)}
                </th>
              ))}
            </tr>
          </thead>
          <tbody>
            {Array.from({ length: sheet.rows }, (_, r) => (
              <tr key={r}>
                <th>{r + 1}</th>
                {Array.from({ length: sheet.cols }, (_, c) => {
                  const key = `${r}:${c}`;
                  if (sheet.covered.has(key)) return null;
                  const cell = sheet.cells.get(key);
                  return (
                    <td
                      key={c}
                      {...sheet.merges.get(key)}
                      className={cell?.numeric ? "numeric" : ""}
                    >
                      {cell?.text}
                    </td>
                  );
                })}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {sheet.truncated && (
        <PreviewMessage>
          Showing the first {MAX_ROWS.toLocaleString()} rows and {MAX_COLS}{" "}
          columns. Save a copy to see the whole sheet.
        </PreviewMessage>
      )}
      {sheets.length > 1 && (
        <div className="sheet-tabs" role="tablist" aria-label="Worksheets">
          {sheets.map((s, i) => (
            <button
              key={s.name + i}
              type="button"
              role="tab"
              aria-selected={s === sheet}
              onClick={() => setIndex(i)}
            >
              {s.name}
            </button>
          ))}
        </div>
      )}
    </div>
  );
}

/* ---------------------------- PowerPoint ---------------------------- */

const EMU_PER_PX = 9525;
const imageTypes = {
  png: "image/png",
  jpg: "image/jpeg",
  jpeg: "image/jpeg",
  gif: "image/gif",
  bmp: "image/bmp",
  webp: "image/webp",
  svg: "image/svg+xml",
};
const schemeAliases = { tx1: "dk1", bg1: "lt1", tx2: "dk2", bg2: "lt2" };

function readColor(el, theme) {
  if (!el) return null;
  const srgb = kid(el, "srgbClr");
  const scheme = kid(el, "schemeClr");
  const sys = kid(el, "sysClr");
  const prst = kid(el, "prstClr");
  let hex = srgb?.getAttribute("val");
  if (scheme) {
    const name = scheme.getAttribute("val");
    hex = theme[schemeAliases[name] || name];
  }
  if (sys) hex = sys.getAttribute("lastClr") || (sys.getAttribute("val") === "window" ? "FFFFFF" : "000000");
  if (prst) return prst.getAttribute("val");
  if (!hex) return null;
  const mod = srgb || scheme || sys;
  const alpha = kid(mod, "alpha");
  const lum = kid(mod, "lumMod"),
    off = kid(mod, "lumOff");
  let [r, g, b] = [0, 2, 4].map((i) => parseInt(hex.slice(i, i + 2), 16));
  if (lum || off) {
    const m = Number(lum?.getAttribute("val") || 100000) / 100000;
    const o = Number(off?.getAttribute("val") || 0) / 100000;
    [r, g, b] = [r, g, b].map((v) =>
      Math.round(Math.min(255, Math.max(0, (v / 255) * m * 255 + o * 255))),
    );
  }
  const a = alpha ? Number(alpha.getAttribute("val")) / 100000 : 1;
  return `rgba(${r},${g},${b},${a})`;
}
function readFill(spPr, theme) {
  if (!spPr || kid(spPr, "noFill")) return null;
  const solid = kid(spPr, "solidFill");
  if (solid) return readColor(solid, theme);
  const grad = kid(spPr, "gradFill");
  if (grad) {
    const stops = all(grad, "gs").map((gs) => readColor(gs, theme)).filter(Boolean);
    if (stops.length > 1) return `linear-gradient(180deg, ${stops.join(", ")})`;
    return stops[0] || null;
  }
  return null;
}
function readXfrm(el) {
  const xfrm = el && (kid(el, "xfrm") || all(el, "xfrm")[0]);
  const off = kid(xfrm, "off"),
    ext = kid(xfrm, "ext");
  if (!off || !ext) return null;
  return {
    x: Number(off.getAttribute("x")),
    y: Number(off.getAttribute("y")),
    w: Number(ext.getAttribute("cx")),
    h: Number(ext.getAttribute("cy")),
    rot: Number(xfrm.getAttribute("rot") || 0) / 60000,
  };
}
function placeholderKey(sp) {
  const ph = all(sp, "ph")[0];
  if (!ph) return null;
  return {
    idx: ph.getAttribute("idx"),
    type: ph.getAttribute("type") || "body",
  };
}
// Position/size for placeholders that inherit them from the layout/master.
function collectPlaceholders(doc) {
  const map = {};
  for (const sp of all(doc, "sp")) {
    const key = placeholderKey(sp);
    const box = readXfrm(kid(sp, "spPr"));
    if (!key || !box) continue;
    if (key.idx) map[`idx:${key.idx}`] ??= box;
    map[`type:${key.type}`] ??= box;
  }
  return map;
}
function inheritedBox(sp, maps) {
  const key = placeholderKey(sp);
  if (!key) return null;
  const type = key.type === "ctrTitle" ? "title" : key.type;
  for (const map of maps) {
    const box =
      (key.idx && map[`idx:${key.idx}`]) ||
      map[`type:${key.type}`] ||
      map[`type:${type}`];
    if (box) return box;
  }
  return null;
}
function readBackground(doc, theme) {
  const bgPr = all(doc, "bgPr")[0];
  if (!bgPr) return null;
  const blip = all(bgPr, "blip")[0];
  return { color: readFill(bgPr, theme), image: relId(blip, "embed") };
}

function readParagraphs(txBody, theme, defaultSize) {
  return kids(txBody, "p").map((p) => {
    const pPr = kid(p, "pPr");
    const runs = [];
    for (const node of p.children) {
      if (node.localName === "br") runs.push({ br: true });
      if (node.localName !== "r" && node.localName !== "fld") continue;
      const rPr = kid(node, "rPr");
      const size = Number(rPr?.getAttribute("sz") || 0) / 100;
      runs.push({
        text: kid(node, "t")?.textContent || "",
        size: size || defaultSize,
        bold: rPr?.getAttribute("b") === "1",
        italic: rPr?.getAttribute("i") === "1",
        underline: !!rPr?.getAttribute("u") && rPr.getAttribute("u") !== "none",
        color: readColor(kid(rPr, "solidFill"), theme),
      });
    }
    const endSize = Number(kid(p, "endParaRPr")?.getAttribute("sz") || 0) / 100;
    return {
      align: { ctr: "center", r: "right", just: "justify" }[pPr?.getAttribute("algn")] || "left",
      bullet: !!kid(pPr, "buChar") || !!kid(pPr, "buAutoNum"),
      runs,
      emptySize: endSize || defaultSize,
    };
  });
}

async function parsePresentation(bytes, cleanup) {
  const zip = await openZip(bytes);
  const presentation = await readXml(zip, "ppt/presentation.xml");
  if (!presentation) throw new Error("This is not a valid PowerPoint file.");
  const size = all(presentation, "sldSz")[0];
  const width = Number(size?.getAttribute("cx") || 12192000);
  const height = Number(size?.getAttribute("cy") || 6858000);
  const presRels = await readRels(zip, "ppt/presentation.xml");
  const images = {};
  const imageUrl = async (part) => {
    if (!part) return null;
    if (part in images) return images[part];
    const ext = part.split(".").pop().toLowerCase();
    const file = zip.file(part);
    if (!file || !imageTypes[ext]) return (images[part] = null);
    const url = URL.createObjectURL(
      new Blob([await file.async("uint8array")], { type: imageTypes[ext] }),
    );
    cleanup.push(url);
    return (images[part] = url);
  };
  const themes = {};
  const loadTheme = async (part) => {
    if (!part) return {};
    if (themes[part]) return themes[part];
    const doc = await readXml(zip, part);
    const colors = {};
    const scheme = all(doc, "clrScheme")[0];
    for (const c of scheme ? [...scheme.children] : []) {
      const srgb = kid(c, "srgbClr")?.getAttribute("val");
      const sys = kid(c, "sysClr")?.getAttribute("lastClr");
      colors[c.localName] = srgb || sys;
    }
    return (themes[part] = colors);
  };
  const slides = [];
  for (const sldId of all(presentation, "sldId")) {
    const part = presRels[relId(sldId)]?.target;
    const slide = part && (await readXml(zip, part));
    if (!slide) continue;
    if (slide.documentElement.getAttribute("show") === "0") continue;
    const rels = await readRels(zip, part);
    const layoutPart = Object.values(rels).find((r) => r.type === "slideLayout")?.target;
    const layout = layoutPart && (await readXml(zip, layoutPart));
    const layoutRels = layoutPart ? await readRels(zip, layoutPart) : {};
    const masterPart = Object.values(layoutRels).find((r) => r.type === "slideMaster")?.target;
    const master = masterPart && (await readXml(zip, masterPart));
    const masterRels = masterPart ? await readRels(zip, masterPart) : {};
    const theme = await loadTheme(
      Object.values(masterRels).find((r) => r.type === "theme")?.target,
    );
    const placeholderMaps = [layout, master].filter(Boolean).map(collectPlaceholders);

    let background = null;
    for (const [doc, docRels] of [
      [slide, rels],
      [layout, layoutRels],
      [master, masterRels],
    ]) {
      const bg = doc && readBackground(doc, theme);
      if (bg && (bg.color || bg.image)) {
        background = {
          color: bg.color,
          image: await imageUrl(docRels[bg.image]?.target),
        };
        break;
      }
    }

    const shapes = [];
    const walk = async (tree, transform, docRels, fromLayout) => {
      for (const node of tree.children) {
        const name = node.localName;
        if (name === "grpSp") {
          const g = kid(kid(node, "grpSpPr"), "xfrm");
          const off = kid(g, "off"),
            ext = kid(g, "ext"),
            chOff = kid(g, "chOff"),
            chExt = kid(g, "chExt");
          const sx = chExt ? Number(ext.getAttribute("cx")) / (Number(chExt.getAttribute("cx")) || 1) : 1;
          const sy = chExt ? Number(ext.getAttribute("cy")) / (Number(chExt.getAttribute("cy")) || 1) : 1;
          const inner = (box) => {
            const placed = {
              ...box,
              x: Number(off?.getAttribute("x") || 0) + (box.x - Number(chOff?.getAttribute("x") || 0)) * sx,
              y: Number(off?.getAttribute("y") || 0) + (box.y - Number(chOff?.getAttribute("y") || 0)) * sy,
              w: box.w * sx,
              h: box.h * sy,
            };
            return transform(placed);
          };
          await walk(node, inner, docRels, fromLayout);
          continue;
        }
        if (name === "sp") {
          // Layout/master shapes appear on the slide only when they are
          // decoration (not empty placeholders waiting for slide text).
          if (fromLayout && placeholderKey(node)) continue;
          const spPr = kid(node, "spPr");
          const own = readXfrm(spPr);
          const box = own || inheritedBox(node, placeholderMaps);
          if (!box) continue;
          const ph = placeholderKey(node);
          const defaultSize =
            ph?.type === "title" || ph?.type === "ctrTitle" ? 40 : ph?.type === "subTitle" ? 24 : 18;
          const txBody = kid(node, "txBody");
          const bodyPr = kid(txBody, "bodyPr");
          const line = kid(spPr, "ln");
          shapes.push({
            kind: "text",
            box: transform(box),
            fill: readFill(spPr, theme),
            border: line && !kid(line, "noFill") ? readColor(kid(line, "solidFill"), theme) : null,
            round: kid(spPr, "prstGeom")?.getAttribute("prst") === "ellipse",
            anchor: { ctr: "center", b: "flex-end" }[bodyPr?.getAttribute("anchor")] || "flex-start",
            paragraphs: txBody ? readParagraphs(txBody, theme, defaultSize) : [],
          });
          continue;
        }
        if (name === "pic") {
          const box = readXfrm(kid(node, "spPr")) || inheritedBox(node, placeholderMaps);
          const blip = all(node, "blip")[0];
          if (!box) continue;
          shapes.push({
            kind: "image",
            box: transform(box),
            src: await imageUrl(docRels[relId(blip, "embed")]?.target),
          });
          continue;
        }
        if (name === "graphicFrame") {
          const box = readXfrm(node);
          const table = all(node, "tbl")[0];
          if (!box || !table) continue;
          shapes.push({
            kind: "table",
            box: transform(box),
            rows: kids(table, "tr").map((tr) =>
              kids(tr, "tc")
                .filter((tc) => !tc.getAttribute("hMerge") && !tc.getAttribute("vMerge"))
                .map((tc) => ({
                  span: Number(tc.getAttribute("gridSpan") || 1),
                  rowSpan: Number(tc.getAttribute("rowSpan") || 1),
                  paragraphs: readParagraphs(kid(tc, "txBody"), theme, 14),
                  fill: readFill(kid(tc, "tcPr"), theme),
                })),
            ),
          });
        }
      }
    };
    const identity = (box) => box;
    for (const [doc, docRels, fromLayout] of [
      [master, masterRels, true],
      [layout, layoutRels, true],
      [slide, rels, false],
    ]) {
      const tree = doc && all(doc, "spTree")[0];
      if (!tree) continue;
      // Slides can opt out of the master's/layout's decorative shapes.
      if (fromLayout && slide.documentElement.getAttribute("showMasterSp") === "0") continue;
      await walk(tree, identity, docRels, fromLayout);
    }
    slides.push({ background, shapes });
  }
  if (!slides.length) throw new Error("This presentation has no slides.");
  return { width, height, slides };
}

function Paragraphs({ paragraphs }) {
  return paragraphs.map((p, i) => (
    <p
      key={i}
      style={{
        textAlign: p.align,
        fontSize: `${(p.runs[0]?.size || p.emptySize) * (96 / 72)}px`,
      }}
    >
      {p.bullet && p.runs.length > 0 && <span className="slide-bullet">•</span>}
      {p.runs.length
        ? p.runs.map((r, j) =>
            r.br ? (
              <br key={j} />
            ) : (
              <span
                key={j}
                style={{
                  fontSize: `${r.size * (96 / 72)}px`,
                  fontWeight: r.bold ? 700 : undefined,
                  fontStyle: r.italic ? "italic" : undefined,
                  textDecoration: r.underline ? "underline" : undefined,
                  color: r.color || undefined,
                }}
              >
                {r.text}
              </span>
            ),
          )
        : " "}
    </p>
  ));
}

function Slide({ deck, slide, scale, page }) {
  const pos = (box) => ({
    left: box.x / EMU_PER_PX,
    top: box.y / EMU_PER_PX,
    width: box.w / EMU_PER_PX,
    height: box.h / EMU_PER_PX,
    transform: box.rot ? `rotate(${box.rot}deg)` : undefined,
  });
  const w = deck.width / EMU_PER_PX,
    h = deck.height / EMU_PER_PX;
  return (
    <div className="slide-frame" style={{ width: w * scale, height: h * scale }}>
      <AnnotationLayer page={page} />
      <div
        className="slide"
        style={{
          width: w,
          height: h,
          transform: `scale(${scale})`,
          background: slide.background?.color || "#fff",
          backgroundImage: slide.background?.image
            ? `url(${slide.background.image})`
            : undefined,
        }}
      >
        {slide.shapes.map((s, i) =>
          s.kind === "image" ? (
            s.src ? (
              <img key={i} className="slide-image" alt="" src={s.src} style={pos(s.box)} />
            ) : (
              <div key={i} className="slide-image missing" style={pos(s.box)} />
            )
          ) : s.kind === "table" ? (
            <table key={i} className="slide-table" style={pos(s.box)}>
              <tbody>
                {s.rows.map((row, r) => (
                  <tr key={r}>
                    {row.map((cell, c) => (
                      <td
                        key={c}
                        colSpan={cell.span}
                        rowSpan={cell.rowSpan}
                        style={{ background: cell.fill || undefined }}
                      >
                        <Paragraphs paragraphs={cell.paragraphs} />
                      </td>
                    ))}
                  </tr>
                ))}
              </tbody>
            </table>
          ) : (
            <div
              key={i}
              className="slide-shape"
              style={{
                ...pos(s.box),
                background: s.fill || undefined,
                border: s.border ? `1px solid ${s.border}` : undefined,
                borderRadius: s.round ? "50%" : undefined,
                justifyContent: s.anchor,
              }}
            >
              <Paragraphs paragraphs={s.paragraphs} />
            </div>
          ),
        )}
      </div>
    </div>
  );
}

export function SlidesPreview({ preview }) {
  const { value: deck, error } = useOffice(preview, parsePresentation);
  const container = useRef(null);
  const [available, setAvailable] = useState(800);
  useEffect(() => {
    const el = container.current;
    if (!el) return;
    const observer = new ResizeObserver(() => setAvailable(el.clientWidth));
    observer.observe(el);
    return () => observer.disconnect();
  }, [deck]);
  const scale = useMemo(
    () => (deck ? Math.min(1.25, Math.max(120, available - 32) / (deck.width / EMU_PER_PX)) : 1),
    [deck, available],
  );
  if (error)
    return (
      <PreviewMessage role="alert">
        Unable to display this PowerPoint file. Use Save copy to open the
        original.
      </PreviewMessage>
    );
  if (!deck) return <PreviewMessage>Loading slides…</PreviewMessage>;
  return (
    <div className="slides-preview" ref={container}>
      {deck.slides.map((slide, i) => (
        <figure key={i}>
          <Slide deck={deck} slide={slide} scale={scale} page={i + 1} />
          <figcaption>
            Slide {i + 1} of {deck.slides.length}
          </figcaption>
        </figure>
      ))}
    </div>
  );
}
