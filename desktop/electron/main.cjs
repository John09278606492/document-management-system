const {
  app,
  BrowserWindow,
  ipcMain,
  dialog,
  shell,
  Menu,
  session,
  clipboard,
  safeStorage,
} = require("electron");
const { Store, allowedExtensions } = require("./store.cjs");
const { previewFile } = require("./preview.cjs");
const { SavedAccounts } = require("./saved-accounts.cjs");
const intel = require("./doc-intel.cjs");
const { Portal } = require("./portal.cjs");
const { DatabaseSync } = require("node:sqlite");
const { randomUUID, createHash } = require("node:crypto");
const { pathToFileURL } = require("node:url");
const path = require("node:path");
const fs = require("node:fs");
app.setName("BISU Document Management");
// Taskbar grouping and notifications use the installer's app id.
if (process.platform === "win32") app.setAppUserModelId("ph.edu.bisu.balilihan.dms");
if (process.env.DMS_DATA_DIR)
  app.setPath("userData", path.resolve(process.env.DMS_DATA_DIR));
const root = path.join(app.getPath("userData"), "workspace");
const uiDirectory = process.env.DMS_DEV_MODE === "1" && process.env.DMS_UI_DIR ? path.resolve(process.env.DMS_UI_DIR) : path.join(__dirname,"../dist");
const entry = path.join(uiDirectory,"index.html");
let store, win, portal;
const selected = new Map();
const mutationActions = new Set([
  "createDocument",
  "addRevision",
  "saveTemplate",
  "adoptOfficialForm",
]);
// Opens the workspace with background reading of document contents
// (search, form codes); older documents are indexed shortly after start.
function openStore() {
  const s = new Store(root);
  s.autoIndex = true;
  setTimeout(() => {
    if (!s.closed)
      s.indexBacklog().catch((e) => console.error("[content index]", e.message));
  }, 8000);
  return s;
}
/** A report page printed to PDF by Chromium (A4, page numbers in the footer). */
async function renderPdf(html, { landscape = false, title = "" } = {}) {
  const file = path.join(require("node:os").tmpdir(), `bisu-report-${randomUUID()}.html`);
  fs.writeFileSync(file, html);
  const view = new BrowserWindow({ show: false, webPreferences: { javascript: false, sandbox: true } });
  try {
    await view.loadFile(file);
    const safe = String(title).replace(/[<>&]/g, "");
    return await view.webContents.printToPDF({
      pageSize: "A4",
      landscape,
      printBackground: true,
      margins: { marginType: "custom", top: 0.45, bottom: 0.6, left: 0.45, right: 0.45 },
      displayHeaderFooter: true,
      headerTemplate: "<span></span>",
      footerTemplate: `<div style="font-family:Arial,sans-serif;font-size:7.5px;color:#555;width:100%;padding:0 0.45in;display:flex;justify-content:space-between"><span>${safe} · BISU Document Management System</span><span>Page <span class="pageNumber"></span> of <span class="totalPages"></span></span></div>`,
    });
  } finally {
    view.destroy();
    fs.rmSync(file, { force: true });
  }
}
function chooseToken(token) {
  if (!token) return null;
  const file = selected.get(token);
  if (!file || Date.now() - file.time > 3600000)
    throw new Error("Select the file again.");
  return file.path;
}
function register(channel, fn) {
  ipcMain.handle(channel, async (event, ...args) => {
    try {
      if (
        event.sender !== win?.webContents ||
        event.senderFrame !== win.webContents.mainFrame ||
        event.senderFrame.url !== pathToFileURL(entry).href
      )
        throw new Error("Untrusted application window.");
      return { ok: true, value: await fn(...args) };
    } catch (e) {
      console.error(`[${channel}]`, e.message);
      return {
        ok: false,
        error: e.message.includes("UNIQUE constraint")
          ? "This email, office code, or form code is already in use."
          : e.message,
      };
    }
  });
}
function safeFile(file) {
  if (
    !allowedExtensions.has(path.extname(file.path).toLowerCase()) ||
    !fs.existsSync(file.path)
  )
    throw new Error(
      "The document file is missing or unsupported. Restore it from a backup.",
    );
  return file;
}
function exportDestination(target) {
  const relative = path.relative(root, path.resolve(target));
  if (
    !relative ||
    (!relative.startsWith(".." + path.sep) &&
      relative !== ".." &&
      !path.isAbsolute(relative))
  )
    throw new Error("Choose a save location outside the managed workspace.");
  return target;
}
function csvCell(v) {
  const s = String(v ?? "");
  return (
    '"' + (/^[=+@\-\t\r]/.test(s) ? "'" + s : s).replaceAll('"', '""') + '"'
  );
}
function setupIPC() {
  register("dms:allow-office-connections", async () => {
    store.admin();
    const port = portal.port;
    if (!Number.isInteger(port) || port < 1024 || port > 65535)
      throw new Error("Start the portal on a valid port first.");
    // Installed: the script ships next to app.asar (PowerShell cannot read
    // inside the archive) and the rule targets the installed executable.
    const scriptPath = (
      app.isPackaged
        ? path.join(process.resourcesPath, "Allow Office Portal.ps1")
        : path.join(__dirname, "../Allow Office Portal.ps1")
    ).replaceAll("'", "''");
    const program = process.execPath.replaceAll("'", "''");
    const command = `$p = Start-Process -FilePath powershell.exe -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ArgumentList '-NoProfile -ExecutionPolicy Bypass -File "${scriptPath}" -Port ${port} -Program "${program}"'; exit $p.ExitCode`;
    await new Promise((resolve, reject) =>
      require("node:child_process").execFile(
        "powershell.exe",
        ["-NoProfile", "-Command", command],
        { windowsHide: true },
        (error) =>
          error
            ? reject(
                new Error(
                  "Windows administrator approval is required to allow office connections. You can also run Allow Office Portal.ps1 as administrator.",
                ),
              )
            : resolve(),
      ),
    );
    return true;
  });
  register("dms:server-status", () => portal.status());
  // Remembered sign-ins for this computer (see saved-accounts.cjs).
  const saved = new SavedAccounts(
    path.join(app.getPath("userData"), "saved-accounts.json"),
    safeStorage,
  );
  const savedEmail = (email) => {
    if (typeof email !== "string" || !email || email.length > 320)
      throw new Error("Choose a saved account.");
    return email;
  };
  register("dms:saved-accounts", () => saved.list());
  register("dms:saved-account-password", (email) =>
    saved.password(savedEmail(email)),
  );
  register("dms:remember-account", (p = {}) => {
    // Only the account that is signed in right now can be remembered.
    const me = store.me();
    if (savedEmail(p.email).toLowerCase() !== me.email.toLowerCase())
      throw new Error("Sign in before saving this account.");
    if (p.password !== undefined && typeof p.password !== "string")
      throw new Error("Invalid password.");
    return saved.remember({
      email: me.email,
      name: me.name,
      role: me.role,
      password: p.password,
      onlyIfSaved: !!p.onlyIfSaved,
    });
  });
  register("dms:forget-account", (email) => saved.forget(savedEmail(email)));
  register("dms:forget-saved-password", (email) =>
    saved.forgetPassword(savedEmail(email)),
  );
  register("dms:server-control", async (p) => {
    store.admin();
    if (p.action === "stop") {
      await portal.stop();
      store.run(
        "INSERT INTO settings VALUES('portal_enabled','0') ON CONFLICT(key) DO UPDATE SET value='0'",
      );
    } else if (p.action === "start") {
      const port = Number(p.port);
      if (!Number.isInteger(port) || port < 1024 || port > 65535)
        throw new Error("Choose a port between 1024 and 65535.");
      if (portal.status().running && portal.port !== port) await portal.stop();
      await portal.start(port);
      store.run(
        "INSERT INTO settings VALUES('portal_enabled','1') ON CONFLICT(key) DO UPDATE SET value='1'",
      );
      store.run(
        "INSERT INTO settings VALUES('portal_port',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        String(port),
      );
    } else throw new Error("Unknown server action.");
    return portal.status();
  });
  register("dms:portal-link", async (p) => {
    const status = portal.status();
    const urls = [status.localUrl, ...status.addresses.map((a) => a.url)];
    if (!status.running || !urls.includes(p.url))
      throw new Error("Choose a running portal address.");
    if (p.copy) clipboard.writeText(p.url);
    else await shell.openExternal(p.url);
    return true;
  });
  const actions = new Set([
    "bootstrap",
    "setup",
    "login",
    "logout",
    "state",
    "previewTemplate",
    "details",
    "createDocument",
    "updateDocument",
    "addRevision",
    "setStatus",
    "route",
    "saveOffice",
    "saveTemplate",
    "saveUser",
    "reviewRegistration",
    "createRequest",
    "fulfillRequest",
    "changePassword",
    "classify",
    "saveBackupSchedule",
    "runScheduledBackupNow",
    "saveCleanupPolicy",
    "purgeCandidates",
    "purgeDocuments",
    "analyzeFile",
    "searchContent",
    "officialForms",
    "adoptOfficialForm",
    "templateFields",
    "checkFormCode",
    "analyzeTemplateFile",
    "removeOfficialForm",
    "previewFilledForm",
    "checkTemplateBlanks",
    "requestRevision",
    "reportCatalog",
    "reportPreview",
  ]);
  // Reads a chosen file without using it up (the user files it afterwards).
  const peekActions = new Set([
    "analyzeFile",
    "templateFields",
    "checkFormCode",
    "analyzeTemplateFile",
  ]);
  // Templates must carry a readable blank form showing their code.
  const templateActions = new Set(["saveTemplate", "adoptOfficialForm"]);
  // Filing under a template checks the form code and fills the template.
  const checkedActions = new Set(["createDocument", "addRevision", "updateDocument"]);
  register("dms:call", async (action, p = {}) => {
    if (!actions.has(action)) throw new Error("Unknown action.");
    if (
      !p ||
      typeof p !== "object" ||
      Array.isArray(p) ||
      // Room for a large form's reviewed values (up to 160 fields).
      JSON.stringify(p).length > 120000
    )
      throw new Error("Invalid form data.");
    // The chosen file's path and, for scans sent from a phone, its name.
    const args =
      mutationActions.has(action) || peekActions.has(action)
        ? [chooseToken(p.fileToken), selected.get(p.fileToken)?.name]
        : [];
    const result = checkedActions.has(action)
      ? await store.fileWithChecks(action, p, ...args)
      : templateActions.has(action)
        ? await store.templateWithChecks(action, p, ...args)
        : await store[action](p, ...args);
    if (mutationActions.has(action) && p.fileToken)
      selected.delete(p.fileToken);
    if (action === "logout") selected.clear();
    return result;
  });
  register("dms:choose-file", async () => {
    store.me();
    const result = await dialog.showOpenDialog(win, {
      title: "Choose a document",
      properties: ["openFile"],
      filters: [
        {
          name: "Documents and images",
          extensions: [...allowedExtensions].map((x) => x.slice(1)),
        },
      ],
    });
    if (result.canceled) return null;
    const filePath = result.filePaths[0];
    const stat = fs.statSync(filePath);
    if (!stat.isFile() || !stat.size || stat.size > 100 * 1024 * 1024)
      throw new Error("Choose a nonempty file up to 100 MB.");
    if (!allowedExtensions.has(path.extname(filePath).toLowerCase()))
      throw new Error("This file type is unsupported.");
    const token = randomUUID();
    if (selected.size > 100) selected.clear();
    selected.set(token, { path: filePath, time: Date.now() });
    return { token, name: path.basename(filePath), size: stat.size };
  });
  register("dms:open-file", async (did, rid) => {
    const file = safeFile(store.fileFor(did, rid));
    const error = await shell.openPath(file.path);
    if (error) throw new Error(error);
    store.markOpened(did);
    return true;
  });
  register("dms:preview", async (did, rid) => {
    const file = safeFile(store.fileFor(did, rid));
    const preview = await previewFile(file);
    if (!preview.unsupported) store.markOpened(did);
    return preview;
  });
  register("dms:export-file", async (did, rid) => {
    const f = safeFile(store.fileFor(did, rid));
    const res = await dialog.showSaveDialog(win, {
      title: "Save a document copy",
      defaultPath: f.original_name,
    });
    if (res.canceled) return null;
    if (path.resolve(res.filePath) === path.resolve(f.path))
      throw new Error("Choose a location outside the managed document folder.");
    fs.copyFileSync(f.path, exportDestination(res.filePath));
    store.audit("Copy exported", f.original_name, did);
    return res.filePath;
  });
  // Reports: PDF (printed by Chromium from the same page as the preview) or Excel.
  register("dms:report-export", async (p, format) => {
    const preview = store.reportPreview(p || {});
    const pdf = format !== "xlsx";
    const res = await dialog.showSaveDialog(win, {
      title: "Save the report",
      defaultPath: `${preview.filename}.${pdf ? "pdf" : "xlsx"}`,
      filters: [pdf ? { name: "PDF", extensions: ["pdf"] } : { name: "Excel workbook", extensions: ["xlsx"] }],
    });
    if (res.canceled) return null;
    const data = pdf
      ? await renderPdf(preview.html, { landscape: preview.landscape, title: preview.title })
      : (await store.reportXlsx(p || {})).buffer;
    fs.writeFileSync(exportDestination(res.filePath), data);
    store.audit("Report exported", `${preview.title} · ${pdf ? "PDF" : "Excel"}`);
    return res.filePath;
  });
  register("dms:export-register", async () => {
    const documents = store.listDocuments();
    const res = await dialog.showSaveDialog(win, {
      title: "Export document register",
      defaultPath: "BISU-document-register.csv",
      filters: [{ name: "CSV", extensions: ["csv"] }],
    });
    if (res.canceled) return null;
    const columns = [
      ["Control number", "code"],
      ["Title", "title"],
      ["Office", "office_name"],
      ["Status", "status"],
      ["Revision", "version"],
      ["Retention date", "retention_date"],
      ["Filed on", "created_at"],
    ];
    const csv = [
      columns.map((c) => csvCell(c[0])).join(","),
      ...documents.map((d) => columns.map((c) => csvCell(d[c[1]])).join(",")),
    ].join("\r\n");
    fs.writeFileSync(exportDestination(res.filePath), "\uFEFF" + csv);
    store.audit("Register exported", `${documents.length} documents`);
    return res.filePath;
  });
  // Blank form import (DCO). The scanned plan, with full file paths, stays
  // in the main process; the window sees relative names and picks rows by id.
  const importPlans = new Map();
  let importScan = null;
  register("dms:import-forms-scan", async (mode = "folder") => {
    store.admin();
    const files = mode === "files";
    const res = await dialog.showOpenDialog(win, {
      title: files
        ? "Choose the blank form files"
        : "Choose the folder with the blank forms",
      properties: files ? ["openFile", "multiSelections"] : ["openDirectory"],
      filters: files
        ? [{ name: "Blank forms", extensions: ["docx", "xlsx", "pdf"] }]
        : undefined,
    });
    if (res.canceled) return null;
    const folder = files
      ? `${res.filePaths.length} chosen file${res.filePaths.length === 1 ? "" : "s"}`
      : res.filePaths[0];
    const signal = { aborted: false };
    if (importScan) importScan.aborted = true;
    importScan = signal;
    try {
      const options = {
        signal,
        onProgress: (p) =>
          !win?.isDestroyed() && win.webContents.send("dms:import-progress", p),
      };
      const rows = files
        ? await store.scanFormFiles(
            res.filePaths.map((f) => ({
              path: f,
              rel: path.basename(f),
              size: fs.statSync(f).size,
            })),
            options,
          )
        : await store.scanBlankForms(folder, options);
      const token = randomUUID();
      importPlans.clear();
      importPlans.set(token, rows);
      return {
        token,
        folder,
        rows: rows.map((r) => ({ ...r, path: undefined })),
      };
    } finally {
      if (importScan === signal) importScan = null;
    }
  });
  register("dms:import-forms-cancel", () => {
    if (importScan) importScan.aborted = true;
    return true;
  });
  // Phone scan hand-off for the desktop app: a QR code opens a scan page on
  // a phone; the scanned PDF becomes this form's chosen file.
  register("dms:handoff-create", (label) => {
    const user = store.me();
    if (!portal) throw new Error("The office web portal is not available.");
    return portal.createHandoff({ owner: "desktop", userId: user.id, label });
  });
  register("dms:handoff-status", (token) => {
    store.me();
    const { status, file, path: filePath } = portal.handoffStatus(token, "desktop");
    if (file && filePath && !selected.has(file.token))
      selected.set(file.token, { path: filePath, name: file.name, time: Date.now() });
    return { status, file };
  });
  // Previews of files that are chosen but not saved yet.
  register("dms:preview-chosen", async (token) => {
    store.me();
    const file = chooseToken(token);
    if (!file) throw new Error("Choose the file again.");
    return previewFile({
      path: file,
      original_name: selected.get(token)?.name || path.basename(file),
      size: fs.statSync(file).size,
    });
  });
  register("dms:import-preview", async (token, id) => {
    store.admin();
    const row = importPlans.get(token)?.find((r) => r.id === Number(id));
    if (!row) throw new Error("Choose the files again.");
    return previewFile({ path: row.path, original_name: row.name, size: row.size });
  });
  register("dms:import-forms-apply", (token, ids) => {
    store.admin();
    const rows = importPlans.get(token);
    if (!rows) throw new Error("Choose the folder again.");
    const chosen = new Set((Array.isArray(ids) ? ids : []).map(Number));
    importPlans.delete(token);
    return store.applyBlankForms(rows.filter((r) => chosen.has(r.id)));
  });
  register("dms:choose-backup-schedule-folder", async () => {
    store.admin();
    const res = await dialog.showOpenDialog(win, {
      title: "Choose where scheduled backups are saved",
      properties: ["openDirectory", "createDirectory"],
    });
    return res.canceled ? null : store.setBackupFolder(res.filePaths[0]);
  });
  register("dms:backup", async () => {
    store.admin();
    const res = await dialog.showOpenDialog(win, {
      title: "Choose where to save the backup folder",
      properties: ["openDirectory", "createDirectory"],
    });
    return res.canceled ? null : store.backup(res.filePaths[0]);
  });
  register("dms:restore", async () => {
    store.admin();
    const res = await dialog.showOpenDialog(win, {
      title: "Choose a BISU DMS backup folder",
      properties: ["openDirectory"],
    });
    if (res.canceled) return null;
    const backupDir = res.filePaths[0];
    const manifest = JSON.parse(
      fs.readFileSync(path.join(backupDir, "manifest.json"), "utf8"),
    );
    if (
      !manifest ||
      manifest.application !== "bisu-dms-desktop" ||
      manifest.version !== 1 ||
      typeof manifest.createdAt !== "string" ||
      !Number.isFinite(Date.parse(manifest.createdAt))
    )
      throw new Error("Choose a compatible BISU DMS backup.");
    const check = new DatabaseSync(path.join(backupDir, "dms.sqlite"), {
      readOnly: true,
    });
    let files;
    try {
      if (
        check.prepare("PRAGMA integrity_check").get().integrity_check !==
          "ok" ||
        check.prepare("PRAGMA foreign_key_check").all().length
      )
        throw new Error("The backup database failed its integrity check.");
      if (check.prepare("PRAGMA user_version").get().user_version !== 1)
        throw new Error("Unsupported backup version.");
      if (
        !check
          .prepare("SELECT id FROM users WHERE role='super_admin' AND active=1")
          .get()
      )
        throw new Error("Backup has no active DCO account.");
      files = check.prepare("SELECT * FROM files").all();
      for (const f of files) {
        if (
          !/^[a-f0-9-]{36}\.[a-z0-9]+$/.test(f.stored_name) ||
          !allowedExtensions.has(path.extname(f.stored_name))
        )
          throw new Error("Invalid backup file name.");
        const data = fs.readFileSync(
          path.join(backupDir, "files", f.stored_name),
        );
        if (
          data.length !== f.size ||
          createHash("sha256").update(data).digest("hex") !== f.sha256
        )
          throw new Error(
            `Backup file is missing or damaged: ${f.original_name}`,
          );
      }
    } finally {
      check.close();
    }
    const approval = await dialog.showMessageBox(win, {
      type: "warning",
      title: "Restore workspace",
      message: "Replace this workspace with the selected backup?",
      detail:
        "A recovery backup of the current workspace will be saved first. You will sign in using an account from the restored backup.",
      buttons: ["Cancel", "Restore backup"],
      defaultId: 0,
      cancelId: 0,
    });
    if (approval.response !== 1) return null;
    const recovery = store.backup(app.getPath("userData"));
    const stage = path.join(app.getPath("userData"), `restore-${randomUUID()}`);
    fs.mkdirSync(path.join(stage, "files"), { recursive: true });
    fs.copyFileSync(
      path.join(backupDir, "dms.sqlite"),
      path.join(stage, "dms.sqlite"),
    );
    for (const f of files)
      fs.copyFileSync(
        path.join(backupDir, "files", f.stored_name),
        path.join(stage, "files", f.stored_name),
      );
    const old = root + `-before-restore-${Date.now()}`;
    portal.invalidate();
    store.close();
    store = null;
    let oldMoved = false;
    let replacementMoved = false;
    try {
      fs.renameSync(root, old);
      oldMoved = true;
      fs.renameSync(stage, root);
      replacementMoved = true;
      store = openStore();
      store.run(
        "INSERT INTO settings VALUES('last_backup',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
        manifest.createdAt,
      );
      store.audit(
        "Workspace restored",
        `Restored from ${backupDir}. Recovery copy: ${recovery}`,
      );
    } catch (e) {
      if (store) {
        store.close();
        store = null;
      }
      if (replacementMoved && fs.existsSync(root))
        fs.renameSync(root, root + `-failed-${Date.now()}`);
      if (oldMoved && fs.existsSync(old)) fs.renameSync(old, root);
      store = openStore();
      throw new Error(
        "Restore failed. The previous workspace was recovered. " + e.message,
      );
    }
    selected.clear();
    return { recovery };
  });
  register("dms:open-data-folder", async () => {
    store.admin();
    const error = await shell.openPath(root);
    if (error) throw new Error(error);
  });
  register("dms:export-template", async (tid) => {
    const f = store.templateFile(tid);
    const res = await dialog.showSaveDialog(win, {
      title: "Save blank form",
      defaultPath: f.original_name,
    });
    if (res.canceled) return null;
    fs.copyFileSync(
      path.join(root, "files", f.stored_name),
      exportDestination(res.filePath),
    );
    return res.filePath;
  });
}
if (!app.requestSingleInstanceLock()) app.quit();
else {
  app.on("second-instance", () => {
    if (win) {
      if (win.isMinimized()) win.restore();
      win.focus();
    }
  });
  app
    .whenReady()
    .then(async () => {
      store = openStore();
      portal = new Portal(() => store, uiDirectory, { renderPdf });
      // Scheduled backups: check shortly after start (catching up a missed
      // slot) and then every minute. Runs without anyone signed in.
      const backupTick = () =>
        store?.runScheduledBackup().catch((e) =>
          console.error("[scheduled backup]", e.message),
        );
      setTimeout(backupTick, 20000);
      setInterval(backupTick, 60000);
      if (
        store.one("SELECT value FROM settings WHERE key='portal_enabled'")
          ?.value !== "0"
      ) {
        const port = Number(
          process.env.DMS_PORTAL_PORT ??
            store.one("SELECT value FROM settings WHERE key='portal_port'")
              ?.value ??
            4377,
        );
        try {
          await portal.start(port);
        } catch (e) {
          console.error(e.message);
        }
      }
      setupIPC();
      Menu.setApplicationMenu(null);
      session.defaultSession.setPermissionRequestHandler(
        (_wc, _permission, callback) => callback(false),
      );
      session.defaultSession.webRequest.onBeforeRequest((details, callback) =>
        callback({ cancel: /^https?:/i.test(details.url) }),
      );
      win = new BrowserWindow({
        width: 1440,
        height: 940,
        minWidth: 1000,
        minHeight: 700,
        backgroundColor: "#f5f3f9",
        title: "BISU • Document Management",
        icon: path.join(__dirname, "../public/app-icon.png"),
        show: false,
        webPreferences: {
          preload: path.join(__dirname, "preload.cjs"),
          contextIsolation: true,
          nodeIntegration: false,
          sandbox: true,
          webSecurity: true,
        },
      });
      win.webContents.setWindowOpenHandler(() => ({ action: "deny" }));
      win.webContents.on("will-navigate", (event) => event.preventDefault());
      // Open filling the screen (maximized: taskbar and window buttons stay
      // available). F11 switches to true fullscreen and back.
      win.once("ready-to-show", () => {
        win.maximize();
        win.show();
      });
      win.webContents.on("before-input-event", (event, input) => {
        if (input.type === "keyDown" && input.key === "F11") {
          event.preventDefault();
          win.setFullScreen(!win.isFullScreen());
        }
      });
      if (process.env.DMS_DEV_MODE === "1")
        process.on("message", (message) => {
          if (message?.type === "reload") win?.webContents.reload();
          if (message?.type === "quit") app.quit();
        });
      await win.loadFile(entry);
      if (process.env.DMS_DEV_MODE === "1")
        process.send?.({ type: "ready", port: portal.port });
    })
    .catch((error) => {
      dialog.showErrorBox("Unable to open BISU DMS", error.message);
      app.quit();
    });
  app.on("window-all-closed", () => app.quit());
  app.on("before-quit", () => {
    intel.shutdown();
    if (portal) portal.stop();
    if (store) {
      store.close();
      store = null;
    }
  });
}
