-- ms for the actions people wait on (each rolled back). Run by perf.sh.
set request.jwt.claim.sub = '00000000-0000-4000-8000-0000000000aa';
set client_min_messages = error; set jit = off; set statement_timeout = '30s';
create or replace function pg_temp.w(label text, q text) returns text language plpgsql as $$
declare a timestamptz := clock_timestamp(); o text; e text;
begin
  begin execute q into o; e := round(extract(epoch from clock_timestamp() - a) * 1000)::text || ' ms'; raise exception 'undo_it';
  exception when others then if sqlerrm <> 'undo_it' then e := 'ERROR ' || left(sqlerrm, 160); end if; end;
  return rpad(label, 26) || lpad(e, 10);
end $$;
select pg_temp.w('scan (live show)', 'select tfd_scan((select max(id) from shows), ''100900'')');
select pg_temp.w('move one SKU', 'select tfd_split_set(''100902'', 5, 5)');
select pg_temp.w('adjustment', 'select tfd_adjust(''100903'', ''out'', 1, ''damaged'', null, true)');
select pg_temp.w('finalize a show', 'select tfd_show_finalize((select max(id) from shows where status = ''matched''))');
select pg_temp.w('split Update (all SKUs)', 'select tfd_split_update(60, 40, null, true)');
select pg_temp.w('confirm 700-row lot', 'select tfd_receipt_confirm((select max(id) from receipts))');
select pg_temp.w('save one lot row', 'select tfd_receipt_line_save((select max(id) from receipts), (select max(id) from receipt_lines), ''{"received_qty":4}'')');
