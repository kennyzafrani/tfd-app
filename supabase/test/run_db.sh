#!/usr/bin/env bash
# Database tests: fresh throwaway Postgres DB → Supabase stand-in → every migration → every SQL test → safe-update lint.
# Usage: bash supabase/test/run_db.sh            (needs Postgres 16; starts a private server on socket /home/postgres, port 5499)
set -u
cd "$(dirname "$0")/.."
source test/pg.sh
DB=tfd_dbtest
$P -d postgres -c "drop database if exists $DB" -c "create database $DB" >/dev/null
run() { out=$($P -d $DB -v ON_ERROR_STOP=1 -f "$1" 2>&1); code=$?; if [ $code -ne 0 ]; then echo "✗ $1"; echo "$out" | grep -iE "error|FAILED" | head -5; FAILED=1; else echo "$out" | grep -E "PASSED" | sed "s|^|✓ $1: |"; fi; }
FAILED=0
run test/supabase_stub.sql
# each phase's tests run right after the migrations they were written for (later migrations change behavior on purpose)
step() { for m in $1; do run migrations/${m}_*.sql; done; for t in $2; do run test/$t.sql; done; }
step "0001" "test_phase1"
step "0002" "test_phase2"
step "0003" "test_phase3"
step "0004 0005 0006" ""
step "0007" "test_shows"
step "0008" "test_show_flow"
step "0009 0010 0011 0012" "test_show_import test_dashboard"
step "0013 0014" "test_fulfillment"
step "0015" "test_payroll"
for m in 0016 0017 0018 0019 0020 0021 0022 0023 0024 0025; do f=$(ls migrations/${m}_*.sql 2>/dev/null) || continue; run $f; [ -f test/test_$m.sql ] && run test/test_$m.sql; done
run test/safeupdate_lint.sql
[ $FAILED -eq 0 ] && echo "ALL DATABASE TESTS PASSED" || { echo "SOME DATABASE TESTS FAILED"; exit 1; }
