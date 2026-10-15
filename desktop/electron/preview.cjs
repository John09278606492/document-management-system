const fs = require("node:fs/promises");
const path = require("node:path");
const yauzl = require("yauzl");

// Every file type the app accepts can be previewed. Office files are
// rendered in the app (Word pages, Excel sheets, PowerPoint slides), so
// they are sent as bytes like PDFs and images.
const previewTypes = {
  ".pdf": "application/pdf",
  ".docx":
    "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
  ".xlsx": "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
  ".pptx":
    "application/vnd.openxmlformats-officedocument.presentationml.presentation",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".webp": "image/webp",
  ".txt": "text/plain",
  ".csv": "text/csv",
};
const officeTypes = new Set([".docx", ".xlsx", ".pptx"]);
// Office files are unzipped and laid out in the renderer, so they get a
// tighter limit than PDFs and images, which the browser decodes natively.
const previewLimit = (ext) =>
  (officeTypes.has(ext) ? 25 : 60) * 1024 * 1024;

async function checkOfficeArchive(filePath) {
  const zip = await yauzl.openPromise(filePath);
  let size = 0,
    count = 0;
  try {
    for await (const entry of zip.eachEntry()) {
      size += entry.uncompressedSize;
      if (++count > 10000 || size > 150 * 1024 * 1024)
        throw Error(
          "This Office file is too large to display. Save a copy to open it.",
        );
    }
  } finally {
    zip.close();
  }
}

async function previewFile(file) {
  const ext = path.extname(file.original_name).toLowerCase();
  const type = previewTypes[ext];
  if (!type || file.size > previewLimit(ext))
    return { name: file.original_name, unsupported: true };
  if (officeTypes.has(ext)) {
    try {
      await checkOfficeArchive(file.path);
    } catch (e) {
      return { name: file.original_name, unsupported: true, note: e.message };
    }
  }
  const data = await fs.readFile(file.path);
  const text = type.startsWith("text/");
  return {
    name: file.original_name,
    type,
    data: data.toString(text ? "utf8" : "base64"),
  };
}

module.exports = { previewFile, previewTypes, previewLimit };
