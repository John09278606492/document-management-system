// Revision requests: "Needs revision" always says what to revise. Each
// requested change has a description and, optionally, where it is on the
// document (a page and a box drawn on it, or a short "where" note). The
// uploader marks which changes a new revision fixes; the reviewer accepts
// them or reopens them; approval closes the round. Mixed into Store.
const { randomUUID } = require("node:crypto");

const now = () => new Date().toISOString();
const text = (v, max) => String(v ?? "").replace(/\s+/g, " ").trim().slice(0, max);
const fraction = (v) => (Number.isFinite(Number(v)) ? Math.max(0, Math.min(1, Number(v))) : null);

function migrateReview(db) {
  db.exec(`CREATE TABLE IF NOT EXISTS revision_items (
    id TEXT PRIMARY KEY,
    document_id TEXT NOT NULL REFERENCES documents(id),
    round INTEGER NOT NULL,
    number INTEGER NOT NULL,
    text TEXT NOT NULL,
    location TEXT,
    page INTEGER, x REAL, y REAL, w REAL, h REAL,
    revision_id TEXT REFERENCES revisions(id),
    status TEXT NOT NULL CHECK(status IN ('open','resolved','accepted','waived')),
    resolution TEXT,
    resolved_revision_id TEXT REFERENCES revisions(id),
    resolved_by TEXT REFERENCES users(id),
    resolved_at TEXT,
    reopened INTEGER NOT NULL DEFAULT 0,
    created_by TEXT NOT NULL REFERENCES users(id),
    created_at TEXT NOT NULL,
    closed_at TEXT
  );
  CREATE INDEX IF NOT EXISTS revision_items_document ON revision_items(document_id, status);`);
}

const review = {
  /**
   * Sends a document back for revision with the changes it needs.
   * p: { id, items: [{ text, location?, page?, x?, y?, w?, h? }], reopen: [itemId] }
   */
  requestRevision(p) {
    const u = this.manager();
    const d = this.documentAccess(p.id, true);
    if (d.status === "archived") throw new Error("Restore this document before asking for a revision.");
    const items = (Array.isArray(p.items) ? p.items : []).slice(0, 100).map((i) => {
      const box = [i.x, i.y, i.w, i.h].map(fraction);
      const page = Number.isInteger(Number(i.page)) && Number(i.page) >= 1 && Number(i.page) <= 1000 ? Number(i.page) : null;
      return {
        text: text(i.text, 1000),
        location: text(i.location, 200) || null,
        page,
        box: page && box.every((v) => v !== null) && box[2] > 0 && box[3] > 0 ? box : null,
      };
    });
    if (items.some((i) => !i.text)) throw new Error("Describe what needs to be revised for every marked part.");
    const reopen = new Set(Array.isArray(p.reopen) ? p.reopen.map(String) : []);
    const resolved = this.all("SELECT id FROM revision_items WHERE document_id=? AND status='resolved'", d.id).map((r) => r.id);
    const reopening = resolved.filter((id) => reopen.has(id));
    const stillOpen = this.one("SELECT COUNT(*) n FROM revision_items WHERE document_id=? AND status='open'", d.id).n;
    if (!items.length && !reopening.length && !stillOpen)
      throw new Error("Add at least one change: what needs to be revised, and where.");
    const latest = this.one("SELECT id, version FROM revisions WHERE document_id=? ORDER BY version DESC LIMIT 1", d.id);
    const round = (this.one("SELECT MAX(round) r FROM revision_items WHERE document_id=?", d.id).r || 0) + 1;
    let number = this.one("SELECT MAX(number) n FROM revision_items WHERE document_id=?", d.id).n || 0;
    return this.transaction(() => {
      if (d.status !== "rejected")
        this.run("UPDATE documents SET status='rejected', archived_from=NULL, archived_at=NULL, updated_at=? WHERE id=?", now(), d.id);
      for (const i of items)
        this.run(
          "INSERT INTO revision_items(id,document_id,round,number,text,location,page,x,y,w,h,revision_id,status,created_by,created_at) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,'open',?,?)",
          randomUUID(), d.id, round, ++number, i.text, i.location, i.page,
          ...(i.box || [null, null, null, null]),
          latest?.id || null, u.id, now(),
        );
      for (const id of reopening)
        this.run("UPDATE revision_items SET status='open', reopened=reopened+1 WHERE id=? AND document_id=?", id, d.id);
      // Fixes the reviewer didn't reopen are accepted.
      this.run(
        `UPDATE revision_items SET status='accepted', closed_at=? WHERE document_id=? AND status='resolved'`,
        now(), d.id,
      );
      const parts = [];
      if (items.length) parts.push(`${items.length} change${items.length === 1 ? "" : "s"} requested`);
      if (reopening.length) parts.push(`${reopening.length} reopened`);
      this.audit("Revision requested", `${d.code} · v${latest?.version || 1} · ${parts.join(", ")}`, d.id);
      return round;
    });
  },

  /** The uploader marks which open changes a new revision fixes. */
  resolveRevisionItems(documentId, resolved) {
    const u = this.me();
    const d = this.documentAccess(documentId, true);
    const list = (Array.isArray(resolved) ? resolved : []).filter((r) => r && typeof r.id === "string");
    if (!list.length) return 0;
    const latest = this.one("SELECT id, version FROM revisions WHERE document_id=? ORDER BY version DESC LIMIT 1", d.id);
    let done = [];
    this.transaction(() => {
      for (const r of list) {
        const item = this.one("SELECT number FROM revision_items WHERE id=? AND document_id=? AND status='open'", r.id, d.id);
        if (!item) continue;
        this.run(
          "UPDATE revision_items SET status='resolved', resolution=?, resolved_revision_id=?, resolved_by=?, resolved_at=? WHERE id=?",
          text(r.note, 1000) || null, latest.id, u.id, now(), r.id,
        );
        done.push(`#${item.number}`);
      }
      if (done.length) this.audit("Revision changes addressed", `${d.code} · v${latest.version} · ${done.join(", ")}`, d.id);
    });
    return done.length;
  },

  /** Approval closes the round: fixes accepted, anything still open waived. */
  closeRevisionItems(documentId) {
    this.run("UPDATE revision_items SET status='accepted', closed_at=? WHERE document_id=? AND status='resolved'", now(), documentId);
    this.run("UPDATE revision_items SET status='waived', closed_at=? WHERE document_id=? AND status='open'", now(), documentId);
  },

  revisionItemsFor(documentId) {
    return this.all(
      `SELECT i.*, u.name author, rb.name resolver, r.version reviewed_version, rr.version resolved_version
       FROM revision_items i JOIN users u ON u.id=i.created_by LEFT JOIN users rb ON rb.id=i.resolved_by
       LEFT JOIN revisions r ON r.id=i.revision_id LEFT JOIN revisions rr ON rr.id=i.resolved_revision_id
       WHERE i.document_id=? ORDER BY i.round, i.number`,
      documentId,
    );
  },
};

module.exports = { review, migrateReview };
