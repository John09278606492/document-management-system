// Captures the screenshots for the user guide from the real app, in
// disposable workspaces with fictional sample data. For every screenshot it
// records the on-screen boxes of the elements to point at; annotate.py then
// draws numbered labels and arrows on them.
//   node docs/guide/capture.cjs            (uses the packaged app if built)
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { PDFDocument, StandardFonts, rgb } = require("pdf-lib");
const { Store } = require("../../electron/store.cjs");

const appPath = path.resolve(__dirname, "../..");
const packaged = path.join(appPath, "release/win-unpacked/BISU-DMS.exe");
const executablePath = process.env.DMS_ELECTRON_PATH || (fs.existsSync(packaged) ? packaged : undefined);
const out = path.join(__dirname, "raw");
fs.rmSync(out, { recursive: true, force: true });
fs.mkdirSync(out, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-guide-"));
const PW = "Guide-sample-2026";
const DCO = "ana.reyes@bisu.example";
const shots = [];

/* ---------------------------- sample files ---------------------------- */
async function samplePdf(file, title, office, pages = 1) {
  const pdf = await PDFDocument.create();
  const bold = await pdf.embedFont(StandardFonts.HelveticaBold);
  const font = await pdf.embedFont(StandardFonts.Helvetica);
  for (let p = 0; p < pages; p++) {
    const page = pdf.addPage([595, 842]);
    page.drawRectangle({ x: 0, y: 812, width: 595, height: 30, color: rgb(0.2, 0.004, 0.4) });
    page.drawText("BOHOL ISLAND STATE UNIVERSITY - BALILIHAN CAMPUS", { x: 40, y: 822, size: 11, font: bold, color: rgb(1, 0.77, 0.04) });
    page.drawText(office, { x: 40, y: 780, size: 10, font, color: rgb(0.3, 0.3, 0.35) });
    page.drawText(p ? `${title} (continued)` : title, { x: 40, y: 750, size: 18, font: bold });
    const lines = [
      "This is a sample document created for the BISU DMS user guide.",
      "It is not an official record. Names and details are fictional.",
      "",
      "1. Purpose of the activity and the offices involved.",
      "2. Schedule, venue and participants.",
      "3. Budget requirements and source of funds.",
      "4. Expected outputs and monitoring.",
      "",
      "Prepared by the office named above and filed through the",
      "Document Management System for tracking and retention.",
    ];
    lines.forEach((t, i) => page.drawText(t, { x: 40, y: 710 - i * 20, size: 11, font }));
    page.drawText(`Page ${p + 1} of ${pages}`, { x: 500, y: 30, size: 9, font, color: rgb(0.4, 0.4, 0.45) });
  }
  fs.writeFileSync(file, await pdf.save());
  return file;
}

/* ------------------------------ capturing ------------------------------ */
// marks: [{ target: Locator, label }] numbered in order.
async function shot(page, name, marks = [], { settle = 450 } = {}) {
  // Close leftover "saved" notifications so they don't cover the screen.
  const toast = page.getByRole("button", { name: "Dismiss notification" });
  while (await toast.count()) await toast.first().click().catch(() => {});
  await page.waitForTimeout(settle);
  const resolved = [];
  for (const [i, m] of marks.entries()) {
    const loc = m.target.first();
    await loc.waitFor({ state: "visible", timeout: 15000 });
    const box = await loc.boundingBox();
    resolved.push({ n: i + 1, label: m.label, box: [box.x, box.y, box.width, box.height] });
  }
  const file = path.join(out, `${name}.png`);
  await page.screenshot({ path: file });
  const dpr = await page.evaluate(() => devicePixelRatio);
  shots.push({ name, file: path.basename(file), dpr, marks: resolved });
  console.log(`  captured ${name} (${resolved.length} marks)`);
}
const m = (target, label) => ({ target, label });

async function launch(profile, extraEnv = {}) {
  const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0", ...extraEnv };
  delete env.ELECTRON_RUN_AS_NODE;
  const app = await electron.launch({ args: [appPath], env, executablePath });
  opened.push(app);
  const page = await app.firstWindow();
  page.setDefaultTimeout(20000);
  await page.waitForLoadState("domcontentloaded");
  // The app maximizes itself when first shown; wait for that, then use a
  // fixed size that reads well on an A4 page.
  await page.waitForTimeout(1500);
  await app.evaluate(({ BrowserWindow }) => {
    const w = BrowserWindow.getAllWindows()[0];
    w.unmaximize();
    w.setContentSize(1440, 900);
    w.center();
  });
  await page.waitForTimeout(800);
  return { app, page };
}
async function signIn(page, email, password = PW) {
  await page.getByLabel("Email address", { exact: true }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
}
async function signOut(page) {
  await page.getByRole("button", { name: /Account menu/ }).click();
  await page.getByRole("menuitem", { name: "Sign out" }).click();
  await page.getByRole("dialog").getByRole("button", { name: "Confirm", exact: true }).click();
  await page.getByRole("button", { name: "Sign in", exact: true }).waitFor();
}
const nav = (page, name) => page.getByRole("navigation", { name: "Main navigation" }).getByRole("button", { name });
async function dismissAlerts(page) {
  // Notices shift up as each closes: always dismiss the first one.
  const dismiss = page.locator(".system-alert").getByRole("button", { name: "Dismiss" });
  while (await dismiss.count()) await dismiss.first().click();
}
// Everything launched is closed on failure, so the script never hangs.
const opened = [];

/* -------------------------------- seed -------------------------------- */
async function seed(profile) {
  const files = path.join(root, "sample-files");
  fs.mkdirSync(files, { recursive: true });
  const store = new Store(path.join(profile, "workspace"));
  store.setup({ name: "Ana Reyes", email: DCO, password: PW });
  const users = [
    ["Carlo Mendoza", "carlo.mendoza@bisu.example", "admin", "CCIS"],
    ["Liza Gomez", "liza.gomez@bisu.example", "staff", "CCIS"],
    ["Mark Villanueva", "mark.villanueva@bisu.example", "admin", "HRM"],
    ["Rina Bautista", "rina.bautista@bisu.example", "staff", "HRM"],
    ["Paolo Santos", "paolo.santos@bisu.example", "admin", "FIN"],
  ];
  for (const [name, email, role, office_id] of users) store.saveUser({ name, email, password: PW, role, office_id });
  const blank = path.join(files, "Leave application form.docx");
  fs.copyFileSync(path.join(appPath, "tests/fixtures/preview.docx"), blank);
  store.saveTemplate({ name: "Leave application", campus_wide: true, form_code: "F-ADF-HRM-015", keywords: "leave, vacation, sick", retention_years: 7 }, blank);
  store.saveTemplate({ name: "Faculty workload form", office_id: "CCIS", form_code: "F-AQA-CCIS-003", keywords: "workload, teaching load", retention_years: 5 }, blank);
  store.saveTemplate({ name: "Travel order request", office_id: "HRM", form_code: "F-ADF-HRM-021", keywords: "travel, official business", retention_years: 5 }, blank);
  const docs = [
    ["Mental Health Awareness Week plan", "HRM", "Human Resource Management", 3],
    ["Faculty development program 2026", "CCIS", "College of Computing and Information Sciences", 2],
    ["Family Day activity proposal", "HRM", "Human Resource Management", 1],
    ["Second semester class schedule", "CCIS", "College of Computing and Information Sciences", 2],
    ["Procurement plan for laboratory equipment", "PRO", "Procurement", 1],
    ["Quarterly financial report Q3", "FIN", "Finance Management", 2],
    ["Research colloquium invitation", "RES", "Research", 1],
    ["Student orientation program", "SDS", "Students Development Services", 1],
    ["Extension project terminal report", "EXT", "Extension", 2],
    ["Disaster preparedness drill memo", "DRM", "Disaster Risk Reduction and Management", 1],
  ];
  const ids = {};
  for (const [title, office, officeName, pages] of docs) {
    const file = await samplePdf(path.join(files, `${title}.pdf`), title, officeName, pages);
    ids[title] = store.createDocument({ title, office_id: office, description: `Sample ${officeName} record for the user guide.` }, file);
  }
  for (const t of ["Faculty development program 2026", "Quarterly financial report Q3", "Research colloquium invitation", "Procurement plan for laboratory equipment"])
    store.setStatus({ id: ids[t], status: "approved" });
  store.requestRevision({
    id: ids["Student orientation program"],
    items: [
      { text: "Add the venue and time for each session.", page: 1, x: 0.08, y: 0.2, w: 0.6, h: 0.06 },
      { text: "Attach the list of facilitators.", location: "Annex" },
    ],
  });
  store.route({ id: ids["Family Day activity proposal"], office_id: "CCIS" });
  // Archived: one long ago (clean-up prompt), one recently.
  const oldMemo = await samplePdf(path.join(files, "Old office memo 2019.pdf"), "Old office memo 2019", "Human Resource Management");
  ids.old = store.createDocument({ title: "Old office memo 2019", office_id: "HRM" }, oldMemo);
  store.setStatus({ id: ids.old, status: "archived" });
  store.run("UPDATE documents SET archived_at=? WHERE id=?", new Date(Date.now() - 6 * 365.25 * 86400000).toISOString(), ids.old);
  store.setStatus({ id: ids["Disaster preparedness drill memo"], status: "archived" });
  // Staff filing.
  store.logout();
  store.login({ email: "liza.gomez@bisu.example", password: PW });
  const scan = await samplePdf(path.join(files, "Laboratory inventory checklist.pdf"), "Laboratory inventory checklist", "College of Computing and Information Sciences");
  store.createDocument({ title: "Laboratory inventory checklist", office_id: "CCIS" }, scan);
  // Requests.
  store.logout();
  store.login({ email: "carlo.mendoza@bisu.example", password: PW });
  store.createRequest({ title: "Updated faculty leave records", description: "Please send the updated leave records of CCIS faculty for the first semester.", target_office_id: "HRM" });
  store.logout();
  store.login({ email: DCO, password: PW });
  store.createRequest({ title: "Quarterly financial report", description: "Submit the Q3 financial report for the campus records.", target_office_id: "FIN" });
  store.logout();
  store.register({ name: "Joy Dela Cruz", email: "joy.delacruz@bisu.example", office_id: "GDC", password: PW });
  store.close();
  return { files };
}

/* ------------------------------- capture ------------------------------- */
(async () => {
  const emptyProfile = path.join(root, "empty");
  const seeded = path.join(root, "seeded");
  const { files } = await seed(seeded);
  console.log(`seeded workspace in ${root} (${executablePath ? "packaged app" : "development app"})`);

  // 1) First-run setup on an empty workspace.
  {
    const { app, page } = await launch(emptyProfile);
    await page.getByRole("button", { name: "Create workspace" }).waitFor();
    await page.getByLabel("Full name", { exact: true }).fill("Ana Reyes");
    await page.getByLabel("Email address", { exact: true }).fill(DCO);
    await page.getByLabel("Password", { exact: true }).fill(PW);
    await page.getByLabel("Confirm password", { exact: true }).fill(PW);
    await shot(page, "01-setup", [
      m(page.getByLabel("Full name", { exact: true }), "Your full name"),
      m(page.getByLabel("Email address", { exact: true }), "Your email"),
      m(page.getByLabel("Password", { exact: true }), "Password (10+ characters)"),
      m(page.getByLabel("Confirm password", { exact: true }), "Type it again"),
      m(page.getByRole("button", { name: "Create workspace" }), "Click to create"),
    ]);
    await app.close();
  }

  // 2) Main server with sample data, as the DCO.
  const { app, page } = await launch(seeded);
  await page.getByRole("button", { name: "Sign in", exact: true }).waitFor();
  await page.getByLabel("Email address", { exact: true }).fill(DCO);
  await page.getByLabel("Password", { exact: true }).fill(PW);
  await page.getByRole("button", { name: "Show password" }).click();
  await shot(page, "02-sign-in", [
    m(page.getByLabel("Email address", { exact: true }), "Email address"),
    m(page.getByLabel("Password", { exact: true }), "Password"),
    m(page.getByRole("button", { name: "Hide password" }), "Show / hide password"),
    m(page.getByLabel(/Remember this account/), "Remember on this device"),
    m(page.getByRole("button", { name: "Sign in", exact: true }), "Sign in"),
  ]);
  await page.getByRole("button", { name: "Hide password" }).click();
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
  await signOut(page);
  await shot(page, "03-saved-accounts", [
    m(page.getByRole("button", { name: /Use saved account Ana Reyes/ }), "Tap a saved account to fill in"),
    m(page.getByRole("button", { name: `Remove ${DCO} from saved accounts` }), "Remove from this device"),
  ]);
  await page.getByRole("button", { name: /Use saved account Ana Reyes/ }).click();
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();

  await shot(page, "04-alerts", [
    m(page.locator(".system-alert").first(), "System-wide notice"),
    m(page.locator(".system-alert").first().getByRole("button").first(), "Open the related page"),
  ]);
  await dismissAlerts(page);
  await shot(page, "05-overview", [
    m(page.locator(".sidebar nav"), "Main menu"),
    m(page.locator(".global-search"), "Search all documents"),
    m(page.getByRole("button", { name: "File document", exact: true }).first(), "File a new document"),
    m(page.locator(".stats-grid"), "Summary - click a card"),
    m(page.getByRole("button", { name: /Account menu/ }), "Your account / sign out"),
  ]);
  await page.getByRole("button", { name: /Account menu/ }).click();
  await shot(page, "06-account-menu", [
    m(page.getByRole("menuitem", { name: "Account settings" }), "Account settings"),
    m(page.getByRole("menuitem", { name: "Sign out" }), "Sign out"),
  ]);
  await page.keyboard.press("Escape");
  await page.getByRole("button", { name: /Account menu/ }).click();

  // Office web portal.
  await nav(page, "Office web portal").click();
  await page.getByText("Running", { exact: true }).waitFor();
  await shot(page, "07-portal", [
    m(nav(page, "Office web portal"), "Office web portal"),
    m(page.locator(".portal-address").first(), "Address for office PCs"),
    m(page.locator(".portal-address").first().getByRole("button").first(), "Copy or open it"),
    m(page.getByRole("button", { name: /Allow office connections/ }), "Allow through firewall"),
  ]);

  // User management.
  await nav(page, "User management").click();
  const pendingRow = page.getByRole("row").filter({ hasText: "joy.delacruz@bisu.example" });
  await shot(page, "08-users", [
    m(page.getByRole("button", { name: "Add user", exact: true }), "Add a user"),
    m(pendingRow.getByRole("button", { name: "Approve" }), "Approve a registration"),
    m(page.getByRole("row").filter({ hasText: "carlo.mendoza" }).getByRole("button", { name: "Edit" }), "Edit or disable"),
  ]);
  await page.getByRole("button", { name: "Add user", exact: true }).click();
  let dialog = page.getByRole("dialog");
  await dialog.getByLabel("Full name", { exact: true }).fill("Grace Lim");
  await dialog.getByLabel("Email address", { exact: true }).fill("grace.lim@bisu.example");
  const role = dialog.getByRole("combobox", { name: "Access role" });
  await role.click();
  await page.getByRole("option", { name: /Office administrator/ }).click();
  const assigned = dialog.getByRole("combobox", { name: "Assigned office" });
  await assigned.click();
  await assigned.fill("gender");
  await shot(page, "09-add-user", [
    m(dialog.getByLabel("Full name", { exact: true }), "Name"),
    m(dialog.getByLabel("Email address", { exact: true }), "Email (used to sign in)"),
    m(role, "Access role"),
    m(assigned, "Type to search the office"),
    m(page.locator(".search-select-popup"), "Pick from the results"),
  ]);
  await page.getByRole("option", { name: /GAD/ }).click();
  await dialog.getByLabel("Initial password").fill(PW);
  await shot(page, "10-add-user-save", [
    m(dialog.getByLabel("Initial password"), "Initial password"),
    m(dialog.getByRole("button", { name: "Save changes" }), "Save"),
  ]);
  await dialog.getByRole("button", { name: "Save changes" }).click();
  await dialog.waitFor({ state: "hidden" });

  // Filing a document.
  await nav(page, /All documents/).click();
  await page.getByRole("button", { name: "File document", exact: true }).first().click();
  dialog = page.getByRole("dialog");
  const newFile = await samplePdf(path.join(files, "Campus sports fest guidelines.pdf"), "Campus sports fest guidelines", "Students Development Services", 2);
  await app.evaluate(({ dialog: d }, f) => {
    d.showOpenDialog = async () => ({ canceled: false, filePaths: [f] });
  }, newFile);
  await shot(page, "11-file-dialog", [
    m(dialog.getByRole("button", { name: "Choose a document file" }), "Choose the file"),
    m(dialog.getByLabel("Document title", { exact: true }), "Title (filled from the file name)"),
    m(dialog.getByRole("combobox", { name: "Filing office" }), "Office that owns it"),
  ]);
  await dialog.getByRole("button", { name: "Choose a document file" }).click();
  await dialog.getByText("Campus sports fest guidelines.pdf").waitFor();
  const filing = dialog.getByRole("combobox", { name: "Filing office" });
  await filing.click();
  await filing.fill("SDS");
  await page.getByRole("option", { name: /SDS/ }).click();
  await dialog.getByLabel(/Description/).fill("Guidelines for the intramurals, venues and event schedule.");
  await dialog.getByRole("dialog").count();
  await dialog.locator(".modal-body").evaluate((el) => el.scrollTo({ top: el.scrollHeight }));
  await shot(page, "12-file-dialog-filled", [
    m(dialog.getByRole("combobox", { name: "Form template (optional)" }), "Optional form template"),
    m(dialog.getByLabel(/Description/), "Keywords for searching"),
    m(dialog.getByLabel(/Retention review date/), "Leave empty for the default"),
    m(dialog.getByRole("button", { name: "File document", exact: true }), "File it"),
  ]);
  await dialog.getByRole("button", { name: "File document", exact: true }).click();
  await dialog.waitFor({ state: "hidden" });
  await page.getByRole("button", { name: "Close document details" }).click().catch(() => {});

  // Document list.
  await page.waitForTimeout(500);
  await shot(page, "13-documents", [
    m(page.locator(".list-tabs"), "Filter by status"),
    m(page.getByLabel("Filter documents"), "Search title, number, keywords"),
    m(page.getByRole("combobox", { name: "Filter by office" }), "Filter by office"),
    m(page.getByRole("button", { name: "Export register" }), "Export list (CSV)"),
    m(page.locator(".document-link").first(), "Open a document"),
  ]);
  await page.locator(".pager").scrollIntoViewIfNeeded();
  await shot(page, "14-pager", [
    m(page.locator(".pager-summary"), "What you are seeing"),
    m(page.getByRole("group", { name: "Rows per page" }), "Rows per page"),
  ]);
  await page.locator(".content").evaluate(() => window.scrollTo({ top: 0 }));

  // Details drawer.
  await page.getByRole("button", { name: /^View Mental Health Awareness Week plan$/ }).click();
  const drawer = page.getByRole("complementary", { name: "Document details" });
  await drawer.waitFor();
  await shot(page, "15-details", [
    m(drawer.getByRole("button", { name: "Preview document" }), "Preview"),
    m(drawer.getByRole("button", { name: "Save copy" }), "Download a copy"),
    m(drawer.getByRole("button", { name: "Edit details" }), "Edit details"),
    m(drawer.getByRole("button", { name: "Add revision" }), "Upload a new version"),
    m(drawer.getByRole("button", { name: "Send to office" }), "Share with an office"),
    m(drawer.getByRole("button", { name: "Approve" }), "Approve"),
  ]);
  await drawer.locator(".drawer-controls").scrollIntoViewIfNeeded();
  await drawer.locator(".revision-section").first().scrollIntoViewIfNeeded();
  await shot(page, "16-details-review", [
    m(drawer.getByRole("button", { name: "Needs revision" }), "Return for revision"),
    m(drawer.getByRole("button", { name: "Archive" }), "Archive"),
    m(drawer.locator(".revision-section").first(), "Every version is kept"),
  ]);
  await drawer.evaluate((el) => el.scrollTo({ top: 0 }));
  await drawer.getByRole("button", { name: "Preview document" }).click();
  dialog = page.getByRole("dialog");
  await dialog.locator(".pdf-pager span").filter({ hasText: "Page 1 of 3" }).waitFor();
  await page.waitForTimeout(1500);
  await shot(page, "17-preview", [
    m(dialog.getByLabel("Go to page"), "Type a page number"),
    m(dialog.locator(".pdf-zoom"), "Zoom"),
    m(dialog.getByRole("button", { name: "Find" }), "Find text (Ctrl+F)"),
    m(dialog.getByLabel("PDF pages"), "Scroll through all pages"),
    m(dialog.getByRole("button", { name: "Save copy" }), "Download"),
  ]);
  await dialog.getByRole("button", { name: "Find" }).click();
  await dialog.getByLabel("Find in document").fill("Budget");
  await dialog.locator(".textLayer .highlight").first().waitFor();
  await page.waitForTimeout(800);
  await shot(page, "18-preview-find", [
    m(dialog.getByLabel("Find in document"), "Type what to find"),
    m(dialog.locator(".pdf-find-status"), "Matches found"),
    m(dialog.getByRole("button", { name: "Next match" }), "Next match"),
    m(dialog.locator(".textLayer .highlight").first(), "Highlighted match"),
  ]);
  await dialog.getByRole("button", { name: "Close", exact: true }).click();

  // Add revision + route.
  await drawer.getByRole("button", { name: "Add revision" }).click();
  dialog = page.getByRole("dialog");
  await dialog.getByLabel("What changed?").fill("Updated the schedule and venue.");
  await shot(page, "19-revision", [
    m(dialog.getByRole("button", { name: "Choose a document file" }), "Choose the new file"),
    m(dialog.getByLabel("What changed?"), "Describe the change"),
    m(dialog.getByRole("button", { name: "Save changes" }), "Save"),
  ]);
  await dialog.getByRole("button", { name: "Cancel" }).click();
  await drawer.getByRole("button", { name: "Send to office" }).click();
  dialog = page.getByRole("dialog");
  const receiving = dialog.getByRole("combobox", { name: "Receiving office" });
  await receiving.click();
  await receiving.fill("CCIS");
  await shot(page, "20-route", [
    m(receiving, "Search the receiving office"),
    m(page.locator(".search-select-popup"), "Pick it"),
    m(dialog.getByRole("button", { name: "Save changes" }), "Send"),
  ]);
  await page.keyboard.press("Escape");
  await dialog.getByRole("button", { name: "Cancel" }).click();
  await page.getByRole("button", { name: "Close document details" }).click();

  // Requests.
  await nav(page, /Document requests/).click();
  await shot(page, "21-requests", [
    m(page.getByRole("button", { name: "New request" }), "Request a document"),
    m(page.locator(".request-row").first(), "Each request and its status"),
  ]);

  // Templates.
  await nav(page, "Form templates").click();
  const leave = page.locator(".template-table tbody tr").filter({ hasText: "Leave application" });
  await shot(page, "22-templates", [
    m(page.getByRole("button", { name: "Add template" }), "Add a form (DCO)"),
    m(leave.locator(".office-tag"), "All offices = campus-wide"),
    m(leave.getByRole("button", { name: "Use template" }), "File a filled-in copy"),
    m(leave.getByRole("button", { name: /^Preview / }), "View the blank form"),
  ]);
  await page.getByRole("button", { name: "Add template" }).click();
  dialog = page.getByRole("dialog");
  await dialog.getByLabel("Template name", { exact: true }).fill("Request for overtime");
  const avail = dialog.getByRole("combobox", { name: "Available to" });
  await avail.click();
  await shot(page, "23-add-template", [
    m(dialog.getByLabel("Template name", { exact: true }), "Form name"),
    m(avail, "Who can use it"),
    m(page.getByRole("option", { name: /All offices \(campus-wide\)/ }), "Every office"),
    m(page.getByRole("option").nth(1), "...or one office"),
  ]);
  await page.keyboard.press("Escape");
  await dialog.getByRole("button", { name: "Cancel" }).click();

  // Retention, offices, activity.
  await nav(page, "Retention & archive").click();
  await shot(page, "24-retention", [
    m(nav(page, "Retention & archive"), "Retention & archive"),
    m(page.locator(".list-tabs"), "Archived or due soon"),
    m(page.locator(".info-strip").first(), "Nothing is deleted automatically"),
  ]);
  await nav(page, "Offices").click();
  await shot(page, "25-offices", [
    m(page.getByLabel("Search offices"), "Find an office"),
    m(page.locator(".office-card").first().getByRole("button").first(), "Edit name or retention"),
    m(page.getByRole("button", { name: "Add office" }), "Add an office"),
  ]);
  await nav(page, "Activity log").click();
  await shot(page, "26-activity", [m(page.locator(".audit-row").first(), "Who did what, and when")]);

  // Settings.
  await nav(page, "Settings & backup").click();
  // Taller window for this one shot so the account, storage and backup
  // cards fit together.
  const resize = (h) =>
    app.evaluate(({ BrowserWindow }, height) => BrowserWindow.getAllWindows()[0].setContentSize(1440, height), h);
  await resize(1120);
  await shot(page, "27-settings", [
    m(page.getByRole("button", { name: "Change password" }), "Change your password"),
    m(page.locator(".storage-card .storage-bar"), "Drive usage"),
    m(page.getByRole("button", { name: "Create backup" }), "Back up now"),
  ]);
  await resize(900);
  const backups = path.join(root, "Backups on external drive");
  fs.mkdirSync(backups, { recursive: true });
  await app.evaluate(({ dialog: d }, f) => {
    d.showOpenDialog = async () => ({ canceled: false, filePaths: [f] });
  }, backups);
  const schedule = page.locator(".schedule-card");
  await schedule.getByRole("button", { name: "Choose folder" }).click();
  await schedule.locator("code").filter({ hasText: "Backups on external drive" }).waitFor();
  await schedule.getByLabel("Back up automatically").check();
  await schedule.scrollIntoViewIfNeeded();
  await shot(page, "28-schedule", [
    m(schedule.getByRole("button", { name: "Change folder" }), "Choose where to save"),
    m(schedule.getByLabel("Back up automatically"), "Turn on"),
    m(schedule.getByRole("combobox", { name: "How often" }), "Daily or weekly"),
    m(schedule.getByLabel("Time", { exact: true }), "Time"),
    m(schedule.getByLabel("Keep the latest"), "How many to keep"),
    m(schedule.getByRole("button", { name: "Save schedule" }), "Save"),
  ]);
  await schedule.getByRole("button", { name: "Save schedule" }).click();
  await page.getByText("Backup schedule saved.").waitFor();
  const cleanup = page.locator(".cleanup-card");
  await cleanup.scrollIntoViewIfNeeded();
  await shot(page, "29-cleanup", [
    m(cleanup.getByLabel(/Offer deletion after/), "How long to keep archives"),
    m(cleanup.getByRole("combobox", { name: "Unit" }), "Months or years"),
    m(cleanup.locator(".cleanup-status"), "Documents past that period"),
    m(cleanup.getByRole("button", { name: "Review for permanent deletion" }), "Review them"),
  ]);
  await cleanup.getByRole("button", { name: "Review for permanent deletion" }).click();
  dialog = page.getByRole("dialog");
  await dialog.getByText("Old office memo 2019").waitFor();
  await dialog.getByLabel("Type DELETE to confirm").fill("DELETE");
  await shot(page, "30-purge", [
    m(dialog.locator(".purge-list"), "Tick the documents to delete"),
    m(dialog.getByLabel("Type DELETE to confirm"), "Type DELETE"),
    m(dialog.getByRole("button", { name: /Permanently delete/ }), "Delete permanently"),
  ]);
  await dialog.getByRole("button", { name: "Cancel" }).click();

  // Portal address for browsers.
  let status;
  for (let i = 0; i < 40 && !status?.value?.running; i++) {
    status = await page.evaluate(() => window.dms.serverStatus());
    await new Promise((r) => setTimeout(r, 250));
  }
  const base = `http://127.0.0.1:${status.value.port}`;
  const browser = await chromium.launch({ channel: "msedge", headless: true });
  opened.push(browser);

  // Office portal in a browser: registration and an office administrator.
  const office = await browser.newPage({ viewport: { width: 1440, height: 900 } });
  office.setDefaultTimeout(20000);
  await office.goto(base);
  await office.getByRole("button", { name: "Sign in", exact: true }).waitFor();
  await shot(office, "31-portal-sign-in", [
    m(office.getByLabel("Email address", { exact: true }), "Your office account"),
    m(office.getByRole("button", { name: "Create an office account" }), "No account yet? Register"),
  ]);
  await office.getByRole("button", { name: "Create an office account" }).click();
  const reg = office.getByRole("dialog");
  await reg.getByLabel("Full name", { exact: true }).fill("Noel Ramos");
  await reg.getByLabel("Email address", { exact: true }).fill("noel.ramos@bisu.example");
  const regOffice = reg.getByRole("combobox", { name: "Office" });
  await regOffice.click();
  await regOffice.fill("registration");
  await office.getByRole("option", { name: /REG/ }).click();
  await shot(office, "32-register", [
    m(reg.getByLabel("Full name", { exact: true }), "Your name"),
    m(regOffice, "Your office"),
    m(reg.getByRole("button", { name: "Submit registration" }), "Submit - the DCO approves it"),
  ]);
  await reg.getByRole("button", { name: "Back to sign in" }).click();
  await signIn(office, "carlo.mendoza@bisu.example");
  await dismissAlerts(office);
  await office.getByRole("navigation", { name: "Main navigation" }).getByRole("button", { name: "Office staff" }).click();
  await shot(office, "33-office-staff", [
    m(office.getByRole("navigation", { name: "Main navigation" }).getByRole("button", { name: "Office staff" }), "Office staff"),
    m(office.getByRole("button", { name: "Add staff member" }).first(), "Add a staff member"),
    m(office.getByRole("row").filter({ hasText: "liza.gomez" }).locator(".badge"), "Active right away"),
  ]);
  await office.getByRole("button", { name: "Add staff member" }).first().click();
  const staffDlg = office.getByRole("dialog");
  await staffDlg.getByLabel("Full name", { exact: true }).fill("Ben Torres");
  await staffDlg.getByLabel("Email address", { exact: true }).fill("ben.torres@bisu.example");
  await shot(office, "34-add-staff", [
    m(staffDlg.getByLabel("Assigned office"), "Always your office"),
    m(staffDlg.getByLabel("Initial password"), "Initial password"),
    m(staffDlg.getByRole("button", { name: "Save changes" }), "Save"),
  ]);
  await staffDlg.getByRole("button", { name: "Cancel" }).click();
  await office.getByRole("navigation", { name: "Main navigation" }).getByRole("button", { name: /Received documents/ }).click();
  await shot(office, "35-received", [m(office.getByRole("button", { name: /^View Family Day activity proposal$/ }), "Sent to your office by HRM")]);
  await office.getByRole("navigation", { name: "Main navigation" }).getByRole("button", { name: /Document requests/ }).click();
  await office.getByRole("button", { name: "New request" }).click();
  const reqDlg = office.getByRole("dialog");
  await reqDlg.getByLabel("Request title", { exact: true }).fill("Signed travel orders, September");
  const from = reqDlg.getByRole("combobox", { name: "Request from" });
  await from.click();
  await from.fill("HRM");
  await office.getByRole("option", { name: /HRM/ }).click();
  await reqDlg.getByLabel("What do you need?").fill("Please share the signed travel orders of CCIS faculty for September.");
  await shot(office, "36-new-request", [
    m(reqDlg.getByLabel("Request title", { exact: true }), "What you need"),
    m(from, "Office to ask"),
    m(reqDlg.getByLabel("What do you need?"), "Details"),
    m(reqDlg.getByRole("button", { name: "Create request" }), "Send the request"),
  ]);
  await reqDlg.getByRole("button", { name: "Cancel" }).click();

  // HRM administrator fulfills the CCIS request.
  const hr = await browser.newPage({ viewport: { width: 1440, height: 900 } });
  hr.setDefaultTimeout(20000);
  await hr.goto(base);
  await signIn(hr, "mark.villanueva@bisu.example");
  await dismissAlerts(hr);
  await hr.getByRole("navigation", { name: "Main navigation" }).getByRole("button", { name: /Document requests/ }).click();
  await hr.getByRole("button", { name: "Fulfill request" }).first().click();
  const ful = hr.getByRole("dialog");
  const deliver = ful.getByRole("combobox", { name: "Document to deliver" });
  await deliver.click();
  await shot(hr, "37-fulfill", [
    m(deliver, "Search your documents"),
    m(hr.locator(".search-select-popup"), "Pick the one to send"),
    m(ful.getByRole("button", { name: "Save changes" }), "Deliver"),
  ]);
  await hr.keyboard.press("Escape");
  await ful.getByRole("button", { name: "Cancel" }).click();

  // Staff on a phone.
  const phone = await browser.newPage({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, deviceScaleFactor: 2 });
  phone.setDefaultTimeout(20000);
  await phone.goto(base);
  await phone.getByRole("button", { name: "Sign in", exact: true }).waitFor();
  await shot(phone, "38-phone-sign-in", [
    m(phone.getByLabel("Email address", { exact: true }), "Email"),
    m(phone.getByRole("button", { name: "Show password" }), "Show password"),
    m(phone.getByRole("button", { name: "Sign in", exact: true }), "Sign in"),
  ]);
  await signIn(phone, "liza.gomez@bisu.example");
  await dismissAlerts(phone);
  await shot(phone, "39-phone-overview", [
    m(phone.locator(".sidebar nav"), "Swipe the menu"),
    m(phone.getByRole("button", { name: /Account menu/ }), "Account / sign out"),
    m(phone.getByRole("button", { name: "File document", exact: true }).first(), "File or scan"),
  ]);
  await phone.getByRole("button", { name: "File document", exact: true }).first().click();
  await phone.getByRole("button", { name: "Scan pages with phone" }).click();
  const photos = [];
  for (const n of [1, 2]) {
    const data = await phone.evaluate((n) => {
      const c = document.createElement("canvas");
      c.width = 900;
      c.height = 1200;
      const x = c.getContext("2d");
      x.fillStyle = "#e8e2d6";
      x.fillRect(0, 0, 900, 1200);
      x.fillStyle = "#fff";
      x.fillRect(70, 60, 760, 1080);
      x.fillStyle = "#340167";
      x.fillRect(70, 60, 760, 70);
      x.fillStyle = "#222";
      x.font = "bold 40px Arial";
      x.fillText(`Inventory checklist - page ${n}`, 110, 220);
      x.font = "28px Arial";
      for (let i = 0; i < 18; i++) x.fillText(`Item ${i + 1 + (n - 1) * 18}  ...............  OK`, 110, 300 + i * 44);
      return c.toDataURL("image/jpeg", 0.9).split(",")[1];
    }, n);
    photos.push({ name: `page${n}.jpg`, mimeType: "image/jpeg", buffer: Buffer.from(data, "base64") });
  }
  await phone.getByLabel("Choose document photos").setInputFiles(photos);
  await phone.getByRole("button", { name: "Review page 2", exact: true }).waitFor();
  await phone.locator(".scan-composer").scrollIntoViewIfNeeded();
  await shot(phone, "40-phone-scan", [
    m(phone.getByRole("button", { name: /Take photo/ }), "Take a photo of each page"),
    m(phone.getByRole("button", { name: /Add photos/ }), "...or pick photos"),
    m(phone.locator(".scan-thumbnails"), "Pages in order - tap to review"),
  ]);
  await phone.getByLabel("PDF file name").fill("Laboratory inventory checklist");
  await phone.getByRole("button", { name: "Use this PDF" }).scrollIntoViewIfNeeded();
  await shot(phone, "41-phone-scan-finish", [
    m(phone.getByRole("button", { name: "Rotate", exact: true }), "Rotate / move / remove"),
    m(phone.getByLabel("PDF file name"), "Name the PDF"),
    m(phone.getByRole("button", { name: "Use this PDF" }), "Make the PDF"),
  ]);

  await browser.close();
  await app.close();

  // Storage warning example (simulated nearly full drive).
  {
    const { app: a2, page: p2 } = await launch(seeded, { DMS_TEST_DRIVE: `${500e9}:${21e9}` });
    await signIn(p2, DCO);
    await shot(p2, "42-storage-warning", [
      m(p2.locator(".system-alert").filter({ hasText: "records drive" }), "Drive almost full"),
      m(p2.locator(".system-alert").filter({ hasText: "records drive" }).getByRole("button", { name: "Storage settings" }), "Go to storage settings"),
    ]);
    await a2.close();
  }

  // Reading BISU form codes, scans, search inside documents, official list.
  {
    const forms = path.join(root, "forms");
    await require("../../tests/fixtures/make-form-fixtures.cjs").main(forms);
    const { app: a3, page: p3 } = await launch(seeded);
    await signIn(p3, DCO);
    await dismissAlerts(p3);
    const pick = (f) =>
      a3.evaluate(({ dialog: d }, file) => {
        d.showOpenDialog = async () => ({ canceled: false, filePaths: [file] });
      }, f);
    await nav(p3, /All documents/).click();
    await p3.getByRole("button", { name: "File document", exact: true }).first().click();
    let dlg = p3.getByRole("dialog");
    await pick(path.join(forms, "Faculty Load.docx"));
    await dlg.getByRole("button", { name: "Choose a document file" }).click();
    const panel = dlg.locator(".doc-reading");
    await panel.getByText("Current revision").waitFor();
    await dlg.locator(".modal-body").evaluate((el) => el.scrollTo({ top: 150 }));
    await shot(p3, "43-read-form", [
      m(panel.locator(".doc-reading-code"), "Code from the footer"),
      m(panel.locator(".doc-reading-facts"), "Revision, cluster, office"),
      m(panel.getByRole("button", { name: "Undo" }), "Undo what was filled in"),
      m(panel.getByRole("button", { name: "Add as campus-wide template" }), "Make it a template (DCO)"),
    ]);
    await panel.getByRole("button", { name: "Add as campus-wide template" }).click();
    await panel.getByText(/is not a template yet/).waitFor({ state: "hidden" });
    await dlg.getByRole("button", { name: "File document", exact: true }).click();
    await dlg.waitFor({ state: "hidden" });

    await p3.getByRole("button", { name: "File document", exact: true }).first().click();
    dlg = p3.getByRole("dialog");
    await pick(path.join(forms, "Request slip photo.jpg"));
    await dlg.getByRole("button", { name: "Choose a document file" }).click();
    await dlg.locator(".doc-reading").getByText("Scanned image · text recognition").waitFor({ timeout: 60000 });
    await dlg.locator(".modal-body").evaluate((el) => el.scrollTo({ top: 150 }));
    await shot(p3, "44-read-scan", [
      m(dlg.locator(".doc-reading-method"), "Read from a photo (OCR)"),
      m(dlg.locator(".doc-reading-code"), "Recognized form"),
      m(dlg.getByLabel("Document title", { exact: true }), "Filled-in title"),
    ]);
    await dlg.getByRole("button", { name: "File document", exact: true }).click();
    await dlg.waitFor({ state: "hidden" });
    await p3.getByRole("button", { name: "Close document details" }).click().catch(() => {});

    const search = p3.getByLabel("Filter documents");
    await search.fill("technology department");
    await p3.locator(".content-snippet mark").first().waitFor({ timeout: 30000 });
    await shot(p3, "45-search-inside", [
      m(search, "Words inside the files"),
      m(p3.locator(".content-snippet").first(), "Where the words appear"),
      m(p3.locator("tbody .form-code-tag").first(), "Form code and revision"),
    ]);
    await search.fill("");

    await nav(p3, "Form templates").click();
    await p3.getByRole("button", { name: "Official BISU forms" }).click();
    await p3.getByLabel("Search official forms").fill("faculty");
    const used = p3.locator(".official-table tbody tr").filter({ hasText: "F-AQA-INS-006" });
    await used.waitFor();
    await shot(p3, "46-official-forms", [
      m(p3.getByRole("button", { name: "Official BISU forms" }), "The official list"),
      m(p3.getByLabel("Search official forms"), "Search code or name"),
      m(p3.locator(".search-select").filter({ has: p3.locator("#official-cluster") }), "Filter by cluster"),
      m(used.getByRole("button", { name: "File this form" }), "Already a template"),
      m(p3.locator(".official-table tbody tr").filter({ hasNotText: "F-AQA-INS-006" }).first().getByRole("button", { name: "Add as template" }), "Add as template (DCO)"),
    ]);
    await a3.close();
  }

  fs.writeFileSync(path.join(out, "shots.json"), JSON.stringify(shots, null, 2));
  console.log(`done: ${shots.length} screenshots in ${out}`);
})().catch(async (e) => {
  console.error(e);
  process.exitCode = 1;
  for (const o of opened) await o.close().catch(() => {});
});
