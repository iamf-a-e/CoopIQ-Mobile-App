-- =====================================================================
-- Vet marketplace, part 1 of 2.
-- Run this file on its own, then run 20261129000100_vet_marketplace.sql.
-- Postgres only allows a new enum value to be used after the statement
-- that added it has committed, so this cannot share a run with part 2.
-- =====================================================================

-- A vet has taken the request and will contact the farmer.
alter type public.request_status add value if not exists 'accepted' after 'pending';
