import React, { useEffect, useRef, useState } from "react";
import {
  Camera,
  ImagePlus,
  RotateCw,
  Trash2,
  ArrowUp,
  ArrowDown,
  FileCheck2,
} from "lucide-react";
import { normalizePhoto, renderPage, createScanPdf, MAX_PAGES } from "./scan";
export default function ScanPages({
  onReady,
  onCancel,
  onDirty,
  onBusy,
  submitLabel = "Use this PDF",
  sendingStatus = "Uploading PDF to the main server…",
  note = "The PDF is attached to this form. Submit the document to finish filing it. No text is extracted.",
}) {
  const [pages, setPages] = useState([]),
    [selected, setSelected] = useState(0),
    [busy, setBusy] = useState(false),
    [error, setError] = useState(""),
    [status, setStatus] = useState(""),
    [name, setName] = useState("Scanned document"),
    [preview, setPreview] = useState("");
  const camera = useRef(),
    gallery = useRef(),
    urls = useRef(new Set()),
    mounted = useRef(true),
    lock = useRef(false);
  const page = pages[selected];
  useEffect(
    () => () => {
      mounted.current = false;
      for (const url of urls.current) URL.revokeObjectURL(url);
    },
    [],
  );
  useEffect(() => {
    onDirty(pages.length > 0);
  }, [pages.length]);
  useEffect(() => {
    let current = true,
      url;
    setPreview("");
    if (page)
      renderPage(page)
        .then(({ blob }) => {
          url = URL.createObjectURL(blob);
          if (current) setPreview(url);
          else URL.revokeObjectURL(url);
        })
        .catch((e) => {
          if (current) setError(e.message);
        });
    return () => {
      current = false;
      if (url) URL.revokeObjectURL(url);
    };
  }, [page]);
  const start = () => {
    lock.current = true;
    setBusy(true);
    onBusy(true);
    setError("");
  };
  const finish = () => {
    lock.current = false;
    if (mounted.current) {
      setBusy(false);
      onBusy(false);
      setStatus("");
    }
  };
  const add = async (event) => {
    const files = [...event.target.files];
    event.target.value = "";
    if (!files.length || lock.current) return;
    if (pages.length + files.length > MAX_PAGES) {
      setError(`A scan can contain up to ${MAX_PAGES} pages.`);
      return;
    }
    start();
    const added = [];
    try {
      for (let i = 0; i < files.length; i++) {
        setStatus(`Preparing photo ${i + 1} of ${files.length}`);
        const blob = await normalizePhoto(files[i]);
        const url = URL.createObjectURL(blob);
        urls.current.add(url);
        added.push({
          id: `${Date.now()}-${i}`,
          blob,
          url,
          rotation: 0,
          crop: { top: 0, bottom: 0, left: 0, right: 0 },
        });
      }
      if (mounted.current) {
        setPages((prev) => [...prev, ...added]);
        setSelected(pages.length);
      }
    } catch (e) {
      for (const p of added) {
        URL.revokeObjectURL(p.url);
        urls.current.delete(p.url);
      }
      setError(e.message);
    } finally {
      finish();
    }
  };
  const update = (changes) =>
    setPages((list) =>
      list.map((p, i) => (i === selected ? { ...p, ...changes } : p)),
    );
  const move = (delta) => {
    const list = [...pages],
      next = selected + delta;
    if (next < 0 || next >= list.length) return;
    [list[selected], list[next]] = [list[next], list[selected]];
    setPages(list);
    setSelected(next);
  };
  const remove = () => {
    URL.revokeObjectURL(page.url);
    urls.current.delete(page.url);
    setPages((list) => list.filter((_, i) => i !== selected));
    setSelected(Math.max(0, selected - 1));
  };
  return (
    <section className="scan-composer" aria-label="Scan document pages">
      <div className="section-heading">
        <div>
          <h3>Scan pages into one PDF</h3>
          <p>Capture one page at a time. Review every page before attaching.</p>
        </div>
      </div>
      <input
        ref={camera}
        aria-label="Capture a document page"
        type="file"
        accept="image/*"
        capture="environment"
        hidden
        onChange={add}
      />
      <input
        ref={gallery}
        aria-label="Choose document photos"
        type="file"
        accept="image/*"
        multiple
        hidden
        onChange={add}
      />
      <div className="scan-actions">
        <button
          type="button"
          className="button"
          disabled={busy}
          onClick={() => camera.current.click()}
        >
          <Camera size={17} />
          Take photo
        </button>
        <button
          type="button"
          className="button"
          disabled={busy}
          onClick={() => gallery.current.click()}
        >
          <ImagePlus size={17} />
          Add photos
        </button>
        <span>
          {pages.length}/{MAX_PAGES} pages
        </span>
      </div>
      {!pages.length && (
        <p className="muted">
          Use good lighting, keep the page flat, and include all four corners.
          Camera availability depends on your phone/browser; Add photos also
          accepts existing pictures.
        </p>
      )}
      {!!pages.length && (
        <>
          <div className="scan-thumbnails" aria-label="Page order">
            {pages.map((p, i) => (
              <button
                type="button"
                key={p.id}
                disabled={busy}
                aria-label={`Review page ${i + 1}`}
                aria-pressed={i === selected}
                onClick={() => setSelected(i)}
              >
                <img src={p.url} alt="" />
                <span>Page {i + 1}</span>
              </button>
            ))}
          </div>
          <div className="scan-page-preview">
            {preview ? (
              <img src={preview} alt={`Scan page ${selected + 1} preview`} />
            ) : (
              <p>Preparing preview…</p>
            )}
          </div>
          <div className="scan-actions">
            <button
              type="button"
              className="button small"
              disabled={busy}
              onClick={() => update({ rotation: (page.rotation + 90) % 360 })}
            >
              <RotateCw size={16} />
              Rotate
            </button>
            <button
              type="button"
              className="button small"
              disabled={busy || selected === 0}
              onClick={() => move(-1)}
            >
              <ArrowUp size={16} />
              Move earlier
            </button>
            <button
              type="button"
              className="button small"
              disabled={busy || selected === pages.length - 1}
              onClick={() => move(1)}
            >
              <ArrowDown size={16} />
              Move later
            </button>
            <button
              type="button"
              className="button small"
              disabled={busy}
              onClick={remove}
            >
              <Trash2 size={16} />
              Remove page
            </button>
          </div>
          <details className="scan-crop">
            <summary>Trim page edges</summary>
            <p>Edges refer to the original photo before rotation.</p>
            {["top", "bottom", "left", "right"].map((edge) => (
              <label key={edge}>
                {edge[0].toUpperCase() + edge.slice(1)}: {page.crop[edge]}%
                <input
                  aria-label={`Trim ${edge}`}
                  type="range"
                  min="0"
                  max="40"
                  value={page.crop[edge]}
                  disabled={busy}
                  onChange={(e) =>
                    update({
                      crop: { ...page.crop, [edge]: Number(e.target.value) },
                    })
                  }
                />
              </label>
            ))}
            <button
              type="button"
              className="button small"
              disabled={busy}
              onClick={() =>
                update({
                  crop: { top: 0, bottom: 0, left: 0, right: 0 },
                  rotation: 0,
                })
              }
            >
              Reset page adjustments
            </button>
          </details>
          <label className="scan-name">
            PDF file name
            <input
              value={name}
              maxLength={150}
              disabled={busy}
              onChange={(e) => setName(e.target.value)}
            />
          </label>
        </>
      )}
      {error && (
        <div className="error" role="alert">
          {error}
        </div>
      )}
      {busy && (
        <p role="status">{status || "Uploading PDF to the main server…"}</p>
      )}
      <div className="scan-actions">
        <button
          type="button"
          className="button"
          disabled={busy}
          onClick={() => {
            if (!pages.length || window.confirm("Discard these scanned pages?"))
              onCancel();
          }}
        >
          Cancel scan
        </button>
        <button
          type="button"
          className="button primary"
          disabled={busy || !pages.length || !name.trim()}
          onClick={async () => {
            if (lock.current) return;
            start();
            try {
              const file = await createScanPdf(pages, name, (n, total) =>
                setStatus(`Creating PDF: page ${n} of ${total}`),
              );
              setStatus(sendingStatus);
              await onReady(file);
            } catch (e) {
              if (mounted.current) setError(e.message);
            } finally {
              finish();
            }
          }}
        >
          <FileCheck2 size={17} />
          {submitLabel}
        </button>
      </div>
      <small>{note}</small>
    </section>
  );
}
