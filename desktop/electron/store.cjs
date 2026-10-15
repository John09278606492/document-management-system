const { DatabaseSync } = require("node:sqlite");

const {
  randomUUID,

  randomBytes,

  scryptSync,

  timingSafeEqual,

  createHash,
} = require("node:crypto");

const fs = require("node:fs");

const path = require("node:path");
const { maintenance, driveInfo } = require("./maintenance.cjs");
const { content, migrateContent } = require("./content.cjs");
const { review, migrateReview } = require("./review.cjs");
const { reports } = require("./reports.cjs");

const offices = require("./offices.json");

const now = () => new Date().toISOString();

const id = () => randomUUID();

const allowedExtensions = new Set([
  ".pdf",

  ".docx",

  ".xlsx",

  ".pptx",

  ".txt",

  ".csv",

  ".png",

  ".jpg",

  ".jpeg",

  ".webp",
]);

// Consistent formatting of names, titles and codes (see format.mjs).
const fmt = require("./format.mjs");

function required(value, label, max = 200) {
  if (typeof value !== "string" || !value.trim() || value.trim().length > max)
    throw new Error(`${label} is required (up to ${max} characters).`);

  return value.trim();
}

function years(value) {
  const n = Number(value);

  if (!Number.isInteger(n) || n < 1 || n > 100)
    throw new Error("Retention must be between 1 and 100 years.");

  return n;
}

function passwordHash(password, salt = randomBytes(16).toString("hex")) {
  required(password, "Password", 128);

  if (password.length < 10)
    throw new Error("Use a password with at least 10 characters.");

  return `${salt}:${scryptSync(password, salt, 64).toString("hex")}`;
}

function passwordMatches(password, stored) {
  if (typeof password !== "string" || password.length > 128) return false;

  const [salt, hash] = stored.split(":");

  return timingSafeEqual(
    Buffer.from(hash, "hex"),

    scryptSync(password, salt, 64),
  );
}

function dateAfter(date, period) {
  const d = new Date(date);

  const month = d.getUTCMonth();

  d.setUTCFullYear(d.getUTCFullYear() + period);

  if (d.getUTCMonth() !== month) d.setUTCDate(0);

  return d.toISOString().slice(0, 10);
}

class Store {
  constructor(root) {
    this.root = root;

    this.userId = null;

    this.failures = new Map();

    fs.mkdirSync(path.join(root, "files"), { recursive: true });

    this.db = new DatabaseSync(path.join(root, "dms.sqlite"));

    this.db
      .exec(`PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000;

      CREATE TABLE IF NOT EXISTS offices (id TEXT PRIMARY KEY, code TEXT UNIQUE NOT NULL, name TEXT NOT NULL, cluster TEXT NOT NULL, retention_years INTEGER NOT NULL DEFAULT 5);

      CREATE TABLE IF NOT EXISTS users (id TEXT PRIMARY KEY, name TEXT NOT NULL, email TEXT UNIQUE NOT NULL COLLATE NOCASE, password TEXT NOT NULL, role TEXT NOT NULL CHECK(role IN ('super_admin','admin','staff')), office_id TEXT REFERENCES offices(id), active INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL);

      CREATE TABLE IF NOT EXISTS templates (id TEXT PRIMARY KEY, name TEXT NOT NULL, office_id TEXT NOT NULL REFERENCES offices(id), form_code TEXT NOT NULL, keywords TEXT NOT NULL DEFAULT '', retention_years INTEGER NOT NULL, file_id TEXT REFERENCES files(id), UNIQUE(form_code));

      CREATE TABLE IF NOT EXISTS files (id TEXT PRIMARY KEY, original_name TEXT NOT NULL, stored_name TEXT UNIQUE NOT NULL, size INTEGER NOT NULL, sha256 TEXT NOT NULL);

      CREATE TABLE IF NOT EXISTS sequences (prefix TEXT PRIMARY KEY, value INTEGER NOT NULL);

      CREATE TABLE IF NOT EXISTS documents (id TEXT PRIMARY KEY, code TEXT UNIQUE NOT NULL, title TEXT NOT NULL, description TEXT NOT NULL DEFAULT '', office_id TEXT NOT NULL REFERENCES offices(id), template_id TEXT REFERENCES templates(id), status TEXT NOT NULL CHECK(status IN ('pending','approved','rejected','archived')), retention_date TEXT NOT NULL, created_by TEXT NOT NULL REFERENCES users(id), created_at TEXT NOT NULL, updated_at TEXT NOT NULL, destination_id TEXT REFERENCES offices(id), destination_opened_at TEXT, archived_from TEXT);

      CREATE TABLE IF NOT EXISTS revisions (id TEXT PRIMARY KEY, document_id TEXT NOT NULL REFERENCES documents(id), version INTEGER NOT NULL, file_id TEXT NOT NULL REFERENCES files(id), note TEXT NOT NULL DEFAULT '', created_by TEXT NOT NULL REFERENCES users(id), created_at TEXT NOT NULL, UNIQUE(document_id,version));

      CREATE TABLE IF NOT EXISTS requests (id TEXT PRIMARY KEY, title TEXT NOT NULL, description TEXT NOT NULL, target_office_id TEXT REFERENCES offices(id), created_by TEXT NOT NULL REFERENCES users(id), due_date TEXT, status TEXT NOT NULL DEFAULT 'pending' CHECK(status IN ('pending','fulfilled')), document_id TEXT REFERENCES documents(id), created_at TEXT NOT NULL, fulfilled_at TEXT);

      CREATE TABLE IF NOT EXISTS audit (id TEXT PRIMARY KEY, actor_id TEXT REFERENCES users(id), action TEXT NOT NULL, detail TEXT NOT NULL, document_id TEXT, created_at TEXT NOT NULL);

      CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value TEXT NOT NULL);

      CREATE INDEX IF NOT EXISTS documents_office ON documents(office_id);

      CREATE INDEX IF NOT EXISTS revisions_document ON revisions(document_id,version);

      PRAGMA user_version=1;`);

    // Full-text index of document contents and detected form codes.
    migrateContent(this.db, (table) =>
      this.all(`PRAGMA table_info(${table})`).map((c) => c.name),
    );

    // Official forms the DCO added or updated from uploaded files.
    this.refreshOfficialForms();

    // Requested changes for documents sent back for revision.
    migrateReview(this.db);

    // When each document entered the archive (for the clean-up period).
    if (
      !this.all("PRAGMA table_info(documents)").some(
        (c) => c.name === "archived_at",
      )
    ) {
      this.db.exec("ALTER TABLE documents ADD COLUMN archived_at TEXT");
      // Existing archived documents: the last update is when they were archived.
      this.db.exec(
        "UPDATE documents SET archived_at=updated_at WHERE status='archived'",
      );
    }

    // Campus-wide templates: one DCO-managed form every office can use.
    if (
      !this.all("PRAGMA table_info(templates)").some(
        (c) => c.name === "campus_wide",
      )
    )
      this.db.exec(
        "ALTER TABLE templates ADD COLUMN campus_wide INTEGER NOT NULL DEFAULT 0",
      );

    if (
      !this.all("PRAGMA table_info(users)").some(
        (c) => c.name === "approval_status",
      )
    )
      this.db.exec(
        "ALTER TABLE users ADD COLUMN approval_status TEXT NOT NULL DEFAULT 'approved'",
      );

    if (
      !this.all("PRAGMA table_info(requests)").some(
        (c) => c.name === "requester_office_id",
      )
    ) {
      if (this.one("SELECT id FROM users LIMIT 1"))
        this.db
          .prepare("VACUUM INTO ?")
          .run(
            path.join(
              path.dirname(this.root),
              `before-workflow-upgrade-${id()}.sqlite`,
            ),
          );
      this.db.exec(
        "ALTER TABLE requests ADD COLUMN requester_office_id TEXT REFERENCES offices(id)",
      );
      this.db.exec(
        "UPDATE requests SET requester_office_id=(SELECT office_id FROM users WHERE users.id=requests.created_by)",
      );
    }
    this.db.exec(`CREATE TABLE IF NOT EXISTS document_shares (
      document_id TEXT NOT NULL REFERENCES documents(id), office_id TEXT NOT NULL REFERENCES offices(id),
      sent_at TEXT NOT NULL, opened_at TEXT, PRIMARY KEY(document_id,office_id));
      INSERT OR IGNORE INTO document_shares SELECT id,destination_id,updated_at,destination_opened_at FROM documents WHERE destination_id IS NOT NULL;
      INSERT OR IGNORE INTO document_shares SELECT document_id,requester_office_id,COALESCE(fulfilled_at,created_at),NULL FROM requests WHERE status='fulfilled' AND document_id IS NOT NULL AND requester_office_id IS NOT NULL;`);
    const insert = this.db.prepare(
      "INSERT OR IGNORE INTO offices(id,code,name,cluster) VALUES(?,?,?,?)",
    );

    for (const o of offices) insert.run(o.code, o.code, o.name, o.cluster);
  }

  close() {
    this.closed = true;
    this.db.close();
  }

  all(sql, ...args) {
    return this.db.prepare(sql).all(...args);
  }

  one(sql, ...args) {
    return this.db.prepare(sql).get(...args);
  }

  run(sql, ...args) {
    return this.db.prepare(sql).run(...args);
  }

  transaction(fn) {
    this.db.exec("BEGIN IMMEDIATE");

    try {
      const result = fn();

      this.db.exec("COMMIT");

      return result;
    } catch (e) {
      this.db.exec("ROLLBACK");

      throw e;
    }
  }

  audit(action, detail, documentId = null) {
    this.run(
      "INSERT INTO audit VALUES(?,?,?,?,?,?)",

      id(),

      this.userId,

      action,

      detail,

      documentId,

      now(),
    );
  }

  me() {
    const u = this.one(
      "SELECT id,name,email,role,office_id,active,approval_status FROM users WHERE id=?",

      this.userId || "",
    );

    if (!u?.active || u.approval_status !== "approved")
      throw new Error("Please sign in to continue.");

    return u;
  }

  admin() {
    const u = this.me();

    if (u.role !== "super_admin")
      throw new Error("Only the Document Control Officer can do this.");

    return u;
  }

  manager() {
    const u = this.me();

    if (u.role === "staff")
      throw new Error("An office administrator or DCO is required.");

    return u;
  }

  officeAccess(officeId) {
    const u = this.me();

    if (u.role !== "super_admin" && u.office_id !== officeId)
      throw new Error("This office is outside your access.");

    return u;
  }

  documentAccess(documentId, write = false) {
    const d = this.one(
      "SELECT * FROM documents WHERE id=?",

      required(documentId, "Document"),
    );

    if (!d) throw new Error("Document not found.");

    const u = this.me();

    if (
      u.role !== "super_admin" &&
      d.office_id !== u.office_id &&
      (write ||
        !this.one(
          "SELECT 1 FROM document_shares WHERE document_id=? AND office_id=?",
          d.id,
          u.office_id,
        ))
    )
      throw new Error("This document is outside your access.");

    return d;
  }

  bootstrap() {
    let user = null;
    if (this.userId) {
      try {
        user = this.me();
      } catch {
        this.userId = null;
      }
    }
    return { needsSetup: !this.one("SELECT id FROM users LIMIT 1"), user };
  }
  setup(p) {
    if (this.one("SELECT id FROM users LIMIT 1"))
      throw new Error("This workspace is already configured.");

    const name = fmt.personName(required(p.name, "Full name"), this.officeCodes());

    const email = this.email(p.email);

    const hash = passwordHash(p.password);

    const uid = id();

    this.transaction(() => {
      this.run(
        "INSERT INTO users(id,name,email,password,role,created_at) VALUES(?,?,?,?,?,?)",

        uid,

        name,

        email,

        hash,

        "super_admin",

        now(),
      );

      this.userId = uid;

      this.audit("Workspace created", "Local workspace initialized");
    });

    return this.me();
  }

  officeCodes() {
    return this.all("SELECT code FROM offices").map((o) => o.code);
  }

  email(value) {
    const email = fmt.email(required(value, "Email"));

    if (!/^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(email))
      throw new Error("Enter a valid email address.");

    return email;
  }

  /** A template's attached file, if this user may open it: the DCO, the
   * template's office, or anyone for a campus-wide template. */
  templateFile(templateId) {
    const user = this.me();
    const file = this.one(
      "SELECT f.*,t.office_id,t.campus_wide FROM templates t JOIN files f ON f.id=t.file_id WHERE t.id=?",
      required(templateId, "Template"),
    );
    if (
      !file ||
      (user.role !== "super_admin" &&
        !file.campus_wide &&
        user.office_id !== file.office_id)
    )
      throw new Error("Template is outside your access.");
    return { ...file, path: path.join(this.root, "files", file.stored_name) };
  }

  async previewTemplate(p) {
    return require("./preview.cjs").previewFile(this.templateFile(p.id));
  }
  register(p) {
    if (!this.one("SELECT id FROM users WHERE role='super_admin' AND active=1"))
      throw new Error("The DCO must set up the desktop server first.");

    const name = fmt.personName(required(p.name, "Full name"), this.officeCodes());

    const email = this.email(p.email);

    if (!this.one("SELECT id FROM offices WHERE id=?", p.office_id || ""))
      throw new Error("Choose your office.");

    if (this.one("SELECT id FROM users WHERE email=?", email))
      throw new Error(
        "This email is already registered. Sign in or contact the DCO.",
      );

    const hash = passwordHash(p.password);

    return this.transaction(() => {
      this.run(
        "INSERT INTO users(id,name,email,password,role,office_id,active,created_at,approval_status) VALUES(?,?,?,?,?,?,0,?,'pending')",
        id(),
        name,
        email,
        hash,
        "admin",
        p.office_id,
        now(),
      );

      this.audit("Registration requested", `${name} · ${p.office_id}`);

      return { pending: true };
    });
  }

  reviewRegistration(p) {
    this.admin();

    const user = this.one(
      "SELECT * FROM users WHERE id=?",
      required(p.id, "Account"),
    );

    if (!user || user.approval_status !== "pending")
      throw new Error("This registration is no longer pending.");

    if (!["approved", "rejected"].includes(p.decision))
      throw new Error("Choose approve or reject.");

    return this.transaction(() => {
      this.run(
        "UPDATE users SET approval_status=?,active=? WHERE id=?",
        p.decision,
        p.decision === "approved" ? 1 : 0,
        user.id,
      );

      this.audit(
        "Registration " + p.decision,
        `${user.name} · ${user.email} · ${user.office_id}`,
      );
    });
  }

  login(p) {
    const email = this.email(p.email);

    const previous = this.failures.get(email);
    const attempt =
      previous?.until && previous.until <= Date.now() ? null : previous;

    if (attempt?.until > Date.now())
      throw new Error("Too many attempts. Try again in one minute.");

    const user = this.one("SELECT * FROM users WHERE email=?", email);

    if (!user || !passwordMatches(p.password, user.password)) {
      const count = (attempt?.count || 0) + 1;

      this.failures.set(email, {
        count,

        until: count >= 5 ? Date.now() + 60000 : 0,
      });

      throw new Error("Email or password is incorrect.");
    }

    if (user.approval_status === "pending")
      throw new Error(
        "Your account is awaiting approval by the Super Admin / DCO.",
      );

    if (user.approval_status === "rejected")
      throw new Error(
        "Your registration was not approved. Contact the Super Admin / DCO.",
      );

    if (!user.active)
      throw new Error(
        "Your account is disabled. Contact the Super Admin / DCO.",
      );

    this.failures.delete(email);

    this.userId = user.id;

    this.audit("Signed in", user.name);

    return this.me();
  }

  logout() {
    try {
      if (this.userId)
        this.audit(
          "Signed out",
          this.one("SELECT name FROM users WHERE id=?", this.userId)?.name ||
            "Account",
        );
    } finally {
      this.userId = null;
    }
  }
  listDocuments() {
    const u = this.me();

    return this.all(
      `SELECT d.*, o.name office_name, o.code office_code, o.cluster, dest.code destination_code, t.name template_name, t.form_code, u.name creator_name, r.version, f.original_name, f.size, sh.office_id shared_office_id, sh.opened_at shared_opened_at, (SELECT COUNT(*) FROM revision_items ri WHERE ri.document_id=d.id AND ri.status='open') open_changes FROM documents d LEFT JOIN document_shares sh ON sh.document_id=d.id AND sh.office_id=? JOIN offices o ON o.id=d.office_id JOIN users u ON u.id=d.created_by LEFT JOIN offices dest ON dest.id=d.destination_id LEFT JOIN templates t ON t.id=d.template_id JOIN revisions r ON r.document_id=d.id AND r.version=(SELECT MAX(version) FROM revisions WHERE document_id=d.id) JOIN files f ON f.id=r.file_id ${u.role === "super_admin" ? "" : "WHERE d.office_id=? OR sh.office_id=?"} ORDER BY d.updated_at DESC`,

      u.office_id || "",
      ...(u.role === "super_admin" ? [] : [u.office_id, u.office_id]),
    );
  }

  state() {
    const u = this.me();

    return {
      user: u,

      offices: this.all("SELECT * FROM offices ORDER BY name"),

      documents: this.listDocuments(),

      templates: this.all(
        `SELECT t.*,o.code office_code, o.name office_name,f.original_name FROM templates t JOIN offices o ON o.id=t.office_id LEFT JOIN files f ON f.id=t.file_id ${u.role === "super_admin" ? "" : "WHERE t.office_id=? OR t.campus_wide=1"} ORDER BY t.campus_wide DESC, t.name`,

        ...(u.role === "super_admin" ? [] : [u.office_id]),
      ),

      requests: this.all(
        `SELECT r.*, u.name requester_name,o.code target_code,d.code document_code FROM requests r JOIN users u ON u.id=r.created_by LEFT JOIN offices o ON o.id=r.target_office_id LEFT JOIN documents d ON d.id=r.document_id ${u.role === "super_admin" ? "" : "WHERE r.target_office_id=? OR r.requester_office_id=? OR r.created_by=?"} ORDER BY r.created_at DESC`,

        ...(u.role === "super_admin" ? [] : [u.office_id, u.office_id, u.id]),
      ),

      users:
        u.role === "super_admin"
          ? this.all(
              "SELECT u.id,u.name,u.email,u.role,u.office_id,u.active,u.approval_status,u.created_at,o.code office_code FROM users u LEFT JOIN offices o ON o.id=u.office_id ORDER BY (u.approval_status='pending') DESC,u.name",
            )
          : u.role === "admin"
            ? this.all(
                "SELECT u.id,u.name,u.email,u.role,u.office_id,u.active,u.approval_status,u.created_at,o.code office_code FROM users u LEFT JOIN offices o ON o.id=u.office_id WHERE u.role='staff' AND u.office_id=? ORDER BY u.name",
                u.office_id,
              )
            : [],

      activity: this.all(
        `SELECT a.*,u.name actor_name FROM audit a LEFT JOIN users u ON u.id=a.actor_id ${u.role === "super_admin" ? "" : "WHERE a.actor_id=?"} ORDER BY a.created_at DESC LIMIT 1000`,

        ...(u.role === "super_admin" ? [] : [u.id]),
      ),

      storage: {
        root: u.role === "super_admin" ? this.root : null,

        totalBytes:
          u.role === "super_admin"
            ? this.one("SELECT COALESCE(SUM(size),0) n FROM files").n
            : null,

        lastBackup:
          (u.role === "super_admin"
            ? this.one("SELECT value FROM settings WHERE key='last_backup'")
            : null
          )?.value || null,

        usage: u.role === "super_admin" ? this.storageUsage() : null,

        // Everyone sees when the server drive is running out of space.
        drive: (() => {
          const d = driveInfo(this.root);
          return d && { level: d.level, percent: d.percent, free: d.free, root: d.root };
        })(),
      },

      maintenance:
        u.role === "super_admin" ? this.maintenanceState() : null,

      contentIndex:
        u.role === "super_admin" ? this.contentIndexStatus() : null,
    };
  }

  ingest(filePath, originalName = path.basename(filePath)) {
    const stat = fs.statSync(filePath);

    if (!stat.isFile() || stat.size > 100 * 1024 * 1024 || stat.size === 0)
      throw new Error("Choose a nonempty file up to 100 MB.");

    this.ensureSpaceFor(stat.size);

    const ext = path.extname(filePath).toLowerCase();

    if (!allowedExtensions.has(ext))
      throw new Error(
        "Supported files: PDF, DOCX, XLSX, PPTX, TXT, CSV and images.",
      );

    const fid = id();

    const storedName = fid + ext;

    fs.copyFileSync(
      filePath,

      path.join(this.root, "files", storedName),

      fs.constants.COPYFILE_EXCL,
    );

    const sha = createHash("sha256")
      .update(fs.readFileSync(path.join(this.root, "files", storedName)))

      .digest("hex");

    this.run(
      "INSERT INTO files VALUES(?,?,?,?,?)",

      fid,

      originalName,

      storedName,

      stat.size,

      sha,
    );

    return fid;
  }

  // Remove only files created by a failed transaction, never an existing revision.

  withFiles(fn) {
    const before = new Set(fs.readdirSync(path.join(this.root, "files")));

    try {
      return this.transaction(fn);
    } catch (e) {
      for (const f of fs.readdirSync(path.join(this.root, "files")))
        if (!before.has(f)) fs.unlinkSync(path.join(this.root, "files", f));

      throw e;
    }
  }

  documentValues(p) {
    const title = fmt.sentence(required(p.title, "Document title"));

    const office = this.one(
      "SELECT * FROM offices WHERE id=?",

      required(p.office_id, "Office"),
    );

    if (!office) throw new Error("Choose an existing office.");

    this.officeAccess(office.id);

    const template = p.template_id
      ? this.one("SELECT * FROM templates WHERE id=?", p.template_id)
      : null;

    if (
      p.template_id &&
      (!template || (!template.campus_wide && template.office_id !== office.id))
    )
      throw new Error("Template must belong to the selected office.");

    const description = fmt.paragraph(p.description);

    if (description.length > 10000) throw new Error("Description is too long.");

    const date =
      p.retention_date ||
      dateAfter(now(), template?.retention_years || office.retention_years);

    if (
      !/^\d{4}-\d{2}-\d{2}$/.test(date) ||
      !Number.isFinite(Date.parse(date)) ||
      new Date(date).toISOString().slice(0, 10) !== date
    )
      throw new Error("Enter a valid retention date.");

    return { title, office, template, description, date };
  }

  // filled: { path, name } of a template filled in from this copy, prepared
  // by fileWithChecks (content.cjs) — never taken from the request.
  createDocument(p, filePath, originalName, filled = null) {
    const u = this.me();

    const v = this.documentValues(p);

    if (!filePath) throw new Error("Choose a document file first.");

    return this.withFiles(() => {
      const did = id();

      const prefix = `${v.office.code}-${new Date().getFullYear()}`;

      this.run(
        "INSERT INTO sequences VALUES(?,1) ON CONFLICT(prefix) DO UPDATE SET value=value+1",

        prefix,
      );

      const code = `${prefix}-${String(this.one("SELECT value FROM sequences WHERE prefix=?", prefix).value).padStart(4, "0")}`;

      const fid = this.ingest(filePath, originalName);

      this.run(
        "INSERT INTO documents(id,code,title,description,office_id,template_id,status,retention_date,created_by,created_at,updated_at) VALUES(?,?,?,?,?,?,?,?,?,?,?)",

        did,

        code,

        v.title,

        v.description,

        v.office.id,

        v.template?.id || null,

        "pending",

        v.date,

        u.id,

        now(),

        now(),
      );

      this.run(
        "INSERT INTO revisions(id,document_id,version,file_id,note,created_by,created_at,filled_file_id) VALUES(?,?,?,?,?,?,?,?)",

        id(),

        did,

        1,

        fid,

        "Initial filing",

        u.id,

        now(),

        filled ? this.ingest(filled.path, filled.name) : null,
      );

      this.audit("Document filed", `${code} · ${v.title}`, did);

      // Read its text afterwards (search, form code); never blocks filing.
      if (this.autoIndex) this.queueIndex(did);

      return did;
    });
  }

  updateDocument(p) {
    const d = this.documentAccess(p.id, true);

    if (d.status === "archived")
      throw new Error("Restore this document before editing.");

    const v = this.documentValues(p);

    return this.transaction(() => {
      this.run(
        "UPDATE documents SET title=?,description=?,office_id=?,template_id=?,retention_date=?,updated_at=? WHERE id=?",

        v.title,

        v.description,

        v.office.id,

        v.template?.id || null,

        v.date,

        now(),

        d.id,
      );

      this.audit("Details updated", d.code, d.id);
    });
  }

  addRevision(p, filePath, originalName, filled = null) {
    const u = this.me();

    const d = this.documentAccess(p.id, true);

    if (d.status === "archived")
      throw new Error("Restore this document before adding a revision.");

    const note = fmt.sentence(required(p.note, "Revision note", 2000));

    if (!filePath) throw new Error("Choose a revision file.");

    return this.withFiles(() => {
      const fid = this.ingest(filePath, originalName);

      const version = this.one(
        "SELECT MAX(version)+1 n FROM revisions WHERE document_id=?",

        d.id,
      ).n;

      this.run(
        "INSERT INTO revisions(id,document_id,version,file_id,note,created_by,created_at,filled_file_id) VALUES(?,?,?,?,?,?,?,?)",

        id(),

        d.id,

        version,

        fid,

        note,

        u.id,

        now(),

        filled ? this.ingest(filled.path, filled.name) : null,
      );

      this.run(
        "UPDATE documents SET status='pending',updated_at=? WHERE id=?",

        now(),

        d.id,
      );

      this.run(
        "UPDATE document_shares SET opened_at=NULL WHERE document_id=?",
        d.id,
      );
      this.run(
        "UPDATE documents SET destination_opened_at=NULL WHERE id=?",
        d.id,
      );
      this.audit("Revision added", `${d.code} · v${version} · ${note}`, d.id);
      if (this.autoIndex) this.queueIndex(d.id);
    });
  }

  details(p) {
    const d = this.documentAccess(p.id);

    return {
      ...d,

      shares: this.all(
        "SELECT s.*,o.code office_code FROM document_shares s JOIN offices o ON o.id=s.office_id WHERE s.document_id=?",
        d.id,
      ),
      revisions: this.all(
        "SELECT r.*,f.original_name,f.size,ff.original_name filled_name,ff.size filled_size,u.name author FROM revisions r JOIN files f ON f.id=r.file_id LEFT JOIN files ff ON ff.id=r.filled_file_id JOIN users u ON u.id=r.created_by WHERE document_id=? ORDER BY version DESC",

        d.id,
      ),

      revisionItems: this.revisionItemsFor(d.id),

      history: this.all(
        "SELECT a.*,u.name actor_name FROM audit a LEFT JOIN users u ON u.id=a.actor_id WHERE document_id=? ORDER BY created_at DESC",

        d.id,
      ),
    };
  }

  setStatus(p) {
    this.manager();

    const d = this.documentAccess(p.id, true);

    if (p.status === d.status) return;
    const valid = ["pending", "approved", "rejected", "archived"];

    if (!valid.includes(p.status)) throw new Error("Invalid document status.");

    if (p.status === "rejected")
      throw new Error(
        "Say what needs to be revised: use Needs revision on the document to list the changes.",
      );

    if (d.status === "archived" && p.status !== (d.archived_from || "pending"))
      throw new Error("Use Restore to restore the prior status.");

    return this.transaction(() => {
      this.run(
        "UPDATE documents SET status=?,archived_from=?,archived_at=?,updated_at=? WHERE id=?",

        p.status,

        p.status === "archived" ? d.status : null,

        p.status === "archived" ? now() : null,

        now(),

        d.id,
      );

      if (p.status === "approved") this.closeRevisionItems(d.id);

      this.audit(
        p.status === "archived"
          ? "Document archived"
          : d.status === "archived"
            ? "Document restored"
            : "Status changed",

        `${d.code} · ${p.status}`,

        d.id,
      );
    });
  }

  route(p) {
    this.manager();

    const d = this.documentAccess(p.id, true);

    if (d.status === "archived")
      throw new Error("Restore this document before routing.");

    const office = this.one("SELECT * FROM offices WHERE id=?", p.office_id);

    if (!office || office.id === d.office_id)
      throw new Error("Choose a different receiving office.");

    this.transaction(() => {
      this.run(
        "UPDATE documents SET destination_id=?,destination_opened_at=NULL,updated_at=? WHERE id=?",

        office.id,

        now(),

        d.id,
      );

      this.share(d.id, office.id);
      this.audit("Sent to office", `${d.code} → ${office.code}`, d.id);
    });
  }

  // revisionId "filled:<id>" is that revision's filled-in template.
  fileFor(documentId, revisionId) {
    const d = this.documentAccess(documentId);

    if (String(revisionId || "").startsWith("filled:")) {
      const filled = this.one(
        "SELECT f.* FROM files f JOIN revisions r ON r.filled_file_id=f.id WHERE r.id=? AND r.document_id=?",
        revisionId.slice(7),
        d.id,
      );
      if (!filled) throw new Error("File not found.");
      return { ...filled, path: path.join(this.root, "files", filled.stored_name) };
    }

    const file = revisionId
      ? this.one(
          "SELECT f.* FROM files f JOIN revisions r ON r.file_id=f.id WHERE r.id=? AND r.document_id=?",

          revisionId,

          d.id,
        )
      : this.one(
          "SELECT f.* FROM files f JOIN revisions r ON r.file_id=f.id WHERE r.document_id=? ORDER BY r.version DESC LIMIT 1",

          d.id,
        );

    if (!file) throw new Error("File not found.");

    return { ...file, path: path.join(this.root, "files", file.stored_name) };
  }

  share(documentId, officeId) {
    this.run(
      "INSERT INTO document_shares VALUES(?,?,?,NULL) ON CONFLICT(document_id,office_id) DO UPDATE SET sent_at=excluded.sent_at,opened_at=NULL",
      documentId,
      officeId,
      now(),
    );
  }
  markOpened(documentId) {
    const d = this.documentAccess(documentId),
      u = this.me();
    const share = this.one(
      "SELECT * FROM document_shares WHERE document_id=? AND office_id=?",
      d.id,
      u.office_id || "",
    );
    if (share && !share.opened_at)
      this.transaction(() => {
        this.run(
          "UPDATE document_shares SET opened_at=? WHERE document_id=? AND office_id=?",
          now(),
          d.id,
          u.office_id,
        );
        if (d.destination_id === u.office_id)
          this.run(
            "UPDATE documents SET destination_opened_at=? WHERE id=?",
            now(),
            d.id,
          );
        this.audit("Document received", d.code, d.id);
      });
  }

  saveOffice(p) {
    this.admin();

    const code = fmt.code(required(p.code, "Office code", 10));

    if (!/^[A-Z0-9]+$/.test(code))
      throw new Error("Office code must contain letters and numbers only.");

    if (!["ADF", "AQA", "RIE", "SAS"].includes(p.cluster))
      throw new Error("Choose a cluster.");

    const name = fmt.titleText(required(p.name, "Office name"), [code, ...this.officeCodes()]);

    const retention = years(p.retention_years);

    return this.transaction(() => {
      if (p.id) {
        if (!this.one("SELECT id FROM offices WHERE id=?", p.id))
          throw new Error("Office not found.");

        this.run(
          "UPDATE offices SET name=?,retention_years=? WHERE id=?",

          name,

          retention,

          p.id,
        );
      } else
        this.run(
          "INSERT INTO offices VALUES(?,?,?,?,?)",

          id(),

          code,

          name,

          p.cluster,

          retention,
        );

      this.audit("Office saved", `${code} · ${name}`);
    });
  }

  saveTemplate(p, filePath, originalName) {
    this.admin();

    const name = fmt.titleText(required(p.name, "Template name"), this.officeCodes());

    const campusWide = p.campus_wide === true || p.campus_wide === 1;

    // Campus-wide templates are owned by the Document Control Office.
    const office = this.one(
      "SELECT * FROM offices WHERE id=?",
      campusWide && this.one("SELECT id FROM offices WHERE id='DCO'")
        ? "DCO"
        : p.office_id,
    );

    if (!office) throw new Error("Choose an office.");

    const code = fmt.code(required(p.form_code, "Form code", 80));

    const retention = years(p.retention_years);

    return this.withFiles(() => {
      const existing = p.id
        ? this.one("SELECT * FROM templates WHERE id=?", p.id)
        : null;

      if (p.id && !existing) throw new Error("Template not found.");

      // Narrowing a template must not strand documents filed with it.
      if (
        existing &&
        !campusWide &&
        this.one(
          "SELECT id FROM documents WHERE template_id=? AND office_id<>? LIMIT 1",

          existing.id,

          office.id,
        )
      ) {
        throw new Error(
          existing.campus_wide
            ? "Other offices have already filed documents with this campus-wide template, so it must stay available to all offices."
            : "This template is already used by documents. Create a separate template for another office.",
        );
      }

      if (
        filePath &&
        !templateTypes.has(path.extname(originalName || filePath).toLowerCase())
      )
        throw new Error(
          "A template's blank form must be a Word (.docx), Excel (.xlsx) or PDF file.",
        );

      const fileId = filePath
        ? this.ingest(filePath, originalName)
        : existing?.file_id || null;

      if (!fileId)
        throw new Error(
          "Attach the blank form (Word, Excel or PDF) for this template.",
        );

      const tid = p.id || id();

      this.run(
        "INSERT INTO templates(id,name,office_id,form_code,keywords,retention_years,file_id,campus_wide) VALUES(?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET name=excluded.name,office_id=excluded.office_id,form_code=excluded.form_code,keywords=excluded.keywords,retention_years=excluded.retention_years,file_id=excluded.file_id,campus_wide=excluded.campus_wide",

        tid,

        name,

        office.id,

        code,

        fmt.keywords(p.keywords).slice(0, 2000),

        retention,

        fileId,

        campusWide ? 1 : 0,
      );

      this.audit(
        "Template saved",
        `${code} · ${name}${campusWide ? " · all offices" : ` · ${office.id}`}`,
      );

      return tid;
    });
  }

  saveUser(p) {
    const actor = this.manager();

    const existing = p.id
      ? this.one("SELECT * FROM users WHERE id=?", p.id)
      : null;

    if (p.id && !existing) throw new Error("User not found.");

    // Office administrators manage their own office's staff without DCO
    // involvement: the role and office are fixed server-side, and the
    // account is active (approved) as soon as it is saved.
    if (actor.role !== "super_admin") {
      if (
        existing &&
        (existing.role !== "staff" || existing.office_id !== actor.office_id)
      )
        throw new Error("You can only manage staff accounts in your office.");

      if ((p.role || "staff") !== "staff")
        throw new Error("Office administrators can only create staff accounts.");

      p = { ...p, role: "staff", office_id: actor.office_id };
    }

    const name = fmt.personName(required(p.name, "Full name"), this.officeCodes());

    const email = this.email(p.email);

    if (!["super_admin", "admin", "staff"].includes(p.role))
      throw new Error("Choose a role.");

    if (
      p.role !== "super_admin" &&
      !this.one("SELECT id FROM offices WHERE id=?", p.office_id)
    )
      throw new Error("Assign an office.");

    if (existing && existing.approval_status !== "approved")
      throw new Error("Review this registration before editing the account.");

    if (this.one("SELECT id FROM users WHERE email=? AND id<>?", email, p.id || ""))
      throw new Error("This email address is already used by another account.");

    if (
      p.id === this.userId &&
      (p.role !== "super_admin" || p.active === false)
    )
      throw new Error("You cannot disable or demote your own account.");

    const hash = p.password ? passwordHash(p.password) : existing?.password;

    if (!hash) throw new Error("Set an initial password.");

    const uid = p.id || id();

    return this.transaction(() => {
      this.run(
        "INSERT INTO users(id,name,email,password,role,office_id,active,created_at,approval_status) VALUES(?,?,?,?,?,?,?,?,'approved') ON CONFLICT(id) DO UPDATE SET name=excluded.name,email=excluded.email,password=excluded.password,role=excluded.role,office_id=excluded.office_id,active=excluded.active",

        uid,

        name,

        email,

        hash,

        p.role,

        p.role === "super_admin" ? null : p.office_id,

        p.active === false ? 0 : 1,

        existing?.created_at || now(),
      );

      this.audit(
        existing ? "User saved" : "User created",
        `${name} · ${p.role}${p.office_id ? ` · ${p.office_id}` : ""}`,
      );

      return uid;
    });
  }

  changePassword(p) {
    const u = this.me();

    if (
      !passwordMatches(
        p.current,

        this.one("SELECT password FROM users WHERE id=?", u.id).password,
      )
    )
      throw new Error("Current password is incorrect.");

    this.run(
      "UPDATE users SET password=? WHERE id=?",

      passwordHash(p.password),

      u.id,
    );

    this.audit("Password changed", u.name);
  }

  createRequest(p) {
    const u = this.manager();

    const title = fmt.sentence(required(p.title, "Request title"));

    const desc = fmt.paragraph(required(p.description, "What do you need?", 4000));

    const target = required(p.target_office_id, "Receiving office");

    if (!this.one("SELECT id FROM offices WHERE id=?", target))
      throw new Error("Choose an office.");

    if (
      p.due_date &&
      (!/^\d{4}-\d{2}-\d{2}$/.test(p.due_date) ||
        !Number.isFinite(Date.parse(p.due_date)) ||
        new Date(p.due_date).toISOString().slice(0, 10) !== p.due_date)
    )
      throw new Error("Enter a valid due date.");

    return this.transaction(() => {
      this.run(
        "INSERT INTO requests(id,title,description,target_office_id,created_by,due_date,created_at,requester_office_id) VALUES(?,?,?,?,?,?,?,?)",

        id(),

        title,

        desc,

        target,

        u.id,

        p.due_date || null,

        now(),
        u.office_id,
      );

      this.audit("Document requested", title);
    });
  }

  fulfillRequest(p) {
    const u = this.manager();

    const r = this.one("SELECT * FROM requests WHERE id=?", p.id);

    if (!r || r.status !== "pending")
      throw new Error("Pending request not found.");

    if (u.role !== "super_admin" && r.target_office_id !== u.office_id)
      throw new Error(
        "Only the receiving office or DCO can fulfill this request.",
      );

    const d = this.documentAccess(p.document_id, true);

    if (d.status === "archived") throw new Error("Choose an active document.");

    const requester = { office_id: r.requester_office_id };

    return this.transaction(() => {
      this.run(
        "UPDATE requests SET status='fulfilled',document_id=?,fulfilled_at=? WHERE id=?",

        d.id,

        now(),

        r.id,
      );

      if (requester.office_id && requester.office_id !== d.office_id)
        this.run(
          "UPDATE documents SET destination_id=?,destination_opened_at=NULL,updated_at=? WHERE id=?",

          requester.office_id,

          now(),

          d.id,
        );

      if (requester.office_id && requester.office_id !== d.office_id)
        this.share(d.id, requester.office_id);
      this.audit("Request fulfilled", `${r.title} · ${d.code}`, d.id);
    });
  }

  classify(p) {
    const u = this.me();

    const text = required(
      p.text,

      "Document title or description",

      12000,
    ).toLowerCase();

    const templates = this.all(
      `SELECT * FROM templates ${u.role === "super_admin" ? "" : "WHERE office_id=? OR campus_wide=1"}`,

      ...(u.role === "super_admin" ? [] : [u.office_id]),
    );

    // A campus-wide match keeps the filer's office (the DCO keeps whatever
    // office is already selected).
    const suggestedOffice = (t) =>
      t.campus_wide ? (u.role === "super_admin" ? null : u.office_id) : t.office_id;

    const codeMatch = templates.find((t) =>
      text.includes(t.form_code.toLowerCase()),
    );

    if (codeMatch)
      return {
        office_id: suggestedOffice(codeMatch),

        template_id: codeMatch.id,

        reason: `Matched registered form code ${codeMatch.form_code}`,
      };

    const matches = templates

      .map((t) => ({
        ...t,

        hits: t.keywords

          .toLowerCase()

          .split(",")

          .map((k) => k.trim())

          .filter((k) => k && text.includes(k)),
      }))

      .filter((t) => t.hits.length)

      .sort((a, b) => b.hits.length - a.hits.length);

    if (matches.length && !(matches[1]?.hits.length === matches[0].hits.length))
      return {
        office_id: suggestedOffice(matches[0]),

        template_id: matches[0].id,

        reason: `Matched keywords: ${matches[0].hits.join(", ")}`,
      };

    const code = text.match(
      /(?:f|sp|m)[-\s]+(adf|aqa|rie|sas)[-\s]+([a-z0-9]+)[-\s]+\d+/i,
    );

    if (code) {
      const office = this.one(
        "SELECT * FROM offices WHERE code=? AND cluster=?",

        code[2].toUpperCase(),

        code[1].toUpperCase(),
      );

      if (office && (u.role === "super_admin" || u.office_id === office.id))
        return {
          office_id: office.id,

          template_id: "",

          reason: `Matched office code ${office.code}`,
        };
    }

    return null;
  }

  backup(folder) {
    this.admin();

    return this.backupTo(folder);
  }

  /** Complete backup (database snapshot + files + manifest). No permission
   * check: used by backup() and by the desktop's scheduled backups. */
  backupTo(folder, prefix = "BISU-DMS-backup-") {
    const target = this.startBackup(folder, prefix);

    try {
      fs.cpSync(path.join(this.root, "files"), path.join(target, "files"), {
        recursive: true,
      });

      return this.finishBackup(target);
    } catch (e) {
      this.failBackup(target, e);
    }
  }

  /** Same as backupTo, but copies files without blocking the app (used for
   * scheduled backups, which run while people keep working). */
  async backupToAsync(folder, prefix = "BISU-DMS-backup-") {
    const target = this.startBackup(folder, prefix);

    try {
      await fs.promises.cp(
        path.join(this.root, "files"),
        path.join(target, "files"),
        { recursive: true },
      );

      return this.finishBackup(target);
    } catch (e) {
      this.failBackup(target, e);
    }
  }

  // Creates the backup folder and a consistent database snapshot. Stored
  // files are never modified in place, so copying them afterwards is safe.
  startBackup(folder, prefix) {
    const relative = path.relative(path.resolve(this.root), path.resolve(folder));

    if (
      !relative ||
      (!relative.startsWith(".." + path.sep) &&
        relative !== ".." &&
        !path.isAbsolute(relative))
    )
      throw new Error("Choose a backup folder outside the managed workspace.");

    const target = path.join(folder, `${prefix}${now().replace(/[:.]/g, "-")}`);

    fs.mkdirSync(target);

    try {
      this.db.prepare("VACUUM INTO ?").run(path.join(target, "dms.sqlite"));
    } catch (e) {
      this.failBackup(target, e);
    }

    return target;
  }

  finishBackup(target) {
    fs.writeFileSync(
      path.join(target, "manifest.json"),

      JSON.stringify(
        { application: "bisu-dms-desktop", version: 1, createdAt: now() },

        null,

        2,
      ),
    );

    this.run(
      "INSERT INTO settings VALUES('last_backup',?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",

      now(),
    );

    this.audit("Backup created", target);

    return target;
  }

  failBackup(target, e) {
    // Never leave a half-written backup that looks complete.
    fs.rmSync(target, { recursive: true, force: true });
    throw new Error(
      `Backup could not be completed. Choose another folder. ${e.message}`,
    );
  }
}

Object.assign(Store.prototype, maintenance, content, review, reports);

// A template is its blank form: a document offices can fill in.
const templateTypes = new Set([".docx", ".xlsx", ".pdf"]);

module.exports = { Store, allowedExtensions, templateTypes, passwordHash, dateAfter };
