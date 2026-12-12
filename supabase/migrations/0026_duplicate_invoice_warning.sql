-- 0026: warn (never block) when a lot's invoice # is already on another lot from the same supplier (Kenny, Dec 12 2026).
-- Invoice #s are compared ignoring case, spaces and punctuation ("INV-1042" = "inv 1042"). A lot with no supplier is compared
-- by invoice # alone. The warning shows on the draft and in the Confirm count box; it doesn't stop the confirm.
create or replace function tfd_invoice_key(t text) returns text language sql immutable as
  $$ select nullif(lower(regexp_replace(coalesce(t, ''), '[^A-Za-z0-9]', '', 'g')), '') $$;

create or replace function tfd_lot_warnings(p_id bigint) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r receipts; k text;
begin
  select * into r from receipts where id = p_id;
  k := tfd_invoice_key(r.invoice_no);
  if r.id is null or k is null then return '[]'; end if;
  return coalesce((select jsonb_agg(to_jsonb('Invoice # ' || r.invoice_no || ' is already on lot "' || o.name || '" (' ||
      case when o.status = 'confirmed' then 'confirmed ' || to_char(o.confirmed_at at time zone 'America/New_York', 'Mon DD') else o.status end ||
      '). Make sure this isn''t the same shipment twice.') order by o.id)
    from receipts o where o.id <> r.id and tfd_invoice_key(o.invoice_no) = k
      and (r.supplier is null or o.supplier is null or tfd_norm(o.supplier) = tfd_norm(r.supplier))), '[]');
end $$;
revoke all on function tfd_invoice_key(text), tfd_lot_warnings(bigint) from public, anon, authenticated;

create or replace function tfd_receipt(p_id bigint) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r receipts;
begin
  perform tfd_require('admin');
  select * into r from receipts where id = p_id;
  if r.id is null then raise exception 'No such lot'; end if;
  return to_jsonb(r) || jsonb_build_object(
    'lines', coalesce((select jsonb_agg(to_jsonb(l) || jsonb_build_object('check', case when r.status = 'draft' then tfd_line_check(l) else null end) order by l.line_no) from receipt_lines l where l.receipt_id = p_id), '[]'),
    'photos', coalesce((select jsonb_agg(to_jsonb(ph) order by ph.id) from lot_photos ph where ph.receipt_id = p_id), '[]'),
    'issues', case when r.status = 'draft' then tfd_lot_issues(p_id) else '[]' end,
    'warnings', case when r.status = 'draft' then tfd_lot_warnings(p_id) else '[]' end,
    'required', to_jsonb(tfd_req()));
end $$;
