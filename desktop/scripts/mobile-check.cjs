// Phone-width check of the office web portal in a disposable workspace:
// every page must fit the screen (no sideways scrolling) and the user
// must be able to sign out from the account menu. Screenshots go to
// output/playwright/mobile-*.png.
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs");
const path = require("node:path");
const os = require("node:os");
const assert = require("node:assert/strict");
const { Store } = require("../electron/store.cjs");
const appPath = path.resolve(__dirname, "..");
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-mobile-"));
const profile = path.join(root, "profile");
const password = "Mobile-check-2026";
const store = new Store(path.join(profile, "workspace"));
store.setup({ name: "Records Officer", email: "dco@example.test", password });
store.saveUser({
  name: "CCIS administrator",
  email: "ccis@example.test",
  password,
  role: "admin",
  office_id: "CCIS",
});
store.saveUser({
  name: "CCIS staff member",
  email: "staff@example.test",
  password,
  role: "staff",
  office_id: "CCIS",
});
const memo = path.join(
  root,
  "Faculty meeting minutes for the first semester.txt",
);
fs.writeFileSync(memo, "Minutes of the faculty meeting.");
store.createDocument(
  {
    title: "Faculty meeting minutes for the first semester",
    office_id: "CCIS",
  },
  memo,
);
store.createRequest({
  title: "Updated faculty workload",
  description: "Please send the updated faculty workload for review.",
  target_office_id: "CCIS",
});
store.close();
const env = { ...process.env, DMS_DATA_DIR: profile, DMS_PORTAL_PORT: "0" };
delete env.ELECTRON_RUN_AS_NODE;

async function fits(page, label) {
  const { scroll, width, layout } = await page.evaluate(() => ({
    scroll: document.documentElement.scrollWidth,
    width: document.documentElement.clientWidth,
    // A phone browser zooms the layout out when content is too wide;
    // the layout viewport then grows beyond the screen width.
    layout: window.innerWidth,
  }));
  assert.ok(
    layout <= width + 1,
    `${label}: content forces a ${layout}px layout on a ${width}px screen`,
  );
  assert.ok(
    scroll <= width + 1,
    `${label}: page is ${scroll}px wide on a ${width}px screen`,
  );
  const wideTables = await page.evaluate(
    () =>
      [...document.querySelectorAll(".table-wrap")].filter(
        (t) => t.scrollWidth > t.clientWidth + 1,
      ).length,
  );
  assert.equal(wideTables, 0, `${label}: a table scrolls sideways`);
}
async function login(page, email) {
  await page.getByLabel("Email address", { exact: true }).fill(email);
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
}
async function signOut(page) {
  await page.getByRole("button", { name: /Account menu/ }).click();
  await page.getByRole("menuitem", { name: "Sign out" }).click();
  await page
    .getByRole("dialog")
    .getByRole("button", { name: "Confirm", exact: true })
    .click();
  await page.getByRole("button", { name: "Sign in", exact: true }).waitFor();
}

(async () => {
  const app = await electron.launch({
    args: [appPath],
    env,
    executablePath: process.env.DMS_ELECTRON_PATH || undefined,
  });
  let browser;
  const errors = [];
  try {
    const desktop = await app.firstWindow();
    await desktop
      .getByRole("button", { name: "Sign in", exact: true })
      .waitFor();
    let status;
    for (let i = 0; i < 40; i++) {
      status = await desktop.evaluate(() => window.dms.serverStatus());
      if (status?.value?.running) break;
      await new Promise((r) => setTimeout(r, 250));
    }
    assert.ok(status.value.running, "portal did not start");
    const base = `http://127.0.0.1:${status.value.port}`;
    browser = await chromium.launch({ channel: "msedge", headless: true });

    for (const [width, height] of [
      [375, 812],
      [360, 740],
      [412, 915],
    ]) {
      const context = await browser.newContext({
        viewport: { width, height },
        isMobile: true,
        hasTouch: true,
      });
      const page = await context.newPage();
      page.setDefaultTimeout(15000);
      page.on("pageerror", (e) => errors.push(e.message));
      await page.goto(base);
      await fits(page, `${width}px sign-in`);
      if (width === 375)
        await page.screenshot({
          path: path.join(output, "mobile-01-sign-in.png"),
        });
      await login(page, "ccis@example.test");

      const nav = page.getByRole("navigation");
      const pages = await nav.getByRole("button").allTextContents();
      for (const [index, name] of pages.entries()) {
        await nav.getByRole("button").nth(index).click();
        await page.waitForTimeout(150);
        await fits(page, `${width}px ${name}`);
        if (width === 375)
          await page.screenshot({
            path: path.join(
              output,
              `mobile-1${index}-${name.replace(/[^a-z]+/gi, "-").toLowerCase()}.png`,
            ),
            fullPage: true,
          });
      }

      // Document details drawer and the filing dialog.
      await nav.getByRole("button", { name: /All documents/ }).click();
      await page.getByRole("button", { name: /View Faculty meeting/ }).click();
      await page
        .getByRole("complementary", { name: "Document details" })
        .waitFor();
      await fits(page, `${width}px document details`);
      if (width === 375)
        await page.screenshot({
          path: path.join(output, "mobile-20-details.png"),
        });
      await page
        .getByRole("button", { name: "Close document details" })
        .click();
      await page
        .getByRole("button", { name: "File document", exact: true })
        .first()
        .click();
      await fits(page, `${width}px file dialog`);
      if (width === 375)
        await page.screenshot({
          path: path.join(output, "mobile-21-file-dialog.png"),
        });
      await page.getByRole("button", { name: "Cancel", exact: true }).click();

      // Account menu: visible in the top bar and signs out.
      await page.getByRole("button", { name: /Account menu/ }).click();
      await page.getByRole("menuitem", { name: "Sign out" }).waitFor();
      await fits(page, `${width}px account menu`);
      if (width === 375)
        await page.screenshot({
          path: path.join(output, "mobile-22-account-menu.png"),
        });
      await page.keyboard.press("Escape");
      await signOut(page);

      // Staff accounts can sign out the same way.
      await login(page, "staff@example.test");
      await fits(page, `${width}px staff overview`);
      await signOut(page);
      await context.close();
    }
    assert.deepEqual(errors, []);
    console.log(
      "PASS: portal fits 360/375/412px phones on every page; sign-out works from the account menu.",
    );
  } finally {
    await browser?.close();
    await app.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
