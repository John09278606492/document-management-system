// Verifies that every file type the app accepts actually renders in the
// preview dialog — in the desktop window and in an office-portal browser.
// Each check looks at rendered content (PDF pixels, sheet cells, slide
// text, Word pages, decoded images), not just that a container exists.
//
// Extra real-world PDFs can be checked too, without adding them to the
// repo: DMS_PREVIEW_EXTRA="C:\path\a.pdf;C:\path\b.pdf" npm run check:previews
const { _electron: electron, chromium } = require("playwright");
const fs = require("node:fs"),
  os = require("node:os"),
  path = require("node:path"),
  assert = require("node:assert/strict");
const { Store } = require("../electron/store.cjs");
const {
  main: makeOfficeFixtures,
} = require("../tests/fixtures/make-office-fixtures.cjs");
const appPath = path.resolve(__dirname, ".."),
  root = fs.mkdtempSync(path.join(os.tmpdir(), "bisu-preview-"));
const output = path.join(appPath, "output/playwright");
fs.mkdirSync(output, { recursive: true });
const password = "Preview-check-2026";

// Minimal one-page PDF with a complete xref table.
function writePdf(file) {
  const text =
    "BT /F1 24 Tf 60 730 Td (BISU document preview) Tj 0 -45 Td /F1 12 Tf (Verified local PDF rendering.) Tj ET";
  const objs = [
    "<< /Type /Catalog /Pages 2 0 R >>",
    "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
    "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Resources << /Font << /F1 4 0 R >> >> /Contents 5 0 R >>",
    "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    `<< /Length ${Buffer.byteLength(text)} >>\nstream\n${text}\nendstream`,
  ];
  let pdf = "%PDF-1.4\n";
  const offsets = [];
  objs.forEach((o, i) => {
    offsets.push(Buffer.byteLength(pdf));
    pdf += `${i + 1} 0 obj\n${o}\nendobj\n`;
  });
  const xref = Buffer.byteLength(pdf);
  pdf += `xref\n0 6\n0000000000 65535 f \n${offsets
    .map((n) => `${String(n).padStart(10, "0")} 00000 n `)
    .join(
      "\n",
    )}\ntrailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n${xref}\n%%EOF\n`;
  fs.writeFileSync(file, pdf);
}

const files = path.join(root, "files");
fs.mkdirSync(files);
const fixture = (name) => path.join(files, name);

(async () => {
  writePdf(fixture("Preview check.pdf"));
  await makeOfficeFixtures(files);
  fs.copyFileSync(
    path.join(appPath, "tests/fixtures/preview.docx"),
    fixture("Memo.docx"),
  );
  fs.writeFileSync(
    fixture("Notes.txt"),
    "Plain text preview works.\nSecond line.",
  );
  fs.writeFileSync(
    fixture("Inventory.csv"),
    'Item,Quantity,Remarks\r\nBond paper,25,"Long, white"\r\nToner,3,"He said ""urgent"""\r\n',
  );
  fs.copyFileSync(
    path.join(appPath, "public/app-icon.png"),
    fixture("Seal.png"),
  );
  fs.copyFileSync(
    path.join(appPath, "public/bisu-logo.webp"),
    fixture("Logo.webp"),
  );

  const cases = [
    ["Preview check.pdf", "pdf"],
    ["Memo.docx", "word"],
    ["Faculty load.xlsx", "sheet"],
    ["Awareness week.pptx", "slides"],
    ["Notes.txt", "text"],
    ["Inventory.csv", "csv"],
    ["Seal.png", "image"],
    ["Logo.webp", "image"],
  ];
  for (const extra of (process.env.DMS_PREVIEW_EXTRA || "")
    .split(";")
    .filter(Boolean)) {
    const name = `Extra ${path.basename(extra)}`;
    fs.copyFileSync(extra, fixture(name));
    const ext = path.extname(extra).toLowerCase();
    cases.push([
      name,
      {
        ".pdf": "pdf",
        ".docx": "word",
        ".png": "image",
        ".jpg": "image",
        ".jpeg": "image",
      }[ext] || "any",
    ]);
  }

  const store = new Store(path.join(root, "profile", "workspace"));
  store.setup({
    name: "Preview checker",
    email: "preview@example.test",
    password,
  });
  for (const [name] of cases)
    store.createDocument(
      { title: name.replace(/\.[^.]+$/, ""), office_id: "DCO" },
      fixture(name),
    );
  store.saveTemplate(
    {
      name: "Load template",
      office_id: "DCO",
      form_code: "DCO-LOAD",
      retention_years: 5,
    },
    fixture("Faculty load.xlsx"),
  );
  store.close();

  const env = {
    ...process.env,
    DMS_DATA_DIR: path.join(root, "profile"),
    DMS_PORTAL_PORT: "0",
  };
  delete env.ELECTRON_RUN_AS_NODE;
  const app = await electron.launch({
    args: [appPath],
    env,
    executablePath: process.env.DMS_ELECTRON_PATH || undefined,
  });
  let browser;
  const errors = [];
  try {
    const desktop = await app.firstWindow();
    await check(desktop, "desktop", cases, errors);
    // Template previews use the same viewer.
    await desktop
      .getByRole("navigation")
      .getByRole("button", { name: "Form templates" })
      .click();
    await desktop.getByRole("button", { name: /^Preview / }).first().click();
    await desktop
      .getByRole("dialog")
      .getByRole("cell", { name: "Maria Santos" })
      .waitFor();
    await desktop.getByRole("button", { name: "Close", exact: true }).click();
    console.log("desktop: template preview ok");

    let status;
    for (let i = 0; i < 40 && !status?.value?.running; i++) {
      status = await desktop.evaluate(() => window.dms.serverStatus());
      await new Promise((r) => setTimeout(r, 250));
    }
    browser = await chromium.launch({ channel: "msedge", headless: true });
    const portal = await browser.newPage({
      viewport: { width: 1280, height: 900 },
    });
    await portal.goto(`http://127.0.0.1:${status.value.port}`);
    await check(portal, "portal", cases, errors);
    const phone = await browser.newPage({
      viewport: { width: 390, height: 844 },
      isMobile: true,
    });
    await phone.goto(`http://127.0.0.1:${status.value.port}`);
    await check(
      phone,
      "phone",
      cases,
      errors,
    );
    assert.deepEqual(errors, [], "page errors during previews");
    console.log(
      "PASS: every accepted file type previews in the desktop app, the office portal, and on a phone.",
    );
  } finally {
    await browser?.close();
    await app.close();
  }
})().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});

async function check(page, label, cases, errors) {
  page.setDefaultTimeout(20000);
  page.on("pageerror", (e) => errors.push(`${label}: ${e.message}`));
  page.on("console", (m) => {
    if (m.type() === "error" && /preview|PDF|Content Security/i.test(m.text()))
      errors.push(`${label}: ${m.text()}`);
  });
  await page
    .getByLabel("Email address", { exact: true })
    .fill("preview@example.test");
  await page.getByLabel("Password", { exact: true }).fill(password);
  await page.getByRole("button", { name: "Sign in", exact: true }).click();
  await page.getByRole("heading", { name: "Workspace overview" }).waitFor();
  await page
    .getByRole("navigation")
    .getByRole("button", { name: /All documents/ })
    .click();
  for (const [name, kind] of cases) {
    const title = name.replace(/\.[^.]+$/, "");
    await page
      .getByRole("button", { name: `View ${title}`, exact: true })
      .click();
    await page
      .getByRole("button", { name: "Preview document", exact: true })
      .click();
    const dialog = page.getByRole("dialog");
    await dialog.waitFor();
    if (kind === "pdf") {
      // Continuous scroll viewer: page indicator, jump, scroll, find.
      const indicator = dialog.getByText(/^Page \d+ of \d+$/);
      await indicator.waitFor({ timeout: 60000 });
      const pages = Number(
        (await indicator.textContent()).match(/of (\d+)/)[1],
      );
      const inked = (n) =>
        page.waitForFunction(
          (n) => {
            const c = document.querySelector(
              `canvas[aria-label="PDF page ${n}"]`,
            );
            if (!c || !c.width) return false;
            const d = c
              .getContext("2d")
              .getImageData(0, 0, c.width, c.height).data;
            let ink = 0;
            for (let i = 0; i < d.length; i += 64)
              if (d[i] < 235 || d[i + 1] < 235 || d[i + 2] < 235) ink++;
            return ink > 20;
          },
          n,
          { timeout: 60000 },
        );
      await inked(1);
      assert.equal(
        await dialog.locator("canvas[aria-label^='PDF page']").count(),
        pages,
        `${label} ${name}: every page should be in the scroll column`,
      );
      if (pages > 1) {
        await dialog.getByLabel("Go to page").fill(String(pages));
        await dialog.getByLabel("Go to page").press("Enter");
        await dialog.getByText(`Page ${pages} of ${pages}`).waitFor();
        await inked(pages);
        await dialog
          .getByLabel("PDF pages")
          .evaluate((el) => el.scrollTo({ top: 0 }));
        await dialog.getByText(`Page 1 of ${pages}`).waitFor();
        await dialog
          .getByLabel("PDF pages")
          .evaluate((el) => el.scrollTo({ top: el.scrollHeight / 2 }));
        await page.waitForFunction((n) => {
          const t = [...document.querySelectorAll(".pdf-pager span")]
            .map((e) => e.textContent)
            .join("");
          const m = t.match(/Page (\d+) of/);
          return m && Number(m[1]) > 1 && t.includes(`of ${n}`);
        }, pages);
      }
      if (name === "Preview check.pdf") {
        await dialog.getByRole("button", { name: "Find" }).click();
        await dialog.getByLabel("Find in document").fill("local PDF");
        await dialog
          .getByRole("status")
          .filter({ hasText: "1 of 1 page" })
          .waitFor();
        await dialog.locator(".textLayer .highlight").first().waitFor();
        await dialog.getByLabel("Find in document").press("Escape");
        assert.equal(
          await page.getByRole("dialog").count(),
          1,
          "Escape in find must not close the preview",
        );
      }
    } else if (kind === "word") {
      const frame = dialog.frameLocator(
        'iframe[title="Word document preview"]',
      );
      await frame.locator("section.docx").first().waitFor();
    } else if (kind === "sheet") {
      await dialog
        .getByRole("cell", { name: "CCIS Faculty Teaching Load" })
        .waitFor();
      await dialog.getByRole("cell", { name: "Maria Santos" }).waitFor();
      await dialog.getByRole("cell", { name: "39.5" }).waitFor();
      await dialog.getByRole("cell", { name: /2026/ }).first().waitFor();
      await dialog.getByRole("tab", { name: "Budget" }).click();
      await dialog.getByRole("cell", { name: "12,500.00" }).waitFor();
    } else if (kind === "slides") {
      await dialog.getByText("Mental Health Awareness Week").waitFor();
      await dialog.getByText("Counseling booths open all week").waitFor();
      await dialog.getByRole("cell", { name: "Wellness walk" }).waitFor();
      await dialog.getByText("Slide 2 of 2").waitFor();
      assert.ok(
        await dialog
          .locator("img.slide-image")
          .first()
          .evaluate((i) => i.complete && i.naturalWidth > 0),
        `${label}: slide image not decoded`,
      );
    } else if (kind === "text") {
      await dialog
        .getByText("Plain text preview works.", { exact: false })
        .waitFor();
    } else if (kind === "csv") {
      await dialog.getByRole("cell", { name: "Long, white" }).waitFor();
      await dialog.getByRole("cell", { name: 'He said "urgent"' }).waitFor();
    } else if (kind === "image") {
      const img = dialog.getByRole("img", { name, exact: true });
      await img.waitFor();
      await page.waitForFunction(
        (n) =>
          [...document.querySelectorAll("img")].some(
            (i) => i.alt === n && i.complete && i.naturalWidth > 0,
          ),
        name,
      );
    }
    assert.equal(
      await dialog.getByRole("alert").count(),
      0,
      `${label} ${name}: preview shows an error`,
    );
    await page.screenshot({
      path: path.join(
        output,
        `preview-${label}-${name.replace(/[^a-z0-9]+/gi, "-").toLowerCase()}.png`,
      ),
    });
    await page.getByRole("button", { name: "Close", exact: true }).click();
    await dialog.waitFor({ state: "hidden" });
    await page.getByRole("button", { name: "Close document details" }).click();
    console.log(`${label}: ${name} ok`);
  }
}
