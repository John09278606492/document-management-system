const fs = require("node:fs");
const path = require("node:path");

const MAX_ACCOUNTS = 8;

/**
 * Accounts remembered on this computer for one-tap sign-in.
 *
 * Passwords are encrypted with Electron safeStorage (Windows DPAPI: only
 * this Windows user on this PC can decrypt them) and kept in the app's
 * user-data folder, outside the workspace, so backups and restores never
 * carry anyone's saved password. If OS encryption is unavailable, only the
 * name and email are remembered and the password must be typed.
 */
class SavedAccounts {
  constructor(file, safeStorage) {
    this.file = file;
    this.safeStorage = safeStorage;
  }

  read() {
    try {
      const rows = JSON.parse(fs.readFileSync(this.file, "utf8"));
      return Array.isArray(rows) ? rows.filter((r) => typeof r?.email === "string") : [];
    } catch {
      return [];
    }
  }

  write(rows) {
    fs.mkdirSync(path.dirname(this.file), { recursive: true });
    const temp = `${this.file}.tmp`;
    fs.writeFileSync(temp, JSON.stringify(rows.slice(0, MAX_ACCOUNTS), null, 2));
    fs.renameSync(temp, this.file);
  }

  canEncrypt() {
    try {
      return this.safeStorage.isEncryptionAvailable();
    } catch {
      return false;
    }
  }

  /** For the sign-in screen: never includes passwords. */
  list() {
    return this.read().map(({ email, name, role, savedAt, secret }) => ({
      email,
      name,
      role,
      savedAt,
      hasPassword: !!secret,
    }));
  }

  password(email) {
    const row = this.find(email);
    if (!row?.secret || !this.canEncrypt()) return "";
    try {
      return this.safeStorage.decryptString(Buffer.from(row.secret, "base64"));
    } catch {
      return "";
    }
  }

  find(email) {
    const key = String(email || "").toLowerCase();
    return this.read().find((r) => r.email.toLowerCase() === key);
  }

  remember({ email, name, role, password, onlyIfSaved = false }) {
    const key = String(email).toLowerCase();
    const rows = this.read();
    const existing = rows.find((r) => r.email.toLowerCase() === key);
    if (onlyIfSaved && !existing?.secret) return false;
    const secret =
      typeof password === "string" && password && this.canEncrypt()
        ? this.safeStorage.encryptString(password).toString("base64")
        : null;
    this.write([
      {
        email,
        name: String(name || email).slice(0, 200),
        role: role || existing?.role || null,
        savedAt: new Date().toISOString(),
        secret,
      },
      ...rows.filter((r) => r.email.toLowerCase() !== key),
    ]);
    return true;
  }

  forget(email) {
    const key = String(email || "").toLowerCase();
    this.write(this.read().filter((r) => r.email.toLowerCase() !== key));
  }

  forgetPassword(email) {
    const key = String(email || "").toLowerCase();
    this.write(
      this.read().map((r) =>
        r.email.toLowerCase() === key ? { ...r, secret: null } : r,
      ),
    );
  }
}

module.exports = { SavedAccounts };
