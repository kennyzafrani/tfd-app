-- 0029: units never land in Unassigned by default (Kenny, Dec 12 2026).
--  * "Extra units go to" (Whatnot / TikTok / Unassigned): a setting (Settings → Inventory), a per-lot choice made when the lot
--    is confirmed, and a choice in the Update dialog (defaults to the setting). Extra units = what's left after the %s are
--    rounded down (and after the Unassigned %, when Whatnot + TikTok < 100). Going forward only: stock already placed changes
--    only by Update or a move.
--  * Platforms tab: each SKU row knows its suppliers and lots (with units left from each lot), and a bulk move sends selected
--    SKUs' units to a channel: all, N per SKU, % per SKU, or that lot's units.

insert into setting_defaults (key, label, value) values ('stock_extra', 'Extra units go to', '{"extra_to":"whatnot"}')
  on conflict (key) do nothing;
insert into settings_history (key, value, effective_from, set_by, reason)
  select 'stock_extra', '{"extra_to":"whatnot"}', '2000-01-01', 'system', 'default'
  where not exists (select 1 from settings_history where key = 'stock_extra');

alter table receipts add column if not exists extra_to text check (extra_to in ('whatnot','tiktok','unassigned'));

create or replace function tfd_extra_default() returns text language sql stable security definer set search_path = public as
  $$ select coalesce(tfd_get_setting('stock_extra')->>'extra_to', 'whatnot') $$;

create or replace function tfd_plat_name(p text) returns text language sql immutable as
  $$ select case p when 'whatnot' then 'Whatnot' when 'tiktok' then 'TikTok' when 'unassigned' then 'Unassigned' else p end $$;

-- split q units by the %s; the extra (rounding) units go to p_extra. Returns {whatnot, tiktok} (the rest is Unassigned).
create or replace function tfd_split_calc(q int, wp int, tp int, p_extra text) returns jsonb language plpgsql immutable as $$
declare w int := floor(q * wp / 100.0)::int; t int := floor(q * tp / 100.0)::int; u int := floor(q * greatest(100 - wp - tp, 0) / 100.0)::int; x int;
begin
  x := greatest(q - w - t - u, 0);
  if p_extra = 'whatnot' then w := w + x; elsif p_extra = 'tiktok' then t := t + x; end if;
  return jsonb_build_object('whatnot', w, 'tiktok', t);
end $$;

-- the default (Settings → Inventory)
create or replace function tfd_extra_set(p_to text, p_reason text default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); prev text := tfd_extra_default();
begin
  if p_to is null or p_to not in ('whatnot','tiktok','unassigned') then raise exception 'Pick Whatnot, TikTok or Unassigned'; end if;
  if p_to = prev then return jsonb_build_object('ok', true, 'unchanged', true); end if;
  insert into settings_history (key, value, effective_from, set_by, reason) values ('stock_extra', jsonb_build_object('extra_to', p_to), now(), me.name, nullif(trim(p_reason), ''));
  perform tfd_log(me.name, 'Settings', 'setting_change', 'Extra units go to: ' || tfd_plat_name(prev) || ' → ' || tfd_plat_name(p_to) || ' (new lots from now on)',
    jsonb_build_object('key', 'stock_extra', 'previous', prev, 'next', p_to), p_reason);
  return jsonb_build_object('ok', true);
end $$;

-- this lot's choice (draft only; null = the default)
create or replace function tfd_lot_extra_set(p_id bigint, p_to text) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); r receipts;
begin
  select * into r from receipts where id = p_id for update;
  if r.id is null then raise exception 'No such lot'; end if;
  if r.status <> 'draft' then raise exception 'This lot was already confirmed'; end if;
  if p_to is not null and p_to not in ('whatnot','tiktok','unassigned') then raise exception 'Pick Whatnot, TikTok or Unassigned'; end if;
  update receipts set extra_to = p_to where id = p_id;
  return jsonb_build_object('ok', true, 'extra_to', coalesce(p_to, tfd_extra_default()));
end $$;

-- a confirmed lot row splits by the saved %s; its extra units go where the lot (or the default) says
create or replace function tfd_alloc_on_move() returns trigger language plpgsql security definer set search_path = public as $$
declare sp jsonb := tfd_split_pct(); p text; n int; back int; c jsonb;
begin
  if new.kind = 'receipt' and new.qty > 0 then
    c := tfd_split_calc(new.qty, coalesce((sp->>'whatnot_pct')::int, 0), coalesce((sp->>'tiktok_pct')::int, 0),
      coalesce((select extra_to from receipts where id = new.receipt_id), tfd_extra_default()));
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
  elsif new.kind in ('adjust_out') or (new.kind = 'adjust_undo' and new.qty < 0) then
    perform tfd_alloc_fit(new.sku, new.actor);
  end if;
  return null;
end $$;

-- Update: like 0027, plus where the extra units go (default = the setting; this run only)
drop function if exists tfd_split_update(int, int, text, boolean);
create or replace function tfd_split_update(p_whatnot_pct int, p_tiktok_pct int, p_reason text default null, p_confirm boolean default false, p_extra_to text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); p record; free int; tw int; tt int; c jsonb; n int := 0; odd int := 0; prev jsonb := tfd_split_pct();
  risk jsonb := '[]'; targets jsonb := '[]'; live boolean := tfd_platform_live('whatnot') or tfd_platform_live('tiktok'); ex text := coalesce(p_extra_to, tfd_extra_default());
begin
  if p_whatnot_pct is null or p_tiktok_pct is null or p_whatnot_pct < 0 or p_tiktok_pct < 0 then raise exception 'Enter a %% for each platform (0 to 100)'; end if;
  if p_whatnot_pct + p_tiktok_pct > 100 then raise exception 'Whatnot + TikTok can''t be more than 100%% (now %%%)', p_whatnot_pct + p_tiktok_pct; end if;
  if ex not in ('whatnot','tiktok','unassigned') then raise exception 'Pick where extra units go: Whatnot, TikTok or Unassigned'; end if;
  for p in select sku from products where tfd_on_hand(sku) > 0 or exists (select 1 from stock_alloc a where a.sku = products.sku) loop
    free := greatest(tfd_on_hand(p.sku) - tfd_held_on(p.sku, 'whatnot') - tfd_held_on(p.sku, 'tiktok'), 0);
    c := tfd_split_calc(free, p_whatnot_pct, p_tiktok_pct, ex);
    tw := tfd_held_on(p.sku, 'whatnot') + (c->>'whatnot')::int;
    tt := tfd_held_on(p.sku, 'tiktok') + (c->>'tiktok')::int;
    targets := targets || jsonb_build_array(jsonb_build_object('sku', p.sku, 'tw', tw, 'tt', tt));
    if tfd_split_risk(p.sku, 'whatnot', tw) is not null then risk := risk || jsonb_build_array(tfd_split_risk(p.sku, 'whatnot', tw)); end if;
    if tfd_split_risk(p.sku, 'tiktok', tt) is not null then risk := risk || jsonb_build_array(tfd_split_risk(p.sku, 'tiktok', tt)); end if;
  end loop;
  if jsonb_array_length(risk) > 0 and not coalesce(p_confirm, false) then
    return jsonb_build_object('needs_confirm', true, 'warnings', risk);
  end if;
  if prev->>'whatnot_pct' is distinct from p_whatnot_pct::text or prev->>'tiktok_pct' is distinct from p_tiktok_pct::text then
    insert into settings_history (key, value, effective_from, set_by, reason) values ('stock_split', jsonb_build_object('whatnot_pct', p_whatnot_pct, 'tiktok_pct', p_tiktok_pct), now(), me.name, nullif(trim(p_reason), ''));
  end if;
  for p in select x->>'sku' sku, (x->>'tw')::int tw, (x->>'tt')::int tt from jsonb_array_elements(targets) x loop
    if p.tw <> tfd_bucket(p.sku, 'whatnot') or p.tt <> tfd_bucket(p.sku, 'tiktok') then n := n + 1; end if;
    perform tfd_alloc_add(p.sku, 'whatnot', p.tw - tfd_bucket(p.sku, 'whatnot'), 'update', me.name, p_reason);
    perform tfd_alloc_add(p.sku, 'tiktok', p.tt - tfd_bucket(p.sku, 'tiktok'), 'update', me.name, p_reason);
    if tfd_on_hand(p.sku) - p.tw - p.tt > 0 then odd := odd + 1; end if;
  end loop;
  perform tfd_log(me.name, 'Inventory', 'split_update', 'Platform inventory updated to Whatnot ' || p_whatnot_pct || '% / TikTok ' || p_tiktok_pct || '%, extra units to ' || tfd_plat_name(ex)
    || ' (' || n || ' SKU(s) changed, ' || odd || ' with units in Unassigned)'
    || case when live then ' during a live show' else '' end || case when jsonb_array_length(risk) > 0 then ', ' || jsonb_array_length(risk) || ' live-listing warning(s) accepted' else '' end,
    jsonb_build_object('previous', prev, 'whatnot_pct', p_whatnot_pct, 'tiktok_pct', p_tiktok_pct, 'extra_to', ex, 'warnings', risk), p_reason);
  return jsonb_build_object('ok', true, 'changed', n, 'unassigned_skus', odd, 'live', live, 'extra_to', ex);
end $$;

-- units of a SKU still on hand from one lot (FIFO: older lots sell first)
create or replace function tfd_lot_left(p_sku text, p_receipt bigint) returns int language sql stable security definer set search_path = public as $$
  select coalesce(sum(c.qty_remaining), 0)::int from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id where c.sku = p_sku and rl.receipt_id = p_receipt $$;

-- bulk move: selected SKUs' units → one channel. p_mode: all | n (p_n per SKU) | pct (p_n % of on hand) | lot (until the destination has at
-- least that lot's units left; units of a SKU are identical, so ones already there count).
-- p_from: any (Unassigned first, then the other platform with more free) | whatnot | tiktok | unassigned. Held units never move.
create or replace function tfd_split_move(p_skus text[], p_to text, p_from text default 'any', p_mode text default 'all', p_n int default null,
  p_receipt bigint default null, p_reason text default null, p_confirm boolean default false) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); k text; oh int; w int; t int; fw int; ft int; fu int; want int; left_ int; take int; src text;
  nw int; nt int; plan jsonb := '[]'; risk jsonb := '[]'; short jsonb := '[]'; x record; skus int := 0; units int := 0;
begin
  if p_to not in ('whatnot','tiktok','unassigned') then raise exception 'Pick Whatnot, TikTok or Unassigned'; end if;
  if p_from not in ('any','whatnot','tiktok','unassigned') then raise exception 'Pick where the units come from'; end if;
  if p_from = p_to then raise exception 'From and To are the same'; end if;
  if p_mode not in ('all','n','pct','lot') then raise exception 'Pick how many units to move'; end if;
  if p_mode in ('n','pct') and (p_n is null or p_n <= 0) then raise exception 'Enter how many'; end if;
  if p_mode = 'pct' and p_n > 100 then raise exception 'A %% can''t be over 100'; end if;
  if p_mode = 'lot' and not exists (select 1 from receipts where id = p_receipt) then raise exception 'Pick a lot'; end if;
  if p_skus is null or cardinality(p_skus) = 0 then raise exception 'Pick at least one SKU'; end if;
  foreach k in array p_skus loop
    if not exists (select 1 from products where sku = k) then raise exception 'No such SKU: %', k; end if;
    oh := tfd_on_hand(k); w := tfd_bucket(k, 'whatnot'); t := tfd_bucket(k, 'tiktok');
    fw := greatest(w - tfd_held_on(k, 'whatnot'), 0); ft := greatest(t - tfd_held_on(k, 'tiktok'), 0); fu := greatest(oh - w - t, 0);
    want := case p_mode when 'n' then p_n when 'pct' then floor(oh * p_n / 100.0)::int when 'lot' then greatest(tfd_lot_left(k, p_receipt) - case p_to when 'whatnot' then w when 'tiktok' then t else greatest(oh - w - t, 0) end, 0)
      else (case when p_to <> 'unassigned' and p_from in ('any','unassigned') then fu else 0 end) + (case when p_to <> 'whatnot' and p_from in ('any','whatnot') then fw else 0 end)
         + (case when p_to <> 'tiktok' and p_from in ('any','tiktok') then ft else 0 end) end;
    left_ := want; nw := w; nt := t;
    for src in select s from unnest(case p_from when 'any' then array['unassigned'] || (case when fw >= ft then array['whatnot','tiktok'] else array['tiktok','whatnot'] end) else array[p_from] end) s loop
      exit when left_ <= 0;
      continue when src = p_to;
      take := least(left_, case src when 'unassigned' then fu when 'whatnot' then fw else ft end);
      if take <= 0 then continue; end if;
      if src = 'whatnot' then nw := nw - take; elsif src = 'tiktok' then nt := nt - take; end if;
      if p_to = 'whatnot' then nw := nw + take; elsif p_to = 'tiktok' then nt := nt + take; end if;
      left_ := left_ - take;
    end loop;
    if left_ > 0 then short := short || jsonb_build_array(jsonb_build_object('sku', k, 'wanted', want, 'moved', want - left_)); end if;
    if nw <> w or nt <> t then
      plan := plan || jsonb_build_array(jsonb_build_object('sku', k, 'w', w, 't', t, 'nw', nw, 'nt', nt, 'n', want - left_));
      if tfd_split_risk(k, 'whatnot', nw) is not null then risk := risk || jsonb_build_array(tfd_split_risk(k, 'whatnot', nw)); end if;
      if tfd_split_risk(k, 'tiktok', nt) is not null then risk := risk || jsonb_build_array(tfd_split_risk(k, 'tiktok', nt)); end if;
    end if;
  end loop;
  if jsonb_array_length(risk) > 0 and not coalesce(p_confirm, false) then return jsonb_build_object('needs_confirm', true, 'warnings', risk); end if;
  for x in select e->>'sku' sku, (e->>'w')::int w, (e->>'t')::int t, (e->>'nw')::int nw, (e->>'nt')::int nt, (e->>'n')::int n from jsonb_array_elements(plan) e loop
    perform tfd_alloc_add(x.sku, 'whatnot', x.nw - x.w, 'move', me.name, p_reason);
    perform tfd_alloc_add(x.sku, 'tiktok', x.nt - x.t, 'move', me.name, p_reason);
    skus := skus + 1; units := units + x.n;
  end loop;
  if skus > 0 then
    perform tfd_log(me.name, 'Inventory', 'split_move', units || ' unit(s) of ' || skus || ' SKU(s) moved to ' || tfd_plat_name(p_to)
      || case when p_from <> 'any' then ' from ' || tfd_plat_name(p_from) else '' end
      || case p_mode when 'n' then ' (' || p_n || ' per SKU)' when 'pct' then ' (' || p_n || '% per SKU)' when 'lot' then ' (lot ' || (select name from receipts where id = p_receipt) || ')' else '' end
      || case when tfd_platform_live('whatnot') or tfd_platform_live('tiktok') then ' during a live show' else '' end
      || case when jsonb_array_length(risk) > 0 then ', ' || jsonb_array_length(risk) || ' live-listing warning(s) accepted' else '' end,
      jsonb_build_object('to', p_to, 'from', p_from, 'mode', p_mode, 'n', p_n, 'receipt', p_receipt, 'moves', plan, 'short', short, 'warnings', risk), p_reason);
  end if;
  return jsonb_build_object('ok', true, 'skus', skus, 'units', units, 'short', short);
end $$;

-- Platforms page rows know their suppliers and lots; the page knows the extra-units default and every confirmed lot
create or replace function tfd_split_row(p_sku text) returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('sku', p.sku, 'name', p.name, 'brand', p.brand, 'model', p.model, 'color_name', p.color_name, 'upc', p.upc,
    'on_hand', tfd_on_hand(p.sku), 'whatnot', tfd_bucket(p.sku, 'whatnot'), 'tiktok', tfd_bucket(p.sku, 'tiktok'),
    'held_whatnot', tfd_held_on(p.sku, 'whatnot'), 'held_tiktok', tfd_held_on(p.sku, 'tiktok'),
    'unassigned', tfd_on_hand(p.sku) - tfd_bucket(p.sku, 'whatnot') - tfd_bucket(p.sku, 'tiktok'),
    'suppliers', (select coalesce(jsonb_agg(distinct r.supplier) filter (where r.supplier is not null), '[]') from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id join receipts r on r.id = rl.receipt_id where c.sku = p.sku),
    'lots', (select coalesce(jsonb_object_agg(x.rid::text, x.left_), '{}') from (select rl.receipt_id rid, sum(c.qty_remaining)::int left_ from cost_layers c join receipt_lines rl on rl.id = c.receipt_line_id where c.sku = p.sku group by rl.receipt_id) x))
  from products p where p.sku = p_sku $$;

create or replace function tfd_split_data() returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_require('admin');
begin
  return jsonb_build_object('pct', tfd_split_pct(), 'extra_to', tfd_extra_default(),
    'live', jsonb_build_object('whatnot', tfd_platform_live('whatnot'), 'tiktok', tfd_platform_live('tiktok')),
    'lots', coalesce((select jsonb_agg(jsonb_build_object('id', r.id, 'name', r.name, 'supplier', r.supplier, 'date', r.received_date) order by r.received_date desc, r.id desc)
      from receipts r where r.status = 'confirmed'), '[]'),
    'rows', coalesce((select jsonb_agg(tfd_split_row(p.sku) order by p.brand, p.name, p.sku) from products p
      where tfd_on_hand(p.sku) > 0 or exists (select 1 from stock_alloc a where a.sku = p.sku)), '[]'));
end $$;

revoke all on function tfd_alloc_on_move() from public, anon, authenticated;
revoke execute on function tfd_extra_default(), tfd_split_calc(int, int, int, text), tfd_lot_left(text, bigint), tfd_plat_name(text) from public, anon, authenticated;
revoke execute on function tfd_split_update(int, int, text, boolean, text), tfd_split_move(text[], text, text, text, int, bigint, text, boolean),
  tfd_extra_set(text, text), tfd_lot_extra_set(bigint, text), tfd_split_row(text), tfd_split_data() from public, anon;
grant execute on function tfd_split_update(int, int, text, boolean, text), tfd_split_move(text[], text, text, text, int, bigint, text, boolean),
  tfd_extra_set(text, text), tfd_lot_extra_set(bigint, text), tfd_split_data() to authenticated;
revoke execute on function tfd_split_row(text) from authenticated;
