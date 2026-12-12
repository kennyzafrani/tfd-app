-- 0024: Receiving substitutions (Kenny, Dec 12 2026). Runs AFTER 0023 (category weight): keeps its tfd_line_check / tfd_receipt_confirm changes.
-- Wrong item received: the invoiced row gets Received 0 (short), and the item that actually came in is added as its own row
-- ticked "Not on invoice". Its cost may be left blank = COST PENDING (never assume the invoiced row's price: the substitute may not be billed).
-- Kenny's choice: a SKU with cost pending is BLOCKED from shows (scan, bundles, buyer's choice, Whatnot export) until its cost is entered.
-- Its units can't leave stock (show sale or adjustment) either, so no sale or write-off ever happens without a known cost.
-- Cost is entered later on the lot (tfd_lot_cost_set). Lot report and Stock show "cost pending"; floors stay blank until then.

alter table receipt_lines add column if not exists not_on_invoice boolean not null default false;
alter table cost_layers alter column unit_cost_cents drop not null;   -- null = cost pending (only on a lot row that isn't on the invoice)

create or replace function tfd_cost_pending(p_sku text) returns boolean language sql stable security definer set search_path = public as
  $$ select exists (select 1 from cost_layers where sku = p_sku and qty_remaining > 0 and unit_cost_cents is null) $$;

-- only a lot row may be cost pending; anything else that adds stock (count up, return) must carry a real cost
create or replace function tfd_layer_cost_guard() returns trigger language plpgsql as $$
begin
  if new.unit_cost_cents is null and (new.receipt_line_id is null
     or not exists (select 1 from receipt_lines where id = new.receipt_line_id and not_on_invoice)) then
    raise exception 'SKU % has its cost pending. Enter the cost on its lot first', new.sku;
  end if;
  return new;
end $$;
drop trigger if exists cost_layers_cost_guard on cost_layers;
create trigger cost_layers_cost_guard before insert or update of unit_cost_cents on cost_layers for each row execute function tfd_layer_cost_guard();

create or replace function tfd_take_fifo(p_sku text, p_qty int, out value_cents bigint, out taken jsonb) language plpgsql security definer set search_path = public as $$
declare l cost_layers; need int := p_qty; t int;
begin
  value_cents := 0; taken := '[]';
  for l in select * from cost_layers where sku = p_sku and qty_remaining > 0 order by created_at, id for update loop
    exit when need = 0;
    if l.unit_cost_cents is null then   -- never sell or remove a unit whose cost isn't known yet (0024)
      raise exception 'SKU % has % unit(s) with cost pending (lot "%"). Enter that cost on the lot first', p_sku, l.qty_remaining,
        coalesce((select r.name from receipt_lines rl join receipts r on r.id = rl.receipt_id where rl.id = l.receipt_line_id), '?');
    end if;
    t := least(need, l.qty_remaining);
    update cost_layers set qty_remaining = qty_remaining - t where id = l.id;
    value_cents := value_cents + t::bigint * l.unit_cost_cents; need := need - t;
    taken := taken || jsonb_build_object('layer', l.id, 'qty', t);
  end loop;
  if need > 0 then raise exception 'Only % unit(s) of SKU % on hand', p_qty - need, p_sku; end if;
end $$;
create or replace function tfd_line_values(l jsonb) returns receipt_lines language plpgsql immutable as $$
declare r receipt_lines;
begin
  r.brand := nullif(trim(l->>'brand'), ''); r.model := nullif(trim(l->>'model'), ''); r.color_code := nullif(trim(l->>'color_code'), ''); r.lens_size := nullif(trim(l->>'lens_size'), '');
  r.name := nullif(trim(l->>'name'), ''); r.color_name := nullif(trim(l->>'color_name'), ''); r.image_url := nullif(trim(l->>'image_url'), '');
  r.category := nullif(trim(l->>'category'), ''); r.subcategory := nullif(trim(l->>'subcategory'), ''); r.upc := nullif(trim(l->>'upc'), ''); r.specs := nullif(trim(l->>'specs'), '');
  r.bin_code := nullif(upper(trim(l->>'bin_code')), '');
  r.retail_cents := nullif(l->>'retail_cents', '')::int; r.weight_oz := nullif(l->>'weight_oz', '')::numeric; r.unit_cost_cents := nullif(l->>'unit_cost_cents', '')::int;
  r.invoiced_qty := nullif(l->>'invoiced_qty', '')::int; r.received_qty := nullif(l->>'received_qty', '')::int;
  r.lists := coalesce((select array_agg(x::bigint) from jsonb_array_elements_text(coalesce(l->'lists', '[]')) x), '{}');
  r.not_on_invoice := coalesce(nullif(l->>'not_on_invoice', '')::boolean, false);
  return r;
end $$;
create or replace function tfd_line_check(l receipt_lines) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare req text[] := tfd_req(); p products; up products; ip products; probs jsonb := '[]'; cands jsonb := '[]'; conflicts jsonb := '[]';
  dw numeric := tfd_default_weight(l.category); status text; idt text := tfd_full_ident(l.brand, l.model, l.color_code, l.lens_size); f text; lv text; pv text; dup text; twin int;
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

  -- extra units of a product that is also an invoiced row of this lot: same SKU as that row (it carries the catalog details)
  if l.not_on_invoice and status <> 'existing' then
    select o.line_no into twin from receipt_lines o where o.receipt_id = l.receipt_id and o.id <> l.id and not o.not_on_invoice
      and ((l.upc is not null and o.upc = l.upc) or (l.brand is not null and l.model is not null
           and tfd_ident(o.brand, o.model, o.color_code, o.lens_size) = tfd_ident(l.brand, l.model, l.color_code, l.lens_size)))
      order by o.line_no limit 1;
    if twin is not null then status := 'twin'; probs := '[]'; cands := '[]'; end if;
  end if;

  if status = 'new' then
    for f in select x from jsonb_object_keys(reqmap) x loop
      if f = any(req) and to_jsonb(l) ->> (reqmap->>f) is null and not (f = 'weight' and dw is not null) then   -- blank weight is fine when the category has a default (0023)
        probs := probs || jsonb_build_object('f', reqmap->>f, 'm', (labels->>f) || ' is required');
      end if;
    end loop;
  end if;
  if 'invoiced_qty' = any(req) and l.invoiced_qty is null then probs := probs || jsonb_build_object('f', 'invoiced_qty', 'm', 'Invoiced qty is required'); end if;
  if 'received_qty' = any(req) and l.received_qty is null then probs := probs || jsonb_build_object('f', 'received_qty', 'm', 'Received qty is required'); end if;
  -- a row that isn't on the invoice (substitute / extra item) may leave cost blank = cost pending; it's blocked from shows until cost is entered
  if l.unit_cost_cents is null and not l.not_on_invoice then probs := probs || jsonb_build_object('f', 'unit_cost_cents', 'm', 'Unit cost is required'); end if;
  if l.not_on_invoice and coalesce(l.invoiced_qty, 0) > 0 then
    probs := probs || jsonb_build_object('f', 'invoiced_qty', 'm', 'This row isn''t on the invoice, so Invoiced must be 0 or blank'); end if;
  if l.not_on_invoice and coalesce(l.received_qty, 0) = 0 then
    probs := probs || jsonb_build_object('f', 'received_qty', 'm', 'Enter how many came in that weren''t on the invoice'); end if;
  if l.bin_code is not null and status = 'new' and l.bin_code !~ '^[A-Z0-9][A-Z0-9 ._-]{0,19}$' then
    probs := probs || jsonb_build_object('f', 'bin_code', 'm', 'Bin "' || l.bin_code || '" isn''t a valid bin code (letters, numbers, dashes)'); end if;

  if idt is not null then
    select string_agg(o.line_no::text, ', ') into dup from receipt_lines o where o.receipt_id = l.receipt_id and o.id <> l.id and o.not_on_invoice = l.not_on_invoice
      and tfd_full_ident(o.brand, o.model, o.color_code, o.lens_size) = idt;
    if dup is not null then probs := probs || jsonb_build_object('f', 'brand', 'm', 'Same product as row ' || dup || '. Combine them into one row'); end if;
  end if;
  if l.upc is not null then
    select string_agg(o.line_no::text, ', ') into dup from receipt_lines o where o.receipt_id = l.receipt_id and o.id <> l.id and o.not_on_invoice = l.not_on_invoice and o.upc = l.upc;
    if dup is not null then probs := probs || jsonb_build_object('f', 'upc', 'm', 'Same UPC as row ' || dup || '. Combine them into one row'); end if;
  end if;
  if l.map_sku is not null then
    select string_agg(o.line_no::text, ', ') into dup from receipt_lines o where o.receipt_id = l.receipt_id and o.id <> l.id and o.not_on_invoice = l.not_on_invoice and o.map_sku = l.map_sku;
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

  return jsonb_build_object('status', status, 'twin_line', twin, 'product', case when p.sku is null then null else tfd_product_json(p) end,
    'candidates', cands, 'conflicts', conflicts, 'problems', probs,
    'default_weight_oz', coalesce(dw, case when p.sku is not null then tfd_default_weight(p.category) end));
end $$;
create or replace function tfd_receipt_create(p_supplier text, p_invoice_no text, p_date date, p_lines jsonb default '[]', p_source_file text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare me profiles; rid bigint; l jsonb; v receipt_lines; n int := 0; d date := coalesce(p_date, current_date);
begin
  me := tfd_require('admin');
  insert into receipts (supplier, invoice_no, received_date, source_file, created_by, name)
    values (nullif(trim(p_supplier), ''), nullif(trim(p_invoice_no), ''), d, p_source_file, me.name, tfd_lot_auto_name(p_supplier, p_invoice_no, d)) returning id into rid;
  for l in select * from jsonb_array_elements(coalesce(p_lines, '[]')) loop
    n := n + 1; v := tfd_line_values(l);
    insert into receipt_lines (receipt_id, line_no, brand, model, color_code, lens_size, name, color_name, retail_cents, weight_oz, image_url, category, subcategory, upc, specs, bin_code, lists, invoiced_qty, received_qty, unit_cost_cents, not_on_invoice)
      values (rid, n, v.brand, v.model, v.color_code, v.lens_size, v.name, v.color_name, v.retail_cents, v.weight_oz, v.image_url, v.category, v.subcategory, v.upc, v.specs, v.bin_code, v.lists, v.invoiced_qty, v.received_qty, v.unit_cost_cents, v.not_on_invoice);
  end loop;
  perform tfd_log(me.name, 'Inventory', 'receipt_draft', 'Lot draft started: ' || tfd_lot_auto_name(p_supplier, p_invoice_no, d) || ' (' || n || ' SKU rows)',
    jsonb_build_object('receipt', rid), null, null, null, p_source_file);
  return rid;
end $$;
create or replace function tfd_receipt_line_save(p_receipt_id bigint, p_line_id bigint, p_fields jsonb) returns bigint
language plpgsql security definer set search_path = public as $$
declare v receipt_lines; id_ bigint := p_line_id;
begin
  perform tfd_require('admin');
  if not exists (select 1 from receipts where id = p_receipt_id and status = 'draft') then raise exception 'Only draft lots can be changed'; end if;
  v := tfd_line_values(p_fields);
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
create or replace function tfd_receipt_confirm(p_id bigint) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles; r receipts; l receipt_lines; chk jsonb; sku_ char(6); issues jsonb; created int := 0; units int := 0; cost bigint := 0; qty int;
  disc jsonb := '[]'; bin_ bigint; pend int := 0;
begin
  me := tfd_require('admin');
  select * into r from receipts where id = p_id for update;
  if r.status is distinct from 'draft' then raise exception 'This lot was already confirmed'; end if;
  issues := tfd_lot_issues(p_id);
  if jsonb_array_length(issues) > 0 then raise exception '%', (select string_agg(x, E'\n') from jsonb_array_elements_text(issues) x); end if;
  for l in select * from receipt_lines where receipt_id = p_id order by not_on_invoice, line_no loop   -- invoiced rows first, so a "twin" row finds its SKU
    chk := tfd_line_check(l);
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
create or replace function tfd_receipts() returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform tfd_require('admin');
  return coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'supplier', r.supplier, 'invoice_no', r.invoice_no, 'received_date', r.received_date,
      'status', r.status, 'created_by', r.created_by, 'confirmed_at', r.confirmed_at, 'source_file', r.source_file,
      'skus', (select count(*) from receipt_lines where receipt_id = r.id),
      'units', (select coalesce(sum(coalesce(received_qty, invoiced_qty, 0)), 0) from receipt_lines where receipt_id = r.id),
      'cost_cents', (select coalesce(sum(coalesce(received_qty, invoiced_qty, 0)::bigint * coalesce(unit_cost_cents, 0)), 0) from receipt_lines where receipt_id = r.id),
      'discrepancies', (select count(*) from receipt_lines where receipt_id = r.id and received_qty is not null and invoiced_qty is not null and received_qty <> invoiced_qty),
      'not_on_invoice', (select count(*) from receipt_lines where receipt_id = r.id and not_on_invoice),
      'cost_pending', (select count(*) from receipt_lines where receipt_id = r.id and not_on_invoice and unit_cost_cents is null),
      'photos', (select count(*) from lot_photos where receipt_id = r.id),
      'search', concat_ws(' ', r.name, r.supplier, r.invoice_no, r.received_date::text, r.source_file, r.created_by,
        (select string_agg(concat_ws(' ', brand, model, color_code, lens_size, upc, name, color_name, category, subcategory, specs, bin_code, result_sku, map_sku), ' ')
           from receipt_lines where receipt_id = r.id)))
    order by (r.status = 'draft') desc, r.received_date desc, r.id desc) from receipts r), '[]');
end $$;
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
    'required', to_jsonb(tfd_req()));
end $$;
create or replace function tfd_card(p_sku text, p_platform text) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('sku', p.sku, 'brand', p.brand, 'model', p.model, 'color_code', p.color_code, 'lens_size', p.lens_size, 'name', p.name,
      'color_name', p.color_name, 'retail_cents', p.retail_cents, 'specs', p.specs, 'image_url', p.image_url, 'upc', p.upc,
      'bin', (select code from bins where id = p.bin_id),
      'floor_cents', (select (tfd_floor_for(max(unit_cost_cents), p_platform)->>'rounded_cents')::int from cost_layers c where c.sku = p.sku and c.qty_remaining > 0 and not tfd_cost_pending(p.sku)),
      'cost_pending', tfd_cost_pending(p.sku),
      'on_hand', tfd_on_hand(p.sku), 'held', tfd_held(p.sku), 'available', tfd_available(p.sku),
      'low_stock', coalesce(p.low_stock, (tfd_get_setting('inventory')->>'low_stock_default')::int))
  from products p where p.sku = p_sku $$;
create or replace function tfd_show_floor(p_sku text, s shows) returns int language sql stable security definer set search_path = public as $$
  select (tfd_floor(max(c.unit_cost_cents), tfd_show_fees(s), tfd_show_comm_bp(s), (tfd_get_setting('pricing')->>'floor_profit_bp')::int)->>'rounded_cents')::int
  from cost_layers c where c.sku = p_sku and c.qty_remaining > 0 and not tfd_cost_pending(p_sku) $$;
create or replace function tfd_scan_check(s shows, p_sku text, p_confirm_outside boolean) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare used int; cap int;
begin
  if not exists (select 1 from products where sku = p_sku) then return jsonb_build_object('error', 'Unknown SKU ' || p_sku); end if;
  if tfd_cost_pending(p_sku) then return jsonb_build_object('error', 'Cost pending — can''t run until an admin enters its cost', 'blocked', 'cost'); end if;
  if tfd_available(p_sku) <= 0 then return jsonb_build_object('error', 'Out of stock — unable to run', 'blocked', 'out'); end if;
  if s.stock_mode = 'platform' and tfd_bucket(p_sku, s.platform) - tfd_held_on(p_sku, s.platform) <= 0 then
    return jsonb_build_object('error', 'None left in the ' || case when s.platform = 'whatnot' then 'Whatnot' else 'TikTok' end || ' inventory — unable to run', 'blocked', 'out'); end if;
  if s.caps is not null and s.caps ? p_sku then
    cap := (s.caps->>p_sku)::int;
    select count(*) into used from pulls where show_id = s.id and sku = p_sku and status = 'held';
    used := used + (select count(*) from bc_items i join bc_groups g on g.id = i.group_id where g.show_id = s.id and g.status = 'open' and i.status = 'shown' and i.sku = p_sku);
    if used >= cap then return jsonb_build_object('error', 'List limit reached (' || cap || ' for this show) — unable to run', 'blocked', 'cap'); end if;
  end if;
  if s.scope_skus is not null and not p_sku = any(s.scope_skus) and not coalesce(p_confirm_outside, false) then
    return jsonb_build_object('needs_confirm', true, 'message', 'SKU ' || p_sku || ' isn''t in this show''s inventory (' || s.list_name || '). Run it anyway?');
  end if;
  return null;
end $$;
create or replace function tfd_stock() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare low_default int := (tfd_get_setting('inventory')->>'low_stock_default')::int;
begin
  perform tfd_require('admin');
  return coalesce((select jsonb_agg(row order by row->>'sku') from (
    select to_jsonb(p) || jsonb_build_object(
      'bin', b.code, 'on_hand', s.on_hand, 'held', h.held, 'sold_not_packed', tfd_to_pack(p.sku), 'in_bin', s.on_hand + tfd_to_pack(p.sku), 'available', s.on_hand - h.held,
      'value_cents', s.value_cents, 'max_cost_cents', s.max_cost, 'cost_pending_units', s.pending, 'low_stock_effective', coalesce(p.low_stock, low_default),
      'low_dismissed', tfd_alert_dismissed(p.sku, 'low', s.on_hand), 'out_dismissed', tfd_alert_dismissed(p.sku, 'out', s.on_hand),
      'floor_tiktok', case when s.max_cost is null or s.pending > 0 then null else (tfd_floor_for(s.max_cost, 'tiktok')->>'rounded_cents')::int end,
      'floor_whatnot', case when s.max_cost is null or s.pending > 0 then null else (tfd_floor_for(s.max_cost, 'whatnot')->>'rounded_cents')::int end,
      'last_received', (select max(r.received_date) from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id join receipts r on r.id = rl.receipt_id where c.sku = p.sku),
      'suppliers', (select coalesce(jsonb_agg(distinct r.supplier) filter (where r.supplier is not null), '[]') from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id join receipts r on r.id = rl.receipt_id where c.sku = p.sku),
      'lots', (select coalesce(jsonb_agg(distinct r.name), '[]') from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id join receipts r on r.id = rl.receipt_id where c.sku = p.sku),
      'receipts', (select coalesce(jsonb_agg(distinct r.id), '[]') from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id join receipts r on r.id = rl.receipt_id where c.sku = p.sku and c.qty_remaining > 0),
      'sold_30', 0) as row
    from products p left join bins b on b.id = p.bin_id
    cross join lateral (select coalesce(sum(qty_remaining), 0)::int on_hand, coalesce(sum(qty_remaining::bigint * unit_cost_cents), 0) value_cents,
                               coalesce(sum(qty_remaining) filter (where unit_cost_cents is null), 0)::int pending,
                               max(unit_cost_cents) filter (where qty_remaining > 0) max_cost from cost_layers c where c.sku = p.sku) s
    cross join lateral (select tfd_held(p.sku) held) h) x), '[]');
end $$;
create or replace function tfd_whatnot_export(p_list_id bigint, p_all boolean default false) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l inv_lists; w jsonb := tfd_get_setting('whatnot_export'); rows_ jsonb;
begin
  perform tfd_require('admin');
  if p_list_id is not null then select * into l from inv_lists where id = p_list_id; if l.id is null then raise exception 'No such list'; end if;
  else l.kind := 'rule'; l.rule := '{}'; l.pct := null; end if;
  select coalesce(jsonb_agg(tfd_product_json(p) || jsonb_build_object('qty', x.qty,
      'floor_whatnot', (tfd_floor_for((select max(unit_cost_cents) from cost_layers c where c.sku = p.sku and c.qty_remaining > 0), 'whatnot')->>'rounded_cents')::int,
      'cost_cents', (select max(unit_cost_cents) from cost_layers c where c.sku = p.sku and c.qty_remaining > 0)) order by p.sku), '[]')
    into rows_ from (select s.sku, least(s.qty, case when p_all then greatest(tfd_available(s.sku), 0) else greatest(tfd_bucket(s.sku, 'whatnot') - tfd_held_on(s.sku, 'whatnot'), 0) end) qty from tfd_list_skus(l) s) x
      join products p on p.sku = x.sku where x.qty > 0 and not tfd_cost_pending(p.sku);
  return jsonb_build_object('settings', w, 'rows', rows_, 'list', case when p_list_id is null then 'Full inventory' else l.name end,
    'cost_pending', coalesce((select jsonb_agg(s.sku order by s.sku) from tfd_list_skus(l) s where tfd_cost_pending(s.sku)), '[]'));
end $$;
create or replace function tfd_lot_report(p_id bigint) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); r receipts;
begin
  select * into r from receipts where id = p_id;
  if r.id is null then raise exception 'No such lot'; end if;
  if r.status <> 'confirmed' then raise exception 'Confirm the lot first'; end if;
  return jsonb_build_object('id', r.id, 'name', r.name, 'received_date', r.received_date,
    'items', coalesce((select jsonb_agg(x order by x->>'brand', x->>'name', x->>'sku') from (
      select jsonb_build_object('sku', p.sku, 'brand', p.brand, 'model', p.model, 'name', p.name, 'color_name', p.color_name, 'color_code', p.color_code,
          'lens_size', p.lens_size, 'image_url', p.image_url, 'retail_cents', p.retail_cents, 'received', l.qty, 'available', tfd_available(p.sku),
          'cost_pending', tfd_cost_pending(p.sku),
          'floor_tiktok', case when tfd_cost_pending(p.sku) then null else (tfd_floor_for(coalesce(m.max_cost, l.cost), 'tiktok')->>'rounded_cents')::int end,
          'floor_whatnot', case when tfd_cost_pending(p.sku) then null else (tfd_floor_for(coalesce(m.max_cost, l.cost), 'whatnot')->>'rounded_cents')::int end) x
      from (select result_sku sku, sum(received_qty)::int qty, max(unit_cost_cents) cost from receipt_lines where receipt_id = r.id and result_sku is not null and received_qty > 0 group by result_sku) l
      join products p on p.sku = l.sku
      left join lateral (select max(unit_cost_cents) max_cost from cost_layers c where c.sku = l.sku and c.qty_remaining > 0) m on true) t), '[]'::jsonb));
end $$;
create or replace function tfd_inventory_value() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_require('admin');
begin
  return (select jsonb_build_object('cost_cents', coalesce(sum(c.qty_remaining::bigint * c.unit_cost_cents), 0), 'units', coalesce(sum(c.qty_remaining), 0),
      'cost_pending_units', coalesce(sum(c.qty_remaining) filter (where c.unit_cost_cents is null), 0),
      'skus', count(distinct c.sku) filter (where c.qty_remaining > 0),
      'retail_cents', coalesce(sum(c.qty_remaining::bigint * coalesce(p.retail_cents, 0)), 0))
    from cost_layers c join products p on p.sku = c.sku);
end $$;

-- count-up copies the latest cost: refuse while that cost is pending (instead of "never received")
create or replace function tfd_adjust(p_sku text, p_direction text, p_qty int, p_reason text, p_note text default null, p_confirm boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles; p products; rules jsonb := tfd_get_setting('rules'); tk record; v bigint; cost int; lid bigint; mid bigint; ok_reasons text[]; lk jsonb := tfd_inv_lock(); avail int;
begin
  me := tfd_require('admin');
  select * into p from products where sku = p_sku;
  if p.sku is null then raise exception 'No such SKU: %', p_sku; end if;
  if p_qty is null or p_qty <= 0 then raise exception 'Quantity must be at least 1'; end if;
  if lk->>'state' = 'locked' then raise exception 'Inventory is locked while "%" is live. Pause mapping to make changes', lk->>'show'; end if;
  if (rules->>'adjust_reason_required')::boolean and trim(coalesce(p_reason, '')) = '' then raise exception 'A reason is required'; end if;
  if p_direction = 'out' then
    ok_reasons := array['damaged','lost','theft','personal/sample','return to supplier','count correction'];
    if trim(coalesce(p_reason, '')) <> '' and not p_reason = any(ok_reasons) then raise exception 'Pick a reason from the list'; end if;
    avail := tfd_available(p_sku);
    if p_qty > avail then raise exception 'Only % unit(s) of SKU % available to remove (% on hand, % held by shows)', greatest(avail, 0), p_sku, tfd_on_hand(p_sku), tfd_held(p_sku); end if;
    if lk->>'state' = 'paused' and p_confirm is not true then
      return jsonb_build_object('needs_confirm', true, 'message', '"' || (lk->>'show') || '" is live (paused). Removing units during a show needs a confirm.');
    end if;
    select max(unit_cost_cents) into cost from cost_layers where sku = p_sku and qty_remaining > 0;
  elsif p_direction = 'in' then
    select unit_cost_cents into cost from cost_layers where sku = p_sku order by created_at desc, id desc limit 1;
    if tfd_cost_pending(p_sku) or (cost is null and exists (select 1 from cost_layers where sku = p_sku)) then
      raise exception 'SKU % has its cost pending. Enter the cost on its lot first', p_sku; end if;
    if cost is null then raise exception 'SKU % has never been received, so it has no cost. Receive it instead.', p_sku; end if;
  else raise exception 'Direction must be in or out'; end if;
  if (rules->>'adjust_confirm_enabled')::boolean and p_confirm is not true
     and (p_qty > (rules->>'adjust_confirm_units')::int or p_qty::bigint * cost > (rules->>'adjust_confirm_cents')::bigint) then
    return jsonb_build_object('needs_confirm', true, 'message', 'This is a large adjustment: ' || p_qty || ' unit(s), about ' || tfd_fmt('x_cents', to_jsonb(p_qty::bigint * cost)) || ' at cost. Confirm to continue.');
  end if;
  if p_direction = 'out' then
    select * into tk from tfd_take_fifo(p_sku, p_qty);
    insert into stock_moves (sku, kind, qty, value_cents, reason, note, actor, detail) values (p_sku, 'adjust_out', -p_qty, -tk.value_cents, p_reason, nullif(trim(p_note), ''), me.name, jsonb_build_object('taken', tk.taken)) returning id into mid;
    v := tk.value_cents;
    perform tfd_log(me.name, 'Inventory', 'adjust_out', 'Removed ' || p_qty || ' × SKU ' || p_sku || ' (' || p_reason || '), ' || tfd_fmt('x_cents', to_jsonb(v)) || ' at cost',
      jsonb_build_object('sku', p_sku, 'move', mid), nullif(trim(coalesce(p_reason, '') || coalesce(': ' || nullif(trim(p_note), ''), '')), ''), jsonb_build_object('type', 'adjust', 'move', mid));
  else
    insert into cost_layers (sku, unit_cost_cents, qty_in, qty_remaining) values (p_sku, cost, p_qty, p_qty) returning id into lid;
    insert into stock_moves (sku, kind, qty, value_cents, reason, note, actor, detail) values (p_sku, 'adjust_in', p_qty, p_qty::bigint * cost, p_reason, nullif(trim(p_note), ''), me.name, jsonb_build_object('layer', lid)) returning id into mid;
    v := p_qty::bigint * cost;
    perform tfd_log(me.name, 'Inventory', 'adjust_in', 'Added ' || p_qty || ' × SKU ' || p_sku || ' (' || coalesce(p_reason, 'count correction') || ') at ' || tfd_fmt('x_cents', to_jsonb(cost)) || ' each',
      jsonb_build_object('sku', p_sku, 'move', mid), nullif(trim(coalesce(p_reason, '') || coalesce(': ' || nullif(trim(p_note), ''), '')), ''), jsonb_build_object('type', 'adjust', 'move', mid));
  end if;
  return jsonb_build_object('ok', true, 'value_cents', v, 'on_hand', tfd_on_hand(p_sku));
end $$;


-- enter the cost of a "not on invoice" row on a confirmed lot ($0 if the supplier didn't bill it). Unblocks the SKU for shows.
create or replace function tfd_lot_cost_set(p_line_id bigint, p_cost_cents int, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); l receipt_lines; r receipts; n int; u int;
begin
  select * into l from receipt_lines where id = p_line_id for update;
  if l.id is null then raise exception 'No such row'; end if;
  select * into r from receipts where id = l.receipt_id;
  if r.status <> 'confirmed' then raise exception 'This lot isn''t confirmed. Type the cost into the grid'; end if;
  if p_cost_cents is null or p_cost_cents < 0 then raise exception 'Enter the unit cost ($0 if the supplier didn''t bill it)'; end if;
  if not exists (select 1 from cost_layers where receipt_line_id = l.id and unit_cost_cents is null) then
    raise exception 'Row % of lot % has no cost pending', l.line_no, r.name; end if;
  update receipt_lines set unit_cost_cents = p_cost_cents where id = l.id;
  update cost_layers set unit_cost_cents = p_cost_cents where receipt_line_id = l.id and unit_cost_cents is null;
  get diagnostics n = row_count;
  select coalesce(sum(qty_in), 0)::int into u from cost_layers where receipt_line_id = l.id;
  update stock_moves set value_cents = qty::bigint * p_cost_cents,
      detail = detail || jsonb_build_object('unit_cost_cents', p_cost_cents, 'cost_pending', false, 'cost_entered_by', me.name, 'cost_entered_at', now())
    where receipt_id = r.id and kind = 'receipt' and sku = l.result_sku and (detail->>'line')::int = l.line_no;
  perform tfd_log(me.name, 'Inventory', 'lot_cost_set', 'Cost entered for row ' || l.line_no || ' of lot ' || r.name || ' (SKU ' || l.result_sku || ', not on invoice): '
      || tfd_fmt('x_cents', to_jsonb(p_cost_cents)) || ' each × ' || u || '. Can be used in shows now' || case when tfd_cost_pending(l.result_sku) then ' once its other pending cost is entered' else '' end,
    jsonb_build_object('receipt', r.id, 'line', l.line_no, 'sku', l.result_sku, 'unit_cost_cents', p_cost_cents), nullif(trim(p_reason), ''));
  return jsonb_build_object('ok', true, 'sku', l.result_sku, 'units', u, 'still_pending', tfd_cost_pending(l.result_sku));
end $$;

revoke execute on function tfd_cost_pending(text), tfd_layer_cost_guard() from public, anon, authenticated;
revoke execute on function tfd_lot_cost_set(bigint, int, text) from public, anon;
grant execute on function tfd_lot_cost_set(bigint, int, text) to authenticated;
