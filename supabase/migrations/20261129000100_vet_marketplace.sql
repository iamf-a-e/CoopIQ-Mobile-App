-- =====================================================================
-- Vet marketplace, part 2 of 2.
-- Run after 20261129000000_vet_marketplace_status.sql has run on its own.
--
-- How it works, in short:
--   * Any signed-in user can apply to be a vet (a row in public.vets).
--     An admin checks the licence and approves, rejects or suspends.
--   * Farmers send a request to one vet they picked, or to "any available
--     vet". Open requests go to every approved vet who is online, offers
--     that service and serves the farm's province. The first to accept
--     gets it.
--   * The fee is the accepting vet's own fee, saved on the request when
--     they accept. The farmer pays the vet directly.
--   * When the vet marks the job complete, CoopIQ's commission is taken
--     from the vet's wallet. Vets top up the wallet (an admin confirms the
--     payment). Below the credit limit a vet cannot accept new requests.
--
-- Vets never update requests directly. Every change goes through the
-- functions in section 11, which check who is calling and what is allowed.
-- =====================================================================


-- ---------------------------------------------------------------------
-- 0. Enums
-- ---------------------------------------------------------------------
create type public.vet_status        as enum ('pending', 'approved', 'rejected', 'suspended');
create type public.wallet_entry_kind as enum ('commission', 'topup', 'adjustment');
create type public.topup_status      as enum ('pending', 'confirmed', 'rejected');


-- ---------------------------------------------------------------------
-- 1. Small helpers
-- ---------------------------------------------------------------------
create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(public.my_role() = 'admin', false);
$$;

-- K150, K22.50 or -K215 for kwacha, otherwise "USD 150".
create or replace function public._money(p_amount numeric, p_currency text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_amount is null then null
    else case when p_amount < 0 then '-' else '' end
         || case when coalesce(p_currency, 'ZMW') = 'ZMW' then 'K' else p_currency || ' ' end
         || case when abs(p_amount) = trunc(abs(p_amount))
                 then to_char(abs(p_amount), 'FM999,999,990')
                 else to_char(abs(p_amount), 'FM999,999,990.00') end
  end;
$$;


-- ---------------------------------------------------------------------
-- 2. Platform settings (a single row). Admins edit it in the app.
-- ---------------------------------------------------------------------
create table public.platform_settings (
  id                  boolean primary key default true check (id),
  commission_rate     numeric(5,4) not null default 0.15
                      check (commission_rate >= 0 and commission_rate < 1),
  credit_limit        numeric(12,2) not null default 200 check (credit_limit >= 0),
  currency            text not null default 'ZMW',
  topup_instructions  text not null default
    'Send the amount by mobile money to the CoopIQ number given to you by the team, then enter the transaction ID here. We confirm top-ups within one working day.',
  updated_at          timestamptz not null default now()
);

insert into public.platform_settings (id) values (true) on conflict do nothing;

create trigger platform_settings_updated_at
  before update on public.platform_settings
  for each row execute function public.set_updated_at();

alter table public.platform_settings enable row level security;

create policy "platform_settings: read" on public.platform_settings
  for select to authenticated
  using (true);

create policy "platform_settings: admin update" on public.platform_settings
  for update to authenticated
  using (public.is_admin())
  with check (public.is_admin());


-- ---------------------------------------------------------------------
-- 3. Farmers' province, used to find vets near the farm.
-- ---------------------------------------------------------------------
alter table public.profiles add column if not exists province text;


-- ---------------------------------------------------------------------
-- 4. Vets
-- ---------------------------------------------------------------------
create table public.vets (
  id                uuid primary key references public.profiles (id) on delete cascade,
  display_name      text not null check (length(trim(display_name)) >= 2),
  practice_name     text,
  phone             text not null check (length(trim(phone)) >= 7),
  licence_number    text not null check (length(trim(licence_number)) >= 3),
  licence_doc_path  text,                -- path inside the vet-documents bucket
  qualification     text,
  bio               text,
  province          text not null,
  town              text,
  serves_provinces  text[] not null default '{}',   -- extra provinces for farm visits
  species           text[] not null default '{poultry}'
                    check (species <@ array['poultry', 'cattle', 'goats_sheep', 'pigs']),
  offers_remote     boolean not null default true,  -- advice by phone or WhatsApp
  offers_visits     boolean not null default true,
  consult_fee       numeric(10,2) not null check (consult_fee >= 0),
  visit_fee         numeric(10,2) not null check (visit_fee >= 0),
  status            public.vet_status not null default 'pending',
  review_note       text,
  reviewed_by       uuid references public.profiles (id) on delete set null,
  reviewed_at       timestamptz,
  is_online         boolean not null default false,
  commission_rate   numeric(5,4)        -- per-vet override, e.g. 0 for CoopIQ's own vets
                    check (commission_rate is null or (commission_rate >= 0 and commission_rate < 1)),
  rating_sum        integer not null default 0,
  rating_count      integer not null default 0,
  created_at        timestamptz not null default now(),
  updated_at        timestamptz not null default now(),
  check (offers_remote or offers_visits)
);
create index vets_status_idx on public.vets (status, is_online);

create trigger vets_updated_at
  before update on public.vets
  for each row execute function public.set_updated_at();

-- Limits what a vet can change on their own row. Not SECURITY DEFINER on
-- purpose: current_user is 'authenticated' only when the change comes
-- straight from the app. Changes from the SQL editor, the service role or
-- the functions below run as the owner and are trusted.
create or replace function public.guard_vet_row()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('authenticated', 'anon') or public.is_admin() then
    return new;
  end if;

  if tg_op = 'INSERT' then
    new.status := 'pending';
    new.review_note := null;
    new.reviewed_by := null;
    new.reviewed_at := null;
    new.commission_rate := null;
    new.rating_sum := 0;
    new.rating_count := 0;
    new.is_online := false;
    return new;
  end if;

  new.id := old.id;
  new.status := old.status;
  new.review_note := old.review_note;
  new.reviewed_by := old.reviewed_by;
  new.reviewed_at := old.reviewed_at;
  new.commission_rate := old.commission_rate;
  new.rating_sum := old.rating_sum;
  new.rating_count := old.rating_count;
  new.created_at := old.created_at;

  if old.status = 'rejected' then
    -- Any edit after a rejection sends the application back for review.
    new.status := 'pending';
  elsif old.status = 'approved'
        and (new.licence_number is distinct from old.licence_number
             or new.licence_doc_path is distinct from old.licence_doc_path) then
    -- New licence details need checking again.
    new.status := 'pending';
  end if;

  if new.status <> 'approved' then
    new.is_online := false;
  end if;
  return new;
end;
$$;

create trigger vets_guard
  before insert or update on public.vets
  for each row execute function public.guard_vet_row();

alter table public.vets enable row level security;

-- Farmers see vets through list_vets(), which leaves out private fields.
create policy "vets: read own or admin" on public.vets
  for select to authenticated
  using (id = (select auth.uid()) or public.is_admin());

create policy "vets: apply" on public.vets
  for insert to authenticated
  with check (id = (select auth.uid()));

create policy "vets: update own" on public.vets
  for update to authenticated
  using (id = (select auth.uid()))
  with check (id = (select auth.uid()));

create policy "vets: admin update" on public.vets
  for update to authenticated
  using (public.is_admin())
  with check (public.is_admin());

create or replace function public._vet_is_approved(p_vet uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.vets v where v.id = p_vet and v.status = 'approved');
$$;

create or replace function public._vet_name(p_vet uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select v.display_name from public.vets v where v.id = p_vet;
$$;


-- ---------------------------------------------------------------------
-- 5. Vet wallet. Positive amounts are credits, negative are charges.
-- The balance is the sum. Rows are only written by the functions here.
-- ---------------------------------------------------------------------
create table public.vet_wallet_entries (
  id          bigint generated always as identity primary key,
  vet_id      uuid not null references public.vets (id) on delete cascade,
  kind        public.wallet_entry_kind not null,
  amount      numeric(12,2) not null check (amount <> 0),
  note        text,
  ref_table   text,
  ref_id      uuid,
  created_by  uuid references public.profiles (id) on delete set null,
  created_at  timestamptz not null default now()
);
create index vet_wallet_vet_idx on public.vet_wallet_entries (vet_id, created_at desc);
-- One commission per job and one credit per top-up. Adjustments have no
-- reference, and nulls never clash, so any number of them is fine.
create unique index vet_wallet_once_idx on public.vet_wallet_entries (kind, ref_table, ref_id);

alter table public.vet_wallet_entries enable row level security;

create policy "vet_wallet_entries: read own or admin" on public.vet_wallet_entries
  for select to authenticated
  using (vet_id = (select auth.uid()) or public.is_admin());

create or replace function public._vet_balance(p_vet uuid)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
  select coalesce(sum(e.amount), 0) from public.vet_wallet_entries e where e.vet_id = p_vet;
$$;

create or replace function public._vet_can_take_jobs(p_vet uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select public._vet_is_approved(p_vet)
     and public._vet_balance(p_vet) >=
         -coalesce((select s.credit_limit from public.platform_settings s where s.id), 0);
$$;


-- ---------------------------------------------------------------------
-- 6. Wallet top-ups. The vet pays CoopIQ by mobile money and enters the
-- transaction ID. An admin confirms it, which credits the wallet.
-- ---------------------------------------------------------------------
create table public.vet_topups (
  id           uuid primary key default gen_random_uuid(),
  vet_id       uuid not null references public.vets (id) on delete cascade,
  amount       numeric(12,2) not null check (amount > 0 and amount <= 100000),
  method       text not null
               check (method in ('mtn_momo', 'airtel_money', 'zamtel_kwacha', 'bank', 'cash', 'other')),
  reference    text not null check (length(trim(reference)) >= 3),
  status       public.topup_status not null default 'pending',
  review_note  text,
  reviewed_by  uuid references public.profiles (id) on delete set null,
  reviewed_at  timestamptz,
  created_at   timestamptz not null default now()
);
create index vet_topups_vet_idx on public.vet_topups (vet_id, created_at desc);
create index vet_topups_pending_idx on public.vet_topups (created_at) where status = 'pending';
-- The same mobile money transaction cannot be claimed twice.
create unique index vet_topups_reference_idx
  on public.vet_topups (method, lower(trim(reference))) where status <> 'rejected';

alter table public.vet_topups enable row level security;

create policy "vet_topups: read own or admin" on public.vet_topups
  for select to authenticated
  using (vet_id = (select auth.uid()) or public.is_admin());

create policy "vet_topups: vet submits" on public.vet_topups
  for insert to authenticated
  with check (
    vet_id = (select auth.uid())
    and status = 'pending'
    and reviewed_by is null
    and reviewed_at is null
  );


-- ---------------------------------------------------------------------
-- 7. Requests: who they are for, who took them, the fee and the rating.
-- ---------------------------------------------------------------------
alter table public.consultations
  add column requested_vet_id  uuid references public.vets (id) on delete set null,
  add column province          text,
  add column fee               numeric(10,2),
  add column currency          text,
  add column commission_rate   numeric(5,4),
  add column accepted_at       timestamptz,
  add column completed_at      timestamptz,
  add column cancelled_by      text check (cancelled_by in ('farmer', 'vet', 'admin')),
  add column declined_by       uuid[] not null default '{}',
  add column rating            smallint check (rating between 1 and 5),
  add column rating_comment    text,
  add column rated_at          timestamptz;

alter table public.farm_visits
  add column requested_vet_id  uuid references public.vets (id) on delete set null,
  add column province          text,
  add column fee               numeric(10,2),
  add column currency          text,
  add column commission_rate   numeric(5,4),
  add column accepted_at       timestamptz,
  add column completed_at      timestamptz,
  add column cancelled_by      text check (cancelled_by in ('farmer', 'vet', 'admin')),
  add column declined_by       uuid[] not null default '{}',
  add column rating            smallint check (rating between 1 and 5),
  add column rating_comment    text,
  add column rated_at          timestamptz;

create index consultations_pool_idx     on public.consultations (status, created_at) where assigned_to is null;
create index consultations_assigned_idx on public.consultations (assigned_to, status);
create index consultations_asked_idx    on public.consultations (requested_vet_id) where requested_vet_id is not null;
create index farm_visits_pool_idx       on public.farm_visits (status, created_at) where assigned_to is null;
create index farm_visits_assigned_idx   on public.farm_visits (assigned_to, status);
create index farm_visits_asked_idx      on public.farm_visits (requested_vet_id) where requested_vet_id is not null;

-- A new request from the app always starts as pending with no vet, fee or
-- rating, whatever the app sent. Staff and trusted callers are not limited.
create or replace function public.guard_request_insert()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if current_user not in ('authenticated', 'anon') or public.is_staff() then
    return new;
  end if;

  new.status := 'pending';
  new.assigned_to := null;
  new.fee := null;
  new.currency := null;
  new.commission_rate := null;
  new.accepted_at := null;
  new.completed_at := null;
  new.cancelled_by := null;
  new.declined_by := '{}';
  new.rating := null;
  new.rating_comment := null;
  new.rated_at := null;
  if tg_table_name = 'farm_visits' then
    new.scheduled_for := null;
  end if;

  if new.requested_vet_id is not null then
    if new.requested_vet_id = new.requester_id then
      raise exception 'You cannot send a request to yourself.';
    end if;
    if not public._vet_is_approved(new.requested_vet_id) then
      raise exception 'That vet is not taking requests right now.';
    end if;
  end if;
  return new;
end;
$$;

create trigger consultations_guard_insert
  before insert on public.consultations
  for each row execute function public.guard_request_insert();

create trigger farm_visits_guard_insert
  before insert on public.farm_visits
  for each row execute function public.guard_request_insert();

-- The vet who took a request can read it, including the farmer's phone.
create policy "consultations: assigned vet read" on public.consultations
  for select to authenticated
  using (assigned_to = (select auth.uid()));

create policy "farm_visits: assigned vet read" on public.farm_visits
  for select to authenticated
  using (assigned_to = (select auth.uid()));

-- Farmers now cancel with cancel_my_request(), which also tells the vet.
drop policy if exists "farm_visits: requester cancel" on public.farm_visits;


-- ---------------------------------------------------------------------
-- 8. Notification helpers
-- ---------------------------------------------------------------------
create or replace function public._notify(
  p_user uuid, p_kind text, p_title text, p_body text, p_ref_table text, p_ref_id uuid
)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.notifications (user_id, kind, title, body, ref_table, ref_id)
  values (p_user, p_kind, p_title, p_body, p_ref_table, p_ref_id);
$$;

create or replace function public._notify_admins(
  p_kind text, p_title text, p_body text, p_ref_table text, p_ref_id uuid
)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.notifications (user_id, kind, title, body, ref_table, ref_id)
  select p.id, p_kind, p_title, p_body, p_ref_table, p_ref_id
  from public.profiles p
  where p.role = 'admin';
$$;

-- Tells every vet who could take an open request about it.
create or replace function public._notify_vet_pool(
  p_kind text, p_ref_table text, p_id uuid, p_province text,
  p_requester uuid, p_urgent boolean, p_declined uuid[]
)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.notifications (user_id, kind, title, body, ref_table, ref_id)
  select v.id,
         'vet_new_request',
         case
           when p_urgent then 'Urgent: a farmer needs a vet now'
           when p_kind = 'visit' then 'New farm visit request'
           else 'New request: a farmer needs advice'
         end,
         case when p_kind = 'visit' and p_province is not null then 'Farm in ' || p_province || '. ' else '' end
           || 'Open the vet dashboard to accept it.',
         p_ref_table,
         p_id
  from public.vets v
  where v.status = 'approved'
    and v.is_online
    and v.id <> p_requester
    and not (v.id = any (coalesce(p_declined, '{}'::uuid[])))
    and case
          when p_kind = 'visit' then
            v.offers_visits
            and (p_province is null or v.province = p_province or p_province = any (v.serves_provinces))
          else v.offers_remote
        end
    and public._vet_can_take_jobs(v.id)
  limit 200;
$$;


-- ---------------------------------------------------------------------
-- 9. Request notifications (replace the versions from the notifications
-- migration so they name the vet, show the fee and reach vets too).
-- ---------------------------------------------------------------------
create or replace function public.notify_on_consultation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller uuid := (select auth.uid());
  vet_name text := public._vet_name(new.assigned_to);
begin
  if tg_op = 'INSERT' then
    perform public._notify(
      new.requester_id, 'request_received', 'Request received',
      case
        when new.requested_vet_id is not null
          then 'We sent it to ' || coalesce(public._vet_name(new.requested_vet_id), 'your vet') || '. You will hear back here.'
        else 'We sent it to available vets. The first to accept will contact you.'
      end,
      'consultations', new.id);
    if new.status::text = 'pending' and new.assigned_to is null then
      if new.requested_vet_id is not null then
        perform public._notify(
          new.requested_vet_id, 'vet_new_request',
          case when new.urgency::text = 'urgent' then 'Urgent request for you' else 'New request for you' end,
          'A farmer asked for you by name. Open the vet dashboard to accept or decline.',
          'consultations', new.id);
      else
        perform public._notify_vet_pool('consult', 'consultations', new.id, new.province,
                                        new.requester_id, new.urgency::text = 'urgent', new.declined_by);
      end if;
    end if;
    return new;
  end if;

  -- The vet the farmer picked declined, or the farmer opened it to all vets.
  if new.status::text = 'pending' and old.status::text = 'pending' and new.assigned_to is null
     and old.requested_vet_id is not null and new.requested_vet_id is null then
    if caller is distinct from new.requester_id then
      perform public._notify(
        new.requester_id, 'request_update',
        coalesce(public._vet_name(old.requested_vet_id), 'Your vet') || ' is not available',
        'We sent your request to other available vets instead.',
        'consultations', new.id);
    end if;
    perform public._notify_vet_pool('consult', 'consultations', new.id, new.province,
                                    new.requester_id, new.urgency::text = 'urgent', new.declined_by);
    return new;
  end if;

  if new.status is not distinct from old.status then
    return new;
  end if;

  if new.status::text = 'accepted' then
    perform public._notify(
      new.requester_id, 'request_update',
      coalesce(vet_name, 'A vet') || ' accepted your request',
      coalesce('Fee: ' || public._money(new.fee, new.currency) || ', paid to the vet directly. ', '')
        || 'They will contact you on ' || new.phone || '.',
      'consultations', new.id);
  elsif new.status::text = 'pending' and old.status::text in ('accepted', 'scheduled', 'contacted') then
    perform public._notify(
      new.requester_id, 'request_update', 'Your vet could not continue',
      'We sent your request to other available vets.',
      'consultations', new.id);
    perform public._notify_vet_pool('consult', 'consultations', new.id, new.province,
                                    new.requester_id, new.urgency::text = 'urgent', new.declined_by);
  elsif new.status::text = 'cancelled' then
    if caller is distinct from new.requester_id then
      perform public._notify(new.requester_id, 'request_update', 'Your request was cancelled', null,
                             'consultations', new.id);
    end if;
    if coalesce(new.assigned_to, new.requested_vet_id) is not null
       and caller is distinct from coalesce(new.assigned_to, new.requested_vet_id) then
      perform public._notify(
        coalesce(new.assigned_to, new.requested_vet_id), 'vet_request_cancelled', 'Request cancelled',
        new.name || ' cancelled their request.', 'consultations', new.id);
    end if;
  elsif new.status::text = 'completed' then
    perform public._notify(
      new.requester_id, 'request_update', 'Your request is complete',
      'How did it go? Rate ' || coalesce(vet_name, 'your vet') || ' in the Vet tab.',
      'consultations', new.id);
  else
    perform public._notify(
      new.requester_id, 'request_update',
      case
        when new.status::text = 'contacted' then 'A vet has picked up your request'
        when new.status::text = 'scheduled' then 'Your request was scheduled'
        else 'Your request was updated'
      end,
      null, 'consultations', new.id);
  end if;
  return new;
end;
$$;

create or replace function public.notify_on_visit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  caller uuid := (select auth.uid());
  vet_name text := public._vet_name(new.assigned_to);
  when_txt text;
begin
  if tg_op = 'INSERT' then
    perform public._notify(
      new.requester_id, 'visit_received', 'Visit requested',
      case
        when new.requested_vet_id is not null
          then 'We sent it to ' || coalesce(public._vet_name(new.requested_vet_id), 'your vet') || '. You will hear back here.'
        else 'We sent it to vets near your farm. The first to accept will contact you.'
      end,
      'farm_visits', new.id);
    if new.status::text = 'pending' and new.assigned_to is null then
      if new.requested_vet_id is not null then
        perform public._notify(
          new.requested_vet_id, 'vet_new_request', 'New farm visit request for you',
          'A farmer asked for you by name. Open the vet dashboard to accept or decline.',
          'farm_visits', new.id);
      else
        perform public._notify_vet_pool('visit', 'farm_visits', new.id, new.province,
                                        new.requester_id, false, new.declined_by);
      end if;
    end if;
    return new;
  end if;

  if new.status::text = 'pending' and old.status::text = 'pending' and new.assigned_to is null
     and old.requested_vet_id is not null and new.requested_vet_id is null then
    if caller is distinct from new.requester_id then
      perform public._notify(
        new.requester_id, 'visit_update',
        coalesce(public._vet_name(old.requested_vet_id), 'Your vet') || ' is not available',
        'We sent your visit request to other vets near your farm.',
        'farm_visits', new.id);
    end if;
    perform public._notify_vet_pool('visit', 'farm_visits', new.id, new.province,
                                    new.requester_id, false, new.declined_by);
    return new;
  end if;

  if new.status is not distinct from old.status
     and new.scheduled_for is not distinct from old.scheduled_for then
    return new;
  end if;

  when_txt := case
    when new.scheduled_for is null then null
    else to_char(new.scheduled_for at time zone 'Africa/Lusaka', 'FMDay DD FMMonth, HH24:MI')
  end;

  if new.status::text = 'accepted' and old.status::text <> 'accepted' then
    perform public._notify(
      new.requester_id, 'visit_update',
      coalesce(vet_name, 'A vet') || ' accepted your visit',
      coalesce('Fee: ' || public._money(new.fee, new.currency) || ', paid to the vet directly. ', '')
        || 'They will call you on ' || new.phone || ' to agree a time.',
      'farm_visits', new.id);
  elsif new.status::text = 'pending' and old.status::text in ('accepted', 'scheduled', 'contacted') then
    perform public._notify(
      new.requester_id, 'visit_update', 'Your vet could not continue',
      'We sent your visit request to other vets near your farm.',
      'farm_visits', new.id);
    perform public._notify_vet_pool('visit', 'farm_visits', new.id, new.province,
                                    new.requester_id, false, new.declined_by);
  elsif new.status::text = 'cancelled' then
    if caller is distinct from new.requester_id then
      perform public._notify(new.requester_id, 'visit_update', 'Your visit was cancelled', null,
                             'farm_visits', new.id);
    end if;
    if coalesce(new.assigned_to, new.requested_vet_id) is not null
       and caller is distinct from coalesce(new.assigned_to, new.requested_vet_id) then
      perform public._notify(
        coalesce(new.assigned_to, new.requested_vet_id), 'vet_request_cancelled', 'Farm visit cancelled',
        new.name || ' cancelled their visit request.', 'farm_visits', new.id);
    end if;
  elsif new.status::text = 'completed' then
    perform public._notify(
      new.requester_id, 'visit_update', 'Your visit is complete',
      'How did it go? Rate ' || coalesce(vet_name, 'your vet') || ' in the Vet tab.',
      'farm_visits', new.id);
  else
    perform public._notify(
      new.requester_id, 'visit_update',
      case
        when new.status::text = 'scheduled' and old.status::text = 'scheduled' then 'Your visit time was updated'
        when new.status::text = 'scheduled' then 'Your visit is scheduled'
        when new.status::text = 'contacted' then 'A vet has contacted you about your visit'
        else 'Your visit was updated'
      end,
      case
        when new.status::text = 'scheduled'
          then coalesce(vet_name || ', ', '') || coalesce(when_txt, 'the vet will confirm the date soon.')
        else null
      end,
      'farm_visits', new.id);
  end if;
  return new;
end;
$$;


-- ---------------------------------------------------------------------
-- 10. Commission: charged to the vet's wallet when a job is completed.
-- ---------------------------------------------------------------------
create or replace function public.bill_commission()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  rate numeric;
  cut numeric;
  credit numeric;
  balance numeric;
begin
  if new.status::text <> 'completed' or old.status::text = 'completed'
     or new.assigned_to is null or coalesce(new.fee, 0) <= 0
     or not exists (select 1 from public.vets v where v.id = new.assigned_to) then
    return new;
  end if;

  rate := coalesce(new.commission_rate,
                   (select s.commission_rate from public.platform_settings s where s.id), 0);
  cut := round(new.fee * rate, 2);
  if cut <= 0 then
    return new;
  end if;

  insert into public.vet_wallet_entries (vet_id, kind, amount, note, ref_table, ref_id)
  values (
    new.assigned_to, 'commission', -cut,
    'CoopIQ ' || trim(trailing '.' from to_char(rate * 100, 'FM990.99')) || '% of '
      || public._money(new.fee, new.currency)
      || case when tg_table_name = 'farm_visits' then ' farm visit for ' else ' consultation for ' end
      || new.name,
    tg_table_name, new.id)
  on conflict (kind, ref_table, ref_id) do nothing;

  if found then
    credit := coalesce((select s.credit_limit from public.platform_settings s where s.id), 0);
    balance := public._vet_balance(new.assigned_to);
    if balance < -credit and balance + cut >= -credit then
      perform public._notify(
        new.assigned_to, 'wallet_low', 'Top up to keep getting requests',
        'Your wallet is at ' || public._money(balance, new.currency)
          || '. New requests are paused until you top up.',
        'vets', new.assigned_to);
    end if;
  end if;
  return new;
end;
$$;

create trigger consultations_bill_commission
  after update of status on public.consultations
  for each row execute function public.bill_commission();

create trigger farm_visits_bill_commission
  after update of status on public.farm_visits
  for each row execute function public.bill_commission();


-- ---------------------------------------------------------------------
-- 11. Vet application and top-up notifications, and top-up credits.
-- ---------------------------------------------------------------------
create or replace function public.notify_on_vet()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'INSERT' then
    perform public._notify_admins(
      'admin_vet_application', 'New vet application',
      new.display_name || ' (' || new.province || ') applied to join CoopIQ.', 'vets', new.id);
    perform public._notify(
      new.id, 'vet_application', 'Application received',
      'We will check your licence and let you know, usually within two working days.', 'vets', new.id);
    return new;
  end if;

  if new.status is not distinct from old.status then
    return new;
  end if;

  if new.status = 'approved' then
    perform public._notify(
      new.id, 'vet_application', 'You are approved',
      'Go online in the vet dashboard to start receiving requests.', 'vets', new.id);
  elsif new.status = 'rejected' then
    perform public._notify(
      new.id, 'vet_application', 'Application not approved',
      coalesce(new.review_note, 'Open your vet profile to see what to change.'), 'vets', new.id);
  elsif new.status = 'suspended' then
    perform public._notify(
      new.id, 'vet_application', 'Your vet account is paused',
      coalesce(new.review_note, 'Contact CoopIQ support to find out more.'), 'vets', new.id);
  elsif new.status = 'pending' then
    perform public._notify_admins(
      'admin_vet_application', 'Vet profile to review',
      new.display_name || ' updated their application.', 'vets', new.id);
  end if;
  return new;
end;
$$;

-- Not "update of status": guard_vet_row can change the status itself (for
-- example after a licence edit), and that must still notify the admins.
create trigger vets_notify
  after insert or update on public.vets
  for each row execute function public.notify_on_vet();

create or replace function public.on_topup_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  cur text := (select s.currency from public.platform_settings s where s.id);
begin
  if tg_op = 'INSERT' then
    perform public._notify_admins(
      'admin_topup', 'Top-up to confirm',
      coalesce(public._vet_name(new.vet_id), 'A vet') || ' sent ' || public._money(new.amount, cur)
        || ' (' || replace(new.method, '_', ' ') || ', ref ' || new.reference || ').',
      'vet_topups', new.id);
    return new;
  end if;

  if new.status is not distinct from old.status then
    return new;
  end if;
  if old.status <> 'pending' then
    raise exception 'This top-up was already reviewed.';
  end if;

  if new.status = 'confirmed' then
    insert into public.vet_wallet_entries (vet_id, kind, amount, note, ref_table, ref_id, created_by)
    values (new.vet_id, 'topup', new.amount, 'Top-up, ref ' || new.reference,
            'vet_topups', new.id, new.reviewed_by)
    on conflict (kind, ref_table, ref_id) do nothing;
    perform public._notify(
      new.vet_id, 'wallet_topup', 'Top-up confirmed',
      public._money(new.amount, cur) || ' was added to your wallet.', 'vet_topups', new.id);
  elsif new.status = 'rejected' then
    perform public._notify(
      new.vet_id, 'wallet_topup', 'Top-up not confirmed',
      coalesce(new.review_note, 'We could not match this payment. Contact support.'), 'vet_topups', new.id);
  end if;
  return new;
end;
$$;

create trigger vet_topups_change
  after insert or update on public.vet_topups
  for each row execute function public.on_topup_change();


-- ---------------------------------------------------------------------
-- 12. Functions the app calls
-- ---------------------------------------------------------------------

-- Directory of approved vets for farmers. p_kind is 'consult', 'visit' or
-- null. Vets who can take a job right now come first, then vets in the
-- farmer's province, then by rating.
create or replace function public.list_vets(
  p_kind text default null,
  p_province text default null,
  p_species text default null
)
returns table (
  id uuid, display_name text, practice_name text, qualification text, bio text,
  province text, town text, serves_provinces text[], species text[],
  offers_remote boolean, offers_visits boolean, consult_fee numeric, visit_fee numeric,
  currency text, is_online boolean, available boolean, rating numeric, rating_count integer
)
language sql
stable
security definer
set search_path = ''
as $$
  select v.id, v.display_name, v.practice_name, v.qualification, v.bio,
         v.province, v.town, v.serves_provinces, v.species,
         v.offers_remote, v.offers_visits, v.consult_fee, v.visit_fee,
         (select s.currency from public.platform_settings s where s.id),
         v.is_online,
         v.is_online and public._vet_can_take_jobs(v.id),
         case when v.rating_count > 0 then round(v.rating_sum::numeric / v.rating_count, 1) end,
         v.rating_count
  from public.vets v
  where v.status = 'approved'
    and v.id is distinct from (select auth.uid())
    and (p_species is null or p_species = any (v.species))
    and case p_kind
          when 'visit' then
            v.offers_visits
            and (p_province is null or v.province = p_province or p_province = any (v.serves_provinces))
          when 'consult' then v.offers_remote
          else true
        end
  order by (v.is_online and public._vet_can_take_jobs(v.id)) desc,
           (v.province = p_province) desc nulls last,
           case when v.rating_count > 0 then v.rating_sum::numeric / v.rating_count end desc nulls last,
           v.display_name
  limit 200;
$$;

-- The farmer's own requests, with the vet's name and, once a vet has
-- accepted, the vet's phone number.
create or replace function public.my_requests(p_limit integer default 30)
returns table (
  kind text, id uuid, created_at timestamptz, status text, urgency text, details text,
  reason text, farm_location text, preferred_date date, scheduled_for timestamptz, province text,
  requested_vet_id uuid, requested_vet_name text,
  vet_id uuid, vet_name text, vet_practice text, vet_phone text,
  fee numeric, currency text, rating smallint, completed_at timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
  select * from (
    select 'consult'::text, c.id, c.created_at, c.status::text, c.urgency::text, c.details,
           null::text, null::text, null::date, null::timestamptz, c.province,
           c.requested_vet_id, rv.display_name,
           av.id, av.display_name, av.practice_name,
           case when c.status::text in ('accepted', 'scheduled', 'contacted', 'completed') then av.phone end,
           c.fee, c.currency, c.rating, c.completed_at
    from public.consultations c
    left join public.vets rv on rv.id = c.requested_vet_id
    left join public.vets av on av.id = c.assigned_to
    where c.requester_id = (select auth.uid())
    union all
    select 'visit'::text, f.id, f.created_at, f.status::text, null::text, f.notes,
           f.reason::text, f.farm_location, f.preferred_date, f.scheduled_for, f.province,
           f.requested_vet_id, rv.display_name,
           av.id, av.display_name, av.practice_name,
           case when f.status::text in ('accepted', 'scheduled', 'contacted', 'completed') then av.phone end,
           f.fee, f.currency, f.rating, f.completed_at
    from public.farm_visits f
    left join public.vets rv on rv.id = f.requested_vet_id
    left join public.vets av on av.id = f.assigned_to
    where f.requester_id = (select auth.uid())
  ) r
  order by 3 desc
  limit least(greatest(coalesce(p_limit, 30), 1), 100);
$$;

create or replace function public.cancel_my_request(p_kind text, p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit uuid;
begin
  if p_kind = 'consult' then
    update public.consultations c
       set status = 'cancelled', cancelled_by = 'farmer'
     where c.id = p_id and c.requester_id = (select auth.uid())
       and c.status in ('pending', 'accepted', 'scheduled', 'contacted')
    returning c.id into hit;
  elsif p_kind = 'visit' then
    update public.farm_visits f
       set status = 'cancelled', cancelled_by = 'farmer'
     where f.id = p_id and f.requester_id = (select auth.uid())
       and f.status in ('pending', 'accepted', 'scheduled', 'contacted')
    returning f.id into hit;
  else
    raise exception 'Unknown request type.';
  end if;
  if hit is null then
    raise exception 'This request can no longer be cancelled.';
  end if;
end;
$$;

-- The farmer stops waiting for the vet they picked and lets any vet take it.
create or replace function public.open_my_request(p_kind text, p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit uuid;
begin
  if p_kind = 'consult' then
    update public.consultations c set requested_vet_id = null
     where c.id = p_id and c.requester_id = (select auth.uid())
       and c.status = 'pending' and c.assigned_to is null and c.requested_vet_id is not null
    returning c.id into hit;
  elsif p_kind = 'visit' then
    update public.farm_visits f set requested_vet_id = null
     where f.id = p_id and f.requester_id = (select auth.uid())
       and f.status = 'pending' and f.assigned_to is null and f.requested_vet_id is not null
    returning f.id into hit;
  else
    raise exception 'Unknown request type.';
  end if;
  if hit is null then
    raise exception 'A vet has already taken this request.';
  end if;
end;
$$;

create or replace function public.rate_my_request(p_kind text, p_id uuid, p_rating integer, p_comment text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  vet uuid;
begin
  if p_rating is null or p_rating < 1 or p_rating > 5 then
    raise exception 'Choose between 1 and 5 stars.';
  end if;
  if p_kind = 'consult' then
    update public.consultations c
       set rating = p_rating, rating_comment = nullif(trim(p_comment), ''), rated_at = now()
     where c.id = p_id and c.requester_id = (select auth.uid())
       and c.status = 'completed' and c.rated_at is null and c.assigned_to is not null
    returning c.assigned_to into vet;
  elsif p_kind = 'visit' then
    update public.farm_visits f
       set rating = p_rating, rating_comment = nullif(trim(p_comment), ''), rated_at = now()
     where f.id = p_id and f.requester_id = (select auth.uid())
       and f.status = 'completed' and f.rated_at is null and f.assigned_to is not null
    returning f.assigned_to into vet;
  else
    raise exception 'Unknown request type.';
  end if;
  if vet is null then
    raise exception 'You can rate a completed request once.';
  end if;
  update public.vets v
     set rating_sum = v.rating_sum + p_rating, rating_count = v.rating_count + 1
   where v.id = vet;
end;
$$;

-- Requests a vet can accept: ones sent to them by name, plus, while they
-- are online, open requests they qualify for from the last 14 days. The
-- farmer's name and phone stay hidden until the vet accepts.
create or replace function public.vet_open_requests()
returns table (
  kind text, id uuid, created_at timestamptz, direct boolean, urgency text, details text,
  reason text, farm_type text, farm_location text, preferred_date date, province text,
  fee numeric, commission numeric, currency text,
  diagnosis_condition text, diagnosis_summary text
)
language sql
stable
security definer
set search_path = ''
as $$
  with me as (
    select v.id, v.is_online, v.offers_remote, v.offers_visits, v.province, v.serves_provinces,
           v.consult_fee, v.visit_fee,
           coalesce(v.commission_rate, s.commission_rate) as rate, s.currency as cur
    from public.vets v
    cross join public.platform_settings s
    where v.id = (select auth.uid()) and v.status = 'approved' and s.id
  )
  select * from (
    select 'consult'::text, c.id, c.created_at, c.requested_vet_id is not null, c.urgency::text, c.details,
           null::text, null::text, null::text, null::date, c.province,
           me.consult_fee, round(me.consult_fee * me.rate, 2), me.cur,
           d.condition, d.summary
    from public.consultations c
    cross join me
    left join public.diagnoses d on d.id = c.diagnosis_id
    where c.status = 'pending' and c.assigned_to is null
      and c.created_at > now() - interval '14 days'
      and c.requester_id <> me.id
      and not (me.id = any (c.declined_by))
      and (c.requested_vet_id = me.id
           or (c.requested_vet_id is null and me.is_online and me.offers_remote))
    union all
    select 'visit'::text, f.id, f.created_at, f.requested_vet_id is not null, null::text, f.notes,
           f.reason::text, f.farm_type::text, f.farm_location, f.preferred_date, f.province,
           me.visit_fee, round(me.visit_fee * me.rate, 2), me.cur,
           d.condition, d.summary
    from public.farm_visits f
    cross join me
    left join public.diagnoses d on d.id = f.diagnosis_id
    where f.status = 'pending' and f.assigned_to is null
      and f.created_at > now() - interval '14 days'
      and f.requester_id <> me.id
      and not (me.id = any (f.declined_by))
      and (f.requested_vet_id = me.id
           or (f.requested_vet_id is null and me.is_online and me.offers_visits
               and (f.province is null or f.province = me.province or f.province = any (me.serves_provinces))))
  ) r
  order by 4 desc, 5 desc nulls last, 3 asc
  limit 100;
$$;

-- Jobs the vet has accepted. p_done = false: still to do. true: history.
create or replace function public.vet_my_jobs(p_done boolean default false)
returns table (
  kind text, id uuid, created_at timestamptz, updated_at timestamptz, status text, urgency text,
  name text, phone text, email text, details text,
  reason text, farm_type text, farm_location text, preferred_date date, scheduled_for timestamptz,
  province text, fee numeric, commission numeric, currency text,
  accepted_at timestamptz, completed_at timestamptz, rating smallint, rating_comment text,
  diagnosis_id uuid, diagnosis_condition text, diagnosis_summary text, diagnosis_image text
)
language sql
stable
security definer
set search_path = ''
as $$
  select * from (
    select 'consult'::text, c.id, c.created_at, c.updated_at, c.status::text, c.urgency::text,
           c.name, c.phone, c.email, c.details,
           null::text, null::text, null::text, null::date, null::timestamptz as scheduled_for,
           c.province, c.fee, round(coalesce(c.fee, 0) * coalesce(c.commission_rate, 0), 2), c.currency,
           c.accepted_at, c.completed_at, c.rating, c.rating_comment,
           d.id, d.condition, d.summary, d.image_path
    from public.consultations c
    left join public.diagnoses d on d.id = c.diagnosis_id
    where c.assigned_to = (select auth.uid())
      and case when p_done then c.status::text in ('completed', 'cancelled')
               else c.status::text in ('accepted', 'scheduled', 'contacted') end
    union all
    select 'visit'::text, f.id, f.created_at, f.updated_at, f.status::text, null::text,
           f.name, f.phone, f.email, f.notes,
           f.reason::text, f.farm_type::text, f.farm_location, f.preferred_date, f.scheduled_for,
           f.province, f.fee, round(coalesce(f.fee, 0) * coalesce(f.commission_rate, 0), 2), f.currency,
           f.accepted_at, f.completed_at, f.rating, f.rating_comment,
           d.id, d.condition, d.summary, d.image_path
    from public.farm_visits f
    left join public.diagnoses d on d.id = f.diagnosis_id
    where f.assigned_to = (select auth.uid())
      and case when p_done then f.status::text in ('completed', 'cancelled')
               else f.status::text in ('accepted', 'scheduled', 'contacted') end
  ) r
  order by case when p_done then coalesce(r.completed_at, r.updated_at) end desc nulls last,
           coalesce(r.scheduled_for, r.accepted_at, r.created_at) asc
  limit 200;
$$;

create or replace function public.vet_accept_request(p_kind text, p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me public.vets;
  s public.platform_settings;
  rate numeric;
  hit uuid;
begin
  select * into me from public.vets v where v.id = (select auth.uid());
  if me.id is null or me.status <> 'approved' then
    raise exception 'Your vet account is not approved yet.';
  end if;
  if not public._vet_can_take_jobs(me.id) then
    raise exception 'Your wallet is below the limit. Top up to accept new requests.';
  end if;
  select * into s from public.platform_settings ps where ps.id;
  rate := coalesce(me.commission_rate, s.commission_rate, 0);

  if p_kind = 'consult' then
    update public.consultations c
       set assigned_to = me.id, status = 'accepted', fee = me.consult_fee, currency = s.currency,
           commission_rate = rate, accepted_at = now()
     where c.id = p_id and c.status = 'pending' and c.assigned_to is null
       and c.requester_id <> me.id
       and not (me.id = any (c.declined_by))
       and (c.requested_vet_id = me.id or (c.requested_vet_id is null and me.offers_remote))
    returning c.id into hit;
  elsif p_kind = 'visit' then
    update public.farm_visits f
       set assigned_to = me.id, status = 'accepted', fee = me.visit_fee, currency = s.currency,
           commission_rate = rate, accepted_at = now()
     where f.id = p_id and f.status = 'pending' and f.assigned_to is null
       and f.requester_id <> me.id
       and not (me.id = any (f.declined_by))
       and (f.requested_vet_id = me.id or (f.requested_vet_id is null and me.offers_visits))
    returning f.id into hit;
  else
    raise exception 'Unknown request type.';
  end if;

  if hit is null then
    raise exception 'Another vet has already taken this request, or the farmer cancelled it.';
  end if;
end;
$$;

-- Decline a request sent by name (it then goes to other vets), or hide an
-- open request from this vet's list.
create or replace function public.vet_decline_request(p_kind text, p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
begin
  if not exists (select 1 from public.vets v where v.id = me) then
    raise exception 'Only vets can decline requests.';
  end if;
  if p_kind = 'consult' then
    update public.consultations c
       set declined_by = array_append(c.declined_by, me),
           requested_vet_id = case when c.requested_vet_id = me then null else c.requested_vet_id end
     where c.id = p_id and c.status = 'pending' and c.assigned_to is null
       and (c.requested_vet_id = me or c.requested_vet_id is null)
       and not (me = any (c.declined_by));
  elsif p_kind = 'visit' then
    update public.farm_visits f
       set declined_by = array_append(f.declined_by, me),
           requested_vet_id = case when f.requested_vet_id = me then null else f.requested_vet_id end
     where f.id = p_id and f.status = 'pending' and f.assigned_to is null
       and (f.requested_vet_id = me or f.requested_vet_id is null)
       and not (me = any (f.declined_by));
  else
    raise exception 'Unknown request type.';
  end if;
end;
$$;

-- The vet who accepted cannot continue: the request goes back to other vets.
create or replace function public.vet_release_request(p_kind text, p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  me uuid := (select auth.uid());
  hit uuid;
begin
  if p_kind = 'consult' then
    update public.consultations c
       set status = 'pending', assigned_to = null, fee = null, currency = null,
           commission_rate = null, accepted_at = null, requested_vet_id = null,
           declined_by = array_append(c.declined_by, me)
     where c.id = p_id and c.assigned_to = me
       and c.status in ('accepted', 'scheduled', 'contacted')
    returning c.id into hit;
  elsif p_kind = 'visit' then
    update public.farm_visits f
       set status = 'pending', assigned_to = null, fee = null, currency = null,
           commission_rate = null, accepted_at = null, requested_vet_id = null, scheduled_for = null,
           declined_by = array_append(f.declined_by, me)
     where f.id = p_id and f.assigned_to = me
       and f.status in ('accepted', 'scheduled', 'contacted')
    returning f.id into hit;
  else
    raise exception 'Unknown request type.';
  end if;
  if hit is null then
    raise exception 'This job is no longer yours to release.';
  end if;
end;
$$;

create or replace function public.vet_schedule_visit(p_id uuid, p_when timestamptz)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit uuid;
begin
  if p_when is null or p_when < now() - interval '1 day' then
    raise exception 'Choose a date and time that has not passed.';
  end if;
  update public.farm_visits f
     set status = 'scheduled', scheduled_for = p_when
   where f.id = p_id and f.assigned_to = (select auth.uid())
     and f.status in ('accepted', 'scheduled', 'contacted')
  returning f.id into hit;
  if hit is null then
    raise exception 'This visit is no longer yours to schedule.';
  end if;
end;
$$;

-- Marks the job done. bill_commission() then charges CoopIQ's share.
create or replace function public.vet_complete_request(p_kind text, p_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  hit uuid;
begin
  if p_kind = 'consult' then
    update public.consultations c
       set status = 'completed', completed_at = now()
     where c.id = p_id and c.assigned_to = (select auth.uid())
       and c.status in ('accepted', 'scheduled', 'contacted')
    returning c.id into hit;
  elsif p_kind = 'visit' then
    update public.farm_visits f
       set status = 'completed', completed_at = now()
     where f.id = p_id and f.assigned_to = (select auth.uid())
       and f.status in ('accepted', 'scheduled', 'contacted')
    returning f.id into hit;
  else
    raise exception 'Unknown request type.';
  end if;
  if hit is null then
    raise exception 'This job is no longer yours to complete.';
  end if;
end;
$$;

-- Everything the wallet screen needs in one call.
create or replace function public.my_wallet()
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  me public.vets;
  s public.platform_settings;
  bal numeric;
begin
  select * into s from public.platform_settings ps where ps.id;
  select * into me from public.vets v where v.id = (select auth.uid());
  if me.id is null then
    return jsonb_build_object(
      'is_vet', false,
      'commission_rate', s.commission_rate,
      'credit_limit', s.credit_limit,
      'currency', s.currency,
      'topup_instructions', s.topup_instructions);
  end if;
  bal := public._vet_balance(me.id);
  return jsonb_build_object(
    'is_vet', true,
    'status', me.status,
    'balance', bal,
    'credit_limit', s.credit_limit,
    'commission_rate', coalesce(me.commission_rate, s.commission_rate),
    'currency', s.currency,
    'can_take_jobs', me.status = 'approved' and bal >= -s.credit_limit,
    'topup_instructions', s.topup_instructions);
end;
$$;

-- ---- admin ----
create or replace function public.admin_list_vets(p_status text default null)
returns table (
  id uuid, display_name text, practice_name text, phone text, email text,
  licence_number text, licence_doc_path text, qualification text, bio text,
  province text, town text, serves_provinces text[], species text[],
  offers_remote boolean, offers_visits boolean, consult_fee numeric, visit_fee numeric,
  status text, review_note text, is_online boolean, commission_rate numeric,
  created_at timestamptz, balance numeric, jobs_done integer, rating numeric, rating_count integer
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Admins only.';
  end if;
  return query
    select v.id, v.display_name, v.practice_name, v.phone, p.email,
           v.licence_number, v.licence_doc_path, v.qualification, v.bio,
           v.province, v.town, v.serves_provinces, v.species,
           v.offers_remote, v.offers_visits, v.consult_fee, v.visit_fee,
           v.status::text, v.review_note, v.is_online, v.commission_rate,
           v.created_at, public._vet_balance(v.id),
           ((select count(*) from public.consultations c where c.assigned_to = v.id and c.status = 'completed')
            + (select count(*) from public.farm_visits f where f.assigned_to = v.id and f.status = 'completed'))::integer,
           case when v.rating_count > 0 then round(v.rating_sum::numeric / v.rating_count, 1) end,
           v.rating_count
    from public.vets v
    join public.profiles p on p.id = v.id
    where p_status is null or v.status::text = p_status
    order by (v.status = 'pending') desc, v.created_at desc
    limit 500;
end;
$$;

create or replace function public.admin_review_vet(p_vet uuid, p_status text, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Admins only.';
  end if;
  if p_status not in ('approved', 'rejected', 'suspended', 'pending') then
    raise exception 'Unknown status.';
  end if;
  update public.vets v
     set status = p_status::public.vet_status,
         review_note = nullif(trim(p_note), ''),
         reviewed_by = (select auth.uid()),
         reviewed_at = now(),
         is_online = case when p_status = 'approved' then v.is_online else false end
   where v.id = p_vet;
  if not found then
    raise exception 'Vet not found.';
  end if;
end;
$$;

create or replace function public.admin_review_topup(p_id uuid, p_approve boolean, p_note text default null)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then
    raise exception 'Admins only.';
  end if;
  update public.vet_topups t
     set status = case when p_approve then 'confirmed'::public.topup_status else 'rejected'::public.topup_status end,
         review_note = nullif(trim(p_note), ''),
         reviewed_by = (select auth.uid()),
         reviewed_at = now()
   where t.id = p_id and t.status = 'pending';
  if not found then
    raise exception 'This top-up was already reviewed.';
  end if;
end;
$$;

create or replace function public.admin_adjust_wallet(p_vet uuid, p_amount numeric, p_note text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  cur text := (select s.currency from public.platform_settings s where s.id);
begin
  if not public.is_admin() then
    raise exception 'Admins only.';
  end if;
  if p_amount is null or p_amount = 0 then
    raise exception 'Enter an amount other than zero.';
  end if;
  if nullif(trim(p_note), '') is null then
    raise exception 'Add a note explaining the adjustment.';
  end if;
  insert into public.vet_wallet_entries (vet_id, kind, amount, note, created_by)
  values (p_vet, 'adjustment', round(p_amount, 2), trim(p_note), (select auth.uid()));
  perform public._notify(
    p_vet, 'wallet_adjustment',
    case when p_amount > 0 then 'Wallet credited' else 'Wallet charged' end,
    public._money(abs(round(p_amount, 2)), cur) || ': ' || trim(p_note), 'vets', p_vet);
end;
$$;


-- ---------------------------------------------------------------------
-- 13. The vet who took a request can see the linked photo diagnosis.
-- ---------------------------------------------------------------------
create index if not exists diagnoses_image_path_idx on public.diagnoses (image_path);

create or replace function public.vet_can_view_diagnosis(p_diag uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.consultations c
                 where c.diagnosis_id = p_diag and c.assigned_to = (select auth.uid()))
      or exists (select 1 from public.farm_visits f
                 where f.diagnosis_id = p_diag and f.assigned_to = (select auth.uid()));
$$;

create or replace function public.vet_can_view_image(p_path text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.diagnoses d
                 where d.image_path = p_path and public.vet_can_view_diagnosis(d.id));
$$;

create policy "diagnoses: assigned vet read" on public.diagnoses
  for select to authenticated
  using (public.vet_can_view_diagnosis(id));

create policy "diagnosis images: assigned vet read" on storage.objects
  for select to authenticated
  using (bucket_id = 'diagnosis-images' and public.vet_can_view_image(name));


-- ---------------------------------------------------------------------
-- 14. Storage: private bucket for vet licences.
-- Upload to "<user_id>/<filename>" so the folder name is the vet's id.
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values (
  'vet-documents',
  'vet-documents',
  false,
  8388608,  -- 8 MB
  array['image/jpeg', 'image/png', 'image/webp', 'application/pdf']
)
on conflict (id) do nothing;

create policy "vet documents: owner upload" on storage.objects
  for insert to authenticated
  with check (
    bucket_id = 'vet-documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

create policy "vet documents: owner read" on storage.objects
  for select to authenticated
  using (
    bucket_id = 'vet-documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

create policy "vet documents: owner delete" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'vet-documents'
    and (storage.foldername(name))[1] = (select auth.uid())::text
  );

create policy "vet documents: admin read" on storage.objects
  for select to authenticated
  using (bucket_id = 'vet-documents' and public.is_admin());


-- ---------------------------------------------------------------------
-- 15. One-time codes: which way to send the next code to a phone.
-- The app calls set_otp_channel() just before asking Supabase Auth for a
-- code. The send-sms-hook Edge Function reads it and sends an SMS or
-- places a voice call. Only the service role can read the table.
-- ---------------------------------------------------------------------
create table public.otp_channel_prefs (
  phone       text primary key,          -- digits only, e.g. 260971234567
  channel     text not null check (channel in ('sms', 'voice')),
  updated_at  timestamptz not null default now()
);
create index otp_channel_prefs_updated_idx on public.otp_channel_prefs (updated_at);

alter table public.otp_channel_prefs enable row level security;
revoke all on public.otp_channel_prefs from anon, authenticated;

create or replace function public.set_otp_channel(p_phone text, p_channel text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  digits text := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
begin
  if p_channel not in ('sms', 'voice') then
    raise exception 'Unknown channel.';
  end if;
  if length(digits) < 8 or length(digits) > 15 then
    raise exception 'Enter a valid phone number.';
  end if;
  delete from public.otp_channel_prefs where updated_at < now() - interval '1 day';
  insert into public.otp_channel_prefs (phone, channel, updated_at)
  values (digits, p_channel, now())
  on conflict (phone) do update set channel = excluded.channel, updated_at = excluded.updated_at;
end;
$$;


-- ---------------------------------------------------------------------
-- 16. Who may call what. Supabase lets anon and authenticated run new
-- functions by default, so take that away where it is not wanted.
-- ---------------------------------------------------------------------
-- Internal helpers: only other functions in this file call them.
revoke execute on function public._vet_balance(uuid)        from public, anon, authenticated;
revoke execute on function public._vet_can_take_jobs(uuid)  from public, anon, authenticated;
revoke execute on function public._vet_name(uuid)           from public, anon, authenticated;
revoke execute on function public._notify(uuid, text, text, text, text, uuid)       from public, anon, authenticated;
revoke execute on function public._notify_admins(text, text, text, text, uuid)      from public, anon, authenticated;
revoke execute on function public._notify_vet_pool(text, text, uuid, text, uuid, boolean, uuid[])
  from public, anon, authenticated;

-- Signed-in users only.
revoke execute on function public.list_vets(text, text, text)                 from public, anon;
revoke execute on function public.my_requests(integer)                        from public, anon;
revoke execute on function public.cancel_my_request(text, uuid)               from public, anon;
revoke execute on function public.open_my_request(text, uuid)                 from public, anon;
revoke execute on function public.rate_my_request(text, uuid, integer, text)  from public, anon;
revoke execute on function public.vet_open_requests()                         from public, anon;
revoke execute on function public.vet_my_jobs(boolean)                        from public, anon;
revoke execute on function public.vet_accept_request(text, uuid)              from public, anon;
revoke execute on function public.vet_decline_request(text, uuid)             from public, anon;
revoke execute on function public.vet_release_request(text, uuid)             from public, anon;
revoke execute on function public.vet_schedule_visit(uuid, timestamptz)       from public, anon;
revoke execute on function public.vet_complete_request(text, uuid)            from public, anon;
revoke execute on function public.my_wallet()                                 from public, anon;
revoke execute on function public.admin_list_vets(text)                       from public, anon;
revoke execute on function public.admin_review_vet(uuid, text, text)          from public, anon;
revoke execute on function public.admin_review_topup(uuid, boolean, text)     from public, anon;
revoke execute on function public.admin_adjust_wallet(uuid, numeric, text)    from public, anon;

grant execute on function public.list_vets(text, text, text)                 to authenticated;
grant execute on function public.my_requests(integer)                        to authenticated;
grant execute on function public.cancel_my_request(text, uuid)               to authenticated;
grant execute on function public.open_my_request(text, uuid)                 to authenticated;
grant execute on function public.rate_my_request(text, uuid, integer, text)  to authenticated;
grant execute on function public.vet_open_requests()                         to authenticated;
grant execute on function public.vet_my_jobs(boolean)                        to authenticated;
grant execute on function public.vet_accept_request(text, uuid)              to authenticated;
grant execute on function public.vet_decline_request(text, uuid)             to authenticated;
grant execute on function public.vet_release_request(text, uuid)             to authenticated;
grant execute on function public.vet_schedule_visit(uuid, timestamptz)       to authenticated;
grant execute on function public.vet_complete_request(text, uuid)            to authenticated;
grant execute on function public.my_wallet()                                 to authenticated;
grant execute on function public.admin_list_vets(text)                       to authenticated;
grant execute on function public.admin_review_vet(uuid, text, text)          to authenticated;
grant execute on function public.admin_review_topup(uuid, boolean, text)     to authenticated;
grant execute on function public.admin_adjust_wallet(uuid, numeric, text)    to authenticated;

-- Used inside row level security policies and triggers, so signed-in users
-- must be able to run them. They only answer yes or no.
grant execute on function public.is_admin()                  to authenticated;
grant execute on function public._vet_is_approved(uuid)      to authenticated;
grant execute on function public.vet_can_view_diagnosis(uuid) to authenticated;
grant execute on function public.vet_can_view_image(text)    to authenticated;

-- Needed before sign-in, so anon too.
grant execute on function public.set_otp_channel(text, text) to anon, authenticated;


-- ---------------------------------------------------------------------
-- 17. Make someone an admin (run manually, replace the email)
-- ---------------------------------------------------------------------
-- update public.profiles set role = 'admin' where email = 'you@example.com';
-- For CoopIQ's own vets, set a 0% commission after they are approved:
-- update public.vets set commission_rate = 0 where id = '<their user id>';
