// Continuous-scroll PDF viewer: every page in one scrollable column, the
// page indicator follows the scroll position, and you can jump to a page,
// zoom, and find text (with highlights). Pages render only when they come
// near the screen and are released again when far away, so long documents
// stay fast and light on memory. Everything runs locally with pdf.js.
import React, { useCallback, useEffect, useRef, useState } from "react";
import { AnnotationLayer } from "./Annotations";
import workerUrl from "pdfjs-dist/build/pdf.worker.min.mjs?url";
import { ChevronDown, ChevronUp, Minus, Plus, Search, X } from "lucide-react";
import { loadBytes } from "./DocumentPreview";

const GAP = 14; // px between pages
const KEEP_RENDERED = 3; // pages kept rendered on each side of the view
const ZOOMS = [0.5, 0.75, 1, 1.25, 1.5, 2, 3];

let pdfjsPromise;
const loadPdfjs = () =>
  (pdfjsPromise ??= import("pdfjs-dist").then((pdfjs) => {
    pdfjs.GlobalWorkerOptions.workerSrc = workerUrl;
    return pdfjs;
  }));

const escapeRegExp = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");

function PdfPage({ pdf, number, size, scale, active, query, selected, onReady }) {
  const canvasRef = useRef(null);
  const textRef = useRef(null);
  const [rendered, setRendered] = useState(false);
  useEffect(() => {
    if (!active) {
      // Release far-away pages: a zero-size canvas frees its memory.
      const canvas = canvasRef.current;
      if (canvas) {
        canvas.width = 0;
        canvas.height = 0;
      }
      if (textRef.current) textRef.current.replaceChildren();
      setRendered(false);
      return;
    }
    let cancelled = false,
      task,
      layer;
    (async () => {
      const pdfjs = await loadPdfjs();
      const page = await pdf.getPage(number);
      if (cancelled) return;
      const viewport = page.getViewport({ scale });
      const ratio = Math.min(window.devicePixelRatio || 1, 2);
      const canvas = canvasRef.current;
      canvas.width = Math.floor(viewport.width * ratio);
      canvas.height = Math.floor(viewport.height * ratio);
      task = page.render({
        canvas,
        canvasContext: canvas.getContext("2d"),
        viewport,
        transform: ratio === 1 ? null : [ratio, 0, 0, ratio, 0, 0],
      });
      await task.promise;
      if (cancelled) return;
      const text = textRef.current;
      text.replaceChildren();
      text.style.setProperty("--total-scale-factor", String(scale));
      layer = new pdfjs.TextLayer({
        textContentSource: page.streamTextContent(),
        container: text,
        viewport,
      });
      await layer.render();
      if (!cancelled) {
        setRendered(true);
        onReady?.(number);
      }
    })().catch((e) => {
      if (!cancelled && e?.name !== "RenderingCancelledException")
        console.error(`PDF page ${number} failed:`, e);
    });
    return () => {
      cancelled = true;
      task?.cancel();
      layer?.cancel();
    };
  }, [pdf, number, scale, active, onReady]);

  // Highlight matches in this page's text layer. Text spans are joined the
  // same way as for searching (line breaks become spaces), and every span
  // a match touches is highlighted, so fragmented words still light up.
  useEffect(() => {
    const layer = textRef.current;
    if (!layer) return;
    const pieces = [];
    let text = "";
    for (const node of layer.querySelectorAll("span:not(.markedContent), br")) {
      if (node.tagName === "BR") {
        text += " ";
        continue;
      }
      pieces.push({ node, start: text.length, end: text.length + node.textContent.length });
      text += node.textContent;
      node.classList.remove("highlight", "selected");
    }
    if (!query) return;
    const pattern = new RegExp(escapeRegExp(query), "gi");
    let first = null;
    for (const match of text.matchAll(pattern)) {
      const from = match.index,
        to = match.index + match[0].length;
      for (const piece of pieces)
        if (piece.start < to && piece.end > from) {
          piece.node.classList.add("highlight");
          if (selected) piece.node.classList.add("selected");
          first ??= piece.node;
        }
    }
    if (selected && first)
      first.scrollIntoView({ block: "center", behavior: "instant" });
  }, [query, selected, rendered]);

  return (
    <div
      className="pdf-page-slot"
      data-page={number}
      style={{ width: size.width * scale, height: size.height * scale }}
    >
      <canvas
        ref={canvasRef}
        role="img"
        aria-label={`PDF page ${number}`}
        style={{ width: size.width * scale, height: size.height * scale }}
      />
      <div ref={textRef} className="textLayer" />
      <AnnotationLayer page={number} />
      {!rendered && <span className="pdf-page-loading">Page {number}</span>}
    </div>
  );
}

export default function PdfPreview({ preview }) {
  const [pdf, setPdf] = useState(null);
  const [sizes, setSizes] = useState([]);
  const [error, setError] = useState("");
  const [width, setWidth] = useState(800);
  const [zoom, setZoom] = useState(1); // relative to fit-to-width
  const [current, setCurrent] = useState(1);
  const [pageInput, setPageInput] = useState("1");
  const [visible, setVisible] = useState(new Set([1]));
  const [findOpen, setFindOpen] = useState(false);
  const [query, setQuery] = useState("");
  const [matches, setMatches] = useState(null); // [{page, count}]
  const [matchIndex, setMatchIndex] = useState(0);
  const [searching, setSearching] = useState(false);
  const scroller = useRef(null);
  const findInput = useRef(null);
  const textCache = useRef(new Map());

  useEffect(() => {
    let cancelled = false,
      task;
    setPdf(null);
    setSizes([]);
    setError("");
    textCache.current = new Map();
    (async () => {
      const pdfjs = await loadPdfjs();
      const data = await loadBytes(preview);
      if (cancelled) return;
      task = pdfjs.getDocument({ data, isEvalSupported: false, useSystemFonts: true });
      const doc = await task.promise;
      // Page sizes up front so the scrollbar is right before rendering.
      const dims = [];
      for (let i = 1; i <= doc.numPages; i++) {
        const v = (await doc.getPage(i)).getViewport({ scale: 1 });
        dims.push({ width: v.width, height: v.height });
        if (cancelled) return;
      }
      setSizes(dims);
      setPdf(doc);
    })().catch((e) => {
      console.error("PDF preview failed:", e);
      if (!cancelled)
        setError("Unable to display this PDF. Use Save copy to open the original.");
    });
    return () => {
      cancelled = true;
      task?.destroy();
    };
  }, [preview]);

  useEffect(() => {
    const el = scroller.current;
    if (!el) return;
    const observer = new ResizeObserver(() => setWidth(el.clientWidth));
    observer.observe(el);
    return () => observer.disconnect();
  }, [pdf]);

  const widest = Math.max(1, ...sizes.map((s) => s.width));
  const fit = Math.max(0.2, (width - 32) / widest);
  const scale = Math.min(4, fit * zoom);

  // Track which pages are on screen and which page is "current".
  const updateVisible = useCallback(() => {
    const el = scroller.current;
    if (!el || !sizes.length) return;
    const top = el.scrollTop,
      bottom = top + el.clientHeight;
    let y = GAP,
      first = 0,
      last = 0,
      now = 1;
    for (let i = 0; i < sizes.length; i++) {
      const h = sizes[i].height * scale;
      if (y + h >= top && y <= bottom) {
        if (!first) first = i + 1;
        last = i + 1;
      }
      if (y <= top + el.clientHeight * 0.35) now = i + 1;
      y += h + GAP;
    }
    const next = new Set();
    for (let p = Math.max(1, first - KEEP_RENDERED); p <= Math.min(sizes.length, last + KEEP_RENDERED); p++)
      next.add(p);
    setVisible((prev) =>
      prev.size === next.size && [...next].every((p) => prev.has(p)) ? prev : next,
    );
    // At the very end the last pages can't reach the top of the view;
    // count the reader as being on the last page.
    if (top + el.clientHeight >= el.scrollHeight - 2) now = sizes.length;
    setCurrent(now);
  }, [sizes, scale]);
  useEffect(() => {
    updateVisible();
  }, [updateVisible, width]);
  useEffect(() => setPageInput(String(current)), [current]);

  const goTo = (page) => {
    const el = scroller.current;
    if (!el || !sizes.length) return;
    const target = Math.max(1, Math.min(sizes.length, page));
    let y = 0;
    for (let i = 0; i < target - 1; i++) y += sizes[i].height * scale + GAP;
    el.scrollTo({ top: y });
  };

  // Keep the same page in view when zooming.
  const changeZoom = (next) => {
    const page = current;
    setZoom(next);
    requestAnimationFrame(() => requestAnimationFrame(() => goTo(page)));
  };

  // Find: collect pages whose text contains the query.
  useEffect(() => {
    if (!pdf || !query.trim()) {
      setMatches(null);
      return;
    }
    let cancelled = false;
    setSearching(true);
    const timer = setTimeout(async () => {
      const pattern = new RegExp(escapeRegExp(query.trim()), "gi");
      const found = [];
      for (let i = 1; i <= pdf.numPages; i++) {
        let text = textCache.current.get(i);
        if (text === undefined) {
          const content = await (await pdf.getPage(i)).getTextContent();
          text = content.items
            .map((item) => (item.str || "") + (item.hasEOL ? " " : ""))
            .join("");
          textCache.current.set(i, text);
        }
        if (cancelled) return;
        const count = (text.match(pattern) || []).length;
        if (count) found.push({ page: i, count });
      }
      if (cancelled) return;
      setMatches(found);
      setMatchIndex(0);
      setSearching(false);
      if (found.length) goTo(found[0].page);
    }, 250);
    return () => {
      cancelled = true;
      clearTimeout(timer);
    };
    // Deliberately keyed on the query only: goTo reads the current layout.
  }, [pdf, query]);
  const step = (dir) => {
    if (!matches?.length) return;
    const next = (matchIndex + dir + matches.length) % matches.length;
    setMatchIndex(next);
    goTo(matches[next].page);
  };
  const totalMatches = matches?.reduce((n, m) => n + m.count, 0) || 0;
  const selectedPage = matches?.length ? matches[matchIndex].page : null;

  // Ctrl/Cmd+F opens find while the viewer is open.
  useEffect(() => {
    const onKey = (e) => {
      if ((e.ctrlKey || e.metaKey) && e.key.toLowerCase() === "f") {
        e.preventDefault();
        setFindOpen(true);
        requestAnimationFrame(() => findInput.current?.select());
      }
    };
    window.addEventListener("keydown", onKey);
    return () => window.removeEventListener("keydown", onKey);
  }, []);

  if (error) return <p className="preview-message" role="alert">{error}</p>;
  return (
    <div className="pdf-preview">
      <div className="pdf-toolbar">
        <form
          className="pdf-pager"
          onSubmit={(e) => {
            e.preventDefault();
            const n = Number(pageInput);
            if (Number.isInteger(n)) goTo(n);
            else setPageInput(String(current));
          }}
        >
          <label htmlFor="pdf-page-input">Page</label>
          <input
            id="pdf-page-input"
            inputMode="numeric"
            aria-label="Go to page"
            value={pageInput}
            disabled={!pdf}
            onChange={(e) => setPageInput(e.target.value.replace(/\D/g, ""))}
            onBlur={() => setPageInput(String(current))}
          />
          <span aria-live="polite">
            {pdf ? `Page ${current} of ${pdf.numPages}` : "Loading…"}
          </span>
        </form>
        <div className="pdf-zoom" role="group" aria-label="Zoom">
          <button
            type="button"
            className="icon-button"
            aria-label="Zoom out"
            disabled={!pdf || zoom <= ZOOMS[0]}
            onClick={() => changeZoom(ZOOMS.filter((z) => z < zoom).at(-1) ?? zoom)}
          >
            <Minus size={16} />
          </button>
          <button
            type="button"
            className="pdf-zoom-level"
            title="Fit to width"
            disabled={!pdf}
            onClick={() => changeZoom(1)}
          >
            {Math.round(scale * 100)}%
          </button>
          <button
            type="button"
            className="icon-button"
            aria-label="Zoom in"
            disabled={!pdf || zoom >= ZOOMS.at(-1)}
            onClick={() => changeZoom(ZOOMS.find((z) => z > zoom) ?? zoom)}
          >
            <Plus size={16} />
          </button>
        </div>
        <button
          type="button"
          className={`button small pdf-find-toggle ${findOpen ? "active" : ""}`}
          aria-expanded={findOpen}
          disabled={!pdf}
          onClick={() => {
            setFindOpen((v) => !v);
            requestAnimationFrame(() => findInput.current?.focus());
          }}
        >
          <Search size={15} /> Find
        </button>
      </div>
      {findOpen && (
        <div className="pdf-find" role="search">
          <Search size={16} aria-hidden="true" />
          <input
            ref={findInput}
            data-own-escape
            aria-label="Find in document"
            placeholder="Find in document…"
            value={query}
            onChange={(e) => setQuery(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === "Enter") {
                e.preventDefault();
                step(e.shiftKey ? -1 : 1);
              }
              if (e.key === "Escape") {
                e.preventDefault();
                e.stopPropagation();
                setQuery("");
                setFindOpen(false);
              }
            }}
          />
          <span className="pdf-find-status" role="status">
            {!query.trim()
              ? ""
              : searching
                ? "Searching…"
                : totalMatches
                  ? `Page ${selectedPage} · ${matchIndex + 1} of ${matches.length} page${matches.length === 1 ? "" : "s"} (${totalMatches} match${totalMatches === 1 ? "" : "es"})`
                  : textCache.current.size && [...textCache.current.values()].every((t) => !t.trim())
                    ? "This PDF has no searchable text (it is a scan or picture)"
                    : "No matches. Text inside pictures or scans can't be searched."}
          </span>
          <button type="button" className="icon-button" aria-label="Previous match" disabled={!matches?.length} onClick={() => step(-1)}>
            <ChevronUp size={16} />
          </button>
          <button type="button" className="icon-button" aria-label="Next match" disabled={!matches?.length} onClick={() => step(1)}>
            <ChevronDown size={16} />
          </button>
          <button
            type="button"
            className="icon-button"
            aria-label="Close find"
            onClick={() => {
              setQuery("");
              setFindOpen(false);
            }}
          >
            <X size={16} />
          </button>
        </div>
      )}
      <div
        className="pdf-scroll"
        ref={scroller}
        onScroll={updateVisible}
        tabIndex={0}
        aria-label="PDF pages"
      >
        {!pdf && <p className="preview-message" role="status">Loading PDF…</p>}
        {pdf &&
          sizes.map((size, i) => (
            <PdfPage
              key={i + 1}
              pdf={pdf}
              number={i + 1}
              size={size}
              scale={scale}
              active={visible.has(i + 1)}
              query={query.trim()}
              selected={selectedPage === i + 1}
            />
          ))}
      </div>
    </div>
  );
}
