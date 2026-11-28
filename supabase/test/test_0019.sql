-- 0019 checks: product names are made from brand, model, color and size. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
select pg_temp.ok(tfd_product_name('Ray-Ban', 'RB2140', 'Black', '901', '50') = 'Ray-Ban - RB2140 (Black, 50mm)', 'full formula');
select pg_temp.ok(tfd_product_name('Ray-Ban', null, 'Black', null, '50') = 'Ray-Ban (Black, 50mm)', 'no model');
select pg_temp.ok(tfd_product_name('Ray-Ban', 'RB2140', null, '901', null) = 'Ray-Ban - RB2140 (901)', 'no color name: color code');
select pg_temp.ok(tfd_product_name('Gucci', 'GG0061S', null, null, null) = 'Gucci - GG0061S', 'brand + model only');
select pg_temp.ok(tfd_product_name('Oakley', 'OO9208', 'White', null, '38 mm') = 'Oakley - OO9208 (White, 38 mm)', 'size already with a unit kept');
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_receipt_create('Designer Eyes', 'NAME-1', '2026-11-28', '[{"brand":"Namco","model":"N1","color_name":"Tortoise","lens_size":"52","upc":"5550001","name":"typed name ignored","received_qty":1,"invoiced_qty":1,"unit_cost_cents":4000}]'::jsonb) as lot \gset
reset role;
select pg_temp.ok((select name from receipt_lines where receipt_id = :lot) = 'Namco - N1 (Tortoise, 52mm)', 'lot row name is the formula, not what was typed');
update receipt_lines set color_name = 'Black' where receipt_id = :lot;
select pg_temp.ok((select name from receipt_lines where receipt_id = :lot) = 'Namco - N1 (Black, 52mm)', 'changing the color changes the name');
update receipt_lines set confirmed_new = true where receipt_id = :lot;
set role authenticated; select tfd_receipt_confirm(:lot); reset role;
select sku as nsku from products where brand = 'Namco' \gset
select pg_temp.ok((select name from products where sku = :'nsku') = 'Namco - N1 (Black, 52mm)', 'product gets the formula name');
update products set name = 'something else' where sku = :'nsku';
select pg_temp.ok((select name from products where sku = :'nsku') = 'Namco - N1 (Black, 52mm)', 'a typed name never sticks');
update products set lens_size = '54' where sku = :'nsku';
select pg_temp.ok((select name from products where sku = :'nsku') = 'Namco - N1 (Black, 54mm)', 'editing size renames the product');
select 'ALL 0019 CHECKS PASSED';
