-- 0028 checks: tfd_receipt shows both the cost_pending flag (0024) and the duplicate-invoice warnings (0026). Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
reset role;
update shows set status = 'ended', ended_at = now() where status in ('live','setup');
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_receipt_create('Flag Supply', 'FLAG-1', '2026-12-12', '[
  {"brand":"Flagco","model":"F1","color_name":"Black","lens_size":"50","upc":"7500001","invoiced_qty":0,"received_qty":2,"not_on_invoice":true,"weight_oz":4,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-03"},
  {"brand":"Flagco","model":"F2","color_name":"Black","lens_size":"50","upc":"7500002","invoiced_qty":1,"received_qty":1,"unit_cost_cents":3000,"weight_oz":4,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-03"}]'::jsonb) as lot \gset
select tfd_receipt_create('Flag Supply', 'flag 1', '2026-12-13', '[]') as dup \gset
create or replace function pg_temp.pend(lot bigint, n int) returns boolean language sql as
  $$ select (x->>'cost_pending')::boolean from jsonb_array_elements(tfd_receipt(lot)->'lines') x where (x->>'line_no')::int = n $$;
select pg_temp.ok(jsonb_array_length(tfd_receipt(:lot)->'issues') = 0, 'lot ready: ' || (tfd_receipt(:lot)->'issues')::text);
select pg_temp.ok(pg_temp.pend(:lot, 1) and not pg_temp.pend(:lot, 2), 'draft: row 1 cost pending, row 2 not');
select pg_temp.ok(jsonb_array_length(tfd_receipt(:lot)->'warnings') = 1, 'draft: duplicate invoice warning still there');
select tfd_receipt_confirm(:lot);
select pg_temp.ok(pg_temp.pend(:lot, 1), 'confirmed lot: row 1 still flagged cost pending (shows Enter cost)');
select pg_temp.ok(jsonb_array_length(tfd_receipt(:lot)->'warnings') = 0, 'confirmed lot: no warnings');
reset role;
select id as l1 from receipt_lines where receipt_id = :lot and line_no = 1 \gset
set role authenticated;
select tfd_lot_cost_set(:l1, 2500, 'test');
select pg_temp.ok(not pg_temp.pend(:lot, 1), 'after Enter cost: flag clears');
reset role;
select pg_temp.ok(not has_function_privilege('anon', 'tfd_receipt(bigint)', 'execute'), 'anon cannot read lots');
select pg_temp.ok(has_function_privilege('authenticated', 'tfd_receipt(bigint)', 'execute'), 'signed-in users can');
select 'ALL 0028 CHECKS PASSED';
