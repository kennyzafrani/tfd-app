-- 0022 checks: Framedrop Bundles, Whatnot listings matched by SKU, Whatnot export = Whatnot's share. Synthetic data only.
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
select tfd_set_setting('platform.whatnot', '{"label":"Whatnot","pct_sale_bp":490,"pct_ship_bp":0,"fixed_cents":30,"typical_ship_cents":0}'::jsonb, null, 'test');
select tfd_split_update(50, 50, 'bundle test');

-- three frames with different MSRPs
select tfd_receipt_create('Designer Eyes', 'BUN-1', '2026-12-11', '[
  {"brand":"Bunco","model":"B1","color_name":"Black","lens_size":"50","upc":"7300001","received_qty":4,"invoiced_qty":4,"unit_cost_cents":4000,"retail_cents":10000,"weight_oz":16,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-01"},
  {"brand":"Bunco","model":"B2","color_name":"Black","lens_size":"50","upc":"7300002","received_qty":4,"invoiced_qty":4,"unit_cost_cents":6000,"retail_cents":20000,"weight_oz":16,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-01"},
  {"brand":"Bunco","model":"B3","color_name":"Black","lens_size":"50","upc":"7300003","received_qty":5,"invoiced_qty":5,"unit_cost_cents":3000,"retail_cents":10000,"weight_oz":16,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-01"}]'::jsonb) as lot \gset
reset role; update receipt_lines set confirmed_new = true where receipt_id = :lot; set role authenticated;
select tfd_receipt_confirm(:lot);
reset role;
select max(sku) filter (where model = 'B1') b1, max(sku) filter (where model = 'B2') b2, max(sku) filter (where model = 'B3') b3 from products where brand = 'Bunco' \gset
set role authenticated;

-- export: only Whatnot's share (4 → 2, 5 → 2)
select pg_temp.ok((select (x->>'qty')::int from jsonb_array_elements(tfd_whatnot_export(null)->'rows') x where x->>'sku' = :'b3') = 2, 'Whatnot export lists Whatnot''s share only (2 of 5)');
select pg_temp.ok((select (x->>'qty')::int from jsonb_array_elements(tfd_whatnot_export(null, true)->'rows') x where x->>'sku' = :'b3') = 5, 'an All-inventory export lists every available unit (5)');

-- a Whatnot listings show
select tfd_show_save(null, format('{"type":"listed","platform":"whatnot","name":"WN listings","people":[{"profile_id":%s,"role":"streamer","hourly_cents":3000,"commission_bp":100}]}', :ally)::jsonb) as s \gset
select pg_temp.fails(format('select tfd_bundle_scan(%s, %L)', :s, :'b1'), 'no bundle open', '%No bundle is open%');
select pg_temp.ok((tfd_bundle_start(:s)->>'bundle_no')::int = 1, 'Bundle #1 opened');
select pg_temp.fails(format('select tfd_bundle_start(%s)', :s), 'one open bundle at a time', '%still open%');
select tfd_bundle_scan(:s, :'b1'); select tfd_bundle_scan(:s, :'b2'); select tfd_bundle_scan(:s, :'b3');
select pg_temp.ok((tfd_bundle_close(:s)->>'items')::int = 3, 'Bundle #1 closed with 3 frames');
-- bundle #2 (will fail payment) and an empty open/close that doesn't burn a number
select tfd_bundle_start(:s); select tfd_bundle_close(:s);
select pg_temp.ok((tfd_bundle_start(:s)->>'bundle_no')::int = 2, 'an empty bundle doesn''t use up a number');
select tfd_bundle_scan(:s, :'b1');
select tfd_bundle_scan(:s, :'b3');
select tfd_pull_undo_last(:s);
select tfd_bundle_close(:s);
reset role;
select pg_temp.ok((select count(*) from pulls where show_id = :s and kind = 'bundle' and bundle_no = 2 and status = 'held') = 1, 'undo removed the last bundle scan');
set role authenticated;
select tfd_show_end(:s, 'SHOW OVER');

-- Whatnot show report: bundle #1 ($90), a listing sold by SKU (no win recorded), bundle #2 failed, an unknown bundle #7
select tfd_show_import(:s, 'wn.csv', null, jsonb_build_array(
  jsonb_build_object('line',1,'order_id','WB1','product_name','Framedrop Bundle #1','pull_no',1,'sale_cents',9000,'tracking','TB1','package_key','TB1','buyer','bunbuyer'),
  jsonb_build_object('line',2,'order_id','WL1','product_name','Bunco B3','sku',:'b3','sale_cents',5000,'tracking','TB1','package_key','TB1','buyer','bunbuyer'),
  jsonb_build_object('line',3,'order_id','WB2','status','failed','product_name','Framedrop Bundle #2','pull_no',2,'sale_cents',7000),
  jsonb_build_object('line',4,'order_id','WB7','product_name','Framedrop Bundle #7','pull_no',7,'sale_cents',6000,'tracking','TB7','package_key','TB7')));
reset role;
select pg_temp.ok((select count(*) from show_orders where show_id = :s and order_id = 'WB1' and state = 'matched') = 3, 'bundle #1 → 3 order lines');
select pg_temp.ok((select array_agg(sale_cents order by bundle_part) from show_orders where show_id = :s and order_id = 'WB1') = array[2769, 4154, 2077], 'sale $90 split by cost 40/60/30: ' || (select array_agg(sale_cents order by bundle_part)::text from show_orders where show_id = :s and order_id = 'WB1'));
select pg_temp.ok((select state = 'matched' and match_how = 'auto' from show_orders where order_id = 'WL1'), 'listing sold by SKU matched automatically');
select pg_temp.ok((select problem from show_orders where order_id = 'WB7') = 'no_bundle', 'unknown bundle flagged');
select pg_temp.ok((select status from pulls where show_id = :s and kind = 'bundle' and bundle_no = 2 and status <> 'void') = 'released', 'failed bundle: its frame goes back to stock');
select id as wb1b from show_orders where order_id = 'WB1' and bundle_part = 2 \gset
select id as wb7 from show_orders where order_id = 'WB7' \gset
set role authenticated;
select set_config('x.rv', tfd_show_review(:s)::text, false);
reset role;
select pg_temp.ok((select count(*) from jsonb_array_elements(current_setting('x.rv')::jsonb->'orders') x where x->>'order_id' = 'WB1' and (x->>'below_floor')::boolean
    and (x->>'bundle_sale_cents')::int = 9000 and (x->>'bundle_floor_cents')::int = (select sum(floor_cents) from pulls where show_id = :s and kind = 'bundle' and bundle_no = 1 and status = 'held')) = 3,
  'bundle checked as one sale ($90) against its combined floor');
select pg_temp.ok((current_setting('x.rv')::jsonb->'totals'->>'below_floor')::int = 1, 'below-floor bundle counted once: ' || (current_setting('x.rv')::jsonb->'totals'->>'below_floor'));
set role authenticated;
select pg_temp.fails(format('select tfd_order_resolve(%s, ''unmatch'')', :wb1b), 'bundle lines can''t be fixed one by one', '%Framedrop Bundle%');
select tfd_order_resolve(:wb7, 'ignore', null, null, 'test');
select tfd_show_hours_save(:s, now() - interval '1 hour', now() + interval '1 minute', '[]');
select tfd_show_finalize(:s);
reset role;
select pg_temp.ok((select array_agg(fee_cents order by bundle_part) from show_orders where order_id = 'WB1') = array[round(2769 * 0.049 + 30)::int, round(4154 * 0.049)::int, round(2077 * 0.049)::int], 'fixed $0.30 fee once per bundle: ' || (select array_agg(fee_cents order by bundle_part)::text from show_orders where order_id = 'WB1'));
select pg_temp.ok((select sum(cost_cents) from show_orders where order_id = 'WB1') = 4000 + 6000 + 3000, 'bundle cost = its frames'' costs');
select pg_temp.ok((select count(*) from packages where show_id = :s) = 1, 'bundle + listing on one tracking = 1 package');
select pg_temp.ok((select count(*) from show_orders o join packages p on p.id = o.package_id where p.show_id = :s) = 4, 'package holds 4 frames');
select 'ALL 0022 CHECKS PASSED';
