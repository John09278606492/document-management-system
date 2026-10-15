# Desktop verification — October 4, 2026

## Main server and office portal — October 5, 2026

The desktop now hosts a LAN browser portal on port 4377 by default. The sidebar and login/setup screen show the portal address; the dedicated server page includes status, session count, copy/open actions, port settings, start/stop, and a scoped Windows Firewall helper.

- `npm run check`: **13 database/API tests passed** and the renderer built successfully. Added tests cover independent office and desktop identities, cross-office access restrictions, session-bound upload tokens, concurrent control numbers, receipt tracking, disabled accounts, session revocation, cross-origin rejection, Host validation, and desktop-only operations.
- `npm run smoke`: existing desktop workflows and full backup/restore passed after adding the server.
- `npm run check:portal`: actual Electron main server plus two independent Edge browser contexts passed login, browser upload, text preview, office routing, receipt tracking, shared SQLite visibility, CSV download, 390px layout, and stop/restart session revocation. No renderer JavaScript errors.
- Portal screenshots: `output/playwright/10-main-server-portal.png`, `12-office-browser.png`, and `13-office-mobile.png`. Machine-readable result: `portal-smoke-result.json` in the same folder.
- Browser tests used independent sessions on the server PC. A physical second office device was not available for verification. Windows Firewall/router device-isolation settings can affect access from other computers.
- Live launch verified the server listening on `0.0.0.0:4377`, with HTTP 200 through the current Wi-Fi address `http://172.20.10.2:4377/`. The administrator-approved Windows Firewall rule `BISU-DMS-Office-Portal-4377` is enabled, restricted to the app executable, TCP 4377, and `LocalSubnet`. The LAN address may change with the network.

No installer was generated. The original October 4 checks below describe the earlier desktop baseline.

Verified on Windows with Electron **44.5.1**, using disposable profiles separate from the normal workspace. The downloaded Electron runtime matched its published package SHA-256 checksum.

- `npm run check`: **8 database tests passed**; production renderer build passed.
- `npm run smoke`: actual Electron startup, first-run setup, filing with a native file selection, text preview, approval, preserved revisions, all navigation destinations, form templates, local users, requests and fulfillment, CSV export, backup creation, and complete backup restoration passed. No renderer JavaScript errors. The 1024 × 768 window had no horizontal page overflow; the sidebar remains scrollable.
- `npm run check:previews`: PDF preview opened and was visually inspected; the image preview decoded and was visually inspected. Text preview was exercised in the smoke test.
- Renderer checks confirmed that `window.require` and `window.process` are unavailable. Backend tests exercise office scoping, read-only destination access, unauthorized actions, inactive accounts, password storage, rollback on invalid input, control-number persistence, retention dates, and independently readable SQLite backups.
- Production runtime dependency audit: no reported vulnerabilities at verification time.

Screenshots and the machine-readable smoke result are in `output/playwright/`. These screenshots show verification accounts and fixture records, not production data.

The desktop code and launcher are additions. Pre-existing Flutter modifications and the existing cloud configuration were not changed. No installer was generated. Camera/OCR and cloud-data migration remain outside this desktop version; see `README.md` for the full scope.

## Office registration verification (October 5, 2026)
- 14 automated store/HTTP tests pass, including pending and rejected login denial, duplicate email validation, office validation, prevention of self-assigned privileges and office-admin approval, approval audit, and office-scoped access after approval.
- Electron and Edge integration passes: submit registration, see pending confirmation, deny pending login, approve through desktop User management, then sign in successfully.
- Existing two-office upload/routing/preview and server restart integration still passes. Screenshots: output/playwright/14-registration-pending.png and 15-registration-review.png.
- No installer produced.

## Portal reliability and template previews (October 5, 2026)
- 18 store/HTTP/preview tests pass across the complete suites: authenticated live events, streamed uploads without Content-Length, Office-format content extraction, template edit regression, and office-scoped previews.
- Electron + two independent Edge browser sessions pass: routing visible without manual refresh, template preview at 390px, file-picker cancellation and reselection, a simulated upload failure followed by successful retry, upload/preview/download, and server restart session invalidation.
- Visual inspection: output/playwright/16-template-mobile-preview.png.
- Physical phone/network behavior was not directly tested. Office previews show content; exact Office formatting remains in the downloaded original.

## Office-to-office requests (October 5, 2026)
Office administrators can search and select a receiving office when creating a document request. A receiving office is now required; legacy requests addressed to the DCO remain unchanged. The requester and receiving office see the request, while the DCO retains oversight. Fulfillment retains existing document-access checks and routes the linked document to the requesting office.

Verification: 19 store/HTTP tests pass, including CCIS-to-HRM request delivery, missing/invalid recipient validation, unrelated-office isolation, authorized fulfillment and requester access afterward. Browser integration verifies the CCIS administrator selects HRM with the searchable picker and the request appears in HRM's queue without manual refresh.

## Original-file template previews (October 5, 2026)
Supersedes the earlier extracted-content preview behavior. Word templates are now returned as the original DOCX bytes and rendered into formatted pages in a sandboxed viewer. PDFs and images retain direct previews. Excel/PowerPoint show a download-original fallback; no extracted records or text are shown for these Office formats. The original downloadable file remains unchanged.

Verified: 19 automated tests pass; browser integration confirms Word page rendering and table preservation. Phone-sized screenshot inspected after responsive page fitting fixed clipping. Original Word bytes match the stored file. The renderer supports typical Word formatting but does not guarantee exact Microsoft Word layout for advanced features.

## System review and mobile scanning (October 5, 2026)
Supersedes the original camera exclusion above. Staff can capture/select photographs, review, reorder, rotate and trim pages, combine them into a PDF, and file it in their assigned office. No OCR or automatic perspective correction is included.

- 24 store/HTTP tests, ESLint and production build passed.
- Electron smoke, two-office portal integration and PDF/image preview checks passed using disposable data.
- Mobile-sized staff scan check passed: invalid photo handling, page removal/reordering, rotation/crop, failed upload with successful retry, two-page PDF creation and rendering in the correct order, and office-scoped filing.
- Development startup and backend restart passed with isolated data and UI output.
- Physical-phone camera behavior remains unverified. No installer was created and production accounts/documents were not changed for testing.

See SYSTEM_REVIEW.md for findings, the permission matrix, evidence and remaining limits. Restart the desktop app and refresh office browsers to load the update.
