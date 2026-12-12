-- 0027: platform inventory can change while a show is live (Kenny, Dec 12 2026: "unlock adds + moves, with guards").
--  * A lot confirmed mid-show splits straight away, a live platform's share included (no longer parked in Unassigned).
--  * Unassigned → a live platform, per-SKU counts and Update all work while live.
--  * Guards: units held by a show that isn't finalized never move (as before). Lowering a live platform below what a live
--    Whatnot listings show exported for that SKU needs a confirm (p_confirm), because Whatnot only reports those sales in the
--    CSV after the show: lower the quantity on Whatnot first, then confirm.

-- what a live listings show on this platform listed of a SKU (its last export)
create or replace function tfd_live_listed(p_sku text, p_platform text) returns int language sql stable security definer set search_path = public as $$
  select coalesce(max((export_qty->>p_sku)::int), 0)::int from shows
  where platform = p_platform and type = 'listed' and status = 'live' and deleted_at is null and export_qty ? p_sku $$;

-- a lowering that needs a confirm: live platform, going down, and below what its live listing shows
create or replace function tfd_split_risk(p_sku text, p_platform text, p_new int) returns jsonb language sql stable security definer set search_path = public as $$
  select case when tfd_platform_live(p_platform) and p_new < tfd_bucket(p_sku, p_platform) and p_new < tfd_live_listed(p_sku, p_platform)
    then jsonb_build_object('sku', p_sku, 'name', (select name from products where sku = p_sku), 'platform', p_platform,
      'from', tfd_bucket(p_sku, p_platform), 'to', p_new, 'listed', tfd_live_listed(p_sku, p_platform)) end $$;

-- a confirmed lot splits by the saved %s even while a platform is live
create or replace function tfd_alloc_on_move() returns trigger language plpgsql security definer set search_path = public as $$
declare sp jsonb := tfd_split_pct(); p text; n int; back int;
begin
  if new.kind = 'receipt' and new.qty > 0 then
    foreach p in array array['whatnot','tiktok'] loop
      n := floor(new.qty * coalesce((sp->>(p || '_pct'))::int, 0) / 100.0)::int;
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

-- Update: allowed while live. Held units stay with their platform. Returns needs_confirm (and changes nothing) when it would
-- lower a live platform below its live listing, unless p_confirm.
drop function if exists tfd_split_update(int, int, text);
create or replace function tfd_split_update(p_whatnot_pct int, p_tiktok_pct int, p_reason text default null, p_confirm boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); p record; free int; tw int; tt int; n int := 0; odd int := 0; prev jsonb := tfd_split_pct();
  risk jsonb := '[]'; targets jsonb := '[]'; live boolean := tfd_platform_live('whatnot') or tfd_platform_live('tiktok');
begin
  if p_whatnot_pct is null or p_tiktok_pct is null or p_whatnot_pct < 0 or p_tiktok_pct < 0 then raise exception 'Enter a %% for each platform (0 to 100)'; end if;
  if p_whatnot_pct + p_tiktok_pct > 100 then raise exception 'Whatnot + TikTok can''t be more than 100%% (now %%%)', p_whatnot_pct + p_tiktok_pct; end if;
  for p in select sku from products where tfd_on_hand(sku) > 0 or exists (select 1 from stock_alloc a where a.sku = products.sku) loop
    free := greatest(tfd_on_hand(p.sku) - tfd_held_on(p.sku, 'whatnot') - tfd_held_on(p.sku, 'tiktok'), 0);
    tw := tfd_held_on(p.sku, 'whatnot') + floor(free * p_whatnot_pct / 100.0)::int;
    tt := tfd_held_on(p.sku, 'tiktok') + floor(free * p_tiktok_pct / 100.0)::int;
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
  perform tfd_log(me.name, 'Inventory', 'split_update', 'Platform inventory updated to Whatnot ' || p_whatnot_pct || '% / TikTok ' || p_tiktok_pct || '% (' || n || ' SKU(s) changed, ' || odd || ' with units left in Unassigned)'
    || case when live then ' during a live show' else '' end || case when jsonb_array_length(risk) > 0 then ', ' || jsonb_array_length(risk) || ' live-listing warning(s) accepted' else '' end,
    jsonb_build_object('previous', prev, 'whatnot_pct', p_whatnot_pct, 'tiktok_pct', p_tiktok_pct, 'warnings', risk), p_reason);
  return jsonb_build_object('ok', true, 'changed', n, 'unassigned_skus', odd, 'live', live);
end $$;

-- one SKU's counts: allowed while live, never below what shows hold; a confirm when lowering a live listing
drop function if exists tfd_split_set(text, int, int, text);
create or replace function tfd_split_set(p_sku text, p_whatnot int, p_tiktok int, p_reason text default null, p_confirm boolean default false)
returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); w int := tfd_bucket(p_sku, 'whatnot'); t int := tfd_bucket(p_sku, 'tiktok'); oh int := tfd_on_hand(p_sku); risk jsonb := '[]';
begin
  if not exists (select 1 from products where sku = p_sku) then raise exception 'No such SKU: %', p_sku; end if;
  if p_whatnot is null or p_tiktok is null or p_whatnot < 0 or p_tiktok < 0 then raise exception 'Counts can''t be negative'; end if;
  if p_whatnot < tfd_held_on(p_sku, 'whatnot') then raise exception 'Whatnot shows are holding % of SKU % until they''re finalized', tfd_held_on(p_sku, 'whatnot'), p_sku; end if;
  if p_tiktok < tfd_held_on(p_sku, 'tiktok') then raise exception 'TikTok shows are holding % of SKU % until they''re finalized', tfd_held_on(p_sku, 'tiktok'), p_sku; end if;
  if p_whatnot + p_tiktok > oh then raise exception 'SKU % has only % on hand', p_sku, oh; end if;
  if tfd_split_risk(p_sku, 'whatnot', p_whatnot) is not null then risk := risk || jsonb_build_array(tfd_split_risk(p_sku, 'whatnot', p_whatnot)); end if;
  if tfd_split_risk(p_sku, 'tiktok', p_tiktok) is not null then risk := risk || jsonb_build_array(tfd_split_risk(p_sku, 'tiktok', p_tiktok)); end if;
  if jsonb_array_length(risk) > 0 and not coalesce(p_confirm, false) then return jsonb_build_object('needs_confirm', true, 'warnings', risk); end if;
  perform tfd_alloc_add(p_sku, 'whatnot', p_whatnot - w, 'move', me.name, p_reason);
  perform tfd_alloc_add(p_sku, 'tiktok', p_tiktok - t, 'move', me.name, p_reason);
  perform tfd_log(me.name, 'Inventory', 'split_set', 'SKU ' || p_sku || ' platform inventory: Whatnot ' || w || ' → ' || p_whatnot || ', TikTok ' || t || ' → ' || p_tiktok
    || ', Unassigned ' || (oh - p_whatnot - p_tiktok) || case when tfd_platform_live('whatnot') or tfd_platform_live('tiktok') then ' (during a live show)' else '' end
    || case when jsonb_array_length(risk) > 0 then ' — live-listing warning accepted' else '' end,
    jsonb_build_object('sku', p_sku, 'warnings', risk), p_reason);
  return tfd_split_row(p_sku);
end $$;

-- Unassigned → a platform: allowed while live (adding is always safe)
create or replace function tfd_split_assign(p_skus text[], p_platform text) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); k text; u int; n int := 0; units int := 0;
begin
  if p_platform not in ('whatnot','tiktok') then raise exception 'Pick Whatnot or TikTok'; end if;
  if p_skus is null or cardinality(p_skus) = 0 then raise exception 'Pick at least one SKU'; end if;
  foreach k in array p_skus loop
    u := tfd_on_hand(k) - tfd_bucket(k, 'whatnot') - tfd_bucket(k, 'tiktok');
    if u > 0 then perform tfd_alloc_add(k, p_platform, u, 'assign', me.name); n := n + 1; units := units + u; end if;
  end loop;
  perform tfd_log(me.name, 'Inventory', 'split_assign', units || ' unassigned unit(s) of ' || n || ' SKU(s) assigned to ' || case when p_platform = 'whatnot' then 'Whatnot' else 'TikTok' end
    || case when tfd_platform_live(p_platform) then ' (during a live show)' else '' end,
    jsonb_build_object('platform', p_platform, 'skus', to_jsonb(p_skus)));
  return jsonb_build_object('ok', true, 'skus', n, 'units', units);
end $$;

revoke all on function tfd_alloc_on_move() from public, anon, authenticated;
revoke execute on function tfd_live_listed(text, text), tfd_split_risk(text, text, int) from public, anon, authenticated;
revoke execute on function tfd_split_update(int, int, text, boolean), tfd_split_set(text, int, int, text, boolean), tfd_split_assign(text[], text) from public, anon;
grant execute on function tfd_split_update(int, int, text, boolean), tfd_split_set(text, int, int, text, boolean), tfd_split_assign(text[], text) to authenticated;
