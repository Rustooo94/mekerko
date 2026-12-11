-- PikaBlu: goma e tubave (fshirja e copave) dhe tubat e shtuar (zgjatje, degëzime me T)
--
-- Skedari i tubave (photos/rrjeti3.geojson) nuk ndryshohet. Këtu ruhet vetëm cila copë e cilit tub
-- është fshirë (nga metri a deri te metri b) dhe sa metra. Harta i heq këto copa kur shfaq tubat,
-- dhe gjatësitë te paneli i tubave llogariten pa to.
-- Fshin vetëm administratori; çdo fshirje mund të rikthehet.
--
-- Ekzekutojeni një herë te Supabase > SQL Editor. Mund të ekzekutohet përsëri pa problem.

create or replace function public.pb_eshte_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.uploaders u where u.user_id = auth.uid());
$$;

create table if not exists public.tubat_fshirje (
  id bigserial primary key,
  created_at timestamptz not null default now(),
  batch uuid not null,
  fi integer not null,
  fkey text not null,
  tip text,
  a double precision not null,
  b double precision not null,
  m double precision not null,
  by_id uuid default auth.uid(),
  by_name text,
  restored_at timestamptz,
  restored_by text,
  check (a >= 0 and b > a and m >= 0)
);
create index if not exists tubat_fshirje_batch on public.tubat_fshirje (batch);

alter table public.tubat_fshirje enable row level security;
revoke insert, update, delete on public.tubat_fshirje from anon, authenticated;
grant select on public.tubat_fshirje to authenticated;

-- Lexojnë të gjithë përdoruesit e hyrë, që harta e tubave të jetë e njëjtë për të gjithë
drop policy if exists "tubat fshirje lexim" on public.tubat_fshirje;
create policy "tubat fshirje lexim" on public.tubat_fshirje for select to authenticated using (true);

-- Ruaj një fshirje me gomë: p_items = [{fi, fkey, tip, a, b, m}, ...]
create or replace function public.tb_fshi(p_items jsonb)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_batch uuid := gen_random_uuid();
  v_name text;
  v_it jsonb;
begin
  if not public.pb_eshte_admin() then raise exception 'Vetëm administratori mund të fshijë tuba'; end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array' or jsonb_array_length(p_items) = 0 then raise exception 'Nuk ka asgjë për të fshirë'; end if;
  if jsonb_array_length(p_items) > 2000 then raise exception 'Shumë copa njëherësh'; end if;
  select coalesce(sp.full_name, 'Administratori') into v_name from public.staff_profiles sp where sp.user_id = auth.uid();
  for v_it in select * from jsonb_array_elements(p_items) loop
    insert into public.tubat_fshirje (batch, fi, fkey, tip, a, b, m, by_id, by_name)
    values (v_batch, (v_it->>'fi')::int, left(v_it->>'fkey', 80), left(v_it->>'tip', 120),
            (v_it->>'a')::double precision, (v_it->>'b')::double precision, greatest(0, (v_it->>'m')::double precision),
            auth.uid(), coalesce(v_name, 'Administratori'));
  end loop;
  return v_batch;
end;
$$;

-- Rikthe një fshirje të tërë (të gjitha copat e saj)
create or replace function public.tb_rikthe(p_batch uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare v_name text;
begin
  if not public.pb_eshte_admin() then raise exception 'Vetëm administratori mund të rikthejë tuba'; end if;
  select coalesce(sp.full_name, 'Administratori') into v_name from public.staff_profiles sp where sp.user_id = auth.uid();
  update public.tubat_fshirje set restored_at = now(), restored_by = coalesce(v_name, 'Administratori')
   where batch = p_batch and restored_at is null;
end;
$$;

revoke all on function public.tb_fshi(jsonb) from public, anon;
revoke all on function public.tb_rikthe(uuid) from public, anon;
grant execute on function public.tb_fshi(jsonb) to authenticated;
grant execute on function public.tb_rikthe(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- Tubat e shtuar në PikaBlu (zgjatje, degëzime me T, tuba të rinj)
-- Koordinatat ruhen si [[lng, lat], ...]. Shton dhe heq vetëm administratori.
create table if not exists public.tubat_shtesa (
  id bigserial primary key,
  created_at timestamptz not null default now(),
  tip text not null,
  color text not null default '#0558FC',
  coords jsonb not null,
  m double precision not null default 0,
  by_id uuid default auth.uid(),
  by_name text,
  removed_at timestamptz,
  removed_by text,
  check (jsonb_typeof(coords) = 'array' and jsonb_array_length(coords) between 2 and 2000),
  check (color ~ '^#[0-9A-Fa-f]{6}$')
);
alter table public.tubat_shtesa enable row level security;
revoke insert, update, delete on public.tubat_shtesa from anon, authenticated;
grant select on public.tubat_shtesa to authenticated;
drop policy if exists "tubat shtesa lexim" on public.tubat_shtesa;
create policy "tubat shtesa lexim" on public.tubat_shtesa for select to authenticated using (true);

create or replace function public.tb_shto(p_tip text, p_color text, p_coords jsonb, p_m double precision)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare v_id bigint; v_name text;
begin
  if not public.pb_eshte_admin() then raise exception 'Vetëm administratori mund të shtojë tuba'; end if;
  if coalesce(trim(p_tip), '') = '' then raise exception 'Mungon lloji i tubit'; end if;
  if p_coords is null or jsonb_typeof(p_coords) <> 'array' or jsonb_array_length(p_coords) < 2 or jsonb_array_length(p_coords) > 2000 then
    raise exception 'Tubi duhet të ketë të paktën dy pika'; end if;
  select coalesce(sp.full_name, 'Administratori') into v_name from public.staff_profiles sp where sp.user_id = auth.uid();
  insert into public.tubat_shtesa (tip, color, coords, m, by_id, by_name)
  values (left(trim(p_tip), 120), case when p_color ~ '^#[0-9A-Fa-f]{6}$' then p_color else '#0558FC' end, p_coords,
          greatest(0, coalesce(p_m, 0)), auth.uid(), coalesce(v_name, 'Administratori'))
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.tb_hiq(p_id bigint)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare v_name text;
begin
  if not public.pb_eshte_admin() then raise exception 'Vetëm administratori mund të heqë tuba'; end if;
  select coalesce(sp.full_name, 'Administratori') into v_name from public.staff_profiles sp where sp.user_id = auth.uid();
  update public.tubat_shtesa set removed_at = now(), removed_by = coalesce(v_name, 'Administratori') where id = p_id and removed_at is null;
end;
$$;

revoke all on function public.tb_shto(text, text, jsonb, double precision) from public, anon;
revoke all on function public.tb_hiq(bigint) from public, anon;
grant execute on function public.tb_shto(text, text, jsonb, double precision) to authenticated;
grant execute on function public.tb_hiq(bigint) to authenticated;

notify pgrst, 'reload schema';
