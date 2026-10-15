// Filling a template's blank form from a scanned, filled-in hard copy.
// 1. fieldsOf(blank): the fields of the blank form — "Label: ______" blanks,
//    "Label:" at the end of a line, a label cell next to an empty cell, and
//    empty rows of a table with column headings. Word (.docx), Excel (.xlsx)
//    and PDF (with text) are supported.
// 2. valuesFrom(fields, text): values for those fields, read from the OCR
//    text of the hard copy (the person reviews and corrects them).
// 3. fill(blank, fields, values, out): writes the filled form, keeping the
//    blank form's layout.
const fs = require("node:fs");
const path = require("node:path");
const JSZip = require("jszip");

const MAX_FIELDS = 160;
const BLANK = /_{3,}|…{2,}|\.{6,}/g;
const HAS_BLANK = /_{3,}|…{2,}|\.{6,}/; // for .test(), no lastIndex state
const decode = (s) =>
  s
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, "'")
    .replace(/&amp;/g, "&");
const encode = (s) =>
  String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
const clean = (s) => s.replace(/\s+/g, " ").trim();
// A label is a short phrase that names what goes in the blank.
const labelLike = (s) => {
  const t = clean(s).replace(/[:：]\s*$/, "");
  return t.length >= 2 && t.length <= 60 && /[A-Za-z]/.test(t) && t.split(" ").length <= 8;
};
const labelOf = (s) => clean(s).replace(/[:：]\s*$/, "").replace(/^[\s,;|]+/, "");
const keyOf = (label, used) => {
  const base = labelOf(label).toLowerCase().replace(/[^a-z0-9]+/g, "_").replace(/^_|_$/g, "") || "field";
  let key = base;
  for (let i = 2; used.has(key); i++) key = `${base}_${i}`;
  used.add(key);
  return key;
};
// Columns that hold numbers (filled from the right of a typed row).
const QUANTITY = /\b(no\.? of|copies|qty|quantity|amount|number|units?|pcs|pieces|total|price|cost|days|weeks|hours|rate|count|pages)\b/i;

/* --------------------------------- Word --------------------------------- */

// Paragraphs of document.xml with their offsets (text boxes are skipped).
function paragraphs(xml) {
  const out = [];
  for (const m of xml.matchAll(/<w:p(?:\s[^>]*)?\/>|<w:p(?:\s[^>]*)?>[\s\S]*?<\/w:p>/g)) {
    const nodes = [...m[0].matchAll(/<w:t(?:\s[^>]*)?>([^<]*)<\/w:t>/g)].map((t) => decode(t[1]));
    out.push({ start: m.index, end: m.index + m[0].length, xml: m[0], text: nodes.join(""), box: m[0].includes("<w:txbxContent") });
  }
  return out;
}
// Top-level <w:TAG> elements in xml[from, to), with nested ones inside them
// (tables in table cells are common in BISU forms).
function elements(xml, tag, from = 0, to = xml.length) {
  const open = new RegExp(`<w:${tag}(?=[\\s>/])`, "g");
  const close = `</w:${tag}>`;
  const out = [];
  let i = from;
  for (;;) {
    open.lastIndex = i;
    const m = open.exec(xml);
    if (!m || m.index >= to) break;
    const gt = xml.indexOf(">", m.index);
    if (xml[gt - 1] === "/") {
      out.push({ start: m.index, end: gt + 1 });
      i = gt + 1;
      continue;
    }
    let depth = 1;
    let j = gt + 1;
    while (depth > 0) {
      open.lastIndex = j;
      const o = open.exec(xml);
      const c = xml.indexOf(close, j);
      if (c < 0) return out;
      if (o && o.index < c) {
        const g = xml.indexOf(">", o.index);
        if (xml[g - 1] !== "/") depth++;
        j = g + 1;
      } else {
        depth--;
        j = c + close.length;
      }
    }
    out.push({ start: m.index, end: j });
    i = j;
  }
  return out;
}
const textIn = (xml) => clean([...xml.matchAll(/<w:t(?:\s[^>]*)?>([^<]*)<\/w:t>/g)].map((x) => decode(x[1])).join(""));
/** Every table (nested ones too): rows of cells with their own text. */
function tablesOf(xml) {
  const tables = [];
  const walk = (from, to) => {
    for (const t of elements(xml, "tbl", from, to)) {
      const rows = elements(xml, "tr", t.start, t.end).map((r) =>
        elements(xml, "tc", r.start, r.end).map((c) => {
          const nested = elements(xml, "tbl", c.start, c.end);
          let own = xml.slice(c.start, c.end);
          for (const n of [...nested].reverse()) own = own.slice(0, n.start - c.start) + own.slice(n.end - c.start);
          return { start: c.start, end: c.end, text: textIn(own), nested };
        }),
      );
      tables.push({ start: t.start, rows });
      for (const r of rows) for (const c of r) for (const n of c.nested) walk(n.start, n.end);
    }
  };
  walk(0, xml.length);
  return tables;
}
// A row of column headings: two or more short labels, followed by rows of
// the same shape with empty cells.
const headingRow = (rows, i) =>
  rows[i].length >= 2 &&
  rows[i].every((c) => c.text && labelLike(c.text) && !HAS_BLANK.test(c.text)) &&
  rows[i + 1]?.length === rows[i].length &&
  rows.slice(i + 1).some((r) => r.length === rows[i].length && r.some((c) => !c.text));
async function docxFields(file) {
  const zip = await JSZip.loadAsync(fs.readFileSync(file));
  const xml = await zip.file("word/document.xml")?.async("string");
  if (!xml) return [];
  const paras = paragraphs(xml);
  const used = new Set();
  const fields = [];
  const inCell = new Set();
  const paraAt = (offset) => paras.findIndex((p) => p.start >= offset);
  const tables = tablesOf(xml);
  tables.forEach((table, ti) => {
    const { rows } = table;
    // Paragraphs inside cells are handled with their table, not as lines.
    for (const cells of rows)
      for (const cell of cells)
        for (let i = paraAt(cell.start); i >= 0 && i < paras.length && paras[i].start < cell.end; i++) inCell.add(i);
    let header = null;
    let segment = 0;
    let rowNo = 0;
    rows.forEach((cells, ri) => {
      BLANK.lastIndex = 0;
      if (headingRow(rows, ri)) {
        header = cells;
        segment++;
        rowNo = 0;
        return;
      }
      if (header && cells.length === header.length && cells.some((c) => !c.text)) {
        rowNo++;
        const numbered = cells.find((c) => /^\d{1,3}\.?$/.test(c.text))?.text.replace(".", "");
        const n = numbered || String(rowNo);
        cells.forEach((cell, ci) => {
          if (cell.text || cell.nested.length) return;
          const column = labelOf(header[ci].text);
          fields.push({
            key: keyOf(`${column} ${ti + 1} ${segment} ${n}`, used),
            label: `${column} (row ${n})`,
            kind: "cell",
            para: paraAt(cell.start),
            table: `${ti}:${segment}`,
            column,
            columnIndex: ci,
            row: n,
            quantity: QUANTITY.test(header[ci].text),
          });
        });
        return;
      }
      header = header && cells.length === header.length ? header : null;
      // Label cell beside an empty cell ("Name: | ____").
      cells.forEach((cell, ci) => {
        const next = cells[ci + 1];
        if (next && !next.text && !next.nested.length && labelLike(cell.text) && !/^\d+$/.test(cell.text) && !HAS_BLANK.test(cell.text))
          fields.push({ key: keyOf(cell.text, used), label: labelOf(cell.text), kind: "cell", para: paraAt(next.start) });
        BLANK.lastIndex = 0;
      });
    });
  });
  // Paragraphs: "Label: ______" blanks (several per line) and "Label:" at the end.
  paras.forEach((p, pi) => {
    if (p.box || !p.text.trim()) return;
    let n = 0;
    let last = 0;
    for (const m of p.text.matchAll(BLANK)) {
      const before = p.text.slice(last, m.index);
      const label = before.split(/_{3,}/).pop();
      if (labelLike(label)) fields.push({ key: keyOf(label, used), label: labelOf(label), kind: "blank", para: pi, index: n });
      n++;
      last = m.index + m[0].length;
    }
    // "Approved:" — but not a line of several labels ("Prepared by: Verified by:").
    const labelsOnLine = (p.text.match(/[A-Za-z][^:：]{0,40}[:：]/g) || []).length;
    if (!n && !inCell.has(pi) && labelsOnLine === 1 && /[:：]\s*$/.test(p.text) && labelLike(p.text))
      fields.push({ key: keyOf(p.text, used), label: labelOf(p.text), kind: "after", para: pi });
  });
  // In reading order. A label repeated in several sections of the form
  // ("Academic Year" on each page) is numbered by its occurrence.
  const ordered = fields.filter((f) => f.para >= 0).sort((a, b) => a.para - b.para || (a.index || 0) - (b.index || 0));
  const seen = new Map();
  for (const f of ordered) {
    if (f.table) continue;
    const k = f.label.toLowerCase();
    f.occurrence = seen.get(k) || 0;
    seen.set(k, f.occurrence + 1);
  }
  for (const f of ordered) if (!f.table && seen.get(f.label.toLowerCase()) > 1) f.label = `${f.label} (part ${f.occurrence + 1})`;
  return ordered.slice(0, MAX_FIELDS);
}
// The run properties (font, size) of a paragraph's last run, without bold.
const runProps = (pxml) => {
  const all = [...pxml.matchAll(/<w:rPr>[\s\S]*?<\/w:rPr>/g)];
  return all.length ? all.at(-1)[0].replace(/<w:b\/>|<w:bCs\/>|<w:b w:val="[^"]*"\/>/g, "") : "";
};
const run = (props, text) => `<w:r>${props}<w:t xml:space="preserve">${encode(text)}</w:t></w:r>`;
function appendRun(pxml, text) {
  if (/\/>$/.test(pxml) && !pxml.includes("</w:p>")) return pxml.replace(/\/>$/, `>${run("", text)}</w:p>`);
  return pxml.replace(/<\/w:p>$/, `${run(runProps(pxml), text)}</w:p>`);
}
// Replaces the index-th blank (underscores) of a paragraph with the value,
// editing the <w:t> nodes the blank spans.
function replaceBlank(pxml, index, value) {
  const nodes = [...pxml.matchAll(/(<w:t(?:\s[^>]*)?>)([^<]*)(<\/w:t>)/g)].map((m) => ({ m, text: decode(m[2]) }));
  const text = nodes.map((n) => n.text).join("");
  const blank = [...text.matchAll(BLANK)][index];
  if (!blank) return appendRun(pxml, ` ${value}`);
  const [from, to] = [blank.index, blank.index + blank[0].length];
  let pos = 0;
  let placed = false;
  for (const n of nodes) {
    const [s, e] = [pos, pos + n.text.length];
    pos = e;
    if (e <= from || s >= to) continue;
    const keepBefore = n.text.slice(0, Math.max(0, from - s));
    const keepAfter = n.text.slice(Math.min(n.text.length, to - s));
    n.text = keepBefore + (placed ? "" : value) + keepAfter;
    placed = true;
    n.changed = true;
  }
  let out = "";
  let last = 0;
  for (const n of nodes) {
    out += pxml.slice(last, n.m.index);
    out += n.changed ? `<w:t xml:space="preserve">${encode(n.text)}</w:t>` : n.m[0];
    last = n.m.index + n.m[0].length;
  }
  return out + pxml.slice(last);
}
async function fillDocx(file, fields, values, out) {
  const zip = await JSZip.loadAsync(fs.readFileSync(file));
  const xml = await zip.file("word/document.xml").async("string");
  const paras = paragraphs(xml);
  const edits = new Map();
  for (const f of fields) {
    const value = clean(values[f.key] || "");
    if (!value) continue;
    (edits.get(f.para) || edits.set(f.para, []).get(f.para)).push({ f, value });
  }
  let result = "";
  let last = 0;
  paras.forEach((p, i) => {
    let pxml = p.xml;
    // Later blanks first, so earlier blank positions stay valid.
    for (const { f, value } of (edits.get(i) || []).sort((a, b) => (b.f.index || 0) - (a.f.index || 0)))
      pxml = f.kind === "blank" ? replaceBlank(pxml, f.index, value) : appendRun(pxml, f.kind === "after" ? ` ${value}` : value);
    result += xml.slice(last, p.start) + pxml;
    last = p.end;
  });
  zip.file("word/document.xml", result + xml.slice(last));
  fs.writeFileSync(out, await zip.generateAsync({ type: "nodebuffer", compression: "DEFLATE" }));
}

/* --------------------------------- Excel --------------------------------- */

const colNum = (ref) => [...ref.replace(/\d+/g, "")].reduce((n, ch) => n * 26 + ch.charCodeAt(0) - 64, 0);
const colName = (n) => {
  let s = "";
  for (; n > 0; n = Math.floor((n - 1) / 26)) s = String.fromCharCode(65 + ((n - 1) % 26)) + s;
  return s;
};
async function sheetCells(zip) {
  const shared = [];
  const sst = await zip.file("xl/sharedStrings.xml")?.async("string");
  if (sst) for (const si of sst.matchAll(/<si>([\s\S]*?)<\/si>/g)) shared.push(decode([...si[1].matchAll(/<t(?:\s[^>]*)?>([^<]*)<\/t>/g)].map((t) => t[1]).join("")));
  const name = Object.keys(zip.files).filter((n) => /^xl\/worksheets\/sheet\d+\.xml$/.test(n)).sort()[0];
  if (!name) return null;
  const xml = await zip.file(name).async("string");
  const cells = new Map();
  for (const c of xml.matchAll(/<c r="([A-Z]+\d+)"([^>]*?)(?:\/>|>([\s\S]*?)<\/c>)/g)) {
    const [, ref, attrs, inner = ""] = c;
    let text = "";
    if (/t="s"/.test(attrs)) text = shared[Number(/<v>(\d+)<\/v>/.exec(inner)?.[1])] || "";
    else if (/t="inlineStr"/.test(attrs)) text = decode([...inner.matchAll(/<t(?:\s[^>]*)?>([^<]*)<\/t>/g)].map((t) => t[1]).join(""));
    else text = /<v>([^<]*)<\/v>/.exec(inner)?.[1] || "";
    cells.set(ref, clean(text));
  }
  const merged = [...xml.matchAll(/<mergeCell ref="([A-Z]+\d+):([A-Z]+\d+)"/g)].map((m) => [m[1], m[2]]);
  return { name, xml, cells, merged };
}
async function xlsxFields(file) {
  const zip = await JSZip.loadAsync(fs.readFileSync(file));
  const sheet = await sheetCells(zip);
  if (!sheet) return [];
  const used = new Set();
  const fields = [];
  // The cell a merged range starts at stands for the whole range.
  const coveredBy = (ref) => sheet.merged.find(([a, b]) => {
    const [r, ra, rb] = [ref, a, b].map((x) => Number(x.replace(/[A-Z]+/, "")));
    const [c, ca, cb] = [ref, a, b].map(colNum);
    return r >= ra && r <= rb && c >= ca && c <= cb;
  });
  const endCol = (ref) => colNum(coveredBy(ref)?.[1] || ref);
  const rowOf = (ref) => Number(ref.replace(/[A-Z]+/, ""));
  // Cells by row and column (formatted empty cells included).
  const grid = new Map();
  for (const [ref, text] of sheet.cells) (grid.get(rowOf(ref)) || grid.set(rowOf(ref), new Map()).get(rowOf(ref))).set(colNum(ref), text);
  const rowNumbers = [...grid.keys()].sort((x, y) => x - y);
  const numberLike = (t) => /^\d{1,3}\.?$/.test(t || "");

  // Tables: a row of two or more column headings (no colons), then rows
  // whose cells under them are empty or a row number.
  const headingRefs = new Set();
  let tableNo = 0;
  for (const r of rowNumbers) {
    const row = grid.get(r);
    const heads = [...row.keys()]
      .sort((x, y) => x - y)
      .filter((c) => {
        const ref = `${colName(c)}${r}`;
        const cover = coveredBy(ref);
        const text = row.get(c);
        return (!cover || cover[0] === ref) && text && labelLike(text) && !/[:：]\s*$/.test(text) && !HAS_BLANK.test(text) && !/^\d/.test(text);
      });
    if (heads.length < 2) continue;
    const data = [];
    for (const r2 of rowNumbers.filter((x) => x > r)) {
      const texts = heads.map((c) => grid.get(r2).get(c));
      if (texts.every((t) => t === undefined)) break; // the table's rows end
      if (texts.some((t) => t && !numberLike(t))) break; // totals, signatures
      data.push(r2);
      if (data.length >= 60) break;
    }
    if (!data.length) continue;
    tableNo++;
    heads.forEach((c) => headingRefs.add(`${colName(c)}${r}`));
    // A totals row right below ("Total" with empty cells under the columns).
    const after = rowNumbers.find((x) => x > data.at(-1));
    const totalRow = after === data.at(-1) + 1 ? grid.get(after) : null;
    const totalLabel = totalRow && [...totalRow.entries()].find(([c, t]) => t && labelLike(t) && !heads.slice(1).includes(c));
    if (totalLabel && heads.slice(1).every((c) => !totalRow.get(c))) {
      headingRefs.add(`${colName(totalLabel[0])}${after}`);
      heads.forEach((c, hi) => {
        if (totalRow.get(c) !== undefined || hi === 0) {
          if (hi === 0) return;
          const column = labelOf(row.get(c));
          fields.push({
            key: keyOf(`${column} x${tableNo} ${totalLabel[1]}`, used),
            label: `${column} (${labelOf(totalLabel[1])})`,
            kind: "xcell",
            ref: `${colName(c)}${after}`,
            order: after * 1000 + c,
          });
        }
      });
    }
    data.forEach((r2, i) => {
      const n = heads.map((c) => grid.get(r2).get(c)).find(numberLike)?.replace(".", "") || String(i + 1);
      heads.forEach((c, hi) => {
        if (grid.get(r2).get(c)) return; // the row number itself
        const column = labelOf(row.get(c));
        fields.push({
          key: keyOf(`${column} x${tableNo} ${n}`, used),
          label: `${column} (row ${n})`,
          kind: "xcell",
          ref: `${colName(c)}${r2}`,
          table: `x${tableNo}`,
          column,
          columnIndex: hi,
          row: n,
          quantity: QUANTITY.test(column),
          order: r2 * 1000 + c,
        });
      });
    });
  }

  // Single fields: "Label: ____" in a cell, or a label cell beside an empty one.
  for (const [ref, text] of sheet.cells) {
    if (!text || headingRefs.has(ref)) continue;
    const row = rowOf(ref);
    if (HAS_BLANK.test(text)) {
      const label = text.split(/_{3,}/)[0];
      if (labelLike(label)) fields.push({ key: keyOf(label, used), label: labelOf(label), kind: "xcell", ref, keepLabel: label.trim(), order: row * 1000 + colNum(ref) });
      continue;
    }
    if (!labelLike(text) || /^\d/.test(text)) continue;
    const next = `${colName(endCol(ref) + 1)}${row}`;
    if (!sheet.cells.get(next) && (/[:：]\s*$/.test(text) || sheet.cells.has(next)) && !fields.some((f) => f.ref === next))
      fields.push({ key: keyOf(text, used), label: labelOf(text), kind: "xcell", ref: next, order: row * 1000 + colNum(next) });
  }
  return fields.sort((x, y) => x.order - y.order).slice(0, MAX_FIELDS);
}
async function fillXlsx(file, fields, values, out) {
  const zip = await JSZip.loadAsync(fs.readFileSync(file));
  const sheet = await sheetCells(zip);
  let xml = sheet.xml;
  for (const f of fields) {
    const value = clean(values[f.key] || "");
    if (!value) continue;
    const text = f.keepLabel ? `${f.keepLabel} ${value}` : value;
    const cell = (style) => `<c r="${f.ref}"${style} t="inlineStr"><is><t xml:space="preserve">${encode(text)}</t></is></c>`;
    const existing = new RegExp(`<c r="${f.ref}"([^>]*?)(?:/>|>[\\s\\S]*?</c>)`).exec(xml);
    if (existing) {
      const style = /\ss="\d+"/.exec(existing[1])?.[0] || "";
      xml = xml.slice(0, existing.index) + cell(style) + xml.slice(existing.index + existing[0].length);
      continue;
    }
    const rowNo = f.ref.replace(/[A-Z]+/, "");
    const row = new RegExp(`<row r="${rowNo}"[^>]*?(?:/>|>([\\s\\S]*?)</row>)`).exec(xml);
    if (!row) {
      // Rows are kept in order; insert a new row before the first later one.
      const later = [...xml.matchAll(/<row r="(\d+)"/g)].find((m) => Number(m[1]) > Number(rowNo));
      const at = later ? later.index : xml.indexOf("</sheetData>");
      xml = xml.slice(0, at) + `<row r="${rowNo}">${cell("")}</row>` + xml.slice(at);
      continue;
    }
    // Cells within a row are kept in column order.
    let rowXml = row[0].endsWith("/>") ? row[0].replace(/\/>$/, `></row>`) : row[0];
    const after = [...rowXml.matchAll(/<c r="([A-Z]+)\d+"/g)].find((m) => colNum(m[1]) > colNum(f.ref));
    rowXml = after ? rowXml.slice(0, after.index) + cell("") + rowXml.slice(after.index) : rowXml.replace(/<\/row>$/, `${cell("")}</row>`);
    xml = xml.slice(0, row.index) + rowXml + xml.slice(row.index + row[0].length);
  }
  zip.file(sheet.name, xml);
  fs.writeFileSync(out, await zip.generateAsync({ type: "nodebuffer", compression: "DEFLATE" }));
}

/* ---------------------------------- PDF ---------------------------------- */

let pdfjsPromise;
const pdfjs = () => (pdfjsPromise ??= import("pdfjs-dist/legacy/build/pdf.mjs"));
async function pdfLines(file) {
  const lib = await pdfjs();
  const task = lib.getDocument({ data: new Uint8Array(fs.readFileSync(file)), isEvalSupported: false, useSystemFonts: false, verbosity: 0 });
  try {
    const doc = await task.promise;
    const lines = [];
    for (let n = 1; n <= Math.min(doc.numPages, 10); n++) {
      const page = await doc.getPage(n);
      const items = (await page.getTextContent()).items.filter((i) => i.str);
      const rows = [];
      for (const it of items) {
        const [x, y] = [it.transform[4], it.transform[5]];
        const size = Math.hypot(it.transform[2], it.transform[3]) || 10;
        let row = rows.find((r) => Math.abs(r.y - y) < size * 0.4);
        if (!row) rows.push((row = { y, size, items: [] }));
        row.items.push({ x, w: it.width, str: it.str });
      }
      for (const r of rows) {
        r.items.sort((a, b) => a.x - b.x);
        lines.push({ page: n - 1, y: r.y, size: r.size, items: r.items });
      }
    }
    return lines;
  } finally {
    await task.destroy();
  }
}
async function pdfFields(file) {
  const used = new Set();
  const fields = [];
  for (const line of await pdfLines(file)) {
    // Character positions: each item's width is shared by its characters.
    const chars = [];
    for (const it of line.items) {
      if (chars.length && it.x - chars.at(-1).x1 > line.size * 0.25) chars.push({ ch: " ", x: chars.at(-1).x1, x1: it.x });
      const cw = it.w / Math.max(1, it.str.length);
      [...it.str].forEach((ch, i) => chars.push({ ch, x: it.x + i * cw, x1: it.x + (i + 1) * cw }));
    }
    const text = chars.map((c) => c.ch).join("");
    let last = 0;
    let n = 0;
    for (const m of text.matchAll(BLANK)) {
      const label = text.slice(last, m.index).split(/_{3,}/).pop();
      if (labelLike(label)) fields.push({ key: keyOf(label, used), label: labelOf(label), kind: "pdf", page: line.page, x: chars[m.index].x + 2, y: line.y + 1.5, size: Math.min(11, line.size) });
      last = m.index + m[0].length;
      n++;
    }
    if (!n && /[:：]\s*$/.test(text) && labelLike(text))
      fields.push({ key: keyOf(text, used), label: labelOf(text), kind: "pdf", page: line.page, x: chars.at(-1).x1 + 4, y: line.y, size: Math.min(11, line.size) });
  }
  return fields.slice(0, MAX_FIELDS);
}
// Standard PDF fonts only cover Windows-1252 characters.
const winAnsi = (s) => s.normalize("NFC").replace(/[^\x20-\x7E -ÿ–—‘’“”…]/g, "?");
async function fillPdf(file, fields, values, out) {
  const { PDFDocument, StandardFonts, rgb } = require("pdf-lib");
  const doc = await PDFDocument.load(fs.readFileSync(file));
  const font = await doc.embedFont(StandardFonts.Helvetica);
  for (const f of fields) {
    const value = clean(values[f.key] || "");
    if (value) doc.getPage(f.page).drawText(winAnsi(value), { x: f.x, y: f.y, size: f.size, font, color: rgb(0.05, 0.1, 0.45) });
  }
  fs.writeFileSync(out, await doc.save());
}

/* ------------------------------ public API ------------------------------ */

const FORMATS = { ".docx": [docxFields, fillDocx], ".xlsx": [xlsxFields, fillXlsx], ".pdf": [pdfFields, fillPdf] };
const fillable = (name) => !!FORMATS[path.extname(name).toLowerCase()];
async function fieldsOf(file, name = file) {
  const format = FORMATS[path.extname(name).toLowerCase()];
  return format ? format[0](file) : [];
}
async function fill(file, name, fields, values, out) {
  const format = FORMATS[path.extname(name).toLowerCase()];
  if (!format) throw new Error("This kind of blank form can't be filled in automatically.");
  await format[1](file, fields, values, out);
  return out;
}

// Comparable form of a label or OCR line: lowercase letters and digits.
const norm = (s) => s.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
const baseLabel = (f) => f.label.replace(/ \(part \d+\)$/, "");
/**
 * Values for the fields, read from the hard copy: `text` is its OCR text;
 * `layout` (pages of lines with word positions) places table rows under
 * their column headings; text already printed on the blank form
 * (`blankText`, e.g. "<Name & Signature of DOI>") is never a value.
 */
function valuesFrom(fields, text, { blankText = "", layout = null } = {}) {
  const lines = String(text || "").split(/\r?\n/).map((l) => l.replace(/\s+/g, " ").trim()).filter(Boolean);
  const normLines = lines.map(norm);
  const printed = ` ${norm(blankText)} `;
  const isPrinted = (v) => {
    const n = norm(v);
    return n.length >= 3 && printed.includes(` ${n} `);
  };
  const labels = [...new Set(fields.filter((f) => !f.table).map((f) => norm(baseLabel(f))).filter((l) => l.length >= 2))];
  const values = {};
  // The n-th place a label occurs: exact words, or the same word stems.
  const find = (label, nth = 0) => {
    const want = norm(label);
    if (!want) return null;
    const hits = [];
    for (let i = 0; i < lines.length; i++) {
      const at = normLines[i].indexOf(want);
      if (at >= 0) hits.push({ i, end: rawOffset(lines[i], at + want.length) });
    }
    if (!hits.length) {
      const stems = want.split(" ").map((w) => w.slice(0, 5));
      for (let i = 0; i < lines.length; i++) {
        const words = normLines[i].split(" ");
        const start = words.findIndex((w, k) => stems.every((s, j) => (words[k + j] || "").startsWith(s)));
        if (start >= 0) hits.push({ i, end: rawOffset(lines[i], words.slice(0, start + stems.length).join(" ").length) });
      }
    }
    return hits[nth] || null;
  };
  const tidy = (v) =>
    v
      .replace(/^[\s:：.\-–—_|([{«»]+/, "")
      .replace(/[\s_|=~\-–—]+$/, "") // underline and rule remnants after the value
      .replace(/_{2,}/g, " ")
      .trim();
  // A value stops where the next label on the same line starts.
  const cut = (v) => {
    const nv = norm(v);
    let stop = v.length;
    for (const l of labels) {
      const at = nv.indexOf(` ${l}`);
      if (at >= 0) stop = Math.min(stop, rawOffset(v, at));
    }
    return v.slice(0, stop);
  };
  const keep = (key, v) => {
    if (v && !isPrinted(v)) values[key] = v.slice(0, 300);
  };
  for (const f of fields) {
    if (f.table || f.row) continue;
    const hit = find(baseLabel(f), f.occurrence || 0);
    if (!hit) continue;
    let v = tidy(cut(lines[hit.i].slice(hit.end)));
    const next = lines[hit.i + 1];
    if (!v && next && !labels.some((l) => norm(next).startsWith(l))) v = tidy(cut(next));
    keep(f.key, v);
  }
  // Tables: from word positions under the headings when the photo's layout
  // is known, otherwise from numbered lines ("1  Transcript of Records  2").
  const groups = new Map();
  for (const f of fields) if (f.table) (groups.get(f.table) || groups.set(f.table, []).get(f.table)).push(f);
  for (const cells of groups.values()) {
    const placed = layout ? tableFromLayout(cells, layout, labels) : null;
    if (placed) {
      for (const [key, v] of Object.entries(placed)) keep(key, v);
      continue;
    }
    const columns = [...new Map(cells.map((f) => [f.columnIndex, f.column])).values()];
    const headerAt = normLines.findIndex((l) => columns.filter((c) => l.includes(norm(c))).length >= Math.min(2, columns.length));
    if (headerAt < 0) continue;
    for (const rowNo of [...new Set(cells.map((f) => f.row))]) {
      const line = lines.slice(headerAt + 1).find((l) => new RegExp(`^${rowNo}[.)]?\\s+\\S`).test(l));
      if (!line) continue;
      let rest = line.replace(new RegExp(`^${rowNo}[.)]?\\s+`), "").replace(/[|_]+/g, " ").trim();
      // Number columns take numbers from the right; the rest is the text.
      const row = cells.filter((f) => f.row === rowNo).sort((x, y) => x.columnIndex - y.columnIndex);
      const tokens = rest.split(/\s+/).filter(Boolean);
      for (const f of [...row].reverse()) {
        if (!f.quantity) continue;
        if (tokens.length > 1 && /^\d+(?:[.,]\d+)*$/.test(tokens.at(-1))) keep(f.key, tokens.pop());
      }
      const textCell = row.find((f) => !f.quantity);
      if (textCell && tokens.length) keep(textCell.key, tokens.join(" "));
    }
  }
  return values;
}
/**
 * A table's rows read from word positions: the heading line gives each
 * column's position; each text line below it is a row, its words going to
 * the nearest column. Stops at the next label of the form.
 */
function tableFromLayout(cells, layout, labels) {
  const columns = [...new Map(cells.map((f) => [f.columnIndex, f.column])).entries()].sort((a, b) => a[0] - b[0]);
  const first = (label) => norm(label).split(" ").filter((w) => w.length >= 3 || /\d/.test(w))[0] || norm(label).split(" ")[0];
  for (const lines of layout) {
    for (let li = 0; li < lines.length; li++) {
      // Heading words may wrap onto the next line ("No. of Work Days / (Weeks)").
      const near = lines.filter((l) => Math.abs(l.bbox.y0 - lines[li].bbox.y0) < (lines[li].bbox.y1 - lines[li].bbox.y0) * 1.6);
      const words = near.flatMap((l) => l.words || []);
      const centers = columns.map(([, label]) => {
        const want = first(label);
        const w = words.find((x) => norm(x.text).startsWith(want.slice(0, 4)));
        return w ? (w.bbox.x0 + w.bbox.x1) / 2 : null;
      });
      if (centers.filter((c) => c !== null).length < Math.min(2, columns.length)) continue;
      // Missing columns: spread between the found ones.
      const known = centers.map((c, i) => [i, c]).filter(([, c]) => c !== null);
      const at = centers.map((c, i) => {
        if (c !== null) return c;
        const left = [...known].reverse().find(([k]) => k < i), right = known.find(([k]) => k > i);
        if (left && right) return left[1] + ((right[1] - left[1]) * (i - left[0])) / (right[0] - left[0]);
        const step = known.length > 1 ? (known.at(-1)[1] - known[0][1]) / (known.at(-1)[0] - known[0][0]) : 200;
        return left ? left[1] + step * (i - left[0]) : right[1] - step * (right[0] - i);
      });
      const headingBottom = Math.max(...near.map((l) => l.bbox.y1));
      const rowsByNumber = [...new Set(cells.map((f) => f.row))];
      const out = {};
      let row = 0;
      for (const l of lines.filter((x) => x.bbox.y0 >= headingBottom - 2).sort((a, b) => a.bbox.y0 - b.bbox.y0)) {
        const text = norm(l.text);
        if (!text) continue;
        if (labels.some((lab) => lab.length >= 4 && text.startsWith(lab)) || /\b(rev|page)\b/.test(text)) break;
        if (row >= rowsByNumber.length) break;
        const parts = columns.map(() => []);
        for (const w of l.words || []) {
          if (!/[A-Za-z0-9]/.test(w.text)) continue;
          const cx = (w.bbox.x0 + w.bbox.x1) / 2;
          let best = 0;
          at.forEach((c, i) => {
            if (Math.abs(cx - c) < Math.abs(cx - at[best])) best = i;
          });
          parts[best].push(w.text);
        }
        if (!parts.some((p) => p.length)) continue;
        const rowNo = rowsByNumber[row++];
        columns.forEach(([index], ci) => {
          const field = cells.find((f) => f.row === rowNo && f.columnIndex === index);
          const value = parts[ci].join(" ").replace(/^[|_]+|[|_]+$/g, "").trim();
          if (field && value) out[field.key] = value;
        });
      }
      return out;
    }
  }
  return null;
}
// Offset in the raw line that corresponds to an offset in its normalized form.
function rawOffset(raw, normOffset) {
  let n = 0;
  let inWord = false;
  let count = 0;
  for (let i = 0; i < raw.length; i++) {
    const alnum = /[a-z0-9]/i.test(raw[i]);
    if (alnum) {
      if (!inWord && count > 0) n++; // the single space between words
      inWord = true;
      n++;
      count++;
    } else inWord = false;
    if (n >= normOffset && alnum) return i + 1;
  }
  return raw.length;
}

module.exports = { fieldsOf, valuesFrom, fill, fillable };
