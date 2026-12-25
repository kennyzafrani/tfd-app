-- 0041 checks: the one-pass page functions give the same numbers as the per-SKU functions everything else uses. Runs on whatever the earlier tests left.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
reset role;
set client_min_messages = warning;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false) \g /dev/null
select pg_temp.ok((select count(*) from products) > 50 and exists (select 1 from pulls where status = 'held') and exists (select 1 from packages where status <> 'packed'), 'there is data to compare');
select pg_temp.ok(not exists (select 1 from tfd_sku_facts(true) f where f.on_hand is distinct from tfd_on_hand(f.sku) or f.held is distinct from tfd_held(f.sku) or f.to_pack is distinct from tfd_to_pack(f.sku)
  or f.whatnot is distinct from tfd_bucket(f.sku, 'whatnot') or f.tiktok is distinct from tfd_bucket(f.sku, 'tiktok')
  or f.held_whatnot is distinct from tfd_held_on(f.sku, 'whatnot') or f.held_tiktok is distinct from tfd_held_on(f.sku, 'tiktok') or (f.pending > 0) is distinct from tfd_cost_pending(f.sku)), 'every SKU: on hand, held, to pack, platforms, cost pending');
select pg_temp.ok((select count(*) from tfd_sku_facts(false)) = (select count(*) from products), 'one row per product');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(tfd_split_data()->'rows') r where r <> tfd_split_row(r->>'sku')), 'Platforms rows = the single-SKU row');
select pg_temp.ok(jsonb_array_length(tfd_split_data()->'rows') = (select count(*) from products p where tfd_on_hand(p.sku) > 0 or exists (select 1 from stock_alloc a where a.sku = p.sku)), 'Platforms: same SKUs listed');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(tfd_stock()) r where (r->>'on_hand')::int <> tfd_on_hand(r->>'sku') or (r->>'available')::int <> tfd_available(r->>'sku') or (r->>'sold_not_packed')::int <> tfd_to_pack(r->>'sku')
  or (r->>'low_dismissed')::boolean <> tfd_alert_dismissed(r->>'sku', 'low', (r->>'on_hand')::int) or (r->>'out_dismissed')::boolean <> tfd_alert_dismissed(r->>'sku', 'out', (r->>'on_hand')::int)
  or (r->>'floor_tiktok') is distinct from case when tfd_cost_pending(r->>'sku') or r->>'max_cost_cents' is null then null else tfd_floor_for((r->>'max_cost_cents')::int, 'tiktok')->>'rounded_cents' end
  or (r->>'floor_whatnot') is distinct from case when tfd_cost_pending(r->>'sku') or r->>'max_cost_cents' is null then null else tfd_floor_for((r->>'max_cost_cents')::int, 'whatnot')->>'rounded_cents' end), 'Stock rows: units, floors, alerts');
select pg_temp.ok((select sum((r->>'value_cents')::bigint) from jsonb_array_elements(tfd_stock()) r) = (tfd_inventory_value()->>'cost_cents')::bigint, 'Stock value = inventory value');
-- the live screen's cards, for every show the tests made
select pg_temp.ok(not exists (select 1 from shows s cross join lateral jsonb_array_elements(tfd_show_catalog(s.id)->'items') c where s.deleted_at is null and c <> tfd_scard(c->>'sku', s)), 'live screen cards = the card after a scan');
select pg_temp.ok(not exists (select 1 from shows s where s.deleted_at is null and tfd_show_catalog(s.id)::text ~ '"(unit_cost|max_cost|cost)_cents"'), 'cards never carry cost');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(tfd_whatnot_export(null)->'rows') r where (r->>'qty')::int <> least(tfd_on_hand(r->>'sku'), tfd_bucket(r->>'sku', 'whatnot') - tfd_held_on(r->>'sku', 'whatnot')) or tfd_cost_pending(r->>'sku')), 'Whatnot export quantities');
select pg_temp.ok((select sum(jsonb_array_length(b->'skus')) from jsonb_array_elements(tfd_bins()) b) = (select count(*) from products p where p.bin_id is not null and tfd_on_hand(p.sku) + tfd_to_pack(p.sku) > 0), 'Bins: every SKU with units is in its bin');
select pg_temp.ok(not exists (select 1 from jsonb_array_elements(tfd_pick_list()) r where (r->>'in_stock')::int <> tfd_on_hand(r->>'sku') + tfd_to_pack(r->>'sku') or (r->>'need')::int <= 0), 'Pick list');
-- Dashboard: day by day adds up to all time (the date filter now runs before pricing)
create temp table d41 as select (tfd_dashboard('{}')->'totals') t;
select coalesce(sum((x.t->>'revenue_cents')::numeric), 0) rev, coalesce(sum((x.t->>'item_profit_cents')::numeric), 0) prof, coalesce(sum((x.t->>'orders')::numeric), 0) n
  from (select distinct (pl.scanned_at at time zone 'America/New_York')::date d from pulls pl union select distinct (o.placed_at at time zone 'America/New_York')::date from show_orders o where o.placed_at is not null) days
  cross join lateral (select tfd_dashboard(jsonb_build_object('from', days.d, 'to', days.d))->'totals' t) x \gset
select pg_temp.ok((select (t->>'orders')::numeric > 0 and (t->>'orders')::numeric = :n and (t->>'revenue_cents')::numeric = :rev and abs((t->>'item_profit_cents')::numeric - :prof) < 1 from d41), 'Dashboard: days add up to all time');
-- who may call what
select pg_temp.ok(not has_function_privilege('authenticated', 'tfd_sku_facts(boolean)', 'execute') and not has_function_privilege('anon', 'tfd_sku_facts(boolean)', 'execute'), 'the shared numbers function is internal');
select pg_temp.ok(bool_and(has_function_privilege('authenticated', f, 'execute') and not has_function_privilege('anon', f, 'execute')), 'grants kept')
  from unnest(array['tfd_stock()', 'tfd_split_data()', 'tfd_bins()', 'tfd_whatnot_export(bigint,boolean)', 'tfd_show_catalog(bigint)', 'tfd_pick_list()', 'tfd_dashboard(jsonb)']) f;
\echo 'ALL 0041 CHECKS PASSED'
