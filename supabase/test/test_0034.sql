-- 0034 checks: AI receiving rules setting. Synthetic data only.
\set ON_ERROR_STOP on
create or replace function pg_temp.ok(c boolean, m text) returns void language plpgsql as $$ begin if c is not true then raise exception 'FAILED: %', m; end if; end $$;
create or replace function pg_temp.fails(sql text, m text, pattern text default '%') returns void language plpgsql as $$
begin execute sql; raise exception 'FAILED (expected an error): %', m;
exception when others then if sqlerrm like 'FAILED%' then raise; end if;
  if sqlerrm not like pattern then raise exception 'FAILED: % (wrong error: %)', m, sqlerrm; end if; end $$;
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000a', false);
select pg_temp.ok(tfd_settings()->'settings'->'ai_receiving'->'rules' = '[]'::jsonb, 'starts with no rules');
select tfd_set_setting('ai_receiving', '{"rules":["  Rule one ", "", "Rule two", "Rule one"]}');
select pg_temp.ok(tfd_settings()->'settings'->'ai_receiving'->'rules' = '["Rule one","Rule two"]'::jsonb, 'trimmed, blanks + repeats dropped, order kept: ' || (tfd_settings()->'settings'->'ai_receiving'->'rules')::text);
select pg_temp.fails($q$select tfd_set_setting('ai_receiving', '{"rules":"one"}')$q$, 'rules must be a list', '%must be a list%');
reset role;
select pg_temp.ok((select count(*) from activity_log where action = 'setting_change' and summary like 'AI receiving rules:%') = 1, 'change logged');
select pg_temp.ok(not has_function_privilege('anon', 'tfd_set_setting(text,jsonb,timestamptz,text)', 'execute'), 'anon can''t save settings');
-- a streamer can't read or save it
set role authenticated; select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-00000000000b', false);
select pg_temp.fails($q$select tfd_set_setting('ai_receiving', '{"rules":[]}')$q$, 'streamer can''t save rules');
select pg_temp.fails($q$select tfd_settings()$q$, 'streamer can''t read settings');
reset role;
select 'ALL 0034 CHECKS PASSED';
