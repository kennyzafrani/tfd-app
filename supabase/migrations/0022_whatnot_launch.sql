-- 0022: Whatnot launch. Framedrop Bundles (open a bundle on the live screen, scan the frames the winner picked, close it;
-- the show report's "Framedrop Bundle #N" is matched to app Bundle #N, one order line per frame with the sale divided by cost: the bundle is one sale against its combined cost and floor),
-- Whatnot listings sell by SKU (an SKU sold with no recorded win is matched automatically), and Whatnot exports list
-- only Whatnot's share of each SKU.

alter table pulls drop constraint if exists pulls_kind_check;
alter table pulls add constraint pulls_kind_check check (kind in ('normal','giveaway','win','bundle'));
alter table pulls add column if not exists bundle_no int;
alter table shows add column if not exists next_bundle int not null default 1, add column if not exists open_bundle int;
alter table show_orders add column if not exists bundle_no int, add column if not exists bundle_part int;
drop index if exists pulls_num;
create unique index if not exists pulls_num on pulls (show_id, part, pull_no) where status <> 'void' and kind not in ('win','bundle');
create unique index if not exists pulls_bundle on pulls (show_id, bundle_no, pull_no) where status <> 'void' and kind = 'bundle';

-- fixed fee and the shipping part of the fee are charged once per order, not once per frame of a bundle
create or replace function tfd_order_fee(o show_orders, f jsonb, p_platform text) returns int language sql immutable as $$
  select case when f is null or jsonb_typeof(f->'pct_sale_bp') is distinct from 'number' then null
    else round(o.sale_cents * (f->>'pct_sale_bp')::numeric / 10000
      + case when coalesce(o.bundle_part, 1) > 1 then 0 else
          coalesce(case when p_platform = 'whatnot' then (f->>'typical_ship_cents')::int else o.ship_cents end, 0) * coalesce((f->>'pct_ship_bp')::numeric, 0) / 10000
          + coalesce((f->>'fixed_cents')::int, 0) end)::int end $$;

-- ---------------------------------------------------------------- live screen: bundles
create or replace function tfd_bundle_start(p_show bigint) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_live_require(); s shows;
begin
  select * into s from shows where id = p_show for update;
  if s.id is null or s.deleted_at is not null then raise exception 'No such show'; end if;
  if s.platform <> 'whatnot' then raise exception 'Framedrop Bundles are for Whatnot shows'; end if;
  if s.status = 'setup' then perform tfd_show_golive(p_show, me.name); select * into s from shows where id = p_show; end if;
  if s.status <> 'live' then raise exception 'The show isn''t live'; end if;
  if s.open_bundle is not null then raise exception 'Bundle #% is still open. Close it first', s.open_bundle; end if;
  update shows set open_bundle = next_bundle, next_bundle = next_bundle + 1 where id = p_show;
  perform tfd_log(me.name, 'Shows', 'bundle_start', 'Framedrop Bundle #' || s.next_bundle || ' opened (' || tfd_show_label(s) || ')', jsonb_build_object('show', p_show));
  return jsonb_build_object('ok', true, 'bundle_no', s.next_bundle);
end $$;

create or replace function tfd_bundle_scan(p_show bigint, p_sku text) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_live_require(); s shows; chk jsonb; pl pulls; sk text := trim(p_sku); n int;
begin
  select * into s from shows where id = p_show for update;
  if s.status <> 'live' then raise exception 'The show isn''t live'; end if;
  if s.open_bundle is null then raise exception 'No bundle is open'; end if;
  chk := tfd_scan_check(s, sk, true);
  if chk ? 'error' then return jsonb_build_object('ok', false) || chk || jsonb_build_object('card', tfd_scard(sk, s)); end if;
  select coalesce(max(pull_no), 0) + 1 into n from pulls where show_id = p_show and kind = 'bundle' and bundle_no = s.open_bundle and status <> 'void';
  insert into pulls (show_id, part, pull_no, sku, kind, bundle_no, outside_list, scanned_by)
    values (p_show, 0, n, sk, 'bundle', s.open_bundle, s.scope_skus is not null and not sk = any(s.scope_skus), me.name) returning * into pl;
  return jsonb_build_object('ok', true, 'pull', to_jsonb(pl), 'card', tfd_scard(sk, s), 'bundle_no', s.open_bundle, 'items', n);
end $$;

create or replace function tfd_bundle_close(p_show bigint) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_live_require(); s shows; n int;
begin
  select * into s from shows where id = p_show for update;
  if s.open_bundle is null then raise exception 'No bundle is open'; end if;
  select count(*) into n from pulls where show_id = p_show and kind = 'bundle' and bundle_no = s.open_bundle and status = 'held';
  if n = 0 then update shows set open_bundle = null, next_bundle = next_bundle - 1 where id = p_show;   -- nothing scanned: the number is reused
  else update shows set open_bundle = null where id = p_show; end if;
  perform tfd_log(me.name, 'Shows', 'bundle_close', 'Framedrop Bundle #' || s.open_bundle || ' closed with ' || n || ' frame(s) (' || tfd_show_label(s) || ')', jsonb_build_object('show', p_show));
  return jsonb_build_object('ok', true, 'bundle_no', s.open_bundle, 'items', n);
end $$;

-- ending the show closes an open bundle
create or replace function tfd_bundle_autoclose() returns trigger language plpgsql as $$
begin
  if new.status <> 'live' and old.status = 'live' and new.open_bundle is not null then
    if not exists (select 1 from pulls where show_id = new.id and kind = 'bundle' and bundle_no = new.open_bundle and status = 'held') then new.next_bundle := new.next_bundle - 1; end if;
    new.open_bundle := null;
  end if;
  return new;
end $$;
drop trigger if exists shows_bundle_autoclose on shows;
create trigger shows_bundle_autoclose before update of status on shows for each row execute function tfd_bundle_autoclose();

-- ---------------------------------------------------------------- import: match a bundle order to its frames
create or replace function tfd_match_bundle(p_order bigint) returns void language plpgsql security definer set search_path = public as $$
declare o show_orders; s shows; pls pulls[]; pl pulls; tot_cost bigint; share int; left_ int; i int := 0; n int; nid bigint;
begin
  select * into o from show_orders where id = p_order for update;
  select * into s from shows where id = o.show_id;
  select array_agg(p order by p.pull_no) into pls from pulls p where p.show_id = s.id and p.kind = 'bundle' and p.bundle_no = o.pull_no and p.status in ('held','released');
  n := coalesce(cardinality(pls), 0);
  if n = 0 then update show_orders set state = 'needs_match', problem = 'no_bundle', bundle_no = o.pull_no where id = o.id; return; end if;
  if exists (select 1 from show_orders x where x.bundle_no = o.pull_no and x.show_id = s.id and x.state = 'matched' and x.id <> o.id) then
    update show_orders set state = 'needs_match', problem = 'duplicate', bundle_no = o.pull_no where id = o.id; return; end if;
  -- the bundle is one sale; each frame's slice is in proportion to its cost, so every frame shows the bundle's margin
  select sum(coalesce((tfd_fifo_costs(p.sku, 1))[1], 0)) into tot_cost from unnest(pls) p;
  left_ := o.sale_cents;
  foreach pl in array pls loop
    i := i + 1;
    share := case when i = n then left_
                  when tot_cost > 0 then round(o.sale_cents * coalesce((tfd_fifo_costs(pl.sku, 1))[1], 0)::numeric / tot_cost)::int
                  else round(o.sale_cents::numeric / n)::int end;
    left_ := left_ - share;
    if pl.status = 'released' then update pulls set status = 'held', released_import = null, note = null where id = pl.id; end if;
    if i = 1 then
      update show_orders set state = 'matched', pull_id = pl.id, match_how = 'bundle', problem = null, ack = false, sale_cents = share, bundle_no = o.pull_no, bundle_part = 1,
        note = 'Framedrop Bundle #' || o.pull_no || ': frame 1 of ' || n || ' (bundle sold for ' || to_char(o.sale_cents / 100.0, 'FM999999990.00') || ')' where id = o.id;
    else
      insert into show_orders (import_id, show_id, line_no, order_id, status, product_name, part, pull_no, file_sku, sale_cents, ship_cents, coupon_cents, placed_local, placed_at,
          tracking, package_key, buyer, ship_name, raw, state, pull_id, match_how, bundle_no, bundle_part, note)
        values (o.import_id, o.show_id, o.line_no, o.order_id, o.status, o.product_name, o.part, o.pull_no, pl.sku, share, 0, null, o.placed_local, o.placed_at,
          o.tracking, o.package_key, o.buyer, o.ship_name, null, 'matched', pl.id, 'bundle', o.pull_no, i,
          'Framedrop Bundle #' || o.pull_no || ': frame ' || i || ' of ' || n);
    end if;
  end loop;
end $$;

create or replace function tfd_match_one(p_order bigint, p_skip_window boolean default false) returns void language plpgsql security definer set search_path = public as $$
declare o show_orders; s shows; pl pulls; maxpart int; lo timestamptz; hi timestamptz;
begin
  select * into o from show_orders where id = p_order for update;
  select * into s from shows where id = o.show_id;
  if o.status <> 'paid' then update show_orders set state = 'failed', problem = null where id = o.id; return; end if;
  if o.product_name ~* 'bundle' and o.pull_no is not null then perform tfd_match_bundle(o.id); return; end if;
  if s.type = 'listed' then
    if o.file_sku ~ '^\d{6}$' then
      select * into pl from pulls p where p.show_id = s.id and p.kind = 'win' and p.status = 'held' and p.sku = o.file_sku
        and not exists (select 1 from show_orders x where x.pull_id = p.id and x.state = 'matched') order by p.pull_no limit 1;
      if pl.id is null then
        if not exists (select 1 from products where sku = o.file_sku) then update show_orders set state = 'needs_match', problem = 'no_sku' where id = o.id; return; end if;
        if tfd_available(o.file_sku) < 1 then update show_orders set state = 'needs_match', problem = 'no_stock' where id = o.id; return; end if;
        insert into pulls (show_id, part, pull_no, sku, kind, outside_list, scanned_by, scanned_at, note, from_order)
          values (s.id, 0, s.next_win, o.file_sku, 'win', s.scope_skus is not null and not o.file_sku = any(s.scope_skus), 'Whatnot listing', coalesce(o.placed_at, now()), 'sold from a Whatnot listing', o.id)
          returning * into pl;
        update shows set next_win = next_win + 1 where id = s.id; s.next_win := s.next_win + 1;
      end if;
    elsif o.sale_cents = 0 and coalesce(o.tracking, '') = '' then update show_orders set state = 'ignored', problem = 'no_item' where id = o.id; return;
    else update show_orders set state = 'needs_match', problem = 'no_sku' where id = o.id; return; end if;
  else
    if o.product_name ~* 'giveaway' then update show_orders set state = 'needs_match', problem = 'giveaway_line' where id = o.id; return; end if;
    if o.pull_no is null then
      if o.sale_cents = 0 and coalesce(o.tracking, '') = '' then update show_orders set state = 'ignored', problem = 'no_item' where id = o.id;
      else update show_orders set state = 'needs_match', problem = 'no_pull_number' where id = o.id; end if;
      return;
    end if;
    if o.part is null then
      select coalesce(max(part), 1) into maxpart from pulls where show_id = s.id and kind not in ('win','bundle') and part > 0 and status <> 'void';
      if maxpart > 1 then update show_orders set state = 'needs_match', problem = 'part_unknown' where id = o.id; return; end if;
    end if;
    select * into pl from pulls where show_id = s.id and kind not in ('win','bundle') and status in ('held','released') and part = coalesce(o.part, 1) and pull_no = o.pull_no;
    if pl.id is null then update show_orders set state = 'needs_match', problem = 'no_pull' where id = o.id; return; end if;
    if exists (select 1 from show_orders x where x.pull_id = pl.id and x.state = 'matched' and x.id <> o.id) then
      update show_orders set state = 'needs_match', problem = 'duplicate' where id = o.id; return; end if;
  end if;
  update show_orders set state = 'matched', pull_id = pl.id, match_how = 'auto',
    problem = null, ack = false where id = o.id;
end $$;

create or replace function tfd_order_resolve(p_order bigint, p_action text, p_pull bigint default null, p_sku text default null, p_reason text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles; o show_orders; s shows; pl pulls; sk text := trim(coalesce(p_sku, '')); np int; pp int; what text;
begin
  me := tfd_require('admin');
  select * into o from show_orders where id = p_order for update;
  if o.id is null then raise exception 'No such order'; end if;
  if o.bundle_no is not null and o.state = 'matched' then
    raise exception 'This order is Framedrop Bundle #%. To change it, remove the CSV, fix the bundle on the show, and import again', o.bundle_no; end if;
  select * into s from shows where id = o.show_id for update;
  if s.status <> 'matched' then raise exception 'Orders can only be fixed after the CSV import and before finalize'; end if;
  if p_action = 'pull' then
    if o.state not in ('needs_match','ignored') or o.status <> 'paid' then raise exception 'That order doesn''t need a match'; end if;
    select * into pl from pulls where id = p_pull and show_id = s.id for update;
    if pl.id is null or pl.status not in ('held','released') then raise exception 'Pick a pull from this show'; end if;
    if exists (select 1 from show_orders x where x.pull_id = pl.id and x.state = 'matched') then raise exception 'That pull already has an order'; end if;
    if pl.status = 'released' then
      if tfd_available(pl.sku) < 1 then raise exception 'SKU % has no available unit to hold again', pl.sku; end if;
      update pulls set status = 'held', released_import = null, note = null where id = pl.id;
    end if;
    update show_orders set state = 'matched', pull_id = pl.id, match_how = 'manual', resolved_by = me.name,
      problem = null, ack = false where id = o.id;
    what := 'matched to ' || case when pl.kind = 'win' then 'win #' else 'Part ' || pl.part || ' pull #' end || pl.pull_no || ' (SKU ' || pl.sku || ')';
  elsif p_action = 'sku' then
    if o.state not in ('needs_match','ignored') or o.status <> 'paid' then raise exception 'That order doesn''t need a match'; end if;
    if not exists (select 1 from products where sku = sk) then raise exception 'Unknown SKU %', sk; end if;
    if tfd_available(sk) < 1 then raise exception 'SKU % has no available unit', sk; end if;
    if s.type = 'listed' then
      insert into pulls (show_id, part, pull_no, sku, kind, outside_list, scanned_by, scanned_at, note, from_order)
        values (s.id, 0, s.next_win, sk, 'win', s.scope_skus is not null and not sk = any(s.scope_skus), me.name, coalesce(o.placed_at, now()), 'added from CSV order', o.id) returning * into pl;
      update shows set next_win = next_win + 1 where id = s.id;
    else
      -- the order names a Part and # that was never scanned: add it as exactly that pull (e.g. Part 1 #31); otherwise an extra pull under Part 0
      if o.part is not null and o.pull_no is not null and not exists (select 1 from pulls where show_id = s.id and part = o.part and pull_no = o.pull_no and status <> 'void' and kind <> 'win') then
        pp := o.part; np := o.pull_no;
      else
        pp := 0; select coalesce(max(pull_no), 0) + 1 into np from pulls where show_id = s.id and part = 0 and kind <> 'win';
      end if;
      insert into pulls (show_id, part, pull_no, sku, kind, outside_list, scanned_by, scanned_at, note, from_order)
        values (s.id, pp, np, sk, case when o.sale_cents = 0 and s.platform = 'whatnot' then 'giveaway' else 'normal' end,
                s.scope_skus is not null and not sk = any(s.scope_skus), me.name, coalesce(o.placed_at, now()), 'added from CSV order', o.id) returning * into pl;
    end if;
    update show_orders set state = 'matched', pull_id = pl.id, match_how = 'manual', resolved_by = me.name, problem = null, ack = false where id = o.id;
    what := 'matched to SKU ' || sk || ' (added as ' || case when s.type = 'listed' then 'win #' || pl.pull_no else 'Part ' || pl.part || ' #' || pl.pull_no end || ')';
  elsif p_action = 'ignore' then
    if o.state = 'matched' then raise exception 'Unmatch it first'; end if;
    if trim(coalesce(p_reason, '')) = '' then raise exception 'A reason is required'; end if;
    update show_orders set state = 'ignored', problem = 'ignored_manual', note = trim(p_reason), resolved_by = me.name where id = o.id;
    what := 'marked not part of this show';
  elsif p_action = 'include' then
    if o.state <> 'ignored' then raise exception 'Only an ignored row can be included'; end if;
    update show_orders set state = 'pending', problem = null, note = null where id = o.id;
    perform tfd_match_one(o.id, true);
    what := 'included';
  elsif p_action = 'unmatch' then
    if o.state <> 'matched' then raise exception 'That order isn''t matched'; end if;
    select * into pl from pulls where id = o.pull_id for update;
    update show_orders set state = 'needs_match', problem = 'unmatched', pull_id = null, match_how = null, resolved_by = me.name, ack = false where id = o.id;
    if pl.from_order = o.id then update pulls set status = 'void', note = 'unmatched from CSV order' where id = pl.id;
    else update pulls set status = 'released', released_import = o.import_id, note = 'no order in the CSV' where id = pl.id; end if;
    what := 'unmatched';
  elsif p_action = 'ack' then
    if o.problem <> 'before_scan' then raise exception 'Nothing to OK on that order'; end if;
    update show_orders set ack = true, resolved_by = me.name where id = o.id;
    what := 'early order time OK''d';
  else raise exception 'Unknown action'; end if;
  perform tfd_log(me.name, 'Shows', 'order_fix', 'Order ' || coalesce(o.order_id, 'row ' || o.line_no) || ' ' || what || ' (' || tfd_show_label(s) || ')',
    jsonb_build_object('show', s.id, 'order', o.id), p_reason);
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- Whatnot export: only Whatnot's share of each SKU
drop function if exists tfd_whatnot_export(bigint);
-- p_all: a show on "All inventory" can list every available unit; otherwise only Whatnot's share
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
      join products p on p.sku = x.sku where x.qty > 0;
  return jsonb_build_object('settings', w, 'rows', rows_, 'list', case when p_list_id is null then 'Full inventory' else l.name end);
end $$;

-- show export: lists the Whatnot share, or everything available on an "All inventory" show
create or replace function tfd_show_export(p_show bigint, p_confirm boolean default false) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles; s shows; ex jsonb; warn jsonb := '[]'; r jsonb; other int; held int; oh int; q int;
begin
  me := tfd_require('admin');
  select * into s from shows where id = p_show for update;
  if s.type <> 'listed' then raise exception 'Only listed shows export a listing'; end if;
  if s.status not in ('setup','live') then raise exception 'The listing can only be exported before or during the show'; end if;
  ex := tfd_whatnot_export(s.list_id, s.stock_mode = 'all');
  for r in select * from jsonb_array_elements(ex->'rows') loop
    q := (r->>'qty')::int; oh := tfd_on_hand(r->>'sku'); held := tfd_held(r->>'sku');
    select coalesce(sum((o.export_qty->>(r->>'sku'))::int), 0) into other from shows o
      where o.id <> p_show and o.type = 'listed' and o.status in ('setup','live','ended','matched') and o.export_qty ? (r->>'sku');
    if q + other + held > oh then
      warn := warn || jsonb_build_object('sku', r->>'sku', 'name', coalesce(r->>'name', concat_ws(' ', r->>'brand', r->>'model')), 'exporting', q, 'other_shows', other, 'held', held, 'on_hand', oh);
    end if;
  end loop;
  if jsonb_array_length(warn) > 0 and not p_confirm then
    return jsonb_build_object('needs_confirm', true, 'warnings', warn);
  end if;
  update shows set export_qty = (select coalesce(jsonb_object_agg(x->>'sku', (x->>'qty')::int), '{}') from jsonb_array_elements(ex->'rows') x) where id = p_show;
  perform tfd_log(me.name, 'Shows', 'show_export', 'Listing exported for ' || tfd_show_label(s) || ': ' || jsonb_array_length(ex->'rows') || ' SKUs' ||
    case when jsonb_array_length(warn) > 0 then ', ' || jsonb_array_length(warn) || ' oversell warning(s) accepted ("Yes, I understand")' else '' end,
    jsonb_build_object('show', p_show, 'warnings', warn));
  return ex || jsonb_build_object('warnings', warn, 'list', tfd_show_label(s) || ' (' || s.list_name || ')');
end $$;

revoke execute on function tfd_whatnot_export(bigint, boolean) from public, anon;
grant execute on function tfd_whatnot_export(bigint, boolean) to authenticated;
revoke execute on function tfd_match_bundle(bigint), tfd_bundle_autoclose() from public, anon, authenticated;
revoke execute on function tfd_bundle_start(bigint), tfd_bundle_scan(bigint, text), tfd_bundle_close(bigint) from public, anon;
grant execute on function tfd_bundle_start(bigint), tfd_bundle_scan(bigint, text), tfd_bundle_close(bigint) to authenticated;

-- show payload: bundle numbers on pulls + bundle counts for the live screen
create or replace function tfd_show(p_id bigint) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_live_require(); s shows := tfd_show_get(p_id);
begin
  if s.deleted_at is not null then raise exception 'This show was deleted. Restore it from Shows → Deleted'; end if;
  return to_jsonb(s) - 'caps' - 'scope_skus' || jsonb_build_object(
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

-- review rows carry the bundle number
create or replace function tfd_show_review(p_show bigint) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles; s shows; f jsonb; cbp int; fp int; nb int := coalesce((tfd_get_setting('pricing')->>'near_floor_bp')::int, 500); imp show_imports; orders jsonb; pay jsonb; tot jsonb; fin boolean;
begin
  me := tfd_require('admin');
  s := tfd_show_get(p_show);
  f := tfd_show_fees(s); cbp := tfd_show_comm_bp(s); fp := (tfd_get_setting('pricing')->>'floor_profit_bp')::int; fin := s.status = 'finalized';
  select * into imp from show_imports where show_id = p_show and removed_at is null order by id desc limit 1;
  if imp.id is null then return jsonb_build_object('import', null); end if;
  with o as (
    select o.*, coalesce(o.floor_cents, pl.floor_cents) flr, pl.sku, pl.kind, pl.part pl_part, pl.pull_no pl_no, pl.scanned_at, pl.from_order = o.id added,
      coalesce(pr.name, concat_ws(' ', pr.brand, pr.model)) product,
      case when fin then o.fee_cents else tfd_order_fee(o, f, s.platform) end fee
    from show_orders o left join pulls pl on pl.id = o.pull_id left join products pr on pr.sku = pl.sku where o.import_id = imp.id),
  est as (   -- estimated FIFO cost before finalize: the next units in line, per SKU, in pull order
    select o.id, case when fin then o.cost_cents
      else (tfd_fifo_costs(o.sku, (count(*) over (partition by o.sku))::int))[row_number() over (partition by o.sku order by o.pl_part, o.pl_no, o.id)] end cost
    from o where o.state = 'matched'),
  b as (   -- bundle totals: one sale vs the frames' combined floor
    select bundle_no, sum(sale_cents) bsale, sum(flr) bflr, bool_and(flr is not null) allf from o where state = 'matched' and match_how = 'bundle' group by bundle_no),
  m as (
    select o.*, e.cost, case when fin then o.commission_cents when o.fee is null then null else round(cbp * (o.sale_cents - o.fee) / 10000.0)::int end comm
    from o left join est e on e.id = o.id),
  m2 as (
    select m.*, coalesce(b.bsale, m.sale_cents) csale, case when b.bundle_no is null then m.flr when b.allf then b.bflr end cflr, b.bundle_no is not null is_b
    from m left join b on b.bundle_no = m.bundle_no and m.match_how = 'bundle')
  select coalesce(jsonb_agg(jsonb_build_object('id', m.id, 'line', m.line_no, 'order_id', m.order_id, 'status', m.status, 'state', m.state, 'problem', m.problem, 'ack', m.ack,
      'note', m.note, 'product_name', m.product_name, 'part', m.part, 'pull_no', m.pull_no, 'file_sku', m.file_sku, 'placed_at', m.placed_at, 'buyer', m.buyer,
      'tracking', m.tracking, 'package_key', m.package_key, 'sale_cents', m.sale_cents, 'ship_cents', m.ship_cents, 'coupon_cents', m.coupon_cents,
      'pull_id', m.pull_id, 'sku', m.sku, 'kind', m.kind, 'pull_part', m.pl_part, 'pull_no_matched', m.pl_no, 'bundle_no', m.bundle_no, 'bundle_part', m.bundle_part, 'scanned_at', m.scanned_at, 'added', m.added, 'how', m.match_how, 'product', m.product,
      'fee_cents', case when m.state = 'matched' then m.fee end, 'commission_cents', case when m.state = 'matched' then m.comm end, 'cost_cents', m.cost,
      'profit_cents', case when m.state = 'matched' and m.fee is not null and m.cost is not null then m.sale_cents - m.fee - m.comm - m.cost end,
      'floor_cents', m.flr,
      'below_floor', m.state = 'matched' and m.kind <> 'giveaway' and m.cflr is not null and m.csale < m.cflr,
      'near_floor', m.state = 'matched' and m.kind <> 'giveaway' and m.cflr is not null and m.csale >= m.cflr and m.csale < round(m.cflr * (10000 + nb) / 10000.0),
      'bundle_sale_cents', case when m.is_b then m.csale end, 'bundle_floor_cents', case when m.is_b then m.cflr end)
    order by m.line_no), '[]') into orders from m2 m;
  tot := (select jsonb_build_object(
      'sales_cents', coalesce(sum((x->>'sale_cents')::int) filter (where x->>'state' = 'matched'), 0),
      'ship_cents', coalesce(sum((x->>'ship_cents')::int) filter (where x->>'state' = 'matched'), 0),
      'fees_cents', sum((x->>'fee_cents')::int) filter (where x->>'state' = 'matched'),
      'commission_cents', sum((x->>'commission_cents')::int) filter (where x->>'state' = 'matched'),
      'cost_cents', coalesce(sum((x->>'cost_cents')::int) filter (where x->>'state' = 'matched' and x->>'kind' <> 'giveaway'), 0),
      'giveaway_cost_cents', coalesce(sum((x->>'cost_cents')::int) filter (where x->>'state' = 'matched' and x->>'kind' = 'giveaway'), 0),
      'profit_cents', sum((x->>'profit_cents')::int) filter (where x->>'state' = 'matched'),
      'units', count(*) filter (where x->>'state' = 'matched'),
      'below_floor', count(*) filter (where (x->>'below_floor')::boolean and coalesce((x->>'bundle_part')::int, 1) = 1),
      'near_floor', count(*) filter (where (x->>'near_floor')::boolean and coalesce((x->>'bundle_part')::int, 1) = 1),
      'needs_match', count(*) filter (where x->>'state' = 'needs_match'),
      'unacked', count(*) filter (where x->>'state' = 'matched' and x->>'problem' = 'before_scan' and not (x->>'ack')::boolean),
      'ignored', count(*) filter (where x->>'state' = 'ignored'), 'failed', count(*) filter (where x->>'state' = 'failed'),
      'rows', count(*)) from jsonb_array_elements(orders) x);
  pay := (select coalesce(jsonb_agg(jsonb_build_object('profile_id', sp.profile_id, 'name', pr.name, 'role', sp.role, 'hourly_cents', sp.hourly_cents, 'commission_bp', sp.commission_bp,
      'hours', h.hrs, 'hourly_pay_cents', round(h.hrs * sp.hourly_cents)::int,
      'commission_cents', case when sp.role = 'streamer' then coalesce((select sum(round(sp.commission_bp * ((x->>'sale_cents')::int - (x->>'fee_cents')::int) / 10000.0))::int
          from jsonb_array_elements(orders) x where x->>'state' = 'matched' and x->>'fee_cents' is not null), 0) else 0 end)
      order by sp.role desc, pr.name), '[]')
    from show_people sp join profiles pr on pr.id = sp.profile_id
    cross join lateral (select round(coalesce(sum(extract(epoch from end_at - start_at)), 0) / 3600.0, 2) hrs from show_shifts where show_id = p_show and profile_id = sp.profile_id) h
    where sp.show_id = p_show);
  return jsonb_build_object('status', s.status, 'fees', f, 'commission_bp', cbp,
    'import', jsonb_build_object('id', imp.id, 'file_name', imp.file_name, 'file_path', imp.file_path, 'tz', imp.tz, 'rows', imp.row_count, 'by', imp.uploaded_by, 'at', imp.uploaded_at),
    'orders', orders, 'totals', tot, 'pay', pay,
    'released', (select coalesce(jsonb_agg(jsonb_build_object('id', pl.id, 'part', pl.part, 'pull_no', pl.pull_no, 'kind', pl.kind, 'sku', pl.sku,
        'product', coalesce(pr.name, concat_ws(' ', pr.brand, pr.model))) order by pl.part, pl.pull_no), '[]')
      from pulls pl join products pr on pr.sku = pl.sku where pl.show_id = p_show and pl.status = 'released' and pl.released_import = imp.id),
    'open_pulls', (select coalesce(jsonb_agg(jsonb_build_object('id', pl.id, 'part', pl.part, 'pull_no', pl.pull_no, 'kind', pl.kind, 'sku', pl.sku, 'status', pl.status,
        'product', coalesce(pr.name, concat_ws(' ', pr.brand, pr.model))) order by pl.kind = 'win', pl.part, pl.pull_no), '[]')
      from pulls pl join products pr on pr.sku = pl.sku where pl.show_id = p_show and pl.status in ('held','released')
        and not exists (select 1 from show_orders x where x.pull_id = pl.id and x.state = 'matched')),
    'hours_entered', exists (select 1 from show_shifts where show_id = p_show),
    'show_start_at', s.show_start_at, 'show_end_at', s.show_end_at, 'ad_spend_cents', s.ad_spend_cents, 'near_floor_bp', nb,
    'show_hours', case when s.show_end_at is not null then round(extract(epoch from s.show_end_at - s.show_start_at) / 3600.0, 2) end,
    'blockers', to_jsonb(array_remove(array[
      case when (tot->>'needs_match')::int > 0 then (tot->>'needs_match') || ' order(s) need a match' end,
      case when (tot->>'unacked')::int > 0 then (tot->>'unacked') || ' order(s) placed before their scan need an OK' end,
      case when jsonb_typeof(f->'pct_sale_bp') is distinct from 'number' then 'This show''s platform fee isn''t set (Edit setup)' end,
      case when s.show_start_at is null then 'Enter the show''s start and end time (Step 2)' end], null)),
    'finalized_at', s.finalized_at, 'finalized_by', s.finalized_by);
end $$;
