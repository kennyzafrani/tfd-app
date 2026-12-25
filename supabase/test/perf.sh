#!/usr/bin/env bash
# Speed test: fresh DB with every migration + a year of synthetic data (perf_seed.sql), then times what each page asks the database for.
# Usage: bash supabase/test/perf.sh          (build + time)
#        bash supabase/test/perf.sh time     (time again, same data)
#        bash supabase/test/perf.sh pages    (open every page in a real browser, same data)
set -u
cd "$(dirname "$0")/.."
source test/pg.sh
DB=tfd_perf
if [ "${1:-}" = pages ]; then
  export NODE_PATH=$(npm root -g); node test/fake_supabase.js /home/postgres $DB 8899 >/tmp/fake_stack.log 2>&1 & STACK=$!
  sleep 1; node test/perf_pages.js; kill $STACK; exit
fi
if [ "${1:-}" != time ]; then
  $P -d postgres -c "drop database if exists $DB" -c "create database $DB" >/dev/null 2>&1
  for f in test/supabase_stub.sql migrations/*.sql test/perf_seed.sql; do $P -d $DB -v ON_ERROR_STOP=1 -f $f >/dev/null 2>/tmp/perf_err.log || { echo "✗ setup failed on $f"; grep ERROR /tmp/perf_err.log | head; exit 1; }; done
fi
$P -d $DB -f test/perf_time.sql 2>&1
$P -d $DB -f test/perf_writes.sql 2>&1
