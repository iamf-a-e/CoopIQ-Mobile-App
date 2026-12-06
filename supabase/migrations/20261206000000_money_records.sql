-- =====================================================================
-- Record keeping for farmers and vets.
--
-- public.money_records holds what people type in themselves:
--   * farmers ('farm' book): money spent on feed, medicine, antibiotics,
--     vaccines, boosters, chicks and so on, optionally linked to a batch;
--     and money in from selling birds, eggs or manure.
--   * vets ('vet' book): extra money in (medicine sold, travel charged)
--     and their own costs (drugs, transport, equipment).
--
-- my_money_entries() returns those rows together with what CoopIQ already
-- knows, so nobody types it twice:
--   * farm book: fees for completed vet requests (category vet_fees)
--   * vet book:  fees for completed jobs (job_fees) and CoopIQ's commission
--                taken from the wallet (coopiq_fee)
-- =====================================================================

create table public.money_records (
  id           uuid primary key default gen_random_uuid(),
  owner_id     uuid not null references public.profiles (id) on delete cascade,
  book         text not null check (book in ('farm', 'vet')),
  direction    text not null check (direction in ('out', 'in')),
  category     text not null,
  amount       numeric(12,2) not null check (amount > 0 and amount <= 10000000),
  item         text check (item is null or length(item) <= 120),
  quantity     numeric(12,2) check (quantity is null or quantity > 0),
  unit         text check (unit is null or length(unit) <= 20),
  supplier     text check (supplier is null or length(supplier) <= 120),
  flock_id     uuid references public.flocks (id) on delete set null,
  occurred_on  date not null default current_date,
  note         text check (note is null or length(note) <= 500),
  created_at   timestamptz not null default now(),
  updated_at   timestamptz not null default now(),
  constraint money_records_category check (
       (book = 'farm' and direction = 'out' and category in
          ('feed', 'medicine', 'antibiotics', 'vaccines', 'boosters', 'chicks', 'disinfectant',
           'equipment', 'labour', 'transport', 'vet_fees', 'utilities', 'other'))
    or (book = 'farm' and direction = 'in' and category in
          ('bird_sales', 'egg_sales', 'manure_sales', 'other'))
    or (book = 'vet' and direction = 'in' and category in
          ('medicine_sales', 'travel_charges', 'other'))
    or (book = 'vet' and direction = 'out' and category in
          ('drugs_supplies', 'transport', 'equipment', 'other'))
  ),
  constraint money_records_batch_is_farm check (flock_id is null or book = 'farm')
);
create index money_records_owner_idx on public.money_records (owner_id, book, occurred_on desc);
create index money_records_flock_idx on public.money_records (flock_id) where flock_id is not null;

create trigger money_records_updated_at
  before update on public.money_records
  for each row execute function public.set_updated_at();

alter table public.money_records enable row level security;

-- Each person sees and edits only their own records, and can only link a
-- record to one of their own batches.
create policy "money_records: own read" on public.money_records
  for select to authenticated
  using (owner_id = (select auth.uid()));

create policy "money_records: own insert" on public.money_records
  for insert to authenticated
  with check (
    owner_id = (select auth.uid())
    and (flock_id is null or exists (
      select 1 from public.flocks f where f.id = flock_id and f.owner_id = (select auth.uid())))
  );

create policy "money_records: own update" on public.money_records
  for update to authenticated
  using (owner_id = (select auth.uid()))
  with check (
    owner_id = (select auth.uid())
    and (flock_id is null or exists (
      select 1 from public.flocks f where f.id = flock_id and f.owner_id = (select auth.uid())))
  );

create policy "money_records: own delete" on public.money_records
  for delete to authenticated
  using (owner_id = (select auth.uid()));

-- Everything for one book between two dates (either can be null), newest
-- first. source is 'manual' for typed-in records, 'job' for a completed
-- CoopIQ request and 'commission' for CoopIQ's share taken from a vet.
create or replace function public.my_money_entries(
  p_book text,
  p_from date default null,
  p_to date default null
)
returns table (
  source text, id uuid, direction text, category text, amount numeric,
  item text, quantity numeric, unit text, supplier text, flock_id uuid,
  occurred_on date, note text
)
language sql
stable
security definer
set search_path = ''
as $$
  with me as (select (select auth.uid()) as uid),
  rows as (
    -- typed in by the person
    select 'manual'::text as source, r.id, r.direction, r.category, r.amount,
           r.item, r.quantity, r.unit, r.supplier, r.flock_id, r.occurred_on, r.note,
           r.created_at as sort_at
    from public.money_records r, me
    where r.owner_id = me.uid and r.book = p_book

    -- farm book: what farmers paid vets for completed CoopIQ requests
    union all
    select 'job', c.id, 'out', 'vet_fees', c.fee,
           v.display_name, null, null, null, null,
           (c.completed_at at time zone 'Africa/Lusaka')::date, null, c.completed_at
    from public.consultations c
    cross join me
    left join public.vets v on v.id = c.assigned_to
    where p_book = 'farm' and c.requester_id = me.uid
      and c.status = 'completed' and c.fee > 0 and c.completed_at is not null
    union all
    select 'job', f.id, 'out', 'vet_fees', f.fee,
           v.display_name, null, null, null, null,
           (f.completed_at at time zone 'Africa/Lusaka')::date, null, f.completed_at
    from public.farm_visits f
    cross join me
    left join public.vets v on v.id = f.assigned_to
    where p_book = 'farm' and f.requester_id = me.uid
      and f.status = 'completed' and f.fee > 0 and f.completed_at is not null

    -- vet book: fees the vet collected for completed CoopIQ jobs
    union all
    select 'job', c.id, 'in', 'job_fees', c.fee,
           c.name, null, null, null, null,
           (c.completed_at at time zone 'Africa/Lusaka')::date, null, c.completed_at
    from public.consultations c, me
    where p_book = 'vet' and c.assigned_to = me.uid
      and c.status = 'completed' and c.fee > 0 and c.completed_at is not null
    union all
    select 'job', f.id, 'in', 'job_fees', f.fee,
           f.name, null, null, null, null,
           (f.completed_at at time zone 'Africa/Lusaka')::date, null, f.completed_at
    from public.farm_visits f, me
    where p_book = 'vet' and f.assigned_to = me.uid
      and f.status = 'completed' and f.fee > 0 and f.completed_at is not null

    -- vet book: CoopIQ's commission, as charged to the wallet
    union all
    select 'commission', e.ref_id, 'out', 'coopiq_fee', -e.amount,
           null, null, null, null, null,
           (e.created_at at time zone 'Africa/Lusaka')::date, e.note, e.created_at
    from public.vet_wallet_entries e, me
    where p_book = 'vet' and e.vet_id = me.uid and e.kind = 'commission'
  )
  select source, id, direction, category, amount, item, quantity, unit, supplier,
         flock_id, occurred_on, note
  from rows
  where (p_from is null or occurred_on >= p_from)
    and (p_to is null or occurred_on <= p_to)
  order by occurred_on desc, sort_at desc
  limit 2000;
$$;

revoke execute on function public.my_money_entries(text, date, date) from public, anon;
grant execute on function public.my_money_entries(text, date, date) to authenticated;
