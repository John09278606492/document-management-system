-- Lets the app insert a notification FOR SOMEONE ELSE (the DCO writing
-- a notification into an Admin's inbox, or vice versa) instead of only
-- ever being able to insert your own. Safe to run regardless of
-- whether Row Level Security is currently on for this table:
--   - If RLS is already enabled with a stricter policy, this ADDS a
--     permissive insert policy alongside it (Postgres OR's permissive
--     policies together), so existing behavior keeps working.
--   - If RLS is OFF, creating a policy has no effect either way (RLS
--     being off already means the table is fully open) — harmless.
drop policy if exists "Any authenticated user can insert notifications" on public.notifications;
create policy "Any authenticated user can insert notifications"
  on public.notifications for insert
  to authenticated
  with check (true);
