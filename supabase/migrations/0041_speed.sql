-- 0041 speed: pages stay fast with thousands of SKUs and a year of orders. Same answers as before, only faster (test_0041 compares old and new).
-- 1. indexes  2. one-pass versions of the page functions that asked the database several questions per SKU.

-- ---------------------------------------------------------------- 1. indexes
-- SKUs are stored as char(6) but almost every function looks them up as text, and Postgres can't use a char(6) index for that:
-- it read the whole table for every product. These indexes match the way the functions ask.
create index if not exists cost_layers_sku_t on cost_layers ((sku::text), created_at, id);
create index if not exists stock_alloc_sku_t on stock_alloc ((sku::text), platform);
create index if not exists stock_moves_sku_t on stock_moves ((sku::text), at desc);
create index if not exists pulls_sku_t on pulls ((sku::text), status);
create index if not exists products_sku_t on products ((sku::text));
create index if not exists alert_dismissals_sku_t on alert_dismissals ((sku::text), kind);
create index if not exists bc_items_sku_t on bc_items ((sku::text), status);
create index if not exists receipt_lines_result_t on receipt_lines ((result_sku::text)) where result_sku is not null;
create index if not exists receipt_lines_map_t on receipt_lines ((map_sku::text)) where map_sku is not null;
create index if not exists cost_layers_line on cost_layers (receipt_line_id);
create index if not exists show_orders_package on show_orders (package_id) where package_id is not null;
create index if not exists show_orders_import on show_orders (import_id);
create index if not exists pack_photos_package on pack_photos (package_id);
create index if not exists packages_open on packages (created_at, id) where status <> 'packed';
create index if not exists packages_packed_at on packages (packed_at) where status = 'packed';
create index if not exists bc_groups_show on bc_groups (show_id);
create index if not exists bc_items_group on bc_items (group_id);
create index if not exists show_shifts_show on show_shifts (show_id);
create index if not exists show_shifts_person on show_shifts (profile_id, start_at);
create index if not exists show_people_person on show_people (profile_id);
create index if not exists show_imports_show on show_imports (show_id);
create index if not exists pack_clock_person on pack_clock (profile_id, clock_in);
create index if not exists returns_show on returns (show_id);
create index if not exists returns_created on returns (created_at) where undone_at is null;
create index if not exists lot_photos_receipt on lot_photos (receipt_id);
create index if not exists lot_photos_line on lot_photos (line_id);
create index if not exists stock_alloc_receipt on stock_alloc (receipt_id) where receipt_id is not null;
create index if not exists stock_alloc_show on stock_alloc (show_id) where show_id is not null;
create index if not exists stock_moves_receipt on stock_moves (receipt_id) where receipt_id is not null;
create index if not exists pulls_show on pulls (show_id, status);
create index if not exists products_bin on products (bin_id);

-- ---------------------------------------------------------------- 2. every SKU's numbers in one pass (internal: only other tfd_ functions call it)
create or replace function tfd_sku_facts(p_alloc boolean default true)
returns table(sku character, on_hand int, value_cents numeric, pending int, max_cost int, held int, held_whatnot int, held_tiktok int, to_pack int, whatnot int, tiktok int)
language sql stable security definer set search_path = public as $$
  with ly as (select c.sku, sum(c.qty_remaining)::int oh, coalesce(sum(c.qty_remaining::bigint * c.unit_cost_cents), 0) val,
                coalesce(sum(c.qty_remaining) filter (where c.unit_cost_cents is null), 0)::int pend, max(c.unit_cost_cents) filter (where c.qty_remaining > 0) mx
              from cost_layers c group by c.sku),
  hd as (select x.sku, count(*)::int n, (count(*) filter (where x.platform = 'whatnot'))::int w, (count(*) filter (where x.platform = 'tiktok'))::int t from (
            select pl.sku, s.platform from pulls pl join shows s on s.id = pl.show_id where pl.status = 'held'
            union all select i.sku, s.platform from bc_items i join bc_groups g on g.id = i.group_id join shows s on s.id = g.show_id where i.status = 'shown' and g.status = 'open') x group by x.sku),
  tp as (select pl.sku, count(*)::int n from packages pk join show_orders o on o.package_id = pk.id join pulls pl on pl.id = o.pull_id
         where pk.status <> 'packed' and o.state = 'matched' group by pl.sku),
  al as (select a.sku, coalesce(sum(a.qty) filter (where a.platform = 'whatnot'), 0)::int w, coalesce(sum(a.qty) filter (where a.platform = 'tiktok'), 0)::int t
         from stock_alloc a where p_alloc group by a.sku)
  select p.sku, coalesce(ly.oh, 0), coalesce(ly.val, 0), coalesce(ly.pend, 0), ly.mx, coalesce(hd.n, 0), coalesce(hd.w, 0), coalesce(hd.t, 0), coalesce(tp.n, 0), coalesce(al.w, 0), coalesce(al.t, 0)
  from products p left join ly on ly.sku = p.sku left join hd on hd.sku = p.sku left join tp on tp.sku = p.sku left join al on al.sku = p.sku $$;
revoke all on function tfd_sku_facts(boolean) from public, anon, authenticated;

create or replace function tfd_stock() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare low_default int := (tfd_get_setting('inventory')->>'low_stock_default')::int; ft jsonb := tfd_get_setting('platform.tiktok'); fw jsonb := tfd_get_setting('platform.whatnot');
  cbp int := (select commission_bp from tfd_rate_for(null, 'streamer')); fp int := (tfd_get_setting('pricing')->>'floor_profit_bp')::int;
begin
  perform tfd_require('admin');
  return coalesce((
    with f as materialized (select * from tfd_sku_facts(false)),
    fl as materialized (select x.mc, (tfd_floor(x.mc, ft, cbp, fp)->>'rounded_cents')::int t, (tfd_floor(x.mc, fw, cbp, fp)->>'rounded_cents')::int w
           from (select distinct max_cost mc from f where max_cost is not null) x),
    lt as materialized (select c.sku, max(r.received_date) last_received, coalesce(jsonb_agg(distinct r.supplier) filter (where r.supplier is not null), '[]') suppliers,
             jsonb_agg(distinct r.name) lots, coalesce(jsonb_agg(distinct r.id) filter (where c.qty_remaining > 0), '[]') receipts
           from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id join receipts r on r.id = rl.receipt_id group by c.sku)
    select jsonb_agg(to_jsonb(p) || jsonb_build_object(
      'bin', b.code, 'on_hand', f.on_hand, 'held', f.held, 'sold_not_packed', f.to_pack, 'in_bin', f.on_hand + f.to_pack, 'available', f.on_hand - f.held,
      'value_cents', f.value_cents, 'max_cost_cents', f.max_cost, 'cost_pending_units', f.pending, 'low_stock_effective', coalesce(p.low_stock, low_default),
      'low_dismissed', exists (select 1 from alert_dismissals d where d.sku = p.sku and d.kind = 'low' and d.on_hand = f.on_hand
                         and not exists (select 1 from stock_moves m where m.sku = d.sku and m.qty > 0 and m.at > d.at)),
      'out_dismissed', exists (select 1 from alert_dismissals d where d.sku = p.sku and d.kind = 'out' and d.on_hand = f.on_hand
                         and not exists (select 1 from stock_moves m where m.sku = d.sku and m.qty > 0 and m.at > d.at)),
      'floor_tiktok', case when f.pending > 0 then null else fl.t end, 'floor_whatnot', case when f.pending > 0 then null else fl.w end,
      'last_received', lt.last_received, 'suppliers', coalesce(lt.suppliers, '[]'), 'lots', coalesce(lt.lots, '[]'), 'receipts', coalesce(lt.receipts, '[]'),
      'sold_30', 0) order by p.sku)
    from products p join f on f.sku = p.sku left join bins b on b.id = p.bin_id left join fl on fl.mc = f.max_cost left join lt on lt.sku = p.sku), '[]');
end $$;

create or replace function tfd_split_data() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_require('admin');
begin
  return jsonb_build_object('pct', tfd_split_pct(), 'extra_to', tfd_extra_default(),
    'live', jsonb_build_object('whatnot', tfd_platform_live('whatnot'), 'tiktok', tfd_platform_live('tiktok')),
    'lots', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'supplier', r.supplier, 'date', r.received_date) order by r.received_date desc, r.id desc)
      from receipts r where r.status = 'confirmed'), '[]'),
    'rows', coalesce((   -- one row here must match tfd_split_row (which answers for a single SKU after a move)
      with f as materialized (select * from tfd_sku_facts(true)),
      al as materialized (select distinct a.sku from stock_alloc a),
      pl as materialized (select c.sku, rl.receipt_id rid, sum(c.qty_remaining)::int left_ from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id group by c.sku, rl.receipt_id),
      lt as materialized (select pl.sku, coalesce(jsonb_agg(distinct r.supplier) filter (where r.supplier is not null), '[]') suppliers, jsonb_object_agg(pl.rid::text, pl.left_) lots
             from pl join receipts r on r.id = pl.rid group by pl.sku)
      select jsonb_agg(jsonb_build_object('sku', p.sku, 'name', p.name, 'brand', p.brand, 'model', p.model, 'color_name', p.color_name, 'upc', p.upc,
          'on_hand', f.on_hand, 'whatnot', f.whatnot, 'tiktok', f.tiktok, 'held_whatnot', f.held_whatnot, 'held_tiktok', f.held_tiktok,
          'unassigned', f.on_hand - f.whatnot - f.tiktok, 'suppliers', coalesce(lt.suppliers, '[]'), 'lots', coalesce(lt.lots, '{}')) order by p.brand, p.name, p.sku)
      from products p join f on f.sku = p.sku left join al on al.sku = p.sku left join lt on lt.sku = p.sku where f.on_hand > 0 or al.sku is not null), '[]'));
end $$;

create or replace function tfd_bins() returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform tfd_require('admin');
  return coalesce((
    with x as materialized (select p.bin_id, jsonb_agg(jsonb_build_object('sku', p.sku, 'name', p.name, 'brand', p.brand, 'model', p.model, 'color_code', p.color_code, 'lens_size', p.lens_size,
          'color_name', p.color_name, 'upc', p.upc, 'on_hand', f.on_hand, 'to_pack', f.to_pack, 'in_bin', f.on_hand + f.to_pack, 'on_stage', p.on_stage) order by p.sku) skus
        from products p join tfd_sku_facts(false) f on f.sku = p.sku where f.on_hand + f.to_pack > 0 group by p.bin_id)
    select jsonb_agg(jsonb_build_object('id', b.id, 'code', b.code, 'note', b.note, 'skus', coalesce(x.skus, '[]')) order by b.code = 'NOT_ASSIGNED' desc, b.code)
    from bins b left join x on x.bin_id = b.id), '[]');
end $$;

create or replace function tfd_whatnot_export(p_list_id bigint, p_all boolean default false) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare l inv_lists; w jsonb := tfd_get_setting('whatnot_export'); rows_ jsonb; pend jsonb;
  fw jsonb := tfd_get_setting('platform.whatnot'); cbp int := (select commission_bp from tfd_rate_for(null, 'streamer')); fp int := (tfd_get_setting('pricing')->>'floor_profit_bp')::int;
begin
  perform tfd_require('admin');
  if p_list_id is not null then select * into l from inv_lists where id = p_list_id; if l.id is null then raise exception 'No such list'; end if; end if;
  with f as materialized (select * from tfd_sku_facts(true)),
  s as materialized (select f.sku, f.on_hand qty from f where p_list_id is null union all select x.sku, x.qty from tfd_list_skus(l) x where p_list_id is not null),
  q as (select f.*, least(s.qty, case when p_all then greatest(f.on_hand - f.held, 0) else greatest(f.whatnot - f.held_whatnot, 0) end) qty from s join f on f.sku = s.sku)
  select coalesce(jsonb_agg(to_jsonb(p) || jsonb_build_object('bin', b.code, 'on_hand', q.on_hand, 'qty', q.qty, 'cost_cents', q.max_cost,
        'floor_whatnot', (tfd_floor(q.max_cost, fw, cbp, fp)->>'rounded_cents')::int) order by p.sku) filter (where q.qty > 0 and q.pending = 0), '[]'),
      coalesce(jsonb_agg(p.sku order by p.sku) filter (where q.pending > 0), '[]')
    into rows_, pend from q join products p on p.sku = q.sku left join bins b on b.id = p.bin_id;
  return jsonb_build_object('settings', w, 'rows', rows_, 'list', case when p_list_id is null then 'Full inventory' else l.name end, 'cost_pending', pend);
end $$;

-- the live show screen's product cards (floor, never cost). One card here must match tfd_scard (used after each scan).
create or replace function tfd_show_catalog(p_id bigint) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_live_require(); s shows := tfd_show_get(p_id); fees jsonb := tfd_show_fees(s); cbp int := tfd_show_comm_bp(s);
  fp int := (tfd_get_setting('pricing')->>'floor_profit_bp')::int; low_default int := (tfd_get_setting('inventory')->>'low_stock_default')::int;
begin
  return jsonb_build_object('scope', to_jsonb(s.scope_skus), 'caps', s.caps,
    'used', (select coalesce(jsonb_object_agg(sku, n), '{}') from (select sku, count(*) n from pulls where show_id = p_id and status = 'held' group by sku) u),
    'items', (
      with f as materialized (select * from tfd_sku_facts(true)),
      fl as materialized (select x.mc, (tfd_floor(x.mc, fees, cbp, fp)->>'rounded_cents')::int v from (select distinct max_cost mc from f where max_cost is not null) x)
      select coalesce(jsonb_agg(jsonb_build_object('sku', p.sku, 'brand', p.brand, 'model', p.model, 'color_code', p.color_code, 'lens_size', p.lens_size, 'name', p.name,
          'color_name', p.color_name, 'retail_cents', p.retail_cents, 'specs', p.specs, 'image_url', p.image_url, 'upc', p.upc, 'bin', b.code,
          'floor_cents', case when f.pending > 0 then null else fl.v end, 'cost_pending', f.pending > 0, 'on_hand', f.on_hand, 'held', f.held,
          'available', case when s.stock_mode = 'all' then f.on_hand - f.held
                            else least(f.on_hand - f.held, case s.platform when 'whatnot' then f.whatnot - f.held_whatnot else f.tiktok - f.held_tiktok end) end,
          'available_all', f.on_hand - f.held, 'low_stock', coalesce(p.low_stock, low_default)) order by p.sku), '[]')
      from products p join f on f.sku = p.sku left join bins b on b.id = p.bin_id left join fl on fl.mc = f.max_cost
      where f.on_hand > 0 or p.sku in (select pl.sku from pulls pl where pl.show_id = p_id)));
end $$;

create or replace function tfd_pick_list() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_pack_me();
begin
  return coalesce((
    with sc as materialized (select s.sku, count(*)::int n from packages pk join pack_scans s on s.package_id = pk.id and not s.undone where pk.status <> 'packed' group by s.sku),
    x as materialized (select pl.sku, count(*)::int - coalesce(max(sc.n), 0) need from packages pk join show_orders o on o.package_id = pk.id join pulls pl on pl.id = o.pull_id
           left join sc on sc.sku = pl.sku where pk.status <> 'packed' group by pl.sku)
    select jsonb_agg(jsonb_build_object('sku', x.sku, 'need', x.need, 'bin', b.code, 'name', coalesce(pr.name, concat_ws(' ', pr.brand, pr.model)),
      'brand', pr.brand, 'model', pr.model, 'color', coalesce(pr.color_name, pr.color_code), 'on_stage', pr.on_stage,
      'in_stock', f.on_hand + f.to_pack, 'stage_note', pr.on_stage and x.need >= f.on_hand + f.to_pack) order by b.code nulls last, x.sku)
    from x join products pr on pr.sku = x.sku join tfd_sku_facts(false) f on f.sku = x.sku left join bins b on b.id = pr.bin_id where x.need > 0), '[]');
end $$;

-- Dashboard: only prices the orders in the dates asked for, and its working tables get indexes. The math is untouched.
CREATE OR REPLACE FUNCTION public.tfd_dash_calc(p jsonb, p_breakdowns boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  arr_b bigint[] := array(select jsonb_array_elements_text(coalesce(p->'shows', '[]'))::bigint);
  arr_pl text[] := array(select jsonb_array_elements_text(coalesce(p->'platforms', '[]')));
  arr_pt int[] := array(select jsonb_array_elements_text(coalesce(p->'parts', '[]'))::int);
  arr_pp bigint[] := array(select jsonb_array_elements_text(coalesce(p->'people', '[]'))::bigint);
  arr_sk text[] := array(select jsonb_array_elements_text(coalesce(p->'skus', '[]')));
  arr_br text[] := array(select lower(jsonb_array_elements_text(coalesce(p->'brands', '[]'))));
  arr_su text[] := array(select lower(jsonb_array_elements_text(coalesce(p->'suppliers', '[]'))));
  arr_lt bigint[] := array(select jsonb_array_elements_text(coalesce(p->'lots', '[]'))::bigint);
  pmin int := nullif(p->>'price_min', '')::int; pmax int := nullif(p->>'price_max', '')::int;
  prod boolean; nb int := coalesce((tfd_get_setting('pricing')->>'near_floor_bp')::int, 500);
  t1 timestamptz := (nullif(p->>'from', '')::date)::timestamp at time zone 'America/New_York';        -- same days tfd_dash_t_ok checks, asked up front
  t2 timestamptz := (nullif(p->>'to', '')::date + 1)::timestamp at time zone 'America/New_York';     -- so a 30-day view doesn't price every order ever sold
  by_time boolean := jsonb_array_length(coalesce(p->'dows', '[]')) > 0 or nullif(p->>'hour_from', '') is not null;   -- weekday / hour filters: checked order by order
  tot jsonb; hrs numeric; hpay numeric; ad numeric; out jsonb; rloss numeric;
begin
  prod := cardinality(arr_sk) + cardinality(arr_br) + cardinality(arr_su) + cardinality(arr_lt) + cardinality(arr_pt) > 0 or pmin is not null or pmax is not null;
  -- shows in scope (CSV imported; finalized numbers are final, matched ones are estimates)
  drop table if exists dash_s; drop table if exists dash_o; drop table if exists dash_w;
  create temp table dash_s on commit drop as
    select s.*, tfd_show_fees(s) f, tfd_show_comm_bp(s) cbp from shows s
    where s.deleted_at is null and s.status in ('matched','finalized')
      and (cardinality(arr_b) = 0 or s.id = any(arr_b)) and (cardinality(arr_pl) = 0 or s.platform = any(arr_pl));
  analyze dash_s;
  create temp table dash_o on commit drop as
    select x.*, (case when x.status = 'finalized' then x.locked_comm when x.fee is null then null else round(x.cbp * (x.sale - x.fee) / 10000.0) end)::numeric comm,
      (case when x.status = 'finalized' then x.locked_cost else x.est_cost end)::numeric cost, 1::numeric w from (
    select so.id, so.show_id, ds.status, ds.platform, pl.part, pl.kind, pl.sku, pr.brand,
      case when ds.type = 'listed' then coalesce(so.placed_at, pl.scanned_at) else pl.scanned_at end at,
      so.sale_cents sale, coalesce(so.floor_cents, pl.floor_cents) flr,
      coalesce(nullif(so.package_key, ''), so.order_id, so.id::text) pkg,
      case when ds.status = 'finalized' then so.fee_cents else tfd_order_fee(so, ds.f, ds.platform) end fee,
      ds.cbp, so.commission_cents locked_comm, so.cost_cents locked_cost, so.fifo,
      lyr.unit_cost_cents est_cost, lyr.supplier, lyr.receipt_id
    from show_orders so join dash_s ds on ds.id = so.show_id join pulls pl on pl.id = so.pull_id join products pr on pr.sku = pl.sku
    left join lateral (
      select cl.unit_cost_cents, r.supplier, r.id receipt_id from cost_layers cl left join receipt_lines rl on rl.id = cl.receipt_line_id left join receipts r on r.id = rl.receipt_id
      where cl.id = coalesce((so.fifo->0->>'layer')::bigint,
        (select c2.id from cost_layers c2 where c2.sku = pl.sku and c2.qty_remaining > 0 order by c2.created_at, c2.id limit 1),
        (select c3.id from cost_layers c3 where c3.sku = pl.sku order by c3.created_at desc, c3.id desc limit 1))) lyr on true
    where so.state = 'matched'
      and (t1 is null or coalesce(case when ds.type = 'listed' then coalesce(so.placed_at, pl.scanned_at) else pl.scanned_at end, t1) >= t1)
      and (t2 is null or coalesce(case when ds.type = 'listed' then coalesce(so.placed_at, pl.scanned_at) else pl.scanned_at end, t2 - interval '1 day') < t2) offset 0) x;
  create index on dash_o (show_id); create index on dash_o (id);   -- before the changes below: an index made after an UPDATE can't be used in the same transaction
  delete from dash_o where (by_time and not tfd_dash_t_ok(at, p))
    or (cardinality(arr_pt) > 0 and not part = any(arr_pt)) or (cardinality(arr_sk) > 0 and not sku = any(arr_sk))
    or (cardinality(arr_br) > 0 and not lower(coalesce(brand, '')) = any(arr_br)) or (cardinality(arr_su) > 0 and not lower(coalesce(supplier, '')) = any(arr_su))
    or (cardinality(arr_lt) > 0 and not coalesce(receipt_id, 0) = any(arr_lt)) or (pmin is not null and sale < pmin) or (pmax is not null and sale > pmax);
  analyze dash_o;
  -- who sold it: the streamer(s) working when it was scanned (split if two); no hours entered → the show's streamers
  create temp table dash_w on commit drop as
    select o.id, x.profile_id, 1.0 / count(*) over (partition by o.id) w from dash_o o
    cross join lateral (
      select h.profile_id from show_shifts h where h.show_id = o.show_id and h.role = 'streamer' and o.at >= h.start_at and o.at < h.end_at
      union select sp.profile_id from show_people sp where sp.show_id = o.show_id and sp.role = 'streamer'
        and not exists (select 1 from show_shifts h where h.show_id = o.show_id and h.role = 'streamer' and o.at >= h.start_at and o.at < h.end_at)) x;
  create index on dash_w (id); analyze dash_w;
  if cardinality(arr_pp) > 0 then
    update dash_o o set w = coalesce((select sum(w.w) from dash_w w where w.id = o.id and w.profile_id = any(arr_pp)), 0) where true;
    delete from dash_o where w = 0;
  end if;

  -- hours, hourly pay and ad spend (not shown with product/Part filters)
  if not prod then
    if cardinality(arr_pp) > 0 then
      select coalesce(sum(tfd_dash_hours(h.start_at, h.end_at, p)), 0), coalesce(sum(tfd_dash_hours(h.start_at, h.end_at, p) * sp.hourly_cents), 0),
             coalesce(sum(case when ds.show_end_at > ds.show_start_at then ds.ad_spend_cents * tfd_dash_hours(h.start_at, h.end_at, p) / (extract(epoch from ds.show_end_at - ds.show_start_at) / 3600.0) end), 0)
        into hrs, hpay, ad
        from show_shifts h join dash_s ds on ds.id = h.show_id join show_people sp on sp.show_id = h.show_id and sp.profile_id = h.profile_id where h.profile_id = any(arr_pp);
    else
      select coalesce(sum(tfd_dash_hours(ds.show_start_at, ds.show_end_at, p)), 0),
             coalesce(sum(case when ds.show_end_at > ds.show_start_at then ds.ad_spend_cents * tfd_dash_hours(ds.show_start_at, ds.show_end_at, p) / (extract(epoch from ds.show_end_at - ds.show_start_at) / 3600.0)
                          when exists (select 1 from dash_o o where o.show_id = ds.id) then ds.ad_spend_cents else 0 end), 0)
        into hrs, ad from dash_s ds;
      select coalesce(sum(tfd_dash_hours(h.start_at, h.end_at, p) * sp.hourly_cents), 0) into hpay
        from show_shifts h join dash_s ds on ds.id = h.show_id join show_people sp on sp.show_id = h.show_id and sp.profile_id = h.profile_id;
    end if;
  end if;

  select jsonb_build_object(
      'revenue_cents', round(coalesce(sum(w * sale) filter (where kind <> 'giveaway'), 0)),
      'fees_cents', round(coalesce(sum(w * fee), 0)),
      'commission_cents', case when cardinality(arr_pp) > 0 then
          round(coalesce((select sum(round(sp.commission_bp * (o2.sale - coalesce(o2.fee, 0)) / 10000.0)) from dash_o o2 join show_people sp on sp.show_id = o2.show_id and sp.role = 'streamer' and sp.profile_id = any(arr_pp)), 0))
        else round(coalesce(sum(w * comm), 0)) end,
      'cost_cents', round(coalesce(sum(w * cost) filter (where kind <> 'giveaway'), 0)),
      'giveaway_cost_cents', round(coalesce(sum(w * cost) filter (where kind = 'giveaway'), 0)),
      'item_profit_cents', round(coalesce(sum(w * (sale - coalesce(fee, 0) - coalesce(comm, 0))), 0) - coalesce(sum(w * cost) filter (where kind <> 'giveaway'), 0)),
      'orders', round(coalesce(sum(w) filter (where kind <> 'giveaway'), 0), 2), 'giveaways', round(coalesce(sum(w) filter (where kind = 'giveaway'), 0), 2),
      'packages', count(distinct show_id::text || '|' || pkg), 'unique_skus', count(distinct sku),
      'below_floor', round(coalesce(sum(w) filter (where kind <> 'giveaway' and flr is not null and sale < flr), 0), 2),
      'near_floor', round(coalesce(sum(w) filter (where kind <> 'giveaway' and flr is not null and sale >= flr and sale < round(flr * (10000 + nb) / 10000.0)), 0), 2),
      'with_floor', round(coalesce(sum(w) filter (where kind <> 'giveaway' and flr is not null), 0), 2),
      'estimate', bool_or(status <> 'finalized'), 'missing_cost', count(*) filter (where cost is null), 'shows', count(distinct show_id))
    into tot from dash_o;
  -- returns (Kenny, Dec 12): what a return really costs = refund − platform fee given back − the unit's cost when it goes back on the shelf.
  -- Counted against the original order (same filters), taken off Net profit. Commission and pay never change.
  select coalesce(round(sum(o.w * (r.refund_cents - r.fee_back_cents - case when r.disposition = 'restock' then coalesce(r.cost_cents, 0) else 0 end))), 0) into rloss
    from returns r join dash_o o on o.id = r.show_order_id where r.undone_at is null;
  tot := tot || jsonb_build_object('product_filter', prod, 'near_floor_bp', nb,
    'hours', case when prod then null else round(hrs, 2) end, 'hourly_pay_cents', case when prod then null else round(hpay) end,
    'ad_spend_cents', case when prod then null else round(ad) end,
    'refunds', (select count(*) from returns r join dash_o o on o.id = r.show_order_id where r.undone_at is null),
    'refunds_cents', (select coalesce(round(sum(o.w * r.refund_cents)), 0) from returns r join dash_o o on o.id = r.show_order_id where r.undone_at is null),
    'returns_cost_cents', rloss,
    'net_profit_cents', case when prod then null else (tot->>'item_profit_cents')::numeric - round(hpay) - round(ad) - (tot->>'giveaway_cost_cents')::numeric - rloss end);
  out := jsonb_build_object('totals', tot);
  if not p_breakdowns then return out; end if;

  out := out || jsonb_build_object(
    'by_streamer', (select coalesce(jsonb_agg(x order by (x->>'revenue_cents')::numeric desc), '[]') from (
        select jsonb_build_object('id', pr.id, 'name', pr.name,
          'revenue_cents', round(coalesce((select sum(w.w * o.sale) from dash_w w join dash_o o on o.id = w.id where w.profile_id = pr.id and o.kind <> 'giveaway'), 0)),
          'orders', round(coalesce((select sum(w.w) from dash_w w join dash_o o on o.id = w.id where w.profile_id = pr.id and o.kind <> 'giveaway'), 0), 2),
          'fees_cents', round(coalesce((select sum(w.w * coalesce(o.fee, 0)) from dash_w w join dash_o o on o.id = w.id where w.profile_id = pr.id), 0)),
          'item_profit_cents', round(coalesce((select sum(w.w * (o.sale - coalesce(o.fee, 0) - coalesce(o.comm, 0) - case when o.kind = 'giveaway' then 0 else coalesce(o.cost, 0) end)) from dash_w w join dash_o o on o.id = w.id where w.profile_id = pr.id), 0)),
          'hours', case when prod then null else round((select coalesce(sum(tfd_dash_hours(h.start_at, h.end_at, p)), 0) from show_shifts h join dash_s ds on ds.id = h.show_id where h.profile_id = pr.id and h.role = 'streamer'), 2) end) x
        from profiles pr where pr.id in (select sp.profile_id from show_people sp join dash_s ds on ds.id = sp.show_id where sp.role = 'streamer')
          and (cardinality(arr_pp) = 0 or pr.id = any(arr_pp)) offset 0) t),   -- offset 0: work each line out once, not again for the sort
    'by_sku', (select coalesce(jsonb_agg(x order by (x->>'revenue_cents')::numeric desc), '[]') from (
        select jsonb_build_object('sku', o.sku, 'name', coalesce(max(pr.name), max(concat_ws(' ', pr.brand, pr.model))), 'brand', max(pr.brand),
          'orders', round(sum(o.w) filter (where o.kind <> 'giveaway'), 2), 'revenue_cents', round(coalesce(sum(o.w * o.sale) filter (where o.kind <> 'giveaway'), 0)),
          'fees_cents', round(coalesce(sum(o.w * coalesce(o.fee, 0)), 0)),
          'item_profit_cents', round(sum(o.w * (o.sale - coalesce(o.fee, 0) - coalesce(o.comm, 0) - case when o.kind = 'giveaway' then 0 else coalesce(o.cost, 0) end))),
          'below_floor', round(coalesce(sum(o.w) filter (where o.kind <> 'giveaway' and o.flr is not null and o.sale < o.flr), 0), 2)) x
        from dash_o o join products pr on pr.sku = o.sku group by o.sku order by sum(o.w * o.sale) desc limit 200) t),
    'by_brand', (select coalesce(jsonb_agg(x order by (x->>'revenue_cents')::numeric desc), '[]') from (
        select jsonb_build_object('brand', coalesce(o.brand, '(none)'), 'orders', round(sum(o.w) filter (where o.kind <> 'giveaway'), 2),
          'revenue_cents', round(coalesce(sum(o.w * o.sale) filter (where o.kind <> 'giveaway'), 0)),
          'fees_cents', round(coalesce(sum(o.w * coalesce(o.fee, 0)), 0)),
          'item_profit_cents', round(sum(o.w * (o.sale - coalesce(o.fee, 0) - coalesce(o.comm, 0) - case when o.kind = 'giveaway' then 0 else coalesce(o.cost, 0) end)))) x
        from dash_o o group by o.brand) t),
    'by_show', (select coalesce(jsonb_agg(x order by (x->>'at') desc), '[]') from (
        select jsonb_build_object('id', ds.id, 'label', tfd_show_label((select s2 from shows s2 where s2.id = ds.id)), 'platform', ds.platform, 'status', ds.status,
          'at', coalesce(ds.show_start_at, ds.started_at, ds.created_at),
          'streamers', (select coalesce(jsonb_agg(pr.name order by pr.name), '[]') from show_people sp join profiles pr on pr.id = sp.profile_id where sp.show_id = ds.id and sp.role = 'streamer'),
          'hours', case when prod then null else round(tfd_dash_hours(ds.show_start_at, ds.show_end_at, p), 2) end,
          'orders', round(coalesce((select sum(o.w) from dash_o o where o.show_id = ds.id and o.kind <> 'giveaway'), 0), 2),
          'revenue_cents', round(coalesce((select sum(o.w * o.sale) from dash_o o where o.show_id = ds.id and o.kind <> 'giveaway'), 0)),
          'fees_cents', round(coalesce((select sum(o.w * coalesce(o.fee, 0)) from dash_o o where o.show_id = ds.id), 0)),
          'item_profit_cents', round(coalesce((select sum(o.w * (o.sale - coalesce(o.fee, 0) - coalesce(o.comm, 0) - case when o.kind = 'giveaway' then 0 else coalesce(o.cost, 0) end)) from dash_o o where o.show_id = ds.id), 0)),
          'net_profit_cents', case when prod or cardinality(arr_pp) > 0 then null else round(
              coalesce((select sum(o.w * (o.sale - coalesce(o.fee, 0) - coalesce(o.comm, 0) - coalesce(o.cost, 0))) from dash_o o where o.show_id = ds.id), 0)
            - coalesce((select sum(tfd_dash_hours(h.start_at, h.end_at, p) * sp.hourly_cents) from show_shifts h join show_people sp on sp.show_id = h.show_id and sp.profile_id = h.profile_id where h.show_id = ds.id), 0)
            - case when ds.show_end_at > ds.show_start_at then ds.ad_spend_cents * tfd_dash_hours(ds.show_start_at, ds.show_end_at, p) / (extract(epoch from ds.show_end_at - ds.show_start_at) / 3600.0) else ds.ad_spend_cents end
            - coalesce((select sum(o.w * (r.refund_cents - r.fee_back_cents - case when r.disposition = 'restock' then coalesce(r.cost_cents, 0) else 0 end))
                from returns r join dash_o o on o.id = r.show_order_id where r.undone_at is null and o.show_id = ds.id), 0)) end) x
        from dash_s ds where exists (select 1 from dash_o o where o.show_id = ds.id) or (not prod and tfd_dash_hours(ds.show_start_at, ds.show_end_at, p) > 0) offset 0) t),
    'pending_shows', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'label', tfd_show_label(s), 'platform', s.platform, 'status', s.status,
          'at', coalesce(s.show_start_at, s.started_at, s.created_at)) order by coalesce(s.show_start_at, s.started_at, s.created_at) desc), '[]')
        from shows s where s.deleted_at is null and s.status in ('setup','live','ended')
          and (cardinality(arr_b) = 0 or s.id = any(arr_b)) and (cardinality(arr_pl) = 0 or s.platform = any(arr_pl))));
  return out;
end $function$;
