const { chromium } = require("playwright");
const { Store } = require("../electron/store.cjs");
const { Portal } = require("../electron/portal.cjs");
const { PDFDocument } = require("pdf-lib");
const fs = require("node:fs"),
  path = require("node:path"),
  os = require("node:os"),
  assert = require("node:assert/strict");
(async () => {
  const root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-scan-review-")),
    output = path.resolve(__dirname, "../output/playwright");
  fs.mkdirSync(output, { recursive: true });
  const store = new Store(path.join(root, "workspace"));
  const password = "Staff-scan-2026";
  store.setup({ name: "DCO", email: "dco@example.test", password });
  store.saveUser({
    name: "CCIS staff",
    email: "staff@example.test",
    password,
    role: "staff",
    office_id: "CCIS",
  });
  const portal = new Portal(() => store, path.resolve(__dirname, "../dist"), {
    host: "127.0.0.1",
    port: 0,
  });
  await portal.start();
  let browser;
  const errors = [];
  try {
    browser = await chromium.launch({ channel: "msedge", headless: true });
    const context = await browser.newContext({
      viewport: { width: 390, height: 844 },
      isMobile: true,
      hasTouch: true,
    });
    const page = await context.newPage();
    page.setDefaultTimeout(20000);
    page.on("pageerror", (e) => errors.push(e.message));
    await page.goto(`http://127.0.0.1:${portal.port}`);
    await page
      .getByLabel("Email address", { exact: true })
      .fill("staff@example.test");
    await page.getByLabel("Password", { exact: true }).fill(password);
    await page.getByRole("button", { name: "Sign in", exact: true }).click();
    await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
    assert.equal(
      await page
        .getByRole("button", { name: "User management", exact: true })
        .count(),
      0,
    );
    const photos = [];
    for (const [name, color] of [
      ["red", "#ff0000"],
      ["blue", "#0000ff"],
      ["green", "#00ff00"],
    ]) {
      const data = await page.evaluate(
        ({ name, color }) => {
          const c = document.createElement("canvas");
          c.width = 800;
          c.height = 1100;
          const x = c.getContext("2d");
          x.fillStyle = color;
          x.fillRect(0, 0, 800, 1100);
          x.fillStyle = "white";
          x.font = "48px Arial";
          x.fillText(`Scan ${name} page`, 80, 160);
          return c.toDataURL("image/png").split(",")[1];
        },
        { name, color },
      );
      photos.push({
        name: name + ".png",
        mimeType: "image/png",
        buffer: Buffer.from(data, "base64"),
      });
    }
    await page
      .getByRole("button", { name: "File document", exact: true })
      .click();
    await page.getByRole("button", { name: "Scan pages with phone" }).click();
    assert.equal(
      await page.getByLabel("Capture a document page").getAttribute("capture"),
      "environment",
    );
    await page.getByLabel("Choose document photos").setInputFiles({
      name: "bad.png",
      mimeType: "image/png",
      buffer: Buffer.from("invalid photo"),
    });
    await page
      .getByRole("alert")
      .filter({ hasText: "could not be opened" })
      .waitFor();
    await page.getByLabel("Choose document photos").setInputFiles(photos);
    await page
      .getByRole("button", { name: "Review page 3", exact: true })
      .click();
    await page
      .getByRole("button", { name: "Remove page", exact: true })
      .click();
    assert.equal(
      await page.getByRole("button", { name: /Review page/ }).count(),
      2,
    );
    await page
      .getByRole("button", { name: "Review page 2", exact: true })
      .click();
    await page
      .getByRole("button", { name: "Move earlier", exact: true })
      .click();
    await page.getByRole("button", { name: "Rotate", exact: true }).click();
    await page.getByText("Trim page edges", { exact: true }).click();
    await page.getByLabel("Trim top").fill("10");
    await page.getByLabel("PDF file name").fill("Staff mobile scan");
    await page.screenshot({
      path: path.join(output, "23-mobile-scan-review.png"),
    });
    await page.route(
      "**/api/upload",
      (r) =>
        r.fulfill({
          status: 503,
          contentType: "application/json",
          body: JSON.stringify({
            ok: false,
            error: "Test upload interrupted. Retry.",
          }),
        }),
      { times: 1 },
    );
    await page
      .getByRole("button", { name: "Use this PDF", exact: true })
      .click();
    await page
      .getByRole("alert")
      .filter({ hasText: "Test upload interrupted" })
      .waitFor();
    assert.equal(
      await page.getByRole("button", { name: /Review page/ }).count(),
      2,
    );
    await page
      .getByRole("button", { name: "Use this PDF", exact: true })
      .click();
    await page.getByRole("button", { name: /Staff mobile scan.pdf/ }).waitFor();
    await page
      .getByRole("dialog")
      .getByRole("button", { name: "File document", exact: true })
      .click();
    await page.getByRole("dialog").waitFor({ state: "hidden" });
    const document = store.one(
      "SELECT * FROM documents WHERE title='Staff mobile scan'",
    );
    assert.equal(document.office_id, "CCIS");
    assert.equal(document.status, "pending");
    const file = store.fileFor(document.id);
    const pdf = await PDFDocument.load(fs.readFileSync(file.path));
    assert.equal(pdf.getPageCount(), 2);
    assert.ok(pdf.getPages()[0].getWidth() > pdf.getPages()[0].getHeight());
    assert.ok(pdf.getPages()[1].getWidth() < pdf.getPages()[1].getHeight());
    fs.copyFileSync(file.path, path.join(output, "staff-mobile-scan.pdf"));
    await page
      .getByRole("button", { name: /Staff mobile scan/ })
      .first()
      .click();
    await page
      .getByRole("button", { name: "Preview document", exact: true })
      .click();
    await page.getByText("Page 1 of 2", { exact: true }).waitFor();
    // Continuous-scroll viewer: wait for each page's real pixels.
    const centerPixel = (n) =>
      page
        .waitForFunction(
          (n) => {
            const c = document.querySelector(
              `canvas[aria-label="PDF page ${n}"]`,
            );
            if (!c?.width) return null;
            const d = c
              .getContext("2d")
              .getImageData(c.width / 2, c.height / 2, 1, 1).data;
            return d[0] + d[1] + d[2] < 700 ? Array.from(d) : null;
          },
          n,
          { timeout: 30000 },
        )
        .then((h) => h.jsonValue());
    const pixel = await centerPixel(1);
    assert.ok(
      pixel[2] > 200 && pixel[0] < 40,
      `First page must be blue: ${pixel}`,
    );
    await page.screenshot({
      path: path.join(output, "24-mobile-scan-pdf.png"),
    });
    await page.getByLabel("Go to page").fill("2");
    await page.getByLabel("Go to page").press("Enter");
    await page.getByText("Page 2 of 2", { exact: true }).waitFor();
    const red = await centerPixel(2);
    assert.ok(red[0] > 200 && red[2] < 40, `Second page must be red: ${red}`);
    assert.equal(
      await page.evaluate(
        () => document.documentElement.scrollWidth > innerWidth,
      ),
      false,
    );
    assert.deepEqual(errors, []);
    fs.writeFileSync(
      path.join(output, "scan-smoke-result.json"),
      JSON.stringify(
        {
          passed: true,
          pageCount: 2,
          orderedColors: ["blue", "red"],
          rotation: true,
          crop: true,
          retryPreservesPages: true,
          staffOffice: "CCIS",
          errors,
        },
        null,
        2,
      ),
    );
    console.log(
      "PASS: staff mobile capture input, invalid photos, reorder/remove/crop/rotate, failed upload retry, two-page PDF filing, rendered page order and mobile fit.",
    );
  } catch (e) {
    if (browser) {
      const p = browser.contexts()[0]?.pages()[0];
      if (p) {
        await p.screenshot({ path: path.join(output, "scan-failure.png") });
        console.error((await p.locator("body").innerText()).slice(-3500));
      }
    }
    throw e;
  } finally {
    if (browser) await browser.close();
    await portal.stop();
    store.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
