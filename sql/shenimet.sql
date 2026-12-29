-- PikaBlu: shënimet te tubat e shtuar dhe matjet e ruajtura
--
-- 1. Tubi i shtuar merr vitin, thellësinë, gjendjen dhe një shënim. I ndryshon vetëm administratori.
-- 2. Matja ruhet me pikat dhe me shënimin e çdo pjese. E sheh kush e ka bërë dhe administratori.
--
-- Ekzekutojeni një herë te Supabase > SQL Editor, pas sql/tubat.sql. Mund të ekzekutohet përsëri pa problem.

-- 1. Tubat
alter table public.tubat_shtesa add column if not exists viti integer;
alter table public.tubat_shtesa add column if not exists thellesia numeric(4,2);
alter table public.tubat_shtesa add column if not exists gjendja text;
alter table public.tubat_shtesa add column if not exists shenim text;

create or replace function public.tb_shenim(p_id bigint, p_viti integer, p_thellesia numeric, p_gjendja text, p_shenim text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.pb_eshte_admin() then raise exception 'Vetëm administratori mund të ndryshojë shënimet e tubave'; end if;
  if p_viti is not null and (p_viti < 1900 or p_viti > 2100) then raise exception 'Viti nuk është i saktë'; end if;
  if p_thellesia is not null and (p_thellesia < 0 or p_thellesia > 20) then raise exception 'Thellësia nuk është e saktë'; end if;
  update public.tubat_shtesa
     set viti = p_viti, thellesia = p_thellesia,
         gjendja = nullif(left(trim(coalesce(p_gjendja, '')), 40), ''),
         shenim = nullif(left(trim(coalesce(p_shenim, '')), 300), '')
   where id = p_id and removed_at is null;
  if not found then raise exception 'Tubi nuk u gjet'; end if;
end;
$$;

-- 2. Matjet
create table if not exists public.matjet (
  id bigserial primary key,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  by_id uuid not null default auth.uid(),
  by_name text,
  titulli text not null,
  zona text,
  shenim text,
  pts jsonb not null,
  notes jsonb not null default '[]'::jsonb,
  m double precision not null default 0,
  removed_at timestamptz,
  check (jsonb_typeof(pts) = 'array' and jsonb_array_length(pts) between 2 and 500),
  check (jsonb_typeof(notes) = 'array' and jsonb_array_length(notes) < 500)
);
alter table public.matjet enable row level security;
revoke all on public.matjet from anon;
revoke insert, update, delete on public.matjet from authenticated;
grant select on public.matjet to authenticated;
drop policy if exists "matjet lexim" on public.matjet;
create policy "matjet lexim" on public.matjet for select to authenticated
  using (by_id = auth.uid() or public.pb_eshte_admin());

create or replace function public.mt_ruaj(p_id bigint, p_titulli text, p_zona text, p_shenim text, p_pts jsonb, p_notes jsonb, p_m double precision)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare v_id bigint; v_name text; v_t text := left(trim(coalesce(p_titulli, '')), 90);
begin
  if auth.uid() is null then raise exception 'Duhet të hyni në llogari'; end if;
  if exists (select 1 from public.staff_profiles v where v.user_id = auth.uid() and v.role = 'vezhgues') then
    raise exception 'Vëzhguesi nuk ruan matje'; end if;
  if v_t = '' then raise exception 'Mungon titulli i matjes'; end if;
  if p_pts is null or jsonb_typeof(p_pts) <> 'array' or jsonb_array_length(p_pts) not between 2 and 500 then
    raise exception 'Matja duhet të ketë të paktën dy pika'; end if;
  if p_notes is null or jsonb_typeof(p_notes) <> 'array' or length(p_notes::text) > 60000 then raise exception 'Shënimet nuk janë të sakta'; end if;
  if p_id is not null then
    update public.matjet
       set titulli = v_t, zona = left(p_zona, 80), shenim = left(p_shenim, 400), pts = p_pts, notes = p_notes,
           m = greatest(0, coalesce(p_m, 0)), updated_at = now()
     where id = p_id and removed_at is null and (by_id = auth.uid() or public.pb_eshte_admin())
    returning id into v_id;
    if v_id is null then raise exception 'Matja nuk u gjet'; end if;
    return v_id;
  end if;
  select sp.full_name into v_name from public.staff_profiles sp where sp.user_id = auth.uid();
  insert into public.matjet (by_id, by_name, titulli, zona, shenim, pts, notes, m)
  values (auth.uid(), coalesce(v_name, 'Administratori'), v_t, left(p_zona, 80), left(p_shenim, 400), p_pts, p_notes, greatest(0, coalesce(p_m, 0)))
  returning id into v_id;
  return v_id;
end;
$$;

create or replace function public.mt_hiq(p_id bigint)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  update public.matjet set removed_at = now()
   where id = p_id and removed_at is null and (by_id = auth.uid() or public.pb_eshte_admin());
  if not found then raise exception 'Matja nuk u gjet'; end if;
end;
$$;

revoke all on function public.tb_shenim(bigint, integer, numeric, text, text) from public, anon;
revoke all on function public.mt_ruaj(bigint, text, text, text, jsonb, jsonb, double precision) from public, anon;
revoke all on function public.mt_hiq(bigint) from public, anon;
grant execute on function public.tb_shenim(bigint, integer, numeric, text, text) to authenticated;
grant execute on function public.mt_ruaj(bigint, text, text, text, jsonb, jsonb, double precision) to authenticated;
grant execute on function public.mt_hiq(bigint) to authenticated;

notify pgrst, 'reload schema';
