-- 0033 checks: unconfirm keeps the match, correcting a not-on-invoice cost, Undo last skips closed bundles. Synthetic data only.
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
select tfd_split_update(100, 0, '0033 test', true, 'whatnot', false);
\set line '"color_code":"S","lens_size":"51","retail_cents":15000,"weight_oz":16,"category":"Bags & Accessories","subcategory":"Sunglasses","bin_code":"Q-01","image_url":"https://example.com/s.png"'

-- 1. unconfirm → confirm again with no Match click, same SKUs
select tfd_receipt_create('Small Supplier', 'SMALL-1', '2026-12-12', ('[{"brand":"Smallco","model":"S1","upc":"9330001","received_qty":3,"invoiced_qty":3,"unit_cost_cents":4000,' || :'line' || '},'
  || '{"brand":"Smallco","model":"S2","upc":"9330002","received_qty":2,"not_on_invoice":true,' || :'line' || '}]')::jsonb) as lot \gset
select tfd_receipt_confirm(:lot);
reset role; select result_sku a from receipt_lines where receipt_id = :lot and line_no = 1 \gset
select result_sku b, id as bline from receipt_lines where receipt_id = :lot and line_no = 2 \gset
set role authenticated;
select tfd_lot_unconfirm(:lot, 'recount');
select pg_temp.ok(jsonb_array_length(tfd_receipt(:lot)->'issues') = 0, 'no Match needed after unconfirm: ' || (tfd_receipt(:lot)->'issues')::text);
select tfd_receipt_confirm(:lot);
reset role;
select pg_temp.ok((select result_sku from receipt_lines where receipt_id = :lot and line_no = 1) = :'a' and (select result_sku from receipt_lines where id = :bline) = :'b', 'same SKUs again');
select pg_temp.ok(tfd_on_hand(:'a') = 3 and tfd_on_hand(:'b') = 2, 'stock back');
set role authenticated;

-- 2. enter, then correct, a not-on-invoice cost
select tfd_lot_cost_set(:bline, 35000, 'credit memo');
select pg_temp.fails(format('select tfd_lot_cost_set(%s, 3500)', :bline), 'a correction needs a reason', '%reason%');
select pg_temp.ok((tfd_lot_cost_set(:bline, 3500, 'typo')->>'corrected')::boolean, 'typo corrected');
reset role;
select pg_temp.ok((select array_agg(distinct unit_cost_cents) from cost_layers where receipt_line_id = :bline) = array[3500], 'layers now $35');
select pg_temp.ok((select value_cents from stock_moves where receipt_id = :lot and kind = 'receipt' and sku = :'b' order by id desc limit 1) = 7000, 'lot value follows');
select id as aline from receipt_lines where receipt_id = :lot and line_no = 1 \gset
set role authenticated;
select pg_temp.fails(format('select tfd_lot_cost_set(%s, 1, ''x'')', :aline), 'invoiced rows keep the invoice cost', '%on the invoice%');
select tfd_adjust(:'b', 'out', 1, 'damaged', null, true);
select pg_temp.fails(format('select tfd_lot_cost_set(%s, 4000, ''x'')', :bline), 'no correction once a unit left', '%already left stock%');

-- 3. Undo last never touches a closed bundle
select tfd_set_setting('platform.whatnot', '{"label":"Whatnot","pct_sale_bp":490,"pct_ship_bp":0,"fixed_cents":30,"typical_ship_cents":0}'::jsonb, null, 'test');
select tfd_show_save(null, format('{"type":"live","platform":"whatnot","name":"Small bundles","people":[{"profile_id":%s,"role":"streamer","hourly_cents":3000,"commission_bp":100}]}', :ally)::jsonb) as s \gset
select tfd_scan(:s, :'a');
select tfd_bundle_start(:s); select tfd_bundle_scan(:s, :'a'); select tfd_bundle_scan(:s, :'a'); select tfd_bundle_close(:s);
select pg_temp.ok((tfd_pull_undo_last(:s)->'pull'->>'kind') = 'normal', 'undo after a closed bundle undoes the last normal pull, not a frame');
select pg_temp.fails(format('select tfd_pull_undo_last(%s)', :s), 'only closed-bundle frames left: nothing to undo', '%Nothing to undo%');
select tfd_bundle_start(:s); select tfd_bundle_scan(:s, :'b');
select pg_temp.ok((tfd_pull_undo_last(:s)->'pull'->>'kind') = 'bundle', 'undo inside an open bundle removes its last frame');
reset role;
select pg_temp.ok((select count(*) from pulls where show_id = :s and kind = 'bundle' and bundle_no = 1 and status = 'held') = 2, 'closed bundle #1 still has both frames');
update shows set status = 'ended', ended_at = now(), open_bundle = null where id = :s;
select 'ALL 0033 CHECKS PASSED';
