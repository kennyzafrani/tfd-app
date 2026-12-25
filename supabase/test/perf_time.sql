-- ms per page request (second run, so caches are warm) and the size of the answer in KB
set request.jwt.claim.sub = '00000000-0000-4000-8000-0000000000aa';
create or replace function pg_temp.t(label text, q text, n int default 2) returns text language plpgsql as $$
declare a timestamptz; o text; best numeric := 1e9;
begin
  for i in 1..n loop a := clock_timestamp(); execute q into o; best := least(best, extract(epoch from clock_timestamp() - a) * 1000); end loop;
  return rpad(label, 26) || lpad(round(best)::text, 7) || ' ms ' || lpad(round(length(coalesce(o, '')) / 1024.0)::text, 6) || ' KB';
exception when others then return rpad(label, 26) || ' ERROR ' || sqlerrm; end $$;
set jit = off; set statement_timeout = '30s';   -- 30 s is the live limit: past it the page fails
select pg_temp.t('state', 'select tfd_state()');
select pg_temp.t('field_values', 'select tfd_field_values()');
select pg_temp.t('lots list', 'select tfd_receipts()');
select pg_temp.t('lot (confirmed)', 'select tfd_receipt((select min(id) from receipts))');
select pg_temp.t('lot (700-row draft)', 'select tfd_receipt((select max(id) from receipts))');
select pg_temp.t('stock', 'select tfd_stock()');
select pg_temp.t('platforms split_data', 'select tfd_split_data()');
select pg_temp.t('split_rules', 'select tfd_split_rules()');
select pg_temp.t('sku_history', 'select tfd_sku_history(''100200'')');
select pg_temp.t('bins', 'select tfd_bins()');
select pg_temp.t('versions', 'select tfd_versions(500)');
select pg_temp.t('whatnot_export', 'select tfd_whatnot_export(null)');
select pg_temp.t('inventory_value', 'select tfd_inventory_value()');
select pg_temp.t('dashboard (30 days)', format('select tfd_dashboard(%L)', jsonb_build_object('from', current_date - 30, 'to', current_date)));
select pg_temp.t('dashboard (all time)', 'select tfd_dashboard(''{}'')');
select pg_temp.t('returns_summary', 'select tfd_returns_summary(null, null)');
select pg_temp.t('shows', 'select tfd_shows()');
select pg_temp.t('lineup_options', 'select tfd_lineup_options()');
select pg_temp.t('show page (live)', 'select tfd_show((select max(id) from shows))');
select pg_temp.t('show page (finalized)', 'select tfd_show((select min(id) from shows))');
select pg_temp.t('show_catalog (live)', 'select tfd_show_catalog((select max(id) from shows))');
select pg_temp.t('show_review', 'select tfd_show_review((select max(id) - 1 from shows))');
select pg_temp.t('show_mapping', 'select tfd_show_mapping((select min(id) from shows))');
select pg_temp.t('pack_queue', 'select tfd_pack_queue()');
select pg_temp.t('pack_data', 'select tfd_pack_data()');
select pg_temp.t('pick_list', 'select tfd_pick_list()');
select pg_temp.t('pack_lookup', 'select tfd_pack_lookup(''TRK22X7'')');
select pg_temp.t('photos_expired', 'select tfd_photos_expired()');
select pg_temp.t('payroll (30 days)', 'select tfd_payroll(current_date - 30, current_date)');
select pg_temp.t('ledger (month)', 'select tfd_ledger_view(current_date - 30, current_date, null, null)');
select pg_temp.t('ledger (all)', 'select tfd_ledger_view(null, null, null, null)');
select pg_temp.t('activity', 'select tfd_activity(''{"grouped":true}'')');
select pg_temp.t('activity adjustments', 'select tfd_activity(''{"actions":["adjust_out","adjust_in"]}'')');
select pg_temp.t('settings', 'select tfd_settings()');
select pg_temp.t('return_lookup', 'select tfd_return_lookup(''O5000'')');
