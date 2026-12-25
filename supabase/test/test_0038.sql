-- 0038 checks: supplier + invoice # editable after a lot is confirmed; date, stock and cost never move. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
create or replace function pg_temp.fails(q text, m text, pat text) returns void language plpgsql as $$ begin
  begin execute q; exception when others then if sqlerrm like pat then return; end if; raise exception 'FAILED: % (got: %)', m, sqlerrm; end; raise exception 'FAILED: % (no error)', m; end $$;
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_set_setting('inventory', '{"required_fields":["brand","upc","received_qty"],"show_suggest_max_units":5,"show_suggest_min_shows":8,"low_stock_default":2}');
select tfd_receipt_create('', '', '2026-12-24', '[{"brand":"Hdrco","model":"H1","color_code":"1","lens_size":"50","upc":"9380001","received_qty":2,"unit_cost_cents":1000}]') as lot \gset
select tfd_receipt_confirm(:lot);
select tfd_lot_header(:lot, 'Real Supplier', 'RS-55', '2026-12-24');
reset role;
select pg_temp.ok((select supplier = 'Real Supplier' and invoice_no = 'RS-55' and name = 'Real Supplier · RS-55 · 2026-12-24' and status = 'confirmed' from receipts where id = :lot), 'supplier + invoice filled in after confirm; automatic name follows');
select pg_temp.ok((select tfd_on_hand(result_sku) = 2 from receipt_lines where receipt_id = :lot), 'stock untouched');
select pg_temp.ok((select count(*) from activity_log where action = 'lot_header' and summary like '%(blank) → Real Supplier%') = 1, 'logged');
set role authenticated;
select tfd_lot_header(:lot, 'Real Supplier', 'RS-55', '2026-12-24', 'My name');
select tfd_lot_header(:lot, 'Other Supplier', 'RS-55', null);
select pg_temp.fails(format($f$select tfd_lot_header(%s, 'Other Supplier', 'RS-55', '2026-01-01')$f$, :lot), 'date locked', '%received date can''t change%');
select tfd_set_setting('inventory', '{"required_fields":["supplier","brand","upc","received_qty"],"show_suggest_max_units":5,"show_suggest_min_shows":8,"low_stock_default":2}');
select pg_temp.fails(format($f$select tfd_lot_header(%s, '', 'RS-55', null)$f$, :lot), 'required supplier can''t be blanked', '%Supplier is required%');
reset role;
select pg_temp.ok((select name = 'My name' and supplier = 'Other Supplier' from receipts where id = :lot), 'a typed lot name stays');
select pg_temp.ok(not has_function_privilege('anon', 'tfd_lot_header(bigint,text,text,date,text)', 'execute') and has_function_privilege('authenticated', 'tfd_lot_header(bigint,text,text,date,text)', 'execute'), 'grants');
\echo 'ALL 0038 CHECKS PASSED'
