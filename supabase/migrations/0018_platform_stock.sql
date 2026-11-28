-- 0018: platform inventories. Every SKU's units sit in Whatnot, TikTok or Unassigned. A show sells only from its platform's
-- inventory (or from all inventory, for single-platform days). Nothing moves while that platform is live; a sale only leaves
-- the platform's inventory when its show is finalized. New lots auto-split by the saved %s; odd units wait in Unassigned.
-- Unassigned is never stored: it is on hand − Whatnot − TikTok.

alter table shows add column if not exists stock_mode text not null default 'platform' check (stock_mode in ('platform','all'));

create table if not exists stock_alloc (
  id bigserial primary key,
  sku char(6) not null references products(sku),
  platform text not null check (platform in ('whatnot','tiktok')),
  qty int not null,
  kind text not null check (kind in ('lot','lot_undo','sale','sale_undo','move','assign','update','fit')),
  receipt_id bigint, show_id bigint, pull_id bigint,
  reason text, actor text not null, at timestamptz not null default now());
create index if not exists stock_alloc_sku on stock_alloc (sku, platform);
create index if not exists stock_alloc_pull on stock_alloc (pull_id) where pull_id is not null;
alter table stock_alloc enable row level security;
revoke all on stock_alloc from anon, authenticated;

insert into setting_defaults (key, label, value) values ('stock_split', 'Platform inventory split', '{"whatnot_pct":50,"tiktok_pct":50}')
  on conflict (key) do nothing;
insert into settings_history (key, value, effective_from, set_by, reason)
  select 'stock_split', '{"whatnot_pct":50,"tiktok_pct":50}', '2000-01-01', 'system', 'default'
  where not exists (select 1 from settings_history where key = 'stock_split');

create or replace function tfd_bucket(p_sku text, p_platform text) returns int language sql stable security definer set search_path = public as
  $$ select coalesce(sum(qty), 0)::int from stock_alloc where sku = p_sku and platform = p_platform $$;

-- units held right now by shows on one platform (pulls not yet finalized, plus buyer's-choice items on screen)
create or replace function tfd_held_on(p_sku text, p_platform text) returns int language sql stable security definer set search_path = public as $$
  select ((select count(*) from pulls pl join shows s on s.id = pl.show_id where pl.sku = p_sku and pl.status = 'held' and s.platform = p_platform)
        + (select count(*) from bc_items i join bc_groups g on g.id = i.group_id join shows s on s.id = g.show_id
           where i.sku = p_sku and i.status = 'shown' and g.status = 'open' and s.platform = p_platform))::int $$;

create or replace function tfd_platform_live(p_platform text) returns boolean language sql stable security definer set search_path = public as
  $$ select exists (select 1 from shows where platform = p_platform and status = 'live' and deleted_at is null) $$;

create or replace function tfd_split_pct() returns jsonb language sql stable security definer set search_path = public as $$ select tfd_get_setting('stock_split') $$;

-- what a show can still run of a SKU
create or replace function tfd_show_avail(p_sku text, s shows) returns int language sql stable security definer set search_path = public as $$
  select case when s.stock_mode = 'all' then tfd_available(p_sku)
              else least(tfd_available(p_sku), tfd_bucket(p_sku, s.platform) - tfd_held_on(p_sku, s.platform)) end $$;

create or replace function tfd_alloc_add(p_sku text, p_platform text, p_qty int, p_kind text, p_actor text, p_reason text default null,
  p_receipt bigint default null, p_show bigint default null, p_pull bigint default null) returns void language sql security definer set search_path = public as $$
  insert into stock_alloc (sku, platform, qty, kind, receipt_id, show_id, pull_id, reason, actor)
    select p_sku, p_platform, p_qty, p_kind, p_receipt, p_show, p_pull, p_reason, p_actor where p_qty <> 0 $$;

-- keep Whatnot + TikTok ≤ on hand after stock leaves outside a show (count correction, damage...): take from Unassigned first,
-- then from a platform that isn't live (the larger first), never below what its shows are holding
create or replace function tfd_alloc_fit(p_sku text, p_actor text) returns void language plpgsql security definer set search_path = public as $$
declare over int; p text; room int; take int;
begin
  over := tfd_bucket(p_sku, 'whatnot') + tfd_bucket(p_sku, 'tiktok') - tfd_on_hand(p_sku);
  if over <= 0 then return; end if;
  for p in select x from unnest(array['whatnot','tiktok']) x order by tfd_platform_live(x), tfd_bucket(p_sku, x) - tfd_held_on(p_sku, x) desc loop
    exit when over <= 0;
    room := greatest(tfd_bucket(p_sku, p) - tfd_held_on(p_sku, p), 0);
    take := least(room, over);
    perform tfd_alloc_add(p_sku, p, -take, 'fit', p_actor, 'stock removed');
    over := over - take;
  end loop;
end $$;

-- stock moves: a confirmed lot row auto-splits; an undone lot takes its split back; stock removed outside shows is fitted
create or replace function tfd_alloc_on_move() returns trigger language plpgsql security definer set search_path = public as $$
declare sp jsonb := tfd_split_pct(); p text; n int; back int;
begin
  if new.kind = 'receipt' and new.qty > 0 then
    foreach p in array array['whatnot','tiktok'] loop
      n := floor(new.qty * coalesce((sp->>(p || '_pct'))::int, 0) / 100.0)::int;
      if n > 0 and not tfd_platform_live(p) then      -- a live platform's share waits in Unassigned
        perform tfd_alloc_add(new.sku, p, n, 'lot', new.actor, null, new.receipt_id);
      end if;
    end loop;
  elsif new.kind = 'receipt_undo' then
    foreach p in array array['whatnot','tiktok'] loop
      select coalesce(sum(qty), 0) into n from stock_alloc where sku = new.sku and platform = p and receipt_id = new.receipt_id and kind in ('lot','lot_undo');
      back := least(n, greatest(tfd_bucket(new.sku, p) - tfd_held_on(new.sku, p), 0));
      perform tfd_alloc_add(new.sku, p, -back, 'lot_undo', new.actor, 'lot undone', new.receipt_id);
    end loop;
    perform tfd_alloc_fit(new.sku, new.actor);
  elsif new.kind in ('adjust_out') or (new.kind = 'adjust_undo' and new.qty < 0) then
    perform tfd_alloc_fit(new.sku, new.actor);
  end if;
  return null;
end $$;
drop trigger if exists stock_alloc_on_move on stock_moves;
create trigger stock_alloc_on_move after insert on stock_moves for each row execute function tfd_alloc_on_move();

-- a pull sold at finalize leaves its platform's inventory; unfinalize puts it back where it came from.
-- Taken from the show's own platform first; if that's empty (an all-inventory show), from Unassigned, then the other platform.
create or replace function tfd_alloc_on_pull() returns trigger language plpgsql security definer set search_path = public as $$
declare s shows; other text; r record;
begin
  if old.status = 'held' and new.status = 'sold' then
    select * into s from shows where id = new.show_id;
    other := case when s.platform = 'whatnot' then 'tiktok' else 'whatnot' end;
    if tfd_bucket(new.sku, s.platform) > 0 then
      perform tfd_alloc_add(new.sku, s.platform, -1, 'sale', coalesce(s.finalized_by, 'system'), null, null, s.id, new.id);
    elsif tfd_on_hand(new.sku) - tfd_bucket(new.sku, 'whatnot') - tfd_bucket(new.sku, 'tiktok') < 0 and tfd_bucket(new.sku, other) > 0 then
      perform tfd_alloc_add(new.sku, other, -1, 'sale', coalesce(s.finalized_by, 'system'), null, null, s.id, new.id);
    end if;
  elsif old.status = 'sold' and new.status = 'held' then
    for r in select platform, sum(qty)::int q from stock_alloc where pull_id = new.id group by platform having sum(qty) <> 0 loop
      perform tfd_alloc_add(new.sku, r.platform, -r.q, 'sale_undo', 'system', 'show unfinalized', null, new.show_id, new.id);
    end loop;
  end if;
  return null;
end $$;
drop trigger if exists stock_alloc_on_pull on pulls;
create trigger stock_alloc_on_pull after update of status on pulls for each row execute function tfd_alloc_on_pull();

-- ---------------------------------------------------------------- live screen + scanning use the platform's inventory
create or replace function tfd_scard(p_sku text, s shows) returns jsonb language sql stable security definer set search_path = public as
  $$ select tfd_card(p_sku, s.platform) || jsonb_build_object('floor_cents', tfd_show_floor(p_sku, s), 'available', tfd_show_avail(p_sku, s), 'available_all', tfd_available(p_sku)) $$;

create or replace function tfd_scan_check(s shows, p_sku text, p_confirm_outside boolean) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare used int; cap int;
begin
  if not exists (select 1 from products where sku = p_sku) then return jsonb_build_object('error', 'Unknown SKU ' || p_sku); end if;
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

-- pick the show's inventory: its platform's (default) or all. Only before anything is pulled.
create or replace function tfd_show_stock_mode(p_show bigint, p_mode text) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); s shows;
begin
  select * into s from shows where id = p_show for update;
  if s.id is null or s.deleted_at is not null then raise exception 'No such show'; end if;
  if p_mode not in ('platform','all') then raise exception 'Pick platform inventory or all inventory'; end if;
  if s.stock_mode = p_mode then return jsonb_build_object('ok', true, 'unchanged', true); end if;
  if exists (select 1 from pulls where show_id = p_show) then raise exception 'Items were already pulled in this show, so its inventory can''t change'; end if;
  update shows set stock_mode = p_mode where id = p_show;
  perform tfd_log(me.name, 'Shows', 'show_stock_mode', 'Show ' || tfd_show_label(s) || ' sells from ' || case when p_mode = 'all' then 'all inventory' else 'the ' || s.platform || ' inventory' end, jsonb_build_object('show', p_show));
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------- Platforms page
create or replace function tfd_split_row(p_sku text) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('sku', p.sku, 'name', p.name, 'brand', p.brand, 'model', p.model, 'color_name', p.color_name, 'upc', p.upc,
    'on_hand', tfd_on_hand(p.sku), 'whatnot', tfd_bucket(p.sku, 'whatnot'), 'tiktok', tfd_bucket(p.sku, 'tiktok'),
    'held_whatnot', tfd_held_on(p.sku, 'whatnot'), 'held_tiktok', tfd_held_on(p.sku, 'tiktok'),
    'unassigned', tfd_on_hand(p.sku) - tfd_bucket(p.sku, 'whatnot') - tfd_bucket(p.sku, 'tiktok'))
  from products p where p.sku = p_sku $$;

create or replace function tfd_split_data() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_require('admin');
begin
  return jsonb_build_object('pct', tfd_split_pct(), 'live', jsonb_build_object('whatnot', tfd_platform_live('whatnot'), 'tiktok', tfd_platform_live('tiktok')),
    'rows', coalesce((select jsonb_agg(tfd_split_row(p.sku) order by p.brand, p.name, p.sku) from products p
      where tfd_on_hand(p.sku) > 0 or exists (select 1 from stock_alloc a where a.sku = p.sku)), '[]'));
end $$;

-- save the %s and refresh every SKU to them (Update). Nothing may be live; units held by unfinalized shows stay with their platform.
create or replace function tfd_split_update(p_whatnot_pct int, p_tiktok_pct int, p_reason text default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); p record; free int; tw int; tt int; n int := 0; odd int := 0; prev jsonb := tfd_split_pct();
begin
  if p_whatnot_pct is null or p_tiktok_pct is null or p_whatnot_pct < 0 or p_tiktok_pct < 0 then raise exception 'Enter a %% for each platform (0 to 100)'; end if;
  if p_whatnot_pct + p_tiktok_pct > 100 then raise exception 'Whatnot + TikTok can''t be more than 100%% (now %%%)', p_whatnot_pct + p_tiktok_pct; end if;
  if tfd_platform_live('whatnot') or tfd_platform_live('tiktok') then raise exception 'A show is live. Update the split after it ends'; end if;
  if prev->>'whatnot_pct' is distinct from p_whatnot_pct::text or prev->>'tiktok_pct' is distinct from p_tiktok_pct::text then
    insert into settings_history (key, value, effective_from, set_by, reason) values ('stock_split', jsonb_build_object('whatnot_pct', p_whatnot_pct, 'tiktok_pct', p_tiktok_pct), now(), me.name, nullif(trim(p_reason), ''));
  end if;
  for p in select sku from products where tfd_on_hand(sku) > 0 or exists (select 1 from stock_alloc a where a.sku = products.sku) loop
    free := greatest(tfd_on_hand(p.sku) - tfd_held_on(p.sku, 'whatnot') - tfd_held_on(p.sku, 'tiktok'), 0);
    tw := tfd_held_on(p.sku, 'whatnot') + floor(free * p_whatnot_pct / 100.0)::int;
    tt := tfd_held_on(p.sku, 'tiktok') + floor(free * p_tiktok_pct / 100.0)::int;
    if tw <> tfd_bucket(p.sku, 'whatnot') or tt <> tfd_bucket(p.sku, 'tiktok') then n := n + 1; end if;
    perform tfd_alloc_add(p.sku, 'whatnot', tw - tfd_bucket(p.sku, 'whatnot'), 'update', me.name, p_reason);
    perform tfd_alloc_add(p.sku, 'tiktok', tt - tfd_bucket(p.sku, 'tiktok'), 'update', me.name, p_reason);
    if tfd_on_hand(p.sku) - tw - tt > 0 then odd := odd + 1; end if;
  end loop;
  perform tfd_log(me.name, 'Inventory', 'split_update', 'Platform inventory updated to Whatnot ' || p_whatnot_pct || '% / TikTok ' || p_tiktok_pct || '% (' || n || ' SKU(s) changed, ' || odd || ' with units left in Unassigned)',
    jsonb_build_object('previous', prev, 'whatnot_pct', p_whatnot_pct, 'tiktok_pct', p_tiktok_pct), p_reason);
  return jsonb_build_object('ok', true, 'changed', n, 'unassigned_skus', odd);
end $$;

-- set one SKU's Whatnot and TikTok counts (the rest is Unassigned)
create or replace function tfd_split_set(p_sku text, p_whatnot int, p_tiktok int, p_reason text default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); w int := tfd_bucket(p_sku, 'whatnot'); t int := tfd_bucket(p_sku, 'tiktok'); oh int := tfd_on_hand(p_sku);
begin
  if not exists (select 1 from products where sku = p_sku) then raise exception 'No such SKU: %', p_sku; end if;
  if p_whatnot is null or p_tiktok is null or p_whatnot < 0 or p_tiktok < 0 then raise exception 'Counts can''t be negative'; end if;
  if p_whatnot <> w and tfd_platform_live('whatnot') then raise exception 'Whatnot is live. Change its inventory after the show ends'; end if;
  if p_tiktok <> t and tfd_platform_live('tiktok') then raise exception 'TikTok is live. Change its inventory after the show ends'; end if;
  if p_whatnot < tfd_held_on(p_sku, 'whatnot') then raise exception 'Whatnot shows are holding % of SKU % until they''re finalized', tfd_held_on(p_sku, 'whatnot'), p_sku; end if;
  if p_tiktok < tfd_held_on(p_sku, 'tiktok') then raise exception 'TikTok shows are holding % of SKU % until they''re finalized', tfd_held_on(p_sku, 'tiktok'), p_sku; end if;
  if p_whatnot + p_tiktok > oh then raise exception 'SKU % has only % on hand', p_sku, oh; end if;
  perform tfd_alloc_add(p_sku, 'whatnot', p_whatnot - w, 'move', me.name, p_reason);
  perform tfd_alloc_add(p_sku, 'tiktok', p_tiktok - t, 'move', me.name, p_reason);
  perform tfd_log(me.name, 'Inventory', 'split_set', 'SKU ' || p_sku || ' platform inventory: Whatnot ' || w || ' → ' || p_whatnot || ', TikTok ' || t || ' → ' || p_tiktok
    || ', Unassigned ' || (oh - p_whatnot - p_tiktok), jsonb_build_object('sku', p_sku), p_reason);
  return tfd_split_row(p_sku);
end $$;

-- mass assign: every Unassigned unit of these SKUs goes to one platform
create or replace function tfd_split_assign(p_skus text[], p_platform text) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); k text; u int; n int := 0; units int := 0;
begin
  if p_platform not in ('whatnot','tiktok') then raise exception 'Pick Whatnot or TikTok'; end if;
  if tfd_platform_live(p_platform) then raise exception '% is live. Assign after the show ends', case when p_platform = 'whatnot' then 'Whatnot' else 'TikTok' end; end if;
  if p_skus is null or cardinality(p_skus) = 0 then raise exception 'Pick at least one SKU'; end if;
  foreach k in array p_skus loop
    u := tfd_on_hand(k) - tfd_bucket(k, 'whatnot') - tfd_bucket(k, 'tiktok');
    if u > 0 then perform tfd_alloc_add(k, p_platform, u, 'assign', me.name); n := n + 1; units := units + u; end if;
  end loop;
  perform tfd_log(me.name, 'Inventory', 'split_assign', units || ' unassigned unit(s) of ' || n || ' SKU(s) assigned to ' || case when p_platform = 'whatnot' then 'Whatnot' else 'TikTok' end,
    jsonb_build_object('platform', p_platform, 'skus', to_jsonb(p_skus)));
  return jsonb_build_object('ok', true, 'skus', n, 'units', units);
end $$;

revoke execute on function tfd_bucket(text, text), tfd_held_on(text, text), tfd_platform_live(text), tfd_split_pct(), tfd_show_avail(text, shows),
  tfd_alloc_add(text, text, int, text, text, text, bigint, bigint, bigint), tfd_alloc_fit(text, text), tfd_split_row(text), tfd_alloc_on_move(), tfd_alloc_on_pull() from public, anon, authenticated;
grant execute on function tfd_show_stock_mode(bigint, text), tfd_split_data(), tfd_split_update(int, int, text), tfd_split_set(text, int, int, text),
  tfd_split_assign(text[], text) to authenticated;
