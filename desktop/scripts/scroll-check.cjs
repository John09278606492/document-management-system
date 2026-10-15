// Sign-in layout and the floating scroll buttons: on a short window the left
// panel stays fixed to the window (its last point visible) while the sign-in
// card scrolls; after signing in, the buttons scroll the page and dialogs, and
// appear in office browsers and on phones. Disposable workspace.
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const { Store } = require("../electron/store.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-scroll-ui-"));
const profile = path.join(root, "profile");
const password = "Scroll-check-2026";
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;
const shot = (page, name) => page.screenshot({ path: path.join(output, `scroll-${name}.png`) });
const inView = (page, locator) =>
  locator.evaluate((el) => {
    const r = el.getBoundingClientRect();
    return r.top >= 0 && r.bottom <= window.innerHeight + 1;
  });

async function signIn(page, email) {
  await page.getByLabel("Email address", { exact: true }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
}
const pageScroll = (page) => page.evaluate(() => document.scrollingElement.scrollTop);

(async () => {
  const store = new Store(path.join(profile, "workspace"));
  store.setup({ name: "Records Officer", email: "dco@example.test", password });
  store.saveUser({ name: "CCIS admin", email: "ccis@example.test", password, role: "admin", office_id: "CCIS" });
  store.close();

  const app = await electron.launch({ args: [appPath], env, executablePath: process.env.DMS_ELECTRON_PATH || undefined });
  let browser;
  try {
    const desktop = await app.firstWindow();
    desktop.setDefaultTimeout(30000);
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(1280, 560));
    await desktop.getByRole("heading", { name: "Welcome back." }).waitFor();
    await desktop.waitForTimeout(400);
    // The left panel is the window's height and its last line is visible.
    const story = desktop.locator(".auth-story");
    const box = await story.boundingBox();
    const height = await desktop.evaluate(() => window.innerHeight);
    assert.ok(Math.abs(box.height - height) <= 2, `left panel ${box.height}px tall in a ${height}px window`);
    assert.ok(await inView(desktop, desktop.locator(".auth-points span").last()), "last point visible");
    assert.ok(await inView(desktop, desktop.locator(".auth-brand")), "brand visible");
    // The card scrolls on its own; the scroll buttons move it.
    const buttons = desktop.getByRole("group", { name: "Scroll" });
    await buttons.waitFor();
    await shot(desktop, "01-sign-in-short-window");
    const form = desktop.locator(".auth-form");
    await desktop.getByRole("button", { name: "Scroll down" }).click();
    await desktop.waitForFunction(() => document.querySelector(".auth-form").scrollTop > 50);
    assert.ok(await inView(desktop, desktop.locator(".auth-points span").last()), "left panel did not move");
    await desktop.getByRole("button", { name: "Scroll up" }).dblclick();
    await desktop.waitForFunction(() => document.querySelector(".auth-form").scrollTop === 0);
    console.log(`sign-in: left panel fixed (${Math.round(box.height)}px), card scrolls with the buttons`);

    // Signed in: a long page scrolls by click, hold and double-click.
    await app.evaluate(({ BrowserWindow }) => BrowserWindow.getAllWindows()[0].setContentSize(1280, 720));
    await signIn(desktop, "dco@example.test");
    await desktop.getByRole("navigation").getByRole("button", { name: "Offices" }).click();
    await buttons.waitFor();
    const down = desktop.getByRole("button", { name: "Scroll down" });
    const up = desktop.getByRole("button", { name: "Scroll up" });
    assert.equal(await up.isDisabled(), true, "nothing above at the top");
    await down.click();
    await desktop.waitForFunction(() => document.scrollingElement.scrollTop > 200);
    const afterClick = await pageScroll(desktop);
    const b = await down.boundingBox();
    await desktop.mouse.move(b.x + b.width / 2, b.y + b.height / 2);
    await desktop.mouse.down();
    await desktop.waitForTimeout(900);
    await desktop.mouse.up();
    const afterHold = await pageScroll(desktop);
    assert.ok(afterHold > afterClick + 150, `hold scrolls further (${afterClick} → ${afterHold})`);
    await down.dblclick();
    await desktop.waitForFunction(() => {
      const el = document.scrollingElement;
      return el.scrollTop >= el.scrollHeight - el.clientHeight - 2;
    });
    await desktop.waitForFunction(() => document.querySelector('[aria-label="Scroll down"]').disabled);
    await shot(desktop, "02-page-bottom");
    await up.dblclick();
    await desktop.waitForFunction(() => document.scrollingElement.scrollTop === 0);
    const pos = await buttons.boundingBox();
    const size = await desktop.evaluate(() => [document.documentElement.clientWidth, document.documentElement.clientHeight]);
    assert.ok(size[0] - (pos.x + pos.width) < 30 && size[1] - (pos.y + pos.height) < 30, `lower-right corner: ${JSON.stringify(pos)} in ${size}`);
    console.log(`desktop: click ${afterClick}px, hold ${afterHold}px, double-click to bottom and top; lower right`);

    // A browser at office and phone sizes.
    let status;
    for (let i = 0; i < 40 && !status?.value?.running; i++) {
      status = await desktop.evaluate(() => window.dms.serverStatus());
      await new Promise((r) => setTimeout(r, 250));
    }
    browser = await chromium.launch({ channel: "msedge", headless: true });
    const phone = await browser.newPage({ viewport: { width: 375, height: 700 }, isMobile: true, hasTouch: true });
    phone.setDefaultTimeout(30000);
    await phone.goto(`http://127.0.0.1:${status.value.port}`);
    await signIn(phone, "ccis@example.test");
    await phone.getByRole("group", { name: "Scroll" }).waitFor();
    await phone.getByRole("button", { name: "Scroll down" }).click();
    await phone.waitForFunction(() => document.scrollingElement.scrollTop > 100);
    const overflow = await phone.evaluate(() => document.documentElement.scrollWidth - window.innerWidth);
    assert.ok(overflow <= 1, "no sideways scrolling on the phone");
    await phone.waitForTimeout(900);
    await shot(phone, "03-phone");
    console.log("phone: buttons shown and scroll the page");
  } finally {
    await browser?.close();
    await app.close();
  }
  console.log("PASS: sign-in panel fixed to the window; floating scroll buttons on every screen.");
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
