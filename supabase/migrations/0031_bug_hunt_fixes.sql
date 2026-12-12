-- 0031: fixes from the pre-launch bug hunt (Dec 12, 2026).
--  1. Unconfirm / delete a lot: after the lot's units leave stock, Whatnot + TikTok are trimmed to what's left on hand.
--     Before, the trim ran while the lot's units were still counted, so if units had been moved between platforms (or a show
--     was holding some), Whatnot/TikTok kept units that no longer exist and Unassigned went negative.
--  2. Streamers and packers never get a show's money totals (cost, profit, everyone's pay) from tfd_show. Admins only.
--  3. A return of a $0 order (e.g. a giveaway sent back) no longer crashes: there is no refund line to track.
--  4. No units land in Unassigned by default (Kenny's rule): a restocked return goes back to the platform it was sold on;
--     a count correction (+units, or undoing a removal) goes where "Extra units go to" says.
--  5. Brand rules match brand names ignoring case, spaces and punctuation ("Saint Laurent" = "Saint-Laurent" = "SAINT LAURENT").
--  6. Signed-out visitors (anon) can't call the tfd_* functions added in 0016–0021 (they were already refused inside; now
--     they can't call them at all, like every other tfd_* function).
--  7. Dashboard: a return comes off Net profit (refund − fee given back − the unit's cost if it went back on the shelf),
--     counted against the original order. Commission and pay never change.

-- ---------------------------------------------------------------- 1. unconfirm trims platforms after the units are gone
create or replace function tfd_lot_unconfirm_core(p_id bigint, p_actor text, p_reason text) returns jsonb language plpgsql security definer set search_path = public as $$
declare r receipts; bad text; units int; x record; skus text[];
begin
  select * into r from receipts where id = p_id for update;
  if r.id is null then raise exception 'No such lot'; end if;
  if r.status <> 'confirmed' then raise exception 'Only a confirmed lot can be unconfirmed'; end if;
  select string_agg(t.sku || ' (' || t.gone || ' of ' || t.q || ')', ', ') into bad
    from (select c.sku, sum(c.qty_in - c.qty_remaining) gone, sum(c.qty_in) q from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id
          where rl.receipt_id = p_id group by c.sku having sum(c.qty_in - c.qty_remaining) > 0) t;
  if bad is not null then raise exception 'Can''t unconfirm "%": some of its units already left stock: SKU %. Fix single SKUs in Adjustments instead', r.name, bad; end if;
  select string_agg(t.sku || ' (' || tfd_held(t.sku) || ' held)', ', ') into bad
    from (select c.sku, sum(c.qty_in) q from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id where rl.receipt_id = p_id group by c.sku) t
    where tfd_on_hand(t.sku) - t.q < tfd_held(t.sku);
  if bad is not null then raise exception 'Can''t unconfirm "%": shows are holding units it brought in: SKU %. Void those pulls or delete the show first', r.name, bad; end if;
  units := 0;
  select coalesce(array_agg(distinct c.sku::text), '{}') into skus from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id where rl.receipt_id = p_id;
  for x in select c.sku, sum(c.qty_in)::int q, sum(c.qty_in::bigint * c.unit_cost_cents) v from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id
           where rl.receipt_id = p_id group by c.sku order by c.sku loop
    insert into stock_moves (sku, kind, qty, value_cents, reason, receipt_id, actor, detail)
      values (x.sku, 'lot_unconfirm', -x.q, -x.v, p_reason, p_id, p_actor, jsonb_build_object('lot', r.name));
    units := units + x.q;
  end loop;
  delete from cost_layers where receipt_line_id in (select id from receipt_lines where receipt_id = p_id);
  -- the units are gone now: Whatnot + TikTok can't hold more than what's on hand
  for x in select unnest(skus) sku loop perform tfd_alloc_fit(x.sku, p_actor); end loop;
  update receipt_lines set result_sku = null where receipt_id = p_id and result_sku is not null;
  update receipts set status = 'draft', confirmed_by = null, confirmed_at = null where id = p_id;
  perform tfd_log(p_actor, 'Inventory', 'lot_unconfirm', 'Lot unconfirmed (back to draft): ' || r.name || ', ' || units || ' unit(s) taken back out of stock',
    jsonb_build_object('receipt', p_id), p_reason);
  return jsonb_build_object('ok', true, 'units', units);
end $$;

-- repair any SKU that is already over (Whatnot + TikTok > on hand)
do $$ declare x record; begin
  for x in select p.sku from products p where tfd_bucket(p.sku, 'whatnot') + tfd_bucket(p.sku, 'tiktok') > tfd_on_hand(p.sku) loop
    perform tfd_alloc_fit(x.sku, 'System');
  end loop;
end $$;

-- ---------------------------------------------------------------- 2. show money totals: admins only
create or replace function tfd_show(p_id bigint) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_live_require(); s shows := tfd_show_get(p_id);
begin
  if s.deleted_at is not null then raise exception 'This show was deleted. Restore it from Shows → Deleted'; end if;
  return to_jsonb(s) - 'caps' - 'scope_skus' - case when me.role = 'admin' then '{}'::text[] else array['totals', 'ad_spend_cents'] end || jsonb_build_object(
    'label', tfd_show_label(s), 'is_admin', me.role = 'admin', 'fees', tfd_show_fees(s), 'default_fees', tfd_get_setting('platform.' || s.platform),
    'people', (select coalesce(jsonb_agg(jsonb_build_object('profile_id', sp.profile_id, 'name', pr.name, 'role', sp.role, 'lead', sp.lead,
        'hourly_cents', case when me.role = 'admin' then sp.hourly_cents end, 'commission_bp', case when me.role = 'admin' then sp.commission_bp end)
        order by sp.role desc, sp.lead desc, pr.name), '[]') from show_people sp join profiles pr on pr.id = sp.profile_id where sp.show_id = p_id),
    'shifts', case when me.role = 'admin' then (select coalesce(jsonb_agg(jsonb_build_object('id', h.id, 'profile_id', h.profile_id, 'name', pr.name, 'role', h.role,
        'start_at', h.start_at, 'end_at', h.end_at) order by h.start_at, h.id), '[]') from show_shifts h join profiles pr on pr.id = h.profile_id where h.show_id = p_id) end,
    'counts', jsonb_build_object('part', (select count(*) from pulls where show_id = p_id and part = s.part and status = 'held' and kind <> 'win'),
       'total', (select count(*) from pulls where show_id = p_id and status = 'held'),
       'giveaways', (select count(*) from pulls where show_id = p_id and status = 'held' and kind = 'giveaway'),
       'wins', (select count(*) from pulls where show_id = p_id and status = 'held' and kind = 'win'),
       'void', (select count(*) from pulls where show_id = p_id and status = 'void'),
       'bundles', (select count(distinct bundle_no) from pulls where show_id = p_id and status = 'held' and kind = 'bundle'),
       'open_bundle_items', (select count(*) from pulls where show_id = p_id and status = 'held' and kind = 'bundle' and bundle_no = s.open_bundle),
       'open_bundle_floor', (select sum(floor_cents) from pulls where show_id = p_id and status = 'held' and kind = 'bundle' and bundle_no = s.open_bundle)),
    'pulls', (select coalesce(jsonb_agg(jsonb_build_object('id', pl.id, 'part', pl.part, 'pull_no', pl.pull_no, 'sku', pl.sku, 'kind', pl.kind, 'bundle_no', pl.bundle_no, 'status', pl.status,
        'at', pl.scanned_at, 'by', pl.scanned_by, 'outside_list', pl.outside_list, 'note', pl.note,
        'name', coalesce(pr.name, concat_ws(' ', pr.brand, pr.model)), 'brand', pr.brand, 'model', pr.model, 'color_code', pr.color_code, 'lens_size', pr.lens_size)
        order by pl.id desc), '[]') from pulls pl join products pr on pr.sku = pl.sku where pl.show_id = p_id));
end $$;

-- ---------------------------------------------------------------- 3 + 4. returns: $0 orders, and the unit goes back to its platform
create or replace function tfd_return_create(p_order bigint, p_disposition text, p_note text default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); so show_orders; s shows; pl pulls; pk packages; rid bigint; lid bigint; cost int;
begin
  select * into so from show_orders where id = p_order for update;
  if so.id is null then raise exception 'No such order'; end if;
  select * into s from shows where id = so.show_id;
  if s.status <> 'finalized' or so.state <> 'matched' then raise exception 'Only orders from finalized shows can be returned'; end if;
  if exists (select 1 from returns where show_order_id = so.id and undone_at is null) then raise exception 'That order was already returned'; end if;
  if p_disposition not in ('restock','defective') then raise exception 'Pick restock or defective'; end if;
  select * into pk from packages where id = so.package_id;
  if pk.id is not null and pk.status <> 'packed' then raise exception 'That order hasn''t been packed and shipped yet, so it isn''t a return'; end if;
  select * into pl from pulls where id = so.pull_id;
  cost := coalesce(so.cost_cents, (select unit_cost_cents from cost_layers where sku = pl.sku and unit_cost_cents is not null order by created_at desc, id desc limit 1));
  if cost is null then raise exception 'SKU % has no known cost, so the return can''t be valued. Ask Claude', pl.sku; end if;
  insert into returns (show_order_id, show_id, sku, disposition, refund_cents, fee_back_cents, cost_cents, note, created_by)
    values (so.id, s.id, pl.sku, p_disposition, so.sale_cents, coalesce(so.fee_cents, 0), cost, nullif(trim(p_note), ''), me.name) returning id into rid;
  if p_disposition = 'restock' then
    insert into cost_layers (sku, unit_cost_cents, qty_in, qty_remaining) values (pl.sku, cost, 1, 1) returning id into lid;
    update returns set layer_id = lid where id = rid;
    insert into stock_moves (sku, kind, qty, value_cents, reason, actor, detail) values (pl.sku, 'return_in', 1, cost, 'return',
      me.name, jsonb_build_object('return', rid, 'order', so.order_id, 'show', s.id, 'platform', s.platform, 'layer', lid));
  else
    insert into stock_moves (sku, kind, qty, value_cents, reason, actor, detail) values (pl.sku, 'return_defective', 0, -cost, 'defective return',
      me.name, jsonb_build_object('return', rid, 'order', so.order_id, 'show', s.id));
  end if;
  if so.sale_cents > 0 then   -- a $0 order (giveaway) has no refund to track
    insert into ledger_entries (entry_date, category, direction, amount_cents, description, source, return_id, created_by)
      values ((now() at time zone 'America/New_York')::date, 'Refund', 'track', so.sale_cents,
        'Return: order ' || coalesce(so.order_id, '#' || so.id) || ' · SKU ' || pl.sku || ' · ' || case when p_disposition = 'restock' then 'restocked' else 'defective' end
        || ' (platform fee back $' || to_char(coalesce(so.fee_cents, 0) / 100.0, 'FM999999990.00') || ')', 'return', rid, me.name);
  end if;
  perform tfd_log(me.name, 'Ledger', 'return', 'Return logged: order ' || coalesce(so.order_id, '#' || so.id) || ' (' || tfd_show_label(s) || '), SKU ' || pl.sku || ', refund $'
    || to_char(so.sale_cents / 100.0, 'FM999999990.00') || ', ' || case when p_disposition = 'restock' then 'back in stock (' || tfd_plat_name(s.platform) || ')' else 'defective, cost written off' end,
    jsonb_build_object('return', rid, 'order', so.id), nullif(trim(p_note), ''));
  return jsonb_build_object('ok', true, 'id', rid, 'refund_cents', so.sale_cents, 'fee_back_cents', coalesce(so.fee_cents, 0), 'cost_cents', cost);
end $$;

-- ---------------------------------------------------------------- 4. stock moves: units that come back in don't default to Unassigned
alter table stock_alloc drop constraint if exists stock_alloc_kind_check;
alter table stock_alloc add constraint stock_alloc_kind_check check (kind in ('lot','lot_undo','sale','sale_undo','move','assign','update','fit','return','adjust'));

-- as 0030, plus: return_in → the platform it was sold on; adjust_in (and undoing a removal) → "Extra units go to"
create or replace function tfd_alloc_on_move() returns trigger language plpgsql security definer set search_path = public as $$
declare r receipts; sp jsonb; p text; n int; back int; c jsonb;
begin
  if new.kind = 'receipt' and new.qty > 0 then
    select * into r from receipts where id = new.receipt_id;
    sp := case when r.split_whatnot_pct is not null then jsonb_build_object('whatnot_pct', r.split_whatnot_pct, 'tiktok_pct', r.split_tiktok_pct) else tfd_rule_pct(new.sku) end;
    c := tfd_split_calc(new.qty, coalesce((sp->>'whatnot_pct')::int, 0), coalesce((sp->>'tiktok_pct')::int, 0), coalesce(r.extra_to, tfd_extra_default()));
    foreach p in array array['whatnot','tiktok'] loop
      n := (c->>p)::int;
      if n > 0 then perform tfd_alloc_add(new.sku, p, n, 'lot', new.actor, null, new.receipt_id); end if;
    end loop;
  elsif new.kind in ('receipt_undo', 'lot_unconfirm') then
    foreach p in array array['whatnot','tiktok'] loop
      select coalesce(sum(qty), 0) into n from stock_alloc where sku = new.sku and platform = p and receipt_id = new.receipt_id and kind in ('lot','lot_undo');
      back := least(n, greatest(tfd_bucket(new.sku, p) - tfd_held_on(new.sku, p), 0));
      perform tfd_alloc_add(new.sku, p, -back, 'lot_undo', new.actor, 'lot undone', new.receipt_id);
    end loop;
    perform tfd_alloc_fit(new.sku, new.actor);
  elsif new.kind = 'return_in' and new.qty > 0 then
    p := coalesce(new.detail->>'platform', (select platform from shows where id = (new.detail->>'show')::bigint));
    if p in ('whatnot','tiktok') then perform tfd_alloc_add(new.sku, p, new.qty, 'return', new.actor, 'restocked return'); end if;
  elsif (new.kind = 'adjust_in' and new.qty > 0) or (new.kind = 'adjust_undo' and new.qty > 0) then
    p := tfd_extra_default();
    if p in ('whatnot','tiktok') then perform tfd_alloc_add(new.sku, p, new.qty, 'adjust', new.actor, 'units added'); end if;
  elsif new.kind in ('adjust_out') or (new.kind = 'adjust_undo' and new.qty < 0) then
    perform tfd_alloc_fit(new.sku, new.actor);
  end if;
  return null;
end $$;

-- ---------------------------------------------------------------- 5. brand rules ignore case, spaces and punctuation
create or replace function tfd_brand_key(p text) returns text language sql immutable as $$ select regexp_replace(lower(coalesce(p, '')), '[^a-z0-9]', '', 'g') $$;
update split_rules set brand = tfd_brand_key(label) where brand is distinct from tfd_brand_key(label);

create or replace function tfd_rule_pct(p_sku text, p_default jsonb default null) returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(
    (select jsonb_build_object('whatnot_pct', r.whatnot_pct, 'tiktok_pct', r.tiktok_pct, 'rule', r.label) from split_rules r join products p on tfd_brand_key(p.brand) = r.brand where p.sku = p_sku),
    coalesce(p_default, tfd_split_pct())) $$;

create or replace function tfd_split_rules() returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform tfd_require('admin');
  return coalesce((select jsonb_agg(jsonb_build_object('brand', r.label, 'whatnot_pct', r.whatnot_pct, 'tiktok_pct', r.tiktok_pct, 'set_by', r.set_by, 'set_at', r.set_at,
      'skus', (select count(*) from products p where tfd_brand_key(p.brand) = r.brand)) order by r.label) from split_rules r), '[]');
end $$;

create or replace function tfd_split_rule_set(p_brand text, p_whatnot_pct int, p_tiktok_pct int, p_reason text default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); k text := tfd_brand_key(p_brand); old split_rules;
begin
  if k = '' then raise exception 'Enter a brand'; end if;
  select * into old from split_rules where brand = k;
  if p_whatnot_pct is null and p_tiktok_pct is null then
    if old.brand is null then return jsonb_build_object('ok', true, 'unchanged', true); end if;
    delete from split_rules where brand = k;
    perform tfd_log(me.name, 'Inventory', 'split_rule', 'Brand rule removed: ' || old.label || ' (was Whatnot ' || old.whatnot_pct || '% / TikTok ' || old.tiktok_pct || '%)',
      jsonb_build_object('brand', old.label, 'previous', to_jsonb(old)), p_reason);
    return jsonb_build_object('ok', true, 'removed', true);
  end if;
  if p_whatnot_pct is null or p_tiktok_pct is null or p_whatnot_pct < 0 or p_tiktok_pct < 0 then raise exception 'Enter a %% for each platform (0 to 100)'; end if;
  if p_whatnot_pct + p_tiktok_pct > 100 then raise exception 'Whatnot + TikTok can''t be more than 100%%'; end if;
  insert into split_rules (brand, label, whatnot_pct, tiktok_pct, set_by) values (k, trim(p_brand), p_whatnot_pct, p_tiktok_pct, me.name)
    on conflict (brand) do update set label = excluded.label, whatnot_pct = excluded.whatnot_pct, tiktok_pct = excluded.tiktok_pct, set_by = excluded.set_by, set_at = now();
  perform tfd_log(me.name, 'Inventory', 'split_rule', 'Brand rule ' || trim(p_brand) || ': Whatnot ' || p_whatnot_pct || '% / TikTok ' || p_tiktok_pct || '%'
    || case when old.brand is not null then ' (was ' || old.whatnot_pct || '% / ' || old.tiktok_pct || '%)' else '' end || '. New lots from now on; Update follows it too',
    jsonb_build_object('brand', trim(p_brand), 'whatnot_pct', p_whatnot_pct, 'tiktok_pct', p_tiktok_pct, 'previous', case when old.brand is not null then to_jsonb(old) end), p_reason);
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- 7. Dashboard: returns come off Net profit
-- (as 0020, plus returns: totals.refunds / refunds_cents / returns_cost_cents, and Net profit and each show's net profit subtract the return cost)
create or replace function tfd_dash_calc(p jsonb, p_breakdowns boolean) returns jsonb language plpgsql security definer set search_path = public as $$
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
  tot jsonb; hrs numeric; hpay numeric; ad numeric; out jsonb; rloss numeric;
begin
  prod := cardinality(arr_sk) + cardinality(arr_br) + cardinality(arr_su) + cardinality(arr_lt) + cardinality(arr_pt) > 0 or pmin is not null or pmax is not null;
  -- shows in scope (CSV imported; finalized numbers are final, matched ones are estimates)
  drop table if exists dash_s; drop table if exists dash_o; drop table if exists dash_w;
  create temp table dash_s on commit drop as
    select s.*, tfd_show_fees(s) f, tfd_show_comm_bp(s) cbp from shows s
    where s.deleted_at is null and s.status in ('matched','finalized')
      and (cardinality(arr_b) = 0 or s.id = any(arr_b)) and (cardinality(arr_pl) = 0 or s.platform = any(arr_pl));
  create temp table dash_o on commit drop as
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
    where so.state = 'matched';
  delete from dash_o where not tfd_dash_t_ok(at, p)
    or (cardinality(arr_pt) > 0 and not part = any(arr_pt)) or (cardinality(arr_sk) > 0 and not sku = any(arr_sk))
    or (cardinality(arr_br) > 0 and not lower(coalesce(brand, '')) = any(arr_br)) or (cardinality(arr_su) > 0 and not lower(coalesce(supplier, '')) = any(arr_su))
    or (cardinality(arr_lt) > 0 and not coalesce(receipt_id, 0) = any(arr_lt)) or (pmin is not null and sale < pmin) or (pmax is not null and sale > pmax);
  alter table dash_o add column comm numeric, add column cost numeric, add column w numeric not null default 1;
  update dash_o set comm = case when status = 'finalized' then locked_comm when fee is null then null else round(cbp * (sale - fee) / 10000.0) end,
                    cost = case when status = 'finalized' then locked_cost else est_cost end
    where true;   -- Supabase refuses an UPDATE with no WHERE
  -- who sold it: the streamer(s) working when it was scanned (split if two); no hours entered → the show's streamers
  create temp table dash_w on commit drop as
    select o.id, x.profile_id, 1.0 / count(*) over (partition by o.id) w from dash_o o
    cross join lateral (
      select h.profile_id from show_shifts h where h.show_id = o.show_id and h.role = 'streamer' and o.at >= h.start_at and o.at < h.end_at
      union select sp.profile_id from show_people sp where sp.show_id = o.show_id and sp.role = 'streamer'
        and not exists (select 1 from show_shifts h where h.show_id = o.show_id and h.role = 'streamer' and o.at >= h.start_at and o.at < h.end_at)) x;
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
          and (cardinality(arr_pp) = 0 or pr.id = any(arr_pp))) t),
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
        from dash_s ds where exists (select 1 from dash_o o where o.show_id = ds.id) or (not prod and tfd_dash_hours(ds.show_start_at, ds.show_end_at, p) > 0)) t),
    'pending_shows', (select coalesce(jsonb_agg(jsonb_build_object('id', s.id, 'label', tfd_show_label(s), 'platform', s.platform, 'status', s.status,
          'at', coalesce(s.show_start_at, s.started_at, s.created_at)) order by coalesce(s.show_start_at, s.started_at, s.created_at) desc), '[]')
        from shows s where s.deleted_at is null and s.status in ('setup','live','ended')
          and (cardinality(arr_b) = 0 or s.id = any(arr_b)) and (cardinality(arr_pl) = 0 or s.platform = any(arr_pl))));
  return out;
end $$;

-- ---------------------------------------------------------------- 6. grants
revoke all on function tfd_alloc_on_move() from public, anon, authenticated;
revoke execute on function tfd_brand_key(text), tfd_rule_pct(text, jsonb), tfd_lot_unconfirm_core(bigint, text, text) from public, anon, authenticated;
revoke execute on function tfd_pack_bulk(bigint[]), tfd_inventory_value(), tfd_lot_report(bigint), tfd_receipt_column_set(bigint, text, text, boolean),
  tfd_show_stock_mode(bigint, text), tfd_product_name(text, text, text, text, text), tfd_return_lookup(text), tfd_return_create(bigint, text, text),
  tfd_return_undo(bigint, text), tfd_returns_summary(date, date), tfd_ledger(date, date), tfd_ledger_save(bigint, date, text, bigint, text),
  tfd_ledger_delete(bigint, text), tfd_show(bigint), tfd_split_rules(), tfd_split_rule_set(text, int, int, text) from public, anon;
revoke execute on function tfd_name_fill() from public, anon, authenticated;
grant execute on function tfd_pack_bulk(bigint[]), tfd_inventory_value(), tfd_lot_report(bigint), tfd_receipt_column_set(bigint, text, text, boolean),
  tfd_show_stock_mode(bigint, text), tfd_return_lookup(text), tfd_return_create(bigint, text, text), tfd_return_undo(bigint, text), tfd_returns_summary(date, date),
  tfd_ledger(date, date), tfd_ledger_save(bigint, date, text, bigint, text), tfd_ledger_delete(bigint, text), tfd_show(bigint), tfd_split_rules(),
  tfd_split_rule_set(text, int, int, text) to authenticated;
