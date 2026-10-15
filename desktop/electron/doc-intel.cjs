// Document intelligence for filing: reads the text of uploaded files
// (Word, Excel, PowerPoint, PDF, text) and scans (images, scanned PDFs, via
// offline OCR), finds BISU document codes such as "F-AQA-INS-006 | Rev. 2 |
// 07/01/24", resolves them against the official registry (official-forms.json,
// captured from the BISU Doc Repository), checks the revision, and detects the
// filing office from the document header. Everything runs on the main server;
// nothing is sent to an online service.
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const yauzl = require("yauzl");

const MAX_TEXT = 200000; // characters stored per file
const MAX_PDF_PAGES = 40;
const OCR_PAGES = 3; // scanned PDFs: first pages are enough to classify
const CLUSTERS = {
  ADF: "Administration and Finance",
  AQA: "Academic Affairs and Quality Assurance",
  RIE: "Research, Innovation and Extension",
  SAS: "Student Affairs and Services",
  OTP: "Office of the President",
  QMS: "Quality Management System",
};
const KINDS = { F: "form", SP: "procedure", M: "manual" };

/* ------------------------------- registry ------------------------------- */

// The built-in list (official-forms.json) plus forms the DCO added or
// updated from uploaded files (new BISU forms, newer revisions); the
// workspace supplies those with setAddedForms.
let registryCache;
let added = [];
function setAddedForms(forms) {
  added = Array.isArray(forms) ? forms : [];
  registryCache = null;
}
function registry() {
  if (registryCache) return registryCache;
  const builtIn = require("./official-forms.json");
  const merged = new Map(builtIn.forms.map((f) => [f.code, { ...f, added: false }]));
  for (const f of added) merged.set(f.code, { ...merged.get(f.code), ...f, added: true, builtIn: merged.has(f.code) && !merged.get(f.code).added });
  const data = { ...builtIn, forms: [...merged.values()].sort((a, b) => a.code.localeCompare(b.code)) };
  data.count = data.forms.length;
  const byKey = new Map(); // F|AQA|INS|6 -> entry (sequence compared as a number)
  const byLoose = new Map(); // F|INS|6 -> [entries] (cluster ignored)
  for (const f of data.forms) {
    const [kind, cluster, office, seq] = f.code.split("-");
    byKey.set(`${kind}|${cluster}|${office}|${Number(seq)}`, f);
    const loose = `${kind}|${office}|${Number(seq)}`;
    byLoose.set(loose, [...(byLoose.get(loose) || []), f]);
  }
  registryCache = { ...data, byKey, byLoose };
  return registryCache;
}
const registryEntry = (code) => {
  // Hand-typed template codes may carry spaces or other dash characters.
  const p = String(code || "").toUpperCase().replace(/\s+/g, "").split(/[-‐‑‒–—_]/);
  return p.length === 4 ? registry().byKey.get(`${p[0]}|${p[1]}|${p[2]}|${Number(p[3])}`) || null : null;
};

/** The form's title: the first prominent line after the university header. */
const BOILERPLATE = /republic of the philippines|bohol island state university|^bisu\b|campus$|^office of|^college of|^department of|www\.|@|tel\.?|telefax|^page \d|\brev\.?\s*\d/i;
function guessTitle({ header = "", body = "" } = {}) {
  const lines = `${body}`.split(/\r?\n/).map((l) => l.replace(/\s+/g, " ").trim()).filter(Boolean).slice(0, 25);
  const headerLines = new Set(`${header}`.split(/\r?\n/).map((l) => l.trim().toLowerCase()));
  for (const line of lines) {
    if (headerLines.has(line.toLowerCase()) || BOILERPLATE.test(line) || CODE_RE.test(line.toUpperCase())) {
      CODE_RE.lastIndex = 0;
      continue;
    }
    if (/[:：_]/.test(line) || line.length < 4 || line.length > 90 || !/[A-Za-z]{3}/.test(line)) continue;
    const letters = line.replace(/[^A-Za-z]/g, "");
    // Titles are usually in capitals; otherwise take a short heading-like line.
    if (letters && (letters === letters.toUpperCase() || line.split(" ").length <= 8)) return titleCase(line);
  }
  return null;
}
const SMALL = new Set(["a", "an", "and", "as", "at", "by", "for", "in", "of", "on", "or", "the", "to", "with"]);
function titleCase(line) {
  if (line !== line.toUpperCase()) return line;
  return line
    .toLowerCase()
    .split(" ")
    .map((w, i) => (i && SMALL.has(w) ? w : w.replace(/(^|[-/(])([a-z])/g, (m, a, b) => a + b.toUpperCase())))
    .join(" ")
    .replace(/\b(Bisu|Hte|Ojt|Id|Hr|Ppmp|Pr|Po|Dtr|Ipcr|Opcr)\b/g, (w) => w.toUpperCase());
}

/* ---------------------------- code detection ---------------------------- */

// OCR confuses look-alike characters; letters in number positions and vice
// versa are mapped back before matching against the registry.
const toDigits = (s) => s.replace(/[Oo]/g, "0").replace(/[IlL|]/g, "1").replace(/S/g, "5").replace(/B/g, "8").replace(/Z/g, "2");
const toLetters = (s) => s.replace(/0/g, "O").replace(/1/g, "I").replace(/5/g, "S").replace(/8/g, "B").replace(/2/g, "Z");
const DASH = "[-‐‑‒–—―_.~:]";
const CODE_RE = new RegExp(
  `(?<![A-Z0-9])(F|SP|M)\\s*${DASH}\\s*([A-Z0-9]{2,4})\\s*${DASH}\\s*([A-Z0-9]{2,5})\\s*${DASH}\\s*([0-9OoIlSB]{1,4})(?![0-9A-Za-z])`,
  "g",
);
function editDistance1(a, b) {
  if (a === b) return true;
  if (Math.abs(a.length - b.length) > 1) return false;
  let i = 0, j = 0, edits = 0;
  while (i < a.length && j < b.length) {
    if (a[i] === b[j]) { i++; j++; continue; }
    if (++edits > 1) return false;
    if (a.length > b.length) i++;
    else if (b.length > a.length) j++;
    else { i++; j++; }
  }
  return edits + (a.length - i) + (b.length - j) <= 1;
}
function resolveCode(kind, cluster, office, seqRaw) {
  const reg = registry();
  const seq = Number(toDigits(seqRaw));
  const variants = [[cluster, office], [toLetters(cluster), toLetters(office)]];
  for (const [c, o] of variants) {
    const exact = reg.byKey.get(`${kind}|${c}|${o}|${seq}`);
    if (exact) return { entry: exact, match: c === cluster && o === office ? "exact" : "corrected" };
  }
  // The form's own footer may carry the wrong cluster (e.g. F-ADF-INS-016
  // for the AQA form F-AQA-INS-016): kind + office + number still identify it.
  // Only when the printed cluster is a BISU cluster, or one misread letter
  // away from the form's own: F-XYZ-QAS-001 is not F-AQA-QAS-001.
  for (const [c, o] of variants) {
    const loose = reg.byLoose.get(`${kind}|${o}|${seq}`);
    if (loose?.length === 1 && (CLUSTERS[c] || editDistance1(c, loose[0].code.split("-")[1])))
      return { entry: loose[0], match: "corrected" };
  }
  // One misread letter in the cluster or office.
  const near = reg.forms.filter((f) => {
    const [k, c, o, s] = f.code.split("-");
    return k === kind && Number(s) === seq && editDistance1(c, toLetters(cluster)) && editDistance1(o, toLetters(office));
  });
  if (near.length === 1) return { entry: near[0], match: "corrected" };
  return { entry: null, match: "unregistered" };
}
function footerDetails(text) {
  const rev = /\bRev(?:ision)?\s*\.?\s*(?:No\.?\s*)?([0-9OoIl]{1,2})\b/i.exec(text);
  const date = /\b(\d{1,2})\s*[/.-]\s*(\d{1,2})\s*[/.-]\s*(\d{2,4})\b/.exec(text);
  let effective = null;
  if (date) {
    let [, mm, dd, yy] = date;
    if (yy.length === 2) yy = `20${yy}`;
    const m = Number(mm), d = Number(dd);
    if (m >= 1 && m <= 12 && d >= 1 && d <= 31) effective = `${yy}-${String(m).padStart(2, "0")}-${String(d).padStart(2, "0")}`;
  }
  return { revision: rev ? Number(toDigits(rev[1])) : null, effective };
}
/** All code occurrences, best first: footer, then with revision, then registered. */
function findCodes(zones) {
  const found = [];
  for (const [zone, raw] of Object.entries(zones)) {
    if (!raw) continue;
    const text = raw.toUpperCase();
    for (const m of text.matchAll(CODE_RE)) {
      const [, kind, cluster, office, seq] = m;
      const resolved = resolveCode(kind, cluster, office, seq);
      const after = raw.slice(m.index + m[0].length, m.index + m[0].length + 90);
      const details = footerDetails(after);
      const code = resolved.entry ? resolved.entry.code : `${kind}-${toLetters(cluster)}-${toLetters(office)}-${toDigits(seq).padStart(kind === "F" ? 3 : 2, "0")}`;
      const score = (zone === "footer" ? 8 : zone === "header" ? 3 : 0) + (details.revision !== null ? 4 : 0) + (resolved.match === "exact" ? 3 : resolved.match === "corrected" ? 2 : 0);
      found.push({ raw: m[0].replace(/\s+/g, ""), code, zone, ...resolved, ...details, score });
    }
  }
  return found.sort((a, b) => b.score - a.score);
}

/* ---------------------------- office detection ---------------------------- */

const STOP = new Set(["of", "the", "and", "for", "in", "on", "office", "university", "campus", "unit", "section", "services", "service", "department", "center", "centre", "bisu", "bohol", "island", "state"]);
// Words are compared by stem, so "Registrar" matches "Registration".
const stem = (w) => (w.length > 6 ? w.slice(0, 6) : w);
const words = (s) => s.toLowerCase().replace(/[^a-z0-9 ]+/g, " ").split(/\s+/).filter((w) => w.length > 1 && !STOP.has(w)).map(stem);
/** Office named in a filled-in header ("Office of the Registrar", "College of …"). */
function detectOffice(text, offices) {
  const head = (text || "").slice(0, 2500);
  const phrases = [];
  for (const re of [/office\s+of\s+the\s+([^\n|]{3,90})/gi, /college\s+of\s+([^\n|]{3,90})/gi, /\n\s*([A-Za-z ,&]{4,70})\s+office\b/gi]) {
    for (const m of head.matchAll(re)) {
      const phrase = m[1].trim();
      // Blank template lines ("Office of the ________", "<College>") are not answers.
      if (/_{2,}|<[^>]*>|\[[^\]]*\]/.test(phrase) || words(phrase).length === 0) continue;
      phrases.push({ phrase: re.source.startsWith("college") ? `College of ${phrase}` : phrase, evidence: m[0].replace(/\s+/g, " ").trim() });
    }
  }
  let best = null;
  for (const { phrase, evidence } of phrases) {
    const pw = new Set(words(phrase));
    for (const o of offices) {
      const ow = words(o.name);
      if (!ow.length) continue;
      const hits = ow.filter((w) => pw.has(w)).length;
      const score = hits / ow.length - Math.max(0, pw.size - hits) * 0.05;
      if (hits && score >= 0.6 && (!best || score > best.score)) best = { id: o.id, code: o.code, name: o.name, evidence, score };
    }
  }
  // An office code written on its own in the header, e.g. "(CCIS)".
  if (!best)
    for (const o of offices) {
      if (o.code.length >= 3 && new RegExp(`\\(\\s*${o.code}\\s*\\)`).test(head)) {
        best = { id: o.id, code: o.code, name: o.name, evidence: `(${o.code})`, score: 0.7 };
        break;
      }
    }
  return best;
}

/* ---------------------------- text extraction ---------------------------- */

const decodeXml = (s) =>
  s.replace(/&lt;/g, "<").replace(/&gt;/g, ">").replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&#(\d+);/g, (_, n) => String.fromCharCode(Number(n))).replace(/&amp;/g, "&");
const xmlText = (xml) =>
  decodeXml(
    xml
      .replace(/<w:tab\/>|<a:tab\/>/g, "\t")
      .replace(/<\/w:p>|<\/a:p>|<w:br\/>|<a:br\/>|<\/row>/g, "\n")
      .replace(/<\/c>|<\/si>/g, " ")
      .replace(/<[^>]+>/g, ""),
  )
    .replace(/[ \t]+\n/g, "\n")
    .replace(/\n{3,}/g, "\n\n")
    .trim();
async function zipEntries(filePath, wanted) {
  const zip = await yauzl.openPromise(filePath);
  const out = {};
  let total = 0;
  try {
    for await (const entry of zip.eachEntry()) {
      if (!wanted(entry.fileName)) continue;
      total += entry.uncompressedSize;
      if (total > 60 * 1024 * 1024) break;
      const stream = await zip.openReadStreamPromise(entry);
      const chunks = [];
      for await (const c of stream) chunks.push(c);
      out[entry.fileName] = Buffer.concat(chunks).toString("utf8");
    }
  } finally {
    zip.close();
  }
  return out;
}
const sorted = (o, re) => Object.keys(o).filter((k) => re.test(k)).sort((a, b) => a.localeCompare(b, "en", { numeric: true }));
async function extractOffice(filePath, ext) {
  if (ext === ".docx") {
    const parts = await zipEntries(filePath, (n) => /^word\/(document|header\d*|footer\d*)\.xml$/.test(n));
    const join = (re) => sorted(parts, re).map((k) => xmlText(parts[k])).join("\n");
    return { body: join(/document\.xml$/), header: join(/header\d*\.xml$/), footer: join(/footer\d*\.xml$/) };
  }
  if (ext === ".xlsx") {
    const parts = await zipEntries(filePath, (n) => /^xl\/(sharedStrings|worksheets\/sheet\d+)\.xml$/.test(n));
    const sheets = sorted(parts, /worksheets\/sheet\d+\.xml$/);
    // Excel print header/footer codes: &L &C &R sections, &P page, &N pages…
    const hf = (tag) =>
      sheets
        .flatMap((k) => [...parts[k].matchAll(new RegExp(`<${tag}[^>]*>([\\s\\S]*?)</${tag}>`, "g"))].map((m) => decodeXml(m[1])))
        .map((s) => s.replace(/&[LCR]/g, "  ").replace(/&[PNDTAFZ]/g, "").replace(/&"[^"]*"/g, "").replace(/&\d+/g, ""))
        .join("\n");
    const inline = sheets.map((k) => [...parts[k].matchAll(/<is>([\s\S]*?)<\/is>/g)].map((m) => xmlText(m[1])).join(" ")).join("\n");
    return {
      body: [xmlText(parts["xl/sharedStrings.xml"] || ""), inline].join("\n"),
      header: hf("oddHeader") + "\n" + hf("firstHeader"),
      footer: hf("oddFooter") + "\n" + hf("evenFooter") + "\n" + hf("firstFooter"),
    };
  }
  if (ext === ".pptx") {
    const parts = await zipEntries(filePath, (n) => /^ppt\/slides\/slide\d+\.xml$/.test(n));
    const slides = sorted(parts, /slide\d+\.xml$/).map((k) => xmlText(parts[k]));
    return { body: slides.join("\n\n"), header: slides[0] || "", footer: slides.map((s) => s.split("\n").slice(-3).join("\n")).join("\n") };
  }
  return null;
}
let pdfjsPromise;
const pdfjs = () => (pdfjsPromise ??= import("pdfjs-dist/legacy/build/pdf.mjs"));
async function extractPdf(buffer) {
  const lib = await pdfjs();
  const task = lib.getDocument({ data: new Uint8Array(buffer), isEvalSupported: false, disableFontFace: true, useSystemFonts: false, verbosity: 0 });
  const doc = await task.promise;
  const body = [], header = [], footer = [];
  try {
    for (let i = 1; i <= Math.min(doc.numPages, MAX_PDF_PAGES); i++) {
      const page = await doc.getPage(i);
      const { height } = page.getViewport({ scale: 1 });
      const content = await page.getTextContent();
      // Group text items into lines by their vertical position.
      const lines = new Map();
      for (const it of content.items) {
        if (!it.str) continue;
        const y = Math.round(it.transform[5] / 3) * 3;
        lines.set(y, [...(lines.get(y) || []), { x: it.transform[4], s: it.str }]);
      }
      const ordered = [...lines.entries()].sort((a, b) => b[0] - a[0]).map(([y, items]) => ({ y, text: items.sort((a, b) => a.x - b.x).map((t) => t.s).join(" ").replace(/\s+/g, " ").trim() }));
      for (const l of ordered) {
        if (!l.text) continue;
        body.push(l.text);
        if (l.y > height * 0.8) header.push(l.text);
        if (l.y < height * 0.12) footer.push(l.text);
      }
      page.cleanup();
    }
  } finally {
    await task.destroy();
  }
  return { body: body.join("\n"), header: header.join("\n"), footer: footer.join("\n") };
}
/** JPEG images embedded in a scanned PDF (scanners and phones store pages as JPEG). */
async function pdfPageImages(buffer, limit = OCR_PAGES) {
  const { PDFDocument, PDFName, PDFRawStream } = require("pdf-lib");
  const doc = await PDFDocument.load(buffer, { ignoreEncryption: true, updateMetadata: false });
  const images = [];
  for (const page of doc.getPages().slice(0, limit)) {
    const xobjects = page.node.Resources()?.lookup(PDFName.of("XObject"));
    let best = null;
    for (const key of xobjects?.keys?.() || []) {
      const obj = doc.context.lookup(xobjects.get(key));
      if (!(obj instanceof PDFRawStream)) continue;
      const filter = obj.dict.lookup(PDFName.of("Filter"));
      const isJpeg = filter?.toString?.().includes("DCTDecode");
      if (obj.dict.lookup(PDFName.of("Subtype"))?.toString() === "/Image" && isJpeg && (!best || obj.contents.length > best.length)) best = obj.contents;
    }
    if (best) images.push(Buffer.from(best));
  }
  return images;
}

/* ---------------------------------- OCR ---------------------------------- */

// One shared OCR engine (Tesseract, English model bundled with the app).
// Interactive requests (someone waiting at the filing form) run before
// background indexing.
let workerPromise = null;
const queue = { high: [], low: [] };
let busy = false;
const unpacked = (p) => p.replace(`app.asar${path.sep}`, `app.asar.unpacked${path.sep}`);
function ocrWorker() {
  if (workerPromise) return workerPromise;
  const { createWorker } = require("tesseract.js");
  const eng = require("@tesseract.js-data/eng");
  const cachePath = path.join(os.tmpdir(), "bisu-dms-ocr");
  fs.mkdirSync(cachePath, { recursive: true });
  const tesseractDir = path.dirname(require.resolve("tesseract.js/package.json"));
  workerPromise = createWorker("eng", 1, {
    langPath: unpacked(eng.langPath),
    gzip: true,
    cachePath,
    workerPath: unpacked(path.join(tesseractDir, "src", "worker-script", "node", "index.js")),
  }).catch((e) => {
    workerPromise = null;
    throw e;
  });
  return workerPromise;
}
function pump() {
  if (busy) return;
  const job = queue.high.shift() || queue.low.shift();
  if (!job) return;
  busy = true;
  (async () => {
    try {
      const worker = await ocrWorker();
      if (job.params) await worker.setParameters(job.params);
      try {
        const result = await worker.recognize(job.image, {}, job.lines ? { text: true, blocks: true } : { text: true });
        if (!job.lines) job.resolve(result.data.text || "");
        else
          job.resolve({
            text: result.data.text || "",
            lines: (result.data.blocks || []).flatMap((b) =>
              b.paragraphs.flatMap((p) =>
                p.lines.map((l) => ({ text: l.text, bbox: l.bbox, words: (l.words || []).map((w) => ({ text: w.text, bbox: w.bbox })) })),
              ),
            ),
          });
      } finally {
        if (job.params) await worker.setParameters(DEFAULT_PARAMS);
      }
    } catch (e) {
      job.reject(e);
    } finally {
      busy = false;
      pump();
    }
  })();
}
// The engine's own defaults (single block), restored after a line reading.
const DEFAULT_PARAMS = { tessedit_pageseg_mode: "6", tessedit_char_whitelist: "" };
function ocrImage(image, priority = "high", { params, lines } = {}) {
  return new Promise((resolve, reject) => {
    queue[priority === "high" ? "high" : "low"].push({ image, params, lines, resolve, reject });
    pump();
  });
}

/* ------------------------- reading small footers in photos ------------------------- */

// A footer line: "F-AQA-INS-039 | Rev. 2 | 07/01/24 | Page 1 of 3", as OCR
// may read it ("FAQA-NSRLL Rev. 2 070V2LL Page 1 af2").
const FOOTER_LINE = /\b(r[ae]v|rav|page|pag[ae])\b|\bof\s?\d/i;
function decodeImage(buffer) {
  try {
    if (buffer[0] === 0xff && buffer[1] === 0xd8)
      return require("jpeg-js").decode(buffer, { useTArray: true, maxMemoryUsageInMB: 1024 });
    if (buffer[0] === 0x89 && buffer[1] === 0x50) return require("pngjs").PNG.sync.read(buffer);
  } catch {
    // Not decodable here: the first reading is all there is.
  }
  return null;
}
/** A grayscale, enlarged, contrast-stretched crop (dark text on light) as PNG. */
function enlargedCrop(img, box, k) {
  const { width: w, data } = img;
  const x0 = Math.max(0, Math.floor(box.x0)), y0 = Math.max(0, Math.floor(box.y0));
  const x1 = Math.min(img.width, Math.ceil(box.x1)), y1 = Math.min(img.height, Math.ceil(box.y1));
  const cw = x1 - x0, ch = y1 - y0;
  if (cw < 8 || ch < 4) return null;
  const gray = new Float32Array(cw * ch);
  for (let y = 0; y < ch; y++)
    for (let x = 0; x < cw; x++) {
      const i = ((y + y0) * w + x + x0) * 4;
      gray[y * cw + x] = 0.299 * data[i] + 0.587 * data[i + 1] + 0.114 * data[i + 2];
    }
  const sorted = Float32Array.from(gray).sort();
  const lo = sorted[Math.floor(sorted.length * 0.03)], hi = sorted[Math.floor(sorted.length * 0.97)];
  const mean = gray.reduce((a, b) => a + b, 0) / gray.length;
  const invert = mean < (lo + hi) / 2; // light text on a dark screen
  const W = Math.round(cw * k), H = Math.round(ch * k);
  const { PNG } = require("pngjs");
  const png = new PNG({ width: W, height: H });
  for (let Y = 0; Y < H; Y++)
    for (let X = 0; X < W; X++) {
      const sx = Math.min(cw - 1.001, X / k), sy = Math.min(ch - 1.001, Y / k);
      const a = Math.floor(sx), b = Math.floor(sy), fx = sx - a, fy = sy - b;
      let v = gray[b * cw + a] * (1 - fx) * (1 - fy) + gray[b * cw + a + 1] * fx * (1 - fy) + gray[(b + 1) * cw + a] * (1 - fx) * fy + gray[(b + 1) * cw + a + 1] * fx * fy;
      v = Math.max(0, Math.min(255, ((v - lo) / Math.max(1, hi - lo)) * 255));
      if (invert) v = 255 - v;
      const o = (Y * W + X) * 4;
      png.data[o] = png.data[o + 1] = png.data[o + 2] = v;
      png.data[o + 3] = 255;
    }
  return require("pngjs").PNG.sync.write(png);
}
const LINE_PARAMS = {
  tessedit_pageseg_mode: "7",
  tessedit_char_whitelist: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-|./ ",
};
/**
 * One photographed or scanned page. When the first reading finds no listed
 * form code, the footer line is found, enlarged and read again as a single
 * line of footer characters; those readings are added to the page's text.
 */
async function ocrPage(image, priority) {
  const first = await ocrImage(image, priority, { lines: true });
  // The first reading's lines and words with positions (for form tables).
  const page = { text: first.text, lines: first.lines };
  if (findCodes({ footer: first.text }).some((c) => c.entry)) return page;
  const candidates = first.lines.filter((l) => FOOTER_LINE.test(l.text)).sort((a, b) => b.bbox.y1 - a.bbox.y1).slice(0, 2);
  if (!candidates.length) return page;
  const img = decodeImage(image);
  if (!img) return page;
  const extra = [];
  for (const l of candidates) {
    const h = l.bbox.y1 - l.bbox.y0;
    const box = { x0: l.bbox.x0 - h * 1.5, y0: l.bbox.y0 - h * 0.6, x1: l.bbox.x1 + h * 1.5, y1: l.bbox.y1 + h * 0.6 };
    for (const k of [2, 3]) {
      const crop = enlargedCrop(img, box, k);
      if (crop) extra.push((await ocrImage(crop, priority, { params: LINE_PARAMS })).trim());
    }
  }
  return { ...page, text: [first.text.trimEnd(), ...extra.filter(Boolean)].join("\n") };
}

// OCR look-alikes folded together for approximate comparison.
const FOLD = { O: "0", Q: "0", D: "0", U: "0", C: "0", I: "1", L: "1", J: "1", T: "1", "|": "1", S: "5", B: "8", Z: "2", G: "6" };
const fold = (s) => [...s.toUpperCase()].map((c) => FOLD[c] || c).join("");
function distance(a, b) {
  const d = Array.from({ length: a.length + 1 }, (_, i) => [i]);
  for (let j = 1; j <= b.length; j++) d[0][j] = j;
  for (let i = 1; i <= a.length; i++)
    for (let j = 1; j <= b.length; j++)
      d[i][j] = Math.min(d[i - 1][j] + 1, d[i][j - 1] + 1, d[i - 1][j - 1] + (a[i - 1] === b[j - 1] ? 0 : 1));
  return d[a.length][b.length];
}
const plainWords = (s) => s.toLowerCase().replace(/[^a-z0-9]+/g, " ").trim();
/** Footer-like lines of a page's text, most likely first. */
function footerCandidates({ footer = "", body = "" }) {
  const lines = `${footer}\n${body}`.split(/\r?\n/).map((l) => l.trim()).filter((l) => l.length >= 6);
  return [...new Set(lines.filter((l) => FOOTER_LINE.test(l)))];
}
/** How close a footer line's code part is to `code` (letters part, number part). */
function approxCode(line, code) {
  const head = line.split(/r[ae]v|rav/i)[0].toUpperCase().replace(/[^A-Z0-9|]/g, "");
  const [kind, cluster, office, seq] = code.split("-");
  const letters = fold(kind + cluster + office);
  const digits = fold(seq);
  let best = { letters: 99, digits: 99 };
  for (let n = letters.length - 1; n <= letters.length + 1; n++) {
    const l = distance(fold(head.slice(0, n)), letters);
    const rest = fold(head.slice(n, n + digits.length + 1));
    const dgt = Math.min(distance(rest.slice(0, digits.length), digits), distance(rest, digits));
    if (l < best.letters || (l === best.letters && dgt < best.digits)) best = { letters: l, digits: dgt };
  }
  return best;
}
const revisionOf = (line) => {
  const m = /\b(?:r[ae]v|rav)\.?\s*([0-9OoIl])\b/i.exec(line);
  return m ? Number(toDigits(m[1])) : null;
};
/** Whether the form's title appears as a line of the text. */
function titleShown(text, name) {
  const want = plainWords(name || "");
  if (want.length < 4) return false;
  return `${text.header || ""}\n${text.body || ""}`.split(/\r?\n/).some((l) => {
    const w = plainWords(l);
    return w === want || (w.includes(want) && w.length <= want.length + 12);
  });
}
/**
 * Confirms an expected form on a hard-to-read copy (photos of a page or a
 * screen): a footer line whose code letters match (one misread allowed),
 * plus its exact number, the form's title, or a near number with the same
 * revision. Returns null, or
 * { read, revision, title }.
 */
function matchExpected(text, code, name, revision = null) {
  const title = titleShown(text, name);
  for (const line of footerCandidates(text)) {
    const a = approxCode(line, code);
    const rev = revisionOf(line);
    // Misread digits (B for 8 or 9) can't tell forms apart on their own: an
    // exact number, the title, or a close number with the same revision.
    const sameRevision = rev !== null && revision !== null && rev === revision;
    if (a.letters <= 1 && (a.digits === 0 || title || (a.digits <= 1 && sameRevision)))
      return { read: line.replace(/\s+/g, " ").slice(0, 80), revision: rev, title };
  }
  return null;
}
async function shutdown() {
  queue.high.length = queue.low.length = 0;
  const p = workerPromise;
  workerPromise = null;
  if (p) await (await p).terminate().catch(() => {});
}

/* -------------------------------- analysis -------------------------------- */

const OCR_EXT = new Set([".png", ".jpg", ".jpeg", ".webp"]);
/** Text of a stored or uploaded file: { body, header, footer, method }. */
// Recent reads of unchanged files: filing reads a chosen file to analyze it
// and again to check its form code or fill a template.
const recent = new Map();
async function readFile(filePath, originalName, options = {}) {
  let key = null;
  try {
    const st = fs.statSync(filePath);
    key = `${filePath}|${originalName || ""}|${st.size}|${st.mtimeMs}|${options.ocr !== false}`;
  } catch {
    // Missing file: readText reports it.
  }
  if (key && recent.has(key)) return recent.get(key);
  const result = readText(filePath, originalName, options);
  if (key) {
    recent.set(key, result);
    result.catch(() => recent.delete(key));
    if (recent.size > 24) recent.delete(recent.keys().next().value);
  }
  return result;
}
async function readText(filePath, originalName, { priority = "high", ocr = true } = {}) {
  const ext = path.extname(originalName || filePath).toLowerCase();
  if ([".docx", ".xlsx", ".pptx"].includes(ext)) return { ...(await extractOffice(filePath, ext)), method: ext.slice(1) };
  if ([".txt", ".csv"].includes(ext)) {
    const text = fs.readFileSync(filePath, "utf8").slice(0, MAX_TEXT);
    const lines = text.split(/\r?\n/);
    return { body: text, header: lines.slice(0, 15).join("\n"), footer: lines.slice(-10).join("\n"), method: "text" };
  }
  if (ext === ".pdf") {
    const buffer = fs.readFileSync(filePath);
    const digital = await extractPdf(buffer).catch(() => ({ body: "", header: "", footer: "" }));
    if (digital.body.replace(/\s/g, "").length >= 40 || !ocr) return { ...digital, method: "pdf" };
    const images = await pdfPageImages(buffer).catch(() => []);
    if (!images.length) return { ...digital, method: "pdf-no-text" };
    const pages = [];
    for (const img of images) pages.push(await ocrPage(img, priority));
    return { ...pageZones(pages.map((p) => p.text), "ocr"), layout: pages.map((p) => p.lines) };
  }
  if (OCR_EXT.has(ext) && ocr) {
    const page = await ocrPage(fs.readFileSync(filePath), priority);
    return { ...pageZones([page.text], "ocr"), layout: [page.lines] };
  }
  return { body: "", header: "", footer: "", method: "none" };
}
function pageZones(pages, method) {
  const header = [], footer = [];
  for (const p of pages) {
    const lines = p.split("\n").map((l) => l.trim()).filter(Boolean);
    header.push(lines.slice(0, Math.max(6, Math.ceil(lines.length * 0.25))).join("\n"));
    footer.push(lines.slice(-Math.max(4, Math.ceil(lines.length * 0.12))).join("\n"));
  }
  return { body: pages.join("\n\n"), header: header.join("\n"), footer: footer.join("\n"), method };
}
/**
 * Classifies extracted text. ctx: { offices: [{id,code,name}], templates:
 * [{id,name,form_code,office_id,campus_wide,retention_years}] }.
 */
function analyzeText({ body = "", header = "", footer = "", method = "text" }, ctx) {
  const codes = findCodes({ footer, header, body });
  let best = codes.find((c) => c.entry) || codes[0] || null;
  // No listed code readable: a listed form whose title is shown, with a
  // footer line close to its code, is that form (photos of small footers).
  if (!best?.entry && footerCandidates({ footer, body }).length) {
    // Official titles shown on the page ("ACADEMIC CALENDAR"), longest first.
    const shown = new Set(`${header}\n${body}`.split(/\r?\n/).map((l) => plainWords(l)).filter((l) => l.length >= 4));
    const byTitle = registry()
      .forms.filter((f) => shown.has(plainWords(f.name)))
      .sort((a, b) => b.name.length - a.name.length);
    for (const f of byTitle) {
      const hit = matchExpected({ header, body, footer }, f.code, f.name, f.revision);
      if (hit) {
        best = { raw: hit.read, code: f.code, entry: f, match: "approximate", revision: hit.revision, effective: null, zone: "footer" };
        break;
      }
    }
  }
  const result = {
    method,
    textFound: (body + header + footer).replace(/\s/g, "").length > 0,
    code: null,
    template: null,
    office: detectOffice(`${header}\n${body}`, ctx.offices),
    suggestedTitle: null,
    title: guessTitle({ header, body }),
    notes: [],
  };
  if (best) {
    const form = best.entry;
    let revisionStatus = "unknown";
    if (form && form.revision !== null && best.revision !== null)
      revisionStatus = best.revision === form.revision ? "current" : best.revision < form.revision ? "obsolete" : "newer";
    else if (form && form.obsolete.includes(best.revision)) revisionStatus = "obsolete";
    const [kind, cluster, office] = best.code.split("-");
    result.code = {
      code: best.code,
      printed: best.raw,
      match: best.match,
      kind: KINDS[kind] || "document",
      cluster: { code: cluster, name: CLUSTERS[cluster] || null },
      owner: { code: office, name: ctx.offices.find((o) => o.code === office)?.name || null },
      form: form && { code: form.code, name: form.name, revision: form.revision, effective: form.effective, obsolete: form.obsolete },
      revision: best.revision,
      effective: best.effective,
      revisionStatus,
    };
    if (best.match === "corrected" && best.raw.replace(/[^A-Z0-9]/g, "") !== best.code.replace(/[^A-Z0-9]/g, ""))
      result.notes.push(`The document shows "${best.raw}", which matches the official code ${best.code}.`);
    if (best.match === "unregistered") result.notes.push(`${best.code} is not in the official BISU code list.`);
    if (best.match === "approximate")
      result.notes.push(`The footer was hard to read ("${best.raw}"); it matches ${best.code} together with the form's title.`);
    const target = (t) => t.form_code && registryEntry(t.form_code)?.code === best.code || t.form_code?.replace(/\s+/g, "").toUpperCase() === best.code;
    const template = ctx.templates.find(target);
    if (template) result.template = { id: template.id, name: template.name, office_id: template.office_id, campus_wide: !!template.campus_wide };
    result.suggestedTitle = form?.name || template?.name || guessTitle({ header, body }) || null;
  }
  return result;
}
async function analyzeFile(filePath, originalName, ctx) {
  const text = await readFile(filePath, originalName, { priority: "high" });
  return { analysis: analyzeText(text, ctx), text };
}
const searchableText = (t) => [t.header, t.body, t.footer].filter(Boolean).join("\n").slice(0, MAX_TEXT);

module.exports = {
  matchExpected,
  setAddedForms,
  guessTitle,
  KINDS,
  registry,
  registryEntry,
  findCodes,
  detectOffice,
  readFile,
  analyzeText,
  analyzeFile,
  searchableText,
  ocrImage,
  shutdown,
  CLUSTERS,
};
