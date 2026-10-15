import React, { useEffect, useRef, useState } from "react";
import { useAnnotations, attachFrameAnnotations, FRAME_ANNOTATION_CSS } from "./Annotations";
import { loadBytes } from "./DocumentPreview";
const frameHtml = `<!doctype html><html><head><meta name="viewport" content="width=device-width,initial-scale=1"><meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data: blob:; font-src data: blob:;"><style>html{-webkit-text-size-adjust:100%;text-size-adjust:100%}body{margin:0;background:#edf1f4;overflow-x:hidden} .docx-wrapper{padding:16px!important} section.docx{margin-bottom:16px!important} ${FRAME_ANNOTATION_CSS}</style></head><body><div id="document-styles"></div><div id="pages"></div></body></html>`;
export default function WordPreview({ preview }) {
  const [error, setError] = useState("");
  const [loading, setLoading] = useState(true);
  const generation = useRef(0);
  const observer = useRef(null);
  const wrapper = useRef(null);
  // Marked changes drawn over the Word pages (inside the frame).
  const annotations = useAnnotations();
  const frameDoc = useRef(null);
  const [rendered, setRendered] = useState(0);
  useEffect(() => {
    const doc = frameDoc.current;
    if (!annotations || !doc) return;
    return attachFrameAnnotations(doc, [...doc.querySelectorAll("section.docx")], annotations);
  }, [annotations, rendered]);
  useEffect(
    () => () => {
      generation.current++;
      observer.current?.disconnect();
    },
    [],
  );
  return (
    <div className="word-preview" ref={wrapper}>
      {loading && <p role="status">Loading document pages…</p>}
      {error && (
        <p role="alert">
          Unable to display this Word document. Use Save copy to view the
          original.
        </p>
      )}
      <iframe
        title="Word document preview"
        sandbox="allow-same-origin"
        srcDoc={frameHtml}
        onLoad={async (e) => {
          const current = ++generation.current;
          const doc = e.currentTarget.contentDocument;
          if (!doc) return;
          setLoading(true);
          setError("");
          doc.addEventListener("click", (event) => {
            if (event.target.closest?.("a")) event.preventDefault();
          });
          try {
            const { renderAsync } = await import("docx-preview");
            await renderAsync(
              await loadBytes(preview),
              doc.getElementById("pages"),
              doc.getElementById("document-styles"),
              {
                useBase64URL: true,
                renderAltChunks: false,
                renderHeaders: true,
                renderFooters: true,
                ignoreLastRenderedPageBreak: false,
              },
            );
            // Pages keep their real (desktop) layout and are scaled to fit.
            // The width is measured outside the frame: iPhone Safari grows
            // a frame to its content's width, so measuring inside it would
            // never shrink the page.
            const fit = () => {
              const available = Math.max(
                100,
                (wrapper.current?.clientWidth ||
                  doc.documentElement.clientWidth) - 40,
              );
              doc.querySelectorAll("section.docx").forEach((page) => {
                const width = page.offsetWidth;
                if (width)
                  page.style.zoom = String(Math.min(1, available / width));
              });
            };
            fit();
            frameDoc.current = doc;
            setRendered((n) => n + 1);
            observer.current?.disconnect();
            observer.current = new ResizeObserver(fit);
            if (wrapper.current) observer.current.observe(wrapper.current);
          } catch {
            if (generation.current === current) setError("failed");
          } finally {
            if (generation.current === current) setLoading(false);
          }
        }}
      />
    </div>
  );
}
