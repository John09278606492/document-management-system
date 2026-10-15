# System review and corrections — October 5, 2026

Scope: the active Electron desktop server, shared SQLite data model, local web portal, React interface, registration, roles, filing, revisions, routing, requests, templates, scanning, preview, export, backup/restore, and development startup. Legacy Flutter/Supabase code remains untouched; it is not the running desktop/LAN system and was not migrated or certified by this review.

## Findings and completed corrections

| Area | Finding | Correction and evidence |
|---|---|---|
| Staff navigation | Desktop office users could see server-oriented navigation and backup labels, despite protected actions. | DCO-only server controls/navigation; office users see Account settings and Office resources. Existing Offices/User management restrictions retained. Browser tests verify restricted navigation. |
| Filing ownership | General screens could suggest filing in a foreign office. | Assigned office remains read-only for office accounts; backend rejects foreign-office writes, including direct API calls. Staff may upload, scan, revise, and edit records only in their assigned office. |
| Staff review language | Staff dashboards implied they could approve pending documents. | Staff see that documents await office administrator review; review counts exclude received documents owned by other offices. Backend tests deny staff review, routing, requests, fulfillment, and administration. |
| Templates | “Use template” sounded like an editor or blank-form download. | Renamed **Submit completed form**. Library explains preview/download, external completion, then filing. Template editing remains DCO-only. Original-file previews are preserved. |
| Mobile scanning | No camera-to-multipage-PDF workflow. | Native rear-camera input plus gallery import, page review, reordering, removal, rotation, manual edge trim, PDF filename, local PDF assembly, and authenticated upload. Up to 30 pages. The outer form cannot submit an unfinished scan. |
| Interrupted uploads | Losing a scan after a failed transfer would require recapturing pages. | Failed transfers keep reviewed pages for retry; upload progress and errors are visible; busy processing blocks duplicate submissions and accidental dialog closure. |
| PDF on phones | Native PDF iframe behavior depends on installed/mobile browser viewers. | Bundled PDF.js canvas viewer with page navigation for desktop and local browsers. Verified page order and colors from the generated PDF itself, not just thumbnail state. |
| Multiple receiving offices | A new destination replaced the old one, potentially breaking access to a fulfilled request's document. | Durable per-office document shares preserve earlier recipients and individual read receipts. New revisions reset read receipts. Owning office remains unchanged. |
| Request ownership | Delivery used the creator's current office, which could change after reassignment. | Capture requester office when a request is created. Fulfillment delivers to that recorded office. Same-office colleagues can see their office's sent requests. |
| Archive state | Repeating Archive could replace the recorded previous status. | Repeated identical status actions are no-ops; restore returns to the original status. Regression test included. |
| Login recovery | Expired failure counters could immediately relock an account; a disabled desktop identity could prevent bootstrap. | Expired lockouts reset; portal sweeps limits before checking them; invalid desktop identities return to sign-in; logout always clears identity. |
| Storage metadata | Office state exposed campus-wide file-storage totals and backup timestamps. | Those metadata fields are now DCO-only. |
| Database upgrade | New routing/request fields must preserve existing records. | Additive SQLite upgrade imports existing destinations and fulfilled-request recipients. A database recovery snapshot is saved before the workflow-schema upgrade; managed files stay in place. Upgrade test checks integrity, record preservation, and snapshot existence. |
| Developer startup | No root npm entrypoint; desktop `dev` was only a build/start alias. | Root scripts delegate to desktop. A real watch runner reloads renderer changes and restarts backend changes, with separate development data, UI output and portal port. Startup/restart verified against a temporary profile. |
| Regression detection | UI-only testing could miss undefined variables in less-used forms. | ESLint no-undef/unreachable/constant-expression checks are part of `npm run check`, alongside automated business-rule/HTTP tests and production build. |

## Permission matrix

| Capability | Staff | Office administrator | DCO / Super Admin |
|---|---|---|---|
| File, scan, edit metadata, add revisions | Assigned office | Assigned office | All offices |
| Read documents | Own office + explicitly shared documents | Own office + explicitly shared documents | All offices |
| Approve/reject/archive/restore documents | No | Own office | All offices |
| Send documents to another office | No | Own documents | All documents |
| Create/fulfill document requests | No | Requests sent by/to own office; fulfill as recipient | All requests |
| View/download form templates | Own office | Own office | All offices |
| Add/edit templates and offices | No | No | Yes |
| Accounts, registration approvals | No | No | Yes |
| Backup, restore, server controls | No | No | Desktop DCO only |
| Activity log | Personal actions | Personal actions | All actions |

Self-registration still requests an **Office administrator** account, which remains inactive until DCO approval. Staff accounts are assigned by the DCO. Viewing a shared document never grants editing/review rights to the receiving office. Sharing is durable; this version does not expose a revoke-sharing action.

## Verification

- Static checks, production build, and 24 Node/HTTP tests.
- Full disposable-profile Electron workflow: first-run setup, native file selection, filing, approval, revision, templates, users, requests, CSV export, backup and restore, compact layout and IPC isolation.
- Electron plus two independent office browsers: registration approval, office-to-office requests, upload, previews, routing/read receipts, role restrictions, retry, mobile layout and portal stop/restart.
- Staff phone-sized browser: camera input configuration, invalid-photo handling, three photos reduced to two, reordering, crop, rotation, deliberately failed upload/retry, PDF filing into CCIS, two-page PDF structure, landscape/portrait orientation, rendered blue/red page order, and no horizontal page overflow.
- PDF/image preview checks in Electron; visual inspection of mobile scanner and generated PDF screens.
- Development launcher starts its isolated portal and restarts on a backend file change.

Reproducible commands and source are in README.md, tests/, and scripts/. Evidence is under output/playwright/, including scan-smoke-result.json, staff-mobile-scan.pdf, 23-mobile-scan-review.png, and 24-mobile-scan-pdf.png. Screenshots use test data.

## Practical limits

- A real phone camera was not available for physical-device verification. Camera invocation depends on the browser/OS; existing photo selection is the fallback. The camera uses native file capture, not getUserMedia, avoiding the latter's HTTPS requirement on local network addresses. Reference: https://developer.mozilla.org/en-US/docs/Web/HTML/Reference/Attributes/capture
- Scanning is photograph capture with manual trimming and rotation, not OCR, automatic edge detection, perspective correction, or a searchable-text PDF.
- Word previews preserve supported formatting but can differ from Microsoft Word for complex layouts. Excel/PowerPoint still require downloading the original; no text extraction is shown.
- Unsaved scans remain in browser memory and are lost on refresh, browser closure, or session loss. They are not stored in a cloud service.
- LAN HTTP is intended for the trusted local network. Router client isolation/VLAN routing can still block devices; application code cannot override it. Keep the main server awake and use the current address shown in Office web portal.
- This is a source/workflow review with targeted automated verification, not a third-party penetration test, high-concurrency load certification, or a guarantee of zero defects. Large file copies and some database work run on the server process; representative production load still needs measurement.
- Existing historical deliveries that had already been overwritten before this upgrade cannot all be reconstructed; known current destinations and fulfilled-request recipients are migrated.
- No installer was built and no production document, account or password was edited for testing.

## Apply the update

Restart the main desktop app, then refresh office browser tabs once. The additive schema upgrade runs at startup. Continue opening the app with Start Desktop.cmd; use npm run dev only for the separate development workspace.
