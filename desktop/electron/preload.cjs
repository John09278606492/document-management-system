const { contextBridge, ipcRenderer } = require("electron");
contextBridge.exposeInMainWorld(
  "dms",
  Object.freeze({
    allowOfficeConnections: () =>
      ipcRenderer.invoke("dms:allow-office-connections"),
    serverStatus: () => ipcRenderer.invoke("dms:server-status"),
    serverControl: (payload) =>
      ipcRenderer.invoke("dms:server-control", payload),
    portalLink: (url, copy = false) =>
      ipcRenderer.invoke("dms:portal-link", { url, copy }),
    call: (action, payload = {}) =>
      ipcRenderer.invoke("dms:call", action, payload),
    chooseFile: () => ipcRenderer.invoke("dms:choose-file"),
    openFile: (documentId, revisionId) =>
      ipcRenderer.invoke("dms:open-file", documentId, revisionId),
    preview: (documentId, revisionId) =>
      ipcRenderer.invoke("dms:preview", documentId, revisionId),
    exportFile: (documentId, revisionId) =>
      ipcRenderer.invoke("dms:export-file", documentId, revisionId),
    backup: () => ipcRenderer.invoke("dms:backup"),
    restore: () => ipcRenderer.invoke("dms:restore"),
    exportRegister: () => ipcRenderer.invoke("dms:export-register"),
    reportExport: (p, format) => ipcRenderer.invoke("dms:report-export", p, format),
    previewTemplate: (id) =>
      ipcRenderer.invoke("dms:call", "previewTemplate", { id }),
    exportTemplate: (id) => ipcRenderer.invoke("dms:export-template", id),
    openDataFolder: () => ipcRenderer.invoke("dms:open-data-folder"),
    importFormsScan: (mode) => ipcRenderer.invoke("dms:import-forms-scan", mode),
    importFormsCancel: () => ipcRenderer.invoke("dms:import-forms-cancel"),
    previewChosen: (file) => ipcRenderer.invoke("dms:preview-chosen", file?.token),
    createScanHandoff: (label) => ipcRenderer.invoke("dms:handoff-create", label),
    scanHandoffStatus: (token) => ipcRenderer.invoke("dms:handoff-status", token),
    importPreview: (token, id) =>
      ipcRenderer.invoke("dms:import-preview", token, id),
    importFormsApply: (token, ids) =>
      ipcRenderer.invoke("dms:import-forms-apply", token, ids),
    onImportProgress: (callback) => {
      const listener = (_event, progress) => callback(progress);
      ipcRenderer.on("dms:import-progress", listener);
      return () => ipcRenderer.removeListener("dms:import-progress", listener);
    },
    chooseBackupScheduleFolder: () =>
      ipcRenderer.invoke("dms:choose-backup-schedule-folder"),
    savedAccounts: () => ipcRenderer.invoke("dms:saved-accounts"),
    savedAccountPassword: (email) =>
      ipcRenderer.invoke("dms:saved-account-password", email),
    rememberAccount: (payload) =>
      ipcRenderer.invoke("dms:remember-account", payload),
    forgetAccount: (email) => ipcRenderer.invoke("dms:forget-account", email),
    forgetSavedPassword: (email) =>
      ipcRenderer.invoke("dms:forget-saved-password", email),
  }),
);
