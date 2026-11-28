-- 0018 checks: platform inventories (Whatnot / TikTok / Unassigned). Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
create or replace function pg_temp.fails(sql text, m text, pattern text default '%') returns void language plpgsql as $$
begin execute sql; raise exception 'FAILED (expected an error): %', m;
exception when others then if sqlerrm like 'FAILED%' then raise; end if;
  if sqlerrm not like pattern then raise exception 'FAILED: % (wrong error: %)', m, sqlerrm; end if; end $$;
create or replace function pg_temp.row(k text) returns jsonb language sql as $$ select x from jsonb_array_elements(tfd_split_data()->'rows') x where x->>'sku' = k $$;
create or replace function pg_temp.cnt(k text) returns text language sql as $$ select coalesce((pg_temp.row(k)->>'whatnot') || '/' || (pg_temp.row(k)->>'tiktok') || '/' || (pg_temp.row(k)->>'unassigned'), '0/0/0') $$;

reset role;
select id as ally from profiles where username = 'ally' \gset
update shows set status = 'ended', ended_at = now() where status in ('live','setup');
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_split_update(50, 50, 'start');
select pg_temp.fails('select tfd_split_update(60, 50)', 'over 100% refused', '%more than 100%');

-- a lot: 10 / 3 / 1 units
select tfd_receipt_create('Designer Eyes', 'SPLIT-1', '2026-11-28', '[
  {"brand":"Splitco","model":"S1","color_code":"A","lens_size":"50","upc":"9100001","name":"Split A","received_qty":10,"invoiced_qty":10,"unit_cost_cents":5000,"retail_cents":15000,"weight_oz":16,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-01","image_url":"https://example.com/a.png"},
  {"brand":"Splitco","model":"S2","color_code":"B","lens_size":"50","upc":"9100002","name":"Split B","received_qty":3,"invoiced_qty":3,"unit_cost_cents":5000,"retail_cents":15000,"weight_oz":16,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-01","image_url":"https://example.com/a.png"},
  {"brand":"Splitco","model":"S3","color_code":"C","lens_size":"50","upc":"9100003","name":"Split C","received_qty":1,"invoiced_qty":1,"unit_cost_cents":5000,"retail_cents":15000,"weight_oz":16,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-01","image_url":"https://example.com/a.png"}]'::jsonb) as lot \gset
reset role; update receipt_lines set confirmed_new = true where receipt_id = :lot;
select string_agg(sku, ',') skus from products where brand = 'Splitco' \gset
set role authenticated;
select tfd_receipt_confirm(:lot);
reset role;
select max(sku) filter (where model = 'S1') a, max(sku) filter (where model = 'S2') b, max(sku) filter (where model = 'S3') c from products where brand = 'Splitco' \gset
set role authenticated;
select pg_temp.ok(pg_temp.cnt(:'a') = '5/5/0', '10 units split 5 / 5: ' || pg_temp.cnt(:'a'));
select pg_temp.ok(pg_temp.cnt(:'b') = '1/1/1', '3 units: 1 / 1, odd one Unassigned: ' || pg_temp.cnt(:'b'));
select pg_temp.ok(pg_temp.cnt(:'c') = '0/0/1', '1-of waits in Unassigned: ' || pg_temp.cnt(:'c'));

-- TikTok and Whatnot live at the same time
select tfd_show_save(null, format('{"type":"live","platform":"tiktok","name":"TT split","people":[{"profile_id":%s,"role":"streamer","hourly_cents":3000,"commission_bp":100}]}', :ally)::jsonb) as tt \gset
select tfd_show_save(null, format('{"type":"live","platform":"whatnot","name":"WN split","people":[{"profile_id":%s,"role":"streamer","hourly_cents":3000,"commission_bp":100}]}', :ally)::jsonb) as wn \gset
select pg_temp.ok((select (x->>'available')::int from jsonb_array_elements(tfd_show_catalog(:tt)->'items') x where x->>'sku' = :'a') = 5, 'TikTok live screen shows 5 left (its half)');
select tfd_scan(:tt, :'a') from generate_series(1, 5);
select pg_temp.ok((tfd_scan(:tt, :'a')->>'error') like 'None left in the TikTok inventory%', '6th TikTok pull refused: TikTok''s 5 are gone');
select pg_temp.ok((tfd_scan(:tt, :'c')->>'error') like 'None left in the TikTok inventory%', 'Unassigned 1-of can''t be run by a platform show');
select pg_temp.ok((select (x->>'available')::int from jsonb_array_elements(tfd_show_catalog(:wn)->'items') x where x->>'sku' = :'a') = 5, 'Whatnot still sees its 5 while TikTok is live');
select pg_temp.ok((tfd_scan(:wn, :'a')->>'ok')::boolean, 'Whatnot can pull its own');
select pg_temp.fails(format('select tfd_split_set(%L, 5, 4)', :'a'), 'no changes while live', '%is live%');
select pg_temp.fails('select tfd_split_update(50, 50)', 'no Update while live', '%A show is live%');
select pg_temp.fails(format('select tfd_split_assign(array[%L], ''tiktok'')', :'c'), 'no assigning to a live platform', '%is live%');
select pg_temp.fails(format('select tfd_show_stock_mode(%s, ''all'')', :tt), 'mode locked once pulled', '%already pulled%');

-- a lot that lands while both are live: the shares wait in Unassigned
select tfd_receipt_create('Designer Eyes', 'SPLIT-2', '2026-11-28', format('[{"map_sku":"%s","received_qty":4,"invoiced_qty":4,"unit_cost_cents":5200}]', :'a')::jsonb) as lot2 \gset
reset role; update receipt_lines set map_sku = :'a' where receipt_id = :lot2; set role authenticated;
select tfd_receipt_confirm(:lot2);
select pg_temp.ok(pg_temp.cnt(:'a') = '5/5/4', 'lot during live shows: new units wait in Unassigned: ' || pg_temp.cnt(:'a'));

-- finish TikTok: 4 sold, 1 failed payment
select tfd_show_end(:tt, 'SHOW OVER');
select tfd_show_import(:tt, 'tt.csv', null, (select jsonb_agg(jsonb_build_object('line', n, 'order_id', 'S' || n, 'product_name', 'Part 1', 'part', 1, 'pull_no', n, 'sale_cents', 9000, 'ship_cents', 0, 'tracking', 'TS' || n, 'package_key', 'TS' || n)) from generate_series(1, 4) n));
select pg_temp.ok(pg_temp.cnt(:'a') = '5/5/4', 'ended but not finalized: nothing moves yet');
select tfd_show_hours_save(:tt, now() - interval '1 hour', now() + interval '1 minute', '[]');
select tfd_show_finalize(:tt);
select pg_temp.ok(pg_temp.cnt(:'a') = '5/1/4', 'finalized: 4 sold leave TikTok, the failed one stays TikTok''s: ' || pg_temp.cnt(:'a'));
-- Whatnot still live: TikTok can be changed now, Whatnot can't
select tfd_split_assign(array[:'a', :'b'], 'tiktok');
select pg_temp.ok(pg_temp.cnt(:'a') = '5/5/0' and pg_temp.cnt(:'b') = '1/2/0', 'mass assign Unassigned → TikTok: ' || pg_temp.cnt(:'a') || ' ' || pg_temp.cnt(:'b'));
select pg_temp.fails(format('select tfd_split_set(%L, 0, 5)', :'a'), 'Whatnot below its held unit refused', '%Whatnot is live%');
select tfd_show_end(:wn, 'SHOW OVER');
select pg_temp.fails(format('select tfd_split_set(%L, 0, 5)', :'a'), 'can''t take Whatnot below what its show holds', '%holding 1%');
select tfd_split_set(:'a', 2, 7, 'move to TikTok');
select pg_temp.ok(pg_temp.cnt(:'a') = '2/7/1', 'individual move (1 left Unassigned): ' || pg_temp.cnt(:'a'));
select pg_temp.fails(format('select tfd_split_set(%L, 3, 8)', :'a'), 'can''t assign more than on hand', '%only 10 on hand%');

-- Update to 60 / 40 (Whatnot's 1 held unit stays Whatnot's)
select tfd_split_update(60, 40, 'more Whatnot');
select pg_temp.ok(pg_temp.cnt(:'a') = '6/3/1', 'Update 60/40 of the 9 free + Whatnot''s 1 held, odd one Unassigned: ' || pg_temp.cnt(:'a'));
select pg_temp.ok((tfd_split_data()->'pct'->>'whatnot_pct')::int = 60, 'split saved');

-- single-platform day: all inventory, sells TikTok's first, then Unassigned, then Whatnot's
select tfd_split_set(:'b', 0, 0, 'test');
select tfd_show_save(null, format('{"type":"live","platform":"tiktok","name":"TT all","people":[{"profile_id":%s,"role":"streamer","hourly_cents":3000,"commission_bp":100}]}', :ally)::jsonb) as ta \gset
select tfd_show_stock_mode(:ta, 'all');
select pg_temp.ok((tfd_scan(:ta, :'c')->>'ok')::boolean, 'all-inventory show can run an Unassigned 1-of');
select tfd_scan(:ta, :'b') from generate_series(1, 3);
select tfd_show_end(:ta, 'SHOW OVER');
select tfd_show_import(:ta, 'ta.csv', null, (select jsonb_agg(jsonb_build_object('line', n, 'order_id', 'A' || n, 'product_name', 'Part 1', 'part', 1, 'pull_no', n, 'sale_cents', 9000, 'ship_cents', 0, 'tracking', 'TA' || n, 'package_key', 'TA' || n)) from generate_series(1, 4) n));
select tfd_show_hours_save(:ta, now() - interval '1 hour', now() + interval '1 minute', '[]');
select tfd_show_finalize(:ta);
select pg_temp.ok(pg_temp.cnt(:'c') = '0/0/0' and pg_temp.cnt(:'b') = '0/0/0', 'all-inventory sales came out of Unassigned: ' || pg_temp.cnt(:'b') || ' ' || pg_temp.cnt(:'c'));

-- unfinalize puts TikTok's units back
select tfd_show_unfinalize(:tt, 'test');
select pg_temp.ok(pg_temp.cnt(:'a') = '6/7/1', 'unfinalize: 4 back to TikTok: ' || pg_temp.cnt(:'a'));
select tfd_show_finalize(:tt);

-- stock removed outside a show comes from Unassigned, then a platform
select tfd_adjust(:'a', 'out', 2, 'damaged', null, true);
select pg_temp.ok((pg_temp.row(:'a')->>'unassigned')::int >= 0, 'never over-assigned after removing stock: ' || pg_temp.cnt(:'a'));

-- packers can't see or change it
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ff', false);
select pg_temp.fails('select tfd_split_data()', 'packer cannot open', '%Admins only%');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
reset role;
select pg_temp.ok(exists (select 1 from activity_log where action = 'split_update') and exists (select 1 from activity_log where action = 'split_assign'), 'logged');
select 'ALL 0018 CHECKS PASSED';
