import React, { useEffect, useRef, useState } from "react";
import {
  Globe2,
  Server,
  Copy,
  ExternalLink,
  Play,
  Square,
  RefreshCw,
  Users,
  Network,
} from "lucide-react";
import { api } from "./api";
export default function ServerPanel({ compact = false, admin = false }) {
  const [status, setStatus] = useState(null),
    [port, setPort] = useState("4377"),
    [busy, setBusy] = useState(false),
    [message, setMessage] = useState(""),
    [error, setError] = useState("");
  const initialized = useRef(false);
  const refresh = async () => {
    try {
      const r = await api.serverStatus();
      if (!r.ok) throw new Error(r.error);
      setStatus(r.value);
      if (!initialized.current) {
        setPort(String(r.value.port));
        initialized.current = true;
      }
    } catch (e) {
      setError(e.message);
    }
  };
  useEffect(() => {
    refresh();
    const interval = setInterval(refresh, 5000);
    return () => clearInterval(interval);
  }, []);
  const link = async (url, copy) => {
    try {
      const r = await api.portalLink(url, copy);
      if (!r.ok) throw new Error(r.error);
      setMessage(
        copy
          ? "Portal address copied. Share it with the office."
          : "Office portal opened in your browser.",
      );
      setError("");
    } catch (e) {
      setError(e.message);
    }
  };
  const control = async (action) => {
    setBusy(true);
    setError("");
    setMessage("");
    try {
      const r = await api.serverControl({ action, port: Number(port) });
      if (!r.ok) throw new Error(r.error);
      setStatus(r.value);
      setMessage(
        action === "stop"
          ? "Portal stopped. Browser sessions have been signed out."
          : "Portal started. Offices can connect using the address below.",
      );
    } catch (e) {
      setError(e.message);
    } finally {
      setBusy(false);
    }
  };
  return (
    <section
      className={`panel server-panel ${compact ? "compact" : ""}`}
      aria-label="Office web portal server"
    >
      <div className="server-panel-heading">
        <span className="server-symbol">
          <Globe2 size={24} />
        </span>
        <div>
          <h2>Office web portal</h2>
          <p>This desktop is the main server for your offices.</p>
        </div>
        <span className={`server-state ${status?.running ? "running" : ""}`}>
          <i />
          {status?.running ? "Running" : "Stopped"}
        </span>
      </div>
      {status?.error && (
        <div className="error" role="alert">
          {status.error}
        </div>
      )}
      {!status ? (
        <p className="muted">Checking the local server…</p>
      ) : (
        <>
          <p className="server-description">
            Open a portal address on another computer connected to the same
            Wi-Fi or LAN. Keep this desktop app open while offices are working.
          </p>
          <div className="portal-addresses">
            {status.addresses.length ? (
              status.addresses.map((a) => (
                <div className="portal-address" key={a.url}>
                  <Network size={18} />
                  <div>
                    <small>{a.adapter} · For other offices</small>
                    <code>{a.url}</code>
                  </div>
                  <button
                    className="button"
                    disabled={!status.running}
                    onClick={() => link(a.url, true)}
                    aria-label={`Copy ${a.url}`}
                  >
                    <Copy size={14} />
                    Copy
                  </button>
                  {!compact && (
                    <button
                      className="icon-button"
                      disabled={!status.running}
                      onClick={() => link(a.url, false)}
                      aria-label={`Open ${a.url}`}
                    >
                      <ExternalLink size={16} />
                    </button>
                  )}
                </div>
              ))
            ) : (
              <div className="info-strip">
                No LAN address detected. Connect this computer to your campus
                Wi-Fi or Ethernet.
              </div>
            )}
          </div>
          <div className="server-local">
            <span>
              On this computer: <code>{status.localUrl}</code>
            </span>
            <button
              className="text-button"
              disabled={!status.running}
              onClick={() => link(status.localUrl, false)}
            >
              Open portal <ExternalLink size={14} />
            </button>
          </div>
          {!compact && (
            <>
              <div className="server-facts">
                <span>
                  <Server size={17} />
                  <strong>Shared SQLite database</strong>
                  <small>
                    All offices work with the main server’s records.
                  </small>
                </span>
                <span>
                  <Users size={17} />
                  <strong>
                    {status.sessions} browser session
                    {status.sessions === 1 ? "" : "s"}
                  </strong>
                  <small>
                    Separate sign-ins and office access permissions.
                  </small>
                </span>
              </div>
              <ol className="server-steps">
                <li>
                  Create an account in <strong>User management</strong> and
                  assign its office.
                </li>
                <li>
                  Share the LAN address above. Office staff sign in using that
                  account.
                </li>
                <li>
                  Use <strong>Allow office connections</strong> below to add the
                  limited Windows Firewall rule. Windows asks for administrator
                  approval; access is restricted to this app and your local
                  subnet.
                </li>
              </ol>
              <p className="server-network-note">
                Use a trusted campus network. This portal uses local HTTP; do
                not forward its port to the public internet. A reserved IP
                address keeps the office link consistent.
              </p>
            </>
          )}
          {admin && !compact && (
            <div className="server-controls">
              <label htmlFor="server-port">
                Server port
                <input
                  id="server-port"
                  type="number"
                  min="1024"
                  max="65535"
                  value={port}
                  onChange={(e) => setPort(e.target.value)}
                  disabled={busy || status.running}
                />
              </label>
              <button
                className={`button ${status.running ? "" : "primary"}`}
                disabled={busy}
                onClick={() => control(status.running ? "stop" : "start")}
              >
                {status.running ? <Square size={15} /> : <Play size={15} />}{" "}
                {busy
                  ? "Updating…"
                  : status.running
                    ? "Stop portal"
                    : "Start portal"}
              </button>
              <button className="button" disabled={busy} onClick={refresh}>
                <RefreshCw size={15} />
                Refresh addresses
              </button>
              <button
                className="button"
                disabled={busy || !status.running}
                onClick={async () => {
                  setBusy(true);
                  setMessage(
                    "Approve the Windows administrator prompt to allow office connections.",
                  );
                  setError("");
                  try {
                    const r = await api.allowOfficeConnections();
                    if (!r.ok) throw new Error(r.error);
                    setMessage(
                      "Windows Firewall now allows this portal from your local subnet.",
                    );
                  } catch (e) {
                    setMessage("");
                    setError(e.message);
                  } finally {
                    setBusy(false);
                  }
                }}
              >
                <Network size={15} />
                Allow office connections
              </button>
            </div>
          )}
        </>
      )}
      {error && (
        <div className="error" role="alert">
          {error}
        </div>
      )}
      {message && (
        <p className="server-feedback" role="status">
          {message}
        </p>
      )}
    </section>
  );
}
