-- 1) Read receipts for "Send to Office": tracks whether the document's
--    current destination has actually opened it yet. Reset to NULL every
--    time the document is (re-)routed, so re-sending makes it "pending"
--    again even if an earlier destination had already opened it.
alter table public.documents
  add column if not exists destination_opened_at timestamptz;

-- 2) notifications.document_id must allow NULL — the new
--    "document_requested" / "request_fulfilled" notifications are about
--    a REQUEST, not any specific existing document, so they can't always
--    supply one. (No-op if it's already nullable.)
alter table public.notifications
  alter column document_id drop not null;

-- 3) Document Requests: lets an Admin ask the DCO for a document, and
--    lets the DCO ask a specific office's Admin for one.
create table if not exists public.document_requests (
  id uuid primary key default gen_random_uuid(),
  direction text not null check (direction in ('to_super_admin', 'to_admin')),
  category_id uuid references public.categories(id),
  requested_by uuid references public.users(id),
  description text not null,
  note text,
  status text not null default 'pending' check (status in ('pending', 'fulfilled')),
  created_at timestamptz not null default now(),
  fulfilled_at timestamptz
);
