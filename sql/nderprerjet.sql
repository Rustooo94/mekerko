-- PikaBlu: ndërprerjet e ujit (zona në hartë, koha, arsyeja, njoftimi dhe historia)
--
-- Lexojnë të gjithë përdoruesit e hyrë, përveç arkëtares.
-- Shënon dhe mbyll vetëm administratori dhe shërbimi i klientit. Vëzhguesi vetëm shikon.
-- Asgjë nuk fshihet: ndërprerjet e mbyllura ose të anuluara mbeten në histori.
--
-- Ekzekutojeni një herë te Supabase > SQL Editor. Mund të ekzekutohet përsëri pa problem.

create table if not exists public.nderprerjet (
  id bigserial primary key,
  created_at timestamptz not null default now(),
  by_id uuid default auth.uid(),
  by_name text,
  starts_at timestamptz not null,
  ends_at timestamptz not null,
  reason text not null,
  place text not null,
  msg text,
  zone jsonb not null,
  points integer not null default 0,
  subs integer not null default 0,
  closed_at timestamptz,
  closed_by text,
  cancelled boolean not null default false,
  check (ends_at > starts_at)
);
create index if not exists nderprerjet_starts on public.nderprerjet (starts_at desc);

create or replace function public.nd_mund()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select not exists (select 1 from public.staff_profiles v where v.user_id = auth.uid() and v.role in ('vezhgues', 'arketare'))
     and (exists (select 1 from public.uploaders u where u.user_id = auth.uid())
       or exists (select 1 from public.staff_profiles p where p.user_id = auth.uid() and p.role = 'klient'));
$$;

alter table public.nderprerjet enable row level security;
revoke all on public.nderprerjet from anon;
revoke insert, update, delete, truncate on public.nderprerjet from authenticated;
grant select on public.nderprerjet to authenticated;

drop policy if exists "nderprerjet lexim" on public.nderprerjet;
create policy "nderprerjet lexim" on public.nderprerjet for select to authenticated
  using (not exists (select 1 from public.staff_profiles p where p.user_id = auth.uid() and p.role = 'arketare'));

-- Shëno një ndërprerje
create or replace function public.nd_shto(
  p_starts timestamptz, p_ends timestamptz, p_reason text, p_place text, p_msg text,
  p_zone jsonb, p_points integer, p_subs integer)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare v_id bigint; v_name text; v_it jsonb;
begin
  if not public.nd_mund() then raise exception 'Nuk keni leje të shënoni ndërprerje'; end if;
  if p_starts is null or p_ends is null or p_ends <= p_starts then raise exception 'Ora e mbarimit duhet të jetë pas fillimit'; end if;
  if p_ends > p_starts + interval '31 days' then raise exception 'Ndërprerja është shumë e gjatë'; end if;
  if coalesce(trim(p_reason), '') = '' or coalesce(trim(p_place), '') = '' then raise exception 'Plotësoni arsyen dhe vendin'; end if;
  if p_zone is null or jsonb_typeof(p_zone) <> 'array' then raise exception 'Zona nuk është e saktë'; end if;
  if jsonb_array_length(p_zone) not between 3 and 200 then raise exception 'Zona duhet të ketë nga 3 deri në 200 pika'; end if;
  for v_it in select * from jsonb_array_elements(p_zone) loop
    if jsonb_typeof(v_it) <> 'array' or jsonb_typeof(v_it->0) is distinct from 'number' or jsonb_typeof(v_it->1) is distinct from 'number' then
      raise exception 'Zona nuk është e saktë';
    end if;
  end loop;
  select sp.full_name into v_name from public.staff_profiles sp where sp.user_id = auth.uid();
  insert into public.nderprerjet (by_id, by_name, starts_at, ends_at, reason, place, msg, zone, points, subs)
  values (auth.uid(), coalesce(v_name, 'Administratori'), p_starts, p_ends, left(trim(p_reason), 120), left(trim(p_place), 160),
          left(p_msg, 1000), p_zone, greatest(0, coalesce(p_points, 0)), greatest(0, coalesce(p_subs, 0)))
  returning id into v_id;
  return v_id;
end;
$$;

-- Uji u kthye (p_anulo = false) ose anulim i një ndërprerjeje që nuk ka filluar (p_anulo = true)
create or replace function public.nd_mbyll(p_id bigint, p_anulo boolean default false)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare v_name text; v_start timestamptz;
begin
  if not public.nd_mund() then raise exception 'Nuk keni leje të mbyllni ndërprerje'; end if;
  select n.starts_at into v_start from public.nderprerjet n where n.id = p_id and n.closed_at is null for update;
  if not found then raise exception 'Kjo ndërprerje është mbyllur tashmë'; end if;
  if p_anulo and v_start <= now() then raise exception 'Ndërprerja ka filluar. Përdorni "Uji u kthye"'; end if;
  if not p_anulo and v_start > now() then raise exception 'Ndërprerja nuk ka filluar ende'; end if;
  select sp.full_name into v_name from public.staff_profiles sp where sp.user_id = auth.uid();
  update public.nderprerjet set closed_at = now(), closed_by = coalesce(v_name, 'Administratori'), cancelled = p_anulo where id = p_id;
end;
$$;

revoke all on function public.nd_mund() from public, anon;
revoke all on function public.nd_shto(timestamptz, timestamptz, text, text, text, jsonb, integer, integer) from public, anon;
revoke all on function public.nd_mbyll(bigint, boolean) from public, anon;
grant execute on function public.nd_mund() to authenticated;
grant execute on function public.nd_shto(timestamptz, timestamptz, text, text, text, jsonb, integer, integer) to authenticated;
grant execute on function public.nd_mbyll(bigint, boolean) to authenticated;

notify pgrst, 'reload schema';
