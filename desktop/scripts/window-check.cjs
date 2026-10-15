// Desktop window: opens maximized; F11 toggles true fullscreen and back.
const { _electron: electron } = require("playwright");
const fs = require("node:fs"),
  path = require("node:path"),
  os = require("node:os"),
  assert = require("node:assert/strict");
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-window-"));
const env = {
  ...process.env,
  DMS_DATA_DIR: path.join(root, "profile"),
  DMS_PORTAL_PORT: "0",
};
delete env.ELECTRON_RUN_AS_NODE;
(async () => {
  const app = await electron.launch({
    args: [path.resolve(__dirname, "..")],
    env,
    executablePath: process.env.DMS_ELECTRON_PATH || undefined,
  });
  try {
    const page = await app.firstWindow();
    await page.getByRole("button", { name: "Create workspace" }).waitFor();
    const state = () =>
      app.evaluate(({ BrowserWindow }) => {
        const w = BrowserWindow.getAllWindows()[0];
        return { max: w.isMaximized(), full: w.isFullScreen() };
      });
    const f11 = () =>
      app.evaluate(({ BrowserWindow }) => {
        const w = BrowserWindow.getAllWindows()[0];
        w.webContents.sendInputEvent({ type: "keyDown", keyCode: "F11" });
        w.webContents.sendInputEvent({ type: "keyUp", keyCode: "F11" });
      });
    await page.waitForTimeout(800);
    const s1 = await state();
    console.log("on open", JSON.stringify(s1));
    assert.ok(s1.max);
    await f11();
    await page.waitForTimeout(1500);
    const s2 = await state();
    console.log("after F11", JSON.stringify(s2));
    assert.ok(s2.full);
    await f11();
    await page.waitForTimeout(1500);
    const s3 = await state();
    console.log("after F11 again", JSON.stringify(s3));
    assert.ok(!s3.full);
    console.log("PASS");
  } finally {
    await app.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
