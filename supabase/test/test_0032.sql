-- 0032 checks: ledger accounts, tags, transfers (Whatnot payout ≠ income), tag rules, statement import, balance check. Synthetic data only.
-- Runs as the test owner with JWT claims set (tables are read directly); grants are checked with has_function_privilege.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
create or replace function pg_temp.fails(sql text, m text, pattern text default '%') returns void language plpgsql as $$
begin execute sql; raise exception 'FAILED (expected an error): %', m;
exception when others then if sqlerrm like 'FAILED%' then raise; end if;
  if sqlerrm not like pattern then raise exception 'FAILED: % (wrong error: %)', m, sqlerrm; end if; end $$;
reset role;
-- start from a clean ledger (earlier tests left lines); return tracking lines stay
update ledger_entries set deleted_at = now(), deleted_by = 'test', deleted_reason = 'clean slate' where deleted_at is null and direction <> 'track';
select id as bank from ledger_accounts where name = 'Bank' \gset
select id as wn from ledger_accounts where name = 'Whatnot balance' \gset
select id as card from ledger_accounts where name = 'Business card' \gset
select pg_temp.ok((select count(*) from ledger_rules) = 3, 'starter tag rules: Gusto, Zelle, Whatnot');
select pg_temp.ok(not has_function_privilege('anon', 'tfd_ledger_view(date,date,bigint,text)', 'execute'), 'anon can''t read the ledger');
select pg_temp.ok(not has_function_privilege('authenticated', 'tfd_ledger_pair(bigint,bigint,text)', 'execute'), 'pairing helper is internal');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000b', false);
select pg_temp.fails('select tfd_ledger_view(null, null, null, null)', 'streamer can''t see the ledger', '%Admins only%');
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);

-- opening balance + manual lines
select tfd_ledger_entry_save(null, '2026-12-01', :bank, 'in', 'Opening balance', 250000, null, 'Starting balance', null);
select tfd_ledger_entry_save(null, '2026-12-02', :bank, 'out', 'Inventory', 100000, 'Supplier', 'Lot 1 wire', null);
select tfd_ledger_entry_save(null, '2026-12-03', :card, 'out', 'Shipping & supplies', 4500, 'Supplies', 'Mailers', null);
select tfd_ledger_entry_save(null, '2026-12-04', :bank, 'in', 'Owner money in', 50000, 'Oshri', 'Partner put in', null);
select pg_temp.fails(format('select tfd_ledger_entry_save(null, ''2026-12-04'', %s, ''in'', ''Owner money out'', 100, null, null, null)', :bank), 'owner out must be money out', '%money out%');
select pg_temp.fails(format('select tfd_ledger_entry_save(null, ''2026-12-04'', %s, ''in'', ''Refund'', 100, null, null, null)', :bank), 'refund lines only from returns', '%Pick a category%');
select pg_temp.fails('select tfd_ledger_entry_save(null, ''2026-12-04'', null, ''in'', ''Sales'', 100, null, null, null)', 'account required', '%Pick an account%');
-- old entry point still works (goes to Bank)
select tfd_ledger_save(null, '2026-12-05', 'Software', 2000, 'App subscription');
select pg_temp.ok((select account_id from ledger_entries where description = 'App subscription') = :bank, 'old save → Bank');

-- Whatnot ledger statement: sales, a label, a payout (transfer to Bank); Bank statement: the payout arrives, Gusto, Zelle, unknown
select tfd_ledger_import(:wn, 'whatnot-dec.csv', format('[
  {"date":"2026-12-06","amount_cents":80000,"description":"Order 111","key":"w1","category":"Sales","tag":"Whatnot"},
  {"date":"2026-12-06","amount_cents":-900,"description":"Shipping label","key":"w2","category":"Shipping labels","tag":"Whatnot"},
  {"date":"2026-12-07","amount_cents":-60000,"description":"Payout","key":"w3","tag":"Whatnot","transfer_to":%s}]', :bank)::jsonb) as r1 \gset
select pg_temp.ok((:'r1'::jsonb->>'added')::int = 3 and (:'r1'::jsonb->>'created')::int = 1, 'Whatnot import: 3 lines, payout made its Bank side: ' || :'r1');
select tfd_ledger_import(:bank, 'bank-dec.csv', '[
  {"date":"2026-12-08","amount_cents":60000,"description":"WHATNOT INC PAYOUT","key":"b1"},
  {"date":"2026-12-09","amount_cents":-30000,"description":"GUSTO PAYROLL 1234","key":"b2"},
  {"date":"2026-12-09","amount_cents":-5000,"description":"ZELLE TO PACKER","key":"b3"},
  {"date":"2026-12-10","amount_cents":-1200,"description":"MYSTERY CO","key":"b4"},
  {"date":"2026-12-10","amount_cents":0,"description":"zero","key":"b5"}]') as r2 \gset
select pg_temp.ok((:'r2'::jsonb->>'paired')::int = 1 and (:'r2'::jsonb->>'review')::int = 2 and (:'r2'::jsonb->>'added')::int = 4, 'bank import: payout adopted the auto side, Zelle + unknown need review: ' || :'r2');
select pg_temp.ok((select count(*) from ledger_entries where deleted_at is null and category = 'Transfer') = 2, 'the payout is ONE transfer: two sides, not doubled');
select pg_temp.ok((select count(distinct transfer_id) from ledger_entries where deleted_at is null and category = 'Transfer') = 1, 'sides paired');
select pg_temp.ok((select tag || '/' || category from ledger_entries where import_key = 'b2') = 'Gusto/Payroll', 'Gusto rule tags payroll');
-- same file again: nothing doubles
select pg_temp.ok((tfd_ledger_import(:bank, 'bank-dec.csv', '[{"date":"2026-12-09","amount_cents":-30000,"description":"GUSTO PAYROLL 1234","key":"b2"}]')->>'skipped')::int = 1, 're-import skipped');

create temp table v as select tfd_ledger_view('2026-12-01', '2026-12-31', null, null) j;
-- bank 2500 − 1000 + 500 − 20 + 600 − 300 − 50 − 12 = 2218; whatnot 800 − 9 − 600 = 191; card −45 → cash 2364
select pg_temp.ok((j->>'cash_cents')::bigint = 236400, 'cash = all accounts: ' || (j->>'cash_cents')) from v;
select pg_temp.ok((select (x->>'balance_cents')::bigint from jsonb_array_elements(j->'accounts') x where x->>'name' = 'Bank') = 221800, 'bank balance') from v;
select pg_temp.ok((select (x->>'balance_cents')::bigint from jsonb_array_elements(j->'accounts') x where x->>'name' = 'Whatnot balance') = 19100, 'Whatnot balance') from v;
select pg_temp.ok((j->'period'->>'income_cents')::bigint = 80000, 'income = the Whatnot sale only (payout not counted again): ' || (j->'period'->>'income_cents')) from v;
select pg_temp.ok((j->'period'->>'expense_cents')::bigint = 100000 + 4500 + 2000 + 900 + 30000, 'expenses (review lines + owner money left out): ' || (j->'period'->>'expense_cents')) from v;
select pg_temp.ok((j->'period'->>'owner_in_cents')::bigint = 50000 and (j->'period'->>'transfer_cents')::bigint = 60000, 'owner money + transfers shown apart') from v;
select pg_temp.ok((j->>'review')::int = 2, 'two lines need review') from v;
select pg_temp.ok((j->'period'->'by_tag'->'Gusto'->>'out')::int = 30000, 'by tag') from v;
select pg_temp.ok((select x->>'other_account' from jsonb_array_elements(j->'entries') x where x->>'description' = 'WHATNOT INC PAYOUT') = 'Whatnot balance', 'transfer shows its other side') from v;
select pg_temp.ok(jsonb_array_length(tfd_ledger_view(null, null, null, 'Gusto')->'entries') = 1, 'filter by tag');

-- a rule fixes review lines; editing an imported line keeps its amount
select pg_temp.ok((tfd_ledger_rule_save(null, 'zelle to packer', null, 'Zelle', 'Payroll', null)->>'applied')::int = 1, 'new rule applies to the review line');
select pg_temp.ok((select category from ledger_entries where import_key = 'b3') = 'Payroll', 'Zelle line now payroll');
select id as b4 from ledger_entries where import_key = 'b4' \gset
select pg_temp.fails(format('select tfd_ledger_entry_save(%s, ''2026-12-10'', %s, ''out'', ''Software'', 999, null, null, null)', :b4, :bank), 'imported amount locked', '%keep their amount%');
select tfd_ledger_entry_save(:b4, '2026-12-10', :bank, 'out', 'Transfer', 1200, null, 'Card payment', :card);
select pg_temp.ok((select count(*) from ledger_entries where deleted_at is null and transfer_id = :b4) = 2, 'review line turned into a transfer to the card (other side created)');
select pg_temp.fails(format('select tfd_ledger_entry_save(%s, ''2026-12-10'', %s, ''out'', ''Software'', 1200, null, null, null)', :b4, :bank), 'transfer halves can''t become something else', '%half of a transfer%');
select pg_temp.ok((tfd_ledger_delete(:b4, 'wrong')->>'removed')::int = 2, 'removing a transfer removes both sides');
select pg_temp.fails('select tfd_ledger_rule_save(null, ''ab'', null, null, ''Ads'', null)', 'rule text too short', '%at least 3%');
select pg_temp.fails('select tfd_ledger_rule_save(null, ''abc'', null, null, null, null)', 'rule needs a category', '%Pick a category%');

-- balance check
select pg_temp.ok((tfd_ledger_check(:bank, '2026-12-10', 221800 + 1200)->>'diff_cents')::bigint = 0, 'statement matches the app (card payment removed)');
select pg_temp.ok((tfd_ledger_check(:wn, '2026-12-07', 19000)->>'diff_cents')::bigint = -100, 'off by $1 shown');
reset role;
select pg_temp.ok((select checked_balance_cents from ledger_accounts where id = :wn) = 19000, 'check saved on the account');
select 'PASSED 0032 ledger accounts + tags';
