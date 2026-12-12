-- 0029 checks: extra units go to a channel (setting / per lot / per Update); bulk moves by lot, N, %. Synthetic data only.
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
select pg_temp.ok(tfd_split_data()->>'extra_to' = 'whatnot', 'default: extra units go to Whatnot');
select tfd_split_update(50, 50, '0029 test');
\set line '"color_code":"X","lens_size":"53","retail_cents":15000,"weight_oz":16,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-01","image_url":"https://example.com/x.png"'
-- lot 1 (default → Whatnot): 5 units → 3/2, a 1-of → 1/0
select tfd_receipt_create('Good Supplier', 'XTRA-1', '2026-12-12', ('[{"brand":"Xtraco","model":"X1","upc":"9290001","received_qty":5,"invoiced_qty":5,"unit_cost_cents":5000,' || :'line' || '},{"brand":"Otherco","model":"X2","upc":"9290002","received_qty":1,"invoiced_qty":1,"unit_cost_cents":5000,' || :'line' || '}]')::jsonb) as lot1 \gset
reset role; update receipt_lines set confirmed_new = true where receipt_id = :lot1; set role authenticated;
select tfd_receipt_confirm(:lot1);
reset role; select max(sku) filter (where model = 'X1') a, max(sku) filter (where model = 'X2') b from products where brand in ('Xtraco','Otherco') \gset
set role authenticated;
select pg_temp.ok(pg_temp.cnt(:'a') = '3/2/0' and pg_temp.cnt(:'b') = '1/0/0', 'extra unit to Whatnot: ' || pg_temp.cnt(:'a') || ' ' || pg_temp.cnt(:'b'));
-- setting → TikTok; lot 2 chooses Unassigned for itself; lot 3 follows the new default
select tfd_extra_set('tiktok');
select pg_temp.ok(tfd_split_data()->>'extra_to' = 'tiktok', 'setting switched to TikTok');
select pg_temp.ok(pg_temp.cnt(:'a') = '3/2/0', 'switching the setting doesn''t touch stock already placed');
select tfd_receipt_create('Good Supplier', 'XTRA-2', '2026-12-12', ('[{"brand":"Xtraco","model":"X1","upc":"9290001","received_qty":3,"invoiced_qty":3,"unit_cost_cents":5000,' || :'line' || '}]')::jsonb) as lot2 \gset
select tfd_lot_match_all(:lot2);
select tfd_lot_extra_set(:lot2, 'unassigned');
select tfd_receipt_confirm(:lot2);
select pg_temp.ok(pg_temp.cnt(:'a') = '4/3/1', 'lot chose Unassigned for its extra unit: ' || pg_temp.cnt(:'a'));
select pg_temp.fails(format('select tfd_lot_extra_set(%s, ''whatnot'')', :lot2), 'confirmed lot can''t change', '%already confirmed%');
select tfd_receipt_create('Other Supplier', 'XTRA-3', '2026-12-12', ('[{"brand":"Xtraco","model":"X1","upc":"9290001","received_qty":1,"invoiced_qty":1,"unit_cost_cents":4000,' || :'line' || '}]')::jsonb) as lot3 \gset
select tfd_lot_match_all(:lot3);
select tfd_receipt_confirm(:lot3);
select pg_temp.ok(pg_temp.cnt(:'a') = '4/4/1', 'next lot follows the TikTok default: ' || pg_temp.cnt(:'a'));
-- Update asks where extras go (default = setting); 10 units 50/50 has none, 9 does
select tfd_split_update(50, 50);
select pg_temp.ok(pg_temp.cnt(:'a') = '4/5/0', 'Update 50/50 of 9, extra to TikTok (setting): ' || pg_temp.cnt(:'a'));
select pg_temp.ok((tfd_split_update(70, 20, null, false, 'whatnot'))->>'extra_to' = 'whatnot', 'Update with its own choice');
select pg_temp.ok(pg_temp.cnt(:'a') = '8/1/0' and pg_temp.cnt(:'b') = '1/0/0', '70/20 of 9 → 6/1, the 2 extra to Whatnot; 1-of to Whatnot: ' || pg_temp.cnt(:'a') || ' ' || pg_temp.cnt(:'b'));
select pg_temp.ok(tfd_split_data()->>'extra_to' = 'tiktok', 'Update''s choice didn''t change the setting');
select tfd_split_update(50, 50, null, false, 'unassigned');
select pg_temp.ok(pg_temp.cnt(:'b') = '0/0/1', 'Update with Unassigned chosen: ' || pg_temp.cnt(:'b'));
select pg_temp.fails('select tfd_split_update(50, 50, null, false, ''ebay'')', 'bad choice refused', '%Pick where extra units go%');

-- rows know lots + suppliers
select pg_temp.ok((pg_temp.row(:'a')->'lots'->>(:lot2)::text)::int = 3 and pg_temp.row(:'a')->'suppliers' ? 'Other Supplier', 'row lists lots (units left) and suppliers');
select pg_temp.ok(jsonb_array_length(tfd_split_data()->'lots') >= 3, 'page lists confirmed lots');

-- bulk moves (A is 4/4/1, B 0/0/1)
select tfd_split_move(array[:'a', :'b'], 'tiktok');
select pg_temp.ok(pg_temp.cnt(:'a') = '0/9/0' and pg_temp.cnt(:'b') = '0/1/0', 'all → TikTok: ' || pg_temp.cnt(:'a') || ' ' || pg_temp.cnt(:'b'));
select tfd_split_move(array[:'a'], 'whatnot', 'any', 'n', 2);
select pg_temp.ok(pg_temp.cnt(:'a') = '2/7/0', '2 per SKU → Whatnot: ' || pg_temp.cnt(:'a'));
select tfd_split_move(array[:'a'], 'unassigned', 'tiktok', 'pct', 50);
select pg_temp.ok(pg_temp.cnt(:'a') = '2/3/4', '50% of on hand (4) TikTok → Unassigned: ' || pg_temp.cnt(:'a'));
select tfd_split_move(array[:'a'], 'whatnot', 'any', 'lot', null, :lot2);
select pg_temp.ok(pg_temp.cnt(:'a') = '3/3/3', 'lot 2 (3 left; Whatnot already has 2, so 1 moves)''s 3 units → Whatnot, Unassigned first: ' || pg_temp.cnt(:'a'));
select pg_temp.ok(jsonb_array_length(tfd_split_move(array[:'a'], 'whatnot', 'unassigned', 'n', 9)->'short') = 1 and pg_temp.cnt(:'a') = '6/3/0', 'asking for more than there is moves what exists and reports short: ' || pg_temp.cnt(:'a'));
select pg_temp.fails(format('select tfd_split_move(array[%L], ''whatnot'', ''whatnot'')', :'a'), 'from = to refused', '%same%');
select pg_temp.fails(format('select tfd_split_move(array[%L], ''whatnot'', ''any'', ''pct'', 150)', :'a'), 'over 100%% refused', '%over 100%');

-- held units never move: a live TikTok show holds 2
select tfd_show_save(null, format('{"type":"live","platform":"tiktok","name":"TT 0029","people":[{"profile_id":%s,"role":"streamer","hourly_cents":3000,"commission_bp":100}]}', :ally)::jsonb) as tt \gset
select tfd_scan(:tt, :'a'); select tfd_scan(:tt, :'a');
select tfd_split_move(array[:'a'], 'whatnot', 'tiktok');
select pg_temp.ok(pg_temp.cnt(:'a') = '7/2/0', 'held 2 stay on TikTok: ' || pg_temp.cnt(:'a'));
select tfd_show_end(:tt, 'SHOW OVER');

reset role;
select pg_temp.ok(not has_function_privilege('anon', 'tfd_split_move(text[],text,text,text,int,bigint,text,boolean)', 'execute')
  and has_function_privilege('authenticated', 'tfd_split_move(text[],text,text,text,int,bigint,text,boolean)', 'execute')
  and has_function_privilege('authenticated', 'tfd_extra_set(text,text)', 'execute') and not has_function_privilege('anon', 'tfd_lot_extra_set(bigint,text)', 'execute')
  and not has_function_privilege('authenticated', 'tfd_split_calc(int,int,int,text)', 'execute'), 'grants');
update shows set status = 'ended', ended_at = now() where id = :tt;
select 'ALL 0029 CHECKS PASSED';
