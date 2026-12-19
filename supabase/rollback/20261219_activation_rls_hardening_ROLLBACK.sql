-- Restores the two policies removed by 20261219_activation_rls_hardening.sql
create policy "Admins can insert activation logs" on public.activation_logs
  for insert to authenticated
  with check (activated_by = auth.uid());

create policy "Admins and owners can manage contributor earnings"
  on public.activation_contributor_earnings
  for all to public
  using (exists (select 1 from public.users
                 where users.id = auth.uid()
                   and (users.role)::text = any (array['admin','owner'])));
