-- 0023 checks: default weight per category fills receiving. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
create or replace function pg_temp.fails(sql text, m text, pattern text default '%') returns void language plpgsql as $$
begin execute sql; raise exception 'FAILED (expected an error): %', m;
exception when others then if sqlerrm like 'FAILED%' then raise; end if;
  if sqlerrm not like pattern then raise exception 'FAILED: % (wrong error: %)', m, sqlerrm; end if; end $$;
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_set_setting('inventory', '{"required_fields":["received_qty","weight"],"show_suggest_max_units":5,"show_suggest_min_shows":8,"low_stock_default":2}');

-- an existing SKU in the category with no weight (to test "fill blank")
select tfd_receipt_create('Weights Co', 'W-0', '2026-12-12', '[{"brand":"Wco","model":"W0","color_code":"01","lens_size":"50","received_qty":1,"unit_cost_cents":1000,"category":"Wtest Shades","weight_oz":2}]'::jsonb) as lot0 \gset
reset role; update receipt_lines set confirmed_new = true where receipt_id = :lot0; set role authenticated;
select tfd_receipt_confirm(:lot0);
reset role; select sku as w0 from products where model = 'W0' \gset
update products set weight_oz = null where sku = :'w0'; set role authenticated;

-- no default yet: blank weight is a problem
select tfd_receipt_create('Weights Co', 'W-1', '2026-12-12', '[
  {"brand":"Wco","model":"W1","color_code":"01","lens_size":"52","received_qty":2,"unit_cost_cents":1500,"category":"wtest  shades"},
  {"brand":"Wco","model":"W2","color_code":"01","lens_size":"52","received_qty":1,"unit_cost_cents":1500,"category":"Wtest Shades","weight_oz":5.5},
  {"brand":"Wco","model":"W3","color_code":"01","lens_size":"52","received_qty":1,"unit_cost_cents":1500,"category":"Wtest Other"}]'::jsonb) as lot \gset
reset role; update receipt_lines set confirmed_new = true where receipt_id = :lot; set role authenticated;
select pg_temp.ok((select count(*) from jsonb_array_elements_text(tfd_receipt(:lot)->'issues') x where x like '%Weight is required%') = 2, 'blank weights flagged with no default');

-- set the default (case/space-insensitive), fill the blank SKU
select pg_temp.ok((tfd_category_weight_set('Wtest Shades', 4, true)->>'filled')::int = 1, 'fill blank: 1 SKU');
reset role;
select pg_temp.ok((select weight_oz from products where sku = :'w0') = 4, 'blank SKU filled with 4');
select pg_temp.ok(exists (select 1 from activity_log where action = 'category_weight' and summary like '%none → 4.00 oz%'), 'logged');
set role authenticated;
select pg_temp.ok((select x->>'weight_oz' from jsonb_array_elements(tfd_category_weights()) x where x->>'category' = 'Wtest Shades') = '4.00', 'listed with weight');
select pg_temp.ok(exists (select 1 from jsonb_array_elements(tfd_category_weights()) x where x->>'category' = 'Wtest Other' and x->'weight_oz' = 'null'), 'category in use without default listed');

select pg_temp.ok((select count(*) from jsonb_array_elements_text(tfd_receipt(:lot)->'issues') x where x like '%Weight is required%') = 1, 'only the row with no default is still flagged');
select pg_temp.ok((select (x->'check'->>'default_weight_oz')::numeric from jsonb_array_elements(tfd_receipt(:lot)->'lines') x where x->>'model' = 'W1') = 4, 'row shows the default');
select tfd_category_weight_set('Wtest Other', 3.25);
select tfd_receipt_confirm(:lot);
reset role;
select pg_temp.ok((select weight_oz from products where model = 'W1') = 4, 'new SKU got category default');
select pg_temp.ok((select weight_oz from products where model = 'W2') = 5.5, 'typed weight wins');
select pg_temp.ok((select weight_oz from products where model = 'W3') = 3.25, 'second category default');
select pg_temp.ok((select weight_oz from receipt_lines where receipt_id = :lot and line_no = 1) is null, 'lot row itself is untouched');

-- an existing SKU with no weight gets the default when it comes in again; one with a weight keeps it
update products set weight_oz = null where model = 'W1'; set role authenticated;
select tfd_receipt_create('Weights Co', 'W-2', '2026-12-12', '[
  {"brand":"Wco","model":"W1","color_code":"01","lens_size":"52","received_qty":1,"unit_cost_cents":1500},
  {"brand":"Wco","model":"W2","color_code":"01","lens_size":"52","received_qty":1,"unit_cost_cents":1500}]'::jsonb) as lot2 \gset
select tfd_receipt_confirm(:lot2);
reset role;
select pg_temp.ok((select weight_oz from products where model = 'W1') = 4, 'existing SKU with no weight filled');
select pg_temp.ok((select weight_oz from products where model = 'W2') = 5.5, 'existing weight kept');
set role authenticated;

-- clearing, bad input, permissions
select pg_temp.ok((tfd_category_weight_set('Wtest Other', 3.25)->>'unchanged') = 'true', 'same value = unchanged');
select tfd_category_weight_set('wtest other', null);
reset role; select pg_temp.ok(not exists (select 1 from category_weights where category = 'Wtest Other'), 'cleared'); set role authenticated;
select pg_temp.fails('select tfd_category_weight_set(''Wtest Shades'', 0)', 'zero weight', '%more than 0%');
select pg_temp.fails('select tfd_category_weight_set('' '', 4)', 'blank category', '%Pick a category%');
select pg_temp.fails('select tfd_default_weight(''Wtest Shades'')', 'helper not callable from the website', '%permission denied%');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ff', false);
select pg_temp.fails('select tfd_category_weight_set(''Wtest Shades'', 9)', 'packer cannot', '%Admins only%');
select pg_temp.fails('select tfd_category_weights()', 'packer cannot list', '%Admins only%');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_set_setting('inventory', '{"required_fields":["received_qty"],"show_suggest_max_units":5,"show_suggest_min_shows":8,"low_stock_default":2}');
select 'ALL 0023 CHECKS PASSED';
