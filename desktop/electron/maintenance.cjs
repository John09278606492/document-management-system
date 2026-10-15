// Workspace maintenance for the Document Control Officer:
//  - scheduled backups to a chosen folder (with catch-up and pruning),
//  - storage usage against the drive's capacity, with warning levels,
//  - permanent deletion of documents archived longer than a set period.
// Mixed into Store (see the bottom of store.cjs); methods use its database,
// permission checks and audit log.
const fs = require("node:fs");
const path = require("node:path");

const GB = 1024 ** 3;
const DAY = 86400000;
const WEEKDAYS = [0, 1, 2, 3, 4, 5, 6];
const SCHEDULED_PREFIX = "BISU-DMS-scheduled-";
// Drive levels: warn early, refuse new files only when nearly exhausted.
const WARN_PERCENT = 85;
const CRITICAL_PERCENT = 95;
const WARN_FREE = 5 * GB;
const CRITICAL_FREE = 1 * GB;
const UPLOAD_RESERVE = 256 * 1024 * 1024;

const defaults = {
  backup_enabled: "0",
  backup_frequency: "daily",
  backup_time: "18:00",
  backup_weekday: "5",
  backup_keep: "7",
  backup_folder: "",
  cleanup_amount: "5",
  cleanup_unit: "years",
};

function driveInfo(target) {
  try {
    const s = fs.statfsSync(target);
    let total = s.blocks * s.bsize;
    let free = s.bavail * s.bsize;
    // Verification only (like DMS_DATA_DIR): simulate a nearly full drive,
    // e.g. DMS_TEST_DRIVE="500000000000:12000000000" (total:free bytes).
    const simulated = process.env.DMS_TEST_DRIVE?.split(":").map(Number);
    if (simulated?.length === 2 && simulated.every(Number.isFinite))
      [total, free] = simulated;
    const used = total - free;
    const percent = total ? Math.round((used / total) * 1000) / 10 : 0;
    const level =
      percent >= CRITICAL_PERCENT || free < CRITICAL_FREE
        ? "critical"
        : percent >= WARN_PERCENT || free < WARN_FREE
          ? "warning"
          : "ok";
    return {
      total,
      free,
      used,
      percent,
      level,
      root: path.parse(path.resolve(target)).root,
    };
  } catch {
    return null;
  }
}
function fileSize(file) {
  try {
    return fs.statSync(file).size;
  } catch {
    return 0;
  }
}
// The most recent scheduled moment at or before `at` (local time).
function lastSlot(schedule, at) {
  const [h, m] = schedule.time.split(":").map(Number);
  const slot = new Date(at);
  slot.setHours(h, m, 0, 0);
  if (schedule.frequency === "weekly") {
    slot.setDate(slot.getDate() - ((slot.getDay() - schedule.weekday + 7) % 7));
    if (slot > at) slot.setDate(slot.getDate() - 7);
  } else if (slot > at) slot.setDate(slot.getDate() - 1);
  return slot;
}
function cutoffDate(amount, unit, at = new Date()) {
  const d = new Date(at);
  if (unit === "months") d.setMonth(d.getMonth() - amount);
  else d.setFullYear(d.getFullYear() - amount);
  return d.toISOString();
}

const maintenance = {
  setting(key) {
    return (
      this.one("SELECT value FROM settings WHERE key=?", key)?.value ??
      defaults[key] ??
      null
    );
  },
  setSetting(key, value) {
    this.run(
      "INSERT INTO settings VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
      key,
      String(value),
    );
  },

  /* ----------------------------- Backups ----------------------------- */

  backupSchedule() {
    return {
      enabled: this.setting("backup_enabled") === "1",
      frequency: this.setting("backup_frequency"),
      time: this.setting("backup_time"),
      weekday: Number(this.setting("backup_weekday")),
      keep: Number(this.setting("backup_keep")),
      folder: this.setting("backup_folder") || "",
    };
  },

  saveBackupSchedule(p) {
    this.admin();
    if (!["daily", "weekly"].includes(p.frequency))
      throw new Error("Choose daily or weekly.");
    if (!/^([01]\d|2[0-3]):[0-5]\d$/.test(p.time || ""))
      throw new Error("Choose a valid backup time.");
    const weekday = Number(p.weekday);
    if (!WEEKDAYS.includes(weekday))
      throw new Error("Choose a day of the week.");
    const keep = Number(p.keep);
    if (!Number.isInteger(keep) || keep < 1 || keep > 100)
      throw new Error("Keep between 1 and 100 scheduled backups.");
    const enabled = !!p.enabled;
    if (enabled && !this.setting("backup_folder"))
      throw new Error("Choose a folder for scheduled backups first.");
    const wasEnabled = this.setting("backup_enabled") === "1";
    this.transaction(() => {
      this.setSetting("backup_enabled", enabled ? "1" : "0");
      this.setSetting("backup_frequency", p.frequency);
      this.setSetting("backup_time", p.time);
      this.setSetting("backup_weekday", weekday);
      this.setSetting("backup_keep", keep);
      // Turning the schedule on starts counting from now: no surprise
      // backup for a time slot that passed before it was enabled.
      if (enabled && !wasEnabled)
        this.setSetting("backup_since", new Date().toISOString());
      this.audit(
        "Backup schedule saved",
        enabled
          ? `${p.frequency} at ${p.time}${p.frequency === "weekly" ? ` (day ${weekday})` : ""} · keep ${keep}`
          : "Scheduled backups turned off",
      );
    });
    return this.backupSchedule();
  },

  /** Folder comes from the native folder picker (desktop only). */
  setBackupFolder(folder) {
    this.admin();
    this.checkBackupFolder(folder);
    this.setSetting("backup_folder", path.resolve(folder));
    this.audit("Backup folder chosen", path.resolve(folder));
    return path.resolve(folder);
  },

  checkBackupFolder(folder) {
    if (!folder || !path.isAbsolute(folder))
      throw new Error("Choose a backup folder.");
    const relative = path.relative(
      path.resolve(this.root),
      path.resolve(folder),
    );
    if (
      !relative ||
      (!relative.startsWith(".." + path.sep) &&
        relative !== ".." &&
        !path.isAbsolute(relative))
    )
      throw new Error("Choose a backup folder outside the managed workspace.");
  },

  scheduleStatus(at = new Date()) {
    const schedule = this.backupSchedule();
    const lastSuccess = this.setting("backup_last_success");
    const lastAttempt = this.setting("backup_last_attempt");
    const lastError = this.setting("backup_last_error") || "";
    let next = null;
    if (schedule.enabled) {
      const slot = lastSlot(schedule, at);
      next = new Date(
        slot.getTime() + (schedule.frequency === "weekly" ? 7 : 1) * DAY,
      );
    }
    return {
      ...schedule,
      lastSuccess,
      lastAttempt,
      lastError,
      next: next?.toISOString() || null,
      backupDrive:
        schedule.folder && fs.existsSync(schedule.folder)
          ? driveInfo(schedule.folder)
          : null,
      folderAvailable: !!schedule.folder && fs.existsSync(schedule.folder),
    };
  },

  /** True when a scheduled slot has passed without a successful backup.
   * After a failure, retries at most once an hour until it succeeds. */
  backupDue(at = new Date()) {
    const s = this.backupSchedule();
    if (!s.enabled || !s.folder) return false;
    const slot = lastSlot(s, at);
    const since = this.setting("backup_since");
    if (since && slot < new Date(since)) return false;
    const lastSuccess = this.setting("backup_last_success");
    if (lastSuccess && new Date(lastSuccess) >= slot) return false;
    const lastAttempt = this.setting("backup_last_attempt");
    if (
      lastAttempt &&
      new Date(lastAttempt) >= slot &&
      at - new Date(lastAttempt) < 3600000
    )
      return false;
    return true;
  },

  /** Called by the desktop scheduler (no signed-in user needed). Copies
   * files asynchronously so the app stays responsive during the backup. */
  async runScheduledBackup({ force = false, at = new Date() } = {}) {
    if (this.backupRunning) {
      if (force)
        throw new Error("A backup is already running. Try again in a moment.");
      return null;
    }
    if (!force && !this.backupDue(at)) return null;
    const s = this.backupSchedule();
    this.backupRunning = true;
    this.setSetting("backup_last_attempt", at.toISOString());
    try {
      this.checkBackupFolder(s.folder);
      if (!fs.existsSync(s.folder))
        throw new Error(
          `The backup folder ${s.folder} is not available. Connect the drive or choose another folder.`,
        );
      const target = await this.backupToAsync(s.folder, SCHEDULED_PREFIX);
      const removed = this.pruneScheduledBackups(s.folder, s.keep);
      this.setSetting("backup_last_success", at.toISOString());
      this.setSetting("backup_last_error", "");
      if (removed)
        this.audit(
          "Old scheduled backups removed",
          `${removed} folder(s) in ${s.folder}`,
        );
      return target;
    } catch (e) {
      this.setSetting("backup_last_error", e.message);
      this.audit("Scheduled backup failed", e.message);
      throw e;
    } finally {
      this.backupRunning = false;
    }
  },

  runScheduledBackupNow() {
    this.admin();
    return this.runScheduledBackup({ force: true });
  },

  // Only folders this scheduler created (prefix + manifest) are removed.
  pruneScheduledBackups(folder, keep) {
    const backups = fs
      .readdirSync(folder, { withFileTypes: true })
      .filter(
        (e) =>
          e.isDirectory() &&
          e.name.startsWith(SCHEDULED_PREFIX) &&
          fs.existsSync(path.join(folder, e.name, "manifest.json")),
      )
      .map((e) => e.name)
      .sort()
      .reverse();
    let removed = 0;
    for (const name of backups.slice(keep)) {
      fs.rmSync(path.join(folder, name), { recursive: true, force: true });
      removed++;
    }
    return removed;
  },

  /* ----------------------------- Storage ----------------------------- */

  storageUsage() {
    const files = this.one("SELECT COALESCE(SUM(size),0) n FROM files").n;
    const db = ["dms.sqlite", "dms.sqlite-wal", "dms.sqlite-shm"]
      .map((f) => fileSize(path.join(this.root, f)))
      .reduce((a, b) => a + b, 0);
    return {
      files,
      database: db,
      total: files + db,
      drive: driveInfo(this.root),
    };
  },

  /** Refuse new files before the drive is exhausted. */
  ensureSpaceFor(bytes) {
    const drive = driveInfo(this.root);
    if (drive && drive.free < bytes + UPLOAD_RESERVE)
      throw new Error(
        "The records server's storage drive is almost full, so new files cannot be saved. Ask the Document Control Officer to free up space.",
      );
  },

  /* ------------------------- Archive clean-up ------------------------- */

  cleanupPolicy() {
    return {
      amount: Number(this.setting("cleanup_amount")),
      unit: this.setting("cleanup_unit"),
    };
  },

  saveCleanupPolicy(p) {
    this.admin();
    const amount = Number(p.amount);
    if (!["months", "years"].includes(p.unit))
      throw new Error("Choose months or years.");
    if (
      !Number.isInteger(amount) ||
      amount < 1 ||
      amount > (p.unit === "years" ? 100 : 1200)
    )
      throw new Error("Enter a whole number of months or years.");
    this.transaction(() => {
      this.setSetting("cleanup_amount", amount);
      this.setSetting("cleanup_unit", p.unit);
      this.audit("Archive clean-up period saved", `${amount} ${p.unit}`);
    });
    return this.cleanupPolicy();
  },

  purgeCandidatesQuery(policy = this.cleanupPolicy()) {
    return this.all(
      `SELECT d.id,d.code,d.title,d.archived_at,o.code office_code,
        (SELECT COUNT(*) FROM revisions r WHERE r.document_id=d.id) revisions,
        (SELECT COALESCE(SUM(f.size),0) FROM revisions r JOIN files f ON f.id=r.file_id WHERE r.document_id=d.id) size
       FROM documents d JOIN offices o ON o.id=d.office_id
       WHERE d.status='archived' AND d.archived_at IS NOT NULL AND d.archived_at<=?
       ORDER BY d.archived_at`,
      cutoffDate(policy.amount, policy.unit),
    );
  },

  purgeCandidates() {
    this.admin();
    return this.purgeCandidatesQuery();
  },

  /** Permanently deletes eligible archived documents, their revisions and
   * files. Requires typing DELETE. An audit entry per document remains. */
  purgeDocuments(p) {
    this.admin();
    if (p.confirm !== "DELETE")
      throw new Error("Type DELETE to confirm permanent deletion.");
    const ids = Array.isArray(p.ids) ? [...new Set(p.ids.map(String))] : [];
    if (!ids.length) throw new Error("Choose at least one document.");
    const eligible = new Map(this.purgeCandidatesQuery().map((d) => [d.id, d]));
    const chosen = ids.map((i) => eligible.get(i));
    if (chosen.some((d) => !d))
      throw new Error(
        "Some selected documents are no longer eligible. Refresh and review the list again.",
      );
    const removedFiles = [];
    let bytes = 0;
    this.transaction(() => {
      for (const d of chosen) {
        const fileIds = this.all(
          "SELECT file_id FROM revisions WHERE document_id=? UNION SELECT filled_file_id FROM revisions WHERE document_id=? AND filled_file_id IS NOT NULL",
          d.id,
          d.id,
        ).map((r) => r.file_id);
        this.run(
          "UPDATE requests SET document_id=NULL WHERE document_id=?",
          d.id,
        );
        this.run("DELETE FROM document_shares WHERE document_id=?", d.id);
        this.run("DELETE FROM text_index WHERE revision_id IN (SELECT id FROM revisions WHERE document_id=?)", d.id);
        this.run("DELETE FROM document_text WHERE document_id=?", d.id);
        this.run("DELETE FROM revision_items WHERE document_id=?", d.id);
        this.run("DELETE FROM revisions WHERE document_id=?", d.id);
        this.run("DELETE FROM documents WHERE id=?", d.id);
        for (const fid of fileIds) {
          const stillUsed =
            this.one("SELECT 1 FROM revisions WHERE file_id=? OR filled_file_id=? LIMIT 1", fid, fid) ||
            this.one("SELECT 1 FROM templates WHERE file_id=? LIMIT 1", fid);
          if (stillUsed) continue;
          const f = this.one(
            "SELECT stored_name,size FROM files WHERE id=?",
            fid,
          );
          if (!f) continue;
          this.run("DELETE FROM files WHERE id=?", fid);
          removedFiles.push(f.stored_name);
          bytes += f.size;
        }
        this.audit(
          "Document permanently deleted",
          `${d.code} · ${d.title} · ${d.office_code} · archived ${d.archived_at.slice(0, 10)}`,
          d.id,
        );
      }
    });
    // Remove files only after the records are gone for good.
    for (const name of removedFiles) {
      try {
        fs.unlinkSync(path.join(this.root, "files", name));
      } catch {
        // Already missing; nothing to free.
      }
    }
    return { deleted: chosen.length, bytes };
  },

  /** DCO overview for Settings and the system-wide prompts. */
  maintenanceState() {
    const policy = this.cleanupPolicy();
    const candidates = this.purgeCandidatesQuery(policy);
    return {
      schedule: this.scheduleStatus(),
      cleanup: {
        ...policy,
        eligible: candidates.length,
        eligibleBytes: candidates.reduce((n, d) => n + d.size, 0),
      },
    };
  },
};

module.exports = {
  maintenance,
  driveInfo,
  lastSlot,
  SCHEDULED_PREFIX,
  WARN_PERCENT,
  CRITICAL_PERCENT,
};
