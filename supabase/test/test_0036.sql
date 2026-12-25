-- 0036 checks: a 1,200-row draft lot opens and confirms fast; no rows or units lost. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_receipt_create('Big Supplier', 'BIG-36', '2026-12-24', (select jsonb_agg(jsonb_build_object('brand', 'Bigco' || (g % 20), 'model', 'BX' || g, 'color_code', 'C' || (g % 7),
  'lens_size', (48 + g % 8)::text, 'color_name', 'Black', 'upc', (870000000000 + g)::text, 'received_qty', 1 + g % 5, 'unit_cost_cents', 2000 + g, 'category', 'Bags & Accessories',
  'subcategory', 'Sunglasses', 'weight_oz', 3, 'retail_cents', 15000, 'bin_code', 'Q-01', 'image_url', 'https://example.com/x.png')) from generate_series(1, 1200) g)) as lot \gset
select clock_timestamp() as t0 \gset
select jsonb_array_length(tfd_receipt(:lot)->'lines') as n \gset
select pg_temp.ok(:n = 1200, '1,200 rows on the draft');
select pg_temp.ok(clock_timestamp() - :'t0'::timestamptz < interval '4 seconds', 'draft opens in under 4 s: ' || (clock_timestamp() - :'t0'::timestamptz)::text);
reset role; update receipt_lines set confirmed_new = true where receipt_id = :lot; set role authenticated;
select clock_timestamp() as t1 \gset
select tfd_receipt_confirm(:lot);
select pg_temp.ok(clock_timestamp() - :'t1'::timestamptz < interval '8 seconds', 'confirms in under 8 s: ' || (clock_timestamp() - :'t1'::timestamptz)::text);
reset role;
select pg_temp.ok((select count(*) = 1200 and sum(qty) = (select sum(1 + g % 5) from generate_series(1, 1200) g) from stock_moves where receipt_id = :lot and kind = 'receipt'), 'every row and unit in stock');
select pg_temp.ok((select count(*) from pg_indexes where indexname in ('receipt_lines_receipt','receipt_lines_full_ident','products_sku_int')) = 3, 'indexes there');
-- Postgres 17 rebuilds indexes with a locked search_path: the index functions must still resolve
set search_path = pg_catalog, pg_temp;
reindex index public.receipt_lines_full_ident; reindex index public.receipt_lines_ident; reindex index public.products_brand_model; reindex index public.products_sku_int;
reset search_path;
select pg_temp.ok(tfd_full_ident('Ray-Ban', 'RB2140', '901', '50') = 'ray-ban|rb2140|901|50' and tfd_full_ident('A', '', 'c', 'd') is null, 'ident unchanged');
select 'ALL 0036 CHECKS PASSED';
