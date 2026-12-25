-- 0037 checks: several colors / sizes of the same new model confirm in one lot; real matches and same-lot extras still behave. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_set_setting('inventory', '{"required_fields":["brand","upc","received_qty"],"show_suggest_max_units":5,"show_suggest_min_shows":8,"low_stock_default":2}');
-- one new model: 2 colors, a 2nd size, a color-less row, plus 3 extra units of row 1 that weren't on the invoice
select tfd_receipt_create('Multi Supplier', 'MC-1', '2026-12-25', '[
  {"brand":"Multico","model":"MC1","color_code":"807","lens_size":"55","upc":"9370001","received_qty":2,"unit_cost_cents":1000},
  {"brand":"Multico","model":"MC1","color_code":"086","lens_size":"55","upc":"9370002","received_qty":3,"unit_cost_cents":1100},
  {"brand":"Multico","model":"MC1","color_code":"807","lens_size":"58","upc":"9370003","received_qty":4,"unit_cost_cents":1200},
  {"brand":"Multico","model":"MC1","upc":"9370004","received_qty":1,"unit_cost_cents":1300},
  {"brand":"Multico","model":"MC1","color_code":"807","lens_size":"55","upc":"9370001","received_qty":3,"not_on_invoice":true}]') as lot \gset
reset role;
select pg_temp.ok(jsonb_array_length(tfd_lot_issues(:lot)) = 0, 'draft has nothing to fix: ' || tfd_lot_issues(:lot)::text);
set role authenticated;
select tfd_receipt_confirm(:lot) as res \gset
reset role;
select pg_temp.ok((:'res'::jsonb ->> 'new_skus')::int = 4 and (:'res'::jsonb ->> 'units')::int = 13, 'confirmed 4 new SKUs, 13 units: ' || :'res');
select pg_temp.ok((select count(distinct result_sku) = 4 and count(*) = 5 from receipt_lines where receipt_id = :lot), 'each color / size got its own SKU');
select pg_temp.ok((select a.result_sku = b.result_sku from receipt_lines a, receipt_lines b where a.receipt_id = :lot and a.line_no = 1 and b.receipt_id = :lot and b.line_no = 5), 'not-on-invoice extra went on row 1''s SKU');
-- a LATER lot with another color of that model still asks Match or New
set role authenticated;
select tfd_receipt_create('Multi Supplier', 'MC-2', '2026-12-25', '[{"brand":"Multico","model":"MC1","color_code":"999","lens_size":"55","upc":"9370005","received_qty":1,"unit_cost_cents":1000}]') as lot2 \gset
do $$ begin perform tfd_receipt_confirm((select max((x->>'id')::bigint) from jsonb_array_elements(tfd_receipts()) x)); raise exception 'FAILED: should ask Match or New';
  exception when others then if sqlerrm not like '%Click Match or New%' then raise; end if; end $$;
reset role;
select pg_temp.ok(not has_function_privilege('anon', 'tfd_receipt_confirm(bigint)', 'execute') and has_function_privilege('authenticated', 'tfd_receipt_confirm(bigint)', 'execute'), 'grants');
\echo 'ALL 0037 CHECKS PASSED'
