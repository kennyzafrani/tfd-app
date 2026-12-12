-- 0023: default weight per category (Kenny, Dec 12 2026), so the receiver never types weight.
-- Admin sets e.g. Sunglasses = 4 oz in Settings → Inventory. On a lot row, a blank weight means "use the category default":
-- it satisfies "Weight required", and confirming the lot gives a new SKU that weight. A weight typed on the row always wins.
-- Existing SKUs keep their weight; one with no weight gets its category default when it comes in again.
-- Categories match ignoring upper/lower case and extra spaces.

create table if not exists category_weights (
  id bigserial primary key, category text not null, weight_oz numeric(8,2) not null check (weight_oz > 0),
  set_by text not null, set_at timestamptz not null default now());
create unique index if not exists category_weights_norm on category_weights (tfd_norm(category));
alter table category_weights enable row level security;
revoke all on category_weights from anon, authenticated;

create or replace function tfd_default_weight(p_category text) returns numeric language sql stable security definer set search_path = public as
  $$ select weight_oz from category_weights where nullif(trim(p_category), '') is not null and tfd_norm(category) = tfd_norm(p_category) $$;

-- Settings list: every category in use (SKUs or lot rows) plus every saved default.
create or replace function tfd_category_weights() returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform tfd_require('admin');
  return coalesce((select jsonb_agg(jsonb_build_object('category', c.category, 'weight_oz', w.weight_oz, 'set_by', w.set_by, 'set_at', w.set_at,
      'skus', (select count(*) from products p where tfd_norm(p.category) = c.n),
      'skus_no_weight', (select count(*) from products p where tfd_norm(p.category) = c.n and p.weight_oz is null))
    order by lower(c.category))
    from (select distinct on (n) n, category from (
            select tfd_norm(category) n, category, 0 pri from category_weights
            union all select tfd_norm(category), trim(category), 1 from products where nullif(trim(category), '') is not null
            union all select tfd_norm(category), trim(category), 2 from receipt_lines where nullif(trim(category), '') is not null) a
          order by n, pri, category) c
    left join category_weights w on tfd_norm(w.category) = c.n), '[]');
end $$;

-- Set (or clear, with a blank weight) a category's default weight.
-- p_fill_blank: also give that weight to SKUs in the category that have no weight yet (logged, restorable from Versions).
create or replace function tfd_category_weight_set(p_category text, p_weight_oz numeric, p_fill_blank boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles; cat text := nullif(trim(p_category), ''); old numeric; filled int := 0;
begin
  me := tfd_require('admin');
  if cat is null then raise exception 'Pick a category'; end if;
  if p_weight_oz is not null and (p_weight_oz <= 0 or p_weight_oz > 9999) then raise exception 'Weight must be more than 0 oz'; end if;
  select weight_oz into old from category_weights where tfd_norm(category) = tfd_norm(cat);
  if p_weight_oz is null then
    delete from category_weights where tfd_norm(category) = tfd_norm(cat);
  else
    insert into category_weights (category, weight_oz, set_by) values (cat, round(p_weight_oz, 2), me.name)
      on conflict (tfd_norm(category)) do update set weight_oz = excluded.weight_oz, set_by = excluded.set_by, set_at = now();
    if p_fill_blank then
      update products set weight_oz = round(p_weight_oz, 2) where tfd_norm(category) = tfd_norm(cat) and weight_oz is null;
      get diagnostics filled = row_count;
    end if;
  end if;
  if old is not distinct from round(p_weight_oz, 2) and filled = 0 then return jsonb_build_object('ok', true, 'unchanged', true, 'filled', 0); end if;
  perform tfd_log(me.name, 'Settings', 'category_weight',
    'Default weight for ' || cat || ': ' || coalesce(old::text || ' oz', 'none') || ' → ' || coalesce(round(p_weight_oz, 2)::text || ' oz', 'none')
      || case when filled > 0 then ' (filled ' || filled || ' SKU(s) with no weight)' else '' end,
    jsonb_build_object('category', cat, 'previous', old, 'next', round(p_weight_oz, 2), 'filled', filled));
  return jsonb_build_object('ok', true, 'filled', filled);
end $$;

-- ---------------------------------------------------------------- lot row check (0003) + confirm (0006), now using the default
create or replace function tfd_line_check(l receipt_lines) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare req text[] := tfd_req(); p products; up products; ip products; probs jsonb := '[]'; cands jsonb := '[]'; conflicts jsonb := '[]';
  dw numeric := tfd_default_weight(l.category); status text; idt text := tfd_full_ident(l.brand, l.model, l.color_code, l.lens_size); f text; lv text; pv text; dup text;
  catfields text[] := array['brand','model','color_code','lens_size','upc','name','color_name','retail_cents','weight_oz','image_url','category','subcategory','specs'];
  reqmap jsonb := '{"brand":"brand","model":"model","color_code":"color_code","lens_size":"lens_size","upc":"upc","name":"name","color_name":"color_name",
    "retail":"retail_cents","weight":"weight_oz","image_url":"image_url","category":"category","subcategory":"subcategory","specs":"specs","bin":"bin_code"}';
  labels jsonb := '{"brand":"Brand","model":"Model #","color_code":"Color code","lens_size":"Lens size","upc":"UPC","name":"Product name","color_name":"Color name",
    "retail":"Retail price","weight":"Weight","image_url":"Image URL","category":"Category","subcategory":"Subcategory","specs":"Specs","bin":"Bin"}';
begin
  if l.map_sku is not null then
    select * into p from products where sku = l.map_sku;
    if p.sku is null then probs := probs || jsonb_build_object('f', null, 'm', 'Matched SKU ' || l.map_sku || ' no longer exists'); end if;
    status := 'existing';
  else
    if l.upc is not null then select * into up from products where upc = l.upc; end if;
    if idt is not null then select * into ip from products where ident = idt; end if;
    if l.confirmed_new then
      status := 'new';
      if up.sku is not null then probs := probs || jsonb_build_object('f', 'upc', 'm', 'UPC is already on SKU ' || up.sku || '. One UPC can''t be on two SKUs. Match it, or fix the UPC'); end if;
      if ip.sku is not null then probs := probs || jsonb_build_object('f', 'brand', 'm', 'Brand, model, color and size already belong to SKU ' || ip.sku || '. Match it, or change a detail'); end if;
    elsif ip.sku is not null and (up.sku is null or up.sku = ip.sku) then
      p := ip; status := 'existing';
    elsif ip.sku is not null then
      status := 'pick'; cands := jsonb_build_array(tfd_cand(up, 'Same UPC'), tfd_cand(ip, 'Same brand, model, color, size'));
      probs := probs || jsonb_build_object('f', 'upc', 'm', 'UPC matches SKU ' || up.sku || ' but the details match SKU ' || ip.sku || '. Pick the right one');
    elsif up.sku is not null then
      status := 'suggest'; cands := jsonb_build_array(tfd_cand(up, 'Same UPC'));
      probs := probs || jsonb_build_object('f', 'upc', 'm', 'Same UPC as SKU ' || up.sku || '. Click Match (or New if it really is a different product)');
    else
      select coalesce(jsonb_agg(tfd_cand(x, 'Same brand + model') order by x.sku), '[]') into cands
        from (select * from products where l.brand is not null and l.model is not null and tfd_norm(brand) = tfd_norm(l.brand) and tfd_norm(model) = tfd_norm(l.model) limit 8) x;
      if jsonb_array_length(cands) > 0 then
        status := 'suggest';
        probs := probs || jsonb_build_object('f', null, 'm', 'Looks like an existing product (same brand + model). Click Match or New');
      else status := 'new'; end if;
    end if;
  end if;

  if status = 'new' then
    for f in select x from jsonb_object_keys(reqmap) x loop
      if f = any(req) and to_jsonb(l) ->> (reqmap->>f) is null and not (f = 'weight' and dw is not null) then   -- blank weight is fine when the category has a default
        probs := probs || jsonb_build_object('f', reqmap->>f, 'm', (labels->>f) || ' is required');
      end if;
    end loop;
  end if;
  if 'invoiced_qty' = any(req) and l.invoiced_qty is null then probs := probs || jsonb_build_object('f', 'invoiced_qty', 'm', 'Invoiced qty is required'); end if;
  if 'received_qty' = any(req) and l.received_qty is null then probs := probs || jsonb_build_object('f', 'received_qty', 'm', 'Received qty is required'); end if;
  if l.unit_cost_cents is null then probs := probs || jsonb_build_object('f', 'unit_cost_cents', 'm', 'Unit cost is required'); end if;
  if l.bin_code is not null and status = 'new' and l.bin_code !~ '^[A-Z0-9][A-Z0-9 ._-]{0,19}$' then
    probs := probs || jsonb_build_object('f', 'bin_code', 'm', 'Bin "' || l.bin_code || '" isn''t a valid bin code (letters, numbers, dashes)'); end if;

  if idt is not null then
    select string_agg(o.line_no::text, ', ') into dup from receipt_lines o where o.receipt_id = l.receipt_id and o.id <> l.id
      and tfd_full_ident(o.brand, o.model, o.color_code, o.lens_size) = idt;
    if dup is not null then probs := probs || jsonb_build_object('f', 'brand', 'm', 'Same product as row ' || dup || '. Combine them into one row'); end if;
  end if;
  if l.upc is not null then
    select string_agg(o.line_no::text, ', ') into dup from receipt_lines o where o.receipt_id = l.receipt_id and o.id <> l.id and o.upc = l.upc;
    if dup is not null then probs := probs || jsonb_build_object('f', 'upc', 'm', 'Same UPC as row ' || dup || '. Combine them into one row'); end if;
  end if;
  if l.map_sku is not null then
    select string_agg(o.line_no::text, ', ') into dup from receipt_lines o where o.receipt_id = l.receipt_id and o.id <> l.id and o.map_sku = l.map_sku;
    if dup is not null then probs := probs || jsonb_build_object('f', null, 'm', 'Row ' || dup || ' is matched to the same SKU. Combine them into one row'); end if;
  end if;

  if status = 'existing' and p.sku is not null then
    foreach f in array catfields loop
      lv := to_jsonb(l) ->> f; pv := to_jsonb(p) ->> f;
      if lv is not null and pv is not null and (case when f in ('retail_cents','weight_oz') then lv::numeric <> pv::numeric else tfd_norm(lv) <> tfd_norm(pv) end) then
        conflicts := conflicts || jsonb_build_object('field', f, 'catalog', pv, 'line', lv);
      end if;
    end loop;
  end if;

  return jsonb_build_object('status', status, 'product', case when p.sku is null then null else tfd_product_json(p) end,
    'candidates', cands, 'conflicts', conflicts, 'problems', probs,
    'default_weight_oz', coalesce(dw, case when p.sku is not null then tfd_default_weight(p.category) end));
end $$;


create or replace function tfd_receipt_confirm(p_id bigint) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles; r receipts; l receipt_lines; chk jsonb; sku_ char(6); issues jsonb; created int := 0; units int := 0; cost bigint := 0; qty int;
  disc jsonb := '[]'; bin_ bigint;
begin
  me := tfd_require('admin');
  select * into r from receipts where id = p_id for update;
  if r.status is distinct from 'draft' then raise exception 'This lot was already confirmed'; end if;
  issues := tfd_lot_issues(p_id);
  if jsonb_array_length(issues) > 0 then raise exception '%', (select string_agg(x, E'\n') from jsonb_array_elements_text(issues) x); end if;
  for l in select * from receipt_lines where receipt_id = p_id order by line_no loop
    chk := tfd_line_check(l);
    qty := coalesce(l.received_qty, l.invoiced_qty, 0);
    if chk->>'status' = 'existing' then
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
    -- a SKU with no weight gets its category's default weight (a typed weight always wins)
    update products set weight_oz = tfd_default_weight(category) where sku = sku_ and weight_oz is null and tfd_default_weight(category) is not null;
    update receipt_lines set result_sku = sku_ where id = l.id;
    if qty > 0 then
      insert into cost_layers (sku, receipt_line_id, unit_cost_cents, qty_in, qty_remaining) values (sku_, l.id, l.unit_cost_cents, qty, qty);
      insert into stock_moves (sku, kind, qty, value_cents, receipt_id, actor, detail)
        values (sku_, 'receipt', qty, qty::bigint * l.unit_cost_cents, p_id, me.name, jsonb_build_object('line', l.line_no, 'unit_cost_cents', l.unit_cost_cents,
          'bin', (select b.code from products p join bins b on b.id = p.bin_id where p.sku = sku_), 'new', chk->>'status' = 'new'));
      units := units + qty; cost := cost + qty::bigint * l.unit_cost_cents;
    end if;
    if l.received_qty is not null and l.invoiced_qty is not null and l.received_qty <> l.invoiced_qty then
      disc := disc || jsonb_build_object('line', l.line_no, 'sku', sku_, 'invoiced', l.invoiced_qty, 'received', l.received_qty); end if;
    if cardinality(l.lists) > 0 then
      update inv_lists set skus = (select array_agg(distinct s) from unnest(skus || sku_) s) where id = any(l.lists) and kind = 'manual';
    end if;
  end loop;
  update receipts set status = 'confirmed', confirmed_by = me.name, confirmed_at = now() where id = p_id;
  perform tfd_log(me.name, 'Inventory', 'receipt_confirm',
    'Lot confirmed: ' || r.name || ', ' || units || ' units, ' || tfd_fmt('x_cents', to_jsonb(cost)) ||
      case when created > 0 then ', ' || created || ' new SKU(s)' else '' end || case when jsonb_array_length(disc) > 0 then ', ' || jsonb_array_length(disc) || ' count difference(s)' else '' end,
    jsonb_build_object('receipt', p_id, 'discrepancies', disc), null, jsonb_build_object('type', 'receipt', 'id', p_id), null, r.source_file);
  return jsonb_build_object('ok', true, 'units', units, 'cost_cents', cost, 'new_skus', created, 'discrepancies', disc,
    'skus', (select jsonb_agg(distinct result_sku) from receipt_lines where receipt_id = p_id and result_sku is not null));
end $$;


revoke execute on function tfd_default_weight(text) from public, anon, authenticated;
revoke execute on function tfd_category_weights(), tfd_category_weight_set(text, numeric, boolean) from public, anon;
grant execute on function tfd_category_weights(), tfd_category_weight_set(text, numeric, boolean) to authenticated;
