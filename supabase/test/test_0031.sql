-- 0031 checks: bug-hunt fixes. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
create or replace function pg_temp.cnt(k text) returns text language sql security definer as
  $$ select tfd_on_hand(k) || '|' || tfd_bucket(k, 'whatnot') || '/' || tfd_bucket(k, 'tiktok') || '/' || (tfd_on_hand(k) - tfd_bucket(k, 'whatnot') - tfd_bucket(k, 'tiktok')) $$;
grant execute on function pg_temp.cnt(text) to authenticated;
reset role;
select id as ally from profiles where username = 'ally' \gset
update shows set status = 'ended', ended_at = now() where status in ('live','setup');
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_split_update(50, 50, '0031 test', true, 'whatnot', false);
select tfd_extra_set('whatnot');
\set line '"color_code":"H","lens_size":"53","retail_cents":15000,"weight_oz":16,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-01","image_url":"https://example.com/h.png"'

-- 1. unconfirm after a move: Whatnot + TikTok never exceed what's on hand
select tfd_receipt_create('Hunt Supplier', 'HUNT-1', '2026-12-12', ('[{"brand":"Huntco","model":"H1","upc":"9310001","received_qty":4,"invoiced_qty":4,"unit_cost_cents":5000,' || :'line' || '}]')::jsonb) as lot1 \gset
reset role; update receipt_lines set confirmed_new = true where receipt_id = :lot1; set role authenticated;
select tfd_receipt_confirm(:lot1);
reset role; select max(sku) a from products where brand = 'Huntco' and model = 'H1' \gset
set role authenticated;
select tfd_receipt_create('Hunt Supplier', 'HUNT-2', '2026-12-12', ('[{"brand":"Huntco","model":"H1","upc":"9310001","received_qty":4,"invoiced_qty":4,"unit_cost_cents":5000,' || :'line' || '}]')::jsonb) as lot2 \gset
select tfd_lot_match_all(:lot2);
select tfd_receipt_confirm(:lot2);
select pg_temp.ok(pg_temp.cnt(:'a') = '8|4/4/0', 'start 8 = 4/4/0: ' || pg_temp.cnt(:'a'));
select tfd_split_move(array[:'a'], 'whatnot');
select pg_temp.ok(pg_temp.cnt(:'a') = '8|8/0/0', 'all moved to Whatnot: ' || pg_temp.cnt(:'a'));
select tfd_lot_unconfirm(:lot2, 'wrong count');
select pg_temp.ok(pg_temp.cnt(:'a') = '4|4/0/0', 'unconfirm trims Whatnot to what''s left (was 6/0/-2 before 0031): ' || pg_temp.cnt(:'a'));

-- 2. a streamer never gets the show's money totals
select tfd_show_save(null, format('{"type":"live","platform":"tiktok","name":"Hunt T","people":[{"profile_id":%s,"role":"streamer","hourly_cents":3000,"commission_bp":100}]}', :ally)::jsonb) as s \gset
reset role; update shows set totals = '{"cost_cents":1234,"profit_cents":99}', ad_spend_cents = 500 where id = :s; set role authenticated;
select pg_temp.ok(tfd_show(:s) ? 'totals', 'admin still gets totals');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000b', false);
select pg_temp.ok(not (tfd_show(:s) ? 'totals') and not (tfd_show(:s) ? 'ad_spend_cents'), 'streamer: no totals, no ad spend');
select pg_temp.ok(tfd_show(:s)::text !~ 'cost_cents|profit_cents', 'streamer payload has no cost or profit');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
reset role; update shows set totals = null, ad_spend_cents = 0 where id = :s; set role authenticated;

-- 3 + 4. returns: $0 order doesn't crash; a restock goes back to the platform it sold on
select tfd_split_set(:'a', 2, 2);
select tfd_scan(:s, :'a'); select tfd_scan(:s, :'a');
select tfd_show_end(:s, 'SHOW OVER');
select tfd_show_import(:s, 'hunt.csv', null, jsonb_build_array(
  jsonb_build_object('line',1,'order_id','H1','product_name','Part 1','part',1,'pull_no',1,'sale_cents',6000,'ship_cents',0,'tracking','HT1','package_key','HT1','buyer','h1'),
  jsonb_build_object('line',2,'order_id','H2','product_name','Part 1','part',1,'pull_no',2,'sale_cents',0,'ship_cents',0,'tracking','HT2','package_key','HT2','buyer','h2')));
select tfd_show_hours_save(:s, now() - interval '1 hour', now() + interval '1 minute', '[]');
select tfd_show_finalize(:s);
select pg_temp.ok(pg_temp.cnt(:'a') = '2|2/0/0', 'two sold off TikTok: ' || pg_temp.cnt(:'a'));
reset role; update packages set status = 'packed' where show_id = :s;
select id as h1 from show_orders where order_id = 'H1' and show_id = :s \gset
select id as h2 from show_orders where order_id = 'H2' and show_id = :s \gset
set role authenticated;
select tfd_return_create(:h1, 'restock');
select pg_temp.ok(pg_temp.cnt(:'a') = '3|2/1/0', 'restocked return goes back to TikTok, not Unassigned: ' || pg_temp.cnt(:'a'));
select pg_temp.ok((tfd_return_create(:h2, 'defective')->>'ok')::boolean, '$0 order can be returned');
reset role;
select pg_temp.ok((select count(*) from ledger_entries where return_id in (select id from returns where show_order_id = :h2)) = 0, 'no $0 refund line');
set role authenticated;

-- 7. Dashboard: returns come off Net profit (restock: refund − fee back − cost back on the shelf; defective $0 order: nothing)
reset role; select (refund_cents - fee_back_cents - cost_cents) as rl from returns where show_order_id = :h1 \gset
set role authenticated;
select set_config('x.d', tfd_dashboard(jsonb_build_object('shows', jsonb_build_array(:s)))::text, false);
select pg_temp.ok((current_setting('x.d')::jsonb->'totals'->>'refunds')::int = 2 and (current_setting('x.d')::jsonb->'totals'->>'returns_cost_cents')::int = :rl,
  'dashboard counts the returns and their cost: ' || (current_setting('x.d')::jsonb->'totals')::text);
select pg_temp.ok((current_setting('x.d')::jsonb->'totals'->>'net_profit_cents')::numeric = (current_setting('x.d')::jsonb->'totals'->>'item_profit_cents')::numeric
  - (current_setting('x.d')::jsonb->'totals'->>'hourly_pay_cents')::numeric - (current_setting('x.d')::jsonb->'totals'->>'ad_spend_cents')::numeric
  - (current_setting('x.d')::jsonb->'totals'->>'giveaway_cost_cents')::numeric - :rl, 'net profit takes the return off');

-- 4. count correction (+units) follows "Extra units go to"
select tfd_adjust(:'a', 'in', 2, 'count correction', null, true);
select pg_temp.ok(pg_temp.cnt(:'a') = '5|4/1/0', 'adjust in → Whatnot (the extra-units setting): ' || pg_temp.cnt(:'a'));
select tfd_extra_set('unassigned');
select tfd_adjust(:'a', 'in', 1, 'count correction', null, true);
select pg_temp.ok(pg_temp.cnt(:'a') = '6|4/1/1', 'setting Unassigned → stays Unassigned: ' || pg_temp.cnt(:'a'));
select tfd_extra_set('whatnot');

-- 5. brand rules ignore case, spaces, punctuation
select tfd_split_rule_set('Hunt Co', 0, 100);
select tfd_receipt_create('Hunt Supplier', 'HUNT-3', '2026-12-12', ('[{"brand":"HUNT-CO ","model":"H9","upc":"9310009","received_qty":3,"invoiced_qty":3,"unit_cost_cents":5000,' || :'line' || '}]')::jsonb) as lot3 \gset
reset role; update receipt_lines set confirmed_new = true where receipt_id = :lot3; set role authenticated;
select tfd_receipt_confirm(:lot3);
reset role; select max(sku) b from products where model = 'H9' \gset
set role authenticated;
select pg_temp.ok(pg_temp.cnt(:'b') = '3|0/3/0', '"Hunt Co" rule applies to "HUNT-CO ": ' || pg_temp.cnt(:'b'));
select pg_temp.ok((select (x->>'skus')::int from jsonb_array_elements(tfd_split_rules()) x where x->>'brand' = 'Hunt Co') = 2, 'rule counts its SKUs (Huntco + HUNT-CO)');
select tfd_split_rule_set('hunt co', null, null);

-- 6. grants
reset role;
select pg_temp.ok(not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname like 'tfd\_%'
  and has_function_privilege('anon', p.oid, 'execute')), 'anon can''t run any tfd_* function: ' || coalesce((select string_agg(p.proname, ', ') from pg_proc p join pg_namespace n on n.oid = p.pronamespace
  where n.nspname = 'public' and p.proname like 'tfd\_%' and has_function_privilege('anon', p.oid, 'execute')), ''));
select pg_temp.ok(has_function_privilege('authenticated', 'tfd_ledger(date,date)', 'execute') and has_function_privilege('authenticated', 'tfd_show(bigint)', 'execute')
  and not has_function_privilege('authenticated', 'tfd_brand_key(text)', 'execute'), 'authenticated grants');
select 'ALL 0031 CHECKS PASSED';
