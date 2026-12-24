-- 0035: lot defaults (Kenny, Dec 24 2026). Settings → Inventory → "Lot defaults": a value for any lot field that fills a blank
-- cell when a row is added to a draft lot (New lot rows, CSV import, Receive with AI, + Add row). Filled in for real, so it shows
-- on the draft and can be changed or cleared per row like anything typed. Blank default = nothing filled. Applies to new rows from
-- now on; rows already on a draft don't change. Also a default Supplier for a new lot with none typed.
-- Kenny's choice: NO defaults for UPC, received qty or unit cost (stock/cost must come from the count + invoice). Adding one later =
-- a key in the setting + a line in tfd_lot_fill. "Not on invoice" and the automatic product name have no default either.
-- Stored as text in the field's own units ($ for retail, oz for weight); bad numbers are skipped, never guessed.
-- Replaces tfd_receipt_create and tfd_receipt_line_save from 0024 (live copies checked identical Dec 24) with only those changes.

insert into setting_defaults (key, label, value) values ('lot_defaults', 'Lot defaults',
  '{"supplier":"","brand":"","model":"","color_code":"","color_name":"","lens_size":"","invoiced_qty":"","retail":"","weight":"","image_url":"","category":"","subcategory":"","specs":"","bin":""}')
  on conflict (key) do nothing;
insert into settings_history (key, value, effective_from, set_by, reason)
  select 'lot_defaults', value, '2000-01-01', 'system', 'default' from setting_defaults where key = 'lot_defaults'
  and not exists (select 1 from settings_history where key = 'lot_defaults');

-- one field's default (null = none)
create or replace function tfd_lot_default(f text) returns text language sql stable security definer set search_path = public as
  $$ select nullif(trim(tfd_get_setting('lot_defaults') ->> f), '') $$;

-- a lot row (as sent by the website) with its blank cells filled from the defaults
create or replace function tfd_lot_fill(l jsonb) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare d jsonb := coalesce(tfd_get_setting('lot_defaults'), '{}'); o jsonb := coalesce(l, '{}'); k text; v text;
  txt text[] := array['brand','model','color_code','color_name','lens_size','image_url','category','subcategory','specs'];
begin
  foreach k in array txt loop
    v := nullif(trim(d->>k), '');
    if v is not null and nullif(trim(o->>k), '') is null then o := o || jsonb_build_object(k, v); end if;
  end loop;
  v := nullif(trim(d->>'bin'), '');
  if v is not null and nullif(trim(o->>'bin_code'), '') is null then o := o || jsonb_build_object('bin_code', upper(v)); end if;
  v := nullif(trim(d->>'invoiced_qty'), '');
  if v ~ '^[0-9]{1,6}$' and nullif(o->>'invoiced_qty', '') is null then o := o || jsonb_build_object('invoiced_qty', v::int); end if;
  v := replace(nullif(trim(d->>'retail'), ''), '$', '');
  if v ~ '^[0-9]{1,7}(\.[0-9]{1,2})?$' and nullif(o->>'retail_cents', '') is null then o := o || jsonb_build_object('retail_cents', round(v::numeric * 100)::int); end if;
  v := nullif(trim(d->>'weight'), '');
  if v ~ '^[0-9]{1,4}(\.[0-9]{1,2})?$' and nullif(o->>'weight_oz', '') is null then o := o || jsonb_build_object('weight_oz', v::numeric); end if;
  return o;
end $$;
revoke all on function tfd_lot_default(text), tfd_lot_fill(jsonb) from public, anon, authenticated;

create or replace function tfd_receipt_create(p_supplier text, p_invoice_no text, p_date date, p_lines jsonb default '[]', p_source_file text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare me profiles; rid bigint; l jsonb; v receipt_lines; n int := 0; d date := coalesce(p_date, current_date);
  sup text := coalesce(nullif(trim(p_supplier), ''), tfd_lot_default('supplier'));   -- blank supplier = the default (0035)
begin
  me := tfd_require('admin');
  insert into receipts (supplier, invoice_no, received_date, source_file, created_by, name)
    values (nullif(trim(sup), ''), nullif(trim(p_invoice_no), ''), d, p_source_file, me.name, tfd_lot_auto_name(sup, p_invoice_no, d)) returning id into rid;
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]')) loop
    n := n + 1; v := tfd_line_values(tfd_lot_fill(l));   -- blank cells get the lot defaults (0035)
    insert into receipt_lines (receipt_id, line_no, brand, model, color_code, lens_size, name, color_name, retail_cents, weight_oz, image_url, category, subcategory, upc, specs, bin_code, lists, invoiced_qty, received_qty, unit_cost_cents, not_on_invoice)
      values (rid, n, v.brand, v.model, v.color_code, v.lens_size, v.name, v.color_name, v.retail_cents, v.weight_oz, v.image_url, v.category, v.subcategory, v.upc, v.specs, v.bin_code, v.lists, v.invoiced_qty, v.received_qty, v.unit_cost_cents, v.not_on_invoice);
  end loop;
  perform tfd_log(me.name, 'Inventory', 'receipt_draft', 'Lot draft started: ' || tfd_lot_auto_name(sup, p_invoice_no, d) || ' (' || n || ' SKU rows)',
    jsonb_build_object('receipt', rid), null, null, null, p_source_file);
  return rid;
end $$;
create or replace function tfd_receipt_line_save(p_receipt_id bigint, p_line_id bigint, p_fields jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v receipt_lines; id_ bigint := p_line_id;
begin
  perform tfd_require('admin');
  if not exists (select 1 from receipts where id = p_receipt_id and status = 'draft') then raise exception 'Only draft lots can be changed'; end if;
  v := tfd_line_values(case when id_ is null then tfd_lot_fill(p_fields) else p_fields end);   -- a NEW row gets the lot defaults; later edits (even clearing a cell) stay as typed (0035)
  if id_ is null then
    insert into receipt_lines (receipt_id, line_no) values (p_receipt_id, coalesce((select max(line_no) from receipt_lines where receipt_id = p_receipt_id), 0) + 1) returning id into id_;
  end if;
  update receipt_lines set brand = v.brand, model = v.model, color_code = v.color_code, lens_size = v.lens_size, name = v.name, color_name = v.color_name,
    retail_cents = v.retail_cents, weight_oz = v.weight_oz, image_url = v.image_url, category = v.category, subcategory = v.subcategory, upc = v.upc, specs = v.specs,
    bin_code = v.bin_code, lists = v.lists, invoiced_qty = v.invoiced_qty, received_qty = v.received_qty, unit_cost_cents = v.unit_cost_cents, not_on_invoice = v.not_on_invoice,
    map_sku = nullif(p_fields->>'map_sku', '')::char(6), confirmed_new = coalesce((p_fields->>'confirmed_new')::boolean, false),
    update_catalog = coalesce((p_fields->>'update_catalog')::boolean, false)
  where id = id_ and receipt_id = p_receipt_id;
  if not found then raise exception 'No such row'; end if;
  return id_;
end $$;

revoke all on function tfd_receipt_create(text, text, date, jsonb, text), tfd_receipt_line_save(bigint, bigint, jsonb) from public, anon;
grant execute on function tfd_receipt_create(text, text, date, jsonb, text), tfd_receipt_line_save(bigint, bigint, jsonb) to authenticated;
