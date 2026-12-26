-- PikaBlu: mbyllja e defektit (shënimi, data dhe kush e mbylli)
-- Ekzekutojeni një herë te Supabase > SQL Editor. Mund të ekzekutohet përsëri pa problem.
-- Lejet nuk ndryshojnë: defektet i mbyll vetëm administratori, si deri tani.

alter table public.defects add column if not exists close_note text;
alter table public.defects add column if not exists closed_at timestamptz;
alter table public.defects add column if not exists closed_by text;

notify pgrst, 'reload schema';
