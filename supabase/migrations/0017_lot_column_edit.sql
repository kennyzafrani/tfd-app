-- 0017: mass edit on draft lots: set one column (weight, category, bin, cost...) for every row at once, or only the empty cells.
create or replace function tfd_receipt_column_set(p_id bigint, p_field text, p_value text, p_only_empty boolean default false) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); r receipts; l receipt_lines; v receipt_lines; n int := 0;
  allowed text[] := array['brand','model','color_code','lens_size','upc','name','color_name','invoiced_qty','received_qty','unit_cost_cents',
                          'retail_cents','weight_oz','category','subcategory','specs','image_url','bin_code'];
  labels jsonb := '{"brand":"Brand","model":"Model #","color_code":"Color code","lens_size":"Lens size","upc":"UPC","name":"Product name","color_name":"Color name",
    "invoiced_qty":"Invoiced qty","received_qty":"Received qty","unit_cost_cents":"Unit cost","retail_cents":"Retail","weight_oz":"Weight","category":"Category",
    "subcategory":"Subcategory","specs":"Specs","image_url":"Image URL","bin_code":"Bin"}';
begin
  select * into r from receipts where id = p_id;
  if r.id is null then raise exception 'No such lot'; end if;
  if r.status <> 'draft' then raise exception 'Only draft lots can be changed'; end if;
  if not (p_field = any(allowed)) then raise exception 'That column can''t be mass edited'; end if;
  if p_field in ('invoiced_qty','received_qty','unit_cost_cents','retail_cents') and nullif(trim(p_value), '') is not null and trim(p_value) !~ '^[0-9]+$' then
    raise exception 'Enter a whole number'; end if;
  if p_field = 'weight_oz' and nullif(trim(p_value), '') is not null and trim(p_value) !~ '^[0-9]+(\.[0-9]+)?$' then raise exception 'Enter a number'; end if;
  for l in select * from receipt_lines where receipt_id = p_id order by line_no loop
    if p_only_empty and to_jsonb(l) ->> p_field is not null then continue; end if;
    v := tfd_line_values(to_jsonb(l) || jsonb_build_object(p_field, p_value));   -- same cleanup as typing it into the cell
    execute format('update receipt_lines set %I = ($1::receipt_lines).%I where id = $2', p_field, p_field) using v, l.id;
    n := n + 1;
  end loop;
  perform tfd_log(me.name, 'Inventory', 'lot_column_set', (labels->>p_field) || ' set to "' || coalesce(nullif(trim(p_value), ''), '(blank)') || '" on ' || n || ' row(s)' ||
    case when p_only_empty then ' (empty cells only)' else '' end || ' of lot ' || r.name, jsonb_build_object('receipt', p_id, 'field', p_field, 'value', p_value, 'rows', n));
  return jsonb_build_object('ok', true, 'rows', n);
end $$;
grant execute on function tfd_receipt_column_set(bigint, text, text, boolean) to authenticated;
