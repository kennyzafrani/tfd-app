-- 0020 checks: fees on every Dashboard breakdown, so net revenue = revenue − platform fees adds up.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
create temp table dq as select tfd_dashboard('{"from":"2020-01-01","to":"2030-12-31"}'::jsonb) j;
select pg_temp.ok((j->'totals'->>'fees_cents')::numeric > 0, 'there are fees to test with') from dq;
select pg_temp.ok((select sum((x->>'fees_cents')::numeric) from jsonb_array_elements(j->'by_show') x) = (j->'totals'->>'fees_cents')::numeric, 'show rows'' fees add up to the total') from dq;
select pg_temp.ok((select sum((x->>'fees_cents')::numeric) from jsonb_array_elements(j->'by_brand') x) = (j->'totals'->>'fees_cents')::numeric, 'brand rows'' fees add up to the total') from dq;
select pg_temp.ok((select bool_and(x ? 'fees_cents') from jsonb_array_elements(j->'by_sku') x) and (select bool_and(x ? 'fees_cents') from jsonb_array_elements(j->'by_streamer') x), 'SKU and streamer rows have fees') from dq;
reset role;
select 'ALL 0020 CHECKS PASSED';
