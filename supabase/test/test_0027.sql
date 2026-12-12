-- 0027 checks: platform inventory can change while a show is live, with guards. Synthetic data only.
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
select tfd_split_update(50, 50, '0027 test');
\set line '"brand":"Liveco","color_code":"L","lens_size":"52","retail_cents":15000,"weight_oz":16,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-01","image_url":"https://example.com/l.png"'
select tfd_receipt_create('Designer Eyes', 'LIVE-1', '2026-12-12', ('[{"model":"L1","upc":"9270001","received_qty":6,"invoiced_qty":6,"unit_cost_cents":5000,' || :'line' || '},{"model":"L2","upc":"9270002","received_qty":4,"invoiced_qty":4,"unit_cost_cents":9000,' || :'line' || '}]')::jsonb) as lot1 \gset
reset role; update receipt_lines set confirmed_new = true where receipt_id = :lot1; set role authenticated;
select tfd_receipt_confirm(:lot1);
reset role; select max(sku) filter (where model = 'L1') a, max(sku) filter (where model = 'L2') b from products where brand = 'Liveco' \gset
set role authenticated;
select pg_temp.ok(pg_temp.cnt(:'a') = '3/3/0' and pg_temp.cnt(:'b') = '2/2/0', 'start 3/3/0 and 2/2/0');

-- a Whatnot live-mapping show goes live and holds 2 of A
select tfd_show_save(null, format('{"type":"live","platform":"whatnot","name":"WN live","people":[{"profile_id":%s,"role":"streamer","hourly_cents":3000,"commission_bp":100}]}', :ally)::jsonb) as wn \gset
select tfd_scan(:wn, :'a'); select tfd_scan(:wn, :'a');
select pg_temp.ok((tfd_split_data()->'live'->>'whatnot')::boolean, 'Whatnot is live');

-- new stock mid-show splits straight away (Whatnot's share included)
select tfd_receipt_create('Designer Eyes', 'LIVE-2', '2026-12-12', ('[{"model":"L1","upc":"9270001","received_qty":4,"invoiced_qty":4,"unit_cost_cents":5000,' || :'line' || '}]')::jsonb) as lot2 \gset
select tfd_lot_match_all(:lot2);
select tfd_receipt_confirm(:lot2);
select pg_temp.ok(pg_temp.cnt(:'a') = '5/5/0', 'lot mid-show goes 2/2 straight onto the platforms: ' || pg_temp.cnt(:'a'));
select pg_temp.ok((select (x->>'available')::int from jsonb_array_elements(tfd_show_catalog(:wn)->'items') x where x->>'sku' = :'a') = 3, 'live screen sees 3 left (5 − 2 held)');

-- moves while live: TikTok → Whatnot, and Whatnot → TikTok down to (not below) the held 2
select tfd_split_set(:'a', 8, 2, 'more for the live show');
select pg_temp.ok(pg_temp.cnt(:'a') = '8/2/0', 'moved onto live Whatnot: ' || pg_temp.cnt(:'a'));
select pg_temp.fails(format('select tfd_split_set(%L, 1, 9)', :'a'), 'never below held units', '%holding 2%');
select tfd_split_set(:'a', 2, 8);
select pg_temp.ok(pg_temp.cnt(:'a') = '2/8/0', 'moved off live Whatnot down to the held 2 (no listing, no confirm): ' || pg_temp.cnt(:'a'));

-- Update while live: the 2 held stay Whatnot's, the free 8 split 100/0
select tfd_split_set(:'b', 0, 0);
select pg_temp.ok((tfd_split_update(100, 0, 'whatnot only'))->>'ok' = 'true', 'Update works while live');
select pg_temp.ok(pg_temp.cnt(:'a') = '10/0/0' and pg_temp.cnt(:'b') = '4/0/0', 'Update 100/0 mid-show: ' || pg_temp.cnt(:'a') || ' ' || pg_temp.cnt(:'b'));
select tfd_split_update(50, 50);
select pg_temp.ok(pg_temp.cnt(:'a') = '6/4/0', 'Update 50/50 mid-show keeps the 2 held on Whatnot (2 + 4 / 4): ' || pg_temp.cnt(:'a'));
-- Unassigned → live Whatnot
select tfd_split_set(:'b', 1, 1);
select pg_temp.ok((tfd_split_assign(array[:'b'], 'whatnot')->>'units')::int = 2, 'Unassigned → live Whatnot works');
select pg_temp.ok(pg_temp.cnt(:'b') = '3/1/0', 'B now 3/1/0: ' || pg_temp.cnt(:'b'));
select tfd_show_end(:wn, 'SHOW OVER');

-- a live Whatnot listings show that exported B: lowering Whatnot below the listing needs a confirm
select tfd_split_set(:'b', 4, 0);
select tfd_show_save(null, format('{"type":"listed","platform":"whatnot","name":"WN listings","people":[{"profile_id":%s,"role":"streamer","hourly_cents":3000,"commission_bp":100}]}', :ally)::jsonb) as ls \gset
reset role; update shows set status = 'live' where id = :ls; set role authenticated;
select tfd_show_export(:ls, true);
reset role; select pg_temp.ok((select (export_qty->>:'b')::int from shows where id = :ls) = 4, 'listing exported 4 of B'); set role authenticated;
select pg_temp.ok((tfd_split_set(:'b', 2, 2)->>'needs_confirm')::boolean, 'moving units off a live Whatnot listing asks first');
select pg_temp.ok(pg_temp.cnt(:'b') = '4/0/0', 'nothing moved without the confirm: ' || pg_temp.cnt(:'b'));
select pg_temp.ok((select (x->>'listed')::int from jsonb_array_elements(tfd_split_set(:'b', 2, 2)->'warnings') x) = 4, 'warning says 4 are listed');
select tfd_split_set(:'b', 2, 2, 'lowered on Whatnot first', true);
select pg_temp.ok(pg_temp.cnt(:'b') = '2/2/0', 'confirmed move: ' || pg_temp.cnt(:'b'));
select pg_temp.ok((tfd_split_update(50, 50)->>'ok')::boolean, 'Update that doesn''t lower the listing needs no confirm');
select pg_temp.ok((tfd_split_update(0, 100)->>'needs_confirm')::boolean, 'Update that lowers a live listing asks first');
select pg_temp.ok(pg_temp.cnt(:'b') = '2/2/0' and (tfd_split_data()->'pct'->>'whatnot_pct')::int = 50, 'unconfirmed Update changed nothing');
select tfd_split_update(0, 100, null, true);
select pg_temp.ok(pg_temp.cnt(:'b') = '0/4/0', 'confirmed Update: ' || pg_temp.cnt(:'b'));
select tfd_split_set(:'b', 4, 0);
select pg_temp.ok(pg_temp.cnt(:'b') = '4/0/0', 'adding back onto a live listing needs no confirm');

-- permissions
reset role;
select pg_temp.ok(not has_function_privilege('anon', 'tfd_split_set(text,int,int,text,boolean)', 'execute') and not has_function_privilege('anon', 'tfd_split_update(int,int,text,boolean)', 'execute')
  and has_function_privilege('authenticated', 'tfd_split_set(text,int,int,text,boolean)', 'execute'), 'grants: authenticated only');
select pg_temp.ok(not has_function_privilege('authenticated', 'tfd_split_risk(text,text,int)', 'execute') and not has_function_privilege('authenticated', 'tfd_live_listed(text,text)', 'execute'), 'helpers not callable');
update shows set status = 'ended', ended_at = now() where id = :ls;
select 'ALL 0027 CHECKS PASSED';
