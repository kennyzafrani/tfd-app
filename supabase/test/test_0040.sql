-- 0040 checks: a deleted lot leaves no products, UPCs, costs or platform moves behind. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
create or replace function pg_temp.fails(q text, m text, pat text) returns void language plpgsql as $$ begin
  begin execute q; exception when others then if sqlerrm like pat then return; end if; raise exception 'FAILED: % (got: %)', m, sqlerrm; end; raise exception 'FAILED: % (no error)', m; end $$;
create or replace function pg_temp.lot(rows jsonb) returns bigint language sql as $$ select tfd_receipt_create('Zdel', '', '2026-12-25', rows) $$;
create or replace function pg_temp.st(lot bigint) returns text language sql security definer set search_path = public as
  $$ select string_agg(tfd_line_check(l)->>'status', ',' order by line_no) from receipt_lines l where receipt_id = lot $$;
create or replace function pg_temp.sku(m text) returns text language sql security definer set search_path = public as $$ select sku from products where brand = 'Zdel' and model = m $$;
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_set_setting('inventory', '{"required_fields":["brand","upc","received_qty"],"show_suggest_max_units":5,"show_suggest_min_shows":8,"low_stock_default":2}');
\set file '[{"brand":"Zdel","model":"A","color_code":"1","lens_size":"50","upc":"9400001","received_qty":4,"unit_cost_cents":1000},{"brand":"Zdel","model":"B","color_code":"1","lens_size":"50","upc":"9400002","received_qty":2,"unit_cost_cents":2000}]'

-- Kenny's case: confirm, move units between platforms, unconfirm, upload the same file again (matched), delete both at once
select pg_temp.lot(:'file') as l1 \gset
select tfd_receipt_confirm(:l1);
select pg_temp.sku('A') as a \gset
select tfd_split_set(:'a', 1, 2, 'test');
reset role; select pg_temp.ok((select count(*) from stock_alloc where sku = :'a' and receipt_id is null) > 0, 'platform moves exist'); set role authenticated;
select tfd_lot_unconfirm(:l1, 'typo');
select pg_temp.lot(:'file') as l2 \gset
select tfd_lot_match_all(:l2);
select pg_temp.ok(pg_temp.st(:l2) = 'existing,existing', 'second upload sees the first one');
select pg_temp.ok(tfd_lot_delete(array[:l1, :l2]::bigint[], 'mistake') @> '{"deleted":2,"products_removed":2}', 'both lots and both products deleted');
reset role;
select pg_temp.ok(not exists (select 1 from products where brand = 'Zdel') and not exists (select 1 from stock_alloc where sku = :'a') and not exists (select 1 from stock_moves where sku = :'a' or receipt_id in (:l1, :l2))
  and not exists (select 1 from cost_layers where sku = :'a') and not exists (select 1 from receipt_lines where brand = 'Zdel'), 'nothing left');
select pg_temp.ok(not exists (select 1 from activity_log where undo->>'type' = 'receipt' and undo->>'id' in (:'l1', :'l2')), 'no Undo button for a deleted lot');
set role authenticated;
select pg_temp.lot(:'file') as l3 \gset
select pg_temp.ok(pg_temp.st(:l3) = 'new,new', 'same file again = brand new');

-- deleting only the first lot frees a draft that was matched to its products
select tfd_receipt_confirm(:l3);
select pg_temp.lot(:'file') as l4 \gset
select tfd_lot_match_all(:l4);
select tfd_receipt_discard(:l4);
select pg_temp.ok(pg_temp.sku('A') is not null, 'discarding a matched draft leaves the other lot''s products alone');
select pg_temp.lot(:'file') as l4 \gset
select tfd_lot_match_all(:l4);
select tfd_lot_delete(array[:l3]::bigint[], 'mistake');
select pg_temp.ok(pg_temp.st(:l4) = 'new,new', 'draft rows are new again');

-- adjustments (out and in) don't block and don't leave cost behind
select tfd_receipt_confirm(:l4);
select pg_temp.sku('A') as a \gset
select tfd_adjust(:'a', 'out', 3, 'lost', null, true);
select tfd_adjust(:'a', 'in', 1, 'count correction', null, true);
select tfd_lot_delete(array[:l4]::bigint[], 'mistake');
select pg_temp.ok(pg_temp.sku('A') is null, 'gone even after adjustments');

-- a product another confirmed lot also has: stays, without the deleted lot's cost, UPC or catalog edits
select pg_temp.lot(:'file') as l5 \gset
select tfd_receipt_confirm(:l5);
select pg_temp.sku('A') as a \gset
select pg_temp.lot('[{"brand":"Zdel","model":"A","color_code":"1","lens_size":"50","received_qty":5,"unit_cost_cents":1500,"retail_cents":7700,"update_catalog":true}]') as l6 \gset
select tfd_set_setting('inventory', '{"required_fields":["brand","received_qty"],"show_suggest_max_units":5,"show_suggest_min_shows":8,"low_stock_default":2}');
reset role; update receipt_lines set update_catalog = true, map_sku = :'a' where receipt_id = :l6; set role authenticated;
select tfd_receipt_confirm(:l6);
reset role; select pg_temp.ok((select retail_cents = 7700 from products where sku = :'a'), 'catalog overwritten by lot 6'); set role authenticated;
select tfd_adjust(:'a', 'out', 1, 'lost', null, true);
select pg_temp.fails(format('select tfd_lot_delete(array[%s]::bigint[], ''x'')', :l5), 'shared SKU with an adjustment', '%Undo those adjustments%');
reset role; select id as adj from activity_log where undo->>'type' = 'adjust' order by id desc limit 1 \gset
set role authenticated; select tfd_undo(:adj, 'test', true);
select tfd_lot_delete(array[:l5]::bigint[], 'mistake');
reset role;
select pg_temp.ok((select upc is null and ident is not null from products where sku = :'a') and pg_temp.sku('B') is null, 'shared product stays without the deleted UPC; the other is gone');
select pg_temp.ok((select count(*) = 1 and min(unit_cost_cents) = 1500 and sum(qty_remaining) = 5 from cost_layers where sku = :'a' and qty_remaining > 0), 'only lot 6 cost left');
select pg_temp.ok(not exists (select 1 from stock_moves where sku = :'a' and value_cents = 4000), 'no history line with the old cost');
set role authenticated;
select pg_temp.lot(:'file') as l7 \gset
select tfd_lot_match_all(:l7);
select tfd_receipt_confirm(:l7);
select tfd_lot_delete(array[:l6]::bigint[], 'mistake');
reset role; select pg_temp.ok((select retail_cents is null from products where sku = :'a'), 'retail price goes back'); set role authenticated;

-- held by a show = refused; voided scans and deleted shows don't keep a product
reset role;
insert into shows (platform, name, type, status, created_by) select 'whatnot', 'Zdel show', 'live', 'ended', 'test' returning id as sh \gset
insert into pulls (show_id, part, pull_no, sku, status, scanned_by) values (:sh, 1, 1, :'a', 'held', 'test');
set role authenticated;
select pg_temp.fails(format('select tfd_lot_delete(array[%s]::bigint[], ''x'')', :l7), 'held units', '%shows are holding%');
reset role; update pulls set status = 'sold' where show_id = :sh; update cost_layers set qty_remaining = qty_remaining - 1 where sku = :'a' and qty_remaining > 0;
set role authenticated;
select pg_temp.fails(format('select tfd_lot_delete(array[%s]::bigint[], ''x'')', :l7), 'sold units', '%already sold%');
reset role; update pulls set status = 'released', note = 'show deleted' where show_id = :sh; update shows set deleted_at = now() where id = :sh; update cost_layers set qty_remaining = qty_in where sku = :'a' and qty_remaining > 0;
select max(id) as v from inv_changes \gset
select tx as vtx from inv_changes where id = :v \gset
set role authenticated;
select tfd_lot_delete(array[:l7]::bigint[], 'mistake');
select pg_temp.ok(pg_temp.sku('A') is null, 'a deleted show does not keep the product');

-- safety net: Versions can bring it back, and platforms never hold more than what's on hand
select tfd_version_restore(:vtx, 'test', 'RESTORE');
reset role;
select pg_temp.ok(tfd_on_hand(:'a') = 4 and (select upc = '9400002' from products where brand = 'Zdel' and model = 'B'), 'restored with units and UPC');
select pg_temp.ok(not exists (select 1 from products p where tfd_bucket(p.sku, 'whatnot') + tfd_bucket(p.sku, 'tiktok') > tfd_on_hand(p.sku) and p.brand = 'Zdel'), 'platform shares fit');
select pg_temp.ok(not has_function_privilege('anon', 'tfd_lot_delete(bigint[],text)', 'execute') and has_function_privilege('authenticated', 'tfd_lot_delete(bigint[],text)', 'execute')
  and not has_function_privilege('anon', 'tfd_version_restore(bigint,text,text)', 'execute'), 'grants');
\echo 'ALL 0040 CHECKS PASSED'
