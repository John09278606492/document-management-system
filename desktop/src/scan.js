// Image-only scanner: photographs stay on this device until the reviewed PDF is uploaded.
// pdf-lib is imported statically (not lazily) so that a phone whose page was
// opened before a server update can still build the PDF: an update deletes
// old on-demand files, and scanned pages must never depend on them.
import { PDFDocument } from "pdf-lib";
export const MAX_PAGES = 30;
export async function loadPhoto(blob) {
  const url = URL.createObjectURL(blob);
  try {
    const image = new Image();
    image.src = url;
    await image.decode();
    if (
      !image.naturalWidth ||
      image.naturalWidth * image.naturalHeight > 60000000
    )
      throw Error("This photo is too large. Choose a smaller image.");
    return image;
  } catch {
    throw Error(
      "This photo could not be opened. Use a JPEG, PNG or WebP photo supported by your browser.",
    );
  } finally {
    URL.revokeObjectURL(url);
  }
}
const blobFrom = (canvas) =>
  new Promise((resolve, reject) =>
    canvas.toBlob(
      (b) => (b ? resolve(b) : reject(Error("Unable to prepare this page."))),
      "image/jpeg",
      0.92,
    ),
  );
export async function normalizePhoto(file) {
  if (!file.size || file.size > 25 * 1024 * 1024)
    throw Error("Each photo must be nonempty and no larger than 25 MB.");
  const image = await loadPhoto(file),
    scale = Math.min(
      1,
      2600 / Math.max(image.naturalWidth, image.naturalHeight),
    );
  const canvas = document.createElement("canvas");
  canvas.width = Math.round(image.naturalWidth * scale);
  canvas.height = Math.round(image.naturalHeight * scale);
  const ctx = canvas.getContext("2d");
  ctx.fillStyle = "white";
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.drawImage(image, 0, 0, canvas.width, canvas.height);
  return blobFrom(canvas);
}
export async function renderPage(page) {
  const image = await loadPhoto(page.blob),
    { left, right, top, bottom } = page.crop;
  const x = Math.round((image.naturalWidth * left) / 100),
    y = Math.round((image.naturalHeight * top) / 100);
  const width = Math.round((image.naturalWidth * (100 - left - right)) / 100),
    height = Math.round((image.naturalHeight * (100 - top - bottom)) / 100);
  const rotate = page.rotation % 360,
    swap = rotate === 90 || rotate === 270;
  const canvas = document.createElement("canvas");
  canvas.width = swap ? height : width;
  canvas.height = swap ? width : height;
  const ctx = canvas.getContext("2d");
  ctx.fillStyle = "white";
  ctx.fillRect(0, 0, canvas.width, canvas.height);
  ctx.translate(canvas.width / 2, canvas.height / 2);
  ctx.rotate((rotate * Math.PI) / 180);
  ctx.drawImage(
    image,
    x,
    y,
    width,
    height,
    -width / 2,
    -height / 2,
    width,
    height,
  );
  return {
    blob: await blobFrom(canvas),
    width: canvas.width,
    height: canvas.height,
  };
}
export async function createScanPdf(pages, name, onProgress = () => {}) {
  if (!pages.length || pages.length > MAX_PAGES)
    throw Error(`Choose 1 to ${MAX_PAGES} pages.`);
  const pdf = await PDFDocument.create();
  pdf.setTitle(name);
  pdf.setCreator("BISU DMS document scanner");
  for (let i = 0; i < pages.length; i++) {
    const rendered = await renderPage(pages[i]);
    const image = await pdf.embedJpg(await rendered.blob.arrayBuffer());
    const landscape = rendered.width > rendered.height;
    const size = landscape ? [841.89, 595.28] : [595.28, 841.89];
    const page = pdf.addPage(size);
    const scale = Math.min(
      (size[0] - 24) / rendered.width,
      (size[1] - 24) / rendered.height,
    );
    const w = rendered.width * scale,
      h = rendered.height * scale;
    page.drawImage(image, {
      x: (size[0] - w) / 2,
      y: (size[1] - h) / 2,
      width: w,
      height: h,
    });
    onProgress(i + 1, pages.length);
  }
  const bytes = await pdf.save();
  if (bytes.length > 100 * 1024 * 1024)
    throw Error("The PDF exceeds 100 MB. Remove some pages and try again.");
  const filename =
    (name
      .trim()
      .replace(/[\\/:*?"<>|\x00-\x1f]/g, "-")
      .replace(/\.pdf$/i, "")
      .slice(0, 150) || "Scanned document") + ".pdf";
  return new File([bytes], filename, { type: "application/pdf" });
}
