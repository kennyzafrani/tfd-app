-- 0038: supplier and invoice # can be edited after a lot is confirmed (Kenny, Dec 24 2026: his first order comes in before he knows either).
-- Before, a confirmed lot could only be renamed. Every change is logged. Stock, cost and the received date are not touched.
-- Replaces tfd_lot_header from 0003; draft lots behave as before.
create or replace function tfd_lot_header(p_id bigint, p_supplier text, p_invoice_no text, p_date date, p_name text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me profiles; r receipts; auto text; nm text; custom boolean;
begin
  me := tfd_require('admin');
  select * into r from receipts where id = p_id for update;
  if r.id is null then raise exception 'No such lot'; end if;
  if r.status = 'draft' then
    auto := tfd_lot_auto_name(p_supplier, p_invoice_no, coalesce(p_date, r.received_date));
    if p_name is null then nm := case when r.name_custom then r.name else auto end; custom := r.name_custom;
    elsif trim(p_name) = '' or trim(p_name) = auto then nm := auto; custom := false;
    else nm := trim(p_name); custom := true; end if;
    update receipts set supplier = nullif(trim(p_supplier), ''), invoice_no = nullif(trim(p_invoice_no), ''), received_date = coalesce(p_date, received_date),
      name = nm, name_custom = custom where id = p_id;
  else
    -- confirmed (0038): supplier and invoice # can still be filled in or corrected; the received date and everything counted stay as confirmed
    if p_date is not null and p_date <> r.received_date then raise exception 'The received date can''t change after the count is confirmed'; end if;
    auto := tfd_lot_auto_name(p_supplier, p_invoice_no, r.received_date);
    if p_name is null then nm := case when r.name_custom then r.name else auto end; custom := r.name_custom;
    elsif trim(p_name) = '' or trim(p_name) = auto then nm := auto; custom := false;
    else nm := trim(p_name); custom := true; end if;
    if nullif(trim(p_supplier), '') is null and 'supplier' = any(tfd_req()) then raise exception 'Supplier is required'; end if;
    if nullif(trim(p_invoice_no), '') is null and 'invoice_no' = any(tfd_req()) then raise exception 'Invoice # is required'; end if;
    if r.supplier is distinct from nullif(trim(p_supplier), '') or r.invoice_no is distinct from nullif(trim(p_invoice_no), '') then
      perform tfd_log(me.name, 'Inventory', 'lot_header', 'Lot "' || r.name || '": supplier ' || coalesce(r.supplier, '(blank)') || ' → ' || coalesce(nullif(trim(p_supplier), ''), '(blank)')
        || ', invoice # ' || coalesce(r.invoice_no, '(blank)') || ' → ' || coalesce(nullif(trim(p_invoice_no), ''), '(blank)'), jsonb_build_object('receipt', p_id));
    end if;
    if nm <> r.name then perform tfd_log(me.name, 'Inventory', 'lot_rename', 'Lot renamed: "' || r.name || '" → "' || nm || '"', jsonb_build_object('receipt', p_id)); end if;
    update receipts set supplier = nullif(trim(p_supplier), ''), invoice_no = nullif(trim(p_invoice_no), ''), name = nm, name_custom = custom where id = p_id;
  end if;
  return jsonb_build_object('ok', true, 'name', (select name from receipts where id = p_id));
end $$;
revoke all on function tfd_lot_header(bigint, text, text, date, text) from public, anon;
grant execute on function tfd_lot_header(bigint, text, text, date, text) to authenticated;
