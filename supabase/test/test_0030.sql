-- 0030 checks: "send this lot to" + brand rules (new lots and Update follow them). Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
create or replace function pg_temp.fails(sql text, m text, pattern text default '%') returns void language plpgsql as $$
begin execute sql; raise exception 'FAILED (expected an error): %', m;
exception when others then if sqlerrm like 'FAILED%' then raise; end if;
  if sqlerrm not like pattern then raise exception 'FAILED: % (wrong error: %)', m, sqlerrm; end if; end $$;
create or replace function pg_temp.row(k text) returns jsonb language sql as $$ select x from jsonb_array_elements(tfd_split_data()->'rows') x where x->>'sku' = k $$;
create or replace function pg_temp.cnt(k text) returns text language sql as $$ select coalesce((pg_temp.row(k)->>'whatnot') || '/' || (pg_temp.row(k)->>'tiktok') || '/' || (pg_temp.row(k)->>'unassigned'), '0/0/0') $$;
reset role;
update shows set status = 'ended', ended_at = now() where status in ('live','setup');
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_split_update(50, 50, '0030 test', false, 'whatnot', false);
select tfd_extra_set('whatnot');
\set line '"color_code":"R","lens_size":"54","retail_cents":15000,"weight_oz":16,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-01","image_url":"https://example.com/r.png"'
-- brand rule: Ruleco → all TikTok
select tfd_split_rule_set(' Ruleco ', 0, 100);
select pg_temp.ok((select x->>'brand' from jsonb_array_elements(tfd_split_rules()) x where x->>'brand' = 'Ruleco') = 'Ruleco', 'rule saved (trimmed)');
select pg_temp.fails('select tfd_split_rule_set(''Ruleco'', 70, 40)', 'over 100%% refused', '%more than 100%');
-- lot 1: Ruleco (rule → TikTok) + Plainco (no rule → 50/50)
select tfd_receipt_create('Rule Supplier', 'RULE-1', '2026-12-12', ('[{"brand":"Ruleco","model":"R1","upc":"9300001","received_qty":4,"invoiced_qty":4,"unit_cost_cents":5000,' || :'line' || '},{"brand":"Plainco","model":"P1","upc":"9300002","received_qty":4,"invoiced_qty":4,"unit_cost_cents":5000,' || :'line' || '}]')::jsonb) as lot1 \gset
reset role; update receipt_lines set confirmed_new = true where receipt_id = :lot1; set role authenticated;
select tfd_receipt_confirm(:lot1);
reset role; select max(sku) filter (where model = 'R1') a, max(sku) filter (where model = 'P1') b from products where brand in ('Ruleco','Plainco') \gset
set role authenticated;
select pg_temp.ok(pg_temp.cnt(:'a') = '0/4/0' and pg_temp.cnt(:'b') = '2/2/0', 'brand rule on a new lot: ' || pg_temp.cnt(:'a') || ' ' || pg_temp.cnt(:'b'));
-- lot 2: "send this lot to" All Whatnot beats the brand rule
select tfd_receipt_create('Rule Supplier', 'RULE-2', '2026-12-12', ('[{"brand":"Ruleco","model":"R1","upc":"9300001","received_qty":3,"invoiced_qty":3,"unit_cost_cents":5000,' || :'line' || '},{"brand":"Plainco","model":"P1","upc":"9300002","received_qty":3,"invoiced_qty":3,"unit_cost_cents":5000,' || :'line' || '}]')::jsonb) as lot2 \gset
select tfd_lot_match_all(:lot2);
select pg_temp.fails(format('select tfd_lot_split_set(%s, 50, null)', :lot2), 'both %%s needed', '%each platform%');
select tfd_lot_split_set(:lot2, 100, 0);
select tfd_receipt_confirm(:lot2);
select pg_temp.ok(pg_temp.cnt(:'a') = '3/4/0' and pg_temp.cnt(:'b') = '5/2/0', 'lot sent All Whatnot: ' || pg_temp.cnt(:'a') || ' ' || pg_temp.cnt(:'b'));
select pg_temp.fails(format('select tfd_lot_split_set(%s, 0, 100)', :lot2), 'confirmed lot can''t change', '%already confirmed%');
-- lot 3: custom 60/20 → Ruleco 5 units: 3 / 1 / 1 intended Unassigned... 5*60%=3, 5*20%=1, 5*20%=1 Unassigned, 0 extra
select tfd_receipt_create('Rule Supplier', 'RULE-3', '2026-12-12', ('[{"brand":"Ruleco","model":"R1","upc":"9300001","received_qty":5,"invoiced_qty":5,"unit_cost_cents":5000,' || :'line' || '}]')::jsonb) as lot3 \gset
select tfd_lot_match_all(:lot3);
select tfd_lot_split_set(:lot3, 60, 20);
select tfd_receipt_confirm(:lot3);
select pg_temp.ok(pg_temp.cnt(:'a') = '6/5/1', 'custom 60/20 lot: ' || pg_temp.cnt(:'a'));
-- Update 50/50 follows the rule (Ruleco 12 → all TikTok); without rules it's 6/6
select pg_temp.ok((tfd_split_update(50, 50)->>'ruled_skus')::int = 1, 'Update counts SKUs under a rule');
select pg_temp.ok(pg_temp.cnt(:'a') = '0/12/0' and pg_temp.cnt(:'b') = '4/3/0', 'Update follows the brand rule: ' || pg_temp.cnt(:'a') || ' ' || pg_temp.cnt(:'b'));
select tfd_split_update(50, 50, null, false, null, false);
select pg_temp.ok(pg_temp.cnt(:'a') = '6/6/0', 'Update told to ignore rules: ' || pg_temp.cnt(:'a'));
-- remove the rule
select pg_temp.ok((tfd_split_rule_set('RULECO', null, null)->>'removed')::boolean, 'rule removed (any case)');
select pg_temp.ok(jsonb_array_length(tfd_split_rules()) = 0, 'no rules left');
reset role;
select pg_temp.ok(not has_function_privilege('anon', 'tfd_split_rule_set(text,int,int,text)', 'execute') and has_function_privilege('authenticated', 'tfd_lot_split_set(bigint,int,int)', 'execute')
  and has_function_privilege('authenticated', 'tfd_split_update(int,int,text,boolean,text,boolean)', 'execute') and not has_function_privilege('authenticated', 'tfd_rule_pct(text,jsonb)', 'execute'), 'grants');
select 'ALL 0030 CHECKS PASSED';
