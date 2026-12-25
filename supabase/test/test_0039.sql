-- 0039 checks: Activity Log lines group big actions; every entry and Undo stays. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
create or replace function pg_temp.grp(f jsonb) returns setof jsonb language sql as $$ select jsonb_array_elements(tfd_activity(f || '{"grouped":true}')->'groups') $$;
reset role;
select count(*) as before from activity_log \gset
-- one action that writes 40 entries (two kinds of change)
select count(tfd_log('Claude', 'Inventory', 'product_edit', 'SKU ' || (900000 + g) || ': specs: blank → Type: ' || case when g <= 10 then 'ZFrame' else 'ZSun' end, jsonb_build_object('sku', 'z' || g), 'zz')) from generate_series(1, 40) g;
-- same-person runs: 6 packed with short gaps, then 4 after a long gap; someone else's work in between
insert into activity_log (at, actor, tab, action, summary, tx) select now() - interval '5 hours' + g * interval '4 minutes', 'Zpack', 'Fulfillment', 'package_packed', 'Packed Z' || g, -g from generate_series(1, 6) g;
insert into activity_log (at, actor, tab, action, summary, tx) values (now() - interval '4 hours', 'Zother', 'Fulfillment', 'package_packed', 'Packed other', -50);
insert into activity_log (at, actor, tab, action, summary, tx) select now() - interval '2 hours' + g * interval '1 minute', 'Zpack', 'Fulfillment', 'package_packed', 'Packed Y' || g, -100 - g from generate_series(1, 4) g;
-- money never folds over time
insert into activity_log (at, actor, tab, action, summary, tx) select now() - interval '1 hour', 'Zpack', 'Ledger', 'ledger_add', 'Ledger: Z' || g, -200 - g from generate_series(1, 8) g;
-- one action with a main entry + helpers, one of them undoable
with a as (select tfd_log('Zlot', 'Inventory', 'bin_create', 'Bin Z1 created') x), b as (select tfd_log('Zlot', 'Inventory', 'receipt_confirm', 'Lot confirmed: Z', null, null, '{"type":"x"}') y from a) select x, y from a, b;
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select pg_temp.ok((select count(*) = 1 and min((r->>'n')::int) = 40 and min(r->>'reason') = 'zz' from pg_temp.grp('{"q":"→ Type: Z"}') r), 'one line for 40 entries');
select pg_temp.ok((select r->>'summary' = '40 products edited: specs: blank → Type: ZSun (30) · specs: blank → Type: ZFrame (10)' from pg_temp.grp('{"q":"→ Type: Z"}') r), 'says what changed');
select r->>'key' as k from pg_temp.grp('{"q":"→ Type: Z"}') r \gset
select pg_temp.ok((select jsonb_array_length(tfd_activity(jsonb_build_object('grouped', true, 'group', :'k'))->'rows')) = 40, 'opening the line gives all 40');
select pg_temp.ok((select r->>'summary' like 'SKU 900003:%' and r->>'n' = '1' from pg_temp.grp('{"q":"\"z3\""}') r), 'searching one SKU shows its own entry');
select pg_temp.ok((select array_agg((r->>'n')::int order by (r->>'n')::int) = '{1,1,1,1,6}' from pg_temp.grp('{"actor":"Zpack","tab":"Fulfillment"}') r), 'run of 6 folds, 4 after a gap stay single');
select pg_temp.ok((select r->>'summary' = '6 packages packed' and r->>'from' < r->>'at' from pg_temp.grp('{"actor":"Zpack","tab":"Fulfillment"}') r where r->>'n' = '6'), 'run wording and time span');
select pg_temp.ok((select count(*) = 8 from pg_temp.grp('{"actor":"Zpack","tab":"Ledger"}') r), 'money lines stay one by one');
select pg_temp.ok((select r->>'summary' = 'Lot confirmed: Z (+ 1 smaller change)' and r->>'undo_summary' = 'Lot confirmed: Z' and (r->>'undo_id') is not null from pg_temp.grp('{"actor":"Zlot"}') r), 'main action leads and keeps its Undo');
select pg_temp.ok((select jsonb_array_length(tfd_activity('{"actor":"Zpack"}')->'rows')) = 18 and not (tfd_activity('{}') ? 'groups'), 'without grouped: every entry, as before');
select pg_temp.ok((select jsonb_array_length(tfd_activity('{"actor":"Zlot","actions":["bin_create","adjust_in"]}')->'rows')) = 1, 'several actions filter');
select pg_temp.ok((select sum((r->>'n')::int) from pg_temp.grp('{}') r) >= 40, 'no filter works');
select pg_temp.ok(jsonb_typeof(tfd_versions(50)) = 'array', 'versions works');
reset role;
select pg_temp.ok((select count(*) from activity_log) = :before + 40 + 6 + 1 + 4 + 8 + 2, 'nothing removed from the log');
select pg_temp.ok(not has_function_privilege('anon', 'tfd_activity(jsonb)', 'execute') and has_function_privilege('authenticated', 'tfd_activity(jsonb)', 'execute')
  and not has_function_privilege('authenticated', 'tfd_activity_keys(jsonb)', 'execute') and not has_function_privilege('authenticated', 'tfd_activity_headline(bigint[])', 'execute'), 'grants');
\echo 'ALL 0039 CHECKS PASSED'
