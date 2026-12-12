-- 0028: put back the per-row "cost_pending" flag on tfd_receipt (Dec 12 2026).
-- 0024 (receiving substitutions) and 0026 (duplicate invoice warning) were built in parallel and both replaced
-- tfd_receipt. 0026 ran last and dropped 0024's cost_pending flag, so a confirmed lot no longer showed
-- "Cost pending · not in shows" or the "Enter cost" button. This version keeps both: cost_pending + warnings.
create or replace function tfd_receipt(p_id bigint) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r receipts;
begin
  perform tfd_require('admin');
  select * into r from receipts where id = p_id;
  if r.id is null then raise exception 'No such lot'; end if;
  return to_jsonb(r) || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(to_jsonb(l) || jsonb_build_object('cost_pending', l.not_on_invoice and l.unit_cost_cents is null, 'check', case when r.status = 'draft' then tfd_line_check(l) else null end) order by l.line_no) from receipt_lines l where l.receipt_id = p_id), '[]'),
    'photos', coalesce((select jsonb_agg(to_jsonb(ph) order by ph.id) from lot_photos ph where ph.receipt_id = p_id), '[]'),
    'issues', case when r.status = 'draft' then tfd_lot_issues(p_id) else '[]' end,
    'warnings', case when r.status = 'draft' then tfd_lot_warnings(p_id) else '[]' end,
    'required', to_jsonb(tfd_req()));
end $$;
revoke all on function tfd_receipt(bigint) from public, anon;
grant execute on function tfd_receipt(bigint) to authenticated;
