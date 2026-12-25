#!/usr/bin/env bash
# End-to-end browser tests: fresh DB with every migration, the fake Supabase/Netlify stack on :8899, then Playwright.
# Usage: bash supabase/test/run_e2e.sh            (all)
#        bash supabase/test/run_e2e.sh e2e_pack   (one)
set -u
cd "$(dirname "$0")/.."
source test/pg.sh
export NODE_PATH=$(npm root -g)
TESTS=${1:-"e2e_lots e2e e2e_import e2e_pack e2e_pay e2e_plat e2e_ledger e2e_whatnot e2e_weight e2e_subst e2e_extra e2e_dbl e2e_ai e2e_big e2e_op e2e_skuplat e2e_speed"}
FAILED=0
for t in $TESTS; do
  DB=tfd_e2e
  $P -d postgres -c "drop database if exists $DB" -c "create database $DB" >/dev/null 2>&1
  for f in test/supabase_stub.sql migrations/*.sql; do $P -d $DB -v ON_ERROR_STOP=1 -f $f >/dev/null 2>&1 || { echo "✗ setup failed on $f"; exit 1; }; done
  node test/fake_supabase.js /home/postgres $DB 8899 > /tmp/fake_stack.log 2>&1 & STACK=$!
  sleep 1
  out=$(timeout 600 node test/$t.js 2>&1); code=$?
  kill $STACK 2>/dev/null; wait $STACK 2>/dev/null
  logs=$(ls -t test/*.log 2>/dev/null | head -1)
  if [ $code -eq 0 ]; then echo "✓ $t"; else echo "✗ $t"; echo "$out" | tail -5; [ -n "$logs" ] && tail -3 "$logs"; FAILED=1; fi
done
[ $FAILED -eq 0 ] && echo "ALL BROWSER TESTS PASSED" || { echo "SOME BROWSER TESTS FAILED"; exit 1; }
