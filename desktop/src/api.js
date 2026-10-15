export const isDesktop = !!window.dms;
const request = async (action, payload = {}) => {
  try {
    const response = await fetch("/api/call", {
      method: "POST",
      credentials: "same-origin",
      headers: { "Content-Type": "application/json", "X-DMS-Request": "1" },
      body: JSON.stringify({ action, payload }),
      signal: AbortSignal.timeout(20000),
    });
    return await response.json();
  } catch {
    return {
      ok: false,
      error:
        "Cannot reach the main server. Check your network and make sure the desktop app is running.",
    };
  }
};
async function download(url) {
  try {
    const res = await fetch(url);
    if (!res.ok) return await res.json();
    const blob = await res.blob();
    const disposition = res.headers.get("content-disposition") || "";
    const name = disposition.match(/filename\*=UTF-8''(.+)/)?.[1];
    const filename = name
      ? decodeURIComponent(name)
      : "BISU-document-register.csv";
    const objectUrl = URL.createObjectURL(blob);
    const link = document.createElement("a");
    link.href = objectUrl;
    link.download = filename;
    link.click();
    setTimeout(() => URL.revokeObjectURL(objectUrl), 60000);
    return { ok: true, value: filename };
  } catch {
    return {
      ok: false,
      error: "Download failed. Check the main server connection.",
    };
  }
}
function fileUrl(id, revision, download = false) {
  return (
    "/api/file?" +
    new URLSearchParams({
      id,
      ...(revision ? { revision } : {}),
      ...(download ? { download: "1" } : {}),
    })
  );
}
export function uploadFile(file, { onProgress, handoff } = {}) {
  return new Promise((resolve) => {
    if (!file.size || file.size > 100 * 1024 * 1024)
      return resolve({
        ok: false,
        error: "Choose a nonempty file up to 100 MB.",
      });
    onProgress?.(0);
    const xhr = new XMLHttpRequest();
    xhr.open("POST", "/api/upload");
    xhr.timeout = 600000;
    xhr.setRequestHeader("X-DMS-Request", "1");
    // A phone sending a scan to a computer's form (no sign-in on the phone).
    if (handoff) xhr.setRequestHeader("X-DMS-Handoff", handoff);
    xhr.setRequestHeader("X-File-Name", encodeURIComponent(file.name));
    xhr.setRequestHeader("Content-Type", "application/octet-stream");
    xhr.upload.onprogress = (e) => {
      if (e.lengthComputable)
        onProgress?.(Math.round((e.loaded / e.total) * 100));
    };
    xhr.onload = () => {
      try {
        resolve(JSON.parse(xhr.responseText));
      } catch {
        resolve({
          ok: false,
          error:
            "The server could not accept the upload. Choose the file again to retry.",
        });
      }
    };
    xhr.onerror =
      xhr.ontimeout =
      xhr.onabort =
        () =>
          resolve({
            ok: false,
            error:
              "Upload interrupted. Check the main server connection, then choose the file again to retry.",
          });
    xhr.send(file);
  });
}
// Opens the browser's file picker; resolves with the chosen files, or null.
function pickFiles({ accept, multiple = false }) {
  return new Promise((resolve) => {
    let settled = false,
      changed = false,
      focusTimer;
    const finish = (result) => {
      if (settled) return;
      settled = true;
      clearTimeout(focusTimer);
      window.removeEventListener("focus", returned);
      input.remove();
      resolve(result);
    };
    const returned = () => {
      focusTimer = setTimeout(() => {
        if (!changed) finish(null);
      }, 1500);
    };
    const input = document.createElement("input");
    input.type = "file";
    input.accept = accept;
    input.multiple = multiple;
    input.addEventListener("cancel", () => finish(null), { once: true });
    input.addEventListener(
      "change",
      () => {
        changed = true;
        finish(input.files?.length ? [...input.files] : null);
      },
      { once: true },
    );
    input.style.cssText = "position:fixed;left:-10000px;width:1px;height:1px";
    document.body.appendChild(input);
    window.addEventListener("focus", returned);
    input.click();
  });
}
async function chooseFile({ onProgress } = {}) {
  const files = await pickFiles({
    accept: ".pdf,.docx,.xlsx,.pptx,.txt,.csv,.png,.jpg,.jpeg,.webp",
  });
  const file = files?.[0];
  if (!file) return { ok: true, value: null };
  if (!file.size || file.size > 100 * 1024 * 1024)
    return { ok: false, error: "Choose a nonempty file up to 100 MB." };
  try {
    return await uploadFile(file, { onProgress });
  } catch {
    return {
      ok: false,
      error: "Upload interrupted. Choose the file again to retry.",
    };
  }
}
// Bulk blank-form import from a browser: upload the chosen files one by one
// (with progress), then the server reads them and returns the plan.
const importListeners = new Set();
let importCancelled = false;
const importProgress = (p) => importListeners.forEach((fn) => fn(p));
async function importFormsScan() {
  const files = await pickFiles({ accept: ".docx,.xlsx,.pdf", multiple: true });
  if (!files) return { ok: true, value: null };
  if (files.length > 500)
    return { ok: false, error: "Import up to 500 files at a time." };
  importCancelled = false;
  const tokens = [];
  for (const [i, file] of files.entries()) {
    if (importCancelled) return { ok: false, error: "Import cancelled." };
    importProgress({
      done: i,
      total: files.length,
      name: file.name,
      phase: "upload",
    });
    const result = await uploadFile(file);
    if (!result.ok)
      return { ok: false, error: `${file.name}: ${result.error}` };
    tokens.push(result.value.token);
  }
  importProgress({
    done: files.length,
    total: files.length,
    name: "",
    phase: "read",
  });
  return request("importUploadedForms", { tokens });
}
const desktopOnly = async () => ({
  ok: false,
  error: "Use the desktop main server for this action.",
});
// Portal (browser) remembered accounts: name and email only. Passwords
// are left to the browser's own password manager; a web page must not
// keep passwords in its storage.
const SAVED_KEY = "bisu-dms-saved-accounts";
const readSaved = () => {
  try {
    const rows = JSON.parse(localStorage.getItem(SAVED_KEY) || "[]");
    return Array.isArray(rows)
      ? rows.filter((r) => typeof r?.email === "string")
      : [];
  } catch {
    return [];
  }
};
const writeSaved = (rows) => {
  try {
    localStorage.setItem(SAVED_KEY, JSON.stringify(rows.slice(0, 8)));
  } catch {
    // Private browsing or blocked storage: remembering is best-effort.
  }
};
const browserSavedAccounts = {
  savedAccounts: async () => ({
    ok: true,
    value: readSaved().map((r) => ({ ...r, hasPassword: false })),
  }),
  savedAccountPassword: async () => ({ ok: true, value: "" }),
  rememberAccount: async ({ email, name, role, onlyIfSaved }) => {
    const rows = readSaved();
    const key = email.toLowerCase();
    if (onlyIfSaved && !rows.some((r) => r.email.toLowerCase() === key))
      return { ok: true, value: false };
    writeSaved([
      { email, name, role, savedAt: new Date().toISOString() },
      ...rows.filter((r) => r.email.toLowerCase() !== key),
    ]);
    return { ok: true, value: true };
  },
  forgetAccount: async (email) => {
    writeSaved(
      readSaved().filter((r) => r.email.toLowerCase() !== email.toLowerCase()),
    );
    return { ok: true, value: true };
  },
  forgetSavedPassword: async () => ({ ok: true, value: true }),
};

export const api = window.dms || {
  ...browserSavedAccounts,
  call: request,
  chooseFile,
  openFile: (id, revision) => download(fileUrl(id, revision, true)),
  exportFile: (id, revision) => download(fileUrl(id, revision, true)),
  previewTemplate: (id) => request("previewTemplate", { id }),
  importFormsScan,
  createScanHandoff: (label) => request("createScanHandoff", { label }),
  scanHandoffStatus: (token) => request("scanHandoffStatus", { token }),
  importFormsCancel: async () => {
    importCancelled = true;
    return { ok: true, value: true };
  },
  importFormsApply: (token, ids) =>
    request("applyUploadedForms", { token, ids }),
  onImportProgress: (fn) => {
    importListeners.add(fn);
    return () => importListeners.delete(fn);
  },
  exportTemplate: (id) =>
    download("/api/template?" + new URLSearchParams({ id })),
  exportRegister: () => download("/api/register"),
  reportExport: (p, format) =>
    download("/api/report?" + new URLSearchParams({ format, params: JSON.stringify(p) })),
  preview: async (id, revision) => {
    const detail = await request("details", { id });
    if (!detail.ok) return detail;
    // "filled:<revision>" is the template filled in from that revision's scan.
    const filled = String(revision || "").startsWith("filled:");
    const base = filled ? revision.slice(7) : revision;
    const found = base
      ? detail.value.revisions.find((r) => r.id === base)
      : detail.value.revisions[0];
    const r =
      filled && found
        ? found.filled_name && {
            ...found,
            original_name: found.filled_name,
            size: found.filled_size,
          }
        : found;
    if (!r) return { ok: false, error: "Revision not found." };
    return previewOf(fileUrl(id, revision), r.original_name, r.size);
  },
  // Files chosen or uploaded but not saved yet.
  previewChosen: (file) =>
    previewOf(
      "/api/pending?" + new URLSearchParams({ token: file.token }),
      file.name,
      file.size,
    ),
  importPreview: (token, id, row) =>
    previewOf(
      "/api/import-file?" + new URLSearchParams({ plan: token, id }),
      row.name,
      row.size,
    ),
  backup: desktopOnly,
  restore: desktopOnly,
  openDataFolder: desktopOnly,
  chooseBackupScheduleFolder: desktopOnly,
};
// A preview of a file the server serves at `url`.
async function previewOf(url, name, size) {
  const extension = name.split(".").pop().toLowerCase();
  // Same types and limits as electron/preview.cjs.
  const types = {
    pdf: "application/pdf",
    docx: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    xlsx: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    pptx: "application/vnd.openxmlformats-officedocument.presentationml.presentation",
    png: "image/png",
    jpg: "image/jpeg",
    jpeg: "image/jpeg",
    webp: "image/webp",
    txt: "text/plain",
    csv: "text/csv",
  };
  const limit =
    (["docx", "xlsx", "pptx"].includes(extension) ? 25 : 60) * 1024 * 1024;
  if (!types[extension] || size > limit)
    return { ok: true, value: { unsupported: true, name } };
  if (types[extension].startsWith("text/")) {
    try {
      const res = await fetch(url);
      if (!res.ok) return await res.json();
      return {
        ok: true,
        value: {
          name,
          type: types[extension],
          data: await res.text(),
        },
      };
    } catch {
      return {
        ok: false,
        error: "Preview unavailable. Check the server connection.",
      };
    }
  }
  return {
    ok: true,
    value: { name, type: types[extension], url },
  };
}

/** The phone side of a scan hand-off: who and what the scan is for. */
export async function handoffInfo(token) {
  try {
    const res = await fetch("/api/handoff?" + new URLSearchParams({ token }), {
      headers: { "X-DMS-Request": "1" },
    });
    return await res.json();
  } catch {
    return {
      ok: false,
      error:
        "The main server can't be reached. Connect this phone to the campus Wi-Fi and try again.",
    };
  }
}
