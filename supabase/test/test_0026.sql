-- 0026 checks: duplicate invoice # warning on lots. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_receipt_create('Dup Supply Co', 'INV-7701', '2026-12-12', '[]') as a \gset
select pg_temp.ok(jsonb_array_length(tfd_receipt(:a)->'warnings') = 0, 'first lot: no warning');
select tfd_receipt_create('dup supply co ', 'inv 7701', '2026-12-13', '[]') as b \gset
select pg_temp.ok(jsonb_array_length(tfd_receipt(:b)->'warnings') = 1, 'same supplier, invoice written differently: warned');
select pg_temp.ok(tfd_receipt(:b)->'warnings'->>0 like 'Invoice # inv 7701 is already on lot "Dup Supply Co · INV-7701 · 2026-12-12" (draft)%', 'message: ' || (tfd_receipt(:b)->'warnings'->>0));
select pg_temp.ok(jsonb_array_length(tfd_receipt(:a)->'warnings') = 1, 'the first lot is warned too');
select tfd_receipt_create('Other Supplier', 'INV-7701', '2026-12-12', '[]') as c \gset
select pg_temp.ok(jsonb_array_length(tfd_receipt(:c)->'warnings') = 0, 'different supplier: no warning');
select tfd_receipt_create(null, 'INV7701', '2026-12-12', '[]') as d \gset
select pg_temp.ok(jsonb_array_length(tfd_receipt(:d)->'warnings') = 3, 'no supplier: compared by invoice alone');
select tfd_receipt_create('Dup Supply Co', null, '2026-12-12', '[]') as e \gset
select pg_temp.ok(jsonb_array_length(tfd_receipt(:e)->'warnings') = 0, 'no invoice #: no warning');
-- a warning never blocks: issues stay separate
select pg_temp.ok(not exists (select 1 from jsonb_array_elements_text(tfd_receipt(:b)->'issues') x where x like '%same shipment%'), 'warning is not an issue');
select tfd_lot_header(:b, 'Dup Supply Co', 'INV-7702', '2026-12-13');
select pg_temp.ok(jsonb_array_length(tfd_receipt(:b)->'warnings') = 0, 'fixing the invoice # clears it');
reset role;
select pg_temp.ok(not has_function_privilege('authenticated', 'tfd_lot_warnings(bigint)', 'execute') and not has_function_privilege('anon', 'tfd_lot_warnings(bigint)', 'execute'), 'helper not callable directly');
select pg_temp.ok(not has_function_privilege('anon', 'tfd_receipt(bigint)', 'execute'), 'anon still cannot read lots');
select 'ALL 0026 CHECKS PASSED';
