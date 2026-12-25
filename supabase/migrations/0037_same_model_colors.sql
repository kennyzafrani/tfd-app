-- 0037: a lot can hold several colors / sizes of the same NEW model (found Dec 25 2026 testing Kenny's first real order, 661 rows).
-- Confirm checked each row again while it was creating SKUs, so the 2nd color of a new model saw the 1st one (made a moment earlier in
-- the same confirm) as "Looks like an existing product" and stopped with "Row N still needs Match or New", although the draft page
-- showed nothing to fix. Now all rows are checked once, before any SKU is made. Function fix only: no data or rule changes.
-- Replaces tfd_receipt_confirm from 0024 with only that change.
create or replace function tfd_receipt_confirm(p_id bigint) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles; r receipts; l receipt_lines; chk jsonb; sku_ char(6); issues jsonb; created int := 0; units int := 0; cost bigint := 0; qty int;
  disc jsonb := '[]'; bin_ bigint; pend int := 0; checks jsonb;
begin
  me := tfd_require('admin');
  select * into r from receipts where id = p_id for update;
  if r.status is distinct from 'draft' then raise exception 'This lot was already confirmed'; end if;
  issues := tfd_lot_issues(p_id);
  if jsonb_array_length(issues) > 0 then raise exception '%', (select string_agg(x, E'\n') from jsonb_array_elements_text(issues) x); end if;
  -- every row is judged against the catalog as it was BEFORE this lot (what the draft page showed), not against SKUs made a moment ago by earlier rows (0037)
  select jsonb_object_agg(x.id::text, tfd_line_check(x)) into checks from receipt_lines x where x.receipt_id = p_id;
  for l in select * from receipt_lines where receipt_id = p_id order by not_on_invoice, line_no loop   -- invoiced rows first, so a "twin" row finds its SKU
    chk := checks -> l.id::text;
    qty := coalesce(l.received_qty, l.invoiced_qty, 0);
    if chk->>'status' = 'twin' then
      select result_sku into sku_ from receipt_lines where receipt_id = p_id and line_no = (chk->>'twin_line')::int;
      if sku_ is null then raise exception 'Row % is the same product as row %, which has nothing received. Put the units on row % instead', l.line_no, chk->>'twin_line', chk->>'twin_line'; end if;
    elsif chk->>'status' = 'existing' then
      sku_ := chk->'product'->>'sku';
      -- sold-out SKU coming back: it goes into the bin chosen on the lot row (never assumed)
      if tfd_on_hand(sku_) = 0 and l.bin_code is not null then
        bin_ := tfd_bin_id(l.bin_code, me.name);
        if bin_ is distinct from (select bin_id from products where sku = sku_) then
          insert into stock_moves (sku, kind, qty, actor, detail) values (sku_, 'bin_move', 0, me.name,
            jsonb_build_object('from', (select b.code from products p join bins b on b.id = p.bin_id where p.sku = sku_), 'to', l.bin_code, 'lot', p_id));
          update products set bin_id = bin_ where sku = sku_;
        end if;
      end if;
      if l.update_catalog then
        update products set name = coalesce(l.name, name), color_name = coalesce(l.color_name, color_name), retail_cents = coalesce(l.retail_cents, retail_cents),
          weight_oz = coalesce(l.weight_oz, weight_oz), image_url = coalesce(l.image_url, image_url), category = coalesce(l.category, category),
          subcategory = coalesce(l.subcategory, subcategory), specs = coalesce(l.specs, specs) where sku = sku_;
      end if;
    elsif chk->>'status' = 'new' then
      if qty = 0 then
        if coalesce(l.invoiced_qty, 0) > 0 then disc := disc || jsonb_build_object('line', l.line_no, 'sku', null, 'invoiced', l.invoiced_qty, 'received', 0); end if;
        continue;
      end if;
      sku_ := tfd_next_sku();
      bin_ := tfd_bin_id(coalesce(l.bin_code, 'NOT_ASSIGNED'), me.name);
      insert into products (sku, brand, model, color_code, lens_size, ident, name, color_name, retail_cents, weight_oz, image_url, category, subcategory, upc, specs, bin_id)
        values (sku_, l.brand, l.model, l.color_code, l.lens_size, tfd_full_ident(l.brand, l.model, l.color_code, l.lens_size),
          l.name, l.color_name, l.retail_cents, coalesce(l.weight_oz, tfd_default_weight(l.category)), l.image_url, l.category, l.subcategory, l.upc, l.specs, bin_);
      created := created + 1;
    else
      raise exception 'Row % still needs Match or New', l.line_no;
    end if;
    -- a SKU with no weight gets its category's default weight (a typed weight always wins) (0023)
    update products set weight_oz = tfd_default_weight(category) where sku = sku_ and weight_oz is null and tfd_default_weight(category) is not null;
    update receipt_lines set result_sku = sku_ where id = l.id;
    if qty > 0 then
      insert into cost_layers (sku, receipt_line_id, unit_cost_cents, qty_in, qty_remaining) values (sku_, l.id, l.unit_cost_cents, qty, qty);
      insert into stock_moves (sku, kind, qty, value_cents, receipt_id, actor, detail)
        values (sku_, 'receipt', qty, qty::bigint * l.unit_cost_cents, p_id, me.name, jsonb_build_object('line', l.line_no, 'unit_cost_cents', l.unit_cost_cents, 'cost_pending', l.unit_cost_cents is null, 'not_on_invoice', l.not_on_invoice,
          'bin', (select b.code from products p join bins b on b.id = p.bin_id where p.sku = sku_), 'new', chk->>'status' = 'new'));
      units := units + qty; cost := cost + qty::bigint * coalesce(l.unit_cost_cents, 0);
      if l.unit_cost_cents is null then pend := pend + qty; end if;
    end if;
    if l.not_on_invoice then
      disc := disc || jsonb_build_object('line', l.line_no, 'sku', sku_, 'invoiced', 0, 'received', qty, 'not_on_invoice', true, 'cost_pending', l.unit_cost_cents is null);
    elsif l.received_qty is not null and l.invoiced_qty is not null and l.received_qty <> l.invoiced_qty then
      disc := disc || jsonb_build_object('line', l.line_no, 'sku', sku_, 'invoiced', l.invoiced_qty, 'received', l.received_qty); end if;
    if cardinality(l.lists) > 0 then
      update inv_lists set skus = (select array_agg(distinct s) from unnest(skus || sku_) s) where id = any(l.lists) and kind = 'manual';
    end if;
  end loop;
  update receipts set status = 'confirmed', confirmed_by = me.name, confirmed_at = now() where id = p_id;
  perform tfd_log(me.name, 'Inventory', 'receipt_confirm',
    'Lot confirmed: ' || r.name || ', ' || units || ' units, ' || tfd_fmt('x_cents', to_jsonb(cost)) ||
      case when created > 0 then ', ' || created || ' new SKU(s)' else '' end || case when jsonb_array_length(disc) > 0 then ', ' || jsonb_array_length(disc) || ' count difference(s)' else '' end ||
      case when pend > 0 then ', ' || pend || ' unit(s) with cost pending (blocked from shows until cost is entered)' else '' end,
    jsonb_build_object('receipt', p_id, 'discrepancies', disc), null, jsonb_build_object('type', 'receipt', 'id', p_id), null, r.source_file);
  return jsonb_build_object('ok', true, 'units', units, 'cost_cents', cost, 'new_skus', created, 'discrepancies', disc, 'cost_pending_units', pend,
    'skus', (select jsonb_agg(distinct result_sku) from receipt_lines where receipt_id = p_id and result_sku is not null));
end $$;
revoke all on function tfd_receipt_confirm(bigint) from public, anon;
grant execute on function tfd_receipt_confirm(bigint) to authenticated;
