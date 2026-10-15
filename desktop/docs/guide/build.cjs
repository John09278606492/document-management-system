// Builds the BISU DMS user guide (PDF) from guide content and the annotated
// screenshots in annotated/. Uses Microsoft Edge (via Playwright) to print
// the HTML to an A4 PDF with page numbers.
//   node docs/guide/build.cjs
const { chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const { pathToFileURL } = require("node:url");

const here = __dirname;
const appRoot = path.resolve(here, "../..");
const img = (name) => pathToFileURL(path.join(here, "annotated", `${name}.png`)).href;
const seal = pathToFileURL(path.join(appRoot, "public/app-icon.png")).href;
const campus = pathToFileURL(path.join(appRoot, "public/campus.webp")).href;
const version = require(path.join(appRoot, "package.json")).version;
const out = path.join(appRoot, "docs", "BISU-DMS-User-Guide.pdf");

/* ------------------------------- helpers ------------------------------- */
const esc = (s) => String(s).replace(/&/g, "&amp;").replace(/</g, "&lt;");
// Steps can reference the numbered labels on the screenshot with [n].
const md = (s) =>
  esc(s)
    .replace(/\[(\d+)\]/g, '<span class="n">$1</span>')
    .replace(/\*\*(.+?)\*\*/g, "<strong>$1</strong>")
    .replace(/`(.+?)`/g, "<code>$1</code>");
const figure = (name, caption, { phone = false } = {}) =>
  `<figure class="${phone ? "phone" : ""}"><img src="${img(name)}" alt="${esc(caption)}"/><figcaption>${md(caption)}</figcaption></figure>`;
const steps = (list) => `<ol class="steps">${list.map((s) => `<li>${md(s)}</li>`).join("")}</ol>`;
const note = (text, kind = "tip") =>
  `<div class="note ${kind}"><strong>${{ tip: "Tip", warn: "Important", info: "Note" }[kind]}:</strong> ${md(text)}</div>`;
const p = (text) => `<p>${md(text)}</p>`;
const who = (roles) => `<div class="who">For: ${roles.map((r) => `<span>${r}</span>`).join("")}</div>`;
const phonePair = (a, capA, b, capB) =>
  `<div class="phone-row">${figure(a, capA, { phone: true })}${figure(b, capB, { phone: true })}</div>`;

/* ------------------------------- content ------------------------------- */
const sections = [];
const section = (id, title, body, { breakBefore = true } = {}) => sections.push({ id, title, body, breakBefore });

section(
  "about",
  "About the system",
  [
    p("The **BISU Document Management System (DMS)** keeps campus records organized, traceable and easy to find. Every document gets a control number, belongs to an office, keeps every revision, and has a full history of who did what."),
    `<h3>How it is set up</h3>`,
    `<div class="two-col"><div class="card"><h4>Main server (desktop app)</h4>${p("Installed on one computer, usually in the Document Control Office. It holds the database and all document files, makes backups, and hosts the office web portal.")}</div><div class="card"><h4>Office web portal (any browser)</h4>${p("Other offices open the portal address in Chrome or Edge on any PC or phone connected to the campus network. Nothing needs to be installed on those devices.")}</div></div>`,
    `<h3>Who can do what</h3>`,
    `<table class="roles"><thead><tr><th>Task</th><th>Document Control Officer (DCO)</th><th>Office administrator</th><th>Staff</th></tr></thead><tbody>
      <tr><td>File documents and add revisions</td><td>Any office</td><td>Own office</td><td>Own office</td></tr>
      <tr><td>Approve, return for revision, archive</td><td>Yes</td><td>Own office</td><td>-</td></tr>
      <tr><td>Send documents to other offices</td><td>Yes</td><td>Yes</td><td>-</td></tr>
      <tr><td>Request and deliver documents</td><td>Yes</td><td>Yes</td><td>-</td></tr>
      <tr><td>Add staff accounts</td><td>Any office</td><td>Own office (active right away)</td><td>-</td></tr>
      <tr><td>Approve office registrations, manage all users</td><td>Yes</td><td>-</td><td>-</td></tr>
      <tr><td>Create form templates, manage offices</td><td>Yes</td><td>-</td><td>-</td></tr>
      <tr><td>Backups, storage, archive clean-up</td><td>Yes</td><td>-</td><td>-</td></tr>
    </tbody></table>`,
    note("Each chapter starts with a **For:** line showing which accounts use it. Numbers like [1] [2] [3] in the steps match the numbered labels on the screenshots.", "info"),
  ].join(""),
  { breakBefore: false },
);

section(
  "install",
  "1. Installing the main server",
  [
    who(["IT / DCO"]),
    p("Install the desktop app on the computer that will be the **main server**. It should stay on during office hours and be connected to the campus network (a fixed IP address from IT is ideal, so the portal address never changes)."),
    steps([
      "Copy **BISU-DMS-Setup-" + version + ".exe** to the main-server PC and double-click it.",
      "If Windows shows **Windows protected your PC**, click **More info**, then **Run anyway**. (The installer is not code-signed yet.)",
      "Approve the **administrator** prompt. The installer needs it to install for all users and to allow the office portal through Windows Firewall.",
      "Choose the install folder (the default *Program Files\\BISU Document Management* is fine) and click **Install**.",
      "Leave **Run BISU Document Management** ticked and click **Finish**. Shortcuts are added to the desktop and Start menu.",
    ]),
    note("The installer adds a firewall rule (**BISU DMS Office Portal**, TCP port 4377, local network only). Office PCs can connect right after installation.", "info"),
    note("Records are stored in `%APPDATA%\\BISU Document Management`, not in the install folder. Uninstalling the app **never deletes records**, and installing a newer version keeps all data.", "warn"),
  ].join(""),
);

section(
  "setup",
  "2. First-time setup",
  [
    who(["DCO"]),
    p("The first time the app opens on a new computer, it asks you to create the **Document Control Officer** account. This account manages everything: offices, users, templates and backups."),
    figure("01-setup", "The setup screen appears only once, on a new main server."),
    steps([
      "Enter your **full name** [1] and **email address** [2]. The email is what you type to sign in.",
      "Choose a **password** of at least 10 characters [3] and type it again [4]. Use the eye button to check what you typed.",
      "Click **Create workspace** [5]. You are signed in and taken to the workspace overview.",
    ]),
    note("There are no default passwords or sample records. A new installation always starts empty.", "info"),
  ].join(""),
);

section(
  "signin",
  "3. Signing in and out",
  [
    who(["Everyone"]),
    figure("02-sign-in", "Signing in on the main server. The office portal looks the same."),
    steps([
      "Type your **email address** [1] and **password** [2].",
      "Click the **eye** [3] to show or hide the password and check it for typing mistakes. A *Caps Lock is on* warning appears if Caps Lock is on.",
      "Keep **Remember this account on this device** [4] ticked on your own computer; untick it on shared computers.",
      "Click **Sign in** [5].",
    ]),
    figure("03-saved-accounts", "Saved accounts make signing in one tap."),
    steps([
      "Next time, tap your **saved account** [1]. On the main server the password is filled in too (it is encrypted for your Windows account). In a browser, the email is filled in and your browser can fill the password.",
      "The **x** [2] removes an account from this device.",
    ]),
    `<h3>Signing out</h3>`,
    figure("06-account-menu", "The account menu on your initials, top right."),
    steps([
      "Click your **initials** in the top-right corner to open the account menu.",
      "Choose **Account settings** [1] to change your password, or **Sign out** [2] and confirm.",
    ]),
  ].join(""),
);

section(
  "tour",
  "4. A quick tour of the workspace",
  [
    who(["Everyone"]),
    figure("05-overview", "The workspace overview."),
    steps([
      "The **main menu** [1] on the left opens each part of the system. Numbers show how many items need attention.",
      "**Search** [2] finds documents by title, control number or keyword from any page (shortcut: **Ctrl+K**).",
      "**File document** [3] adds a new document.",
      "The **summary cards** [4] show active documents, items awaiting review, open requests and archived records. Click a card to open that list.",
      "Your **initials** [5] open the account menu (settings and sign out).",
    ]),
    `<h3>System notices</h3>`,
    figure("04-alerts", "Notices appear at the top of every page when something needs attention."),
    p("Notices [1] tell you when, for example, archived documents are ready for review, a scheduled backup failed, or the server drive is running out of space. Click the button on the notice [2] to go to the right page, or **x** to hide it for now."),
  ].join(""),
);

section(
  "portal",
  "5. Connecting other offices (office web portal)",
  [
    who(["DCO"]),
    figure("07-portal", "The Office web portal page on the main server."),
    steps([
      "Open **Office web portal** [1] from the menu. It shows **Running** when the portal is on.",
      "Give office staff the **address** [2], for example `http://192.168.1.20:4377`. Use the buttons [3] to copy it or open it in a browser.",
      "If office PCs cannot connect, click **Allow office connections** [4] and approve the administrator prompt. (The installer normally does this already.)",
    ]),
    note("Office PCs and phones must be on the same campus network or Wi-Fi as the main server. Do not use `localhost` on another PC: that points to the PC itself.", "warn"),
    note("The portal works only while the main-server app is open. Keep the main server running during office hours.", "info"),
  ].join(""),
);

section(
  "users",
  "6. Managing user accounts",
  [
    who(["DCO"]),
    figure("08-users", "User management lists every account and pending registrations."),
    steps([
      "Click **Add user** [1] to create an account.",
      "People can also register themselves from the portal. Their account waits for you: click **Approve** [2] (or Reject).",
      "Click **Edit** [3] to change someone's role or office, reset their password, or disable the account.",
    ]),
    figure("09-add-user", "Every choice list can be searched: type, then pick a result."),
    steps([
      "Enter the person's **name** [1] and **email** [2].",
      "Choose the **access role** [3]: Staff member, Office administrator or Document Control Officer.",
      "In **Assigned office** [4], type part of the office name or code and pick it from the results [5].",
    ]),
    figure("10-add-user-save", "Set an initial password and save."),
    steps([
      "Type an **initial password** [1] (10+ characters). Share it privately with the person; they can change it in Account settings.",
      "Click **Save changes** [2].",
    ]),
    `<h3>Office administrators: adding your own staff</h3>`,
    who(["Office administrator"]),
    figure("33-office-staff", "Office administrators manage their own office's staff."),
    steps([
      "Open **Office staff** [1] from the menu.",
      "Click **Add staff member** [2]. Accounts you add are **active right away** [3]; no DCO approval is needed.",
    ]),
    figure("34-add-staff", "The office is always your own; staff cannot be given other roles here."),
    steps([
      "Enter the name and email. The **assigned office** [1] is fixed to your office.",
      "Type an **initial password** [2] and click **Save changes** [3].",
    ]),
    `<h3>Registering an office account (new users)</h3>`,
    who(["New office users"]),
    figure("31-portal-sign-in", "The office portal sign-in page in a browser."),
    figure("32-register", "Registration form. The DCO approves the account."),
    steps([
      "On the portal sign-in page, click **Create an office account** ([2] on the first picture).",
      "Enter your **name** [1], email, **office** [2] and a password, then click **Submit registration** [3].",
      "Wait for the DCO to approve the account, then sign in.",
    ]),
  ].join(""),
);

section(
  "filing",
  "7. Filing a document",
  [
    who(["Everyone"]),
    p("Filing gives a document a **control number** (for example `HRM-2026-0004`), stores the file safely on the main server, and starts it **In review**."),
    figure("11-file-dialog", "Click File document to open this form."),
    steps([
      "Click **File document** on the top right of the overview or documents page.",
      "Click **Choose a document file** [1] and pick the file (PDF, Word, Excel, PowerPoint, text, CSV or image, up to 100 MB).",
      "The **title** [2] is filled in from the file name; change it to something clear.",
      "Choose the **office** that owns it [3]. Office users always file under their own office.",
    ]),
    figure("12-file-dialog-filled", "The rest of the form."),
    steps([
      "Optionally pick a **form template** [1]. **Suggest template** fills in the office and template from the title and keywords.",
      "Add a **description or keywords** [2] so the document is easy to find later.",
      "Leave the **retention review date** [3] empty to use the office or template policy.",
      "Click **File document** [4].",
    ]),
    note("To share the document with another office after filing it, use **Send to office** (chapter 9).", "tip"),
    `<h3>Official BISU forms are recognized automatically</h3>`,
    p("When you choose a file, the main server reads it and looks for the official code printed in the **footer or header**, such as `F-AQA-INS-006 | Rev. 2 | 07/01/24`. It works with Word, Excel, PowerPoint, PDF and text files, and with **photos and scanned PDFs** (text recognition runs on the main server; nothing is sent outside)."),
    figure("43-read-form", "Read from the document: a Word form with its footer code."),
    steps([
      "The **code** [1] is checked against the official BISU forms list. **Current revision** means the copy uses the latest revision.",
      "The panel shows the **revision**, **effective date**, **cluster** and the **office that owns the form** [2]. For the DCO, the office named in the header (for example *College of Computing and Information Sciences*) becomes the filing office.",
      "The **title**, **form template** and (DCO) **filing office** are filled in for you. Check them, or click **Undo** [3] to put back what was there.",
      "If the form is not a template yet, the DCO can make it a campus-wide template with one click [4].",
    ]),
    figure("44-read-scan", "A photo of a paper form, read with text recognition."),
    steps([
      "Photos and scanned PDFs are read with **text recognition** [1]; this takes a few seconds per page.",
      "The recognized form [2] and the **title** [3] are filled in. Small reading mistakes in the code (such as O for 0) are corrected against the official list.",
    ]),
    note("A copy on an **older revision** is marked **Outdated revision** and the panel shows the current one. You can still file it (for example an old signed record); it appears under **All documents → Outdated forms**. Use the current form for new submissions.", "warn"),
    note("Handwritten or typed entries on a scanned form are **not** copied into fields: the scan itself remains the official record, and its words become searchable.", "info"),
    `<h3>Scanning paper documents with a phone</h3>`,
    who(["Staff", "Office administrator"]),
    p("On a phone, open the portal, sign in and choose **File document**, then **Scan pages with phone**."),
    phonePair("40-phone-scan", "Take or pick a photo of each page.", "41-phone-scan-finish", "Review, name and make the PDF."),
    steps([
      "Tap **Take photo** [1] for each page (or **Add photos** [2] to use photos already on the phone). Pages appear in order [3].",
      "Tap a page to review it: **Rotate**, move it earlier/later, trim edges or remove it [1 on the second picture].",
      "Type a **name** for the PDF [2] and tap **Use this PDF** [3].",
      "The scan is read like any other file: the form code and title fill in. Check the details and tap **File document**.",
    ]),
    note("Photos stay on the phone until the PDF is uploaded. If the upload fails, the scanned pages are kept so you can try again.", "info"),
  ].join(""),
);

section(
  "finding",
  "8. Finding documents",
  [
    who(["Everyone"]),
    figure("13-documents", "All documents, with search and filters."),
    steps([
      "Use the **status tabs** [1]: All records, In review, Approved, Needs revision, Archived (and **Outdated forms** when some files use an old form revision).",
      "**Search** [2] by title, control number, form code, keyword, file name, or words inside the document.",
      "**Filter by office** [3]: type to search the office list.",
      "**Export register** [4] saves the list as a spreadsheet (CSV).",
      "Click a **document title** [5] to open its details.",
    ]),
    figure("14-pager", "Long lists are split into pages."),
    p("The bottom of each list shows **which records you are seeing** [1]. Choose how many rows to show **per page** [2] and move between pages with the arrows and page numbers. Your choice is remembered on that device."),
    `<h3>Searching inside documents</h3>`,
    figure("45-search-inside", "Words found inside a file."),
    steps([
      "Type at least **3 letters** in the search box [1]. Besides titles, codes and keywords, the system searches the **text inside every file**, including scanned pages.",
      "Matching documents show **where the words appear** [2], highlighted.",
      "The **official form code and revision** read from the file are shown under the title [3]. An outdated revision is shown in amber.",
    ]),
    note("You only find documents your office can open: your own office's records and documents sent to you.", "info"),
    `<h3>Received documents</h3>`,
    figure("35-received", "Documents other offices sent to you."),
    p("**Received documents** lists documents other offices sent to your office [1]. Opening one records that your office received it."),
  ].join(""),
);

section(
  "working",
  "9. Working with a document",
  [
    who(["Everyone (some actions: administrators)"]),
    figure("15-details", "The document details panel opens on the right."),
    steps([
      "**Preview document** [1] opens the file inside the app.",
      "**Save copy** [2] downloads the file.",
      "**Edit details** [3] changes the title, description, template or retention date.",
      "**Add revision** [4] uploads a new version; earlier versions are kept.",
      "**Send to office** [5] shares the document with another office (read access, with a receipt).",
      "**Approve** [6] completes the review (administrators).",
    ]),
    figure("16-details-review", "More review actions and the revision history."),
    steps([
      "**Needs revision** [1] returns the document to the office for corrections.",
      "**Archive** [2] moves it to the archive. It can be restored at any time.",
      "The **revision history** [3] lists every version with its note; click the eye to preview an older version.",
    ]),
    `<h3>Previewing documents</h3>`,
    p("PDF, Word, Excel, PowerPoint, text, CSV and image files open inside the app, on the main server, in browsers and on phones."),
    figure("17-preview", "PDF preview: scroll through all pages."),
    steps([
      "Type a **page number** [1] and press Enter to jump to it. The counter follows as you scroll.",
      "**Zoom** [2] in or out; click the percentage to fit the page width.",
      "**Find** [3] searches the text (also **Ctrl+F**).",
      "Scroll [4] through all pages.",
      "**Save copy** [5] downloads the original file.",
    ]),
    figure("18-preview-find", "Finding text in a PDF."),
    steps([
      "Type the **word or phrase** [1]. The status [2] shows how many pages and matches were found.",
      "Use the **arrows** [3] (or Enter / Shift+Enter) to move between matches. Matches are highlighted [4].",
    ]),
    note("Text inside pictures or scanned pages cannot be searched (for example a timetable pasted as an image). Only real text can be found or copied.", "info"),
    `<h3>Adding a revision</h3>`,
    figure("19-revision", "Upload the new version and describe the change."),
    steps([
      "Click **Add revision** in the details panel.",
      "**Choose the new file** [1] and describe **what changed** [2].",
      "Click **Save changes** [3]. The document returns to **In review**.",
    ]),
    `<h3>Sending to another office</h3>`,
    who(["Office administrator", "DCO"]),
    figure("20-route", "Choose the receiving office."),
    steps([
      "Click **Send to office** in the details panel.",
      "Type the **receiving office** [1] and pick it from the list [2].",
      "Click **Save changes** [3]. The receiving office sees it under **Received documents**; your office keeps ownership.",
    ]),
  ].join(""),
);

section(
  "requests",
  "10. Requesting documents from other offices",
  [
    who(["Office administrator", "DCO"]),
    figure("21-requests", "The request register."),
    p("**Document requests** lists requests your office sent and received [2], with their status. Click **New request** [1] to ask another office for a document."),
    figure("36-new-request", "Creating a request."),
    steps([
      "Enter **what you need** [1] as the request title.",
      "Choose the **office to ask** [2] (type to search).",
      "Add **details** [3] and, optionally, a date it is needed by.",
      "Click **Create request** [4]. The other office sees it right away.",
    ]),
    `<h3>Delivering a requested document</h3>`,
    figure("37-fulfill", "The receiving office picks the document to deliver."),
    steps([
      "On the request, click **Fulfill request**.",
      "Search your office's documents [1] and pick the one to send [2].",
      "Click **Save changes** [3]. The requesting office receives the document and the request is marked **Fulfilled**.",
    ]),
  ].join(""),
);

section(
  "templates",
  "11. Form templates",
  [
    who(["Everyone (create: DCO)"]),
    p("Form templates are the **official blank forms**, managed by the DCO. Offices download a blank form, fill it in, and file the completed copy. Templates can be for **one office** or for **all offices** (campus-wide)."),
    figure("22-templates", "The form library."),
    steps([
      "The DCO adds forms with **Add template** [1].",
      "**All offices** [2] marks a campus-wide form every office can use; other forms show their office code.",
      "**Submit completed form** [3] opens the filing form with the template already chosen. Completed campus-wide forms are filed under **your** office.",
      "**Preview** [4] shows the blank form; the download button saves it.",
    ]),
    figure("23-add-template", "Creating a template (DCO)."),
    steps([
      "Enter the **form name** [1].",
      "In **Available to** [2], choose **All offices (campus-wide)** [3] or a single office [4].",
      "Enter the registered **form code**, matching **keywords** (used by Suggest template) and the **retention** period, attach the blank form file, and save.",
    ]),
    `<h3>Official BISU forms</h3>`,
    figure("46-official-forms", "The official forms list from the BISU Documents Repository."),
    steps([
      "Open the **Official BISU forms** tab [1]: the controlled forms, procedures and manuals of the BISU Documents Repository, with their current revisions.",
      "**Search** by code or name [2] and filter by **cluster** [3] or type.",
      "Forms that are already templates show **File this form** [4].",
      "The DCO turns any form into a campus-wide template with **Add as template** [5]; attach the blank form file afterwards with the edit button in the form library.",
    ]),
  ].join(""),
);

section(
  "retention",
  "12. Retention, archive and offices",
  [
    who(["DCO", "Office administrator"]),
    figure("24-retention", "Retention & archive."),
    steps([
      "Open **Retention & archive** [1].",
      "Switch between **archived** records and documents **due for retention review** within 90 days [2].",
      "Retention dates are reminders only: **nothing is deleted automatically** [3]. Open an archived document and click **Restore document** to bring it back.",
    ]),
    `<h3>Offices (DCO)</h3>`,
    figure("25-offices", "Campus offices, grouped by cluster."),
    steps([
      "**Search** [1] by office name, code or cluster.",
      "The **pencil** [2] edits an office name or its default retention period.",
      "**Add office** [3] adds a new office.",
    ]),
    `<h3>Activity log</h3>`,
    figure("26-activity", "Every filing, change, review and sign-in is recorded."),
    p("The **Activity log** shows who did what and when [1]. The DCO sees everyone's activity; other users see their own."),
  ].join(""),
);

section(
  "settings",
  "13. Settings, backups and storage",
  [
    who(["DCO"]),
    figure("27-settings", "Settings & backup."),
    steps([
      "**Change password** [1] (every user has this in Account settings).",
      "**Storage usage** [2] shows how much the document system uses compared with the whole drive, and how much is free.",
      "**Create backup** [3] saves a complete copy (accounts, records and files) to a folder you choose. Use an external drive.",
    ]),
    `<h3>Scheduled backups</h3>`,
    figure("28-schedule", "Automatic backups."),
    steps([
      "Click **Choose folder** [1] and pick where scheduled backups are saved (for example an external drive).",
      "Tick **Back up automatically** [2].",
      "Choose **how often** [3] (every day or once a week, with the day) and the **time** [4].",
      "Choose **how many to keep** [5]; older scheduled backups are removed. Manual backups are never removed.",
      "Click **Save schedule** [6]. **Back up now** makes one immediately.",
    ]),
    note("Scheduled backups run while the main-server app is open. If the computer was off at the scheduled time, the backup runs at the next start. A failed backup (for example an unplugged drive) shows a notice and is retried every hour.", "info"),
    `<h3>Restoring a backup</h3>`,
    p("**Restore a backup** replaces the workspace with a backup folder. The app checks the backup first and saves a copy of the current workspace before replacing it. Afterwards, sign in with an account from the backup. This is also how records are moved to a new main-server computer."),
    `<h3>Storage warnings</h3>`,
    figure("42-storage-warning", "Warning when the server drive is nearly full."),
    p("When the drive is **85% full** (or less than 5 GB free), every user sees a notice [1]; at **95%** (or under 1 GB) it turns red. The DCO can open **Storage settings** [2]. Shortly before the drive is full, new uploads are refused with a clear message so files are never half-saved."),
    `<h3>Archive clean-up</h3>`,
    figure("29-cleanup", "Choose how long archived documents are kept."),
    steps([
      "Set how long documents stay archived before they are offered for deletion [1], in **months or years** [2]. The default is 5 years.",
      "The count [3] shows how many archived documents are past that period. A notice also appears on the overview.",
      "Click **Review for permanent deletion** [4].",
    ]),
    figure("30-purge", "Review and confirm permanent deletion."),
    steps([
      "Tick the documents to delete [1] (all are ticked at first). Create a backup first if the dialog suggests it.",
      "Type **DELETE** [2] to confirm.",
      "Click **Permanently delete** [3]. The documents, all their versions and files are removed; the activity log keeps a record of each deletion.",
    ]),
    note("Permanent deletion cannot be undone except by restoring a backup. Follow your records retention schedule (R.A. 9470) before deleting.", "warn"),
    `<h3>Search inside documents</h3>`,
    p("The **Search inside documents** card shows how many stored files have been read for searching. After installation or a restore, existing files are read in the background, newest first; scanned pages take a few seconds each. Files that cannot be read (for example damaged files) are counted separately and can still be opened normally."),
  ].join(""),
);

section(
  "phone",
  "14. Using the portal on a phone",
  [
    who(["Everyone"]),
    phonePair("38-phone-sign-in", "Signing in on a phone.", "39-phone-overview", "The workspace on a phone."),
    steps([
      "Open the portal address in the phone's browser (Chrome or Safari) while connected to the campus Wi-Fi.",
      "Type your email [1], use the **eye** [2] to check the password, and tap **Sign in** [3].",
      "**Swipe the menu** sideways [1 on the second picture] to reach every page.",
      "Tap your **initials** [2] for the account menu and **Sign out**.",
      "**File document** [3] files a document or scans paper pages (see chapter 7).",
    ]),
    note("If a notice says **The system has been updated**, finish any scan first, then tap **Refresh now**.", "tip"),
  ].join(""),
);

section(
  "faq",
  "15. Troubleshooting and quick answers",
  [
    `<table class="faq"><tbody>
      <tr><th>Office PCs cannot open the portal</th><td>Check that the main-server app is open and the portal shows <strong>Running</strong>. Make sure the PC is on the same network and uses the address shown on the Office web portal page (not <code>localhost</code>). Click <strong>Allow office connections</strong> on the main server.</td></tr>
      <tr><th>"Email or password is incorrect"</th><td>Click the eye button to check the password and watch for the Caps Lock warning. After 5 wrong attempts, wait one minute. An administrator can reset your password.</td></tr>
      <tr><th>"Your account is awaiting approval"</th><td>The DCO must approve self-registered accounts in User management. Staff added by an office administrator are active right away.</td></tr>
      <tr><th>"This page is out of date" / "The system has been updated"</th><td>The main server was updated. Finish any scan, then click <strong>Refresh now</strong> (or reload the page).</td></tr>
      <tr><th>A document is not in my list</th><td>Office users see their own office's documents and documents sent to them. Check the status tabs and filters, or ask the owning office to send it.</td></tr>
      <tr><th>A file will not preview</th><td>Files above 25 MB (Office) or 60 MB (PDF/images) open in their own application or download instead. Use <strong>Save copy</strong>.</td></tr>
      <tr><th>Find does not find a word in a PDF</th><td>The text may be part of a picture or scan. Only real text can be searched.</td></tr>
      <tr><th>Moving to a new main-server PC</th><td>Create a backup, install the app on the new PC, create a temporary DCO account, then use <strong>Restore a backup</strong>. Sign in with your original account.</td></tr>
      <tr><th>Fullscreen</th><td>The main-server window opens maximized. Press <strong>F11</strong> for fullscreen and again to return.</td></tr>
    </tbody></table>`,
    note("Keep the main server running during office hours, keep scheduled backups on an external drive, and check the storage notice regularly.", "tip"),
  ].join(""),
);

/* --------------------------------- HTML --------------------------------- */
const toc = sections
  .map((s) => `<li><a href="#${s.id}">${esc(s.title)}</a></li>`)
  .join("");
const html = `<!doctype html><html lang="en"><head><meta charset="utf-8"><title>BISU DMS User Guide</title>
<style>
  @page { size: A4; margin: 18mm 16mm 18mm 16mm; }
  :root { --violet:#340167; --violet2:#45138a; --gold:#f8c50b; --ink:#1d1530; --text:#3a3450; --muted:#6a647d; --line:#e6e1ef; --red:#e11d48; }
  * { box-sizing: border-box; }
  body { font-family: "Segoe UI", Arial, sans-serif; color: var(--text); font-size: 10.5pt; line-height: 1.55; margin: 0; }
  h1, h2, h3, h4 { color: var(--ink); line-height: 1.25; }
  h2 { font-size: 20pt; margin: 0 0 6pt; padding-bottom: 6pt; border-bottom: 3pt solid var(--gold); }
  h3 { font-size: 13pt; margin: 16pt 0 6pt; color: var(--violet); }
  h4 { font-size: 11pt; margin: 0 0 4pt; }
  p { margin: 0 0 8pt; }
  code { font-family: Consolas, monospace; font-size: 9.5pt; background: #f4f0fa; padding: 0 3pt; border-radius: 3pt; }
  .chapter { break-before: page; }
  .chapter.first { break-before: auto; }
  figure { margin: 8pt 0 10pt; break-inside: avoid; }
  .keep { break-inside: avoid; }
  figure img { width: 100%; border: 1px solid var(--line); border-radius: 6pt; box-shadow: 0 1pt 4pt rgba(29,21,48,.12); display: block; }
  figcaption { font-size: 9pt; color: var(--muted); margin-top: 4pt; font-style: italic; }
  .phone-row { display: flex; gap: 14pt; justify-content: center; break-inside: avoid; }
  .phone-row figure { width: 34%; }
  .phone-row figure img { border-radius: 14pt; }
  ol.steps { margin: 4pt 0 10pt; padding-left: 18pt; }
  ol.steps li { margin-bottom: 5pt; padding-left: 2pt; }
  ol.steps li::marker { color: var(--violet); font-weight: 700; }
  .n { display: inline-block; min-width: 15pt; height: 15pt; line-height: 15pt; padding: 0 3pt; border-radius: 8pt; background: var(--red); color: #fff; font-weight: 700; font-size: 8.5pt; text-align: center; vertical-align: 1pt; }
  .note { border-left: 4pt solid var(--violet2); background: #f6f2fc; padding: 7pt 10pt; border-radius: 4pt; margin: 8pt 0 10pt; break-inside: avoid; font-size: 10pt; }
  .note.warn { border-left-color: var(--gold); background: #fffbeb; }
  .note.info { border-left-color: #2b5ca8; background: #eef4fc; }
  .note strong:first-child { color: var(--ink); }
  .who { margin: 0 0 10pt; font-size: 9pt; color: var(--muted); }
  .who span { display: inline-block; background: var(--violet); color: var(--gold); font-weight: 700; border-radius: 10pt; padding: 1pt 8pt; margin-left: 5pt; }
  .two-col { display: flex; gap: 12pt; margin-bottom: 8pt; }
  .card { flex: 1; border: 1px solid var(--line); border-top: 3pt solid var(--violet); border-radius: 6pt; padding: 9pt 11pt; }
  table { width: 100%; border-collapse: collapse; font-size: 9.5pt; margin: 6pt 0 10pt; break-inside: avoid; }
  th, td { border: 1px solid var(--line); padding: 5pt 7pt; text-align: left; vertical-align: top; }
  .roles thead th { background: var(--violet); color: #fff; }
  .roles td:first-child { font-weight: 600; color: var(--ink); }
  .faq th { width: 32%; background: #f6f2fc; color: var(--ink); }
  .faq tr { break-inside: avoid; }
  /* Cover */
  .cover { height: 257mm; display: flex; flex-direction: column; justify-content: space-between; break-after: page; }
  .cover-top { background: linear-gradient(160deg, var(--violet) 0%, #1f0040 100%); color: #fff; border-radius: 10pt; padding: 26pt 28pt; border-bottom: 6pt solid var(--gold); position: relative; overflow: hidden; }
  .cover-top img.bg { position: absolute; inset: 0; width: 100%; height: 100%; object-fit: cover; opacity: .15; }
  .cover-top > * { position: relative; }
  .cover-brand { display: flex; align-items: center; gap: 14pt; font-weight: 700; letter-spacing: 1.5pt; font-size: 11pt; }
  .cover-brand img { width: 62pt; height: 62pt; border-radius: 50%; box-shadow: 0 0 0 3pt rgba(248,197,11,.6); }
  .cover h1 { color: #fff; font-size: 34pt; margin: 60pt 0 6pt; }
  .cover .sub { color: var(--gold); font-size: 15pt; font-weight: 600; margin-bottom: 40pt; }
  .cover-meta { color: var(--muted); font-size: 10pt; }
  .cover-meta strong { color: var(--ink); }
  .toc h2 { border: 0; }
  .toc ol { list-style: none; padding: 0; columns: 1; }
  .toc li { padding: 6pt 0; border-bottom: 1px dotted var(--line); font-size: 11.5pt; }
  .toc a { color: var(--ink); text-decoration: none; font-weight: 600; }
</style></head><body>
<section class="cover">
  <div class="cover-top">
    <img class="bg" src="${campus}" alt=""/>
    <div class="cover-brand"><img src="${seal}" alt="BISU seal"/><span>BOHOL ISLAND<br/>STATE UNIVERSITY</span></div>
    <h1>Document Management System</h1>
    <div class="sub">User Guide - from installation to daily use</div>
    <p style="max-width:330pt;color:#e2d8f3">Step-by-step instructions with annotated screenshots for the Document Control Officer, office administrators and staff.</p>
  </div>
  <div class="cover-meta">
    <p><strong>BISU Balilihan Campus</strong> - Document Management System, version ${version}</p>
    <p>Screenshots use fictional sample names and records. Your system starts empty and shows your own offices and documents.</p>
  </div>
</section>
<section class="toc"><h2>Contents</h2><ol>${toc}</ol></section>
${sections
  .map(
    (s, i) =>
      `<section class="chapter${i === 0 ? "" : ""}" id="${s.id}"><h2>${esc(s.title)}</h2>${s.body}</section>`,
  )
  .join("\n")}
</body></html>`;

// Keep each sub-heading on the same page as its first picture.
const paged = html.replace(
  /(<h3>[\s\S]*?<\/h3>)(\s*(?:<div class="who">[\s\S]*?<\/div>)?\s*(?:<p>[\s\S]*?<\/p>)?\s*(?:<figure[\s\S]*?<\/figure>|<div class="phone-row">[\s\S]*?<\/figure><\/div>))/g,
  '<div class="keep">$1$2</div>',
);

(async () => {
  const htmlFile = path.join(here, "guide.html");
  fs.writeFileSync(htmlFile, paged);
  const browser = await chromium.launch({ channel: "msedge", headless: true });
  try {
    const page = await browser.newPage();
    await page.goto(pathToFileURL(htmlFile).href, { waitUntil: "networkidle" });
    await page.evaluate(() => Promise.all([...document.images].map((i) => (i.complete ? null : new Promise((r) => (i.onload = i.onerror = r))))));
    await page.pdf({
      path: out,
      format: "A4",
      printBackground: true,
      displayHeaderFooter: true,
      margin: { top: "18mm", bottom: "18mm", left: "16mm", right: "16mm" },
      headerTemplate: `<div style="font-size:7.5pt;color:#8f89a1;width:100%;padding:0 16mm;font-family:Segoe UI,Arial">BISU Document Management System - User Guide</div>`,
      footerTemplate: `<div style="font-size:7.5pt;color:#8f89a1;width:100%;padding:0 16mm;display:flex;justify-content:space-between;font-family:Segoe UI,Arial"><span>Version ${version}</span><span>Page <span class="pageNumber"></span> of <span class="totalPages"></span></span></div>`,
    });
    console.log("wrote", out);
  } finally {
    await browser.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
