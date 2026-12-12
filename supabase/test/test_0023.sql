-- 0023 checks: Unconfirm / Delete lot take the lot's units back out of Whatnot / TikTok. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
create or replace function pg_temp.row(k text) returns jsonb language sql as $$ select x from jsonb_array_elements(tfd_split_data()->'rows') x where x->>'sku' = k $$;
create or replace function pg_temp.cnt(k text) returns text language sql as $$ select coalesce((pg_temp.row(k)->>'whatnot') || '/' || (pg_temp.row(k)->>'tiktok') || '/' || (pg_temp.row(k)->>'unassigned'), '0/0/0') $$;
reset role;
update shows set status = 'ended', ended_at = now() where status in ('live','setup');
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_split_update(50, 50, '0023 test');
\set line '"brand":"Undoco","color_code":"U","lens_size":"51","retail_cents":15000,"weight_oz":16,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-01","image_url":"https://example.com/u.png"'
select tfd_receipt_create('Designer Eyes', 'UNDO-1', '2026-12-12', ('[{"model":"U1","upc":"9230001","received_qty":4,"invoiced_qty":4,"unit_cost_cents":5000,' || :'line' || '}]')::jsonb) as lot1 \gset
select tfd_receipt_confirm(:lot1);
reset role; select sku as a from products where brand = 'Undoco' and model = 'U1' \gset
set role authenticated;
select pg_temp.ok(pg_temp.cnt(:'a') = '2/2/0', 'first lot 2/2/0: ' || pg_temp.cnt(:'a'));
-- restock 2 more, then unconfirm the restock
select tfd_receipt_create('Designer Eyes', 'UNDO-2', '2026-12-12', ('[{"model":"U1","upc":"9230001","received_qty":2,"invoiced_qty":2,"unit_cost_cents":5500,' || :'line' || '}]')::jsonb) as lot2 \gset
select tfd_lot_match_all(:lot2);
select tfd_receipt_confirm(:lot2);
select pg_temp.ok(pg_temp.cnt(:'a') = '3/3/0', 'after restock 3/3/0: ' || pg_temp.cnt(:'a'));
select tfd_lot_unconfirm(:lot2, 'test');
select pg_temp.ok(pg_temp.cnt(:'a') = '2/2/0', 'unconfirm takes its share back (was stuck at 3/3/-2): ' || pg_temp.cnt(:'a'));
-- re-confirm, then delete the confirmed lot
select tfd_receipt_confirm(:lot2);
select pg_temp.ok(pg_temp.cnt(:'a') = '3/3/0', 're-confirm 3/3/0: ' || pg_temp.cnt(:'a'));
select tfd_lot_delete(array[:lot2]::bigint[], 'test');
select pg_temp.ok(pg_temp.cnt(:'a') = '2/2/0', 'delete of a confirmed lot takes its share back: ' || pg_temp.cnt(:'a'));
-- odd unit sitting in Unassigned: unconfirming a 1-unit restock takes it from Unassigned, platforms untouched
select tfd_receipt_create('Designer Eyes', 'UNDO-3', '2026-12-12', ('[{"model":"U1","upc":"9230001","received_qty":1,"invoiced_qty":1,"unit_cost_cents":5500,' || :'line' || '}]')::jsonb) as lot3 \gset
select tfd_lot_match_all(:lot3);
select tfd_receipt_confirm(:lot3);
select pg_temp.ok(pg_temp.cnt(:'a') = '2/2/1', 'odd unit waits in Unassigned: ' || pg_temp.cnt(:'a'));
select tfd_lot_unconfirm(:lot3, 'test');
select pg_temp.ok(pg_temp.cnt(:'a') = '2/2/0', 'odd unit removed, platforms kept: ' || pg_temp.cnt(:'a'));
reset role;
select pg_temp.ok(not has_function_privilege('anon', 'tfd_alloc_on_move()', 'execute') and not has_function_privilege('authenticated', 'tfd_alloc_on_move()', 'execute'), 'trigger function not callable');
select 'ALL 0023 CHECKS PASSED';
