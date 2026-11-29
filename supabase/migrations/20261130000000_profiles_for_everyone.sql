-- =====================================================================
-- Every account gets a profile.
--
-- Accounts created before handle_new_user() existed have no row in
-- public.profiles. The app then cannot show their name, and anything that
-- points at profiles (flocks, requests, vet applications) fails to save.
--
-- 1. Create the missing rows now, from the data in auth.users.
-- 2. ensure_my_profile(): the app calls it if it ever finds no row, so a
--    missing profile repairs itself instead of breaking the account.
-- =====================================================================

insert into public.profiles (id, full_name, email, phone, language)
select u.id,
       coalesce(u.raw_user_meta_data ->> 'full_name', ''),
       u.email,
       coalesce(nullif(u.phone, ''), u.raw_user_meta_data ->> 'phone'),
       case
         when u.raw_user_meta_data ->> 'language' in ('English', 'Nyanja', 'Bemba', 'Lozi', 'Tonga')
           then u.raw_user_meta_data ->> 'language'
         else 'English'
       end
from auth.users u
where not exists (select 1 from public.profiles p where p.id = u.id);

create or replace function public.ensure_my_profile()
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.profiles (id, full_name, email, phone, language)
  select u.id,
         coalesce(u.raw_user_meta_data ->> 'full_name', ''),
         u.email,
         coalesce(nullif(u.phone, ''), u.raw_user_meta_data ->> 'phone'),
         case
           when u.raw_user_meta_data ->> 'language' in ('English', 'Nyanja', 'Bemba', 'Lozi', 'Tonga')
             then u.raw_user_meta_data ->> 'language'
           else 'English'
         end
  from auth.users u
  where u.id = (select auth.uid())
  on conflict (id) do nothing;
end;
$$;

revoke execute on function public.ensure_my_profile() from public, anon;
grant execute on function public.ensure_my_profile() to authenticated;
