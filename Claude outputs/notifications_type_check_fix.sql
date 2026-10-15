-- The notifications table's type column only allowed the original
-- retention-alert values ('overdue', 'expiring_soon'), so every insert
-- for the new Send to Office / Document Requests notifications
-- (document_sent, document_opened, document_requested,
-- request_fulfilled) was being rejected by this constraint — this is
-- the actual bug behind "nothing's notify", confirmed from the app's
-- own error log:
--   PostgrestException(message: new row for relation "notifications"
--   violates check constraint "notifications_type_check", code: 23514)
alter table public.notifications
  drop constraint notifications_type_check;

alter table public.notifications
  add constraint notifications_type_check
  check (type in (
    'overdue',
    'expiring_soon',
    'document_sent',
    'document_opened',
    'document_requested',
    'request_fulfilled'
  ));
