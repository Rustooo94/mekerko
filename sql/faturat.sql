-- PikaBlu: faturat për pagesë në dorë dhe dorëzimi i parave te arka
--
-- 1. Specialisti, te abonenti, shtyp "Kërko faturë" (e gjithë fatura, 1-10 fatura ose shuma në lekë).
--    Arkëtarja merr njoftim me tingull.
-- 2. Arkëtarja nxjerr faturën e fiskalizuar nga sistemi i faturimit, shtyp "Dërgo faturë",
--    zgjedh specialistin dhe ngarkon PDF-në. Specialisti merr njoftim.
-- 3. Specialisti hap ose printon PDF-në, ia jep abonentit, merr paratë dhe shtyp "Mora X lekë".
-- 4. "Arka ime" te specialisti: para të mbledhura, të dorëzuara dhe për të dorëzuar.
-- 5. Në fund të ditës specialisti shtyp "Dorëzo paratë" dhe firmos. Arkëtarja numëron,
--    shkruan shumën e marrë dhe firmos. Krijohet procesverbali me dy firmat.
--    Nëse shuma nuk përputhet, diferenca shënohet dhe njoftohet administratori.
--
-- PikaBlu nuk krijon fatura. PDF-ja vjen nga sistemi i faturimit i ujësjellësit.
-- Ekzekutojeni pas sql/arka.sql, te Supabase > SQL Editor. Mund të ekzekutohet përsëri pa problem.

-- 0. Ndihmëse: administratori (ngarkuesit)
create or replace function public.pb_eshte_admin()
returns boolean
language sql
stable
security definer
set search_path = public
as $$
  select exists (select 1 from public.uploaders u where u.user_id = auth.uid());
$$;

-- 1. Tabelat
create table if not exists public.dorezimet (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  specialist_id uuid not null references auth.users (id),
  specialist_name text,
  expected numeric not null,
  items integer not null default 0,
  spec_sig text,
  status text not null default 'ne_pritje' check (status in ('ne_pritje', 'konfirmuar')),
  received numeric,
  arka_id uuid references auth.users (id),
  arka_name text,
  arka_sig text,
  confirmed_at timestamptz,
  note text,
  constraint dorezimet_sig_len check (coalesce(length(spec_sig), 0) < 300000 and coalesce(length(arka_sig), 0) < 300000)
);
create index if not exists dorezimet_spec_idx on public.dorezimet (specialist_id, created_at desc);

create table if not exists public.fatura_kerkesat (
  id bigint generated always as identity primary key,
  created_at timestamptz not null default now(),
  specialist_id uuid not null references auth.users (id),
  specialist_name text,
  requested_by uuid references auth.users (id),
  point_id text,
  intervention_id text,
  subscriber_name text,
  contract_no text,
  mode text not null default 'plote' check (mode in ('plote', 'fatura', 'shume')),
  invoices smallint check (invoices is null or invoices between 1 and 99),
  amount numeric check (amount is null or amount > 0),
  note text,
  status text not null default 'kerkuar' check (status in ('kerkuar', 'derguar', 'paguar', 'anulluar')),
  pdf_path text,
  pdf_name text,
  sent_by uuid references auth.users (id),
  sent_name text,
  sent_at timestamptz,
  paid_amount numeric,
  paid_at timestamptz,
  dorezimi_id bigint references public.dorezimet (id)
);
create index if not exists fatura_kerkesat_spec_idx on public.fatura_kerkesat (specialist_id, created_at desc);
create index if not exists fatura_kerkesat_status_idx on public.fatura_kerkesat (status, created_at desc);

-- 2. Leximi: specialisti sheh vetëm të vetat; arkëtarja dhe administratori i shohin të gjitha.
--    Shtimi dhe ndryshimi bëhen vetëm përmes funksioneve më poshtë.
alter table public.fatura_kerkesat enable row level security;
alter table public.dorezimet enable row level security;
drop policy if exists "faturat lexim" on public.fatura_kerkesat;
create policy "faturat lexim" on public.fatura_kerkesat for select to authenticated
  using (specialist_id = auth.uid() or public.is_arketare() or public.pb_eshte_admin());
drop policy if exists "dorezimet lexim" on public.dorezimet;
create policy "dorezimet lexim" on public.dorezimet for select to authenticated
  using (specialist_id = auth.uid() or public.is_arketare() or public.pb_eshte_admin());

-- 3. Dosja private e PDF-ve: <id e specialistit>/<skedari>.pdf
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('faturat', 'faturat', false, 10485760, array['application/pdf'])
on conflict (id) do update set public = false, file_size_limit = 10485760, allowed_mime_types = array['application/pdf'];

drop policy if exists "faturat skedar lexim" on storage.objects;
create policy "faturat skedar lexim" on storage.objects for select to authenticated
  using (bucket_id = 'faturat' and (public.is_arketare() or public.pb_eshte_admin() or (storage.foldername(name))[1] = auth.uid()::text));
drop policy if exists "faturat skedar ngarkim" on storage.objects;
create policy "faturat skedar ngarkim" on storage.objects for insert to authenticated
  with check (bucket_id = 'faturat' and (public.is_arketare() or public.pb_eshte_admin()));
drop policy if exists "faturat skedar fshirje" on storage.objects;
create policy "faturat skedar fshirje" on storage.objects for delete to authenticated
  using (bucket_id = 'faturat' and (public.is_arketare() or public.pb_eshte_admin()));

-- Arkëtarja mbetet pa akses te skedarët e tjerë, por punon me dosjen e faturave.
drop policy if exists "arketare pa skedare" on storage.objects;
create policy "arketare pa skedare" on storage.objects as restrictive for select to authenticated
  using (not public.is_arketare() or bucket_id in ('tutorialet', 'faturat'));
drop policy if exists "arketare pa ngarkim" on storage.objects;
create policy "arketare pa ngarkim" on storage.objects as restrictive for insert to authenticated
  with check (not public.is_arketare() or bucket_id = 'faturat');
drop policy if exists "arketare pa fshirje skedaresh" on storage.objects;
create policy "arketare pa fshirje skedaresh" on storage.objects as restrictive for delete to authenticated
  using (not public.is_arketare() or bucket_id = 'faturat');

-- 4. Teksti i kërkesës: "E gjithë fatura", "3 fatura" ose "5 000 lekë"
create or replace function public.pb_fk_cfare(p_mode text, p_invoices integer, p_amount numeric)
returns text
language sql
immutable
as $$
  select case p_mode
    when 'fatura' then p_invoices || case when p_invoices = 1 then ' faturë' else ' fatura' end
    when 'shume' then public.pb_leke(p_amount)
    else 'E gjithë fatura' end;
$$;

-- 5. Specialisti kërkon faturë
create or replace function public.fk_kerko(p_point_id text, p_intervention_id text, p_subscriber text, p_contract text,
  p_mode text, p_invoices integer default null, p_amount numeric default null, p_note text default null)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare emri text; rid bigint;
begin
  if auth.uid() is null or public.is_arketare() then raise exception 'Nuk keni leje për këtë veprim'; end if;
  if not exists (select 1 from public.staff_profiles where user_id = auth.uid()) and not public.pb_eshte_admin() then
    raise exception 'Nuk keni leje për këtë veprim';
  end if;
  if p_mode not in ('plote', 'fatura', 'shume') then raise exception 'Zgjidhni çfarë do të paguajë abonenti'; end if;
  if p_mode = 'fatura' and not coalesce(p_invoices between 1 and 99, false) then raise exception 'Zgjidhni numrin e faturave'; end if;
  if p_mode = 'shume' and not coalesce(p_amount > 0, false) then raise exception 'Shkruani shumën në lekë'; end if;
  if coalesce(trim(p_subscriber), '') = '' and coalesce(trim(p_contract), '') = '' then raise exception 'Shkruani abonentin ose kontratën'; end if;
  select full_name into emri from public.staff_profiles where user_id = auth.uid();
  insert into public.fatura_kerkesat (specialist_id, specialist_name, requested_by, point_id, intervention_id, subscriber_name, contract_no, mode, invoices, amount, note)
  values (auth.uid(), coalesce(emri, 'Specialisti'), auth.uid(), nullif(p_point_id, ''), nullif(p_intervention_id, ''), nullif(trim(p_subscriber), ''), nullif(trim(p_contract), ''),
    p_mode, case when p_mode = 'fatura' then p_invoices end, case when p_mode = 'shume' then round(p_amount, 2) end, nullif(trim(p_note), ''))
  returning id into rid;
  insert into public.njoftimet (user_id, kind, title, body)
  select sp.user_id, 'fature_kerkese',
    'Kërkesë për faturë: ' || coalesce(nullif(trim(p_subscriber), ''), 'kontrata ' || p_contract),
    concat_ws(' · ', public.pb_fk_cfare(p_mode, p_invoices, p_amount),
      case when coalesce(p_contract, '') <> '' then 'Kontrata ' || p_contract end,
      'Specialisti: ' || coalesce(emri, ''))
  from public.staff_profiles sp where sp.role = 'arketare';
  return rid;
end;
$$;

-- 6. Lista e specialistëve për arkëtaren (vetëm emri)
create or replace function public.fk_specialistet()
returns table (user_id uuid, full_name text)
language sql
stable
security definer
set search_path = public
as $$
  select sp.user_id, sp.full_name from public.staff_profiles sp
  where (public.is_arketare() or public.pb_eshte_admin()) and sp.role = 'prerje'
  order by sp.full_name;
$$;

-- 7. Arkëtarja dërgon faturën PDF te specialisti (për një kërkesë ose pa kërkesë)
create or replace function public.fk_dergo(p_id bigint, p_specialist uuid, p_subscriber text, p_contract text,
  p_mode text, p_invoices integer, p_amount numeric, p_pdf_path text, p_pdf_name text)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare emri text; spem text; rid bigint; r public.fatura_kerkesat;
begin
  if not (public.is_arketare() or public.pb_eshte_admin()) then raise exception 'Nuk keni leje për këtë veprim'; end if;
  if coalesce(p_pdf_path, '') = '' or split_part(p_pdf_path, '/', 1) <> p_specialist::text then raise exception 'Ngarkoni faturën PDF'; end if;
  select full_name into spem from public.staff_profiles where user_id = p_specialist and role <> 'arketare';
  if spem is null then raise exception 'Specialisti nuk u gjet'; end if;
  select full_name into emri from public.staff_profiles where user_id = auth.uid();
  if p_id is not null then
    select * into r from public.fatura_kerkesat where id = p_id for update;
    if not found then raise exception 'Kërkesa nuk u gjet'; end if;
    if r.status not in ('kerkuar', 'derguar') then raise exception 'Kjo kërkesë është mbyllur'; end if;
    update public.fatura_kerkesat
       set specialist_id = p_specialist, specialist_name = spem, status = 'derguar', pdf_path = p_pdf_path, pdf_name = p_pdf_name,
           sent_by = auth.uid(), sent_name = coalesce(emri, 'Arka'), sent_at = now(),
           subscriber_name = coalesce(nullif(trim(p_subscriber), ''), subscriber_name),
           contract_no = coalesce(nullif(trim(p_contract), ''), contract_no),
           amount = case when p_amount > 0 then round(p_amount, 2) else amount end
     where id = p_id returning id into rid;
  else
    if p_mode not in ('plote', 'fatura', 'shume') then p_mode := 'plote'; end if;
    insert into public.fatura_kerkesat (specialist_id, specialist_name, requested_by, subscriber_name, contract_no, mode, invoices, amount,
      status, pdf_path, pdf_name, sent_by, sent_name, sent_at)
    values (p_specialist, spem, auth.uid(), nullif(trim(p_subscriber), ''), nullif(trim(p_contract), ''), p_mode,
      case when p_mode = 'fatura' and p_invoices between 1 and 99 then p_invoices end, case when p_amount > 0 then round(p_amount, 2) end,
      'derguar', p_pdf_path, p_pdf_name, auth.uid(), coalesce(emri, 'Arka'), now())
    returning id into rid;
  end if;
  select * into r from public.fatura_kerkesat where id = rid;
  insert into public.njoftimet (user_id, kind, title, body)
  values (p_specialist, 'fature_e_re',
    'Fatura u dërgua: ' || coalesce(r.subscriber_name, 'kontrata ' || r.contract_no),
    concat_ws(' · ', case when r.amount is not null then public.pb_leke(r.amount) else public.pb_fk_cfare(r.mode, r.invoices, r.amount) end,
      case when coalesce(r.contract_no, '') <> '' then 'Kontrata ' || r.contract_no end,
      'Nga ' || coalesce(emri, 'Arka') || '. Hapeni te Arka ime.'));
  return rid;
end;
$$;

-- 8. Specialisti merr paratë: "Mora X lekë"
create or replace function public.fk_mora(p_id bigint, p_amount numeric)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare r public.fatura_kerkesat;
begin
  select * into r from public.fatura_kerkesat where id = p_id for update;
  if not found then raise exception 'Fatura nuk u gjet'; end if;
  if r.specialist_id <> auth.uid() then raise exception 'Kjo faturë i është dërguar një specialisti tjetër'; end if;
  if r.status <> 'derguar' then raise exception 'Kjo faturë nuk pret pagesë'; end if;
  if not coalesce(p_amount > 0, false) then raise exception 'Shkruani shumën e marrë në lekë'; end if;
  update public.fatura_kerkesat set status = 'paguar', paid_amount = round(p_amount, 2), paid_at = now() where id = p_id;
  -- Ndërhyrja e lidhur shënohet e paguar, me para në dorë te specialisti.
  if r.intervention_id is not null then
    update public.interventions
       set payment_status = case when r.mode = 'plote' then 'pagoi' else 'pjeserisht' end,
           payment_date = current_date,
           payment_by = 'Para në dorë te ' || coalesce(r.specialist_name, 'specialisti'),
           paid_invoices = case when r.mode = 'fatura' then r.invoices end,
           paid_amount = case when r.mode <> 'plote' and r.mode <> 'fatura' then round(p_amount, 2) end
     where id::text = r.intervention_id and payment_status is not null;
  end if;
  insert into public.njoftimet (user_id, kind, title, body)
  select sp.user_id, 'para_mbledhur',
    coalesce(r.specialist_name, 'Specialisti') || ' mori ' || public.pb_leke(p_amount),
    concat_ws(' · ', coalesce(r.subscriber_name, 'Abonenti'), case when coalesce(r.contract_no, '') <> '' then 'Kontrata ' || r.contract_no end, 'Do t''i dorëzojë te arka')
  from public.staff_profiles sp where sp.role = 'arketare';
end;
$$;

-- 9. Anulimi i një kërkese ose fature të papaguar
create or replace function public.fk_anulo(p_id bigint)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare r public.fatura_kerkesat;
begin
  select * into r from public.fatura_kerkesat where id = p_id for update;
  if not found then raise exception 'Kërkesa nuk u gjet'; end if;
  if not (r.specialist_id = auth.uid() or public.is_arketare() or public.pb_eshte_admin()) then raise exception 'Nuk keni leje për këtë veprim'; end if;
  if r.status not in ('kerkuar', 'derguar') then raise exception 'Fatura e paguar nuk anulohet'; end if;
  update public.fatura_kerkesat set status = 'anulluar' where id = p_id;
end;
$$;

-- 10. Specialisti dorëzon paratë dhe firmos
create or replace function public.dr_dorezo(p_sig text)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare emri text; tot numeric; n integer; did bigint;
begin
  if auth.uid() is null or public.is_arketare() then raise exception 'Nuk keni leje për këtë veprim'; end if;
  if coalesce(p_sig, '') not like 'data:image/png;base64,%' then raise exception 'Firmosni para se ta dërgoni'; end if;
  select coalesce(sum(paid_amount), 0), count(*) into tot, n from public.fatura_kerkesat
   where specialist_id = auth.uid() and status = 'paguar' and dorezimi_id is null;
  if n = 0 then raise exception 'Nuk keni para për të dorëzuar'; end if;
  select full_name into emri from public.staff_profiles where user_id = auth.uid();
  insert into public.dorezimet (specialist_id, specialist_name, expected, items, spec_sig)
  values (auth.uid(), coalesce(emri, 'Specialisti'), tot, n, p_sig) returning id into did;
  update public.fatura_kerkesat set dorezimi_id = did
   where specialist_id = auth.uid() and status = 'paguar' and dorezimi_id is null;
  insert into public.njoftimet (user_id, kind, title, body)
  select sp.user_id, 'dorezim',
    coalesce(emri, 'Specialisti') || ' po dorëzon ' || public.pb_leke(tot),
    n || case when n = 1 then ' faturë' else ' fatura' end || ' · Numëroni paratë dhe konfirmoni te Dorëzimet'
  from public.staff_profiles sp where sp.role = 'arketare';
  return did;
end;
$$;

-- 11. Specialisti anulon dorëzimin para se ta konfirmojë arka
create or replace function public.dr_anulo(p_id bigint)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if not exists (select 1 from public.dorezimet where id = p_id and specialist_id = auth.uid() and status = 'ne_pritje') then
    raise exception 'Dorëzimi nuk mund të anulohet';
  end if;
  update public.fatura_kerkesat set dorezimi_id = null where dorezimi_id = p_id;
  delete from public.dorezimet where id = p_id;
end;
$$;

-- 12. Arkëtarja numëron, shkruan shumën e marrë dhe firmos
create or replace function public.dr_konfirmo(p_id bigint, p_received numeric, p_sig text, p_note text default null)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare emri text; d public.dorezimet; dif numeric;
begin
  if not (public.is_arketare() or public.pb_eshte_admin()) then raise exception 'Nuk keni leje për këtë veprim'; end if;
  if coalesce(p_sig, '') not like 'data:image/png;base64,%' then raise exception 'Firmosni para se ta konfirmoni'; end if;
  if p_received is null or p_received < 0 then raise exception 'Shkruani shumën e marrë'; end if;
  select * into d from public.dorezimet where id = p_id for update;
  if not found or d.status <> 'ne_pritje' then raise exception 'Dorëzimi nuk pret konfirmim'; end if;
  dif := round(p_received, 2) - d.expected;
  if dif <> 0 and coalesce(trim(p_note), '') = '' then raise exception 'Shkruani shpjegimin e diferencës'; end if;
  select full_name into emri from public.staff_profiles where user_id = auth.uid();
  update public.dorezimet
     set status = 'konfirmuar', received = round(p_received, 2), arka_id = auth.uid(), arka_name = coalesce(emri, 'Arka'),
         arka_sig = p_sig, confirmed_at = now(), note = nullif(trim(p_note), '')
   where id = p_id;
  insert into public.njoftimet (user_id, kind, title, body)
  values (d.specialist_id, case when dif = 0 then 'pagoi' else 'nuk_pagoi' end,
    'Arka mori ' || public.pb_leke(p_received) || case when dif = 0 then '' else ', diferencë ' || public.pb_leke(abs(dif)) end,
    'Procesverbali PD-' || p_id || ' u firmos nga ' || coalesce(emri, 'arka') || '.');
  if dif <> 0 then
    insert into public.njoftimet (user_id, kind, title, body)
    select u.user_id, 'nuk_pagoi',
      'Diferencë në dorëzim: ' || case when dif < 0 then 'mungojnë ' else 'tepër ' end || public.pb_leke(abs(dif)),
      concat_ws(' · ', d.specialist_name || ' dorëzoi ' || public.pb_leke(p_received) || ' nga ' || public.pb_leke(d.expected), 'PD-' || p_id, nullif(trim(p_note), ''))
    from public.uploaders u;
  end if;
end;
$$;

revoke all on function public.fk_kerko(text, text, text, text, text, integer, numeric, text) from public, anon;
revoke all on function public.fk_specialistet() from public, anon;
revoke all on function public.fk_dergo(bigint, uuid, text, text, text, integer, numeric, text, text) from public, anon;
revoke all on function public.fk_mora(bigint, numeric) from public, anon;
revoke all on function public.fk_anulo(bigint) from public, anon;
revoke all on function public.dr_dorezo(text) from public, anon;
revoke all on function public.dr_anulo(bigint) from public, anon;
revoke all on function public.dr_konfirmo(bigint, numeric, text, text) from public, anon;
grant execute on function public.fk_kerko(text, text, text, text, text, integer, numeric, text) to authenticated;
grant execute on function public.fk_specialistet() to authenticated;
grant execute on function public.fk_dergo(bigint, uuid, text, text, text, integer, numeric, text, text) to authenticated;
grant execute on function public.fk_mora(bigint, numeric) to authenticated;
grant execute on function public.fk_anulo(bigint) to authenticated;
grant execute on function public.dr_dorezo(text) to authenticated;
grant execute on function public.dr_anulo(bigint) to authenticated;
grant execute on function public.dr_konfirmo(bigint, numeric, text, text) to authenticated;

notify pgrst, 'reload schema';
