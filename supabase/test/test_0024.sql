-- 0024 checks: receiving substitutions. "Not on invoice" rows, cost pending, blocked from shows until cost is entered. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
create or replace function pg_temp.fails(sql text, m text, pattern text default '%') returns void language plpgsql as $$
begin execute sql; raise exception 'FAILED (expected an error): %', m;
exception when others then if sqlerrm like 'FAILED%' then raise; end if;
  if sqlerrm not like pattern then raise exception 'FAILED: % (wrong error: %)', m, sqlerrm; end if; end $$;
reset role;
select id as ally from profiles where username = 'ally' \gset
update shows set status = 'ended', ended_at = now() where status in ('live','setup');
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);

-- invoice: 3 × S1 (none came, a wrong item came instead) and 2 × S3. Received: 2 × S2, not on the invoice, cost unknown.
select tfd_receipt_create('Designer Eyes', 'SUB-1', '2026-12-12', '[
  {"brand":"Subco","model":"S1","color_name":"Black","lens_size":"50","upc":"7400001","invoiced_qty":3,"received_qty":0,"unit_cost_cents":5000,"weight_oz":4,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-02"},
  {"brand":"Subco","model":"S2","color_name":"Havana","lens_size":"52","upc":"7400002","invoiced_qty":1,"received_qty":2,"not_on_invoice":true,"weight_oz":4,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-02"},
  {"brand":"Subco","model":"S3","color_name":"Black","lens_size":"50","upc":"7400003","invoiced_qty":2,"received_qty":2,"weight_oz":4,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-02"}]'::jsonb) as lot \gset
create temp table iss as select tfd_receipt(:lot)->'issues' j;
select pg_temp.ok(exists (select 1 from iss, jsonb_array_elements_text(j) x where x like 'Row 2: %Invoiced must be 0 or blank%'), 'not-on-invoice row can''t have an invoiced qty') ;
select pg_temp.ok(exists (select 1 from iss, jsonb_array_elements_text(j) x where x = 'Row 3: Unit cost is required'), 'an invoiced row still needs its cost');
select pg_temp.ok(not exists (select 1 from iss, jsonb_array_elements_text(j) x where x like 'Row 2: Unit cost%'), 'a not-on-invoice row may leave cost blank (cost pending)');
select pg_temp.fails(format('select tfd_receipt_confirm(%s)', :lot), 'can''t confirm with problems', '%Invoiced must be 0%');
reset role;
select id as l2 from receipt_lines where receipt_id = :lot and line_no = 2 \gset
select id as l3 from receipt_lines where receipt_id = :lot and line_no = 3 \gset
select id as l1 from receipt_lines where receipt_id = :lot and line_no = 1 \gset
set role authenticated;
select tfd_receipt_line_save(:lot, :l2, '{"brand":"Subco","model":"S2","color_name":"Havana","lens_size":"52","upc":"7400002","invoiced_qty":0,"received_qty":2,"not_on_invoice":true,"weight_oz":4,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-02"}');
select tfd_receipt_line_save(:lot, :l3, '{"brand":"Subco","model":"S3","color_name":"Black","lens_size":"50","upc":"7400003","invoiced_qty":2,"received_qty":2,"unit_cost_cents":4000,"weight_oz":4,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-02"}');
select pg_temp.ok(jsonb_array_length(tfd_receipt(:lot)->'issues') = 0, 'lot is ready: ' || (tfd_receipt(:lot)->'issues')::text);
select pg_temp.ok((select (x->>'cost_pending')::boolean from jsonb_array_elements(tfd_receipt(:lot)->'lines') x where (x->>'line_no')::int = 2), 'row 2 shows cost pending');
create temp table conf as select tfd_receipt_confirm(:lot) j;
select pg_temp.ok((j->>'units')::int = 4 and (j->>'cost_cents')::int = 8000 and (j->>'cost_pending_units')::int = 2, 'confirm: 4 units, $80 known cost, 2 units cost pending: ' || j::text) from conf;
select pg_temp.ok(exists (select 1 from conf, jsonb_array_elements(j->'discrepancies') d where (d->>'line')::int = 1 and (d->>'received')::int = 0 and (d->>'invoiced')::int = 3), 'invoiced row flagged short (0 of 3)') ;
select pg_temp.ok(exists (select 1 from conf, jsonb_array_elements(j->'discrepancies') d where (d->>'line')::int = 2 and (d->>'not_on_invoice')::boolean and (d->>'cost_pending')::boolean), 'substitute flagged: not on invoice, cost pending');
select pg_temp.ok((select (x->>'not_on_invoice')::int = 1 and (x->>'cost_pending')::int = 1 from jsonb_array_elements(tfd_receipts()) x where (x->>'id')::bigint = :lot), 'lots list counts it');
reset role;
select sku as s2 from products where brand = 'Subco' and model = 'S2' \gset
select sku as s3 from products where brand = 'Subco' and model = 'S3' \gset
select pg_temp.ok(not exists (select 1 from products where brand = 'Subco' and model = 'S1'), 'nothing received of S1: no SKU made');
select pg_temp.ok(tfd_cost_pending(:'s2') and not tfd_cost_pending(:'s3'), 'S2 cost pending, S3 not');
select pg_temp.ok((select value_cents is null from stock_moves where sku = :'s2' and kind = 'receipt'), 'receipt move has no value yet (never guessed)');
set role authenticated;
select pg_temp.ok((select (x->>'cost_pending_units')::int = 2 and x->>'floor_tiktok' is null and x->>'floor_whatnot' is null from jsonb_array_elements(tfd_stock()) x where x->>'sku' = :'s2'), 'Stock: cost pending, no floor');
select pg_temp.ok((select x->>'floor_tiktok' is not null from jsonb_array_elements(tfd_stock()) x where x->>'sku' = :'s3'), 'Stock: S3 has a floor');
select pg_temp.ok((tfd_inventory_value()->>'cost_pending_units')::int = 2, 'inventory value notes 2 units cost pending');
select pg_temp.ok((select (x->>'cost_pending')::boolean and x->>'floor_tiktok' is null from jsonb_array_elements(tfd_lot_report(:lot)->'items') x where x->>'sku' = :'s2'), 'lot report: cost pending, no floor');

-- blocked from shows
select tfd_split_update(50, 50, 'substitution test');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(tfd_whatnot_export(null, true)->'rows') x where x->>'sku' = :'s2'), 'Whatnot export leaves it out');
select pg_temp.ok(tfd_whatnot_export(null, true)->'cost_pending' ? :'s2', 'and says why');
select tfd_show_save(null, format('{"type":"live","platform":"tiktok","name":"Sub test","stock_mode":"all","people":[{"profile_id":%s,"role":"streamer","hourly_cents":3000,"commission_bp":100}]}', :ally)::jsonb) as s \gset
select tfd_show_stock_mode(:s, 'all');
create temp table sc as select tfd_scan(:s, :'s2') j;
select pg_temp.ok((j->>'ok')::boolean = false and j->>'blocked' = 'cost' and j->'card'->>'floor_cents' is null and (j->'card'->>'cost_pending')::boolean, 'scan refused: cost pending, no floor: ' || j::text) from sc;
select pg_temp.ok((tfd_scan(:s, :'s3')->>'ok')::boolean, 'S3 runs normally');
select tfd_show_end(:s, 'SHOW OVER');

-- can't leave stock or be counted up without a cost
select pg_temp.fails(format('select tfd_adjust(%L, ''out'', 1, ''damaged'', null, true)', :'s2'), 'no write-off at unknown cost', '%cost pending%');
select pg_temp.fails(format('select tfd_adjust(%L, ''in'', 1, ''count correction'', null, true)', :'s2'), 'no count-up at unknown cost', '%cost pending%');

-- enter the cost
select pg_temp.fails(format('select tfd_lot_cost_set(%s, 1000)', :l3), 'only rows with cost pending', '%no cost pending%');
select pg_temp.fails(format('select tfd_lot_cost_set(%s, null)', :l2), 'cost needed', '%Enter the unit cost%');
select pg_temp.ok((tfd_lot_cost_set(:l2, 2500, 'supplier billed it on credit memo')->>'still_pending')::boolean = false, 'cost entered');
reset role;
select pg_temp.ok(not tfd_cost_pending(:'s2'), 'S2 no longer pending');
select pg_temp.ok((select value_cents = 5000 and (detail->>'unit_cost_cents')::int = 2500 from stock_moves where sku = :'s2' and kind = 'receipt'), 'receipt move valued 2 × $25');
select pg_temp.ok((select unit_cost_cents = 2500 from receipt_lines where id = :l2), 'lot row shows the cost');
select pg_temp.ok(exists (select 1 from activity_log where action = 'lot_cost_set' and reason = 'supplier billed it on credit memo'), 'logged with reason');
set role authenticated;
select pg_temp.ok((select x->>'floor_tiktok' is not null from jsonb_array_elements(tfd_stock()) x where x->>'sku' = :'s2'), 'floor shows now');
select pg_temp.ok(exists (select 1 from jsonb_array_elements(tfd_whatnot_export(null, true)->'rows') x where x->>'sku' = :'s2'), 'back in the Whatnot export');
select tfd_show_save(null, format('{"type":"live","platform":"tiktok","name":"Sub test 2","people":[{"profile_id":%s,"role":"streamer","hourly_cents":3000,"commission_bp":100}]}', :ally)::jsonb) as s2show \gset
select tfd_show_stock_mode(:s2show, 'all');
select pg_temp.ok((tfd_scan(:s2show, :'s2')->>'ok')::boolean, 'S2 runs in a show now');
select tfd_show_end(:s2show, 'SHOW OVER');

-- same product both on the invoice and extra (not on invoice): allowed as two rows, one SKU, two cost layers
select tfd_receipt_create('Designer Eyes', 'SUB-2', '2026-12-12', '[
  {"brand":"Subco","model":"S9","color_name":"Gold","lens_size":"55","invoiced_qty":1,"received_qty":1,"unit_cost_cents":3000,"weight_oz":4,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-02"},
  {"brand":"Subco","model":"S9","color_name":"Gold","lens_size":"55","received_qty":1,"not_on_invoice":true,"weight_oz":4,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-02"}]'::jsonb) as lot2 \gset
select pg_temp.ok(jsonb_array_length(tfd_receipt(:lot2)->'issues') = 0, 'no "combine rows" problem: ' || (tfd_receipt(:lot2)->'issues')::text);
select pg_temp.ok((select x->'check'->>'status' = 'twin' and (x->'check'->>'twin_line')::int = 1 from jsonb_array_elements(tfd_receipt(:lot2)->'lines') x where (x->>'line_no')::int = 2), 'row 2 = same SKU as row 1');
select tfd_receipt_confirm(:lot2);
reset role;
select pg_temp.ok((select count(*) = 1 from products where brand = 'Subco' and model = 'S9'), 'one SKU');
select sku as s9 from products where brand = 'Subco' and model = 'S9' \gset
select pg_temp.ok((select count(*) = 2 and count(*) filter (where unit_cost_cents is null) = 1 from cost_layers where sku = :'s9'), 'two layers, one cost pending');
select pg_temp.ok(tfd_cost_pending(:'s9'), 'whole SKU blocked while any unit has cost pending');

-- only a lot row may have no cost
select pg_temp.fails(format('insert into cost_layers (sku, unit_cost_cents, qty_in, qty_remaining) values (%L, null, 1, 1)', :'s9'), 'guard', '%cost pending%');

-- 0023's default weight survives this migration's rewrite of the lot check + confirm
select pg_temp.ok(pg_get_functiondef('tfd_line_check(receipt_lines)'::regprocedure) like '%tfd_default_weight%'
  and pg_get_functiondef('tfd_receipt_confirm(bigint)'::regprocedure) like '%tfd_default_weight%', 'category default weight still applied');

-- permissions
select pg_temp.ok(not has_function_privilege('anon', 'tfd_lot_cost_set(bigint, int, text)', 'execute'), 'anon can''t enter costs');
select pg_temp.ok(not has_function_privilege('authenticated', 'tfd_cost_pending(text)', 'execute'), 'helper not callable from the website');
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000b', false);
select pg_temp.fails(format('select tfd_lot_cost_set(%s, 100)', :l2), 'streamer can''t enter costs');
reset role;
select '0024 receiving substitutions PASSED';
