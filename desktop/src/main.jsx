import React, { useState, useEffect, useRef, useMemo } from "react";
import { createRoot } from "react-dom/client";
import { ScrollButtons } from "./ScrollButtons.jsx";
import { createPortal } from "react-dom";
import {
  LayoutDashboard,
  Files,
  Inbox,
  ClipboardList,
  Clock3,
  Building2,
  BookOpen,
  Users,
  History,
  Settings,
  Search,
  Plus,
  ArrowUpRight,
  ArrowRight,
  ChevronRight,
  ChevronDown,
  ChevronLeft,
  ChevronsLeft,
  ChevronsRight,
  UserPlus,
  X,
  Check,
  CheckCircle2,
  AlertCircle,
  FileText,
  FileUp,
  FolderOpen,
  Download,
  Archive,
  RotateCcw,
  Send,
  Eye,
  EyeOff,
  Pencil,
  LogOut,
  ShieldCheck,
  HardDrive,
  RefreshCw,
  LockKeyhole,
  Bell,
  FileCheck2,
  Camera,
  Trash2,
  CalendarClock,
  Gauge,
  TriangleAlert,
  Globe2,
  ScanText,
  Undo2,
  Library,
  QrCode,
  Smartphone,
  FileBarChart,
  Printer,
  FileSpreadsheet,
  ChartColumn,
  PenLine,
  FileStack,
  Activity,
  SlidersHorizontal,
} from "lucide-react";
import "./styles.css";
import { api, isDesktop, uploadFile, handoffInfo } from "./api";
import ServerPanel from "./ServerPanel";
import ScanPages from "./ScanPages";
import DocumentPreview from "./DocumentPreview";
// Names, titles and codes are formatted the same way here and on the server.
import { formats } from "../electron/format.mjs";

async function unwrap(promise) {
  const r = await promise;
  if (!r?.ok)
    throw new Error(r?.error || "The desktop service is unavailable.");
  return r.value;
}
const call = (action, payload) => unwrap(api.call(action, payload));
const roleName = {
  super_admin: "Document Control Officer",
  admin: "Office administrator",
  staff: "Staff member",
};
const clusters = {
  ADF: "Administration and Finance",
  AQA: "Academic Affairs",
  RIE: "Research, Innovation and Extension",
  SAS: "Student Affairs and Services",
};
const date = (v) =>
  v
    ? new Intl.DateTimeFormat("en-PH", {
        month: "short",
        day: "numeric",
        year: "numeric",
      }).format(new Date(v.length === 10 ? v + "T00:00:00" : v))
    : "—";
const bytes = (v) =>
  v < 1024
    ? `${v} B`
    : v < 1048576
      ? `${(v / 1024).toFixed(0)} KB`
      : v < 1073741824
        ? `${(v / 1048576).toFixed(1)} MB`
        : v < 1099511627776
          ? `${(v / 1073741824).toFixed(1)} GB`
          : `${(v / 1099511627776).toFixed(2)} TB`;
const dateTime = (v) =>
  v
    ? new Intl.DateTimeFormat("en-PH", {
        month: "short",
        day: "numeric",
        year: "numeric",
        hour: "numeric",
        minute: "2-digit",
      }).format(new Date(v))
    : "—";
const WEEKDAY_NAMES = [
  "Sunday",
  "Monday",
  "Tuesday",
  "Wednesday",
  "Thursday",
  "Friday",
  "Saturday",
];
const due = (d) =>
  d.status !== "archived" &&
  d.retention_date <=
    new Date(Date.now() + 90 * 86400000).toISOString().slice(0, 10);
const initials = (s) =>
  s
    .split(" ")
    .filter(Boolean)
    .slice(0, 2)
    .map((w) => w[0])
    .join("")
    .toUpperCase();
function Badge({ status, label }) {
  return (
    <span className={`badge ${status}`}>
      <i />
      {label ||
        {
          pending: "In review",
          approved: "Approved",
          rejected: "Needs revision",
          archived: "Archived",
          fulfilled: "Fulfilled",
        }[status] ||
        status}
    </span>
  );
}
function Empty({
  icon: Icon = Files,
  title = "Nothing here yet",
  text,
  action,
}) {
  return (
    <div className="empty">
      <span className="empty-icon">
        <Icon size={28} />
      </span>
      <h3>{title}</h3>
      <p>{text}</p>
      {action}
    </div>
  );
}
const Button = React.forwardRef(function Button(
  { children, icon: Icon, variant = "", ...props },
  ref,
) {
  return (
    <button ref={ref} className={`button ${variant}`} {...props}>
      {Icon && <Icon size={16} aria-hidden="true" />} {children}
    </button>
  );
});
function Field({ label, children, hint }) {
  const fieldId = React.useId();
  return (
    <div className="field">
      <label htmlFor={fieldId}>{label}</label>
      {React.cloneElement(children, {
        id: fieldId,
        "aria-describedby": hint ? fieldId + "-hint" : undefined,
      })}
      {hint && <small id={fieldId + "-hint"}>{hint}</small>}
    </div>
  );
}
/**
 * The one dropdown used across the app: a searchable combobox. Every
 * choice list (offices, templates, roles, clusters, documents, filters)
 * goes through this so selection behaves the same everywhere.
 *
 * options: [{ value, label, detail? }]. `emptyLabel` adds a selectable
 * "no value" row (e.g. "All offices"); without it the field is required.
 */
/**
 * Password field with a show/hide toggle, a Caps Lock warning and, for
 * confirmation fields (`matchWith`), a live "passwords match" check.
 * Used for every password input so people can see what they typed.
 */
const PasswordInput = React.forwardRef(function PasswordInput(
  { matchWith, onKeyDown, onKeyUp, onBlur, ...props },
  ref,
) {
  const [shown, setShown] = useState(false);
  const [caps, setCaps] = useState(false);
  const checkCaps = (e) => setCaps(!!e.getModifierState?.("CapsLock"));
  const value = props.value ?? "";
  const matches = matchWith !== undefined && value ? value === matchWith : null;
  return (
    <>
      <div className="password-input">
        <input
          {...props}
          ref={ref}
          type={shown ? "text" : "password"}
          autoCapitalize="none"
          autoCorrect="off"
          spellCheck={false}
          onKeyDown={(e) => {
            checkCaps(e);
            onKeyDown?.(e);
          }}
          onKeyUp={(e) => {
            checkCaps(e);
            onKeyUp?.(e);
          }}
          onBlur={(e) => {
            setCaps(false);
            onBlur?.(e);
          }}
        />
        <button
          type="button"
          className="password-toggle"
          aria-label={shown ? "Hide password" : "Show password"}
          aria-pressed={shown}
          aria-controls={props.id}
          title={shown ? "Hide password" : "Show password"}
          disabled={props.disabled}
          // Keep the cursor in the field while toggling.
          onMouseDown={(e) => e.preventDefault()}
          onClick={() => setShown((v) => !v)}
        >
          {shown ? <EyeOff size={18} /> : <Eye size={18} />}
        </button>
      </div>
      {caps && (
        <small className="password-note warn" role="status">
          <AlertCircle size={14} /> Caps Lock is on
        </small>
      )}
      {matches !== null && (
        <small
          className={`password-note ${matches ? "ok" : "warn"}`}
          role="status"
        >
          {matches ? <Check size={14} /> : <AlertCircle size={14} />}
          {matches ? "Passwords match" : "Passwords don't match yet"}
        </small>
      )}
    </>
  );
});

function SearchSelect({
  id,
  options,
  value,
  onChange,
  placeholder = "Search…",
  emptyLabel,
  noun = "result",
  disabled = false,
  required = !emptyLabel,
  className = "",
  ...props
}) {
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState("");
  const [active, setActive] = useState(0);
  const [position, setPosition] = useState(null);
  const input = useRef(null);
  const wrapper = useRef(null);
  const listId = `${id}-options`;
  const selected = options.find((o) => o.value === value);
  const q = query.trim().toLowerCase();
  const rows = [
    ...(emptyLabel ? [{ value: "", label: emptyLabel, empty: true }] : []),
    ...options,
  ].filter(
    (o) =>
      !q || o.empty || `${o.label} ${o.detail || ""}`.toLowerCase().includes(q),
  );
  const matches = rows.filter((o) => !o.empty).length;
  useEffect(() => {
    input.current?.setCustomValidity(
      required && !selected ? "Choose an option from the list." : "",
    );
  }, [selected, required]);
  useEffect(() => {
    if (!open) return;
    const place = () => {
      const r = wrapper.current?.getBoundingClientRect();
      if (!r) return;
      const below = window.innerHeight - r.bottom;
      const up = below < 280 && r.top > below;
      setPosition({
        left: r.left,
        width: Math.max(r.width, 240),
        ...(up
          ? { bottom: window.innerHeight - r.top + 6 }
          : { top: r.bottom + 6 }),
        maxHeight: Math.max(160, Math.min(320, (up ? r.top : below) - 70)),
      });
    };
    place();
    window.addEventListener("resize", place);
    window.addEventListener("scroll", place, true);
    return () => {
      window.removeEventListener("resize", place);
      window.removeEventListener("scroll", place, true);
    };
  }, [open]);
  useEffect(() => {
    if (open)
      document
        .getElementById(`${id}-option-${active}`)
        ?.scrollIntoView({ block: "nearest" });
  }, [open, active, query, id]);
  const close = () => {
    setOpen(false);
    setQuery("");
  };
  const choose = (option) => {
    onChange(option.value);
    close();
    input.current?.focus();
  };
  const openList = () => {
    if (disabled) return;
    setOpen(true);
    setActive(
      Math.max(
        0,
        rows.findIndex((o) => o.value === value),
      ),
    );
  };
  return (
    <div
      ref={wrapper}
      className={`search-select ${disabled ? "disabled" : ""} ${className}`}
      onBlur={(e) => {
        if (!e.currentTarget.contains(e.relatedTarget)) close();
      }}
    >
      <Search size={16} aria-hidden="true" className="search-select-icon" />
      <input
        {...props}
        id={id}
        ref={input}
        role="combobox"
        aria-autocomplete="list"
        aria-expanded={open}
        aria-controls={listId}
        aria-activedescendant={
          open && rows[active] ? `${id}-option-${active}` : undefined
        }
        autoComplete="off"
        disabled={disabled}
        required={required}
        placeholder={selected ? selected.label : emptyLabel || placeholder}
        value={open ? query : selected ? selected.label : emptyLabel || ""}
        onFocus={openList}
        onClick={openList}
        onChange={(e) => {
          setQuery(e.target.value);
          setActive(0);
          setOpen(true);
        }}
        onKeyDown={(e) => {
          if (e.key === "Escape" && open) {
            e.preventDefault();
            close();
          }
          if (e.key === "Tab") close();
          if (e.key === "ArrowDown" || e.key === "ArrowUp") {
            e.preventDefault();
            if (!open) return openList();
            setActive((i) =>
              Math.max(
                0,
                Math.min(rows.length - 1, i + (e.key === "ArrowDown" ? 1 : -1)),
              ),
            );
          }
          if (e.key === "Enter" && open) {
            e.preventDefault();
            if (rows[active]) choose(rows[active]);
          }
        }}
      />
      <ChevronDown
        size={16}
        aria-hidden="true"
        className="search-select-caret"
      />
      {open && position && (
        <div className="search-select-popup" style={position}>
          <div className="search-select-count" role="status">
            {matches} {matches === 1 ? noun : `${noun}s`}
            {q ? " found" : ""}
          </div>
          <ul
            id={listId}
            role="listbox"
            style={{ maxHeight: position.maxHeight }}
          >
            {rows.map((o, index) => (
              <li
                key={o.value || "__empty"}
                id={`${id}-option-${index}`}
                role="option"
                aria-selected={o.value === value}
                className={`${index === active ? "active" : ""} ${o.empty ? "empty-option" : ""}`}
                onMouseDown={(e) => e.preventDefault()}
                onMouseMove={() => setActive(index)}
                onClick={() => choose(o)}
              >
                <span>
                  <strong>{o.label}</strong>
                  {o.detail && <small>{o.detail}</small>}
                </span>
                {o.value === value && <Check size={15} aria-hidden="true" />}
              </li>
            ))}
          </ul>
          {!matches && <p>No matches. Try another word.</p>}
        </div>
      )}
    </div>
  );
}
// SearchSelect value standing for "every office" in the template dialog.
const CAMPUS_WIDE = "__campus_wide__";
const officeOptions = (offices) =>
  offices.map((o) => ({ value: o.id, label: `${o.code} — ${o.name}` }));

/**
 * Pagination for any list: "Showing 26-50 of 1,000", rows-per-page
 * (remembered per list on this device) and first/previous/numbered/next/
 * last controls. Filters reset it to page 1 via `resetKey`; live refreshes
 * keep the current page.
 */
const pageSizeKey = (id) => `bisu-dms-page-size:${id}`;
function pageWindow(current, pages) {
  const shown = new Set([
    1,
    pages,
    current - 2,
    current - 1,
    current,
    current + 1,
    current + 2,
  ]);
  const list = [...shown]
    .filter((n) => n >= 1 && n <= pages)
    .sort((a, b) => a - b);
  const out = [];
  list.forEach((n, i) => {
    if (i && n - list[i - 1] > 1) out.push(`gap-${n}`);
    out.push(n);
  });
  return out;
}
function Paged({
  id,
  rows,
  noun = "item",
  plural = `${noun}s`,
  sizes = [10, 25, 50, 100],
  resetKey = "",
  children,
}) {
  const [size, setSizeState] = useState(() => {
    try {
      const saved = Number(localStorage.getItem(pageSizeKey(id)));
      return sizes.includes(saved) ? saved : sizes[1];
    } catch {
      return sizes[1];
    }
  });
  const [page, setPage] = useState(1);
  const anchor = useRef(null);
  useEffect(() => setPage(1), [resetKey]);
  const total = rows.length;
  const pages = Math.max(1, Math.ceil(total / size));
  const current = Math.min(page, pages);
  const start = (current - 1) * size;
  const visible = rows.slice(start, start + size);
  const go = (n) => {
    setPage(Math.max(1, Math.min(pages, n)));
    anchor.current?.scrollIntoView({ block: "nearest" });
  };
  const setSize = (n) => {
    try {
      localStorage.setItem(pageSizeKey(id), String(n));
    } catch {
      // Storage unavailable: the choice applies to this visit only.
    }
    // Keep the first visible row on screen after resizing.
    setPage(Math.floor(start / n) + 1);
    setSizeState(n);
  };
  return (
    <>
      <div ref={anchor} className="paged-anchor" aria-hidden="true" />
      {children(visible)}
      {total > 0 && (
        <div className="pager">
          <span className="pager-summary" role="status">
            Showing <strong>{(start + 1).toLocaleString()}</strong>–
            <strong>{Math.min(start + size, total).toLocaleString()}</strong> of{" "}
            <strong>{total.toLocaleString()}</strong>{" "}
            {total === 1 ? noun : plural}
          </span>
          <div className="pager-sizes" role="group" aria-label="Rows per page">
            <span>Per page</span>
            {sizes.map((n) => (
              <button
                key={n}
                type="button"
                aria-pressed={n === size}
                onClick={() => setSize(n)}
              >
                {n}
              </button>
            ))}
          </div>
          {pages > 1 && (
            <nav className="pager-nav" aria-label={`${plural} pages`}>
              <button
                type="button"
                className="icon-button"
                aria-label="First page"
                disabled={current === 1}
                onClick={() => go(1)}
              >
                <ChevronsLeft size={16} />
              </button>
              <button
                type="button"
                className="icon-button"
                aria-label="Previous page"
                disabled={current === 1}
                onClick={() => go(current - 1)}
              >
                <ChevronLeft size={16} />
              </button>
              {pageWindow(current, pages).map((n) =>
                typeof n === "string" ? (
                  <span key={n} className="pager-gap" aria-hidden="true">
                    …
                  </span>
                ) : (
                  <button
                    key={n}
                    type="button"
                    className="pager-number"
                    aria-label={`Page ${n}`}
                    aria-current={n === current ? "page" : undefined}
                    onClick={() => go(n)}
                  >
                    {n}
                  </button>
                ),
              )}
              <span className="pager-compact" aria-hidden="true">
                {current} / {pages}
              </span>
              <button
                type="button"
                className="icon-button"
                aria-label="Next page"
                disabled={current === pages}
                onClick={() => go(current + 1)}
              >
                <ChevronRight size={16} />
              </button>
              <button
                type="button"
                className="icon-button"
                aria-label="Last page"
                disabled={current === pages}
                onClick={() => go(pages)}
              >
                <ChevronsRight size={16} />
              </button>
            </nav>
          )}
        </div>
      )}
    </>
  );
}

function Modal({ title, subtitle, onClose, children, wide = false }) {
  const ref = useRef();
  const closeRef = useRef(onClose);
  closeRef.current = onClose;
  useEffect(() => {
    const previous = document.activeElement;
    const el = ref.current;
    el.querySelector("input,select,textarea,button")?.focus();
    const handler = (e) => {
      if (
        e.key === "Escape" &&
        e.target.getAttribute?.("aria-expanded") !== "true" &&
        !e.target.closest?.("[data-own-escape]")
      ) {
        e.preventDefault();
        closeRef.current();
      }
      if (e.key === "Tab") {
        const els = [
          ...el.querySelectorAll("button,input,select,textarea,a[href],iframe"),
        ].filter((x) => !x.disabled && x.offsetParent !== null);
        if (!els.length) return;
        const first = els[0],
          last = els.at(-1);
        if (e.shiftKey && document.activeElement === first) {
          e.preventDefault();
          last.focus();
        } else if (!e.shiftKey && document.activeElement === last) {
          e.preventDefault();
          first.focus();
        }
      }
    };
    el.addEventListener("keydown", handler);
    return () => {
      el.removeEventListener("keydown", handler);
      previous?.focus();
    };
  }, []);
  return (
    <div className="modal-backdrop">
      <section
        ref={ref}
        role="dialog"
        aria-modal="true"
        aria-labelledby="modal-title"
        className={`modal ${wide ? "wide" : ""}`}
      >
        <div className="modal-heading">
          <div>
            <h2 id="modal-title">{title}</h2>
            {subtitle && <p>{subtitle}</p>}
          </div>
          <button
            className="icon-button"
            aria-label="Close dialog"
            onClick={onClose}
          >
            <X size={20} />
          </button>
        </div>
        {children}
      </section>
    </div>
  );
}
function Registration({ onClose }) {
  const [offices, setOffices] = useState([]);
  const [form, setForm] = useState({
    name: "",
    email: "",
    office_id: "",
    password: "",
    confirm: "",
  });
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [done, setDone] = useState(false);
  useEffect(() => {
    call("bootstrap")
      .then((b) => setOffices(b.offices || []))
      .catch((e) => setError(e.message));
  }, []);
  const bind = (key, format) => ({
    value: form[key],
    onChange: (e) => setForm({ ...form, [key]: e.target.value }),
    onBlur: format
      ? (e) => setForm((f) => ({ ...f, [key]: format(e.target.value) }))
      : undefined,
  });
  return (
    <Modal
      title="Create your office account"
      onClose={busy ? () => {} : onClose}
    >
      <form
        onSubmit={async (e) => {
          e.preventDefault();
          setError("");
          if (form.password !== form.confirm) {
            setError("Passwords do not match.");
            return;
          }
          setBusy(true);
          try {
            await call("register", form);
            setDone(true);
          } catch (e) {
            setError(e.message);
          } finally {
            setBusy(false);
          }
        }}
      >
        <div className="modal-body">
          {done ? (
            <div role="status">
              <h3>Registration submitted</h3>
              <p>
                Your account is awaiting approval by the Super Admin / DCO. You
                can sign in after approval.
              </p>
            </div>
          ) : (
            <>
              <p>
                Register as an Office administrator for your office. Your
                account stays inactive until the Super Admin / DCO approves it.
              </p>
              <Field label="Full name">
                <input
                  required
                  maxLength={200}
                  autoComplete="name"
                  {...bind("name", formats.personName)}
                />
              </Field>
              <Field label="Email address">
                <input
                  required
                  type="email"
                  autoComplete="email"
                  {...bind("email", formats.email)}
                />
              </Field>
              <Field label="Office">
                <SearchSelect
                  options={officeOptions(offices)}
                  value={form.office_id}
                  onChange={(v) => setForm((f) => ({ ...f, office_id: v }))}
                  placeholder="Search office name or code…"
                  noun="office"
                />
              </Field>
              <Field label="Password" hint="Use at least 10 characters.">
                <PasswordInput
                  required
                  minLength={10}
                  maxLength={128}
                  autoComplete="new-password"
                  {...bind("password")}
                />
              </Field>
              <Field label="Confirm password">
                <PasswordInput
                  required
                  autoComplete="new-password"
                  matchWith={form.password}
                  {...bind("confirm")}
                />
              </Field>
            </>
          )}
          {error && (
            <div role="alert" className="error">
              {error}
            </div>
          )}
        </div>
        <div className="modal-footer">
          <Button type="button" disabled={busy} onClick={onClose}>
            Back to sign in
          </Button>
          {!done && (
            <Button variant="primary" disabled={busy}>
              {busy ? "Submitting…" : "Submit registration"}
            </Button>
          )}
        </div>
      </form>
    </Modal>
  );
}
function Auth({ setup, onSuccess }) {
  const [registering, setRegistering] = useState(false);
  const [form, setForm] = useState({
    name: "",
    email: "",
    password: "",
    confirm: "",
  });
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  // Accounts remembered on this device: tap one to fill the form, or type
  // another account manually.
  const [saved, setSaved] = useState([]);
  const [remember, setRemember] = useState(true);
  const [filledFrom, setFilledFrom] = useState(null);
  const passwordRef = useRef(null);
  const submitRef = useRef(null);
  const loadSaved = () =>
    unwrap(api.savedAccounts())
      .then((rows) => setSaved(rows || []))
      .catch(() => setSaved([]));
  useEffect(() => {
    if (!setup) loadSaved();
  }, [setup]);
  const field = (key, format) => ({
    value: form[key],
    onChange: (e) => {
      setForm({ ...form, [key]: e.target.value });
      if (key === "email" || key === "password") setFilledFrom(null);
    },
    onBlur: format
      ? (e) => setForm((f) => ({ ...f, [key]: format(e.target.value) }))
      : undefined,
  });
  const fillSaved = async (account) => {
    setError("");
    let password = "";
    if (account.hasPassword)
      password = await unwrap(api.savedAccountPassword(account.email)).catch(
        () => "",
      );
    setForm((f) => ({ ...f, email: account.email, password }));
    setFilledFrom(password ? { email: account.email, password } : null);
    setRemember(true);
    setTimeout(() => (password ? submitRef : passwordRef).current?.focus());
  };
  const forget = async (account) => {
    await unwrap(api.forgetAccount(account.email)).catch(() => {});
    if (form.email === account.email) {
      setForm((f) => ({ ...f, email: "", password: "" }));
      setFilledFrom(null);
    }
    loadSaved();
  };
  return (
    <main className="auth">
      <section className="auth-story">
        <img className="auth-photo" src="./campus.webp" alt="" />
        <div className="auth-brand">
          <img src="./bisu-logo.webp" alt="BISU seal" />
          <span>
            BOHOL ISLAND
            <br />
            STATE UNIVERSITY
          </span>
        </div>
        <div>
          <span className="eyebrow light">BALILIHAN CAMPUS</span>
          <h1>
            A place for every
            <br />
            important record.
          </h1>
          <p>
            Keep campus documents organized, traceable, and ready when you need
            them.
          </p>
          <div className="auth-points">
            <span>
              <CheckCircle2 size={18} /> Organized by office
            </span>
            <span>
              <CheckCircle2 size={18} /> Every revision accounted for
            </span>
            <span>
              <CheckCircle2 size={18} />{" "}
              {isDesktop
                ? "Hosts your office portal"
                : "Connected across offices"}
            </span>
          </div>
        </div>
        <small>
          DOCUMENT MANAGEMENT SYSTEM ·{" "}
          {isDesktop ? "MAIN SERVER" : "OFFICE PORTAL"}
        </small>
      </section>
      <section className="auth-form" data-scroll-main>
        <div className="auth-card">
          <span className="app-mark">
            <Files size={27} />
          </span>
          <span className="eyebrow">
            YOUR CAMPUS. CONNECTED THROUGH RECORDS.
          </span>
          <h2>{setup ? "Create your workspace" : "Welcome back."}</h2>
          <p>
            {setup
              ? "Set up the first Document Control Officer account. All records stay on this computer."
              : isDesktop
                ? "Sign in to your main-server workspace."
                : "Sign in to your office portal. Records are stored on the campus main server."}
          </p>
          <form
            onSubmit={async (e) => {
              e.preventDefault();
              setError("");
              if (setup && form.password !== form.confirm) {
                setError("The passwords do not match.");
                return;
              }
              setBusy(true);
              try {
                const signedIn = await call(setup ? "setup" : "login", form);
                // Remembering is best-effort; it never blocks signing in.
                await unwrap(
                  remember
                    ? api.rememberAccount({
                        email: signedIn?.email || form.email,
                        name: signedIn?.name,
                        role: signedIn?.role,
                        // Desktop encrypts it with Windows; the portal
                        // ignores it and leaves passwords to the browser.
                        password: form.password,
                      })
                    : api.forgetAccount(form.email),
                ).catch(() => {});
                await onSuccess();
              } catch (e) {
                const usedSaved =
                  filledFrom &&
                  filledFrom.email === form.email &&
                  filledFrom.password === form.password;
                if (usedSaved && /incorrect/i.test(e.message)) {
                  await unwrap(api.forgetSavedPassword(form.email)).catch(
                    () => {},
                  );
                  setForm((f) => ({ ...f, password: "" }));
                  setFilledFrom(null);
                  loadSaved();
                  setError(
                    "The saved password for this account no longer works. Enter your current password; it will be saved again when you sign in.",
                  );
                  setTimeout(() => passwordRef.current?.focus());
                } else setError(e.message);
              } finally {
                setBusy(false);
              }
            }}
          >
            {!setup && saved.length > 0 && (
              <section
                className="saved-accounts"
                aria-labelledby="saved-accounts-title"
              >
                <div className="saved-accounts-heading">
                  <h3 id="saved-accounts-title">Saved accounts</h3>
                  <small>Tap to fill in, or type below</small>
                </div>
                <ul>
                  {saved.map((a) => (
                    <li
                      key={a.email}
                      className={
                        form.email.toLowerCase() === a.email.toLowerCase()
                          ? "selected"
                          : ""
                      }
                    >
                      <button
                        type="button"
                        className="saved-account"
                        onClick={() => fillSaved(a)}
                        aria-label={`Use saved account ${a.name} (${a.email})`}
                      >
                        <span className="avatar pale">
                          {initials(a.name || a.email)}
                        </span>
                        <span>
                          <strong>{a.name || a.email}</strong>
                          <small>{a.email}</small>
                        </span>
                        <em>
                          {a.hasPassword
                            ? "Password saved"
                            : isDesktop
                              ? "Enter password"
                              : roleName[a.role] || "Saved"}
                        </em>
                      </button>
                      <button
                        type="button"
                        className="icon-button"
                        aria-label={`Remove ${a.email} from saved accounts`}
                        title="Remove from this device"
                        onClick={() => forget(a)}
                      >
                        <X size={16} />
                      </button>
                    </li>
                  ))}
                </ul>
                {form.email && (
                  <button
                    type="button"
                    className="text-button"
                    onClick={() => {
                      setForm((f) => ({ ...f, email: "", password: "" }));
                      setFilledFrom(null);
                      setError("");
                    }}
                  >
                    Use a different account
                  </button>
                )}
              </section>
            )}
            {setup && (
              <Field label="Full name">
                <input
                  required
                  maxLength={200}
                  autoComplete="name"
                  placeholder="Your full name"
                  {...field("name", formats.personName)}
                />
              </Field>
            )}
            <Field label="Email address">
              <input
                type="email"
                name="email"
                required
                autoComplete="username"
                placeholder="you@bisu.edu.ph"
                {...field("email", formats.email)}
              />
            </Field>
            <Field
              label="Password"
              hint={
                setup
                  ? "At least 10 characters. Keep this somewhere safe."
                  : null
              }
            >
              <PasswordInput
                ref={passwordRef}
                name="password"
                required
                minLength={setup ? 10 : undefined}
                maxLength={128}
                autoComplete={setup ? "new-password" : "current-password"}
                {...field("password")}
              />
            </Field>
            {setup && (
              <Field label="Confirm password">
                <PasswordInput
                  required
                  autoComplete="new-password"
                  matchWith={form.password}
                  {...field("confirm")}
                />
              </Field>
            )}
            <label className="checkbox remember">
              <input
                type="checkbox"
                checked={remember}
                onChange={(e) => setRemember(e.target.checked)}
              />
              <span>
                Remember this account on this device
                <small>
                  {isDesktop
                    ? "Your password is encrypted with your Windows sign-in and stays on this computer. Untick on shared computers."
                    : "Your name and email are saved in this browser. Let your browser save the password if you want it filled in too. Untick on shared devices."}
                </small>
              </span>
            </label>
            {error && (
              <div role="alert" className="error">
                <AlertCircle size={17} />
                {error}
              </div>
            )}
            <Button ref={submitRef} variant="primary full" disabled={busy}>
              {busy
                ? "Opening workspace…"
                : setup
                  ? "Create workspace"
                  : "Sign in"}
              <ArrowRight size={17} />
            </Button>
          </form>
          <div className="local-note">
            <LockKeyhole size={15} />
            <span>
              {isDesktop
                ? "Campus accounts · Works over your local network"
                : "Office portal · " + window.location.host}
            </span>
          </div>
          {!setup && (
            <p className="auth-help">
              {!isDesktop && (
                <Button type="button" onClick={() => setRegistering(true)}>
                  Create an office account
                </Button>
              )}
              <span> For account help, contact your Super Admin / DCO.</span>
            </p>
          )}
          {isDesktop && <ServerPanel compact />}
          {registering && (
            <Registration onClose={() => setRegistering(false)} />
          )}
        </div>
      </section>
    </main>
  );
}

/* ------------------------- Maintenance (DCO) ------------------------- */

function StorageCard({ storage, perform }) {
  const usage = storage.usage;
  const drive = usage?.drive;
  const pct = (n) =>
    drive?.total ? `${Math.max(0.5, (n / drive.total) * 100)}%` : "0%";
  return (
    <section className="panel settings-card storage-card">
      <span className={`settings-icon ${drive?.level === "ok" ? "" : "amber"}`}>
        <Gauge size={25} />
      </span>
      <h2>Storage usage</h2>
      <p>
        Space used by records and files, against the capacity of the drive they
        are stored on.
      </p>
      {drive ? (
        <>
          <div
            className={`storage-bar ${drive.level}`}
            role="img"
            aria-label={`Drive ${drive.percent}% full: ${bytes(drive.used)} used of ${bytes(drive.total)}, ${bytes(drive.free)} free. Document system uses ${bytes(usage.total)}.`}
          >
            <span className="storage-dms" style={{ width: pct(usage.total) }} />
            <span
              className="storage-other"
              style={{ width: pct(Math.max(0, drive.used - usage.total)) }}
            />
          </div>
          <div className="storage-legend">
            <span>
              <i className="storage-dms" /> Document system {bytes(usage.total)}
            </span>
            <span>
              <i className="storage-other" /> Other files{" "}
              {bytes(Math.max(0, drive.used - usage.total))}
            </span>
            <span>
              <i className="storage-free" /> Free {bytes(drive.free)}
            </span>
          </div>
          <dl>
            <dt>Drive {drive.root}</dt>
            <dd>
              <strong>{drive.percent}% full</strong> · {bytes(drive.used)} of{" "}
              {bytes(drive.total)}
            </dd>
            <dt>Records &amp; files</dt>
            <dd>
              {bytes(usage.files)} in files · {bytes(usage.database)} database
            </dd>
          </dl>
          {drive.level !== "ok" && (
            <div className={`storage-alert ${drive.level}`} role="alert">
              <TriangleAlert size={17} />
              <span>
                {drive.level === "critical"
                  ? "The drive is almost full. New files will be refused soon. Free up space or move the workspace to a larger drive."
                  : "The drive is getting full. Plan clean-up or more storage."}
              </span>
            </div>
          )}
        </>
      ) : (
        <p className="muted">Drive capacity is not available on this system.</p>
      )}
      {isDesktop && storage.root && (
        <>
          <code className="path-box">{storage.root}</code>
          <Button
            icon={FolderOpen}
            onClick={() => perform(() => unwrap(api.openDataFolder()))}
          >
            Open storage folder
          </Button>
        </>
      )}
    </section>
  );
}

function ScheduleCard({ schedule, perform }) {
  const [form, setForm] = useState({
    enabled: schedule.enabled,
    frequency: schedule.frequency,
    time: schedule.time,
    weekday: String(schedule.weekday),
    keep: String(schedule.keep),
  });
  const set = (k, v) => setForm((f) => ({ ...f, [k]: v }));
  const dirty =
    form.enabled !== schedule.enabled ||
    form.frequency !== schedule.frequency ||
    form.time !== schedule.time ||
    Number(form.weekday) !== schedule.weekday ||
    Number(form.keep) !== schedule.keep;
  const drive = schedule.backupDrive;
  return (
    <section className="panel settings-card schedule-card">
      <span className="settings-icon green">
        <CalendarClock size={25} />
      </span>
      <h2>Scheduled backups</h2>
      <p>
        Complete backups made automatically while this main-server app is open.
        A missed time (computer off) is caught up at the next start.
      </p>
      <div className="schedule-folder">
        <div>
          <small>Save scheduled backups to</small>
          <code>{schedule.folder || "No folder chosen yet"}</code>
          {schedule.folder && !schedule.folderAvailable && (
            <span className="schedule-warning">
              <TriangleAlert size={14} /> Folder not available. Connect the
              drive or choose another folder.
            </span>
          )}
          {drive && (
            <small>
              {bytes(drive.free)} free on {drive.root} ({drive.percent}% full)
            </small>
          )}
        </div>
        <Button
          icon={FolderOpen}
          onClick={() =>
            perform(
              () => unwrap(api.chooseBackupScheduleFolder()),
              "Backup folder saved.",
            )
          }
        >
          {schedule.folder ? "Change folder" : "Choose folder"}
        </Button>
      </div>
      <form
        className="schedule-form"
        onSubmit={(e) => {
          e.preventDefault();
          perform(
            () =>
              call("saveBackupSchedule", {
                ...form,
                weekday: Number(form.weekday),
                keep: Number(form.keep),
              }),
            form.enabled
              ? "Backup schedule saved."
              : "Scheduled backups turned off.",
          );
        }}
      >
        <label className="checkbox">
          <input
            type="checkbox"
            checked={form.enabled}
            onChange={(e) => set("enabled", e.target.checked)}
          />
          <span>Back up automatically</span>
        </label>
        <div className="schedule-grid">
          <Field label="How often">
            <SearchSelect
              noun="option"
              value={form.frequency}
              onChange={(v) => set("frequency", v)}
              options={[
                { value: "daily", label: "Every day" },
                { value: "weekly", label: "Once a week" },
              ]}
            />
          </Field>
          {form.frequency === "weekly" && (
            <Field label="Day">
              <SearchSelect
                noun="day"
                value={form.weekday}
                onChange={(v) => set("weekday", v)}
                options={WEEKDAY_NAMES.map((d, i) => ({
                  value: String(i),
                  label: d,
                }))}
              />
            </Field>
          )}
          <Field label="Time">
            <input
              type="time"
              required
              value={form.time}
              onChange={(e) => set("time", e.target.value)}
            />
          </Field>
          <Field
            label="Keep the latest"
            hint="Older scheduled backups are deleted. Manual backups are never touched."
          >
            <input
              type="number"
              min={1}
              max={100}
              required
              value={form.keep}
              onChange={(e) => set("keep", e.target.value)}
            />
          </Field>
        </div>
        <dl>
          <dt>Next backup</dt>
          <dd>
            {schedule.enabled && schedule.next
              ? dateTime(schedule.next)
              : "Not scheduled"}
          </dd>
          <dt>Last successful</dt>
          <dd>{dateTime(schedule.lastSuccess)}</dd>
        </dl>
        {schedule.lastError && (
          <div className="storage-alert critical" role="alert">
            <TriangleAlert size={17} />
            <span>Last scheduled backup failed: {schedule.lastError}</span>
          </div>
        )}
        <div className="settings-actions">
          <Button
            type="submit"
            icon={Check}
            variant="primary"
            disabled={!dirty}
          >
            Save schedule
          </Button>
          <Button
            type="button"
            icon={Download}
            disabled={!schedule.folder}
            onClick={() =>
              perform(
                () => call("runScheduledBackupNow"),
                "Backup saved to the scheduled folder.",
              )
            }
          >
            Back up now
          </Button>
        </div>
      </form>
    </section>
  );
}

function CleanupCard({ cleanup, perform, onReview }) {
  const [amount, setAmount] = useState(String(cleanup.amount));
  const [unit, setUnit] = useState(cleanup.unit);
  const dirty = Number(amount) !== cleanup.amount || unit !== cleanup.unit;
  return (
    <section className="panel settings-card cleanup-card">
      <span className="settings-icon amber">
        <Trash2 size={25} />
      </span>
      <h2>Archive clean-up</h2>
      <p>
        Archived documents older than this period are offered for permanent
        deletion. Nothing is deleted automatically: you review and confirm each
        clean-up.
      </p>
      <form
        className="cleanup-form"
        onSubmit={(e) => {
          e.preventDefault();
          perform(
            () => call("saveCleanupPolicy", { amount: Number(amount), unit }),
            "Clean-up period saved.",
          );
        }}
      >
        <Field label="Offer deletion after archived for">
          <input
            type="number"
            min={1}
            max={unit === "years" ? 100 : 1200}
            required
            value={amount}
            onChange={(e) => setAmount(e.target.value)}
          />
        </Field>
        <Field label="Unit">
          <SearchSelect
            noun="unit"
            value={unit}
            onChange={setUnit}
            options={[
              { value: "years", label: "Years" },
              { value: "months", label: "Months" },
            ]}
          />
        </Field>
        <Button type="submit" icon={Check} disabled={!dirty}>
          Save
        </Button>
      </form>
      <div className={`cleanup-status ${cleanup.eligible ? "due" : ""}`}>
        <strong>{cleanup.eligible.toLocaleString()}</strong>
        <span>
          archived document{cleanup.eligible === 1 ? "" : "s"} past{" "}
          {cleanup.amount} {cleanup.unit}
          {cleanup.eligible ? ` · ${bytes(cleanup.eligibleBytes)}` : ""}
        </span>
      </div>
      <Button
        icon={Trash2}
        variant={cleanup.eligible ? "danger" : ""}
        disabled={!cleanup.eligible}
        onClick={onReview}
      >
        Review for permanent deletion
      </Button>
      <small className="settings-hint">
        Check your records retention schedule (R.A. 9470) before deleting.
      </small>
    </section>
  );
}

function PurgeDialog({ lastBackup, cleanup, onClose, onDone }) {
  const [rows, setRows] = useState(null);
  const [selected, setSelected] = useState(new Set());
  const [confirm, setConfirm] = useState("");
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  useEffect(() => {
    call("purgeCandidates")
      .then((list) => {
        setRows(list);
        setSelected(new Set(list.map((d) => d.id)));
      })
      .catch((e) => setError(e.message));
  }, []);
  const chosen = (rows || []).filter((d) => selected.has(d.id));
  const total = chosen.reduce((n, d) => n + d.size, 0);
  const staleBackup =
    !lastBackup || Date.now() - new Date(lastBackup) > 86400000;
  const toggle = (id) =>
    setSelected((s) => {
      const next = new Set(s);
      next.has(id) ? next.delete(id) : next.add(id);
      return next;
    });
  return (
    <Modal
      title="Permanently delete archived documents"
      subtitle={`Archived longer than ${cleanup.amount} ${cleanup.unit}. Deleted documents, their revisions and files cannot be recovered except from a backup.`}
      onClose={busy ? () => {} : onClose}
      wide
    >
      <div className="modal-body">
        {staleBackup && (
          <div className="storage-alert warning" role="alert">
            <TriangleAlert size={17} />
            <span>
              {lastBackup
                ? `The last backup was ${dateTime(lastBackup)}.`
                : "There is no backup yet."}{" "}
              Create a backup first so these records can be recovered if needed.
            </span>
            {isDesktop && (
              <Button
                variant="small"
                icon={Download}
                onClick={async () => {
                  try {
                    if (await unwrap(api.backup()))
                      onDone(
                        "Backup saved. You can continue the clean-up.",
                        false,
                      );
                  } catch (e) {
                    setError(e.message);
                  }
                }}
              >
                Create backup
              </Button>
            )}
          </div>
        )}
        {!rows ? (
          !error && <p className="muted">Loading eligible documents…</p>
        ) : !rows.length ? (
          <Empty
            icon={Archive}
            title="Nothing to clean up"
            text="No archived documents are past the clean-up period."
          />
        ) : (
          <>
            <div className="purge-toolbar">
              <label className="checkbox">
                <input
                  type="checkbox"
                  checked={chosen.length === rows.length}
                  onChange={(e) =>
                    setSelected(
                      new Set(e.target.checked ? rows.map((d) => d.id) : []),
                    )
                  }
                />
                <span>Select all ({rows.length.toLocaleString()})</span>
              </label>
              <span className="muted">
                {chosen.length.toLocaleString()} selected · {bytes(total)}
              </span>
            </div>
            <div className="purge-list">
              <Paged id="purge" rows={rows} noun="document">
                {(page) => (
                  <div className="table-wrap">
                    <table>
                      <thead>
                        <tr>
                          <th aria-label="Select" />
                          <th>Document</th>
                          <th>Office</th>
                          <th className="col-optional">Archived</th>
                          <th className="col-optional">Size</th>
                        </tr>
                      </thead>
                      <tbody>
                        {page.map((d) => (
                          <tr key={d.id}>
                            <td>
                              <input
                                type="checkbox"
                                aria-label={`Select ${d.title}`}
                                checked={selected.has(d.id)}
                                onChange={() => toggle(d.id)}
                              />
                            </td>
                            <td>
                              <strong>{d.title}</strong>
                              <small className="purge-code">
                                {d.code} · {d.revisions} revision
                                {d.revisions === 1 ? "" : "s"}
                              </small>
                            </td>
                            <td>
                              <span className="office-tag">
                                {d.office_code}
                              </span>
                            </td>
                            <td className="col-optional">
                              {date(d.archived_at)}
                            </td>
                            <td className="col-optional">{bytes(d.size)}</td>
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  </div>
                )}
              </Paged>
            </div>
            <Field
              label="Type DELETE to confirm"
              hint="A record of each deletion is kept in the activity log."
            >
              <input
                value={confirm}
                autoComplete="off"
                onChange={(e) => setConfirm(e.target.value)}
                placeholder="DELETE"
              />
            </Field>
          </>
        )}
        {error && (
          <div className="error" role="alert">
            <AlertCircle size={18} />
            {error}
          </div>
        )}
      </div>
      <div className="modal-footer">
        <Button disabled={busy} onClick={onClose}>
          Cancel
        </Button>
        <Button
          variant="danger"
          icon={Trash2}
          disabled={busy || !chosen.length || confirm !== "DELETE"}
          onClick={async () => {
            setBusy(true);
            setError("");
            try {
              const result = await call("purgeDocuments", {
                ids: chosen.map((d) => d.id),
                confirm,
              });
              onDone(
                `${result.deleted.toLocaleString()} document${result.deleted === 1 ? "" : "s"} permanently deleted · ${bytes(result.bytes)} freed.`,
              );
            } catch (e) {
              setError(e.message);
            } finally {
              setBusy(false);
            }
          }}
        >
          {busy
            ? "Deleting…"
            : `Permanently delete ${chosen.length.toLocaleString()}`}
        </Button>
      </div>
    </Modal>
  );
}

/** Banners shown on every page: storage running out (everyone), failed
 * scheduled backups and archive clean-up due (DCO). Dismissible per visit. */
function SystemAlerts({ storage, maintenance, isDco, onSettings, onReview }) {
  const [dismissed, setDismissed] = useState(new Set());
  const alerts = [];
  const drive = storage?.drive;
  if (drive && drive.level !== "ok")
    alerts.push({
      id: `drive-${drive.level}`,
      level: drive.level,
      text: isDco
        ? `The records drive is ${drive.percent}% full (${bytes(drive.free)} free). ${drive.level === "critical" ? "New files will be refused soon." : "Plan clean-up or more storage."}`
        : `The records server is running low on storage (${drive.percent}% full). Tell the Document Control Officer.${drive.level === "critical" ? " Uploads may fail." : ""}`,
      action: isDco && ["Storage settings", onSettings],
    });
  const backupDrive = maintenance?.schedule?.backupDrive;
  // Same drive as the records: the warning above already covers it.
  if (
    isDco &&
    backupDrive &&
    backupDrive.level !== "ok" &&
    backupDrive.root !== drive?.root
  )
    alerts.push({
      id: `backup-drive-${backupDrive.level}`,
      level: backupDrive.level,
      text: `The backup drive ${backupDrive.root} is ${backupDrive.percent}% full (${bytes(backupDrive.free)} free). Scheduled backups may fail.`,
      action: ["Backup settings", onSettings],
    });
  if (isDco && maintenance?.schedule?.enabled && maintenance.schedule.lastError)
    alerts.push({
      id: "backup-failed",
      level: "critical",
      text: `Scheduled backup failed: ${maintenance.schedule.lastError}`,
      action: ["Backup settings", onSettings],
    });
  if (isDco && maintenance?.cleanup?.eligible)
    alerts.push({
      id: `cleanup-${maintenance.cleanup.eligible}`,
      level: "warning",
      text: `${maintenance.cleanup.eligible.toLocaleString()} archived document${maintenance.cleanup.eligible === 1 ? " has" : "s have"} been archived for over ${maintenance.cleanup.amount} ${maintenance.cleanup.unit}. Review ${maintenance.cleanup.eligible === 1 ? "it" : "them"} for permanent deletion.`,
      action: ["Review", onReview],
    });
  const visible = alerts.filter((a) => !dismissed.has(a.id));
  if (!visible.length) return null;
  return (
    <div className="system-alerts">
      {visible.map((a) => (
        <div
          key={a.id}
          className={`system-alert ${a.level}`}
          role={a.level === "critical" ? "alert" : "status"}
        >
          <TriangleAlert size={18} aria-hidden="true" />
          <span>{a.text}</span>
          {a.action && (
            <Button variant="small" onClick={a.action[1]}>
              {a.action[0]}
            </Button>
          )}
          <button
            type="button"
            className="icon-button"
            aria-label="Dismiss"
            onClick={() => setDismissed((d) => new Set(d).add(a.id))}
          >
            <X size={16} />
          </button>
        </div>
      ))}
    </div>
  );
}

// Search matches inside document text arrive with \u0002…\u0003 around the
// matched words (see content.cjs searchContent).
function Snippet({ text }) {
  return (
    <small className="content-snippet">
      <ScanText size={13} aria-hidden="true" />
      <span>
        {text
          .split(/[\u0002\u0003]/)
          .map((part, i) => (i % 2 ? <mark key={i}>{part}</mark> : part))}
      </span>
    </small>
  );
}

const REVISION_STATUS = {
  current: ["Current revision", "ok"],
  obsolete: ["Outdated revision", "warn"],
  newer: ["Newer than the official list", "info"],
};
function FormCodeTag({ code, revision, status }) {
  if (!code) return null;
  return (
    <span
      className={`form-code-tag ${status === "obsolete" ? "obsolete" : ""}`}
      title={
        status === "obsolete"
          ? "This copy uses an outdated revision of the official form"
          : "Official form code printed on the document"
      }
    >
      {code}
      {revision !== null && revision !== undefined ? ` · Rev. ${revision}` : ""}
    </span>
  );
}

const READ_METHODS = {
  docx: "Word document",
  xlsx: "Excel workbook",
  pptx: "PowerPoint file",
  pdf: "PDF text",
  ocr: "Scanned image · text recognition",
  text: "Text file",
  "pdf-no-text": "PDF without readable text",
  none: "File type without text",
};
const prettyDate = (value) =>
  value
    ? new Date(`${value}T00:00:00`).toLocaleDateString(undefined, {
        year: "numeric",
        month: "short",
        day: "numeric",
      })
    : "";

/** What the server read from a chosen file, and what it filled in. */
function DocumentReading({ reading, isDco, onUndo }) {
  if (reading.status === "reading")
    return (
      <div className="doc-reading" role="status">
        <div className="doc-reading-head">
          <span className="spinner" aria-hidden="true" />
          <strong>Reading the document…</strong>
        </div>
        <small>
          Looking for the official form code in the header and footer. Scanned
          pages take a few seconds.
        </small>
      </div>
    );
  if (reading.status === "failed")
    return (
      <div className="doc-reading muted-reading" role="status">
        <div className="doc-reading-head">
          <ScanText size={17} />
          <strong>This file could not be read</strong>
        </div>
        <small>{reading.error} Fill in the details below.</small>
      </div>
    );
  const a = reading.analysis;
  const c = a.code;
  const [statusLabel, statusTone] =
    REVISION_STATUS[c?.revisionStatus] ||
    (c?.match === "unregistered"
      ? ["Not in the official list", "warn"]
      : c && c.revision === null
        ? ["Revision not printed", "info"]
        : []);
  const labels = {
    title: "title",
    office_id: "filing office",
    template_id: "form template",
  };
  return (
    <div className={`doc-reading ${c ? "" : "muted-reading"}`} role="status">
      <div className="doc-reading-head">
        <ScanText size={17} />
        <strong>Read from the document</strong>
        <span className="doc-reading-method">
          {READ_METHODS[a.method] || a.method}
        </span>
      </div>
      {!a.textFound ? (
        <small>
          {a.method === "none"
            ? "This file type has no text to read."
            : "No readable text was found. For scans, use a clear, well-lit photo."}{" "}
          Fill in the details below.
        </small>
      ) : c ? (
        <>
          <div className="doc-reading-code">
            <code>{c.code}</code>
            {statusLabel && (
              <span className={`reading-badge ${statusTone}`}>
                {statusLabel}
              </span>
            )}
          </div>
          {c.form && <div className="doc-reading-name">{c.form.name}</div>}
          <dl className="doc-reading-facts">
            <dt>Revision</dt>
            <dd>
              {c.revision === null ? "Not printed" : `Rev. ${c.revision}`}
              {c.effective ? ` · effective ${prettyDate(c.effective)}` : ""}
            </dd>
            <dt>Cluster</dt>
            <dd>
              {c.cluster.code}
              {c.cluster.name ? ` — ${c.cluster.name}` : ""}
            </dd>
            <dt>Form owner</dt>
            <dd>
              {c.owner.code}
              {c.owner.name ? ` — ${c.owner.name}` : ""}
            </dd>
            {isDco && a.office && (
              <>
                <dt>Issuing office</dt>
                <dd>
                  {a.office.code} — {a.office.name}
                  <small> (from “{a.office.evidence}”)</small>
                </dd>
              </>
            )}
          </dl>
          {c.revisionStatus === "obsolete" && c.form && (
            <div className="reading-warning">
              <TriangleAlert size={15} />
              <span>
                The official list has Rev. {c.form.revision}
                {c.form.effective
                  ? ` (effective ${prettyDate(c.form.effective)})`
                  : ""}
                . You can still file this copy; it will be flagged as an
                outdated form. Use the current form for new submissions.
              </span>
            </div>
          )}
          {c.revisionStatus === "newer" && c.form && (
            <small>
              The official list still shows Rev. {c.form.revision}; it may need
              refreshing.
            </small>
          )}
        </>
      ) : (
        <small>
          No official BISU form code was found in the header or footer.
          {a.template
            ? ` Matched the “${a.template.name}” template by its keywords.`
            : ""}
          {isDco && a.office
            ? ` The header names ${a.office.code} — ${a.office.name}.`
            : ""}
        </small>
      )}
      {a.notes?.map((n) => (
        <small key={n} className="doc-reading-note">
          {n}
        </small>
      ))}
      {!!reading.applied?.length && (
        <div className="doc-reading-applied">
          <Check size={15} />
          <span>
            Filled in the{" "}
            {reading.applied
              .map((k) => labels[k])
              .join(", ")
              .replace(/, ([^,]*)$/, " and $1")}
            . Check before saving.
          </span>
          <button type="button" className="text-button" onClick={onUndo}>
            <Undo2 size={14} /> Undo
          </button>
        </div>
      )}
      {c?.form && !a.template && (
        <small className="doc-reading-note">
          {c.code} is not a template yet. The DCO adds it under Form templates
          with its blank form file.
        </small>
      )}
    </div>
  );
}

/** What was read from a blank form chosen for a template. */
function TemplateReading({ reading, onUndo }) {
  if (reading.status === "reading")
    return (
      <div className="doc-reading" role="status">
        <div className="doc-reading-head">
          <span className="spinner" aria-hidden="true" />
          <strong>Reading the blank form…</strong>
        </div>
        <small>Looking for its form code, title and revision.</small>
      </div>
    );
  if (reading.status === "failed" || reading.result?.ok === false)
    return (
      <div className="code-check bad" role="alert">
        <AlertCircle size={16} />
        <span>{reading.error || reading.result.reason}</span>
      </div>
    );
  const r = reading.result;
  const c = r.code;
  const labels = {
    name: "name",
    form_code: "form code",
    keywords: "keywords",
    campus_wide: "availability",
    office_id: "office",
    retention_years: "retention",
  };
  return (
    <div className={`doc-reading ${c ? "" : "muted-reading"}`} role="status">
      <div className="doc-reading-head">
        <ScanText size={17} />
        <strong>Read from the blank form</strong>
        <span className="doc-reading-method">
          {READ_METHODS[r.method] || r.method}
        </span>
      </div>
      {c ? (
        <>
          <div className="doc-reading-code">
            <code>{c.code}</code>
            {c.newForm ? (
              <span className="reading-badge info">New BISU form</span>
            ) : c.revisionStatus === "newer" ? (
              <span className="reading-badge info">Newer revision</span>
            ) : c.revisionStatus === "obsolete" ? (
              <span className="reading-badge warn">Outdated revision</span>
            ) : c.listed ? (
              <span className="reading-badge ok">In the official list</span>
            ) : null}
          </div>
          <div className="doc-reading-name">{r.name}</div>
          <dl className="doc-reading-facts">
            <dt>Revision</dt>
            <dd>
              {c.revision === null ? "Not printed" : `Rev. ${c.revision}`}
              {c.effective ? ` · effective ${prettyDate(c.effective)}` : ""}
            </dd>
            <dt>Cluster</dt>
            <dd>
              {c.cluster.code}
              {c.cluster.name ? ` — ${c.cluster.name}` : ""}
            </dd>
            <dt>Form owner</dt>
            <dd>
              {c.owner.code}
              {c.owner.name ? ` — ${c.owner.name}` : ""}
            </dd>
          </dl>
          {c.notOfficial && (
            <div className="reading-warning">
              <TriangleAlert size={15} />
              <span>
                Not treated as an official BISU form: {c.notOfficial} It can
                still be a template for an office, with its code as typed.
              </span>
            </div>
          )}
          {c.newForm && (
            <small>
              {c.code} is not in the official BISU list yet. Saving adds it,
              with the name and revision above.
            </small>
          )}
          {c.revisionStatus === "newer" && (
            <small>
              The official list has Rev. {c.listedRevision}. Saving updates it
              to Rev. {c.revision}.
            </small>
          )}
          {c.revisionStatus === "obsolete" && (
            <div className="reading-warning">
              <TriangleAlert size={15} />
              <span>
                This is an outdated revision: the official list has Rev.{" "}
                {c.listedRevision}. Offices should get the current form.
              </span>
            </div>
          )}
        </>
      ) : (
        <small>
          No BISU form code was found on this file. Type the form's code below;
          title read: <strong>{r.name}</strong>.
        </small>
      )}
      {r.existing && (
        <div className="reading-warning">
          <TriangleAlert size={15} />
          <span>
            {c.code} is already the template “{r.existing.name}”
            {r.existing.hasFile ? "" : " (without a blank form)"}. To replace
            its file, edit that template instead.
          </span>
        </div>
      )}
      {r.notes?.map((n) => (
        <small key={n} className="doc-reading-note">
          {n}
        </small>
      ))}
      {!!reading.applied?.length && (
        <div className="doc-reading-applied">
          <Check size={15} />
          <span>
            Filled in the{" "}
            {reading.applied
              .map((k) => labels[k])
              .filter(Boolean)
              .join(", ")
              .replace(/, ([^,]*)$/, " and $1")}
            . Check before saving.
          </span>
          <button type="button" className="text-button" onClick={onUndo}>
            <Undo2 size={14} /> Undo
          </button>
        </div>
      )}
    </div>
  );
}

const FILE_KINDS = { docx: "Word", xlsx: "Excel", pdf: "PDF" };

/** The form library as a table: filter by who can use a form, then use it. */
function TemplateLibrary({
  templates,
  offices,
  user,
  isDco,
  onUse,
  onEdit,
  onPreview,
  onDownload,
  onAdd,
  onImport,
}) {
  const [q, setQ] = useState("");
  const [scope, setScope] = useState("");
  // DCO: templates whose blank form doesn't show their official code.
  const [blankProblems, setBlankProblems] = useState({});
  const blankKey = templates.map((t) => `${t.id}:${t.file_id}`).join(",");
  useEffect(() => {
    if (!isDco) return;
    let live = true;
    call("checkTemplateBlanks")
      .then((p) => live && setBlankProblems(p || {}))
      .catch(() => {});
    return () => {
      live = false;
    };
  }, [blankKey, isDco]);
  const needle = q.trim().toLowerCase();
  const own = offices.find((o) => o.id === user.office_id);
  const missing = templates.filter((t) => !t.file_id).length;
  const scopes = [
    {
      value: "campus",
      label: "All offices (campus-wide)",
      detail: "Shared forms every office uses",
    },
    ...(isDco
      ? officeOptions(
          offices.filter((o) =>
            templates.some((t) => !t.campus_wide && t.office_id === o.id),
          ),
        ).map((o) => ({ ...o, detail: "Only this office" }))
      : own
        ? [
            {
              value: own.id,
              label: `${own.code} only`,
              detail: "Forms for your office",
            },
          ]
        : []),
    ...(isDco && missing
      ? [
          {
            value: "missing",
            label: "Missing blank form",
            detail: "Needs a file",
          },
        ]
      : []),
  ];
  const rows = templates.filter(
    (t) =>
      (!scope ||
        (scope === "campus"
          ? t.campus_wide
          : scope === "missing"
            ? !t.file_id
            : !t.campus_wide && t.office_id === scope)) &&
      (!needle ||
        `${t.name} ${t.form_code} ${t.keywords || ""} ${t.office_code} ${t.original_name || ""}`
          .toLowerCase()
          .includes(needle)),
  );
  const kind = (name) =>
    FILE_KINDS[
      String(name || "")
        .split(".")
        .pop()
        .toLowerCase()
    ] || "File";
  return (
    <section className="panel">
      <div className="section-heading">
        <div>
          <h2>Form library</h2>
          <p>
            Use a template to submit a completed form: upload the filled-in
            file, or scan the paper copy with a phone and the digital form is
            filled in for you.
          </p>
        </div>
        <span className="count">
          {rows.length === templates.length
            ? `${templates.length} ${templates.length === 1 ? "template" : "templates"}`
            : `${rows.length} of ${templates.length}`}
        </span>
      </div>
      {isDco && Object.keys(blankProblems).length > 0 && (
        <div className="info-strip import-hint" role="alert">
          <TriangleAlert size={17} />
          <span>
            {Object.entries(blankProblems)
              .map(
                ([id, problem]) =>
                  `${templates.find((t) => t.id === id)?.name}: ${problem}`,
              )
              .join(" ")}{" "}
            Edit the template to attach the right file.
          </span>
        </div>
      )}
      {isDco && missing > 0 && (
        <div className="info-strip import-hint">
          <TriangleAlert size={17} />
          <span>
            {missing} template{missing === 1 ? " has" : "s have"} no blank form.
            A template is its blank form: edit each one to attach the file, or
            import the files in bulk.
          </span>
          <Button variant="small" icon={FolderOpen} onClick={onImport}>
            Import blank forms
          </Button>
        </div>
      )}
      {templates.length > 0 && (
        <div className="toolbar">
          <div className="filter-search">
            <Search size={17} />
            <input
              aria-label="Search templates"
              placeholder="Search by name, code or keyword"
              value={q}
              onChange={(e) => setQ(e.target.value)}
            />
            {q && (
              <button
                className="icon-button"
                aria-label="Clear search"
                onClick={() => setQ("")}
              >
                <X size={14} />
              </button>
            )}
          </div>
          <SearchSelect
            id="template-scope"
            className="toolbar-select"
            aria-label="Available to"
            value={scope}
            onChange={setScope}
            emptyLabel="Available to: everyone"
            noun="choice"
            options={scopes}
          />
        </div>
      )}
      {rows.length ? (
        <Paged
          id="templates"
          rows={rows}
          noun="template"
          resetKey={`${needle}|${scope}`}
        >
          {(page) => (
            <div className="table-wrap">
              <table className="template-table">
                <thead>
                  <tr>
                    <th>Form</th>
                    <th>Available to</th>
                    <th className="col-optional">Blank form</th>
                    <th className="col-optional">Retention</th>
                    <th aria-label="Actions" />
                  </tr>
                </thead>
                <tbody>
                  {page.map((t) => (
                    <tr key={t.id}>
                      <td>
                        <strong className="template-name">{t.name}</strong>
                        <span className="template-sub">
                          <FormCodeTag code={t.form_code} />
                          {!t.file_id && (
                            <span className="reading-badge warn">
                              No blank form attached
                            </span>
                          )}
                          {blankProblems[t.id] && (
                            <span
                              className="reading-badge warn"
                              title={blankProblems[t.id]}
                            >
                              Wrong blank form?
                            </span>
                          )}
                        </span>
                      </td>
                      <td>
                        {t.campus_wide ? (
                          <span
                            className="office-tag campus"
                            title="Every office can use this form"
                          >
                            All offices
                          </span>
                        ) : (
                          <span className="office-tag" title={t.office_name}>
                            {t.office_code}
                          </span>
                        )}
                      </td>
                      <td className="col-optional">
                        {t.file_id ? (
                          <span className="template-file">
                            <span
                              className={`file-icon ${String(t.original_name).split(".").pop().toLowerCase()}`}
                            >
                              <FileText size={16} />
                            </span>
                            <span>
                              <small>{t.original_name}</small>
                              <small className="muted">
                                {kind(t.original_name)}
                              </small>
                            </span>
                          </span>
                        ) : (
                          <span className="muted">—</span>
                        )}
                      </td>
                      <td className="col-optional muted">
                        {t.retention_years} years
                      </td>
                      <td>
                        <div className="template-actions-row">
                          <Button
                            variant="primary"
                            icon={FileCheck2}
                            onClick={() => onUse(t)}
                          >
                            Use template
                          </Button>
                          {t.file_id && (
                            <button
                              className="icon-button"
                              aria-label={`Preview ${t.name}`}
                              title="Preview the blank form"
                              onClick={() => onPreview(t)}
                            >
                              <Eye size={16} />
                            </button>
                          )}
                          {t.file_id && (
                            <button
                              className="icon-button"
                              aria-label={`Download ${t.name}`}
                              title="Download the blank form"
                              onClick={() => onDownload(t)}
                            >
                              <Download size={16} />
                            </button>
                          )}
                          {isDco && (
                            <button
                              className="icon-button"
                              aria-label={`Edit ${t.name}`}
                              title="Edit template"
                              onClick={() => onEdit(t)}
                            >
                              <Pencil size={16} />
                            </button>
                          )}
                        </div>
                      </td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          )}
        </Paged>
      ) : templates.length ? (
        <Empty
          icon={Search}
          title="No matching templates"
          text="Try a different name, code, or availability."
          action={
            <Button
              onClick={() => {
                setQ("");
                setScope("");
              }}
            >
              Clear filters
            </Button>
          }
        />
      ) : (
        <Empty
          icon={BookOpen}
          title="Build your form library"
          text="Add each form from its blank form file (Word, Excel or PDF): its code, title and revision are read from it."
          action={
            isDco && (
              <div className="empty-actions">
                <Button icon={Plus} variant="primary" onClick={onAdd}>
                  Add a template
                </Button>
                <Button icon={FolderOpen} onClick={onImport}>
                  Import blank forms
                </Button>
              </div>
            )
          }
        />
      )}
    </section>
  );
}

/**
 * Preview of a file that is chosen or uploaded but not saved yet. Rendered
 * outside the form it belongs to, so its buttons and Escape only affect it.
 */
function FilePreviewModal({ state, onClose }) {
  return createPortal(
    <Modal
      title={state.preview?.name || state.name || "Preview"}
      subtitle="Preview before saving. Nothing is saved yet."
      onClose={onClose}
      wide
    >
      <div className="preview-body">
        {state.status === "loading" ? (
          <p className="muted pending-preview-loading" role="status">
            Opening the file…
          </p>
        ) : state.error ? (
          <div className="error" role="alert">
            <AlertCircle size={18} />
            {state.error}
          </div>
        ) : state.preview.unsupported ? (
          <Empty
            icon={FileText}
            title="No preview for this file"
            text={
              state.preview.note ||
              "This file type or size can't be shown here (over 25 MB for Office files, 60 MB for PDFs and images). You can still save it."
            }
          />
        ) : (
          <DocumentPreview preview={state.preview} />
        )}
      </div>
      <div className="modal-footer">
        <Button type="button" variant="primary" onClick={onClose}>
          Close preview
        </Button>
      </div>
    </Modal>,
    document.body,
  );
}
/** Opens previews of not-yet-saved files: returns [state, open, close]. */
function usePendingPreview() {
  const [state, setState] = useState(null);
  const open = async (name, load) => {
    setState({ status: "loading", name });
    try {
      setState({ status: "ready", preview: await unwrap(load()) });
    } catch (e) {
      setState({ status: "ready", name, error: e.message });
    }
  };
  return [state, open, () => setState(null)];
}

// Where a requested change is: a page (with a box drawn on it), or a note.
const changeWhere = (i) =>
  i.page ? `Page ${i.page}` : i.location || "Whole document";
const CHANGE_STATUS = {
  open: ["To revise", "warn"],
  resolved: ["Fixed, to check", "info"],
  accepted: ["Accepted", "ok"],
  waived: ["Closed", "muted"],
};

/**
 * "Needs revision": the reviewer marks what to revise. Drag a box over a
 * part of the document and describe the change, or add a general change.
 * Changes fixed in the last revision can be reopened if they weren't.
 */
function RevisionRequestDialog({ doc, details, onClose, onDone }) {
  const [preview, setPreview] = useState(null);
  const [error, setError] = useState("");
  const [busy, setBusy] = useState(false);
  const [items, setItems] = useState([]);
  const [focus, setFocus] = useState(null);
  const [drawing, setDrawing] = useState(true);
  const [reopen, setReopen] = useState(() => new Set());
  const textRefs = useRef({});
  const existing = details?.revisionItems || [];
  const checking = existing.filter((i) => i.status === "resolved");
  const stillOpen = existing.filter((i) => i.status === "open");
  const firstNumber = existing.reduce((n, i) => Math.max(n, i.number), 0) + 1;
  useEffect(() => {
    unwrap(api.preview(doc.id))
      .then(setPreview)
      .catch((e) => setError(e.message));
  }, [doc.id]);
  useEffect(() => {
    if (focus) textRefs.current[focus]?.focus();
  }, [focus]);
  const numbered = items.map((it, n) => ({
    ...it,
    id: it.key,
    number: firstNumber + n,
    status: "open",
  }));
  // Earlier marked changes, shown on this version to check the same spot.
  const earlier = existing.filter(
    (i) => i.page && i.w && (i.status === "open" || i.status === "resolved"),
  );
  const annotations = useMemo(
    () => ({
      items: [...earlier, ...numbered],
      drawing,
      focus,
      onSelect: setFocus,
      onDraw: (page, box) => {
        const key = `new-${Date.now()}-${Math.random().toString(36).slice(2, 7)}`;
        setItems((list) => [
          ...list,
          { key, page, ...box, text: "", location: "" },
        ]);
        setFocus(key);
      },
    }),
    [items, drawing, focus],
  );
  const update = (key, change) =>
    setItems((list) =>
      list.map((i) => (i.key === key ? { ...i, ...change } : i)),
    );
  const count = items.length + reopen.size;
  const submit = async () => {
    setError("");
    if (items.some((i) => !i.text.trim())) {
      setError("Describe what needs to be revised for every marked part.");
      setFocus(items.find((i) => !i.text.trim()).key);
      return;
    }
    if (!count && !stillOpen.length) {
      setError(
        "Mark at least one part of the document, or add a general change.",
      );
      return;
    }
    setBusy(true);
    try {
      await call("requestRevision", {
        id: doc.id,
        items: items.map(({ text, location, page, x, y, w, h }) => ({
          text,
          location,
          page,
          x,
          y,
          w,
          h,
        })),
        reopen: [...reopen],
      });
      await onDone(
        `Sent back for revision${items.length ? ` with ${items.length} requested change${items.length === 1 ? "" : "s"}` : ""}.`,
      );
    } catch (e) {
      setError(e.message);
      setBusy(false);
    }
  };
  return (
    <Modal
      title={`Needs revision: ${doc.title}`}
      subtitle="Mark exactly what to revise: drag a box over the part of the document, then describe the change. The uploader sees each change on the document."
      onClose={busy ? () => {} : onClose}
      wide
    >
      <div className="modal-body review-body">
        <div className="review-document">
          <div className="review-tools">
            <label className="checkbox">
              <input
                type="checkbox"
                checked={drawing}
                onChange={(e) => setDrawing(e.target.checked)}
              />
              <span>Mark parts on the document</span>
            </label>
            <small className="muted">
              {drawing
                ? "Drag over the part that needs changing."
                : "Scroll and read; turn marking on to add boxes."}
            </small>
          </div>
          <div className="review-preview">
            {!preview ? (
              <p className="muted pending-preview-loading">
                {error || "Opening the document…"}
              </p>
            ) : preview.unsupported ? (
              <Empty
                icon={FileText}
                title="No preview for this file"
                text="Describe the changes as general changes, with where they are."
              />
            ) : (
              <DocumentPreview preview={preview} annotations={annotations} />
            )}
          </div>
        </div>
        <aside className="review-changes" aria-label="Requested changes">
          <h3>
            Changes to make <span className="count">{items.length}</span>
          </h3>
          {!items.length && (
            <p className="muted review-empty">
              No changes yet. Drag a box over the document, or add a general
              change.
            </p>
          )}
          {numbered.map((i) => (
            <div
              key={i.key}
              className={`change-card ${focus === i.key ? "focused" : ""}`}
              onClick={() => setFocus(i.key)}
            >
              <div className="change-card-head">
                <span className="change-number">{i.number}</span>
                {i.page ? (
                  <span className="change-where">
                    Page {i.page} · marked area
                  </span>
                ) : (
                  <input
                    className="change-location"
                    aria-label={`Where is change ${i.number}?`}
                    placeholder="Where (e.g. Section 2, table row 4)"
                    maxLength={200}
                    value={i.location}
                    onChange={(e) =>
                      update(i.key, { location: e.target.value })
                    }
                  />
                )}
                <button
                  type="button"
                  className="icon-button"
                  aria-label={`Remove change ${i.number}`}
                  onClick={(e) => {
                    e.stopPropagation();
                    setItems((list) => list.filter((x) => x.key !== i.key));
                  }}
                >
                  <Trash2 size={15} />
                </button>
              </div>
              <textarea
                ref={(el) => (textRefs.current[i.key] = el)}
                aria-label={`What needs to be revised (change ${i.number})`}
                placeholder="What needs to be revised, and how?"
                rows={2}
                maxLength={1000}
                value={i.text}
                onChange={(e) => update(i.key, { text: e.target.value })}
              />
            </div>
          ))}
          <Button
            type="button"
            icon={Plus}
            onClick={() => {
              const key = `new-${Date.now()}`;
              setItems((list) => [
                ...list,
                { key, page: null, text: "", location: "" },
              ]);
              setFocus(key);
            }}
          >
            Add a general change
          </Button>
          {checking.length > 0 && (
            <div className="review-previous">
              <h4>Fixed in the latest revision: check them</h4>
              {checking.map((i) => (
                <div
                  key={i.id}
                  className={`change-card previous ${reopen.has(i.id) ? "reopen" : ""}`}
                >
                  <div className="change-card-head">
                    <span className="change-number">{i.number}</span>
                    <span className="change-where">{changeWhere(i)}</span>
                  </div>
                  <p>{i.text}</p>
                  {i.resolution && (
                    <small className="muted">Uploader: “{i.resolution}”</small>
                  )}
                  <label className="checkbox">
                    <input
                      type="checkbox"
                      checked={reopen.has(i.id)}
                      onChange={(e) =>
                        setReopen((set) => {
                          const next = new Set(set);
                          e.target.checked ? next.add(i.id) : next.delete(i.id);
                          return next;
                        })
                      }
                    />
                    <span>Not fixed: ask again</span>
                  </label>
                </div>
              ))}
              <small className="muted">
                Fixes you don't reopen are accepted.
              </small>
            </div>
          )}
          {stillOpen.length > 0 && (
            <small className="muted">
              {stillOpen.length} earlier change
              {stillOpen.length === 1 ? " is" : "s are"} still open and stay
              requested.
            </small>
          )}
        </aside>
        {error && preview && (
          <div className="error review-error" role="alert">
            <AlertCircle size={18} />
            {error}
          </div>
        )}
      </div>
      <div className="modal-footer">
        <Button disabled={busy} onClick={onClose}>
          Cancel
        </Button>
        <Button
          variant="primary"
          icon={AlertCircle}
          disabled={busy}
          onClick={submit}
        >
          {busy
            ? "Sending…"
            : `Send back for revision${count ? ` (${count})` : ""}`}
        </Button>
      </div>
    </Modal>
  );
}

/** Requested changes of a document, by status, for its details panel. */
function ChangesList({ items, onShow }) {
  if (!items.length) return null;
  const active = items.filter(
    (i) => i.status === "open" || i.status === "resolved",
  );
  const closed = items.filter(
    (i) => i.status === "accepted" || i.status === "waived",
  );
  const row = (i) => (
    <div key={i.id} className={`change-row ${i.status}`}>
      <span className="change-number">{i.number}</span>
      <div>
        <strong>{i.text}</strong>
        <small>
          {changeWhere(i)} · requested by {i.author} on v
          {i.reviewed_version || "?"}
        </small>
        {i.resolution && (
          <small className="change-resolution">
            Fixed in v{i.resolved_version}: “{i.resolution}”
          </small>
        )}
        {!i.resolution && i.resolved_version && (
          <small className="change-resolution">
            Fixed in v{i.resolved_version}
          </small>
        )}
        {i.reopened > 0 && (
          <small className="warn-text">Reopened: not fixed yet</small>
        )}
      </div>
      <span className={`reading-badge ${CHANGE_STATUS[i.status][1]}`}>
        {CHANGE_STATUS[i.status][0]}
      </span>
      {i.page && i.w ? (
        <button
          type="button"
          className="icon-button"
          aria-label={`Show change ${i.number} on the document`}
          onClick={() => onShow(i)}
        >
          <Eye size={15} />
        </button>
      ) : null}
    </div>
  );
  return (
    <section className="revision-section changes-section">
      <h3>
        Requested changes <span className="count">{active.length}</span>
      </h3>
      {active.length ? (
        active.map(row)
      ) : (
        <p className="muted">All requested changes are closed.</p>
      )}
      {closed.length > 0 && (
        <details className="changes-closed">
          <summary>{closed.length} closed</summary>
          {closed.map(row)}
        </details>
      )}
    </section>
  );
}

const REPORT_GROUPS = [
  { value: "office", label: "Office" },
  { value: "status", label: "Status" },
  { value: "template", label: "Form" },
  { value: "month", label: "Month filed" },
];
const REPORT_ICONS = {
  register: ClipboardList,
  status: ChartColumn,
  retention: CalendarClock,
  requests: Inbox,
  changes: PenLine,
  forms: FileStack,
  activity: Activity,
};
const BLANK_FILTERS = {
  from: "",
  to: "",
  office_id: "",
  status: "",
  group: "office",
  requestStatus: "",
  changeStatus: "",
};
const today = () => new Date().toISOString().slice(0, 10);
const daysFrom = (n) =>
  new Date(Date.now() + n * 86400000).toISOString().slice(0, 10);

/**
 * Reports: choose a report and filters; the report (official BISU header,
 * grouped table with totals) previews here, then prints or saves as PDF or
 * Excel. Office administrators report on their own office.
 */
function ReportsPage({ isDco, offices, user, perform }) {
  const [catalog, setCatalog] = useState([]);
  const [report, setReport] = useState("register");
  const [filters, setFilters] = useState(BLANK_FILTERS);
  const [preview, setPreview] = useState(null);
  const [loading, setLoading] = useState(false);
  const [error, setError] = useState("");
  const frame = useRef(null);
  useEffect(() => {
    call("reportCatalog")
      .then(setCatalog)
      .catch((e) => setError(e.message));
  }, []);
  const def = catalog.find((r) => r.id === report);
  const params = {
    report,
    ...filters,
    office_id: isDco ? filters.office_id : user.office_id,
  };
  const key = JSON.stringify(params);
  // The preview follows the choices (shortly after the last change).
  useEffect(() => {
    if (!def) return;
    let live = true;
    setLoading(true);
    const timer = setTimeout(async () => {
      try {
        const result = await call("reportPreview", params);
        if (live) {
          setPreview(result);
          setError("");
        }
      } catch (e) {
        if (live) setError(e.message);
      } finally {
        if (live) setLoading(false);
      }
    }, 250);
    return () => {
      live = false;
      clearTimeout(timer);
    };
  }, [key, !!def]);
  // Fit the A4 sheet to the preview's width.
  const fit = () => {
    const doc = frame.current?.contentDocument;
    const sheet = doc?.querySelector(".sheet");
    if (!sheet) return;
    doc.body.style.zoom = "";
    const width = sheet.offsetWidth + 24;
    doc.body.style.zoom = String(
      Math.min(1, frame.current.clientWidth / width),
    );
  };
  useEffect(() => {
    const el = frame.current;
    if (!el) return;
    const observer = new ResizeObserver(fit);
    observer.observe(el);
    return () => observer.disconnect();
  }, [preview]);
  const set = (k, v) => setFilters((f) => ({ ...f, [k]: v }));
  const has = (f) => def?.filters.includes(f);
  const quick =
    report === "retention"
      ? [
          ["Next 30 days", today(), daysFrom(30)],
          ["Next 90 days", today(), daysFrom(90)],
          ["Overdue", "2000-01-01", daysFrom(-1)],
        ]
      : [
          ["This month", today().slice(0, 8) + "01", today()],
          ["This year", today().slice(0, 5) + "01-01", today()],
          ["All dates", "", ""],
        ];
  const CurrentIcon = REPORT_ICONS[report] || FileText;
  return (
    <div className="reports-layout">
      <aside className="reports-side">
        <section className="panel reports-choices">
          <div className="report-panel-head">
            <span className="soft-icon">
              <FileBarChart size={17} />
            </span>
            <div>
              <h2>Choose a report</h2>
              <p>
                {catalog.length
                  ? `${catalog.length} reports available`
                  : "Loading…"}
              </p>
            </div>
          </div>
          <div className="report-list" role="radiogroup" aria-label="Report">
            {catalog.map((r) => {
              const Icon = REPORT_ICONS[r.id] || FileText;
              return (
                <button
                  key={r.id}
                  type="button"
                  role="radio"
                  aria-checked={report === r.id}
                  className={`report-option ${report === r.id ? "active" : ""}`}
                  onClick={() => setReport(r.id)}
                  title={r.description}
                >
                  <span className="report-option-icon">
                    <Icon size={17} />
                  </span>
                  <span className="report-option-text">
                    <strong>{r.name}</strong>
                    <small>{r.description}</small>
                  </span>
                </button>
              );
            })}
          </div>
        </section>
        {def && (
          <section className="panel report-filters">
            <div className="report-panel-head">
              <span className="soft-icon">
                <SlidersHorizontal size={17} />
              </span>
              <div>
                <h2>Filters</h2>
                <p>Preview updates as you change them</p>
              </div>
              <button
                type="button"
                className="text-button report-reset"
                onClick={() => setFilters(BLANK_FILTERS)}
              >
                <RotateCcw size={14} />
                Reset
              </button>
            </div>
            <div className="report-filter-body">
              {has("period") && (
                <div className="report-period">
                  <Field
                    label={
                      report === "retention" ? "Review dates from" : "From"
                    }
                  >
                    <input
                      type="date"
                      value={filters.from}
                      onChange={(e) => set("from", e.target.value)}
                    />
                  </Field>
                  <Field label="To">
                    <input
                      type="date"
                      value={filters.to}
                      onChange={(e) => set("to", e.target.value)}
                    />
                  </Field>
                  <div
                    className="report-quick"
                    role="group"
                    aria-label="Quick period"
                  >
                    {quick.map(([label, from, to]) => {
                      const on = filters.from === from && filters.to === to;
                      return (
                        <button
                          key={label}
                          type="button"
                          className={`report-chip ${on ? "active" : ""}`}
                          aria-pressed={on}
                          onClick={() =>
                            setFilters((f) => ({ ...f, from, to }))
                          }
                        >
                          {label}
                        </button>
                      );
                    })}
                  </div>
                </div>
              )}
              {has("office") && isDco && (
                <Field label="Office">
                  <SearchSelect
                    id="report-office"
                    value={filters.office_id}
                    onChange={(v) => set("office_id", v)}
                    emptyLabel="All offices"
                    noun="office"
                    options={officeOptions(offices)}
                  />
                </Field>
              )}
              {has("office") && !isDco && (
                <p className="report-scope">
                  <Building2 size={15} />
                  Reports cover your office (
                  {offices.find((o) => o.id === user.office_id)?.code}).
                </p>
              )}
              {has("status") && (
                <Field label="Status">
                  <SearchSelect
                    id="report-status"
                    value={filters.status}
                    onChange={(v) => set("status", v)}
                    emptyLabel="All statuses"
                    noun="status"
                    options={[
                      { value: "pending", label: "In review" },
                      { value: "approved", label: "Approved" },
                      { value: "rejected", label: "Needs revision" },
                      { value: "archived", label: "Archived" },
                    ]}
                  />
                </Field>
              )}
              {has("group") && (
                <Field label="Group by">
                  <SearchSelect
                    id="report-group"
                    value={filters.group}
                    onChange={(v) => set("group", v)}
                    noun="grouping"
                    options={REPORT_GROUPS}
                  />
                </Field>
              )}
              {has("requestStatus") && (
                <Field label="Requests">
                  <SearchSelect
                    id="report-requests"
                    value={filters.requestStatus}
                    onChange={(v) => set("requestStatus", v)}
                    emptyLabel="Pending and fulfilled"
                    noun="status"
                    options={[
                      { value: "pending", label: "Pending" },
                      { value: "fulfilled", label: "Fulfilled" },
                    ]}
                  />
                </Field>
              )}
              {has("changeStatus") && (
                <Field label="Changes">
                  <SearchSelect
                    id="report-changes"
                    value={filters.changeStatus}
                    onChange={(v) => set("changeStatus", v)}
                    emptyLabel="All changes"
                    noun="status"
                    options={[
                      { value: "open", label: "To revise" },
                      { value: "resolved", label: "Fixed, to check" },
                      { value: "accepted", label: "Accepted" },
                      { value: "waived", label: "Closed" },
                    ]}
                  />
                </Field>
              )}
            </div>
          </section>
        )}
      </aside>
      <section className="panel reports-preview">
        <div className="report-toolbar">
          <div className="report-toolbar-title">
            <span className="soft-icon">
              <CurrentIcon size={17} />
            </span>
            <div>
              <h2>{preview?.title || def?.name || "Report"}</h2>
              <p>
                {loading
                  ? "Updating preview…"
                  : preview
                    ? `${preview.count.toLocaleString()} record${preview.count === 1 ? "" : "s"} · preview`
                    : "Preparing…"}
              </p>
            </div>
          </div>
          <div className="report-actions">
            <Button
              type="button"
              icon={Printer}
              disabled={!preview}
              onClick={() => frame.current?.contentWindow?.print()}
            >
              Print
            </Button>
            <Button
              type="button"
              icon={FileSpreadsheet}
              disabled={!preview}
              onClick={() =>
                perform(
                  () => unwrap(api.reportExport(params, "xlsx")),
                  "Report saved as Excel.",
                )
              }
            >
              Excel
            </Button>
            <Button
              type="button"
              variant="primary"
              icon={Download}
              disabled={!preview}
              onClick={() =>
                perform(
                  () => unwrap(api.reportExport(params, "pdf")),
                  "Report saved as PDF.",
                )
              }
            >
              Save as PDF
            </Button>
          </div>
        </div>
        {error && (
          <div className="error report-error" role="alert">
            <AlertCircle size={18} />
            {error}
          </div>
        )}
        <div className="report-stage">
          {preview ? (
            <iframe
              ref={frame}
              title="Report preview"
              className={`report-frame ${loading ? "updating" : ""}`}
              sandbox="allow-same-origin allow-modals"
              srcDoc={preview.html}
              onLoad={fit}
            />
          ) : (
            !error && (
              <p className="muted pending-preview-loading">
                Preparing the preview…
              </p>
            )
          )}
        </div>
      </section>
    </div>
  );
}

const KIND_LABELS = {
  form: "Forms",
  procedure: "Procedures",
  manual: "Manuals",
};

/** The official controlled-forms list from the BISU Documents Repository. */
function OfficialForms({
  isDco,
  templates,
  perform,
  onUse,
  onImport,
  onAdopt,
}) {
  const [reg, setReg] = useState(null);
  const [error, setError] = useState("");
  const [q, setQ] = useState("");
  const [cluster, setCluster] = useState("");
  const [kind, setKind] = useState("");
  const load = () =>
    call("officialForms")
      .then(setReg)
      .catch((e) => setError(e.message));
  useEffect(() => {
    load();
  }, []);
  const visible = new Map(
    templates.map((t) => [
      String(t.form_code || "")
        .replace(/\s+/g, "")
        .toUpperCase(),
      t,
    ]),
  );
  const needle = q.trim().toLowerCase();
  const rows = (reg?.forms || []).filter(
    (f) =>
      (!cluster || f.cluster === cluster) &&
      (!kind || f.kind === kind) &&
      (!needle ||
        `${f.code} ${f.name} ${f.section || ""}`
          .toLowerCase()
          .includes(needle)),
  );
  return (
    <section className="panel">
      <div className="section-heading">
        <div>
          <h2>Official BISU forms</h2>
          <p>
            Controlled forms, procedures, and manuals from the BISU Documents
            Repository{reg ? ` (list of ${prettyDate(reg.captured)})` : ""}.
            Files carrying these codes are recognized when they are filed.
          </p>
        </div>
        {reg && (
          <span className="count">
            {rows.length.toLocaleString()} of{" "}
            {reg.forms.length.toLocaleString()}
          </span>
        )}
      </div>
      {error && (
        <div className="error" role="alert">
          {error}
        </div>
      )}
      {!reg && !error && <p className="muted">Loading the official list…</p>}
      {reg && onImport && (
        <div className="info-strip import-hint">
          <FolderOpen size={17} />
          <span>
            Upload blank forms in bulk: each file is matched by the code in its
            footer. New BISU forms and newer revisions are added to this list
            from the files themselves.
          </span>
          <Button variant="small" icon={FolderOpen} onClick={onImport}>
            Import blank forms
          </Button>
        </div>
      )}
      {reg && (
        <>
          <div className="toolbar">
            <div className="filter-search">
              <Search size={17} />
              <input
                aria-label="Search official forms"
                placeholder="Search by code or form name"
                value={q}
                onChange={(e) => setQ(e.target.value)}
              />
              {q && (
                <button
                  className="icon-button"
                  aria-label="Clear search"
                  onClick={() => setQ("")}
                >
                  <X size={14} />
                </button>
              )}
            </div>
            <SearchSelect
              id="official-cluster"
              className="toolbar-select"
              aria-label="Filter by cluster"
              value={cluster}
              onChange={setCluster}
              emptyLabel="All clusters"
              noun="cluster"
              options={Object.entries(reg.clusters)
                .filter(([code]) => reg.forms.some((f) => f.cluster === code))
                .map(([code, name]) => ({
                  value: code,
                  label: code,
                  detail: name,
                }))}
            />
            <SearchSelect
              id="official-kind"
              className="toolbar-select"
              aria-label="Filter by type"
              value={kind}
              onChange={setKind}
              emptyLabel="All types"
              noun="type"
              options={Object.entries(KIND_LABELS).map(([value, label]) => ({
                value,
                label,
              }))}
            />
          </div>
          {rows.length ? (
            <Paged
              id="official-forms"
              rows={rows}
              noun="form"
              resetKey={`${needle}|${cluster}|${kind}`}
            >
              {(page) => (
                <div className="table-wrap">
                  <table className="official-table">
                    <thead>
                      <tr>
                        <th>Code</th>
                        <th>Name</th>
                        <th className="col-optional">Revision</th>
                        <th aria-label="Actions" />
                      </tr>
                    </thead>
                    <tbody>
                      {page.map((f) => {
                        const t = visible.get(f.code);
                        return (
                          <tr key={f.code}>
                            <td>
                              <code className="official-code">{f.code}</code>
                            </td>
                            <td>
                              <strong className="official-name">
                                {f.name}
                                {f.added && (
                                  <span className="reading-badge info official-added">
                                    {f.builtIn
                                      ? "Revision updated"
                                      : "Added from upload"}
                                  </span>
                                )}
                              </strong>
                              <small className="muted">
                                {f.cluster} · {f.section || f.office}
                              </small>
                            </td>
                            <td className="col-optional muted">
                              {f.revision === null ? "—" : `Rev. ${f.revision}`}
                              {f.effective
                                ? ` · ${prettyDate(f.effective)}`
                                : ""}
                              {isDco && f.added && (
                                <button
                                  className="text-button official-undo"
                                  onClick={() =>
                                    perform(
                                      async () => {
                                        await call("removeOfficialForm", {
                                          code: f.code,
                                        });
                                        await load();
                                      },
                                      f.builtIn
                                        ? `${f.code} returned to its listed revision.`
                                        : `${f.code} removed from the official list.`,
                                    )
                                  }
                                >
                                  {f.builtIn ? "Undo update" : "Remove"}
                                </button>
                              )}
                            </td>
                            <td className="official-actions">
                              {t ? (
                                <Button icon={Plus} onClick={() => onUse(t)}>
                                  File this form
                                </Button>
                              ) : isDco ? (
                                <Button
                                  icon={FileUp}
                                  onClick={() => onAdopt(f)}
                                >
                                  Add as template
                                </Button>
                              ) : (
                                <small className="muted">
                                  Not a template yet
                                </small>
                              )}
                            </td>
                          </tr>
                        );
                      })}
                    </tbody>
                  </table>
                </div>
              )}
            </Paged>
          ) : (
            <Empty
              icon={Search}
              title="No matching forms"
              text="Try a different code, name, or filter."
            />
          )}
        </>
      )}
    </section>
  );
}

/** DCO settings: progress of reading stored files for search inside them. */
function ContentIndexCard({ status }) {
  const read = status.done + status.failed;
  const pct = status.total ? Math.round((read / status.total) * 100) : 100;
  return (
    <section className="panel settings-card">
      <span className="settings-icon">
        <ScanText size={25} />
      </span>
      <h2>Search inside documents</h2>
      <p>
        Every stored file is read on this computer so its contents can be
        searched: Word, Excel, PowerPoint, PDF text, and scanned pages (offline
        text recognition). Nothing leaves this computer.
      </p>
      <div
        className="index-bar"
        role="progressbar"
        aria-valuenow={pct}
        aria-valuemin={0}
        aria-valuemax={100}
        aria-label="Files read"
      >
        <span style={{ width: `${pct}%` }} />
      </div>
      <small className="settings-hint">
        {read >= status.total
          ? `All ${status.total.toLocaleString()} file versions read`
          : `Reading files… ${read.toLocaleString()} of ${status.total.toLocaleString()}`}{" "}
        · {status.with_text.toLocaleString()} with searchable text
        {status.failed
          ? ` · ${status.failed.toLocaleString()} could not be read`
          : ""}
      </small>
    </section>
  );
}

const plural = (n, one, many = `${one}s`) =>
  `${n.toLocaleString()} ${n === 1 ? one : many}`;
const IMPORT_ACTIONS = {
  create: ["New template", "ok"],
  attach: ["Attach to template", "ok"],
  replace: ["Replace blank form", "warn"],
  skip: ["Skipped", "muted"],
};

/** DCO (desktop): attach a folder of blank forms to templates by their codes. */
function ImportBlankForms({ onClose, onDone, onLibrary }) {
  const [stage, setStage] = useState("intro"); // intro, scanning, review, applying, done
  const [progress, setProgress] = useState(null);
  const [plan, setPlan] = useState(null);
  const [chosen, setChosen] = useState(new Set());
  const [view, setView] = useState("import");
  const [results, setResults] = useState(null);
  const [error, setError] = useState("");
  const [filePreview, openFilePreview, closeFilePreview] = usePendingPreview();
  useEffect(() => api.onImportProgress?.(setProgress), []);
  const busy = stage === "scanning" || stage === "applying";
  const scan = async (mode = "folder") => {
    setError("");
    setProgress(null);
    setStage("scanning");
    try {
      const result = await unwrap(api.importFormsScan(mode));
      if (!result) {
        setStage("intro");
        return;
      }
      setPlan(result);
      setChosen(
        new Set(result.rows.filter((r) => r.selected).map((r) => r.id)),
      );
      setView(result.rows.some((r) => r.action !== "skip") ? "import" : "skip");
      setStage("review");
    } catch (e) {
      if (!/cancelled/i.test(e.message)) setError(e.message);
      setStage("intro");
    }
  };
  const apply = async () => {
    setError("");
    setStage("applying");
    try {
      const result = await unwrap(
        api.importFormsApply(plan.token, [...chosen]),
      );
      setResults(result);
      setStage("done");
      const ok = result.filter((r) => r.ok).length;
      await onDone(
        `${ok.toLocaleString()} blank form${ok === 1 ? "" : "s"} imported.`,
      );
    } catch (e) {
      setError(e.message);
      setStage("review");
    }
  };
  const rows = plan?.rows || [];
  const importable = rows.filter((r) => r.action !== "skip");
  const skipped = rows.filter((r) => r.action === "skip");
  const shown = view === "import" ? importable : skipped;
  const picked = importable.filter((r) => chosen.has(r.id));
  const count = (action) => picked.filter((r) => r.action === action).length;
  const toggle = (id) =>
    setChosen((c) => {
      const next = new Set(c);
      next.has(id) ? next.delete(id) : next.add(id);
      return next;
    });
  const done = (action) =>
    (results || []).filter((r) => r.ok && r.action === action).length;
  const failed = (results || []).filter((r) => !r.ok);
  const nameOf = (id) => rows.find((r) => r.id === id)?.rel;
  return (
    <>
      {filePreview && (
        <FilePreviewModal state={filePreview} onClose={closeFilePreview} />
      )}
      <Modal
        title="Import blank forms"
        subtitle="Attach the official blank form files to their templates in one step."
        onClose={busy ? () => {} : onClose}
        wide
      >
        <div className="modal-body">
          {stage === "intro" && (
            <div className="import-intro">
              <p>
                {isDesktop
                  ? "Choose a folder (subfolders included) or several files with the blank forms: Word, Excel or PDF."
                  : "Choose the blank form files to upload: Word, Excel or PDF, up to 500 at a time."}
              </p>
              <ul>
                <li>
                  Each file is matched by the{" "}
                  <strong>code in its footer</strong> (for example{" "}
                  <code>F-AQA-INS-006 | Rev. 2</code>), or by a code in its file
                  name.
                </li>
                <li>
                  Forms that are already templates get the file attached. Other
                  official forms become <strong>campus-wide templates</strong>.
                  A BISU code that is not in the official list yet (a new form)
                  is added to the list from the file, and a newer revision
                  updates it.
                </li>
                <li>
                  When several files share a code, the current revision is kept,
                  preferring Word and Excel files so offices can type into them.
                </li>
                <li>
                  Nothing changes until you review the list and click{" "}
                  <strong>Import</strong>.
                </li>
              </ul>
            </div>
          )}
          {stage === "scanning" && (
            <div className="import-progress" role="status">
              <strong>
                {progress?.phase === "upload"
                  ? `Uploading ${Math.min(progress.done + 1, progress.total).toLocaleString()} of ${progress.total.toLocaleString()} files…`
                  : progress?.phase === "read"
                    ? `Reading ${progress.total.toLocaleString()} files…`
                    : progress?.total
                      ? `Reading ${Math.min(progress.done + 1, progress.total).toLocaleString()} of ${progress.total.toLocaleString()} files…`
                      : "Looking for files…"}
              </strong>
              <div className="index-bar">
                <span
                  style={{
                    width: `${progress?.total ? Math.round((progress.done / progress.total) * 100) : 0}%`,
                  }}
                />
              </div>
              <small className="muted">
                {progress?.name || "\u00a0"}
                <br />
                Scanned PDFs and photos take a few seconds each.
              </small>
            </div>
          )}
          {stage === "applying" && (
            <div className="import-progress" role="status">
              <strong>Importing {picked.length.toLocaleString()} forms…</strong>
              <div className="index-bar indeterminate">
                <span />
              </div>
            </div>
          )}
          {stage === "review" && (
            <>
              <div className="import-summary">
                <span className="reading-badge ok">
                  {plural(count("create"), "new template")}
                </span>
                <span className="reading-badge ok">
                  {count("attach").toLocaleString()} attached
                </span>
                <span className="reading-badge warn">
                  {count("replace").toLocaleString()} replaced
                </span>
                <span className="muted">
                  {rows.length.toLocaleString()} files in {plan.folder}
                </span>
              </div>
              <div className="list-tabs">
                <button
                  className={view === "import" ? "active" : ""}
                  onClick={() => setView("import")}
                >
                  Can be imported <span>{importable.length}</span>
                </button>
                <button
                  className={view === "skip" ? "active" : ""}
                  onClick={() => setView("skip")}
                >
                  Skipped <span>{skipped.length}</span>
                </button>
              </div>
              {view === "import" && importable.length > 0 && (
                <div className="purge-toolbar">
                  <label className="checkbox">
                    <input
                      type="checkbox"
                      checked={picked.length === importable.length}
                      onChange={(e) =>
                        setChosen(
                          new Set(
                            e.target.checked ? importable.map((r) => r.id) : [],
                          ),
                        )
                      }
                    />
                    <span>
                      Select all ({importable.length.toLocaleString()})
                    </span>
                  </label>
                  <span className="muted">
                    {picked.length.toLocaleString()} selected
                  </span>
                </div>
              )}
              {shown.length ? (
                <div className="purge-list">
                  <Paged id={`import-${view}`} rows={shown} noun="file">
                    {(page) => (
                      <div className="table-wrap">
                        <table className="import-table">
                          <thead>
                            <tr>
                              {view === "import" && <th aria-label="Select" />}
                              <th>File</th>
                              <th>Form</th>
                              <th>Action</th>
                            </tr>
                          </thead>
                          <tbody>
                            {page.map((r) => (
                              <tr key={r.id}>
                                {view === "import" && (
                                  <td>
                                    <input
                                      type="checkbox"
                                      aria-label={`Import ${r.rel}`}
                                      checked={chosen.has(r.id)}
                                      onChange={() => toggle(r.id)}
                                    />
                                  </td>
                                )}
                                <td>
                                  <button
                                    type="button"
                                    className="icon-button import-preview"
                                    aria-label={`Preview ${r.rel}`}
                                    title="Preview this file"
                                    onClick={() =>
                                      openFilePreview(r.name, () =>
                                        api.importPreview(plan.token, r.id, r),
                                      )
                                    }
                                  >
                                    <Eye size={15} />
                                  </button>
                                  <strong className="import-file">
                                    {r.rel}
                                  </strong>
                                  <small className="muted">
                                    {bytes(r.size)}
                                    {r.method === "ocr"
                                      ? " · read from a scan"
                                      : ""}
                                    {r.source === "file name"
                                      ? " · code from the file name"
                                      : ""}
                                  </small>
                                </td>
                                <td>
                                  {r.code ? (
                                    <>
                                      <FormCodeTag
                                        code={r.code}
                                        revision={r.revision}
                                        status={r.revisionStatus}
                                      />
                                      <small className="import-form">
                                        {r.form ||
                                          r.template?.name ||
                                          "Not in the official list"}
                                      </small>
                                    </>
                                  ) : (
                                    <span className="muted">—</span>
                                  )}
                                </td>
                                <td>
                                  <span
                                    className={`reading-badge ${IMPORT_ACTIONS[r.action][1]}`}
                                  >
                                    {IMPORT_ACTIONS[r.action][0]}
                                  </span>
                                  {r.newForm && (
                                    <span className="reading-badge info import-new">
                                      New BISU form
                                    </span>
                                  )}
                                  {r.action === "attach" && (
                                    <small className="muted import-note">
                                      {r.template.name}
                                    </small>
                                  )}
                                  {r.reason && (
                                    <small
                                      className={`import-note ${r.action === "skip" || r.newForm || r.newer ? "muted" : "warn-text"}`}
                                    >
                                      {r.reason}
                                    </small>
                                  )}
                                </td>
                              </tr>
                            ))}
                          </tbody>
                        </table>
                      </div>
                    )}
                  </Paged>
                </div>
              ) : (
                <Empty
                  icon={view === "import" ? FileText : CheckCircle2}
                  title={
                    view === "import" ? "No forms to import" : "Nothing skipped"
                  }
                  text={
                    view === "import"
                      ? "None of the files carry a BISU form code. Check the Skipped tab for details."
                      : "Every file can be imported."
                  }
                />
              )}
            </>
          )}
          {stage === "done" && results && (
            <div className="import-done">
              <CheckCircle2 size={32} />
              <h3>Import finished</h3>
              <p>
                {[
                  plural(done("created"), "new template"),
                  plural(
                    done("attached"),
                    "blank form attached",
                    "blank forms attached",
                  ),
                  plural(done("replaced"), "replaced", "replaced"),
                ].join(" · ")}
              </p>
              {failed.length > 0 && (
                <div className="error" role="alert">
                  <AlertCircle size={18} />
                  <span>
                    {failed.length} could not be imported:{" "}
                    {failed
                      .slice(0, 5)
                      .map((f) => `${nameOf(f.id)} (${f.error})`)
                      .join("; ")}
                    {failed.length > 5 ? "…" : ""}
                  </span>
                </div>
              )}
            </div>
          )}
          {error && (
            <div className="error" role="alert">
              <AlertCircle size={18} />
              {error}
            </div>
          )}
        </div>
        <div className="modal-footer">
          {stage === "scanning" ? (
            <Button onClick={() => api.importFormsCancel()}>
              Stop reading
            </Button>
          ) : stage === "done" ? (
            <>
              <Button onClick={onClose}>Close</Button>
              <Button variant="primary" icon={BookOpen} onClick={onLibrary}>
                View form library
              </Button>
            </>
          ) : (
            <>
              <Button disabled={busy} onClick={onClose}>
                Cancel
              </Button>
              {stage === "review" && (
                <Button
                  disabled={busy}
                  icon={FolderOpen}
                  onClick={() => scan(isDesktop ? "folder" : "files")}
                >
                  Choose other files
                </Button>
              )}
              {stage === "review" ? (
                <Button
                  variant="primary"
                  icon={FileUp}
                  disabled={busy || !picked.length}
                  onClick={apply}
                >
                  Import {picked.length.toLocaleString()} form
                  {picked.length === 1 ? "" : "s"}
                </Button>
              ) : (
                <>
                  <Button
                    variant={isDesktop ? undefined : "primary"}
                    icon={FileUp}
                    disabled={busy}
                    onClick={() => scan("files")}
                  >
                    Choose files
                  </Button>
                  {isDesktop && (
                    <Button
                      variant="primary"
                      icon={FolderOpen}
                      disabled={busy}
                      onClick={() => scan("folder")}
                    >
                      Choose folder
                    </Button>
                  )}
                </>
              )}
            </>
          )}
        </div>
      </Modal>
    </>
  );
}

/** Whether the copy shows the chosen template's form code (filing is blocked if not). */
function CodeCheck({ check, isDco, override, onOverride }) {
  if (check.status === "checking")
    return (
      <div className="code-check" role="status">
        <span className="spinner" aria-hidden="true" />
        <span>Checking the form code on this copy…</span>
      </div>
    );
  if (check.status === "failed")
    return (
      <div className="code-check bad" role="alert">
        <AlertCircle size={16} />
        <span>{check.error}</span>
      </div>
    );
  if (check.ok)
    return (
      <div className="code-check ok" role="status">
        <CheckCircle2 size={16} />
        <span>
          Same footer as the template: <code>{check.want}</code>
          {check.revision ? ` Rev. ${check.revision.copy}` : ""} (
          {check.template}).
          {check.approximate && (
            <small className="code-check-detail">
              The photo's footer was hard to read (“{check.approximate.read}
              ”); it matches the template's code
              {check.approximate.title ? " and the form's title is shown" : ""}
              {check.approximate.revision !== null
                ? `, revision ${check.approximate.revision}`
                : ""}
              . Check the preview before saving.
            </small>
          )}
        </span>
      </div>
    );
  return (
    <div className="code-check bad" role="alert">
      <AlertCircle size={16} />
      <div>
        <strong>The footer doesn't match the template.</strong>{" "}
        <span>{check.problem}</span>
        {isDco && (
          <label className="checkbox">
            <input
              type="checkbox"
              checked={override}
              onChange={(e) => onOverride(e.target.checked)}
            />
            <span>
              File it anyway (DCO). The override is recorded in the document
              history.
            </span>
          </label>
        )}
      </div>
    </div>
  );
}

/** Values read from a scanned hard copy, to fill in the template's blank form. */
/** The form's fields in order: single fields, and tables as grids. */
function fillSections(fields) {
  const sections = [];
  for (const f of fields) {
    const last = sections.at(-1);
    if (f.table && last?.table === f.table) last.fields.push(f);
    else if (f.table) sections.push({ table: f.table, fields: [f] });
    else if (last && !last.table) last.fields.push(f);
    else sections.push({ table: null, fields: [f] });
  }
  return sections;
}
function TemplateFill({ fill, onChange, onUse, onPreview }) {
  if (fill.status === "unavailable")
    return (
      <div className="doc-reading muted-reading">
        <div className="doc-reading-head">
          <FileText size={17} />
          <strong>Digital form not filled in</strong>
        </div>
        <small>{fill.reason} The scan is filed as it is.</small>
      </div>
    );
  const filled = fill.fields.filter((f) => fill.values[f.key]?.trim()).length;
  return (
    <div className="doc-reading template-fill">
      <div className="doc-reading-head">
        <FileText size={17} />
        <strong>Fill in the digital form</strong>
        <span className="doc-reading-method">{fill.template.blank}</span>
      </div>
      <small>
        Values read from the scanned copy. Check and correct them, especially
        handwriting. The filled-in {fill.template.name} is saved with the scan,
        which stays the official copy.
      </small>
      <label className="checkbox">
        <input
          type="checkbox"
          checked={fill.use}
          onChange={(e) => onUse(e.target.checked)}
        />
        <span>Save a filled-in {fill.template.name} with this scan</span>
      </label>
      {fill.use && (
        <>
          {fillSections(fill.fields).map((section, si) => {
            if (!section.table)
              return (
                <div className="template-fill-grid" key={si}>
                  {section.fields.map((f) => (
                    <label key={f.key}>
                      <span>{f.label}</span>
                      <input
                        value={fill.values[f.key] || ""}
                        maxLength={300}
                        placeholder="Not read. Type it in or leave blank"
                        onChange={(e) => onChange(f.key, e.target.value)}
                      />
                    </label>
                  ))}
                </div>
              );
            const columns = [
              ...new Map(
                section.fields.map((f) => [f.columnIndex, f.column]),
              ).entries(),
            ].sort((a, b) => a[0] - b[0]);
            const rows = [...new Set(section.fields.map((f) => f.row))];
            return (
              <div className="fill-table-wrap" key={si}>
                <table className="fill-table">
                  <thead>
                    <tr>
                      <th aria-label="Row" />
                      {columns.map(([index, column]) => (
                        <th key={index}>{column}</th>
                      ))}
                    </tr>
                  </thead>
                  <tbody>
                    {rows.map((row) => (
                      <tr key={row}>
                        <th scope="row">{row}</th>
                        {columns.map(([index, column]) => {
                          const f = section.fields.find(
                            (x) => x.row === row && x.columnIndex === index,
                          );
                          return (
                            <td key={index}>
                              {f && (
                                <input
                                  aria-label={f.label}
                                  value={fill.values[f.key] || ""}
                                  maxLength={300}
                                  onChange={(e) =>
                                    onChange(f.key, e.target.value)
                                  }
                                />
                              )}
                            </td>
                          );
                        })}
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            );
          })}
          <div className="fill-footer">
            <small className="muted">
              {filled} of {fill.fields.length} fields have a value. Empty fields
              stay blank on the form.
            </small>
            <Button
              type="button"
              icon={Eye}
              disabled={!filled}
              onClick={onPreview}
            >
              Preview filled-in form
            </Button>
          </div>
        </>
      )}
    </div>
  );
}

// A phone (touch screen, small) scans with its own camera; computers show a
// QR code so a phone can scan for them.
const isPhone =
  !isDesktop &&
  typeof window !== "undefined" &&
  window.matchMedia?.("(pointer: coarse)").matches &&
  Math.min(window.screen?.width || 0, window.screen?.height || 0) < 820;

/**
 * Computer side of a phone scan: a QR code that opens a scan page on a
 * phone; the PDF it sends becomes this form's file.
 */
function PhoneScanQR({ label, onFile, onCancel }) {
  const [state, setState] = useState({ status: "starting" });
  const [svg, setSvg] = useState("");
  const [attempt, setAttempt] = useState(0);
  const onFileRef = useRef(onFile);
  onFileRef.current = onFile;
  useEffect(() => {
    let live = true;
    let timer;
    setState({ status: "starting" });
    setSvg("");
    (async () => {
      try {
        const h = await unwrap(api.createScanHandoff(label));
        if (!live) return;
        const { default: QRCode } = await import("qrcode");
        const code = await QRCode.toString(h.url, {
          type: "svg",
          margin: 1,
          errorCorrectionLevel: "M",
          color: { dark: "#1f0040", light: "#ffffff" },
        });
        if (!live) return;
        setSvg(code);
        setState({ status: "waiting", ...h });
        const poll = async () => {
          try {
            const s = await unwrap(api.scanHandoffStatus(h.token));
            if (!live) return;
            if (s.status === "ready" && s.file) {
              onFileRef.current(s.file);
              return;
            }
            setState((x) => ({ ...x, status: s.status }));
          } catch (e) {
            if (live)
              setState((x) => ({ ...x, status: "expired", error: e.message }));
            return;
          }
          timer = setTimeout(poll, 1500);
        };
        timer = setTimeout(poll, 1500);
      } catch (e) {
        if (live) setState({ status: "failed", error: e.message });
      }
    })();
    return () => {
      live = false;
      clearTimeout(timer);
    };
  }, [attempt]);
  return (
    <div className="phone-scan" role="region" aria-label="Scan with your phone">
      <div className="phone-scan-code">
        {svg ? (
          <div
            className="qr"
            role="img"
            aria-label="QR code to open the scan page on a phone"
            dangerouslySetInnerHTML={{ __html: svg }}
          />
        ) : (
          <div className="qr qr-empty">
            {state.status === "failed" ? (
              <AlertCircle size={28} />
            ) : (
              <span className="spinner" />
            )}
          </div>
        )}
      </div>
      <div className="phone-scan-steps">
        <strong>
          <Smartphone size={17} /> Scan with your phone
        </strong>
        {state.status === "failed" || state.status === "expired" ? (
          <div className="code-check bad" role="alert">
            <AlertCircle size={16} />
            <span>{state.error}</span>
          </div>
        ) : (
          <ol>
            <li>Connect the phone to the campus Wi-Fi.</li>
            <li>
              Open the phone's camera and point it at this code, then open the
              link.
            </li>
            <li>
              Take a photo of each page and tap <b>Send to the computer</b>.
            </li>
          </ol>
        )}
        <div className={`phone-scan-status ${state.status}`} role="status">
          {state.status === "starting"
            ? "Preparing the code…"
            : state.status === "waiting"
              ? "Waiting for the phone…"
              : state.status === "opened"
                ? "Phone connected. Waiting for the scanned pages…"
                : state.status === "expired"
                  ? "This code is no longer valid."
                  : state.status === "failed"
                    ? "The phone scan can't start."
                    : ""}
        </div>
        {state.url && (
          <small className="muted phone-scan-link">
            Or type this address on the phone: {state.url}
          </small>
        )}
        {state.status === "waiting" && state.lan === false && (
          <small className="warn-text">
            This computer isn't connected to a network, so a phone can't reach
            it.
          </small>
        )}
        <div className="phone-scan-actions">
          {(state.status === "expired" || state.status === "failed") && (
            <Button
              type="button"
              icon={RefreshCw}
              onClick={() => setAttempt((n) => n + 1)}
            >
              New code
            </Button>
          )}
          <Button type="button" onClick={onCancel}>
            Cancel phone scan
          </Button>
        </div>
      </div>
    </div>
  );
}

/** Phone side of a scan hand-off: no sign-in, one scan for one form. */
function PhoneHandoffPage({ token }) {
  const [info, setInfo] = useState(null);
  const [error, setError] = useState("");
  const [sent, setSent] = useState(null);
  const [round, setRound] = useState(0);
  useEffect(() => {
    handoffInfo(token).then((r) =>
      r.ok ? setInfo(r.value) : setError(r.error),
    );
  }, [token]);
  return (
    <main className="handoff-page">
      <header className="handoff-brand">
        <img src="./bisu-logo.webp" alt="BISU seal" />
        <div>
          <strong>BISU DMS</strong>
          <small>Scan for a computer</small>
        </div>
      </header>
      <section className="handoff-card">
        {error ? (
          <Empty
            icon={AlertCircle}
            title="This scan link can't be used"
            text={`${error} Ask for a new QR code on the computer.`}
          />
        ) : !info ? (
          <p className="muted" role="status">
            Connecting to the main server…
          </p>
        ) : sent || info.sent ? (
          <Empty
            icon={CheckCircle2}
            title="Sent to the computer"
            text={`${sent ? `${sent} is` : "The scan is"} now in the form on the computer. Check it there and save it. You can close this page.`}
          />
        ) : (
          <>
            <h1>
              {info.label ? `Scan: ${info.label}` : "Scan the paper copy"}
            </h1>
            <p className="muted">
              The PDF goes to {info.name ? `${info.name}'s` : "the"} form on the
              computer. Photograph every page, including the footer with the
              form code.
            </p>
            <ScanPages
              key={round}
              submitLabel="Send to the computer"
              sendingStatus="Sending the PDF to the computer…"
              note="Nothing is filed from this phone: the computer's form shows the scan to check and save."
              onDirty={() => {}}
              onBusy={() => {}}
              onCancel={() => setRound((n) => n + 1)}
              onReady={async (file) => {
                const r = await uploadFile(file, { handoff: token });
                if (!r.ok) throw new Error(r.error);
                setSent(r.value.name);
              }}
            />
          </>
        )}
      </section>
    </main>
  );
}

function App() {
  const [boot, setBoot] = useState(null),
    [data, setData] = useState(null),
    [page, setPage] = useState("overview"),
    [query, setQuery] = useState(""),
    [office, setOffice] = useState(""),
    [officeQuery, setOfficeQuery] = useState(""),
    [memberQuery, setMemberQuery] = useState(""),
    [accountOpen, setAccountOpen] = useState(false),
    [status, setStatus] = useState(""),
    [modal, setModal] = useState(null),
    [selected, setSelected] = useState(null),
    [details, setDetails] = useState(null),
    [toast, setToast] = useState(null),
    [fatal, setFatal] = useState(""),
    [loading, setLoading] = useState(false),
    [connectionError, setConnectionError] = useState(""),
    [contentHits, setContentHits] = useState(null),
    [templateTab, setTemplateTab] = useState("library");
  const searchRef = useRef();
  // Search inside document text (3+ characters), merged into the list filter.
  useEffect(() => {
    const q = query.trim();
    if (q.length < 3 || !data?.user?.id) {
      setContentHits(null);
      return;
    }
    let live = true;
    setContentHits((c) =>
      c?.query === q ? c : { query: q, loading: true, hits: new Map() },
    );
    const timer = setTimeout(async () => {
      let rows = [];
      try {
        rows = await call("searchContent", { query: q });
      } catch {
        rows = [];
      }
      if (live)
        setContentHits({
          query: q,
          loading: false,
          hits: new Map(rows.map((r) => [r.document_id, r.snippet])),
        });
    }, 300);
    return () => {
      live = false;
      clearTimeout(timer);
    };
  }, [query, data?.user?.id]);
  const notify = (text, error = false) =>
    setToast({ text, error, key: Date.now() });
  const load = async () => {
    const b = await call("bootstrap");
    setBoot(b);
    if (b.user) {
      const s = await call("state");
      setData(s);
    } else setData(null);
  };
  useEffect(() => {
    if (!api) {
      setFatal(
        "Open this app with the Start Desktop launcher to connect to your local workspace.",
      );
      return;
    }
    load().catch((e) => setFatal(e.message));
  }, []);
  useEffect(() => {
    if (!data?.user?.id) return;
    let current = true;
    let pending = false;
    const refresh = async () => {
      if (pending) return;
      pending = true;
      try {
        const b = await call("bootstrap");
        if (!current) return;
        if (!b.user) {
          setBoot(b);
          setData(null);
          setSelected(null);
          setModal(null);
          setPage("overview");
          return;
        }
        const s = await call("state");
        if (current) {
          setData(s);
          setConnectionError("");
        }
      } catch (e) {
        if (current) setConnectionError(e.message);
      } finally {
        pending = false;
      }
    };
    const timer = setInterval(refresh, isDesktop ? 2000 : 15000);
    const events = !isDesktop ? new EventSource("/api/events") : null;
    if (events) events.onmessage = refresh;
    const resume = () => {
      if (!document.hidden) refresh();
    };
    window.addEventListener("online", refresh);
    document.addEventListener("visibilitychange", resume);
    return () => {
      current = false;
      clearInterval(timer);
      events?.close();
      window.removeEventListener("online", refresh);
      document.removeEventListener("visibilitychange", resume);
    };
  }, [data?.user?.id]);
  useEffect(() => {
    if (toast) {
      const timer = setTimeout(() => setToast(null), 6000);
      return () => clearTimeout(timer);
    }
  }, [toast]);
  useEffect(() => {
    const handler = (e) => {
      if ((e.ctrlKey || e.metaKey) && e.key === "k" && !modal) {
        e.preventDefault();
        setSelected(null);
        searchRef.current?.focus();
      }
      if (e.key === "Escape" && !modal) setSelected(null);
    };
    window.addEventListener("keydown", handler);
    return () => window.removeEventListener("keydown", handler);
  }, [modal]);
  useEffect(() => {
    let current = true;
    if (selected)
      call("details", { id: selected })
        .then((value) => {
          if (current) setDetails(value);
        })
        .catch((e) => {
          if (!current) return;
          notify(e.message, true);
          setSelected(null);
        });
    else setDetails(null);
    return () => {
      current = false;
    };
  }, [selected, data]);
  const refresh = async () => {
    setLoading(true);
    try {
      await load();
    } catch (e) {
      notify(e.message, true);
    } finally {
      setLoading(false);
    }
  };
  const perform = async (fn, success) => {
    try {
      const result = await fn();
      await load();
      if (success && result !== null) notify(success);
      return result;
    } catch (e) {
      notify(e.message, true);
      return null;
    }
  };
  const changePage = (p) => {
    setPage(p);
    setQuery("");
    setOffice("");
    setStatus("");
    setSelected(null);
  };
  if (fatal)
    return (
      <div className="startup">
        <AlertCircle size={32} />
        <h2>Unable to open the workspace</h2>
        <p>{fatal}</p>
        <Button onClick={() => location.reload()}>Try again</Button>
      </div>
    );
  if (!boot)
    return (
      <div className="startup">
        <Files size={34} />
        <h2>Opening your workspace…</h2>
      </div>
    );
  if (!data)
    return boot.serverNeedsSetup ? (
      <div className="startup">
        <Globe2 size={32} />
        <h2>The main server needs setup</h2>
        <p>
          Ask the Document Control Officer to create the first account in the
          desktop app. Then come back here to sign in.
        </p>
        <Button onClick={load}>Check again</Button>
      </div>
    ) : (
      <Auth setup={boot.needsSetup} onSuccess={load} />
    );
  const {
    user,
    documents,
    offices,
    templates,
    requests,
    activity,
    users,
    storage,
  } = data;
  const isDco = user.role === "super_admin",
    canManage = user.role !== "staff";
  const matchingOffices = offices.filter((o) =>
    [o.name, o.code, clusters[o.cluster] || o.cluster]
      .join(" ")
      .toLowerCase()
      .includes(officeQuery.trim().toLowerCase()),
  );
  const active = documents.filter((d) => d.status !== "archived");
  const pending = documents.filter(
    (d) => d.status === "pending" && (isDco || d.office_id === user.office_id),
  );
  const expiring = documents.filter(due);
  const incoming = documents.filter((d) =>
    isDco ? !!d.destination_id : !!d.shared_office_id,
  );
  const needsAttention = requests.filter((r) => r.status === "pending").length;
  const currentDoc = documents.find((d) => d.id === selected);
  const own = (d) => isDco || d.office_id === user.office_id;
  const nav = [
    ["overview", "Overview", LayoutDashboard],
    ["documents", "All documents", Files, documents.length],
    [
      "incoming",
      "Received documents",
      Inbox,
      incoming.filter(
        (d) => !(isDco ? d.destination_opened_at : d.shared_opened_at),
      ).length,
    ],
    [
      "requests",
      "Document requests",
      ClipboardList,
      requests.filter((r) => r.status === "pending").length,
    ],
    ["retention", "Retention & archive", Clock3],
    ...(isDesktop && isDco ? [["server", "Office web portal", Globe2]] : []),
    ["divider"],
    ...(isDco ? [["offices", "Offices", Building2]] : []),
    ["templates", "Form templates", BookOpen],
    ...(isDco
      ? [["users", "User management", Users]]
      : canManage
        ? [["users", "Office staff", Users]]
        : []),
    ...(canManage ? [["reports", "Reports", FileBarChart]] : []),
    ["activity", "Activity log", History],
    [
      "settings",
      isDesktop && isDco ? "Settings & backup" : "Account settings",
      Settings,
    ],
  ];
  const openDocumentForm = (doc) => setModal({ type: "document", item: doc });
  const confirmSignOut = () => {
    setAccountOpen(false);
    setModal({
      type: "confirm",
      title: "Sign out of this workspace?",
      text: "Your saved records will be here when you sign in again.",
      action: async () => {
        await call("logout");
        setSelected(null);
        setPage("overview");
      },
    });
  };
  const table = (rows, { compact = false, snippets = false } = {}) =>
    rows.length ? (
      <div className="table-wrap">
        <table>
          <thead>
            <tr>
              <th>Document name</th>
              <th className="col-optional">Office</th>
              <th>Status</th>
              {!compact && <th className="col-optional">Retention</th>}
              <th className="col-optional">Updated</th>
              <th aria-label="Open" />
            </tr>
          </thead>
          <tbody>
            {rows.map((d) => (
              <tr key={d.id} className={selected === d.id ? "selected" : ""}>
                <td>
                  <button
                    className="document-link"
                    onClick={() => setSelected(d.id)}
                  >
                    <span
                      className={`file-icon ${d.original_name?.split(".").pop()?.toLowerCase()}`}
                    >
                      <FileText size={20} />
                    </span>
                    <span>
                      <strong>{d.title}</strong>
                      <small>
                        {d.code} <span className="dot">·</span> v{d.version}
                        {d.detected_code && (
                          <>
                            {" "}
                            <span className="dot">·</span>{" "}
                            <FormCodeTag
                              code={d.detected_code}
                              revision={d.detected_revision}
                              status={d.detected_status}
                            />
                          </>
                        )}
                      </small>
                      {d.open_changes > 0 && (
                        <small className="changes-due">
                          {d.open_changes} requested change
                          {d.open_changes === 1 ? "" : "s"} to make
                        </small>
                      )}
                      {snippets && hitFor(d) && <Snippet text={hitFor(d)} />}
                    </span>
                  </button>
                </td>
                <td className="col-optional">
                  <span className="office-tag" title={d.office_name}>
                    {d.office_code}
                  </span>
                </td>
                <td>
                  <Badge status={d.status} />
                </td>
                {!compact && (
                  <td className={`col-optional ${due(d) ? "due-text" : ""}`}>
                    {date(d.retention_date)}
                  </td>
                )}
                <td className="muted col-optional">{date(d.updated_at)}</td>
                <td>
                  <button
                    className="icon-button"
                    aria-label={`View ${d.title}`}
                    onClick={() => setSelected(d.id)}
                  >
                    <ChevronRight size={17} />
                  </button>
                </td>
              </tr>
            ))}
          </tbody>
        </table>
      </div>
    ) : (
      <Empty
        title="Your records start here"
        text="File a document to give it a control number, an office, and a clear place in your records."
        action={
          <Button
            icon={Plus}
            variant="primary"
            onClick={() => openDocumentForm()}
          >
            File your first document
          </Button>
        }
      />
    );
  // Campus-wide forms are filed under the filer's own office (the DCO picks one).
  const fileWithTemplate = (t) => ({
    type: "document",
    template: t,
    defaults: {
      office_id: t.campus_wide ? user.office_id || "" : t.office_id,
      template_id: t.id,
    },
  });
  const hitFor = (d) =>
    contentHits && contentHits.query === query.trim()
      ? contentHits.hits.get(d.id)
      : undefined;
  const filtered = (rows) =>
    rows.filter(
      (d) =>
        (!office || d.office_id === office) &&
        (!status ||
          (status === "obsolete-form"
            ? d.detected_status === "obsolete"
            : d.status === status)) &&
        ([
          d.title,
          d.code,
          d.office_name,
          d.form_code,
          d.detected_code,
          d.description,
          d.original_name,
        ]
          .join(" ")
          .toLowerCase()
          .includes(query.toLowerCase()) ||
          hitFor(d) !== undefined),
    );
  const pageRows =
    page === "incoming"
      ? incoming
      : page === "retention"
        ? documents.filter((d) => d.status === "archived" || due(d))
        : documents;
  const listRows = filtered(pageRows);
  const outdatedForms = pageRows.filter(
    (d) => d.detected_status === "obsolete",
  ).length;
  const contentMatches = listRows.filter((d) => hitFor(d) !== undefined).length;
  const preview = async (did, rid, marks = null) => {
    try {
      const p = await unwrap(api.preview(did, rid));
      setModal({
        type: "preview",
        preview: p,
        id: did,
        revisionId: rid,
        marks,
      });
      await load();
    } catch (e) {
      notify(e.message, true);
    }
  };
  const showChanges = (d, item) => {
    const items = (details?.revisionItems || []).filter(
      (i) => i.revision_id === item.revision_id && i.page,
    );
    preview(d.id, item.revision_id, { items, focus: item.id });
  };
  const updateStatus = (d, s) =>
    setModal({
      type: "confirm",
      title:
        s === "archived"
          ? "Archive this document?"
          : d.status === "archived"
            ? "Restore this document?"
            : `Mark document as ${s === "rejected" ? "needs revision" : s}?`,
      text:
        s === "archived"
          ? "The document and all revisions will be kept in the archive. You can restore it at any time."
          : `This changes the status of “${d.title}” and records the action in its history.`,
      action: () => call("setStatus", { id: d.id, status: s }),
    });
  return (
    <div className="app-shell">
      <aside className="sidebar">
        <div className="brand">
          <img src="./bisu-logo.webp" alt="BISU seal" />
          <div>
            <strong>
              BISU <span>DMS</span>
            </strong>
            <small>Balilihan Campus</small>
          </div>
        </div>
        <div className="workspace-switch">
          <span className="workspace-icon">
            <Building2 size={18} />
          </span>
          <div>
            <strong>
              {isDco
                ? "Campus records"
                : offices.find((o) => o.id === user.office_id)?.code +
                  " records"}
            </strong>
            <small>{isDesktop ? "Main server" : "Office web portal"}</small>
          </div>
          <LockKeyhole size={14} />
        </div>
        <div className="nav-caption">WORKSPACE</div>
        <nav aria-label="Main navigation">
          {nav.map(([key, label, Icon, count]) =>
            key === "divider" ? (
              <div className="nav-caption second" key={key}>
                {isDco ? "ADMINISTRATION" : "OFFICE RESOURCES"}
              </div>
            ) : (
              <button
                key={key}
                aria-current={page === key ? "page" : undefined}
                className={`nav-item ${page === key ? "active" : ""}`}
                onClick={() => changePage(key)}
              >
                <Icon size={18} />
                <span>{label}</span>
                {!!count && <b>{count}</b>}
              </button>
            ),
          )}
        </nav>
        <div className="sidebar-bottom">
          <div className="offline-card">
            <span className="online-dot" />
            <div>
              <strong>
                {isDesktop
                  ? "Main server workspace"
                  : "Connected to main server"}
              </strong>
              <small>
                {isDesktop
                  ? "Shared with office browsers"
                  : window.location.host}
              </small>
            </div>
            <HardDrive size={16} />
          </div>
          <div className="profile">
            <span className="avatar">{initials(user.name)}</span>
            <div>
              <strong>{user.name}</strong>
              <small>
                {isDco ? "Document Control Officer" : roleName[user.role]}
              </small>
            </div>
            <button
              title="Sign out"
              aria-label="Sign out"
              onClick={confirmSignOut}
            >
              <LogOut size={17} />
            </button>
          </div>
        </div>
      </aside>
      <div className="main-shell">
        <header className="topbar">
          <div className="breadcrumb">
            Workspace <ChevronRight size={13} />
            <strong>{nav.find((x) => x[0] === page)?.[1]}</strong>
          </div>
          <div className="topbar-tools">
            <div className="global-search">
              <Search size={16} />
              <input
                ref={searchRef}
                aria-label="Search all documents"
                placeholder="Search documents…"
                value={query}
                onChange={(e) => {
                  setQuery(e.target.value);
                  if (!["documents", "retention", "incoming"].includes(page))
                    setPage("documents");
                }}
              />
              <kbd>Ctrl K</kbd>
            </div>
            <button
              className="icon-button"
              aria-label="Refresh workspace"
              disabled={loading}
              onClick={refresh}
            >
              <RefreshCw size={17} className={loading ? "spin" : ""} />
            </button>
            <button
              className="notification-button"
              aria-label="View pending document requests"
              onClick={() => changePage("requests")}
            >
              <Bell size={19} />
              {needsAttention > 0 && <i />}
            </button>
            <div
              className="account-menu"
              onBlur={(e) => {
                if (!e.currentTarget.contains(e.relatedTarget))
                  setAccountOpen(false);
              }}
              onKeyDown={(e) => {
                if (e.key === "Escape") setAccountOpen(false);
              }}
            >
              <button
                className="top-avatar"
                aria-label={`Account menu for ${user.name}`}
                aria-haspopup="menu"
                aria-expanded={accountOpen}
                onClick={() => setAccountOpen((v) => !v)}
              >
                {initials(user.name)}
              </button>
              {accountOpen && (
                <div className="account-popup" role="menu">
                  <div className="account-summary">
                    <span className="avatar">{initials(user.name)}</span>
                    <span>
                      <strong>{user.name}</strong>
                      <small>{user.email}</small>
                      <small>
                        {roleName[user.role]}
                        {user.office_id
                          ? ` · ${offices.find((o) => o.id === user.office_id)?.code || ""}`
                          : ""}
                      </small>
                    </span>
                  </div>
                  <button
                    role="menuitem"
                    onClick={() => {
                      setAccountOpen(false);
                      changePage("settings");
                    }}
                  >
                    <Settings size={17} /> Account settings
                  </button>
                  <button
                    role="menuitem"
                    className="danger"
                    onClick={confirmSignOut}
                  >
                    <LogOut size={17} /> Sign out
                  </button>
                </div>
              )}
            </div>
          </div>
        </header>
        <main className="content">
          <div className="page-heading">
            <div>
              <span className="eyebrow">
                {page === "overview"
                  ? "A CLEAR VIEW OF YOUR RECORDS"
                  : "CAMPUS DOCUMENT MANAGEMENT"}
              </span>
              <h1>
                {
                  {
                    overview: "Workspace overview",
                    documents: "All documents",
                    incoming: "Received documents",
                    requests: "Document requests",
                    retention: "Retention & archive",
                    offices: "Campus offices",
                    templates: "Form templates",
                    reports: "Reports",
                    users: isDco ? "User management" : "Office staff",
                    activity: "Activity log",
                    settings: isDesktop
                      ? "Settings & backup"
                      : "Account settings",
                    server: "Office web portal",
                  }[page]
                }
              </h1>
              <p>
                {
                  {
                    overview:
                      "Everything in its place. Keep your campus records moving.",
                    documents:
                      "Find, review, and manage your office records in one place.",
                    incoming:
                      "Documents routed between offices, with a record of receipt.",
                    requests:
                      "Keep track of what is needed and what has been delivered.",
                    retention:
                      "Review upcoming retention dates and keep archived records accessible.",
                    offices: "A consistent filing structure across the campus.",
                    templates:
                      "Official blank forms for your office and campus-wide forms every office can use.",
                    reports:
                      "Table reports with the official BISU header. Preview here, then print or save as PDF or Excel.",
                    users: isDco
                      ? "Manage local accounts and their access to office records."
                      : "Create and manage staff accounts for your office. New accounts are active right away.",
                    activity:
                      "A traceable history of changes in your workspace.",
                    settings:
                      "Manage your account and protect your local records.",
                    server:
                      "Share one workspace with offices across your local network.",
                  }[page]
                }
              </p>
            </div>
            <div className="heading-actions">
              {["overview", "documents", "incoming", "retention"].includes(
                page,
              ) ? (
                <Button
                  icon={Plus}
                  variant="primary"
                  onClick={() => openDocumentForm()}
                >
                  File document
                </Button>
              ) : page === "requests" && canManage ? (
                <Button
                  icon={Plus}
                  variant="primary"
                  onClick={() => setModal({ type: "request" })}
                >
                  New request
                </Button>
              ) : page === "users" && canManage && !isDco ? (
                <Button
                  icon={UserPlus}
                  variant="primary"
                  onClick={() => setModal({ type: "user" })}
                >
                  Add staff member
                </Button>
              ) : ["offices", "templates", "users"].includes(page) && isDco ? (
                <>
                  {page === "templates" && (
                    <Button
                      icon={FolderOpen}
                      onClick={() => setModal({ type: "importForms" })}
                    >
                      Import blank forms
                    </Button>
                  )}
                  <Button
                    icon={Plus}
                    variant="primary"
                    onClick={() =>
                      setModal({
                        type: {
                          offices: "office",
                          templates: "template",
                          users: "user",
                        }[page],
                      })
                    }
                  >
                    Add{" "}
                    {
                      {
                        offices: "office",
                        templates: "template",
                        users: "user",
                      }[page]
                    }
                  </Button>
                </>
              ) : null}
            </div>
          </div>
          <SystemAlerts
            storage={storage}
            maintenance={data.maintenance}
            isDco={isDco}
            onSettings={() => changePage("settings")}
            onReview={() => setModal({ type: "purge" })}
          />
          {connectionError && (
            <div className="error" role="alert">
              {connectionError} Keep the main-server desktop app open.{" "}
              <Button onClick={refresh}>Retry</Button>
            </div>
          )}
          {isDesktop && isDco && page === "server" && (
            <ServerPanel admin={isDco} />
          )}
          {isDesktop && isDco && page === "overview" && (
            <button
              className="portal-shortcut"
              onClick={() => changePage("server")}
            >
              <Globe2 size={21} />
              <span>
                <strong>Office web portal</strong>
                <small>
                  Share the main server’s address so other offices can work in
                  their browsers.
                </small>
              </span>
              <span>
                View portal address <ArrowRight size={16} />
              </span>
            </button>
          )}
          {page === "overview" && (
            <>
              <section className="welcome-banner">
                <div>
                  <span className="eyebrow">
                    ORDERED RECORDS. EASIER WORKDAYS.
                  </span>
                  <h2>
                    {isDco ? "Your campus records," : "Your office records,"}
                    <br />
                    all in one workspace.
                  </h2>
                  <p>
                    From first filing to final archive, every document has a
                    place.
                  </p>
                  <button
                    className="text-button"
                    onClick={() => changePage("documents")}
                  >
                    Explore document library <ArrowRight size={16} />
                  </button>
                </div>
                <div className="banner-photo">
                  <img
                    src="./campus.webp"
                    alt="BISU Balilihan campus entrance"
                  />
                  <span>
                    <i /> BISU BALILIHAN
                  </span>
                </div>
              </section>
              <div className="stats-grid">
                {[
                  [
                    Files,
                    active.length,
                    "Active documents",
                    isDco
                      ? "Across all campus offices"
                      : "Your office and documents shared with it",
                    "blue",
                  ],
                  [
                    Clock3,
                    pending.length,
                    "Awaiting review",
                    canManage
                      ? "Ready for an approval decision"
                      : "Waiting for your office administrator",
                    "amber",
                  ],
                  [
                    ClipboardList,
                    requests.filter((r) => r.status === "pending").length,
                    "Open requests",
                    "Documents still to be delivered",
                    "violet",
                  ],
                  [
                    Archive,
                    documents.filter((d) => d.status === "archived").length,
                    "Archived records",
                    canManage
                      ? "Preserved and available to restore"
                      : "Preserved by your office",
                    "green",
                  ],
                ].map(([Icon, n, label, sub, color], i) => (
                  <button
                    className="stat-card"
                    key={label}
                    onClick={() => {
                      changePage(
                        ["documents", "documents", "requests", "retention"][i],
                      );
                      if (i === 1) setStatus("pending");
                      if (i === 3) setStatus("archived");
                    }}
                  >
                    <div className="stat-top">
                      <span className={`stat-icon ${color}`}>
                        <Icon size={20} />
                      </span>
                      <ArrowUpRight size={17} />
                    </div>
                    <strong>{n.toLocaleString()}</strong>
                    <span>{label}</span>
                    <small>{sub}</small>
                  </button>
                ))}
              </div>
              <div className="overview-grid">
                <section className="panel recent">
                  <div className="section-heading">
                    <div>
                      <h2>Recent documents</h2>
                      <p>The latest activity in your document library</p>
                    </div>
                    <button
                      className="text-button"
                      onClick={() => changePage("documents")}
                    >
                      View all <ArrowRight size={15} />
                    </button>
                  </div>
                  {table(documents.slice(0, 5), { compact: true })}
                </section>
                <section className="panel attention">
                  <div className="section-heading">
                    <h2>On your radar</h2>
                    <span className="soft-icon">
                      <Bell size={17} />
                    </span>
                  </div>
                  <button
                    className="radar-row"
                    onClick={() => {
                      changePage("documents");
                      setStatus("pending");
                    }}
                  >
                    <span className="radar-icon amber">
                      <FileCheck2 size={20} />
                    </span>
                    <span>
                      <strong>
                        {canManage
                          ? "Document reviews"
                          : "Awaiting office review"}
                      </strong>
                      <small>
                        {pending.length
                          ? "Files waiting for a decision"
                          : "All caught up"}
                      </small>
                    </span>
                    <b>{pending.length}</b>
                    <ChevronRight size={15} />
                  </button>
                  <button
                    className="radar-row"
                    onClick={() => changePage("retention")}
                  >
                    <span className="radar-icon green">
                      <Clock3 size={20} />
                    </span>
                    <span>
                      <strong>Retention checks</strong>
                      <small>Due within the next 90 days</small>
                    </span>
                    <b>{expiring.length}</b>
                    <ChevronRight size={15} />
                  </button>
                  <div className="quiet-note">
                    <ShieldCheck size={22} />
                    <p>
                      <strong>A record you can rely on.</strong>Every filing,
                      revision, and status change is recorded in your activity
                      log.
                    </p>
                  </div>
                </section>
              </div>
              <div className="overview-grid lower">
                <section className="panel">
                  <div className="section-heading">
                    <h2>Browse by cluster</h2>
                    <button
                      className="text-button"
                      onClick={() => changePage("offices")}
                    >
                      All offices <ArrowRight size={15} />
                    </button>
                  </div>
                  <div className="cluster-grid">
                    {Object.entries(clusters).map(([code, name]) => (
                      <button
                        className="cluster-tile"
                        key={code}
                        onClick={() => {
                          changePage("offices");
                          setQuery(name);
                        }}
                      >
                        <span className={`cluster-dot ${code}`} />
                        <strong>{name}</strong>
                        <small>
                          {active.filter((d) => d.cluster === code).length}{" "}
                          documents <ArrowUpRight size={14} />
                        </small>
                      </button>
                    ))}
                  </div>
                </section>
                <section className="panel">
                  <div className="section-heading">
                    <h2>Latest activity</h2>
                    <button
                      className="text-button"
                      onClick={() => changePage("activity")}
                    >
                      View log
                    </button>
                  </div>
                  <div className="mini-activity">
                    {activity.slice(0, 3).map((a) => (
                      <div key={a.id}>
                        <span className="activity-dot" />
                        <div>
                          <strong>{a.action}</strong>
                          <small>
                            {a.actor_name} · {date(a.created_at)}
                          </small>
                        </div>
                      </div>
                    ))}
                  </div>
                </section>
              </div>
            </>
          )}
          {["documents", "incoming", "retention"].includes(page) && (
            <>
              <div className="list-tabs">
                {(page === "retention"
                  ? [
                      ["", "All retention records"],
                      ["archived", "Archived"],
                      ["pending", "In review"],
                    ]
                  : [
                      ["", "All records"],
                      ["pending", "In review"],
                      ["approved", "Approved"],
                      ["rejected", "Needs revision"],
                      ["archived", "Archived"],
                      ...(outdatedForms || status === "obsolete-form"
                        ? [["obsolete-form", "Outdated forms"]]
                        : []),
                    ]
                ).map(([s, label]) => (
                  <button
                    key={s}
                    className={status === s ? "active" : ""}
                    onClick={() => setStatus(s)}
                  >
                    {label}
                    {s === "pending" && <span>{pending.length}</span>}
                    {s === "obsolete-form" && <span>{outdatedForms}</span>}
                  </button>
                ))}
              </div>
              {page === "retention" && (
                <div className="info-strip">
                  <Clock3 size={18} />
                  <span>
                    Showing archived records and documents due within 90 days.
                    Retention dates are review reminders; documents are never
                    deleted automatically.
                  </span>
                </div>
              )}
              <section className="panel document-panel">
                <div className="toolbar">
                  <div className="filter-search">
                    <Search size={17} />
                    <input
                      aria-label="Filter documents"
                      placeholder="Search titles, codes, keywords, or words inside documents"
                      value={query}
                      onChange={(e) => setQuery(e.target.value)}
                    />
                    {query && (
                      <button
                        className="icon-button"
                        aria-label="Clear search"
                        onClick={() => setQuery("")}
                      >
                        <X size={14} />
                      </button>
                    )}
                  </div>
                  <SearchSelect
                    id="office-filter"
                    className="toolbar-select"
                    aria-label="Filter by office"
                    value={office}
                    onChange={setOffice}
                    emptyLabel="All offices"
                    noun="office"
                    options={officeOptions(
                      offices.filter(
                        (o) =>
                          isDco ||
                          o.id === user.office_id ||
                          incoming.some((d) => d.office_id === o.id),
                      ),
                    )}
                  />
                  <Button
                    icon={Download}
                    onClick={() =>
                      perform(
                        () => unwrap(api.exportRegister()),
                        "Document register exported.",
                      )
                    }
                  >
                    Export register
                  </Button>
                </div>
                {contentHits?.query === query.trim() && (
                  <div className="content-search-note" role="status">
                    <ScanText size={15} />
                    <span>
                      {contentHits.loading
                        ? "Also searching inside documents…"
                        : contentMatches
                          ? `${contentMatches.toLocaleString()} ${contentMatches === 1 ? "document contains" : "documents contain"} these words in ${contentMatches === 1 ? "its" : "their"} text.`
                          : "No document text contains these words."}
                    </span>
                  </div>
                )}
                {listRows.length ? (
                  <Paged
                    id="documents"
                    rows={listRows}
                    noun="document"
                    resetKey={`${page}|${query}|${office}|${status}`}
                  >
                    {(rows) => table(rows, { snippets: true })}
                  </Paged>
                ) : (
                  <Empty
                    icon={query || office ? Search : Files}
                    title={
                      query || office || status
                        ? "No matching documents"
                        : page === "retention"
                          ? "No retention actions needed"
                          : page === "incoming"
                            ? "No received documents yet"
                            : "Your records start here"
                    }
                    text={
                      query || office || status
                        ? "Try a different search or reset the filters."
                        : page === "retention"
                          ? "Documents approaching their retention date will appear here."
                          : page === "incoming"
                            ? "Documents sent to your office will appear here."
                            : "File your first document to begin organizing your records."
                    }
                    action={
                      query || office || status ? (
                        <Button
                          onClick={() => {
                            setQuery("");
                            setOffice("");
                            setStatus("");
                          }}
                        >
                          Clear filters
                        </Button>
                      ) : page === "documents" ? (
                        <Button
                          icon={Plus}
                          variant="primary"
                          onClick={() => openDocumentForm()}
                        >
                          File document
                        </Button>
                      ) : null
                    }
                  />
                )}
              </section>
            </>
          )}
          {page === "requests" && (
            <section className="panel">
              <div className="section-heading">
                <h2>
                  Request register{" "}
                  <span className="count">{requests.length}</span>
                </h2>
                <span className="muted">
                  {requests.filter((r) => r.status === "pending").length}{" "}
                  pending
                </span>
              </div>
              {!requests.length ? (
                <Empty
                  icon={ClipboardList}
                  title="No requests to follow up"
                  text="Request a document from an office and track its delivery here."
                  action={
                    canManage && (
                      <Button
                        icon={Plus}
                        variant="primary"
                        onClick={() => setModal({ type: "request" })}
                      >
                        Create a request
                      </Button>
                    )
                  }
                />
              ) : (
                <Paged id="requests" rows={requests} noun="request">
                  {(rows) => (
                    <div className="request-list">
                      {rows.map((r) => (
                        <article key={r.id} className="request-row">
                          <span className="request-icon">
                            <ClipboardList size={22} />
                          </span>
                          <div className="request-body">
                            <div>
                              <h3>{r.title}</h3>
                              <Badge
                                status={r.status}
                                label={
                                  r.status === "pending" ? "Pending" : undefined
                                }
                              />
                            </div>
                            <p>{r.description}</p>
                            <small>
                              {r.requester_name} <ArrowRight size={12} />{" "}
                              {r.target_code || "Document Control Officer"}{" "}
                              <span>·</span>{" "}
                              {r.due_date
                                ? `Due ${date(r.due_date)}`
                                : `Requested ${date(r.created_at)}`}
                            </small>
                            {r.document_code && (
                              <button
                                className="text-button"
                                onClick={() => setSelected(r.document_id)}
                              >
                                Delivered: {r.document_code}{" "}
                                <ArrowUpRight size={14} />
                              </button>
                            )}
                          </div>
                          {r.status === "pending" &&
                            canManage &&
                            (isDco ||
                              r.target_office_id === user.office_id) && (
                              <Button
                                icon={Check}
                                onClick={() =>
                                  setModal({ type: "fulfill", item: r })
                                }
                              >
                                Fulfill request
                              </Button>
                            )}
                        </article>
                      ))}
                    </div>
                  )}
                </Paged>
              )}
            </section>
          )}
          {page === "offices" && isDco && (
            <>
              <div className="office-search-toolbar">
                <div className="office-search-field">
                  <label htmlFor="office-search">Search offices</label>
                  <div className="office-search-input">
                    <Search size={18} aria-hidden="true" />
                    <input
                      id="office-search"
                      type="search"
                      placeholder="Search by office name, code, or group…"
                      value={officeQuery}
                      onChange={(e) => setOfficeQuery(e.target.value)}
                    />
                  </div>
                </div>
                <span className="muted" role="status">
                  {matchingOffices.length} of {offices.length} offices
                </span>
                {officeQuery && (
                  <Button onClick={() => setOfficeQuery("")}>
                    Clear search
                  </Button>
                )}
              </div>
              {!matchingOffices.length && (
                <Empty
                  icon={Search}
                  title="No offices found"
                  text="Try another office name, code, or group."
                  action={
                    <Button onClick={() => setOfficeQuery("")}>
                      Show all offices
                    </Button>
                  }
                />
              )}
              {Object.entries(clusters).map(([code, name]) => {
                const rows = matchingOffices.filter((o) => o.cluster === code);
                return rows.length ? (
                  <section className="office-section" key={code}>
                    <div className="section-heading">
                      <h2>
                        <span className={`cluster-dot ${code}`} />
                        {name}
                      </h2>
                      <span className="muted">
                        {rows.length} {rows.length === 1 ? "office" : "offices"}
                      </span>
                    </div>
                    <div className="office-grid">
                      {rows.map((o) => (
                        <article className="office-card" key={o.id}>
                          <div>
                            <span className={`office-monogram ${code}`}>
                              {o.code}
                            </span>
                            {isDco && (
                              <button
                                className="icon-button"
                                aria-label={`Edit ${o.code}`}
                                onClick={() =>
                                  setModal({ type: "office", item: o })
                                }
                              >
                                <Pencil size={15} />
                              </button>
                            )}
                          </div>
                          <h3>{o.name}</h3>
                          <p>{o.retention_years}-year default retention</p>
                          <button
                            className="text-button"
                            onClick={() => {
                              changePage("documents");
                              setOffice(o.id);
                            }}
                          >
                            {
                              documents.filter((d) => d.office_id === o.id)
                                .length
                            }{" "}
                            documents <ArrowRight size={15} />
                          </button>
                        </article>
                      ))}
                    </div>
                  </section>
                ) : null;
              })}
            </>
          )}
          {page === "templates" && (
            <>
              <div className="list-tabs">
                <button
                  className={templateTab === "library" ? "active" : ""}
                  onClick={() => setTemplateTab("library")}
                >
                  Form library <span>{templates.length}</span>
                </button>
                <button
                  className={templateTab === "official" ? "active" : ""}
                  onClick={() => setTemplateTab("official")}
                >
                  <Library size={15} /> Official BISU forms
                </button>
              </div>
              {templateTab === "official" ? (
                <OfficialForms
                  isDco={isDco}
                  templates={templates}
                  perform={perform}
                  onUse={(t) => setModal(fileWithTemplate(t))}
                  onImport={
                    isDco ? () => setModal({ type: "importForms" }) : null
                  }
                  onAdopt={(f) =>
                    setModal({
                      type: "template",
                      defaults: {
                        name: f.name,
                        form_code: f.code,
                        campus_wide: true,
                        keywords: formats.keywords(
                          f.name
                            .split(/\s+/)
                            .filter((w) => w.length > 3)
                            .join(","),
                        ),
                        retention_years:
                          offices.find((o) => o.code === f.office)
                            ?.retention_years || 5,
                      },
                    })
                  }
                />
              ) : (
                <TemplateLibrary
                  templates={templates}
                  offices={offices}
                  user={user}
                  isDco={isDco}
                  onUse={(t) => setModal(fileWithTemplate(t))}
                  onEdit={(t) => setModal({ type: "template", item: t })}
                  onAdd={() => setModal({ type: "template" })}
                  onImport={() => setModal({ type: "importForms" })}
                  onPreview={(t) =>
                    perform(async () => {
                      const result = await unwrap(api.previewTemplate(t.id));
                      setModal({
                        type: "preview",
                        preview: result,
                        templateId: t.id,
                      });
                    })
                  }
                  onDownload={(t) =>
                    perform(
                      () => unwrap(api.exportTemplate(t.id)),
                      "Template copy saved.",
                    )
                  }
                />
              )}
            </>
          )}
          {page === "reports" && canManage && (
            <ReportsPage
              isDco={isDco}
              offices={offices}
              user={user}
              perform={perform}
            />
          )}
          {page === "users" && canManage && (
            <section className="panel">
              <div className="section-heading">
                <div>
                  <h2>
                    {isDco ? "Workspace members" : "Staff in your office"}
                    <span className="count">{users.length}</span>
                  </h2>
                  <p>
                    {isDco
                      ? `${users.filter((u) => u.approval_status === "pending").length} awaiting approval · Accounts for the desktop and office web portal`
                      : `${offices.find((o) => o.id === user.office_id)?.name} · Staff you add can sign in immediately`}
                  </p>
                </div>
                {!!users.length && (
                  <div className="filter-search compact">
                    <Search size={16} />
                    <input
                      aria-label="Search members"
                      placeholder="Search name or email"
                      value={memberQuery}
                      onChange={(e) => setMemberQuery(e.target.value)}
                    />
                  </div>
                )}
              </div>
              {!users.length ? (
                <Empty
                  icon={Users}
                  title="No staff accounts yet"
                  text="Add the people in your office who file and revise documents. Their accounts are active as soon as you save them."
                  action={
                    <Button
                      icon={UserPlus}
                      variant="primary"
                      onClick={() => setModal({ type: "user" })}
                    >
                      Add staff member
                    </Button>
                  }
                />
              ) : (
                <Paged
                  id="members"
                  rows={users.filter((u) =>
                    `${u.name} ${u.email} ${u.office_code || ""}`
                      .toLowerCase()
                      .includes(memberQuery.trim().toLowerCase()),
                  )}
                  noun="member"
                  resetKey={memberQuery}
                >
                  {(rows) => (
                    <div className="table-wrap">
                      <table>
                        <thead>
                          <tr>
                            <th>Name</th>
                            <th className="col-optional">Access role</th>
                            {isDco && <th>Office</th>}
                            <th>Status</th>
                            <th className="col-optional">Added</th>
                            <th className="actions-col">Actions</th>
                          </tr>
                        </thead>
                        <tbody>
                          {rows.map((u) => (
                            <tr key={u.id}>
                              <td>
                                <div className="user-cell">
                                  <span className="avatar pale">
                                    {initials(u.name)}
                                  </span>
                                  <span>
                                    <strong>
                                      {u.name}
                                      {u.id === user.id && <em> You</em>}
                                    </strong>
                                    <small>{u.email}</small>
                                  </span>
                                </div>
                              </td>
                              <td className="col-optional">
                                {roleName[u.role]}
                              </td>
                              {isDco && (
                                <td>
                                  {u.office_code ? (
                                    <span className="office-tag">
                                      {u.office_code}
                                    </span>
                                  ) : (
                                    "All offices"
                                  )}
                                </td>
                              )}
                              <td>
                                <Badge
                                  status={
                                    u.approval_status === "pending"
                                      ? "pending"
                                      : u.approval_status === "rejected"
                                        ? "rejected"
                                        : u.active
                                          ? "approved"
                                          : "archived"
                                  }
                                  label={
                                    u.approval_status === "pending"
                                      ? "Awaiting approval"
                                      : u.approval_status === "rejected"
                                        ? "Registration rejected"
                                        : u.active
                                          ? "Active"
                                          : "Disabled"
                                  }
                                />
                              </td>
                              <td className="muted col-optional">
                                {date(u.created_at)}
                              </td>
                              <td className="actions-col">
                                <div className="row-actions">
                                  {isDco &&
                                    u.approval_status === "pending" &&
                                    ["approved", "rejected"].map((decision) => (
                                      <Button
                                        key={decision}
                                        variant={
                                          decision === "approved"
                                            ? "small primary"
                                            : "small"
                                        }
                                        onClick={() =>
                                          setModal({
                                            type: "confirm",
                                            title:
                                              decision === "approved"
                                                ? "Approve office account?"
                                                : "Reject registration?",
                                            text: `${u.name} (${u.email}) — ${u.office_code}. ${decision === "approved" ? "This grants Office administrator access to this office. You can change the role after approval." : "This account will remain unable to sign in."}`,
                                            action: () =>
                                              call("reviewRegistration", {
                                                id: u.id,
                                                decision,
                                              }),
                                          })
                                        }
                                      >
                                        {decision === "approved"
                                          ? "Approve"
                                          : "Reject"}
                                      </Button>
                                    ))}
                                  {u.approval_status === "approved" && (
                                    <Button
                                      icon={Pencil}
                                      variant="small"
                                      onClick={() =>
                                        setModal({
                                          type: "user",
                                          item: { ...u, active: !!u.active },
                                        })
                                      }
                                    >
                                      Edit
                                    </Button>
                                  )}
                                </div>
                              </td>
                            </tr>
                          ))}
                        </tbody>
                      </table>
                    </div>
                  )}
                </Paged>
              )}
            </section>
          )}
          {page === "activity" && (
            <section className="panel">
              <div className="section-heading">
                <h2>Workspace history</h2>
                <span className="muted">
                  Latest 1,000 events · {isDco ? "All members" : "Your actions"}
                </span>
              </div>
              <Paged id="activity" rows={activity} noun="event">
                {(rows) => (
                  <div className="audit-list">
                    {rows.map((a) => (
                      <div key={a.id} className="audit-row">
                        <span className="audit-icon">
                          <History size={17} />
                        </span>
                        <div>
                          <strong>{a.action}</strong>
                          <p>{a.detail}</p>
                          <small>{a.actor_name || "System"}</small>
                        </div>
                        <time>
                          {date(a.created_at)}
                          <small>
                            {new Date(a.created_at).toLocaleTimeString(
                              "en-PH",
                              {
                                hour: "2-digit",
                                minute: "2-digit",
                              },
                            )}
                          </small>
                        </time>
                      </div>
                    ))}
                  </div>
                )}
              </Paged>
            </section>
          )}
          {page === "settings" && (
            <div className="settings-grid">
              <section className="panel settings-card">
                <span className="settings-icon">
                  <ShieldCheck size={25} />
                </span>
                <h2>Your account</h2>
                <p>Local access for {user.name}.</p>
                <dl>
                  <dt>Email address</dt>
                  <dd>{user.email}</dd>
                  <dt>Access role</dt>
                  <dd>{roleName[user.role]}</dd>
                  <dt>Assigned office</dt>
                  <dd>
                    {offices.find((o) => o.id === user.office_id)?.name ||
                      "All campus offices"}
                  </dd>
                </dl>
                <div className="settings-actions">
                  <Button
                    icon={LockKeyhole}
                    onClick={() => setModal({ type: "password" })}
                  >
                    Change password
                  </Button>
                  <Button icon={LogOut} onClick={confirmSignOut}>
                    Sign out
                  </Button>
                </div>
              </section>
              {isDco && storage.usage && (
                <StorageCard storage={storage} perform={perform} />
              )}
              {isDco && isDesktop && (
                <>
                  <section className="panel settings-card">
                    <span className="settings-icon green">
                      <HardDrive size={25} />
                    </span>
                    <h2>Workspace backup</h2>
                    <p>
                      Save a complete copy of accounts, records, and document
                      files to a folder of your choice.
                    </p>
                    <dl>
                      <dt>Last successful backup</dt>
                      <dd>
                        {storage.lastBackup
                          ? date(storage.lastBackup)
                          : "No backup yet"}
                      </dd>
                      <dt>Stored document files</dt>
                      <dd>{bytes(storage.totalBytes)}</dd>
                    </dl>
                    <Button
                      icon={Download}
                      variant="primary"
                      onClick={() =>
                        perform(
                          () => unwrap(api.backup()),
                          "Backup saved successfully.",
                        )
                      }
                    >
                      Create backup
                    </Button>
                    <small className="settings-hint">
                      Choose an external drive for a copy away from this
                      computer.
                    </small>
                  </section>
                  <section className="panel settings-card">
                    <span className="settings-icon amber">
                      <RotateCcw size={25} />
                    </span>
                    <h2>Restore a backup</h2>
                    <p>
                      Restore accounts, records, and files from a complete BISU
                      DMS backup. Your current workspace is backed up before
                      replacement.
                    </p>
                    <Button
                      icon={RotateCcw}
                      onClick={() =>
                        perform(
                          () => unwrap(api.restore()),
                          "Backup restored. Sign in with a restored account.",
                        )
                      }
                    >
                      Choose backup folder
                    </Button>
                    <small className="settings-hint">
                      A confirmation appears after the backup is checked.
                    </small>
                  </section>
                  <ScheduleCard
                    key={JSON.stringify(data.maintenance.schedule)}
                    schedule={data.maintenance.schedule}
                    perform={perform}
                  />
                </>
              )}
              {isDco && data.contentIndex && (
                <ContentIndexCard status={data.contentIndex} />
              )}
              {isDco && data.maintenance && (
                <>
                  <CleanupCard
                    key={`${data.maintenance.cleanup.amount}-${data.maintenance.cleanup.unit}`}
                    cleanup={data.maintenance.cleanup}
                    perform={perform}
                    onReview={() => setModal({ type: "purge" })}
                  />
                </>
              )}
            </div>
          )}
          <footer className="page-footer">
            <span>
              BISU Balilihan Campus <span> / </span> Document Management
            </span>
            <span>
              <span className="online-dot" />{" "}
              {isDesktop
                ? "Main server · SQLite"
                : "Office portal · Shared workspace"}
            </span>
          </footer>
        </main>
      </div>
      {currentDoc && details?.id === currentDoc.id && (
        <div className="drawer-overlay" onClick={() => setSelected(null)}>
          <aside
            className="detail-drawer"
            aria-label="Document details"
            onClick={(e) => e.stopPropagation()}
          >
            <div className="drawer-heading">
              <span className="eyebrow">DOCUMENT DETAILS</span>
              <button
                className="icon-button"
                aria-label="Close document details"
                onClick={() => setSelected(null)}
              >
                <X size={20} />
              </button>
            </div>
            <span className="detail-file">
              <FileText size={33} />
            </span>
            <h2>{currentDoc.title}</h2>
            <p className="detail-code">
              {currentDoc.code} <span>·</span> Version {currentDoc.version}
            </p>
            <Badge status={currentDoc.status} />
            <div className="detail-actions">
              <Button
                icon={Eye}
                variant="primary"
                onClick={() => preview(currentDoc.id)}
              >
                Preview document
              </Button>
              <Button
                icon={Download}
                onClick={() =>
                  perform(
                    () => unwrap(api.exportFile(currentDoc.id)),
                    "Document copy saved.",
                  )
                }
              >
                Save copy
              </Button>
            </div>
            {currentDoc.description && (
              <p className="detail-description">{currentDoc.description}</p>
            )}
            <dl className="detail-metadata">
              <dt>Office</dt>
              <dd>{currentDoc.office_name}</dd>
              <dt>Form / template</dt>
              <dd>{currentDoc.template_name || "General document"}</dd>
              {currentDoc.detected_code && (
                <>
                  <dt>Form code on file</dt>
                  <dd className="detail-form-code">
                    <FormCodeTag
                      code={currentDoc.detected_code}
                      revision={currentDoc.detected_revision}
                      status={currentDoc.detected_status}
                    />
                    {REVISION_STATUS[currentDoc.detected_status] && (
                      <span
                        className={`reading-badge ${REVISION_STATUS[currentDoc.detected_status][1]}`}
                      >
                        {REVISION_STATUS[currentDoc.detected_status][0]}
                      </span>
                    )}
                  </dd>
                </>
              )}
              <dt>Filed by</dt>
              <dd>{currentDoc.creator_name}</dd>
              <dt>Filed on</dt>
              <dd>{date(currentDoc.created_at)}</dd>
              <dt>Retention review</dt>
              <dd className={due(currentDoc) ? "due-text" : ""}>
                {date(currentDoc.retention_date)}
              </dd>
              <dt>Current file</dt>
              <dd>
                {currentDoc.original_name} · {bytes(currentDoc.size)}
              </dd>
              {details?.revisions?.[0]?.filled_name && (
                <>
                  <dt>Filled-in form</dt>
                  <dd>
                    <button
                      className="text-button"
                      onClick={() =>
                        preview(
                          currentDoc.id,
                          `filled:${details.revisions[0].id}`,
                        )
                      }
                    >
                      {details.revisions[0].filled_name}
                    </button>
                  </dd>
                </>
              )}
              {!!details?.shares?.length && (
                <>
                  <dt>Shared with</dt>
                  <dd>
                    {details.shares
                      .map(
                        (s) =>
                          `${s.office_code} (${s.opened_at ? "Received" : "Not yet opened"})`,
                      )
                      .join(", ")}
                  </dd>
                </>
              )}
            </dl>
            {own(currentDoc) && (
              <div className="drawer-controls">
                {currentDoc.status !== "archived" && (
                  <>
                    <Button
                      icon={Pencil}
                      onClick={() => openDocumentForm(currentDoc)}
                    >
                      Edit details
                    </Button>
                    <Button
                      icon={FileUp}
                      onClick={() =>
                        setModal({
                          type: "revision",
                          item: currentDoc,
                          changes: (details?.revisionItems || []).filter(
                            (i) => i.status === "open",
                          ),
                        })
                      }
                    >
                      Add revision
                    </Button>
                    {canManage && (
                      <Button
                        icon={Send}
                        onClick={() =>
                          setModal({ type: "route", item: currentDoc })
                        }
                      >
                        Send to office
                      </Button>
                    )}
                  </>
                )}
                {canManage &&
                  (currentDoc.status === "archived" ? (
                    <Button
                      icon={RotateCcw}
                      onClick={() =>
                        updateStatus(
                          currentDoc,
                          currentDoc.archived_from || "pending",
                        )
                      }
                    >
                      Restore document
                    </Button>
                  ) : (
                    <>
                      {currentDoc.status !== "approved" && (
                        <Button
                          icon={CheckCircle2}
                          onClick={() => updateStatus(currentDoc, "approved")}
                        >
                          Approve
                        </Button>
                      )}
                      <Button
                        icon={AlertCircle}
                        onClick={() =>
                          setModal({ type: "requestRevision", doc: currentDoc })
                        }
                      >
                        {currentDoc.status === "rejected"
                          ? "Request more changes"
                          : "Needs revision"}
                      </Button>
                      <Button
                        icon={Archive}
                        onClick={() => updateStatus(currentDoc, "archived")}
                      >
                        Archive
                      </Button>
                    </>
                  ))}
              </div>
            )}
            <ChangesList
              items={details?.revisionItems || []}
              onShow={(item) => showChanges(currentDoc, item)}
            />
            <section className="revision-section">
              <h3>
                Revision history{" "}
                <span className="count">{details.revisions.length}</span>
              </h3>
              {details.revisions.map((r) => (
                <div className="revision" key={r.id}>
                  <span>v{r.version}</span>
                  <div>
                    <strong>{r.note}</strong>
                    <small>
                      {r.author} · {date(r.created_at)}
                    </small>
                    <small>{r.original_name}</small>
                    {r.filled_name && (
                      <button
                        className="text-button revision-filled"
                        onClick={() => preview(currentDoc.id, `filled:${r.id}`)}
                      >
                        <FileText size={13} /> {r.filled_name}
                      </button>
                    )}
                  </div>
                  <button
                    className="icon-button"
                    aria-label={`Preview version ${r.version}`}
                    onClick={() => preview(currentDoc.id, r.id)}
                  >
                    <Eye size={16} />
                  </button>
                </div>
              ))}
            </section>
            <section className="revision-section">
              <h3>Document history</h3>
              {details.history.slice(0, 15).map((a) => (
                <div className="detail-event" key={a.id}>
                  <span className="activity-dot" />
                  <div>
                    <strong>{a.action}</strong>
                    <small>
                      {a.actor_name} · {date(a.created_at)}
                    </small>
                  </div>
                </div>
              ))}
            </section>
          </aside>
        </div>
      )}
      {modal?.type === "purge" && (
        <PurgeDialog
          lastBackup={storage.lastBackup}
          cleanup={data.maintenance.cleanup}
          onClose={() => setModal(null)}
          onDone={async (message, close = true) => {
            await load();
            if (close) setModal(null);
            notify(message);
          }}
        />
      )}
      {modal?.type === "requestRevision" && (
        <RevisionRequestDialog
          doc={modal.doc}
          details={details}
          onClose={() => setModal(null)}
          onDone={async (message) => {
            await load();
            setModal(null);
            notify(message);
          }}
        />
      )}
      {modal?.type === "importForms" && (
        <ImportBlankForms
          onClose={() => setModal(null)}
          onDone={async (message) => {
            await load();
            notify(message);
          }}
          onLibrary={() => {
            setModal(null);
            setTemplateTab("library");
          }}
        />
      )}
      {modal &&
        !["purge", "importForms", "requestRevision"].includes(modal.type) && (
          <Dialog
            key={modal.type + (modal.item?.id || "")}
            modal={modal}
            data={data}
            onClose={() => setModal(null)}
            onSave={async (message) => {
              await load();
              setModal(null);
              notify(message);
            }}
            perform={perform}
          />
        )}{" "}
      {toast && (
        <div
          className={`toast ${toast.error ? "toast-error" : ""}`}
          role={toast.error ? "alert" : "status"}
        >
          {toast.error ? <AlertCircle size={19} /> : <CheckCircle2 size={19} />}
          <span>{toast.text}</span>
          <button
            aria-label="Dismiss notification"
            onClick={() => setToast(null)}
          >
            <X size={16} />
          </button>
        </div>
      )}
    </div>
  );
}

function Dialog({ modal: m, data, onClose, onSave, perform }) {
  const { user, offices, templates, documents } = data;
  const isDco = user.role === "super_admin";
  const [form, setForm] = useState(() => ({
    ...{
      name: "",
      title: "",
      description: "",
      office_id: user.office_id || "",
      template_id: "",
      retention_years: 5,
      cluster: "ADF",
      code: "",
      form_code: "",
      keywords: "",
      email: "",
      password: "",
      confirm: "",
      role: "staff",
      active: true,
      retention_date: "",
      note: "",
      due_date: "",
      target_office_id: "",
      document_id: "",
    },
    ...m.item,
    ...m.defaults,
  }));
  const [file, setFile] = useState(null),
    [error, setError] = useState(""),
    [busy, setBusy] = useState(false);
  const [suggestion, setSuggestion] = useState("");
  const [uploading, setUploading] = useState(false);
  const [scanning, setScanning] = useState(false);
  const [phoneScan, setPhoneScan] = useState(false);
  const [scanDirty, setScanDirty] = useState(false);
  const [uploadProgress, setUploadProgress] = useState(null);
  const [filePreview, openFilePreview, closeFilePreview] = usePendingPreview();
  const [reading, setReading] = useState(null);
  const readingFor = useRef(null);
  const [codeCheck, setCodeCheck] = useState(null);
  const [fill, setFill] = useState(null);
  const filingNew = m.type === "document" && !m.item;
  const readingMethod = useRef(null);
  readingMethod.current = reading?.analysis?.method || null;
  // Under a template, the copy must show its code; a scanned copy can also
  // fill in the template's blank form.
  useEffect(() => {
    if (!filingNew || !file?.token || !form.template_id) {
      setCodeCheck(null);
      setFill(null);
      return;
    }
    let live = true;
    setCodeCheck({ status: "checking" });
    setFill(null);
    setForm((f) => ({ ...f, override_code: false }));
    (async () => {
      try {
        const check = await call("checkFormCode", {
          template_id: form.template_id,
          fileToken: file.token,
        });
        if (!live) return;
        setCodeCheck(check ? { status: "done", ...check } : null);
        if (check && !check.ok) return;
        const result = await call("templateFields", {
          template_id: form.template_id,
          fileToken: file.token,
        });
        if (!live || result.method !== "ocr") {
          if (live && result.reason && !result.method) {
            // No blank form to fill: only worth saying for scanned copies.
            const scanned = readingMethod.current === "ocr";
            if (scanned)
              setFill({ status: "unavailable", reason: result.reason });
          }
          return;
        }
        if (!result.fields.length) {
          setFill({ status: "unavailable", reason: result.reason });
          return;
        }
        setFill({
          status: "ready",
          ...result,
          use: true,
          values: Object.fromEntries(
            result.fields.map((f) => [f.key, f.value]),
          ),
        });
      } catch (e) {
        if (live) setCodeCheck({ status: "failed", error: e.message });
      }
    })();
    return () => {
      live = false;
    };
  }, [file?.token, form.template_id]);
  const codeBlocked =
    filingNew &&
    codeCheck?.status === "done" &&
    !codeCheck.ok &&
    !(isDco && form.override_code);
  const formRef = useRef(form);
  formRef.current = form;
  const set = (key, value) => setForm((f) => ({ ...f, [key]: value }));
  const bind = (key) => ({
    value: form[key] ?? "",
    onChange: (e) => set(key, e.target.value),
  });
  const editableOffices = offices.filter(
    (o) => isDco || o.id === user.office_id,
  );
  // A new filing's file is read on the server: its printed form code, the
  // office named in its header, and a matching template fill in the fields.
  const readDocument = async (picked) => {
    if (m.type !== "document" || m.item || !picked?.token) return;
    readingFor.current = picked.token;
    setReading({ status: "reading" });
    try {
      const a = await call("analyzeFile", { fileToken: picked.token });
      if (readingFor.current !== picked.token) return;
      const f = formRef.current;
      const next = {};
      const base = picked.name.replace(/\.[^.]+$/, "");
      const formName = a.suggestedTitle;
      if (
        formName &&
        (!f.title.trim() || f.title === base) &&
        !base.toLowerCase().includes(formName.toLowerCase())
      )
        next.title =
          /^(img|image|photo|scan|scanned|document|doc|file|dsc|pxl|cam|screenshot)?[\s_\-.()\d]*(document|page|pages)?[\s_\-.()\d]*$/i.test(
            base,
          )
            ? formName
            : `${formName} – ${base}`;
      if (isDco && a.office && a.office.id !== f.office_id)
        next.office_id = a.office.id;
      const template =
        a.template && templates.find((t) => t.id === a.template.id);
      if (template && template.id !== f.template_id) {
        const office = next.office_id ?? f.office_id;
        if (template.campus_wide || template.office_id === office)
          next.template_id = template.id;
        else if (isDco && !a.office) {
          next.office_id = template.office_id;
          next.template_id = template.id;
        }
      }
      // An office change drops a template that belongs to the old office.
      if (next.office_id && !("template_id" in next) && f.template_id) {
        const current = templates.find((t) => t.id === f.template_id);
        if (
          current &&
          !current.campus_wide &&
          current.office_id !== next.office_id
        )
          next.template_id = "";
      }
      const applied = Object.keys(next);
      if ("template_id" in next || "office_id" in next)
        next.retention_date = "";
      const before = Object.fromEntries(
        Object.keys(next).map((k) => [k, f[k]]),
      );
      if (applied.length) setForm((x) => ({ ...x, ...next }));
      setReading({ status: "done", analysis: a, applied, before });
    } catch (e) {
      if (readingFor.current === picked.token)
        setReading({ status: "failed", error: e.message });
    }
  };
  const undoReading = () => {
    if (reading?.before) setForm((x) => ({ ...x, ...reading.before }));
    setReading((r) => ({ ...r, applied: [], before: null }));
  };
  // A template starts from its blank form: its code, title and owner office
  // fill in the details.
  const readTemplate = async (picked) => {
    if (m.type !== "template" || !picked?.token) return;
    readingFor.current = picked.token;
    setReading({ status: "reading" });
    try {
      const r = await call("analyzeTemplateFile", { fileToken: picked.token });
      if (readingFor.current !== picked.token) return;
      if (!r.ok) {
        setReading({ status: "done", result: r, applied: [] });
        return;
      }
      const f = formRef.current;
      const next = {};
      const base = picked.name.replace(/\.[^.]+$/, "");
      if (!f.name.trim() || f.name === base) next.name = r.name;
      if (r.code && !f.form_code.trim()) next.form_code = r.code.code;
      if (!f.keywords.trim() && r.keywords) next.keywords = r.keywords;
      if (!m.item) {
        // Official BISU forms are shared by every office.
        if (r.campus_wide && !f.campus_wide) next.campus_wide = true;
        else if (!r.campus_wide && r.office_id && r.office_id !== f.office_id)
          next.office_id = r.office_id;
        if (Number(f.retention_years) === 5 && r.retention_years !== 5)
          next.retention_years = r.retention_years;
      }
      const before = Object.fromEntries(
        Object.keys(next).map((k) => [k, f[k]]),
      );
      if (Object.keys(next).length) setForm((x) => ({ ...x, ...next }));
      setReading({
        status: "done",
        result: r,
        applied: Object.keys(next),
        before,
      });
    } catch (e) {
      if (readingFor.current === picked.token)
        setReading({ status: "failed", error: e.message });
    }
  };
  const choose = async () => {
    setUploading(true);
    setUploadProgress(null);
    setError("");
    try {
      const f = await unwrap(api.chooseFile({ onProgress: setUploadProgress }));
      if (f) {
        setFile(f);
        if (m.type === "document" && !form.title)
          set("title", f.name.replace(/\.[^.]+$/, ""));
        if (m.type === "template" && !form.name)
          set("name", f.name.replace(/\.[^.]+$/, ""));
        readDocument(f);
        readTemplate(f);
      }
    } catch (e) {
      setError(e.message);
    } finally {
      setUploading(false);
    }
  };
  // A scan sent from a phone becomes this form's file, like an upload.
  const receivePhoneScan = (received) => {
    setPhoneScan(false);
    setFile(received);
    if (m.type === "document" && !formRef.current.title)
      set("title", received.name.replace(/\.pdf$/i, ""));
    readDocument(received);
    readTemplate(received);
  };
  const phoneScanPanel = phoneScan && (
    <PhoneScanQR
      label={
        m.type === "template"
          ? `Blank form: ${form.name || "template"}`
          : m.template?.name ||
            (m.type === "revision" ? "New revision" : "Document")
      }
      onFile={receivePhoneScan}
      onCancel={() => setPhoneScan(false)}
    />
  );
  const filePicker = (
    <>
      {!scanning && (
        <button
          type="button"
          className={`file-picker ${file ? "has-file" : ""}`}
          onClick={choose}
          disabled={uploading}
        >
          <span>{file ? <FileCheck2 size={26} /> : <FileUp size={28} />}</span>
          <strong>
            {uploading
              ? uploadProgress === null
                ? "Opening file picker…"
                : uploadProgress === 100
                  ? "Checking uploaded file…"
                  : `Uploading file… ${uploadProgress}%`
              : file
                ? file.name
                : m.type === "template"
                  ? "Choose the blank form file"
                  : "Choose a document file"}
          </strong>
          <small>
            {file
              ? `${bytes(file.size)} · Click to replace`
              : m.type === "template"
                ? "The blank form: Word, Excel or PDF · Up to 100 MB"
                : "PDF, Office documents, text, or images · Up to 100 MB"}
          </small>
        </button>
      )}
      {file && !scanning && (
        <Button
          type="button"
          icon={Eye}
          disabled={uploading}
          variant="preview-chosen"
          onClick={() =>
            openFilePreview(file.name, () => api.previewChosen(file))
          }
        >
          Preview file before saving
        </Button>
      )}
      {isPhone && !scanning && (
        <Button
          type="button"
          icon={Camera}
          disabled={uploading}
          onClick={() => setScanning(true)}
        >
          Scan pages with phone
        </Button>
      )}
      {!isPhone && !scanning && !phoneScan && (
        <Button
          type="button"
          icon={QrCode}
          disabled={uploading}
          onClick={() => setPhoneScan(true)}
        >
          Scan with your phone (QR code)
        </Button>
      )}
      {phoneScanPanel}
      {scanning && (
        <ScanPages
          onDirty={setScanDirty}
          onBusy={setUploading}
          onCancel={() => {
            setScanning(false);
            setScanDirty(false);
          }}
          onReady={async (scannedFile) => {
            setUploadProgress(0);
            try {
              const result = await unwrap(
                uploadFile(scannedFile, { onProgress: setUploadProgress }),
              );
              setFile(result);
              if (m.type === "document" && !form.title)
                set("title", result.name.replace(/\.pdf$/i, ""));
              readDocument(result);
              setScanDirty(false);
              setScanning(false);
            } finally {
              setUploading(false);
            }
          }}
        />
      )}
    </>
  );
  const officeField = (
    label = "Filing office",
    all = false,
    key = "office_id",
  ) =>
    !isDco && !all ? (
      <Field
        label={label}
        hint="Documents are filed under your assigned office. Use Send to office to share them with another office."
      >
        <input
          readOnly
          value={offices
            .filter((o) => o.id === user.office_id)
            .map((o) => `${o.code} — ${o.name}`)
            .join("")}
        />
      </Field>
    ) : (
      <Field
        label={label}
        hint="Type an office name or code, then select a result."
      >
        <SearchSelect
          options={officeOptions(all ? offices : editableOffices)}
          value={form[key] || ""}
          placeholder="Search office name or code…"
          noun="office"
          onChange={(value) => {
            set(key, value);
            if (
              key === "office_id" &&
              !templates.find((t) => t.id === form.template_id)?.campus_wide
            ) {
              set("template_id", "");
              set("retention_date", "");
            }
          }}
        />
      </Field>
    );
  // Office codes stay in capitals inside names and titles.
  const codes = offices.map((o) => o.code);
  const FORMAT = {
    person: (v) => formats.personName(v, codes),
    title: (v) => formats.titleText(v, codes),
    sentence: formats.sentence,
    code: formats.code,
    email: formats.email,
    keywords: formats.keywords,
  };
  const text = (key, label, { type, matchWith, format, ...props } = {}) => (
    <Field label={label}>
      {type === "password" ? (
        <PasswordInput {...bind(key)} matchWith={matchWith} {...props} />
      ) : (
        <input
          {...bind(key)}
          type={type}
          onBlur={
            format
              ? (e) => {
                  const value = FORMAT[format](e.target.value);
                  if (value !== e.target.value) set(key, value);
                }
              : undefined
          }
          {...props}
        />
      )}
    </Field>
  );
  const fromTemplate = m.type === "document" && !m.item ? m.template : null;
  const titles = {
    document: m.item
      ? "Edit document details"
      : fromTemplate
        ? `Use template: ${fromTemplate.name}`
        : "File a document",
    revision: "Add a new revision",
    route: "Send to another office",
    office: m.item ? "Edit office" : "Add an office",
    template: m.item ? "Edit form template" : "Add a form template",
    user: isDco
      ? m.item
        ? "Edit workspace member"
        : "Add a workspace member"
      : m.item
        ? "Edit staff member"
        : "Add a staff member",
    request: "Request a document",
    fulfill: "Fulfill document request",
    password: "Change your password",
  };
  const submit = async (e) => {
    e.preventDefault();
    if (busy || uploading) return;
    if (scanning) {
      setError("Finish or cancel the scan before submitting this form.");
      return;
    }
    if (m.type === "template" && !file && !m.item?.file_id) {
      setError(
        "Choose the blank form file (Word, Excel or PDF) for this template.",
      );
      return;
    }
    setBusy(true);
    setError("");
    try {
      const payload = {
        ...form,
        campus_wide: !!form.campus_wide,
        fileToken: file?.token,
        override_code: isDco && !!form.override_code,
        resolved: Object.entries(form.resolved || {}).map(([id, r]) => ({
          id,
          note: r.note,
        })),
        form_values:
          fill?.status === "ready" && fill.use ? fill.values : undefined,
      };
      if (m.type === "document") {
        if (m.item) await call("updateDocument", payload);
        else await call("createDocument", payload);
      } else if (m.type === "revision") await call("addRevision", payload);
      else if (m.type === "route") await call("route", payload);
      else if (m.type === "office") await call("saveOffice", payload);
      else if (m.type === "template") await call("saveTemplate", payload);
      else if (m.type === "user") await call("saveUser", payload);
      else if (m.type === "request") await call("createRequest", payload);
      else if (m.type === "fulfill") await call("fulfillRequest", payload);
      else if (m.type === "password") {
        if (form.password !== form.confirm)
          throw new Error("New passwords do not match.");
        await call("changePassword", payload);
        await unwrap(
          api.rememberAccount({
            email: user.email,
            password: form.password,
            onlyIfSaved: true,
          }),
        ).catch(() => {});
      }
      await onSave(
        {
          document: "Document saved.",
          revision: "Revision added. Document returned to review.",
          route: "Document sent to the receiving office.",
          office: "Office saved.",
          template: "Template saved.",
          user: isDco
            ? "Workspace member saved."
            : m.item
              ? "Staff member updated."
              : "Staff account created and active.",
          request: "Request created.",
          fulfill: "Request fulfilled.",
          password: "Password changed.",
        }[m.type],
      );
    } catch (e) {
      setError(e.message);
    } finally {
      setBusy(false);
    }
  };
  if (m.type === "confirm")
    return (
      <Modal title={m.title} onClose={busy ? () => {} : onClose}>
        <div className="modal-body">
          <p className="confirm-text">{m.text}</p>
          {error && (
            <div className="error" role="alert">
              {error}
            </div>
          )}
        </div>
        <div className="modal-footer">
          <Button disabled={busy} onClick={onClose}>
            Cancel
          </Button>
          <Button
            variant="primary"
            disabled={busy || uploading}
            onClick={async () => {
              setBusy(true);
              try {
                await m.action();
                await onSave("Action completed.");
              } catch (e) {
                setError(e.message);
              } finally {
                setBusy(false);
              }
            }}
          >
            {busy ? "Saving…" : "Confirm"}
          </Button>
        </div>
      </Modal>
    );
  if (m.type === "preview")
    return (
      <Modal
        title={m.preview.name}
        subtitle={m.preview.note || "Document preview"}
        onClose={onClose}
        wide
      >
        <div className="preview-body">
          {m.preview.unsupported ? (
            <Empty
              icon={FileText}
              title="View the original file"
              text={
                m.preview.note ||
                "This file is too large to display here (over 25 MB for Office files, 60 MB for PDFs and images). Open the original to view it with its full formatting."
              }
              action={
                <Button
                  icon={FolderOpen}
                  variant="primary"
                  onClick={() =>
                    perform(() =>
                      unwrap(
                        m.templateId
                          ? api.exportTemplate(m.templateId)
                          : api.openFile(m.id, m.revisionId),
                      ),
                    )
                  }
                >
                  {m.templateId
                    ? "Download original"
                    : isDesktop
                      ? "Open document"
                      : "Download document"}
                </Button>
              }
            />
          ) : (
            <>
              {m.marks && (
                <div className="marks-legend">
                  {m.marks.items.map((i) => (
                    <span key={i.id} className={`mark-chip ${i.status}`}>
                      <b>{i.number}</b> {i.text}
                    </span>
                  ))}
                </div>
              )}
              <DocumentPreview
                preview={m.preview}
                annotations={
                  m.marks
                    ? {
                        items: m.marks.items,
                        focus: m.marks.focus,
                        drawing: false,
                        onSelect: () => {},
                      }
                    : null
                }
              />
            </>
          )}
        </div>
        <div className="modal-footer">
          <Button onClick={onClose}>Close</Button>
          <Button
            icon={Download}
            variant="primary"
            onClick={() =>
              perform(
                () =>
                  unwrap(
                    m.templateId
                      ? api.exportTemplate(m.templateId)
                      : api.exportFile(m.id, m.revisionId),
                  ),
                "Document copy saved.",
              )
            }
          >
            Save copy
          </Button>
        </div>
      </Modal>
    );
  return (
    <Modal
      title={titles[m.type]}
      subtitle={
        fromTemplate
          ? `Upload the filled-in form, or scan the paper copy. Its footer must show ${fromTemplate.form_code}, the same as the template.`
          : m.type === "document"
            ? "Clear details now make records easier to find later."
            : m.type === "revision"
              ? "Earlier versions remain available in the document history."
              : null
      }
      onClose={
        busy || uploading
          ? () => {}
          : () => {
              if (!scanDirty || window.confirm("Discard these scanned pages?"))
                onClose();
            }
      }
    >
      {filePreview && (
        <FilePreviewModal state={filePreview} onClose={closeFilePreview} />
      )}
      <form onSubmit={submit}>
        <div className="modal-body">
          {m.type === "document" && (
            <>
              {!m.item &&
                (fromTemplate && !file && !scanning && phoneScan ? (
                  phoneScanPanel
                ) : fromTemplate && !file && !scanning ? (
                  <div className="use-template-choices">
                    {!isPhone && (
                      <button
                        type="button"
                        className="use-choice primary"
                        disabled={uploading}
                        onClick={() => setPhoneScan(true)}
                      >
                        <QrCode size={26} />
                        <strong>Scan the paper copy with your phone</strong>
                        <small>
                          Show a QR code, scan it with the phone, and photograph
                          each page. The filled-in digital form is made from it.
                        </small>
                      </button>
                    )}
                    {isPhone && (
                      <button
                        type="button"
                        className="use-choice primary"
                        disabled={uploading}
                        onClick={() => setScanning(true)}
                      >
                        <Camera size={26} />
                        <strong>Scan the paper copy</strong>
                        <small>
                          Take a photo of each page. The filled-in digital form
                          is made from it.
                        </small>
                      </button>
                    )}
                    <button
                      type="button"
                      className="use-choice"
                      disabled={uploading}
                      onClick={choose}
                    >
                      <FileUp size={26} />
                      <strong>
                        {uploading
                          ? uploadProgress === null || uploadProgress === 100
                            ? "Opening…"
                            : `Uploading… ${uploadProgress}%`
                          : "Upload the filled-in file"}
                      </strong>
                      <small>
                        Word, Excel or PDF completed on a computer, or a scan or
                        photo.
                      </small>
                    </button>
                  </div>
                ) : (
                  filePicker
                ))}
              {!m.item && reading && !scanning && (
                <DocumentReading
                  key={file?.token}
                  reading={reading}
                  isDco={isDco}
                  onUndo={undoReading}
                />
              )}
              {text("title", "Document title", {
                format: "sentence",
                required: true,
                maxLength: 200,
                placeholder: "e.g. Faculty development plan",
              })}
              {!fromTemplate && (
                <div className="classification-assist">
                  <Button
                    type="button"
                    icon={Search}
                    onClick={async () => {
                      try {
                        const match = await call("classify", {
                          text: [form.title, form.description, file?.name]
                            .filter(Boolean)
                            .join(" "),
                        });
                        if (match) {
                          setForm((f) => ({
                            ...f,
                            office_id: match.office_id ?? f.office_id,
                            template_id: match.template_id,
                            retention_date: "",
                          }));
                          setSuggestion(
                            match.reason +
                              ". Check the suggestion before saving.",
                          );
                        } else
                          setSuggestion(
                            "No clear match. Choose the office and template below.",
                          );
                      } catch (e) {
                        setError(e.message);
                      }
                    }}
                  >
                    {isDco ? "Suggest office & template" : "Suggest template"}
                  </Button>
                  <small>
                    {suggestion ||
                      "Matches registered codes and keywords in the title, description, and file name."}
                  </small>
                </div>
              )}
              {officeField()}
              <Field label="Form template (optional)">
                <SearchSelect
                  value={form.template_id || ""}
                  emptyLabel="General document (no template)"
                  noun="template"
                  onChange={(v) => {
                    set("template_id", v);
                    set("retention_date", "");
                  }}
                  options={templates
                    .filter(
                      (t) => t.campus_wide || t.office_id === form.office_id,
                    )
                    .map((t) => ({
                      value: t.id,
                      label: t.name,
                      detail: `${t.campus_wide ? "All offices · " : ""}${t.form_code} · ${t.retention_years}-year retention`,
                    }))}
                />
              </Field>
              {filingNew && codeCheck && (
                <CodeCheck
                  check={codeCheck}
                  isDco={isDco}
                  override={!!form.override_code}
                  onOverride={(v) => set("override_code", v)}
                />
              )}
              {filingNew && fill && (
                <TemplateFill
                  fill={fill}
                  onUse={(use) => setFill((f) => ({ ...f, use }))}
                  onPreview={() =>
                    openFilePreview(`${fill.template.name} (filled in)`, () =>
                      api.call("previewFilledForm", {
                        template_id: form.template_id,
                        form_values: fill.values,
                      }),
                    )
                  }
                  onChange={(key, value) =>
                    setFill((f) => ({
                      ...f,
                      values: { ...f.values, [key]: value },
                    }))
                  }
                />
              )}
              <Field label="Description / searchable keywords (optional)">
                <textarea
                  {...bind("description")}
                  rows={3}
                  maxLength={10000}
                  placeholder="Add context that will help your office find this record."
                />
              </Field>
              <Field
                label="Retention review date (optional)"
                hint={`Leave empty to use the ${templates.find((t) => t.id === form.template_id)?.retention_years || offices.find((o) => o.id === form.office_id)?.retention_years || 5}-year filing policy.`}
              >
                <input type="date" {...bind("retention_date")} />
              </Field>
              {!m.item && (
                <div className="info-strip">
                  <ShieldCheck size={17} />
                  <span>
                    A unique control number is assigned when you save. New
                    documents start in review.
                  </span>
                </div>
              )}
            </>
          )}
          {m.type === "revision" && (
            <>
              {filePicker}
              {m.changes?.length > 0 && (
                <div className="changes-to-fix">
                  <strong>Requested changes</strong>
                  <small className="muted">
                    Tick the changes this revision makes. The reviewer checks
                    each one.
                  </small>
                  {m.changes.map((c) => {
                    const done = form.resolved?.[c.id];
                    return (
                      <div
                        key={c.id}
                        className={`change-card ${done ? "done" : ""}`}
                      >
                        <label className="checkbox">
                          <input
                            type="checkbox"
                            checked={!!done}
                            onChange={(e) =>
                              setForm((f) => {
                                const next = { ...(f.resolved || {}) };
                                if (e.target.checked)
                                  next[c.id] = next[c.id] || { note: "" };
                                else delete next[c.id];
                                return { ...f, resolved: next };
                              })
                            }
                          />
                          <span>
                            <b className="change-number">{c.number}</b> {c.text}
                            <small className="muted"> · {changeWhere(c)}</small>
                          </span>
                        </label>
                        {done && (
                          <input
                            aria-label={`What you changed for ${c.number}`}
                            placeholder="What you changed (optional)"
                            maxLength={1000}
                            value={done.note}
                            onChange={(e) =>
                              setForm((f) => ({
                                ...f,
                                resolved: {
                                  ...f.resolved,
                                  [c.id]: { note: e.target.value },
                                },
                              }))
                            }
                          />
                        )}
                      </div>
                    );
                  })}
                </div>
              )}
              <Field label="What changed?">
                <textarea
                  required
                  {...bind("note")}
                  maxLength={2000}
                  rows={3}
                  placeholder="Briefly describe the changes in this revision."
                />
              </Field>
              <div className="info-strip">
                <History size={17} />
                <span>
                  This will create version {m.item.version + 1} and return the
                  document to review.
                </span>
              </div>
            </>
          )}
          {m.type === "route" && (
            <>
              {officeField("Receiving office", true)}
              <div className="info-strip">
                <Inbox size={18} />
                <span>
                  The original stays with {m.item.office_code}. The receiving
                  office gets read access and a receipt is recorded when they
                  preview or open it.
                </span>
              </div>
            </>
          )}
          {m.type === "office" && (
            <>
              <div className="form-grid">
                {text("code", "Office code", {
                  format: "code",
                  required: true,
                  maxLength: 10,
                  disabled: !!m.item,
                  placeholder: "e.g. HRM",
                })}
                <Field label="Cluster">
                  <SearchSelect
                    value={form.cluster}
                    disabled={!!m.item}
                    noun="cluster"
                    onChange={(v) => set("cluster", v)}
                    options={Object.entries(clusters).map(([k, v]) => ({
                      value: k,
                      label: v,
                      detail: k,
                    }))}
                  />
                </Field>
              </div>
              {text("name", "Office name", {
                format: "title",
                required: true,
                maxLength: 200,
              })}
              {text("retention_years", "Default retention (years)", {
                type: "number",
                min: 1,
                max: 100,
                required: true,
              })}
              <div className="info-strip">
                Existing document dates remain unchanged when an office policy
                changes.
              </div>
            </>
          )}
          {m.type === "template" && (
            <>
              <Field
                label="Blank form file"
                hint={
                  m.item?.original_name
                    ? `Current blank form: ${m.item.original_name}. Choose a file to replace it.`
                    : "Required. The form offices download and fill in. Its code, title and revision are read from it."
                }
              >
                {filePicker}
              </Field>
              {reading && (
                <TemplateReading reading={reading} onUndo={undoReading} />
              )}
              {text("name", "Template name", {
                format: "title",
                required: true,
                maxLength: 200,
                placeholder: "e.g. Leave application",
              })}
              <Field
                label="Available to"
                hint={
                  form.campus_wide
                    ? "Every office can see and use this form. Completed copies are filed under the office of the person who submits them."
                    : "Only this office (and the DCO) can see and use this form."
                }
              >
                <SearchSelect
                  noun="choice"
                  placeholder="Search office name or code…"
                  value={form.campus_wide ? CAMPUS_WIDE : form.office_id || ""}
                  onChange={(v) => {
                    if (v === CAMPUS_WIDE) set("campus_wide", true);
                    else {
                      set("campus_wide", false);
                      set("office_id", v);
                    }
                  }}
                  options={[
                    {
                      value: CAMPUS_WIDE,
                      label: "All offices (campus-wide)",
                      detail: "One shared form for every office",
                    },
                    ...officeOptions(offices),
                  ]}
                />
              </Field>
              {text("form_code", "Registered form code", {
                format: "code",
                required: true,
                maxLength: 80,
                placeholder: "e.g. F-ADF-HRM-015",
              })}
              {text("keywords", "Matching keywords (comma separated)", {
                format: "keywords",
                maxLength: 2000,
                placeholder: "leave, absence, vacation",
              })}
              {text("retention_years", "Retention (years)", {
                type: "number",
                min: 1,
                max: 100,
                required: true,
              })}
            </>
          )}
          {m.type === "user" && (
            <>
              {text("name", "Full name", {
                format: "person",
                required: true,
                maxLength: 200,
              })}
              {text("email", "Email address", {
                format: "email",
                required: true,
                type: "email",
                autoComplete: "off",
              })}
              {isDco ? (
                <>
                  <Field label="Access role">
                    <SearchSelect
                      value={form.role}
                      noun="role"
                      onChange={(v) => set("role", v)}
                      options={[
                        {
                          value: "staff",
                          label: "Staff member",
                          detail: "File and revise office documents",
                        },
                        {
                          value: "admin",
                          label: "Office administrator",
                          detail: "Review records and manage office staff",
                        },
                        {
                          value: "super_admin",
                          label: "Document Control Officer",
                          detail: "Manage all offices",
                        },
                      ]}
                    />
                  </Field>
                  {form.role !== "super_admin" &&
                    officeField("Assigned office", true)}
                </>
              ) : (
                <div className="form-grid even">
                  <Field label="Access role">
                    <input readOnly value="Staff member" />
                  </Field>
                  {officeField("Assigned office")}
                </div>
              )}
              {text(
                "password",
                m.item
                  ? "Reset password (leave blank to keep current)"
                  : "Initial password",
                {
                  required: !m.item,
                  type: "password",
                  minLength: 10,
                  maxLength: 128,
                  autoComplete: "new-password",
                },
              )}
              {m.item && (
                <label className="checkbox">
                  <input
                    type="checkbox"
                    checked={form.active}
                    onChange={(e) => set("active", e.target.checked)}
                  />{" "}
                  Account is active
                </label>
              )}
              <div className="info-strip">
                <LockKeyhole size={18} />
                <span>
                  {isDco
                    ? "This account works in the desktop and office web portal. Share the initial password privately with the member."
                    : m.item
                      ? "Changes apply immediately. A disabled staff account can no longer sign in."
                      : "The account is active immediately — no DCO approval needed. Share the initial password privately with your staff member."}
                </span>
              </div>
            </>
          )}
          {m.type === "request" && (
            <>
              {text("title", "Request title", {
                format: "sentence",
                required: true,
                maxLength: 200,
                placeholder: "e.g. Updated faculty workload",
              })}
              {officeField("Request from", true, "target_office_id")}
              <p className="muted">
                The selected office receives this request and can provide the
                document. The DCO can also monitor and assist.
              </p>
              <Field label="What do you need?">
                <textarea
                  required
                  {...bind("description")}
                  maxLength={4000}
                  rows={4}
                  placeholder="Specify the document and any important details."
                />
              </Field>
              {text("due_date", "Needed by (optional)", { type: "date" })}
            </>
          )}
          {m.type === "fulfill" && (
            <>
              <div className="info-strip">
                {m.item.title} — {m.item.description}
              </div>
              <Field label="Document to deliver">
                <SearchSelect
                  value={form.document_id || ""}
                  placeholder="Search title or control number…"
                  noun="document"
                  onChange={(v) => set("document_id", v)}
                  options={documents
                    .filter(
                      (d) =>
                        d.status !== "archived" &&
                        (isDco || d.office_id === user.office_id),
                    )
                    .map((d) => ({
                      value: d.id,
                      label: d.title,
                      detail: `${d.code} · ${d.office_code}`,
                    }))}
                />
              </Field>
              <p className="muted">
                The request will be linked to this document. If the requester
                belongs to another office, the document is routed there.
              </p>
            </>
          )}
          {m.type === "password" && (
            <>
              {text("current", "Current password", {
                required: true,
                type: "password",
                autoComplete: "current-password",
              })}
              {text("password", "New password", {
                required: true,
                type: "password",
                minLength: 10,
                maxLength: 128,
                autoComplete: "new-password",
              })}
              {text("confirm", "Confirm new password", {
                required: true,
                type: "password",
                matchWith: form.password,
                autoComplete: "new-password",
              })}
            </>
          )}
          {error && (
            <div className="error" role="alert">
              <AlertCircle size={18} />
              {error}
            </div>
          )}
        </div>
        <div className="modal-footer">
          <Button
            type="button"
            disabled={busy || uploading}
            onClick={() => {
              if (!scanDirty || window.confirm("Discard these scanned pages?"))
                onClose();
            }}
          >
            Cancel
          </Button>
          <Button
            type="submit"
            icon={m.type === "document" ? FileCheck2 : Check}
            variant="primary"
            disabled={busy || uploading || scanning || codeBlocked}
          >
            {busy
              ? "Saving…"
              : m.type === "document" && !m.item
                ? "File document"
                : m.type === "request"
                  ? "Create request"
                  : "Save changes"}
          </Button>
        </div>
      </form>
    </Modal>
  );
}
/**
 * Office portal pages can stay open for days, and they keep working across
 * main-server restarts. When the server has been updated, offer a refresh
 * (never automatic: that would discard a scan in progress).
 */
function UpdateBanner() {
  const [ready, setReady] = useState(false);
  const [dismissed, setDismissed] = useState(false);
  useEffect(() => {
    if (isDesktop) return;
    let stopped = false;
    const check = async () => {
      try {
        const res = await fetch("./version.json", { cache: "no-store" });
        if (!res.ok) return; // development server: no version file
        const { build } = await res.json();
        if (!stopped && build && build !== __BUILD_ID__) setReady(true);
      } catch {
        // Offline or server restarting; try again later.
      }
    };
    const onVisible = () => {
      if (!document.hidden) check();
    };
    const timer = setInterval(check, 60000);
    document.addEventListener("visibilitychange", onVisible);
    window.addEventListener("online", check);
    return () => {
      stopped = true;
      clearInterval(timer);
      document.removeEventListener("visibilitychange", onVisible);
      window.removeEventListener("online", check);
    };
  }, []);
  if (!ready || dismissed) return null;
  return (
    <div className="update-banner" role="status">
      <RefreshCw size={18} aria-hidden="true" />
      <span>
        <strong>The system has been updated.</strong> Refresh to load the latest
        version. Finish any scan first: refreshing clears scanned pages that
        have not been used yet.
      </span>
      <Button variant="small primary" onClick={() => location.reload()}>
        Refresh now
      </Button>
      <button
        type="button"
        className="icon-button"
        aria-label="Remind me later"
        onClick={() => setDismissed(true)}
      >
        <X size={16} />
      </button>
    </div>
  );
}
const scanToken = new URLSearchParams(window.location.search).get("scan");
createRoot(document.getElementById("root")).render(
  scanToken && !isDesktop ? (
    <>
      <PhoneHandoffPage token={scanToken} />
      <ScrollButtons />
    </>
  ) : (
    <>
      <App />
      <UpdateBanner />
      <ScrollButtons />
    </>
  ),
);
