-- 0035 checks: lot defaults fill blank cells on rows added to a draft lot; typed values win; edits stay as typed. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
-- no defaults: nothing filled
select tfd_receipt_create('Def Supplier', 'DEF-0', '2026-12-24', '[{"brand":"Defco","model":"D0","upc":"9350000","received_qty":1,"unit_cost_cents":1000}]') as lot0 \gset
reset role;
select pg_temp.ok((select category is null and bin_code is null and retail_cents is null from receipt_lines where receipt_id = :lot0), 'no defaults: blanks stay blank');
set role authenticated;
select tfd_set_setting('lot_defaults', '{"supplier":"Default Supplier","brand":"","model":"","color_code":"","color_name":"","lens_size":"","invoiced_qty":"","retail":"$149.5","weight":"3.25","image_url":"","category":" Deftest Cat ","subcategory":"Deftest Sub","specs":"","bin":"q-07"}');
select tfd_receipt_create('', 'DEF-1', '2026-12-24', '[{"brand":"Defco","model":"D1","upc":"9350001","received_qty":2,"unit_cost_cents":1000},{"brand":"Defco","model":"D2","upc":"9350002","received_qty":1,"unit_cost_cents":1000,"category":"Typed Cat","retail_cents":9900,"bin_code":"R-01"}]') as lot1 \gset
reset role;
select pg_temp.ok((select supplier = 'Default Supplier' and name like 'Default Supplier%' from receipts where id = :lot1), 'blank supplier = default supplier');
select pg_temp.ok((select category = 'Deftest Cat' and subcategory = 'Deftest Sub' and retail_cents = 14950 and weight_oz = 3.25 and bin_code = 'Q-07' and specs is null and brand = 'Defco' and upc = '9350001' and unit_cost_cents = 1000 and invoiced_qty is null
  from receipt_lines where receipt_id = :lot1 and line_no = 1), 'blank cells filled ($ → cents, bin upper-cased); blank defaults fill nothing');
select pg_temp.ok((select category = 'Typed Cat' and retail_cents = 9900 and bin_code = 'R-01' and subcategory = 'Deftest Sub' from receipt_lines where receipt_id = :lot1 and line_no = 2), 'typed values win');
select pg_temp.ok((select category is null from receipt_lines where receipt_id = :lot0), 'rows already on a draft don''t change');
select id as l1 from receipt_lines where receipt_id = :lot1 and line_no = 1 \gset
set role authenticated;
-- + Add row: a new empty row gets the defaults
select tfd_receipt_line_save(:lot1, null, '{}') as l3 \gset
reset role;
select pg_temp.ok((select category = 'Deftest Cat' and bin_code = 'Q-07' and upc is null and received_qty is null and unit_cost_cents is null from receipt_lines where id = :l3), 'added row gets defaults, never UPC / received / cost');
set role authenticated;
-- clearing a defaulted cell on an existing row stays cleared
select tfd_receipt_line_save(:lot1, :l1, '{"brand":"Defco","model":"D1","upc":"9350001","received_qty":2,"unit_cost_cents":1000,"category":"","subcategory":"Deftest Sub"}');
reset role;
select pg_temp.ok((select category is null and retail_cents is null from receipt_lines where id = :l1), 'a cleared cell stays blank on later saves');
-- a bad number in the setting is skipped, never guessed
select pg_temp.ok(tfd_lot_fill('{}') ->> 'retail_cents' = '14950', 'fill ok');
set role authenticated;
select tfd_set_setting('lot_defaults', '{"supplier":"","brand":"","model":"","color_code":"","color_name":"","lens_size":"","invoiced_qty":"two","retail":"abc","weight":"","image_url":"","category":"","subcategory":"","specs":"","bin":""}');
reset role;
select pg_temp.ok(tfd_lot_fill('{}') = '{}', 'bad numbers skipped: ' || tfd_lot_fill('{}')::text);
select pg_temp.ok((select count(*) from activity_log where summary like 'Lot defaults:%') = 2, 'changes logged');
select pg_temp.ok(not has_function_privilege('authenticated', 'tfd_lot_fill(jsonb)', 'execute') and not has_function_privilege('anon', 'tfd_receipt_create(text,text,date,jsonb,text)', 'execute')
  and has_function_privilege('authenticated', 'tfd_receipt_line_save(bigint,bigint,jsonb)', 'execute'), 'grants');
set role authenticated;
select tfd_set_setting('lot_defaults', '{"supplier":"","brand":"","model":"","color_code":"","color_name":"","lens_size":"","invoiced_qty":"","retail":"","weight":"","image_url":"","category":"","subcategory":"","specs":"","bin":""}');
reset role;
select 'ALL 0035 CHECKS PASSED';
