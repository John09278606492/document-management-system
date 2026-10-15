// Realistic BISU form fixtures for document-intelligence tests: Word, Excel
// and PDF files carrying official footers ("F-AQA-INS-006 | Rev. 2 |
// 07/01/24 | Page 1 of 1"), an obsolete revision, a footer with the wrong
// cluster (as printed on the real HTE Feedback Form), and scanned copies.
//   const { main } = require("./make-form-fixtures.cjs"); await main(dir)
const fs = require("node:fs");
const path = require("node:path");
const JSZip = require("jszip");
const { PDFDocument, StandardFonts } = require("pdf-lib");

const W = "http://schemas.openxmlformats.org/wordprocessingml/2006/main";
const R = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";
const para = (t) => `<w:p><w:r><w:t xml:space="preserve">${t}</w:t></w:r></w:p>`;

async function docx(file, { header, body, footer }) {
  const zip = new JSZip();
  zip.file("[Content_Types].xml", `<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/><Override PartName="/word/header1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/><Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/></Types>`);
  zip.file("_rels/.rels", `<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${R}/officeDocument" Target="word/document.xml"/></Relationships>`);
  zip.file("word/_rels/document.xml.rels", `<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${R}/header" Target="header1.xml"/><Relationship Id="rId2" Type="${R}/footer" Target="footer1.xml"/></Relationships>`);
  zip.file("word/header1.xml", `<?xml version="1.0" encoding="UTF-8"?><w:hdr xmlns:w="${W}">${header.map(para).join("")}</w:hdr>`);
  zip.file("word/footer1.xml", `<?xml version="1.0" encoding="UTF-8"?><w:ftr xmlns:w="${W}">${para(footer)}</w:ftr>`);
  zip.file("word/document.xml", `<?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="${W}" xmlns:r="${R}"><w:body>${body.map(para).join("")}<w:sectPr><w:headerReference w:type="default" r:id="rId1"/><w:footerReference w:type="default" r:id="rId2"/></w:sectPr></w:body></w:document>`);
  fs.writeFileSync(file, await zip.generateAsync({ type: "nodebuffer" }));
}

async function xlsx(file, footer) {
  const zip = new JSZip();
  zip.file("[Content_Types].xml", `<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/sharedStrings.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sharedStrings+xml"/></Types>`);
  zip.file("_rels/.rels", `<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${R}/officeDocument" Target="xl/workbook.xml"/></Relationships>`);
  zip.file("xl/workbook.xml", `<?xml version="1.0" encoding="UTF-8"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="${R}"><sheets><sheet name="Count" sheetId="1" r:id="rId1"/></sheets></workbook>`);
  zip.file("xl/_rels/workbook.xml.rels", `<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="${R}/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="${R}/sharedStrings" Target="sharedStrings.xml"/></Relationships>`);
  zip.file("xl/sharedStrings.xml", `<?xml version="1.0" encoding="UTF-8"?><sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><si><t>DAILY CASH COUNT</t></si><si><t>Office of the Finance Management</t></si></sst>`);
  zip.file("xl/worksheets/sheet1.xml", `<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData><row r="1"><c r="A1" t="s"><v>0</v></c></row><row r="2"><c r="A2" t="s"><v>1</v></c></row></sheetData><headerFooter><oddFooter>&amp;L${footer}&amp;RPage &amp;P of &amp;N</oddFooter></headerFooter></worksheet>`);
  fs.writeFileSync(file, await zip.generateAsync({ type: "nodebuffer" }));
}

async function pdf(file, lines, footer) {
  const doc = await PDFDocument.create();
  const font = await doc.embedFont(StandardFonts.Helvetica);
  const page = doc.addPage([595, 842]);
  lines.forEach((t, i) => page.drawText(t, { x: 60, y: 780 - i * 22, size: 12, font }));
  page.drawText(footer, { x: 60, y: 40, size: 9, font });
  fs.writeFileSync(file, await doc.save());
}

async function scannedPdf(file, jpegPath) {
  const doc = await PDFDocument.create();
  const img = await doc.embedJpg(fs.readFileSync(jpegPath));
  const page = doc.addPage([595, 842]);
  page.drawImage(img, { x: 0, y: 0, width: 595, height: 842 });
  fs.writeFileSync(file, await doc.save());
}

const HEADER = ["Republic of the Philippines", "BOHOL ISLAND STATE UNIVERSITY", "Office of the ___________________________"];
async function main(dir) {
  fs.mkdirSync(dir, { recursive: true });
  const at = (n) => path.join(dir, n);
  await docx(at("Faculty Load.docx"), {
    header: HEADER,
    body: ["FACULTY LOAD", "College of Computing and Information Sciences", "Information Technology Department", "First Semester, A.Y. 2026 - 2027"],
    footer: "F-AQA-INS-006  |  Rev. 2  |  07/01/24  |  Page 1 of 1",
  });
  await docx(at("Faculty Load old.docx"), {
    header: HEADER,
    body: ["FACULTY LOAD", "College of Computing and Information Sciences"],
    footer: "F-AQA-INS-006  |  Rev. 1  |  09/18/23  |  Page 1 of 1",
  });
  await docx(at("HTE Feedback.docx"), {
    header: HEADER,
    body: ["HTE FEEDBACK FORM", "Host Training Establishment: Bohol Tech Solutions"],
    footer: "F-ADF-INS-016  |  Rev. 2  |  07/01/24  |  Page 1 of 1",
  });
  await docx(at("Plain letter.docx"), {
    header: ["Republic of the Philippines"],
    body: ["Dear Sir/Madam,", "Please accept this request for a leave of absence."],
    footer: "Page 1",
  });
  await xlsx(at("Daily Cash Count.xlsx"), "F-ADF-FIN-004 | Rev. 2 | 07/01/24");
  // An outdated revision, a BISU form not in the official list yet, and a
  // newer revision than the list (for the dynamic official list).
  await docx(at("Submission log.docx"), {
    header: HEADER,
    body: ["FACULTY SUBMISSION MONITORING LOG", "Name: ________________"],
    footer: "F-AQA-INS-007  |  Rev. 1  |  07/01/23  |  Page 1 of 1",
  });
  await docx(at("Clearance request.docx"), {
    header: HEADER,
    body: ["STUDENT CLEARANCE REQUEST", "Student name: ________________", "Course and year: ____________"],
    footer: "F-AQA-QAS-123  |  Rev. 0  |  10/01/26  |  Page 1 of 1",
  });
  await docx(at("Faculty Reports Log.docx"), {
    header: HEADER,
    body: ["FACULTY REPORTS LOG", "Faculty: ________________"],
    footer: "F-AQA-INS-038  |  Rev. 3  |  09/01/26  |  Page 1 of 1",
  });
  await pdf(at("Travel Order.pdf"), ["BOHOL ISLAND STATE UNIVERSITY", "Office of the Human Resource Management", "TRAVEL ORDER", "Destination: Tagbilaran City"], "F-ADF-ADM-003 | Rev. 2 | 07/01/24 | Page 1 of 1");
  const jpeg = path.join(__dirname, "scan-request-slip.jpg");
  fs.copyFileSync(jpeg, at("Request slip photo.jpg"));
  await scannedPdf(at("Request slip scan.pdf"), jpeg);
}
module.exports = { main, docx };
if (require.main === module) main(process.argv[2] || ".");
