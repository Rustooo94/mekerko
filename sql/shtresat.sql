-- PikaBlu: shtresat nga AutoCAD (rrugët, lumi, urat, tombinot, tubat e ujit, rrjeti elektrik)
--
-- Skedari ruhet te dosja private "photos" me emrin shtresat.geojson.
-- E lexojnë përdoruesit e stafit pas hyrjes (si skedarin e tubave rrjeti3.geojson).
-- E ngarkon ose e zëvendëson vetëm administratori, nga butoni "Shtresat nga AutoCAD" në hartë.
--
-- Ekzekutojeni një herë te Supabase > SQL Editor. Mund të ekzekutohet përsëri pa problem.

drop policy if exists "shtresat ngarkim admin" on storage.objects;
create policy "shtresat ngarkim admin" on storage.objects for insert to authenticated
  with check (bucket_id = 'photos' and name = 'shtresat.geojson'
    and exists (select 1 from public.uploaders u where u.user_id = auth.uid()));

drop policy if exists "shtresat ndryshim admin" on storage.objects;
create policy "shtresat ndryshim admin" on storage.objects for update to authenticated
  using (bucket_id = 'photos' and name = 'shtresat.geojson'
    and exists (select 1 from public.uploaders u where u.user_id = auth.uid()))
  with check (bucket_id = 'photos' and name = 'shtresat.geojson'
    and exists (select 1 from public.uploaders u where u.user_id = auth.uid()));

drop policy if exists "shtresat lexim stafi" on storage.objects;
create policy "shtresat lexim stafi" on storage.objects for select to authenticated
  using (bucket_id = 'photos' and name = 'shtresat.geojson'
    and exists (select 1 from public.staff_profiles sp where sp.user_id = auth.uid()) or
    (bucket_id = 'photos' and name = 'shtresat.geojson' and exists (select 1 from public.uploaders u where u.user_id = auth.uid())));
