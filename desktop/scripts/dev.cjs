const path = require("node:path"),
  fs = require("node:fs");
const { spawn } = require("node:child_process");
const root = path.resolve(__dirname, "..");
let child,
  watcher,
  backend,
  stopping = false,
  restarting = false,
  restartTimer;
const env = {
  ...process.env,
  DMS_DEV_MODE: "1",
  DMS_UI_DIR: path.join(root, "output", "development-ui"),
  DMS_DATA_DIR:
    process.env.DMS_DATA_DIR ||
    path.join(root, "output", "development-profile"),
  DMS_PORTAL_PORT: process.env.DMS_PORTAL_PORT || "4378",
};
delete env.ELECTRON_RUN_AS_NODE;
function launch() {
  child = spawn(require("electron"), [root], {
    cwd: root,
    env,
    stdio: ["inherit", "inherit", "inherit", "ipc"],
    windowsHide: true,
  });
  child.on("message", (m) => {
    if (m?.type === "ready") {
      console.log(
        `Development desktop ready. Portal: http://localhost:${m.port}/`,
      );
      process.send?.({ type: "ready", port: m.port });
    }
  });
  child.on("error", (error) => {
    console.error(error.message);
    stop();
  });
  child.on("exit", () => {
    child = null;
    if (restarting && !stopping) {
      restarting = false;
      launch();
    } else stop();
  });
}
async function stop() {
  if (stopping) return;
  stopping = true;
  clearTimeout(restartTimer);
  backend?.close();
  await watcher?.close();
  if (child?.connected) child.send({ type: "quit" });
  else if (child) child.kill();
  const timer = setTimeout(() => {
    child?.kill();
    process.exit(0);
  }, 2000);
  timer.unref();
}
process.on("SIGINT", stop);
process.on("SIGTERM", stop);
process.on("message", (m) => {
  if (m?.type === "stop") stop();
});
(async () => {
  console.log(
    `Development data: ${env.DMS_DATA_DIR}\nProduction records are kept separate.`,
  );
  const { build } = await import("vite");
  watcher = await build({
    root,
    build: { watch: {}, emptyOutDir: false, outDir: env.DMS_UI_DIR },
  });
  watcher.on("event", (event) => {
    if (event.code === "ERROR") console.error(event.error);
    if (event.code === "END" && !stopping) {
      if (!child) launch();
      else if (child.connected) child.send({ type: "reload" });
    }
  });
  backend = fs.watch(path.join(root, "electron"), { recursive: true }, () => {
    clearTimeout(restartTimer);
    restartTimer = setTimeout(() => {
      if (child?.connected && !restarting) {
        restarting = true;
        child.send({ type: "quit" });
      }
    }, 300);
  });
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
  stop();
});
