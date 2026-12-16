-- PikaBlu: lexuesit e zonave (emri, telefoni dhe zonat që mbulon secili)
--
-- Çdo zonë ka një lexues; një lexues mund të ketë shumë zona.
-- Shton, ndryshon dhe heq vetëm administratori. Stafi që përdor hartën vetëm shikon.
-- Emrat dhe telefonat futen nga programi, jo këtu.
--
-- Ekzekutojeni një herë te Supabase > SQL Editor. Mund të ekzekutohet përsëri pa problem.

create table if not exists public.lexuesit (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  emri text not null,
  telefoni text
);

alter table public.zones add column if not exists lexues_id bigint references public.lexuesit (id) on delete set null;

create or replace function public.lx_mund()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.uploaders u where u.user_id = auth.uid())
     and not exists (select 1 from public.staff_profiles v where v.user_id = auth.uid() and v.role in ('vezhgues', 'arketare'));
$$;

alter table public.lexuesit enable row level security;
revoke all on public.lexuesit from anon;
revoke insert, update, delete, truncate on public.lexuesit from authenticated;
grant select on public.lexuesit to authenticated;

-- Telefonat i sheh vetëm stafi: administratori ose kush ka profil stafi, përveç arkëtares
drop policy if exists "lexuesit lexim" on public.lexuesit;
create policy "lexuesit lexim" on public.lexuesit for select to authenticated
  using (
    exists (select 1 from public.uploaders u where u.user_id = auth.uid())
    or exists (select 1 from public.staff_profiles p where p.user_id = auth.uid() and p.role <> 'arketare')
  );

-- Ruaj një lexues (p_id = null për lexues të ri) bashkë me zonat e tij
create or replace function public.lx_ruaj(p_id bigint, p_emri text, p_telefoni text, p_zonat bigint[])
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare v_id bigint; v_emri text := left(trim(coalesce(p_emri, '')), 80); v_tel text := nullif(left(trim(coalesce(p_telefoni, '')), 30), '');
begin
  if not public.lx_mund() then raise exception 'Vetëm administratori i ndryshon lexuesit'; end if;
  if v_emri = '' then raise exception 'Shkruani emrin e lexuesit'; end if;
  if p_id is null then
    insert into public.lexuesit (emri, telefoni) values (v_emri, v_tel) returning id into v_id;
  else
    update public.lexuesit set emri = v_emri, telefoni = v_tel where id = p_id returning id into v_id;
    if v_id is null then raise exception 'Lexuesi nuk u gjet'; end if;
  end if;
  update public.zones set lexues_id = null where lexues_id = v_id and not (id = any (coalesce(p_zonat, '{}'::bigint[])));
  update public.zones set lexues_id = v_id where id = any (coalesce(p_zonat, '{}'::bigint[])) and lexues_id is distinct from v_id;
  return v_id;
end;
$$;

-- Hiq një lexues: zonat e tij mbeten pa lexues
create or replace function public.lx_hiq(p_id bigint)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not public.lx_mund() then raise exception 'Vetëm administratori i ndryshon lexuesit'; end if;
  delete from public.lexuesit where id = p_id;
end;
$$;

revoke all on function public.lx_mund() from public, anon;
revoke all on function public.lx_ruaj(bigint, text, text, bigint[]) from public, anon;
revoke all on function public.lx_hiq(bigint) from public, anon;
grant execute on function public.lx_mund() to authenticated;
grant execute on function public.lx_ruaj(bigint, text, text, bigint[]) to authenticated;
grant execute on function public.lx_hiq(bigint) to authenticated;

notify pgrst, 'reload schema';
