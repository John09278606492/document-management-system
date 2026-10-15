import React, { lazy, Suspense, useEffect, useState } from "react";
import { AnnotationContext, AnnotationLayer } from "./Annotations";

// Browsers word a failed on-demand file differently; all mean the page is
// older than the server's current files (usually after an update).
export const isStaleAppError = (e) =>
  /dynamically imported module|Importing a script module failed|error loading dynamically imported module|Unable to preload|Loading chunk/i.test(
    String(e?.message || e),
  );
export const STALE_APP_MESSAGE =
  "This page is out of date because the system was updated. Refresh the page to continue.";
const viewer = (load) =>
  lazy(() =>
    load().catch((e) => {
      throw isStaleAppError(e) ? new Error(STALE_APP_MESSAGE) : e;
    }),
  );
const PdfPreview = viewer(() => import("./PdfPreview"));
const WordPreview = viewer(() => import("./WordPreview"));
const SheetPreview = viewer(() =>
  import("./OfficePreview").then((m) => ({ default: m.SheetPreview })),
);
const SlidesPreview = viewer(() =>
  import("./OfficePreview").then((m) => ({ default: m.SlidesPreview })),
);

class ViewerBoundary extends React.Component {
  state = { error: null };
  static getDerivedStateFromError(error) {
    return { error };
  }
  render() {
    const { error } = this.state;
    if (!error) return this.props.children;
    const stale = error.message === STALE_APP_MESSAGE;
    return (
      <div className="preview-message viewer-failed" role="alert">
        <span>
          {stale
            ? STALE_APP_MESSAGE
            : "This preview could not be opened. Use Save copy to open the original."}
        </span>
        {stale && (
          <button type="button" className="button small" onClick={() => location.reload()}>
            Refresh now
          </button>
        )}
      </div>
    );
  }
}

export const previewKinds = {
  "application/pdf": "pdf",
  "application/vnd.openxmlformats-officedocument.wordprocessingml.document":
    "word",
  "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet": "sheet",
  "application/vnd.openxmlformats-officedocument.presentationml.presentation":
    "slides",
  "text/plain": "text",
  "text/csv": "csv",
};

/**
 * The file's bytes, whichever way the preview arrived: inline base64 from
 * the desktop app / template previews, or a same-origin URL from the
 * office portal. Reading bytes directly (rather than fetching a blob: URL)
 * keeps previews working under the app's Content Security Policy.
 */
export async function loadBytes(preview) {
  if (preview.data) {
    if (Uint8Array.fromBase64) return Uint8Array.fromBase64(preview.data);
    const raw = atob(preview.data);
    const bytes = new Uint8Array(raw.length);
    for (let i = 0; i < raw.length; i++) bytes[i] = raw.charCodeAt(i);
    return bytes;
  }
  const response = await fetch(preview.url);
  if (!response.ok) throw new Error("The file could not be loaded.");
  return new Uint8Array(await response.arrayBuffer());
}

/** Loads bytes once per preview; returns { bytes, error }. */
export function usePreviewBytes(preview) {
  const [state, setState] = useState({ bytes: null, error: "" });
  useEffect(() => {
    let current = true;
    setState({ bytes: null, error: "" });
    loadBytes(preview)
      .then((bytes) => current && setState({ bytes, error: "" }))
      .catch((e) => {
        console.error("Preview load failed:", e);
        if (current) setState({ bytes: null, error: e.message || "failed" });
      });
    return () => {
      current = false;
    };
  }, [preview]);
  return state;
}

export function PreviewMessage({ children, role = "status" }) {
  return (
    <p className="preview-message" role={role}>
      {children}
    </p>
  );
}

function ImagePreview({ preview }) {
  const [src, setSrc] = useState(preview.url || "");
  useEffect(() => {
    if (preview.url) return;
    const raw = atob(preview.data);
    const url = URL.createObjectURL(
      new Blob([Uint8Array.from(raw, (c) => c.charCodeAt(0))], {
        type: preview.type,
      }),
    );
    setSrc(url);
    return () => URL.revokeObjectURL(url);
  }, [preview]);
  return src ? (
    <div className="image-preview">
      <div className="image-page">
        <img alt={preview.name} src={src} />
        <AnnotationLayer page={1} />
      </div>
    </div>
  ) : null;
}

// Minimal RFC 4180 parser: quoted fields, escaped quotes, CRLF.
function parseCsv(text) {
  const rows = [];
  let row = [],
    field = "",
    quoted = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (quoted) {
      if (c === '"' && text[i + 1] === '"') {
        field += '"';
        i++;
      } else if (c === '"') quoted = false;
      else field += c;
    } else if (c === '"') quoted = true;
    else if (c === ",") {
      row.push(field);
      field = "";
    } else if (c === "\n" || c === "\r") {
      if (c === "\r" && text[i + 1] === "\n") i++;
      row.push(field);
      rows.push(row);
      row = [];
      field = "";
    } else field += c;
  }
  if (field || row.length) {
    row.push(field);
    rows.push(row);
  }
  return rows;
}

function CsvPreview({ text }) {
  const rows = parseCsv(text.replace(/^﻿/, ""));
  const shown = rows.slice(0, 2000);
  const width = Math.max(0, ...shown.map((r) => r.length));
  return (
    <div className="sheet-preview">
      <div className="sheet-scroll">
        <table className="sheet-table">
          <thead>
            <tr>
              <th className="sheet-corner" />
              {Array.from({ length: width }, (_, i) => (
                <th key={i}>{columnName(i)}</th>
              ))}
            </tr>
          </thead>
          <tbody>
            {shown.map((r, i) => (
              <tr key={i}>
                <th>{i + 1}</th>
                {Array.from({ length: width }, (_, j) => (
                  <td key={j}>{r[j] ?? ""}</td>
                ))}
              </tr>
            ))}
          </tbody>
        </table>
      </div>
      {rows.length > shown.length && (
        <PreviewMessage>
          Showing the first {shown.length.toLocaleString()} of{" "}
          {rows.length.toLocaleString()} rows. Save a copy to see everything.
        </PreviewMessage>
      )}
    </div>
  );
}

export function columnName(index) {
  let name = "";
  for (let n = index + 1; n > 0; n = Math.floor((n - 1) / 26))
    name = String.fromCharCode(65 + ((n - 1) % 26)) + name;
  return name;
}

/**
 * Picks the right in-app viewer for any previewable file. `annotations`
 * (marked changes, and drawing while a reviewer marks parts) is optional.
 */
export default function DocumentPreview({ preview, annotations = null }) {
  const kind = previewKinds[preview.type];
  let body;
  if (kind === "text") body = <pre className="text-preview">{preview.data}</pre>;
  else if (kind === "csv") body = <CsvPreview text={preview.data} />;
  else if (kind === "pdf") body = <PdfPreview preview={preview} />;
  else if (kind === "word") body = <WordPreview preview={preview} />;
  else if (kind === "sheet") body = <SheetPreview preview={preview} />;
  else if (kind === "slides") body = <SlidesPreview preview={preview} />;
  else body = <ImagePreview preview={preview} />;
  return (
    <AnnotationContext.Provider value={annotations}>
      <ViewerBoundary>
        <Suspense fallback={<PreviewMessage>Opening the viewer…</PreviewMessage>}>
          {body}
        </Suspense>
      </ViewerBoundary>
    </AnnotationContext.Provider>
  );
}
