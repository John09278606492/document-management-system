// Document contents: analysis of files being filed, a full-text index of
// every stored revision (digital text or OCR), search inside documents, and
// the official BISU form list. Mixed into Store (see store.cjs); methods use
// its database and permission checks. Text reading/OCR lives in doc-intel.cjs.
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { randomUUID } = require("node:crypto");
const intel = require("./doc-intel.cjs");
const formFill = require("./form-fill.cjs");

const now = () => new Date().toISOString();
const chains = new WeakMap();

function migrateContent(db, columns) {
  db.exec(`
    CREATE VIRTUAL TABLE IF NOT EXISTS document_text USING fts5(
      body, document_id UNINDEXED, revision_id UNINDEXED, source UNINDEXED,
      tokenize = 'unicode61 remove_diacritics 2'
    );
    CREATE TABLE IF NOT EXISTS text_index (
      revision_id TEXT PRIMARY KEY, status TEXT NOT NULL, method TEXT,
      chars INTEGER NOT NULL DEFAULT 0, error TEXT, updated_at TEXT NOT NULL
    );`);
  // The official code printed on the filed document, as detected from it.
  for (const [col, type] of [["detected_code", "TEXT"], ["detected_revision", "INTEGER"], ["detected_status", "TEXT"]])
    if (!columns("documents").includes(col)) db.exec(`ALTER TABLE documents ADD COLUMN ${col} ${type}`);
  // Official forms added or updated from uploaded files (new BISU forms,
  // newer revisions); merged with the built-in list (doc-intel registry).
  db.exec(`CREATE TABLE IF NOT EXISTS official_forms (
    code TEXT PRIMARY KEY, data TEXT NOT NULL, source TEXT NOT NULL,
    added_by TEXT, added_at TEXT NOT NULL
  )`);
  // A template filled in from a scanned hard copy, kept next to the scan.
  if (!columns("revisions").includes("filled_file_id"))
    db.exec("ALTER TABLE revisions ADD COLUMN filled_file_id TEXT REFERENCES files(id)");
}

// Search terms become FTS prefix queries: every word must appear.
const ftsQuery = (q) =>
  String(q || "")
    .toLowerCase()
    .match(/[\p{L}\p{N}]+/gu)
    ?.slice(0, 8)
    .map((w) => `"${w}"*`)
    .join(" ") || null;

const content = {
  /** Context for classification: the offices and templates this user sees. */
  intelContext() {
    const u = this.me();
    return {
      offices: this.all("SELECT id,code,name FROM offices ORDER BY name"),
      templates: this.all(
        `SELECT id,name,form_code,office_id,campus_wide,retention_years FROM templates ${u.role === "super_admin" ? "" : "WHERE office_id=? OR campus_wide=1"}`,
        ...(u.role === "super_admin" ? [] : [u.office_id]),
      ),
      user: u,
    };
  },

  /** Reads a file the user chose (not yet filed) and suggests how to file it. */
  async analyzeFile(p, filePath, originalName) {
    const ctx = this.intelContext();
    if (!filePath || !fs.existsSync(filePath)) throw new Error("Choose the file again.");
    const { analysis, text } = await intel.analyzeFile(filePath, originalName || path.basename(filePath), ctx);
    // No printed code: fall back to the registered keywords/codes in the text.
    if (!analysis.code && analysis.textFound) {
      const match = this.classifyText(`${text.header}\n${text.body}`.slice(0, 12000), ctx.user);
      if (match?.template_id) {
        const t = ctx.templates.find((x) => x.id === match.template_id);
        if (t) analysis.template = { id: t.id, name: t.name, office_id: t.office_id, campus_wide: !!t.campus_wide, reason: match.reason };
      }
    }
    // Office users always file under their own office.
    if (ctx.user.role !== "super_admin") analysis.office = null;
    analysis.chars = intel.searchableText(text).length;
    analysis.codes = [...new Set(intel.findCodes({ footer: text.footer, header: text.header, body: text.body }).map((c) => c.code))];
    return analysis;
  },

  /** Keyword/code classification over arbitrary text (shared with classify). */
  classifyText(text) {
    try {
      return this.classify({ text: text || " " });
    } catch {
      return null;
    }
  },

  /* --------------------------- full-text index --------------------------- */

  queueIndex(documentId) {
    const rev = this.one("SELECT id FROM revisions WHERE document_id=? ORDER BY version DESC LIMIT 1", documentId);
    if (rev) this.indexLater(rev.id);
  },

  // One queue per workspace database: portal requests use per-request scoped
  // stores (see portal.cjs), and files are read one at a time.
  indexLater(revisionId) {
    const chain = (chains.get(this.db) || Promise.resolve())
      .then(() => this.indexRevision(revisionId))
      .catch((e) => console.error("[content index]", e.message));
    chains.set(this.db, chain);
    return chain;
  },

  async indexRevision(revisionId) {
    if (this.closed) return;
    const row = this.one(
      `SELECT r.id, r.document_id, r.version, f.stored_name, f.original_name
       FROM revisions r JOIN files f ON f.id=r.file_id WHERE r.id=?`,
      revisionId,
    );
    if (!row) return;
    const file = path.join(this.root, "files", row.stored_name);
    let text, status = "done", error = null;
    try {
      text = await intel.readFile(file, row.original_name, { priority: "low" });
    } catch (e) {
      text = { body: "", header: "", footer: "", method: "failed" };
      status = "failed";
      error = String(e.message || e).slice(0, 300);
    }
    if (this.closed) return;
    const body = intel.searchableText(text).replace(/[\u0002\u0003]/g, " ");
    let detected = null;
    if (body) {
      const ctx = { offices: this.all("SELECT id,code,name FROM offices"), templates: this.all("SELECT id,name,form_code,office_id,campus_wide FROM templates") };
      detected = intel.analyzeText(text, ctx).code;
    }
    this.transaction(() => {
      this.run("DELETE FROM document_text WHERE revision_id=?", row.id);
      if (body) this.run("INSERT INTO document_text(body,document_id,revision_id,source) VALUES(?,?,?,?)", body, row.document_id, row.id, text.method);
      this.run(
        "INSERT INTO text_index VALUES(?,?,?,?,?,?) ON CONFLICT(revision_id) DO UPDATE SET status=excluded.status,method=excluded.method,chars=excluded.chars,error=excluded.error,updated_at=excluded.updated_at",
        row.id, status, text.method, body.length, error, now(),
      );
      // The latest revision's printed code describes the document.
      const latest = this.one("SELECT MAX(version) v FROM revisions WHERE document_id=?", row.document_id).v;
      if (detected && row.version === latest)
        this.run(
          "UPDATE documents SET detected_code=?,detected_revision=?,detected_status=? WHERE id=?",
          detected.code, detected.revision, detected.revisionStatus, row.document_id,
        );
    });
  },

  /** Indexes every stored revision that has not been read yet (startup). */
  async indexBacklog() {
    const pending = this.all(
      `SELECT r.id FROM revisions r LEFT JOIN text_index t ON t.revision_id=r.id
       WHERE t.revision_id IS NULL ORDER BY r.created_at DESC`,
    );
    for (const r of pending) {
      if (this.closed) return;
      await this.indexLater(r.id);
    }
    return pending.length;
  },

  /** Documents whose contents match the words; only documents the user may see. */
  searchContent(p) {
    const u = this.me();
    const q = ftsQuery(p.query);
    if (!q) return [];
    const scoped = u.role === "super_admin" ? "" : "AND (d.office_id=? OR EXISTS (SELECT 1 FROM document_shares s WHERE s.document_id=d.id AND s.office_id=?))";
    const rows = this.all(
      `SELECT t.document_id, t.revision_id, snippet(document_text, 0, char(2), char(3), '…', 14) snippet, bm25(document_text) rank
       FROM document_text t JOIN documents d ON d.id=t.document_id
       WHERE document_text MATCH ? ${scoped}
       ORDER BY rank LIMIT 300`,
      q,
      ...(u.role === "super_admin" ? [] : [u.office_id, u.office_id]),
    );
    const best = new Map();
    for (const r of rows) if (!best.has(r.document_id)) best.set(r.document_id, { document_id: r.document_id, snippet: r.snippet.replace(/\s+/g, " ").trim() });
    return [...best.values()];
  },

  /** Indexing progress, for the settings page. */
  contentIndexStatus() {
    return this.one(
      `SELECT (SELECT COUNT(*) FROM revisions) total,
              (SELECT COUNT(*) FROM text_index WHERE status='done') done,
              (SELECT COUNT(*) FROM text_index WHERE status='failed') failed,
              (SELECT COUNT(*) FROM text_index WHERE chars>0) with_text`,
    );
  },

  /* --------------------------- official form list --------------------------- */

  officialForms() {
    this.me();
    const reg = intel.registry();
    const templates = this.all("SELECT id,name,form_code FROM templates WHERE form_code IS NOT NULL");
    const byCode = new Map();
    for (const t of templates) {
      const entry = intel.registryEntry(t.form_code);
      if (entry) byCode.set(entry.code, { id: t.id, name: t.name });
    }
    return {
      source: reg.source,
      captured: reg.captured,
      clusters: intel.CLUSTERS,
      forms: reg.forms.map((f) => ({ ...f, template: byCode.get(f.code) || null })),
    };
  },

  /* ------------------------ the official list is dynamic ------------------------ */

  /**
   * An unlisted code counts as a new BISU form only when it looks like one:
   * a BISU cluster, an office part already used by BISU forms (or a campus
   * office code), and a file that names Bohol Island State University.
   * Returns null when accepted, otherwise the reason.
   */
  newFormProblem(code, bisuText) {
    if (!VALID_CODE.test(code)) return `${code} is not a BISU form code (for example F-AQA-INS-006).`;
    const [, cluster, office] = code.split("-");
    if (!intel.CLUSTERS[cluster]) return `${cluster} is not a BISU cluster (${Object.keys(intel.CLUSTERS).join(", ")}).`;
    const offices = new Set([
      ...intel.registry().forms.map((f) => f.code.split("-")[2]),
      ...this.all("SELECT code FROM offices").map((o) => o.code),
    ]);
    if (!offices.has(office)) return `${office} is not an office code used by BISU forms.`;
    if (!bisuText) return `The file doesn't name Bohol Island State University, so ${code} is not treated as a BISU form.`;
    return null;
  },

  refreshOfficialForms() {
    intel.setAddedForms(this.all("SELECT data FROM official_forms").map((r) => JSON.parse(r.data)));
  },

  /**
   * Adds a new BISU form to the official list, or records a newer revision
   * of a listed one, as read from an uploaded blank form. Returns the entry.
   */
  recordOfficialForm(code, { name, revision = null, effective = null } = {}) {
    this.admin();
    if (!VALID_CODE.test(code)) throw new Error(`${code} is not a BISU form code (for example F-AQA-INS-006).`);
    const listed = intel.registryEntry(code);
    let entry;
    if (listed) {
      if (revision === null || (listed.revision !== null && revision <= listed.revision)) return listed;
      const obsolete = [...new Set([...(listed.obsolete || []), ...(listed.revision === null ? [] : [listed.revision])])].sort((a, b) => a - b);
      entry = { code: listed.code, name: listed.name, kind: listed.kind, cluster: listed.cluster, office: listed.office, section: listed.section, revision, effective, obsolete };
    } else {
      const [kind, cluster, office] = code.split("-");
      entry = { code, name: clean(name) || code, kind: intel.KINDS[kind] || "form", cluster, office, section: office, revision, effective, obsolete: [] };
    }
    this.run(
      "INSERT INTO official_forms VALUES(?,?,?,?,?) ON CONFLICT(code) DO UPDATE SET data=excluded.data, source=excluded.source, added_by=excluded.added_by, added_at=excluded.added_at",
      code,
      JSON.stringify(entry),
      listed && !listed.added ? "revision" : listed?.added ? this.one("SELECT source FROM official_forms WHERE code=?", code)?.source || "new" : "new",
      this.userId,
      now(),
    );
    this.refreshOfficialForms();
    this.audit(
      listed ? "Official form revision updated" : "Official form added",
      `${code} · ${entry.name}${entry.revision === null ? "" : ` · Rev. ${entry.revision}`}`,
    );
    return intel.registryEntry(code);
  },

  /**
   * DCO: templates whose blank form doesn't show their official code (a
   * wrong file attached): { [templateId]: problem }.
   */
  async checkTemplateBlanks() {
    this.admin();
    const problems = {};
    const rows = this.all(
      "SELECT t.id, t.name, t.form_code, f.stored_name, f.original_name FROM templates t JOIN files f ON f.id=t.file_id",
    );
    for (const t of rows) {
      const listed = intel.registryEntry(t.form_code);
      if (!listed) continue;
      try {
        const text = await intel.readFile(path.join(this.root, "files", t.stored_name), t.original_name, { priority: "low" });
        const codes = intel.findCodes({ footer: text.footer, header: text.header, body: text.body }).map((x) => x.code);
        if (codes.includes(listed.code) || intel.matchExpected(text, listed.code, listed.name, listed.revision)) continue;
        problems[t.id] = codes.length
          ? `The blank form shows ${[...new Set(codes)].join(", ")}, not ${listed.code}.`
          : `The blank form (${t.original_name}) doesn't show ${listed.code}. Attach the ${listed.name} form.`;
      } catch {
        problems[t.id] = `The blank form (${t.original_name}) can't be read.`;
      }
    }
    return problems;
  },

  /** DCO: undo an addition or update (a built-in form returns to its listed revision). */
  removeOfficialForm(p) {
    this.admin();
    const row = this.one("SELECT code FROM official_forms WHERE code=?", intel.registryEntry(p.code)?.code || p.code);
    if (!row) throw new Error("Only forms added or updated from uploads can be removed.");
    this.run("DELETE FROM official_forms WHERE code=?", row.code);
    this.refreshOfficialForms();
    this.audit("Official form change removed", row.code);
  },

  /**
   * DCO: reads a blank form chosen for a new template and suggests its
   * details: code, name, owner office, retention, campus-wide.
   */
  async analyzeTemplateFile(p, filePath, originalName) {
    this.admin();
    if (!filePath || !fs.existsSync(filePath)) throw new Error("Choose the file again.");
    const name = originalName || path.basename(filePath);
    const { templateTypes } = require("./store.cjs");
    if (!templateTypes.has(path.extname(name).toLowerCase()))
      return { ok: false, reason: "A template's blank form must be a Word (.docx), Excel (.xlsx) or PDF file." };
    const text = await intel.readFile(filePath, name, { priority: "high" });
    if (!intel.searchableText(text).replace(/\s/g, ""))
      return { ok: false, method: text.method, reason: "This file has no readable text. Choose the blank form document itself." };
    const offices = this.all("SELECT id,code,name,retention_years FROM offices");
    const a = intel.analyzeText(text, { offices, templates: [] });
    const c = a.code;
    const owner = c && offices.find((o) => o.code === c.owner.code);
    const existing = c && this.templateForCode(c.code);
    const formName = c?.form?.name || a.title || path.basename(name, path.extname(name));
    const notOfficial = c && !c.form ? this.newFormProblem(c.code, saysBisu(text)) : null;
    return {
      ok: true,
      method: text.method,
      code: c && {
        code: c.code,
        printed: c.printed,
        match: c.match,
        kind: c.kind,
        cluster: c.cluster,
        owner: c.owner,
        revision: c.revision,
        effective: c.effective,
        revisionStatus: c.revisionStatus,
        listed: !!c.form,
        listedRevision: c.form?.revision ?? null,
        newForm: !c.form && !notOfficial,
        notOfficial,
      },
      name: formName,
      keywords: keywordsOf(formName),
      office_id: owner?.id || null,
      retention_years: owner?.retention_years || 5,
      campus_wide: !!c && !notOfficial,
      existing: existing && { id: existing.id, name: existing.name, hasFile: !!existing.file_id },
      // A new form's own message says it will be added to the list.
      notes: c && !c.form ? a.notes.filter((n) => !n.includes("is not in the official")) : a.notes,
    };
  },

  /**
   * Template changes with a blank form: the file must be a readable Word,
   * Excel or PDF document showing the template's code (when it shows one).
   * A code that is new, or a newer revision, updates the official list.
   */
  async templateWithChecks(action, p, filePath, originalName) {
    this.admin();
    let reading = null;
    if (filePath) {
      const name = originalName || path.basename(filePath);
      const { templateTypes } = require("./store.cjs");
      if (!templateTypes.has(path.extname(name).toLowerCase()))
        throw new Error("A template's blank form must be a Word (.docx), Excel (.xlsx) or PDF file.");
      const text = await intel.readFile(filePath, name, { priority: "high" });
      if (!intel.searchableText(text).replace(/\s/g, ""))
        throw new Error("This file has no readable text. Choose the blank form document itself.");
      reading = {
        text,
        bisuText: saysBisu(text),
        found: intel.analyzeText(text, { offices: [], templates: [] }).code,
        codes: [...new Set(intel.findCodes({ footer: text.footer, header: text.header, body: text.body }).map((c) => c.code))],
      };
    }
    let update = null;
    if (action === "adoptOfficialForm") {
      const entry = intel.registryEntry(p.code);
      if (!entry) throw new Error("Choose a form from the official list.");
      if (!reading) throw new Error(`Attach the blank form file of ${entry.name} (${entry.code}).`);
      if (!reading.codes.includes(entry.code))
        throw new Error(
          reading.codes.length
            ? `This file shows ${reading.codes.join(", ")}, not ${entry.code}. Choose the ${entry.name} form.`
            : `This file doesn't show the code ${entry.code}. Choose the ${entry.name} form.`,
        );
      if (reading.found?.code === entry.code && reading.found.revisionStatus === "newer")
        update = [entry.code, { revision: reading.found.revision, effective: reading.found.effective }];
      const result = this.adoptOfficialForm(p, filePath, originalName);
      if (update) this.recordOfficialForm(...update);
      return result;
    }
    if (reading && p.form_code) {
      const want = intel.registryEntry(p.form_code)?.code || normalCode(p.form_code);
      if (reading.codes.length && !reading.codes.includes(want))
        throw new Error(`The blank form shows ${reading.codes.join(", ")}, but the template code is ${want}. Use the code printed on the form.`);
      // An official BISU form shows its code: a file without it is not that
      // form (for example a guide or letter attached by mistake). A scanned
      // blank form may show it hard to read: confirmed like a phone photo.
      const listed = intel.registryEntry(want);
      if (!reading.codes.length && listed && !intel.matchExpected(reading.text, want, listed.name, listed.revision))
        throw new Error(`This file doesn't show the code ${want}, so it isn't the ${listed.name} form. Choose the blank form file of ${listed.name}.`);
      const f = reading.found;
      if (f?.code === want && !f.form && !this.newFormProblem(want, reading.bisuText))
        update = [want, { name: p.name, revision: f.revision, effective: f.effective }];
      else if (f?.code === want && f.revisionStatus === "newer") update = [want, { revision: f.revision, effective: f.effective }];
    }
    const result = this.saveTemplate(p, filePath, originalName);
    if (update) this.recordOfficialForm(...update);
    return result;
  },

  /** The template registered under an official code (spacing-tolerant). */
  templateForCode(code) {
    const key = intel.registryEntry(code)?.code || normalCode(code);
    return (
      this.all("SELECT * FROM templates WHERE form_code IS NOT NULL").find(
        (t) => (intel.registryEntry(t.form_code)?.code || normalCode(t.form_code)) === key,
      ) || null
    );
  },

  /** DCO: register an official form as a campus-wide template in one step. */
  adoptOfficialForm(p, filePath, originalName) {
    this.admin();
    const entry = intel.registryEntry(p.code);
    if (!entry) throw new Error("Choose a form from the official list.");
    if (this.templateForCode(entry.code)) throw new Error(`${entry.code} is already a template.`);
    const owner = this.one("SELECT retention_years FROM offices WHERE id=?", entry.office);
    const keywords = keywordsOf(entry.name);
    return this.saveTemplate(
      {
        name: entry.name,
        campus_wide: true,
        form_code: entry.code,
        keywords,
        retention_years: owner?.retention_years || 5,
      },
      filePath,
      originalName,
    );
  },

  /* ------------------ filing under a template: checks and fill ------------------ */

  /** The official code a template stands for (registry form, or as typed). */
  templateCode(template) {
    return intel.registryEntry(template.form_code)?.code || normalCode(template.form_code);
  },

  /**
   * A copy filed under a template must show that template's code. Returns
   * null when there is nothing to check, or { want, found, ok }.
   */
  async formCodeCheck(action, p, filePath, originalName) {
    let templateId = null;
    let file = filePath;
    let name = originalName;
    if (action === "createDocument") templateId = p.template_id || null;
    else if (action === "addRevision") templateId = this.one("SELECT template_id FROM documents WHERE id=?", p.id)?.template_id;
    else if (action === "updateDocument") {
      const d = this.one("SELECT template_id FROM documents WHERE id=?", p.id);
      if (!p.template_id || p.template_id === d?.template_id) return null;
      templateId = p.template_id;
      const f = this.one(
        "SELECT f.stored_name, f.original_name FROM revisions r JOIN files f ON f.id=r.file_id WHERE r.document_id=? ORDER BY r.version DESC LIMIT 1",
        p.id,
      );
      if (!f) return null;
      file = path.join(this.root, "files", f.stored_name);
      name = f.original_name;
    }
    if (!templateId || !file) return null;
    const t = this.one(
      "SELECT t.id, t.name, t.form_code, f.stored_name, f.original_name blank_name FROM templates t LEFT JOIN files f ON f.id=t.file_id WHERE t.id=?",
      templateId,
    );
    if (!t?.form_code) return null;
    const want = this.templateCode(t);
    const text = await intel.readFile(file, name || path.basename(file), { priority: "high" });
    const codes = intel.findCodes({ footer: text.footer, header: text.header, body: text.body });
    // Listed codes only: a misread photo yields code-like noise.
    const found = [...new Set(codes.filter((c) => c.entry || c.code === want).map((c) => c.code))];
    // Codes outside the official list are compared as printed.
    const printed = normalCode(`${text.header}\n${text.body}\n${text.footer}`).replace(/[‐‑‒–—]/g, "-");
    let codeOk = found.includes(want) || printed.includes(want);
    // The blank form's revision (the template's footer).
    const of = (list) => list.find((c) => c.code === want && c.revision !== null)?.revision ?? null;
    let blankRev = null;
    if (t.stored_name) {
      const blank = await intel.readFile(path.join(this.root, "files", t.stored_name), t.blank_name, { priority: "high" });
      blankRev = of(intel.findCodes({ footer: blank.footer, header: blank.header, body: blank.body }));
    }
    // A photo's small footer may be misread: confirmed approximately by the
    // code's letters with its number, title or revision (doc-intel).
    let approximate = null;
    if (!codeOk && !found.length) {
      approximate = intel.matchExpected(text, want, t.name, blankRev);
      codeOk = !!approximate;
    }
    // The same footer: the copy's revision must be the blank form's revision
    // (checked when both show one).
    let revision = null;
    const copyRev = approximate ? approximate.revision : of(codes);
    if (codeOk && blankRev !== null && copyRev !== null) revision = { copy: copyRev, blank: blankRev };
    const revisionOk = !revision || revision.copy === revision.blank;
    return { template: t, want, found, revision, approximate, method: text.method, ok: codeOk && revisionOk, codeOk };
  },

  /** Why a copy fails the template's footer check (for errors and the form). */
  footerProblem(check) {
    if (check.codeOk && check.revision && check.revision.copy !== check.revision.blank)
      return `This copy is ${check.want} Rev. ${check.revision.copy}, but the ${check.template.name} template is Rev. ${check.revision.blank}. Use the current form, or update the template's blank form.`;
    if (check.found.length)
      return `This copy shows ${check.found.join(", ")}, not ${check.want} (${check.template.name}). Use the ${check.template.name} form, or choose the template that matches the copy.`;
    if (check.method === "ocr")
      return `The footer with ${check.want} (${check.template.name}) couldn't be read on this photo. Retake it straight on and closer, so the footer and the form's title are sharp, in good light (photos of a computer screen are hard to read). Or file it as a general document.`;
    return `The form code ${check.want} (${check.template.name}) isn't visible on this copy. Include the header or footer with the code, or file it as a general document.`;
  },

  /** The same check for the filing form, before submitting (no error thrown). */
  async checkFormCode(p, filePath, originalName) {
    this.me();
    const check = await this.formCodeCheck("createDocument", { template_id: p.template_id }, filePath, originalName);
    return (
      check && {
        ok: check.ok,
        want: check.want,
        found: check.found,
        revision: check.revision,
        approximate: check.approximate,
        template: check.template.name,
        problem: check.ok ? null : this.footerProblem(check),
      }
    );
  },

  /** Fields of a template's blank form, with values read from a filled-in copy. */
  async templateFields(p, filePath, originalName) {
    const u = this.me();
    const t = this.one(
      "SELECT t.*, f.stored_name, f.original_name blank_name FROM templates t LEFT JOIN files f ON f.id=t.file_id WHERE t.id=?",
      p.template_id,
    );
    if (!t || (u.role !== "super_admin" && !t.campus_wide && t.office_id !== u.office_id)) throw new Error("Choose one of your templates.");
    if (!t.stored_name) return { template: { id: t.id, name: t.name }, fields: [], reason: "This template has no blank form file to fill in." };
    if (!formFill.fillable(t.blank_name))
      return { template: { id: t.id, name: t.name }, fields: [], reason: "This template's blank form is not a Word, Excel or PDF file, so it can't be filled in automatically." };
    if (!filePath) throw new Error("Choose the filled-in copy first.");
    const blank = path.join(this.root, "files", t.stored_name);
    const fields = await formFill.fieldsOf(blank, t.blank_name);
    if (!fields.length)
      return { template: { id: t.id, name: t.name }, fields: [], reason: "No fill-in fields (Label: ____, or a label next to an empty cell) were found on the blank form." };
    const text = await intel.readFile(filePath, originalName || path.basename(filePath), { priority: "high" });
    // Text printed on the blank form itself is never a filled-in value.
    const printed = await intel.readFile(blank, t.blank_name, { priority: "high" });
    const values = formFill.valuesFrom(fields, `${text.header}\n${text.body}\n${text.footer}`, {
      blankText: `${printed.header}\n${printed.body}\n${printed.footer}`,
      layout: text.layout || null,
    });
    return {
      template: { id: t.id, name: t.name, blank: t.blank_name },
      method: text.method,
      fields: fields.map((f) => ({
        key: f.key,
        label: f.label,
        value: values[f.key] || "",
        ...(f.table ? { table: f.table, column: f.column, columnIndex: f.columnIndex, row: f.row } : {}),
      })),
    };
  },

  /**
   * Writes the template's blank form filled with the reviewed values to a
   * temporary file: { path, name }, or null when no value is given.
   */
  async buildFilledForm(templateId, formValues) {
    const t = templateId && this.one("SELECT t.name, f.stored_name, f.original_name FROM templates t JOIN files f ON f.id=t.file_id WHERE t.id=?", templateId);
    if (!t || !formFill.fillable(t.original_name) || !formValues || typeof formValues !== "object") return null;
    const blank = path.join(this.root, "files", t.stored_name);
    const fields = await formFill.fieldsOf(blank, t.original_name);
    const values = {};
    for (const f of fields) if (typeof formValues[f.key] === "string") values[f.key] = formValues[f.key].slice(0, 500);
    if (!Object.values(values).some((v) => v.trim())) return null;
    const ext = path.extname(t.original_name).toLowerCase();
    const dir = path.join(os.tmpdir(), "bisu-dms-filled");
    fs.mkdirSync(dir, { recursive: true });
    const out = path.join(dir, `${randomUUID()}${ext}`);
    await formFill.fill(blank, t.original_name, fields, values, out);
    return { path: out, name: `${path.basename(t.original_name, ext)} (filled from scan)${ext}` };
  },

  /** The filled-in template as it will be saved, for a preview before filing. */
  async previewFilledForm(p) {
    const u = this.me();
    const t = this.one("SELECT office_id, campus_wide FROM templates WHERE id=?", p.template_id);
    if (!t || (u.role !== "super_admin" && !t.campus_wide && t.office_id !== u.office_id)) throw new Error("Choose one of your templates.");
    const filled = await this.buildFilledForm(p.template_id, p.form_values);
    if (!filled) throw new Error("Type at least one value to see the filled-in form.");
    try {
      const { previewFile } = require("./preview.cjs");
      return await previewFile({ path: filled.path, original_name: filled.name, size: fs.statSync(filled.path).size });
    } finally {
      fs.rmSync(filled.path, { force: true });
    }
  },

  /**
   * Filing and revisions under a template: the copy must show the template's
   * code (the DCO may override, which is logged), and values reviewed by the
   * person fill in the template, stored next to the copy.
   */
  async fileWithChecks(action, p, filePath, originalName) {
    const u = this.me();
    const check = await this.formCodeCheck(action, p, filePath, originalName);
    const override = check && !check.ok && p.override_code === true && u.role === "super_admin";
    if (check && !check.ok && !override) throw new Error(this.footerProblem(check));
    let filled = null;
    if (action !== "updateDocument" && p.form_values && typeof p.form_values === "object" && filePath) {
      const templateId = action === "createDocument" ? p.template_id : this.one("SELECT template_id FROM documents WHERE id=?", p.id)?.template_id;
      filled = await this.buildFilledForm(templateId, p.form_values);
    }
    try {
      const result = this[action](p, filePath, originalName, filled);
      // A new revision says which requested changes it fixes.
      if (action === "addRevision" && Array.isArray(p.resolved)) this.resolveRevisionItems(p.id, p.resolved);
      if (override)
        this.audit(
          "Form code check overridden",
          check.codeOk
            ? `${check.want} (${check.template.name}): the copy is Rev. ${check.revision.copy}, the template Rev. ${check.revision.blank}`
            : `${check.want} (${check.template.name}) not found on the copy${check.found.length ? `; it shows ${check.found.join(", ")}` : ""}`,
          action === "createDocument" ? result : p.id,
        );
      return result;
    } finally {
      if (filled) fs.rmSync(filled.path, { force: true });
    }
  },

  /* ------------------------- blank form import (DCO) ------------------------- */

  /**
   * Reads every file in a folder of blank forms and plans what to do with
   * each: attach it to the template with its code, create the template from
   * the official list, or skip it (no code, duplicate, outdated revision).
   * Nothing is changed until applyBlankForms.
   */
  async scanBlankForms(folder, options = {}) {
    this.admin();
    const { allowedExtensions } = require("./store.cjs");
    const files = listFolder(folder, allowedExtensions);
    if (!files.length) throw new Error("This folder has no Word, Excel or PDF files.");
    if (files.length > MAX_IMPORT)
      throw new Error(`This folder has over ${MAX_IMPORT.toLocaleString()} files. Choose a smaller folder.`);
    return this.scanFormFiles(files, options);
  },

  /** Same as scanBlankForms, for files given one by one ({ path, rel, size }). */
  async scanFormFiles(files, { onProgress, signal } = {}) {
    this.admin();
    const { templateTypes } = require("./store.cjs");
    if (!files.length) throw new Error("Choose the blank form files.");
    if (files.length > MAX_IMPORT) throw new Error(`Choose up to ${MAX_IMPORT.toLocaleString()} files at a time.`);
    const ctx = { offices: this.all("SELECT id,code,name FROM offices"), templates: [] };
    const rows = [];
    for (const [i, file] of files.entries()) {
      if (signal?.aborted) throw new Error("Import cancelled.");
      onProgress?.({ done: i, total: files.length, name: file.rel });
      const row = { id: i, path: file.path, rel: file.rel, name: file.name || path.basename(file.path), size: file.size };
      if (!templateTypes.has(path.extname(row.name).toLowerCase())) {
        row.unsupported = true;
        rows.push(row);
        continue;
      }
      try {
        const text = await intel.readFile(file.path, row.name, { priority: "high" });
        row.method = text.method;
        const analysis = intel.analyzeText(text, ctx);
        row.title = analysis.title;
        row.bisuText = saysBisu(text);
        let found = analysis.code;
        row.source = "content";
        // A code in the file name ("F-AQA-INS-006 Faculty Load.pdf") also counts.
        if (!found?.form) {
          const byName = intel.analyzeText({ footer: row.name.replace(/\.[^.]+$/, ""), method: "name" }, ctx).code;
          if (byName && (byName.form || !found)) {
            found = byName;
            row.source = "file name";
          }
        }
        if (found) {
          row.code = found.code;
          row.form = found.form?.name || null;
          row.revision = found.revision;
          row.current = found.form?.revision ?? null;
          row.revisionStatus = found.revisionStatus;
          row.effective = found.effective;
          row.match = found.match;
        }
      } catch (e) {
        row.error = String(e.message || e).slice(0, 200);
      }
      rows.push(row);
    }
    onProgress?.({ done: files.length, total: files.length, name: "" });
    return this.planBlankForms(rows);
  },

  /** Decides each scanned file's action: one file per code, best revision first. */
  planBlankForms(rows) {
    const rank = (r) =>
      (r.revisionStatus === "newer" ? 1100 : r.revisionStatus === "current" ? 1000 : 0) +
      (r.revision ?? -1) * 10 +
      (EDITABLE.has(path.extname(r.name).toLowerCase()) ? 2 : 0) +
      (r.source === "content" ? 1 : 0);
    const best = new Map();
    for (const r of rows) if (r.code && (!best.has(r.code) || rank(r) > rank(best.get(r.code)))) best.set(r.code, r);
    for (const r of rows) {
      r.selected = false;
      r.reason = null;
      r.newForm = false;
      r.newer = false;
      if (r.unsupported) Object.assign(r, { action: "skip", reason: "Not a blank form: templates must be Word, Excel or PDF files." });
      else if (r.error) Object.assign(r, { action: "skip", reason: `Could not be read: ${r.error}` });
      else if (!r.code) Object.assign(r, { action: "skip", reason: "No BISU form code found in the file or its name." });
      else if (best.get(r.code) !== r)
        Object.assign(r, { action: "skip", reason: `Another file has the same code: ${best.get(r.code).rel}` });
      else {
        const t = this.templateForCode(r.code);
        r.template = t && {
          id: t.id,
          name: t.name,
          file: t.file_id ? this.one("SELECT original_name FROM files WHERE id=?", t.file_id)?.original_name || "attached file" : null,
        };
        if (t) {
          r.action = t.file_id ? "replace" : "attach";
          r.selected = !t.file_id;
          if (t.file_id) r.reason = `Replaces the current blank form (${r.template.file}).`;
        } else if (r.form) {
          r.action = "create";
          r.selected = true;
        } else {
          const problem = this.newFormProblem(r.code, r.bisuText);
          // A BISU form that is not in the list yet: added from this file.
          if (!problem) {
            Object.assign(r, { action: "create", selected: true, newForm: true, form: r.title || path.basename(r.name, path.extname(r.name)) });
            r.reason = "New BISU form: it will be added to the official list.";
          } else Object.assign(r, { action: "skip", reason: problem });
        }
        if (r.action !== "skip" && r.revisionStatus === "newer") {
          r.newer = true;
          r.reason = `Newer than the official list (Rev. ${r.current}): the list will be updated to Rev. ${r.revision}.`;
        }
        if (r.action !== "skip" && r.revisionStatus === "obsolete") {
          r.selected = false;
          r.reason = `Outdated revision: Rev. ${r.revision}; the official list has Rev. ${r.current}.`;
        }
      }
    }
    return rows;
  },

  /** Applies the chosen rows from scanBlankForms; each file succeeds or fails on its own. */
  applyBlankForms(rows) {
    this.admin();
    const results = [];
    for (const r of rows) {
      try {
        if (r.action === "skip" || !r.code) throw new Error(r.reason || "Nothing to import.");
        if (r.newForm) this.recordOfficialForm(r.code, { name: r.form, revision: r.revision ?? null, effective: r.effective || null });
        else if (r.newer) this.recordOfficialForm(r.code, { revision: r.revision, effective: r.effective || null });
        const t = this.templateForCode(r.code);
        if (t) {
          this.saveTemplate(
            {
              id: t.id,
              name: t.name,
              office_id: t.office_id,
              campus_wide: !!t.campus_wide,
              form_code: t.form_code,
              keywords: t.keywords,
              retention_years: t.retention_years,
            },
            r.path,
            r.name,
          );
          results.push({ id: r.id, code: r.code, ok: true, action: t.file_id ? "replaced" : "attached" });
        } else {
          this.adoptOfficialForm({ code: r.code }, r.path, r.name);
          results.push({ id: r.id, code: r.code, ok: true, action: "created" });
        }
      } catch (e) {
        results.push({ id: r.id, code: r.code, ok: false, error: e.message });
      }
    }
    const count = (a) => results.filter((x) => x.action === a).length;
    if (results.some((x) => x.ok))
      this.audit(
        "Blank forms imported",
        `${count("created")} templates created, ${count("attached")} forms attached, ${count("replaced")} replaced`,
      );
    return results;
  },
};

const normalCode = (c) => String(c || "").toUpperCase().replace(/\s+/g, "");
const clean = (s) => String(s || "").replace(/\s+/g, " ").trim().slice(0, 200);
const VALID_CODE = /^(F|SP|M)-[A-Z]{2,4}-[A-Z]{2,5}-\d{1,4}$/;
// A form is from BISU only if it says so (header, title or footer).
const BISU_TEXT = /bohol\s+island\s+state\s+university|\bBISU\b/i;
const saysBisu = (text) => BISU_TEXT.test(`${text.header || ""}\n${text.body || ""}\n${text.footer || ""}`);
const keywordsOf = (name) =>
  [...new Set(String(name || "").toLowerCase().replace(/[^a-z0-9 ]+/g, " ").split(/\s+/).filter((w) => w.length > 3))].join(", ");
const MAX_IMPORT = 2000;
const EDITABLE = new Set([".docx", ".xlsx", ".pptx"]);
/** Files in a folder and its subfolders (no hidden files or Office lock files). */
function listFolder(folder, extensions, depth = 0, base = folder, out = []) {
  if (depth > 6 || out.length > MAX_IMPORT) return out;
  let entries;
  try {
    entries = fs.readdirSync(folder, { withFileTypes: true });
  } catch {
    return out;
  }
  for (const e of entries.sort((a, b) => a.name.localeCompare(b.name))) {
    if (e.name.startsWith(".") || e.name.startsWith("~$")) continue;
    const full = path.join(folder, e.name);
    if (e.isDirectory()) listFolder(full, extensions, depth + 1, base, out);
    else if (e.isFile() && extensions.has(path.extname(e.name).toLowerCase())) {
      const size = fs.statSync(full).size;
      if (size > 0 && size <= 100 * 1024 * 1024) out.push({ path: full, rel: path.relative(base, full), size });
    }
  }
  return out;
}

module.exports = { content, migrateContent, ftsQuery };
