# Starts (once) a private Postgres 16 for tests: socket /home/postgres, port 5499. Sourced by run_db.sh and run_e2e.sh.
PGBIN=/usr/lib/postgresql/16/bin
if [ ! -d /home/postgres/pgdata ]; then
  mkdir -p /home/postgres && chown postgres /home/postgres
  su postgres -c "$PGBIN/initdb -D /home/postgres/pgdata -U postgres -A trust" >/dev/null
fi
if ! su postgres -c "$PGBIN/pg_ctl -D /home/postgres/pgdata status" >/dev/null 2>&1; then
  su postgres -c "$PGBIN/pg_ctl -D /home/postgres/pgdata -o '-p 5499 -k /home/postgres' -l /home/postgres/log start" >/dev/null; sleep 2
fi
P="psql -h /home/postgres -p 5499 -U postgres -qAt"
