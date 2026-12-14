-- Least privilege: the initial fuel UI supports viewing and creating entries only.
begin;
drop policy if exists fuel_entries_update_finance_managers on public.fuel_entries;
drop policy if exists fuel_entries_delete_finance_managers on public.fuel_entries;
revoke update, delete on public.fuel_entries from authenticated;
grant select, insert on public.fuel_entries to authenticated;
commit;
