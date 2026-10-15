const http = require("node:http");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const { randomBytes, randomUUID } = require("node:crypto");
const { pipeline } = require("node:stream/promises");
const { Transform } = require("node:stream");
const { allowedExtensions } = require("./store.cjs");
const MAX_FILE = 100 * 1024 * 1024;
const SESSION_AGE = 8 * 60 * 60 * 1000;
const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".webp": "image/webp",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".pdf": "application/pdf",
  ".txt": "text/plain; charset=utf-8",
  ".csv": "text/csv; charset=utf-8",
  ".ico": "image/x-icon",
};
const ACTIONS = new Set([
  "state",
  "previewTemplate",
  "details",
  "updateDocument",
  "createDocument",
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
const FILE_ACTIONS = new Set([
  "createDocument",
  "addRevision",
  "saveTemplate",
  "analyzeFile",
  "templateFields",
  "checkFormCode",
  "analyzeTemplateFile",
  "adoptOfficialForm",
]);
// Reads an uploaded file without discarding it (it is filed afterwards).
const PEEK_ACTIONS = new Set([
  "analyzeFile",
  "templateFields",
  "checkFormCode",
  "analyzeTemplateFile",
]);
// Templates must carry a readable blank form showing their code.
const TEMPLATE_ACTIONS = new Set(["saveTemplate", "adoptOfficialForm"]);
// Blank forms imported from a browser, per batch (request size limit).
const MAX_IMPORT_UPLOADS = 500;
// Filing under a template checks the form code and fills the template.
const CHECKED_ACTIONS = new Set(["createDocument", "addRevision", "updateDocument"]);
function networkAddresses(port) {
  return Object.entries(os.networkInterfaces()).flatMap(([adapter, entries]) =>
    (entries || [])
      .filter(
        (n) =>
          n.family === "IPv4" &&
          !n.internal &&
          !n.address.startsWith("169.254."),
      )
      .map((n) => ({
        adapter,
        address: n.address,
        url: `http://${n.address}:${port}`,
      })),
  );
}
function scopedStore(store, userId = null) {
  // Each request has its own identity. Business rules and the single synchronous
  // SQLite connection are shared; the desktop login is never changed by HTTP.
  const scoped = Object.create(store);
  scoped.userId = userId;
  return scoped;
}
class Portal {
  constructor(getStore, dist, options = {}) {
    this.getStore = getStore;
    this.dist = path.resolve(dist);
    this.server = null;
    this.sessions = new Map();
    this.uploads = new Map();
    this.importPlans = new Map();
    // Phone scan hand-offs: token -> { owner, userId, label, status, file }.
    this.handoffs = new Map();
    this.attempts = new Map();
    this.temp = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-portal-"));
    this.error = null;
    this.port = options.port ?? 4377;
    this.host = options.host || "0.0.0.0";
    this.generation = 0;
    this.inflight = 0;
    // Reports as PDF are printed by the desktop app's Chromium (main.cjs).
    this.renderPdf = options.renderPdf || null;
  }
  status() {
    this.sweep();
    return {
      running: !!this.server?.listening,
      port: this.port,
      localUrl: `http://localhost:${this.port}`,
      addresses: networkAddresses(this.port),
      sessions: this.sessions.size,
      error: this.error,
    };
  }
  async start(port = this.port) {
    if (this.server?.listening) return this.status();
    if (!Number.isInteger(port) || port < 0 || port > 65535)
      throw new Error("Choose a valid server port.");
    const server = http.createServer(
      { requestTimeout: 600000, headersTimeout: 15000, maxHeaderSize: 16384 },
      (req, res) => this.handle(req, res),
    );
    server.maxRequestsPerSocket = 1000;
    try {
      await new Promise((resolve, reject) => {
        server.once("error", reject);
        server.listen(port, this.host, () => {
          server.removeListener("error", reject);
          resolve();
        });
      });
    } catch (e) {
      this.error =
        e.code === "EADDRINUSE"
          ? `Port ${port} is already in use. Choose another port.`
          : `Unable to start portal: ${e.message}`;
      throw new Error(this.error);
    }
    this.server = server;
    this.port = server.address().port;
    this.error = null;
    server.on("error", (e) => {
      this.error = e.message;
    });
    this.cleanup = setInterval(() => this.sweep(), 60000);
    this.cleanup.unref();
    return this.status();
  }
  invalidate() {
    this.generation++;
    this.sessions.clear();
    for (const [key] of this.uploads) this.discardUpload(key);
  }
  async stop() {
    clearInterval(this.cleanup);
    this.invalidate();
    if (this.server) {
      const s = this.server;
      this.server = null;
      const closed = new Promise((resolve) => s.close(resolve));
      s.closeAllConnections();
      await closed;
    }
    return this.status();
  }
  /**
   * A phone scan hand-off: a computer shows a QR code with this link; the
   * phone opens it without signing in, scans the pages, and the PDF becomes
   * the file of the form on the computer. One upload, for 20 minutes.
   * `owner` is "desktop" or the computer's browser session.
   */
  createHandoff({ owner, userId, label, base }) {
    this.sweep();
    if (!this.server?.listening)
      throw new Error(
        "Turn on the office web portal (Office web portal page) so a phone can connect.",
      );
    if ([...this.handoffs.values()].filter((h) => h.owner === owner).length >= 5)
      for (const [key, h] of this.handoffs) if (h.owner === owner) this.handoffs.delete(key);
    const token = randomBytes(24).toString("base64url");
    const expires = Date.now() + 20 * 60000;
    this.handoffs.set(token, { owner, userId, label: String(label || "").slice(0, 120), status: "waiting", file: null, expires });
    const root = base || this.status().addresses[0]?.url || this.status().localUrl;
    return { token, url: `${root}/?scan=${token}`, expires: new Date(expires).toISOString(), lan: !!this.status().addresses.length };
  }
  handoffFor(token, owner) {
    const h = this.handoffs.get(token);
    if (!h || h.expires < Date.now() || (owner !== undefined && h.owner !== owner))
      throw new Error("This scan link has expired. Show a new QR code.");
    return h;
  }
  /** What the computer sees: waiting, opened (phone connected), ready. */
  handoffStatus(token, owner) {
    const h = this.handoffFor(token, owner);
    return { status: h.status, file: h.file, path: h.file ? this.uploads.get(h.file.token)?.path : null };
  }
  discardUpload(token) {
    const file = this.uploads.get(token);
    if (file) {
      try {
        fs.unlinkSync(file.path);
      } catch {}
      this.uploads.delete(token);
    }
  }
  sweep() {
    const time = Date.now();
    for (const [key, s] of this.sessions)
      if (s.expires < time) this.sessions.delete(key);
    for (const [key, u] of this.uploads)
      if (u.expires < time || (!u.desktop && !this.sessions.has(u.session)))
        this.discardUpload(key);
    for (const [key, h] of this.handoffs)
      if (h.expires < time) this.handoffs.delete(key);
    for (const [key, a] of this.attempts)
      if (a.until < time) this.attempts.delete(key);
  }
  json(res, value, status = 200) {
    res.writeHead(status, {
      "Content-Type": "application/json; charset=utf-8",
      "Cache-Control": "no-store",
    });
    res.end(JSON.stringify(value));
  }
  token(req) {
    return (req.headers.cookie || "")
      .split(";")
      .map((v) => v.trim())
      .find((v) => v.startsWith("bisu_session="))
      ?.slice(13);
  }
  auth(req) {
    const key = this.token(req);
    const s = this.sessions.get(key);
    if (!s || s.expires < Date.now())
      throw new Error("Your session has expired. Please sign in again.");
    const store = scopedStore(this.getStore(), s.userId);
    const current = store.one(
      "SELECT password,active FROM users WHERE id=?",
      s.userId,
    );
    if (!current?.active || current.password !== s.password) {
      this.sessions.delete(key);
      throw new Error("Your account changed. Please sign in again.");
    }
    store.me();
    return { key, session: s, store };
  }
  async body(req, max = 30000) {
    const parts = [];
    let size = 0;
    for await (const part of req) {
      size += part.length;
      if (size > max) throw new Error("The request is too large.");
      parts.push(part);
    }
    return Buffer.concat(parts).toString("utf8");
  }
  trustedHost(req) {
    const host = (req.headers.host || "").toLowerCase();
    return [
      `localhost:${this.port}`,
      `127.0.0.1:${this.port}`,
      ...networkAddresses(this.port).map((n) => `${n.address}:${this.port}`),
    ].includes(host);
  }
  async handle(req, res) {
    res.setHeader("X-Content-Type-Options", "nosniff");
    res.setHeader("X-Frame-Options", "SAMEORIGIN");
    res.setHeader("Referrer-Policy", "same-origin");
    res.setHeader(
      "Content-Security-Policy",
      "default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; connect-src 'self'; frame-src 'self' blob:; worker-src 'self' blob:; object-src 'none'; base-uri 'none'; form-action 'self'; frame-ancestors 'self'",
    );
    try {
      if (!this.trustedHost(req))
        return this.json(
          res,
          { ok: false, error: "Unrecognized server address." },
          403,
        );
      const url = new URL(req.url, `http://${req.headers.host}`);
      if (url.pathname.startsWith("/api/")) {
        res.setHeader("Cache-Control", "no-store");
        if (req.headers["sec-fetch-site"] === "cross-site")
          return this.json(
            res,
            { ok: false, error: "Cross-site requests are not allowed." },
            403,
          );
        if (
          req.method === "POST" &&
          (req.headers.origin !== `http://${req.headers.host}` ||
            req.headers["x-dms-request"] !== "1")
        )
          return this.json(
            res,
            { ok: false, error: "Open this request from the office portal." },
            403,
          );
        if (req.method === "GET" && url.pathname === "/api/events") {
          this.auth(req);
          res.writeHead(200, {
            "Content-Type": "text/event-stream",
            "Cache-Control": "no-store",
            Connection: "keep-alive",
          });
          let last = "";
          const update = () => {
            try {
              const { store } = this.auth(req);
              const revision = String(
                store.one("SELECT COALESCE(MAX(rowid),0) n FROM audit").n,
              );
              if (revision !== last) {
                res.write(`data: ${revision}\n\n`);
                last = revision;
              } else res.write(": heartbeat\n\n");
            } catch {
              res.end();
            }
          };
          update();
          const timer = setInterval(update, 1000);
          res.on("close", () => clearInterval(timer));
          return;
        }
        if (req.method === "POST" && url.pathname === "/api/call") {
          if (!req.headers["content-type"]?.startsWith("application/json"))
            throw new Error("Expected JSON form data.");
          const { action, payload: p = {} } = JSON.parse(await this.body(req, 120000));
          if (!p || typeof p !== "object" || Array.isArray(p))
            throw new Error("Invalid form data.");
          if (action === "bootstrap") {
            let user = null;
            try {
              user = this.auth(req).store.me();
            } catch {}
            return this.json(res, {
              ok: true,
              value: {
                needsSetup: false,
                serverNeedsSetup: this.getStore().bootstrap().needsSetup,
                user,
                offices: this.getStore().all(
                  "SELECT id,code,name FROM offices ORDER BY name",
                ),
              },
            });
          }
          if (action === "login" || action === "register") {
            if (this.getStore().bootstrap().needsSetup)
              throw new Error(
                "The Document Control Officer must set up the desktop server first.",
              );
            const ip = req.socket.remoteAddress;
            this.sweep();
            const attempt = this.attempts.get(ip);
            if (attempt?.count >= 12)
              throw new Error(
                "Too many sign-in attempts. Try again in one minute.",
              );
            this.attempts.set(ip, {
              count: (attempt?.count || 0) + 1,
              until: attempt?.until || Date.now() + 60000,
            });
            const store = scopedStore(this.getStore());
            if (action === "register")
              return this.json(res, { ok: true, value: store.register(p) });
            const user = store.login(p);
            this.sweep();
            if (this.sessions.size >= 200)
              throw new Error(
                "The portal is at capacity. Ask an administrator to close unused sessions.",
              );
            const old = this.token(req);
            if (old) this.sessions.delete(old);
            const key = randomBytes(32).toString("hex");
            this.sessions.set(key, {
              userId: user.id,
              password: store.one(
                "SELECT password FROM users WHERE id=?",
                user.id,
              ).password,
              expires: Date.now() + SESSION_AGE,
            });
            res.setHeader(
              "Set-Cookie",
              `bisu_session=${key}; HttpOnly; SameSite=Strict; Path=/; Max-Age=${SESSION_AGE / 1000}`,
            );
            return this.json(res, { ok: true, value: user });
          }
          const { key, store, session } = this.auth(req);
          if (action === "logout") {
            store.logout();
            this.sessions.delete(key);
            this.sweep();
            res.setHeader(
              "Set-Cookie",
              "bisu_session=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0",
            );
            return this.json(res, { ok: true });
          }
          if (action === "createScanHandoff") {
            const { session } = this.auth(req);
            return this.json(res, {
              ok: true,
              value: this.createHandoff({
                owner: key,
                userId: session.userId,
                label: p.label,
                base: req.headers.host && !/^(localhost|127\.)/.test(req.headers.host) ? `http://${req.headers.host}` : null,
              }),
            });
          }
          if (action === "scanHandoffStatus") {
            this.auth(req);
            const { status, file } = this.handoffStatus(p.token, key);
            return this.json(res, { ok: true, value: { status, file } });
          }
          // Bulk blank-form import from a browser (DCO). The plan, with the
          // uploaded files' paths, stays on the server for this session.
          if (action === "importUploadedForms") {
            const tokens = Array.isArray(p.tokens) ? p.tokens : [];
            if (tokens.length > MAX_IMPORT_UPLOADS)
              throw new Error(`Import up to ${MAX_IMPORT_UPLOADS} files at a time.`);
            const files = tokens.map((t) => {
              const f = this.uploads.get(t);
              if (!f || f.session !== key || f.expires < Date.now())
                throw new Error("Choose the files again.");
              return { path: f.path, name: f.name, rel: f.name, size: fs.statSync(f.path).size };
            });
            const rows = await store.scanFormFiles(files);
            const plan = randomUUID();
            const previous = this.importPlans.get(key);
            if (previous) for (const t of previous.tokens) if (!tokens.includes(t)) this.discardUpload(t);
            this.importPlans.set(key, { plan, rows, tokens });
            return this.json(res, {
              ok: true,
              value: {
                token: plan,
                folder: `${files.length} uploaded file${files.length === 1 ? "" : "s"}`,
                rows: rows.map((r) => ({ ...r, path: undefined })),
              },
            });
          }
          if (action === "applyUploadedForms") {
            const saved = this.importPlans.get(key);
            if (!saved || saved.plan !== p.token) throw new Error("Choose the files again.");
            const chosen = new Set((Array.isArray(p.ids) ? p.ids : []).map(Number));
            try {
              return this.json(res, {
                ok: true,
                value: store.applyBlankForms(saved.rows.filter((r) => chosen.has(r.id))),
              });
            } finally {
              this.importPlans.delete(key);
              for (const t of saved.tokens) this.discardUpload(t);
            }
          }
          if (!ACTIONS.has(action))
            return this.json(
              res,
              {
                ok: false,
                error: "This action is available only on the desktop server.",
              },
              403,
            );
          let file;
          if (FILE_ACTIONS.has(action) && p.fileToken) {
            file = this.uploads.get(p.fileToken);
            if (!file || file.session !== key || file.expires < Date.now())
              throw new Error("Choose your file again.");
          }
          const args = FILE_ACTIONS.has(action) ? [file?.path, file?.name] : [];
          const result = CHECKED_ACTIONS.has(action)
            ? await store.fileWithChecks(action, p, ...args)
            : TEMPLATE_ACTIONS.has(action)
              ? await store.templateWithChecks(action, p, ...args)
              : await store[action](p, ...args);
          if (file && !PEEK_ACTIONS.has(action)) this.discardUpload(p.fileToken);
          if (action === "changePassword")
            session.password = store.one(
              "SELECT password FROM users WHERE id=?",
              session.userId,
            ).password;
          if (action === "state") {
            result.storage.root = null;
            result.activity = result.activity.filter(
              (a) =>
                !["Backup created", "Workspace restored"].includes(a.action),
            );
          }
          return this.json(res, { ok: true, value: result });
        }
        if (req.method === "POST" && url.pathname === "/api/upload") {
          // From a phone through a scan hand-off, or from a signed-in browser.
          const handoffToken = req.headers["x-dms-handoff"];
          const handoff = handoffToken ? this.handoffFor(handoffToken) : null;
          if (handoff?.file) throw new Error("This scan was already sent. Show a new QR code to scan again.");
          const key = handoff ? (handoff.owner === "desktop" ? null : handoff.owner) : this.auth(req).key;
          this.sweep();
          if (this.inflight >= 8 || this.uploads.size >= 40)
            throw new Error(
              "The server is handling several uploads. Try again shortly.",
            );
          const length =
            req.headers["content-length"] === undefined
              ? null
              : Number(req.headers["content-length"]);
          if (
            length !== null &&
            (!Number.isFinite(length) || length < 1 || length > MAX_FILE)
          )
            throw new Error("Choose a nonempty file up to 100 MB.");
          const name = decodeURIComponent(req.headers["x-file-name"] || "");
          if (
            !name ||
            name.length > 240 ||
            /[\\/\x00-\x1f]/.test(name) ||
            !allowedExtensions.has(path.extname(name).toLowerCase())
          )
            throw new Error("Choose a supported document file.");
          const token = randomUUID();
          const target = path.join(
            this.temp,
            token + path.extname(name).toLowerCase(),
          );
          let received = 0;
          const generation = this.generation;
          this.inflight++;
          try {
            await pipeline(
              req,
              new Transform({
                transform(chunk, _encoding, callback) {
                  received += chunk.length;
                  callback(
                    received > MAX_FILE
                      ? new Error("The file exceeds 100 MB.")
                      : null,
                    chunk,
                  );
                },
              }),
              fs.createWriteStream(target, { flags: "wx" }),
            );
            if (handoff) this.handoffFor(handoffToken);
            else this.auth(req);
            if (generation !== this.generation || !received)
              throw new Error("The server restarted. Select the file again.");
            this.uploads.set(token, {
              path: target,
              name,
              session: key,
              desktop: handoff?.owner === "desktop",
              expires: Date.now() + 3600000,
            });
            if (handoff) {
              handoff.file = { token, name, size: received };
              handoff.status = "ready";
            }
            return this.json(res, {
              ok: true,
              value: { token, name, size: received },
            });
          } catch (e) {
            try {
              fs.unlinkSync(target);
            } catch {}
            throw e;
          } finally {
            this.inflight--;
          }
        }
        if (req.method === "GET" && url.pathname === "/api/handoff") {
          const h = this.handoffFor(url.searchParams.get("token"));
          if (h.status === "waiting") h.status = "opened";
          const who = this.getStore().one("SELECT name FROM users WHERE id=?", h.userId);
          return this.json(res, {
            ok: true,
            value: { label: h.label, name: who?.name || "", sent: !!h.file, expires: new Date(h.expires).toISOString() },
          });
        }
        // Previews of uploaded files before they are saved (owner only).
        if (req.method === "GET" && url.pathname === "/api/pending") {
          this.auth(req);
          const key = this.token(req);
          const file = this.uploads.get(url.searchParams.get("token"));
          if (!file || file.session !== key || file.expires < Date.now())
            throw new Error("Choose the file again.");
          return this.sendFile(res, file.path, file.name, false);
        }
        if (req.method === "GET" && url.pathname === "/api/import-file") {
          this.auth(req);
          const saved = this.importPlans.get(this.token(req));
          const row =
            saved &&
            saved.plan === url.searchParams.get("plan") &&
            saved.rows.find((r) => r.id === Number(url.searchParams.get("id")));
          if (!row) throw new Error("Choose the files again.");
          return this.sendFile(res, row.path, row.name, false);
        }
        if (req.method === "GET" && url.pathname === "/api/file") {
          const { store } = this.auth(req);
          const documentId = url.searchParams.get("id");
          const file = store.fileFor(
            documentId,
            url.searchParams.get("revision") || undefined,
          );
          if (!fs.existsSync(file.path))
            throw new Error("The document file is missing. Contact the DCO.");
          store.markOpened(documentId);
          return this.sendFile(
            res,
            file.path,
            file.original_name,
            url.searchParams.get("download") === "1",
          );
        }
        if (req.method === "GET" && url.pathname === "/api/template") {
          const { store } = this.auth(req);
          const file = store.templateFile(url.searchParams.get("id"));
          return this.sendFile(res, file.path, file.original_name, true);
        }
        if (req.method === "GET" && url.pathname === "/api/report") {
          const { store } = this.auth(req);
          let params = {};
          try {
            params = JSON.parse(url.searchParams.get("params") || "{}");
          } catch {
            throw new Error("Choose the report again.");
          }
          const format = url.searchParams.get("format") === "xlsx" ? "xlsx" : "pdf";
          const preview = store.reportPreview(params);
          let body;
          if (format === "xlsx") body = (await store.reportXlsx(params)).buffer;
          else if (this.renderPdf) body = await this.renderPdf(preview.html, { landscape: preview.landscape, title: preview.title });
          else throw new Error("PDF reports are made by the main server app.");
          store.audit("Report exported", `${preview.title} · ${format === "pdf" ? "PDF" : "Excel"}`);
          const name = `${preview.filename}.${format}`;
          res.writeHead(200, {
            "Content-Type": format === "pdf" ? "application/pdf" : "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            "Content-Length": body.length,
            "Content-Disposition": `attachment; filename*=UTF-8''${encodeURIComponent(name).replace(/'/g, "%27")}`,
          });
          return res.end(body);
        }
        if (req.method === "GET" && url.pathname === "/api/register") {
          const { store } = this.auth(req);
          const rows = store.listDocuments();
          const cols = [
            "code",
            "title",
            "office_name",
            "status",
            "version",
            "retention_date",
          ];
          const cell = (v) =>
            '"' +
            String(v ?? "")
              .replace(/^[=+@\-\t\r]/, "'$&")
              .replaceAll('"', '""') +
            '"';
          const csv =
            "\uFEFF" +
            [
              cols.map(cell).join(","),
              ...rows.map((row) => cols.map((c) => cell(row[c])).join(",")),
            ].join("\r\n");
          store.audit(
            "Register exported",
            `${rows.length} documents via office portal`,
          );
          res.writeHead(200, {
            "Content-Type": "text/csv; charset=utf-8",
            "Content-Disposition":
              'attachment; filename="BISU-document-register.csv"',
          });
          return res.end(csv);
        }
        return this.json(res, { ok: false, error: "Not found." }, 404);
      }
      if (req.method !== "GET" && req.method !== "HEAD")
        return this.json(res, { ok: false, error: "Method not allowed." }, 405);
      const relative =
        decodeURIComponent(url.pathname) === "/"
          ? "index.html"
          : decodeURIComponent(url.pathname).slice(1);
      const target = path.resolve(this.dist, relative);
      if (
        !target.startsWith(this.dist + path.sep) ||
        !fs.existsSync(target) ||
        !fs.statSync(target).isFile()
      )
        return this.json(res, { ok: false, error: "Not found." }, 404);
      res.setHeader("Cache-Control", "no-cache");
      res.setHeader(
        "Content-Type",
        MIME[path.extname(target)] || "application/octet-stream",
      );
      if (req.method === "HEAD") return res.end();
      fs.createReadStream(target)
        .on("error", () => res.destroy())
        .pipe(res);
    } catch (e) {
      if (res.headersSent || res.destroyed) return;
      const message = e.message.includes("UNIQUE constraint")
        ? "This email, office code, or form code is already in use."
        : e.message;
      const auth = /sign in|session has expired|account changed/i.test(message);
      this.json(res, { ok: false, error: message }, auth ? 401 : 400);
    }
  }
  sendFile(res, file, name, attachment = false) {
    const stat = fs.statSync(file);
    const encoded = encodeURIComponent(name).replace(/'/g, "%27");
    res.writeHead(200, {
      "Content-Type": MIME[path.extname(file)] || "application/octet-stream",
      "Content-Length": stat.size,
      "Content-Disposition": `${attachment ? "attachment" : "inline"}; filename*=UTF-8''${encoded}`,
    });
    fs.createReadStream(file)
      .on("error", () => res.destroy())
      .pipe(res);
  }
}
module.exports = { Portal, scopedStore, networkAddresses };
