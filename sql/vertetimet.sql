-- PikaBlu: vërtetimi i marrjes së parave (specialisti dhe qytetari) dhe procesverbali i dorëzimit te arka
--
-- 1. Specialisti merr paratë vetëm me vërtetim të firmosur nga qytetari dhe nga ai vetë.
--    Pa të dyja firmat pagesa nuk ruhet. Vërtetimi nuk ndryshohet dhe nuk fshihet nga programi.
-- 2. Procesverbalin e dorëzimit e bën arkëtarja: firmosin të dy në tabletin e saj.
-- 3. Vërtetimi, fatura PDF dhe procesverbali mbeten te dosja e secilit abonent.
--
-- Ekzekutojeni pas sql/arka.sql dhe sql/faturat.sql, te Supabase > SQL Editor.
-- Mund të ekzekutohet përsëri pa problem. Nëse ekzekutoni përsëri faturat.sql, ekzekutoni pas tij edhe këtë.

create table if not exists public.vertetimet (
  fatura_id bigint primary key references public.fatura_kerkesat (id),
  created_at timestamptz not null default now(),
  specialist_id uuid not null references auth.users (id),
  specialist_name text,
  subscriber_name text,
  contract_no text,
  cfare text,
  amount numeric not null check (amount > 0),
  payer_rel text not null check (payer_rel in ('abonenti', 'familjar', 'tjeter')),
  payer_name text,
  invoice_name text,
  invoice_given boolean not null default true,
  payer_sig text not null,
  spec_sig text not null,
  constraint vertetimet_sig_len check (length(payer_sig) < 300000 and length(spec_sig) < 300000)
);
alter table public.fatura_kerkesat add column if not exists vertetim_at timestamptz;

-- Leximi si te faturat: specialisti të vetat, arkëtarja dhe administratori të gjitha. Shtimi vetëm me funksion.
alter table public.vertetimet enable row level security;
revoke all on public.vertetimet from anon, authenticated;
grant select on public.vertetimet to authenticated;
drop policy if exists "vertetimet lexim" on public.vertetimet;
create policy "vertetimet lexim" on public.vertetimet for select to authenticated
  using (specialist_id = auth.uid() or public.is_arketare() or public.pb_eshte_admin());

-- Specialisti merr paratë: me firmën e qytetarit dhe të vetën
create or replace function public.fk_mora_firmo(p_id bigint, p_amount numeric, p_rel text, p_payer text,
  p_invoice boolean, p_sig_payer text, p_sig_spec text)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare r public.fatura_kerkesat;
begin
  if auth.uid() is null then raise exception 'Nuk keni leje për këtë veprim'; end if;
  if coalesce(p_rel, '') not in ('abonenti', 'familjar', 'tjeter') then raise exception 'Zgjidhni kush i dha paratë'; end if;
  if p_rel <> 'abonenti' and coalesce(trim(p_payer), '') = '' then raise exception 'Shkruani emrin e atij që dha paratë'; end if;
  if not coalesce(p_invoice, false) then raise exception 'Shënoni që fatura iu dorëzua qytetarit'; end if;
  if coalesce(p_sig_payer, '') not like 'data:image/png;base64,%' then raise exception 'Mungon firma e qytetarit'; end if;
  if coalesce(p_sig_spec, '') not like 'data:image/png;base64,%' then raise exception 'Mungon firma e specialistit'; end if;
  perform public.fk_mora(p_id, p_amount);
  update public.fatura_kerkesat set vertetim_at = now() where id = p_id returning * into r;
  insert into public.vertetimet (fatura_id, specialist_id, specialist_name, subscriber_name, contract_no, cfare, amount,
    payer_rel, payer_name, invoice_name, invoice_given, payer_sig, spec_sig)
  values (r.id, r.specialist_id, r.specialist_name, r.subscriber_name, r.contract_no, public.pb_fk_cfare(r.mode, r.invoices, r.amount), r.paid_amount,
    p_rel, case when p_rel = 'abonenti' then r.subscriber_name else left(trim(p_payer), 80) end, r.pdf_name, true, p_sig_payer, p_sig_spec);
  return r.id;
end;
$$;

-- Arkëtarja bën procesverbalin: numëron paratë dhe firmosin të dy në pajisjen e saj
create or replace function public.dr_arka(p_specialist uuid, p_ids bigint[], p_received numeric, p_sig_spec text, p_sig_arka text, p_note text default null)
returns bigint
language plpgsql
security definer
set search_path = public
as $$
declare emri text; spem text; tot numeric; n integer; dif numeric; did bigint;
begin
  if not (public.is_arketare() or public.pb_eshte_admin()) then raise exception 'Nuk keni leje për këtë veprim'; end if;
  if p_specialist = auth.uid() then raise exception 'Paratë duhet t''i marrë në dorëzim një person tjetër'; end if;
  if coalesce(p_sig_spec, '') not like 'data:image/png;base64,%' then raise exception 'Mungon firma e specialistit'; end if;
  if coalesce(p_sig_arka, '') not like 'data:image/png;base64,%' then raise exception 'Mungon firma e arkëtares'; end if;
  if p_received is null or p_received < 0 then raise exception 'Shkruani shumën e marrë'; end if;
  perform 1 from public.fatura_kerkesat where id = any(p_ids) for update;
  select coalesce(sum(paid_amount), 0), count(*), max(specialist_name) into tot, n, spem from public.fatura_kerkesat
   where id = any(p_ids) and specialist_id = p_specialist and status = 'paguar' and dorezimi_id is null;
  if n = 0 or n <> cardinality(p_ids) then raise exception 'Lista e pagesave ka ndryshuar. Mbylleni dhe hapeni përsëri.'; end if;
  dif := round(p_received, 2) - tot;
  if dif <> 0 and coalesce(trim(p_note), '') = '' then raise exception 'Shkruani shpjegimin e diferencës'; end if;
  select full_name into emri from public.staff_profiles where user_id = auth.uid();
  insert into public.dorezimet (specialist_id, specialist_name, expected, items, spec_sig, status, received, arka_id, arka_name, arka_sig, confirmed_at, note)
  values (p_specialist, coalesce(spem, 'Specialisti'), tot, n, p_sig_spec, 'konfirmuar', round(p_received, 2), auth.uid(), coalesce(emri, 'Arka'), p_sig_arka, now(), nullif(trim(p_note), ''))
  returning id into did;
  update public.fatura_kerkesat set dorezimi_id = did where id = any(p_ids);
  insert into public.njoftimet (user_id, kind, title, body)
  values (p_specialist, case when dif = 0 then 'pagoi' else 'nuk_pagoi' end,
    'Arka mori ' || public.pb_leke(p_received) || case when dif = 0 then '' else ', diferencë ' || public.pb_leke(abs(dif)) end,
    'Procesverbali PD-' || did || ' u firmos nga ju dhe ' || coalesce(emri, 'arka') || '. E gjeni te Dosja - Arka ime.');
  if dif <> 0 then
    insert into public.njoftimet (user_id, kind, title, body)
    select u.user_id, 'nuk_pagoi',
      'Diferencë në dorëzim: ' || case when dif < 0 then 'mungojnë ' else 'tepër ' end || public.pb_leke(abs(dif)),
      concat_ws(' · ', coalesce(spem, 'Specialisti') || ' dorëzoi ' || public.pb_leke(p_received) || ' nga ' || public.pb_leke(tot), 'PD-' || did, nullif(trim(p_note), ''))
    from public.uploaders u;
  end if;
  return did;
end;
$$;

revoke all on function public.fk_mora_firmo(bigint, numeric, text, text, boolean, text, text) from public, anon;
revoke all on function public.dr_arka(uuid, bigint[], numeric, text, text, text) from public, anon;
grant execute on function public.fk_mora_firmo(bigint, numeric, text, text, boolean, text, text) to authenticated;
grant execute on function public.dr_arka(uuid, bigint[], numeric, text, text, text) to authenticated;

-- Mënyrat e vjetra mbyllen: paratë pa firmë dhe dorëzimi që e niste specialisti
revoke execute on function public.fk_mora(bigint, numeric) from public, anon, authenticated;
revoke execute on function public.dr_dorezo(text) from public, anon, authenticated;

notify pgrst, 'reload schema';
