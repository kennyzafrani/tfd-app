-- 0021 checks: returns (restock / defective, full refund, fee back, commission untouched) and the ledger. Synthetic data only.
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
select tfd_split_update(0, 100, 'returns test');
select tfd_adjust('100001', 'in', 3, 'count correction', null, true);
select tfd_split_update(0, 100, 'returns test');
select tfd_show_save(null, format('{"type":"live","platform":"tiktok","name":"Return test","people":[{"profile_id":%s,"role":"streamer","hourly_cents":3000,"commission_bp":100}]}', :ally)::jsonb) as s \gset
select tfd_scan(:s, '100001'); select tfd_scan(:s, '100001');
select tfd_show_end(:s, 'SHOW OVER');
select tfd_show_import(:s, 'r.csv', null, '[{"line":1,"order_id":"RET-1","product_name":"Part 1","part":1,"pull_no":1,"sale_cents":10000,"ship_cents":700,"tracking":"RT1","package_key":"RT1","buyer":"retbuyer","ship_name":"Ret One"},
  {"line":2,"order_id":"RET-2","product_name":"Part 1","part":1,"pull_no":2,"sale_cents":8000,"ship_cents":700,"tracking":"RT2","package_key":"RT2","buyer":"retbuyer2","ship_name":"Ret Two"}]');
select tfd_show_hours_save(:s, now() - interval '1 hour', now() + interval '1 minute', '[]');
select tfd_show_finalize(:s);
reset role;
select id as o1 from show_orders where order_id = 'RET-1' \gset
select id as o2 from show_orders where order_id = 'RET-2' \gset
select commission_cents as comm1, fee_cents as fee1, cost_cents as cost1 from show_orders where id = :o1 \gset
select package_id as p1 from show_orders where id = :o1 \gset
select package_id as p2 from show_orders where id = :o2 \gset
set role authenticated;
select pg_temp.ok(jsonb_array_length(tfd_return_lookup('RET-1')) = 1 and (tfd_return_lookup('ret one')->0->>'order_id') = 'RET-1', 'find the order by number or name');
select pg_temp.fails(format('select tfd_return_create(%s, ''restock'')', :o1), 'not shipped yet: not a return', '%isn''t a return%');
select tfd_pack_bulk(array[:p1, :p2]::bigint[]);
reset role; select tfd_on_hand('100001') as oh_before \gset
set role authenticated;
select tfd_return_create(:o1, 'restock', 'scratched box, glasses fine');
select pg_temp.fails(format('select tfd_return_create(%s, ''restock'')', :o1), 'one return per order', '%already returned%');
reset role;
select pg_temp.ok(tfd_on_hand('100001') = :oh_before + 1, 'restocked: back in stock');
select pg_temp.ok((select unit_cost_cents from cost_layers where id = (select layer_id from returns where show_order_id = :o1)) = :cost1, 'at its original cost');
select pg_temp.ok((select x->>'unassigned' from jsonb_array_elements(tfd_split_data()->'rows') x where x->>'sku' = '100001') :: int >= 1, 'restocked unit lands in Unassigned');
select pg_temp.ok((select commission_cents from show_orders where id = :o1) = :comm1, 'streamer commission untouched');
select pg_temp.ok((select refund_cents = 10000 and fee_back_cents = :fee1 from returns where show_order_id = :o1), 'full refund, platform fee back');
set role authenticated;
select tfd_return_create(:o2, 'defective', null);
select pg_temp.ok((tfd_returns_summary(null, null)->>'count')::int = 2 and (tfd_returns_summary(null, null)->>'defective')::int = 1 and (tfd_returns_summary(null, null)->>'refund_cents')::int = 18000, 'summary: 2 returns, $180 refunded, 1 defective');

-- ledger
select tfd_ledger_save(null, '2026-11-01', 'Inventory', 20000000, 'First pallet');
select tfd_ledger_save(null, '2026-11-20', 'Platform payout', 421000, 'TikTok payout');
select tfd_ledger_save(null, '2026-11-21', 'Payroll', 24000, 'Ally Zelle');
select tfd_ledger_save(null, '2026-11-22', 'Shipping & supplies', 3400, 'Mailers (card)');
select pg_temp.fails('select tfd_ledger_save(null, ''2026-11-22'', ''Refund'', 100, ''x'')', 'refund lines only from returns', '%Pick a category%');
select pg_temp.fails('select tfd_ledger_save(null, ''2026-11-22'', ''Ads'', 0, ''x'')', 'amount above 0', '%above $0%');
create temp table lq as select tfd_ledger('2026-11-01', '2026-12-31') j;
select pg_temp.ok((j->>'cash_cents')::bigint = 421000 - 20000000 - 24000 - 3400, 'cash = in − out; refunds don''t change cash: ' || (j->>'cash_cents')) from lq;
select pg_temp.ok((j->>'stand_cents')::bigint = (j->>'cash_cents')::bigint + (j->>'inventory_cents')::bigint, 'where we stand = cash + inventory value') from lq;
select pg_temp.ok((j->'period'->>'refunds')::int = 2 and (j->'period'->>'refund_cents')::int = 18000, 'refunds tracked in the period') from lq;
select pg_temp.ok((j->'period'->'by_category'->>'Payroll')::int = 24000, 'by category') from lq;
select id as eid from (select (x->>'id')::bigint id from lq, jsonb_array_elements(j->'entries') x where x->>'category' = 'Payroll') t \gset
select tfd_ledger_save(:eid, '2026-11-21', 'Payroll', 30000, 'Ally Zelle (corrected)');
select pg_temp.fails(format('select tfd_ledger_delete(%s, '''')', :eid), 'delete needs a reason', '%reason%');
select tfd_ledger_delete(:eid, 'entered twice');
select pg_temp.ok((tfd_ledger(null, null)->>'cash_cents')::bigint = 421000 - 20000000 - 3400, 'edit then delete');
select rid from (select (x->>'id')::bigint rid from jsonb_array_elements(tfd_ledger(null, null)->'entries') x where x->>'source' = 'return' limit 1) t \gset
select pg_temp.fails(format('select tfd_ledger_delete(%s, ''x'')', :rid), 'return lines can''t be deleted by hand', '%undoing the return%');

-- undo a return
reset role; select id as r1 from returns where show_order_id = :o1 \gset
set role authenticated;
select pg_temp.fails(format('select tfd_show_unfinalize(%s, ''x'')', :s), 'show with returns can''t be unfinalized', '%%');
select tfd_return_undo(:r1, 'logged by mistake');
reset role;
select pg_temp.ok(tfd_on_hand('100001') = :oh_before, 'undo takes the restocked unit back out');
select pg_temp.ok((tfd_returns_summary(null, null)->>'count')::int = 1, 'one return left');
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000ff', false);
select pg_temp.fails('select tfd_ledger(null, null)', 'packer cannot see the ledger', '%Admins only%');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
reset role;
select 'ALL 0021 CHECKS PASSED';
