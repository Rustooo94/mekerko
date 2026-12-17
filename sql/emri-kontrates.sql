-- PikaBlu: emri në kontratë (abonenti) te pika
--
-- Shton fushën dhe plotëson pikat ekzistuese nga regjistri i abonentëve, sipas numrit të kontratës.
-- Emrat e shkruar me dorë nuk preken. Kontrata që del me dy emra të ndryshëm lihet bosh.
--
-- Ekzekutojeni një herë te Supabase > SQL Editor. Mund të ekzekutohet përsëri pa problem.

alter table public.businesses add column if not exists contract_name text;

with reg as (
  select ltrim(lower(regexp_replace(contract_no, '\s+', '', 'g')), '0') as nr,
         min(regexp_replace(trim(full_name), '\s+', ' ', 'g')) as emri
  from public.abonentet
  where coalesce(trim(contract_no), '') <> '' and coalesce(trim(full_name), '') <> ''
  group by 1
  having count(distinct lower(regexp_replace(trim(full_name), '\s+', ' ', 'g'))) = 1
)
update public.businesses b
set contract_name = reg.emri
from reg
where reg.nr <> ''
  and ltrim(lower(regexp_replace(coalesce(b.contract_no, ''), '\s+', '', 'g')), '0') = reg.nr
  and coalesce(trim(b.contract_name), '') = '';

notify pgrst, 'reload schema';

-- Përmbledhja
select count(*) filter (where coalesce(trim(contract_no), '') <> '') as pika_me_kontrate,
       count(*) filter (where coalesce(trim(contract_no), '') <> '' and coalesce(trim(contract_name), '') <> '') as me_emer,
       count(*) filter (where coalesce(trim(contract_no), '') <> '' and coalesce(trim(contract_name), '') = '') as pa_emer
from public.businesses;
