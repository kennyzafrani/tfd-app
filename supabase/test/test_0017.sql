-- 0017 checks: mass edit a column on a draft lot. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
create or replace function pg_temp.fails(sql text, m text, pattern text default '%') returns void language plpgsql as $$
begin execute sql; raise exception 'FAILED (expected an error): %', m;
exception when others then if sqlerrm like 'FAILED%' then raise; end if;
  if sqlerrm not like pattern then raise exception 'FAILED: % (wrong error: %)', m, sqlerrm; end if; end $$;
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select tfd_receipt_create('Designer Eyes', 'COL-1', '2026-11-28', '[{"brand":"Gucci","upc":"123","received_qty":2,"category":"Eyewear"},{"brand":"Prada","upc":"4567890","received_qty":3}]'::jsonb) as lot \gset
select pg_temp.ok((tfd_receipt_column_set(:lot, 'weight_oz', '16')->>'rows')::int = 2, 'weight set on both rows');
select pg_temp.ok((tfd_receipt_column_set(:lot, 'category', 'Bags & Accessories', true)->>'rows')::int = 1, 'only the empty category filled');
select tfd_receipt_column_set(:lot, 'unit_cost_cents', '6250');
select tfd_receipt_column_set(:lot, 'bin_code', 'q-07');
reset role;
select pg_temp.ok((select bool_and(weight_oz = 16) and bool_and(unit_cost_cents = 6250) and bool_and(bin_code = 'Q-07') from receipt_lines where receipt_id = :lot), 'weight, cost, bin set (bin upper-cased)');
select pg_temp.ok((select array_agg(category order by line_no) = array['Eyewear','Bags & Accessories'] from receipt_lines where receipt_id = :lot), 'existing category kept with only-empty');
select pg_temp.ok(exists (select 1 from activity_log where action = 'lot_column_set'), 'logged');
set role authenticated;
select pg_temp.fails(format('select tfd_receipt_column_set(%s, ''status'', ''x'')', :lot), 'only lot columns', '%can''t be mass edited%');
select pg_temp.fails(format('select tfd_receipt_column_set(%s, ''received_qty'', ''two'')', :lot), 'numbers checked', '%whole number%');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ff', false);
select pg_temp.fails(format('select tfd_receipt_column_set(%s, ''weight_oz'', ''1'')', :lot), 'packer cannot', '%Admins only%');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select 'ALL 0017 CHECKS PASSED';
