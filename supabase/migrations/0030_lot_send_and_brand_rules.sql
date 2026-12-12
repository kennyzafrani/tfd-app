-- 0030: where new stock goes, beyond the one global split (Kenny, Dec 12 2026).
--  * "Send this lot to" (chosen when confirming a lot): Split by % (default), All Whatnot, All TikTok, or a custom % for this
--    lot only. Stored on the lot (receipts.split_whatnot_pct / split_tiktok_pct; null = normal split).
--  * Brand rules (Platforms tab): a brand gets its own Whatnot / TikTok %, e.g. Ferragamo 0 / 100. New lots and Update follow
--    them (Update can be told not to).
--  Which % a new lot's units use: the lot's own choice > the brand's rule > the saved split. Extra (rounding) units still go
--  where the lot / Settings say (0029). Going forward only: rules don't move stock already placed until Update or a move.

alter table receipts add column if not exists split_whatnot_pct int check (split_whatnot_pct between 0 and 100),
  add column if not exists split_tiktok_pct int check (split_tiktok_pct between 0 and 100);

create table if not exists split_rules (
  brand text primary key,          -- stored lower-case, trimmed
  label text not null,             -- as typed
  whatnot_pct int not null check (whatnot_pct between 0 and 100),
  tiktok_pct int not null check (tiktok_pct between 0 and 100),
  check (whatnot_pct + tiktok_pct <= 100),
  set_by text not null, set_at timestamptz not null default now());
alter table split_rules enable row level security;
revoke all on split_rules from anon, authenticated;

-- the % a SKU's new units use when no lot choice applies: its brand's rule, else the given (or saved) split
create or replace function tfd_rule_pct(p_sku text, p_default jsonb default null) returns jsonb language sql stable security definer set search_path = public as $$
  select coalesce(
    (select jsonb_build_object('whatnot_pct', r.whatnot_pct, 'tiktok_pct', r.tiktok_pct, 'rule', r.label) from split_rules r join products p on lower(trim(p.brand)) = r.brand where p.sku = p_sku),
    coalesce(p_default, tfd_split_pct())) $$;

create or replace function tfd_split_rules() returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform tfd_require('admin');
  return coalesce((select jsonb_agg(jsonb_build_object('brand', r.label, 'whatnot_pct', r.whatnot_pct, 'tiktok_pct', r.tiktok_pct, 'set_by', r.set_by, 'set_at', r.set_at,
      'skus', (select count(*) from products p where lower(trim(p.brand)) = r.brand)) order by r.label) from split_rules r), '[]');
end $$;

-- add / change a brand rule; null %s remove it
create or replace function tfd_split_rule_set(p_brand text, p_whatnot_pct int, p_tiktok_pct int, p_reason text default null) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); k text := lower(trim(coalesce(p_brand, ''))); old split_rules;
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

-- this lot's "send to" (draft only): null %s = the normal split (brand rules, then the saved split)
create or replace function tfd_lot_split_set(p_id bigint, p_whatnot_pct int, p_tiktok_pct int) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); r receipts;
begin
  select * into r from receipts where id = p_id for update;
  if r.id is null then raise exception 'No such lot'; end if;
  if r.status <> 'draft' then raise exception 'This lot was already confirmed'; end if;
  if (p_whatnot_pct is null) <> (p_tiktok_pct is null) then raise exception 'Enter a %% for each platform (0 to 100)'; end if;
  if p_whatnot_pct < 0 or p_tiktok_pct < 0 or p_whatnot_pct + p_tiktok_pct > 100 then raise exception 'Whatnot + TikTok must be 0 to 100%%'; end if;
  update receipts set split_whatnot_pct = p_whatnot_pct, split_tiktok_pct = p_tiktok_pct where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- a confirmed lot row: the lot's choice > the brand rule > the saved split; extras per 0029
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
  elsif new.kind in ('adjust_out') or (new.kind = 'adjust_undo' and new.qty < 0) then
    perform tfd_alloc_fit(new.sku, new.actor);
  end if;
  return null;
end $$;

-- Update: as 0029, and each SKU of a brand with a rule uses the rule's %s (unless p_rules = false)
drop function if exists tfd_split_update(int, int, text, boolean, text);
create or replace function tfd_split_update(p_whatnot_pct int, p_tiktok_pct int, p_reason text default null, p_confirm boolean default false, p_extra_to text default null,
  p_rules boolean default true) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); p record; free int; tw int; tt int; c jsonb; sp jsonb; n int := 0; odd int := 0; ruled int := 0; prev jsonb := tfd_split_pct();
  risk jsonb := '[]'; targets jsonb := '[]'; live boolean := tfd_platform_live('whatnot') or tfd_platform_live('tiktok'); ex text := coalesce(p_extra_to, tfd_extra_default());
  base jsonb := jsonb_build_object('whatnot_pct', p_whatnot_pct, 'tiktok_pct', p_tiktok_pct);
begin
  if p_whatnot_pct is null or p_tiktok_pct is null or p_whatnot_pct < 0 or p_tiktok_pct < 0 then raise exception 'Enter a %% for each platform (0 to 100)'; end if;
  if p_whatnot_pct + p_tiktok_pct > 100 then raise exception 'Whatnot + TikTok can''t be more than 100%% (now %%%)', p_whatnot_pct + p_tiktok_pct; end if;
  if ex not in ('whatnot','tiktok','unassigned') then raise exception 'Pick where extra units go: Whatnot, TikTok or Unassigned'; end if;
  for p in select sku from products where tfd_on_hand(sku) > 0 or exists (select 1 from stock_alloc a where a.sku = products.sku) loop
    sp := case when coalesce(p_rules, true) then tfd_rule_pct(p.sku, base) else base end;
    if sp ? 'rule' then ruled := ruled + 1; end if;
    free := greatest(tfd_on_hand(p.sku) - tfd_held_on(p.sku, 'whatnot') - tfd_held_on(p.sku, 'tiktok'), 0);
    c := tfd_split_calc(free, (sp->>'whatnot_pct')::int, (sp->>'tiktok_pct')::int, ex);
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
    insert into settings_history (key, value, effective_from, set_by, reason) values ('stock_split', base, now(), me.name, nullif(trim(p_reason), ''));
  end if;
  for p in select x->>'sku' sku, (x->>'tw')::int tw, (x->>'tt')::int tt from jsonb_array_elements(targets) x loop
    if p.tw <> tfd_bucket(p.sku, 'whatnot') or p.tt <> tfd_bucket(p.sku, 'tiktok') then n := n + 1; end if;
    perform tfd_alloc_add(p.sku, 'whatnot', p.tw - tfd_bucket(p.sku, 'whatnot'), 'update', me.name, p_reason);
    perform tfd_alloc_add(p.sku, 'tiktok', p.tt - tfd_bucket(p.sku, 'tiktok'), 'update', me.name, p_reason);
    if tfd_on_hand(p.sku) - p.tw - p.tt > 0 then odd := odd + 1; end if;
  end loop;
  perform tfd_log(me.name, 'Inventory', 'split_update', 'Platform inventory updated to Whatnot ' || p_whatnot_pct || '% / TikTok ' || p_tiktok_pct || '%, extra units to ' || tfd_plat_name(ex)
    || case when ruled > 0 then ', ' || ruled || ' SKU(s) by brand rules' when not coalesce(p_rules, true) then ', brand rules ignored' else '' end
    || ' (' || n || ' SKU(s) changed, ' || odd || ' with units in Unassigned)'
    || case when live then ' during a live show' else '' end || case when jsonb_array_length(risk) > 0 then ', ' || jsonb_array_length(risk) || ' live-listing warning(s) accepted' else '' end,
    jsonb_build_object('previous', prev, 'whatnot_pct', p_whatnot_pct, 'tiktok_pct', p_tiktok_pct, 'extra_to', ex, 'rules', coalesce(p_rules, true), 'ruled_skus', ruled, 'warnings', risk), p_reason);
  return jsonb_build_object('ok', true, 'changed', n, 'unassigned_skus', odd, 'live', live, 'extra_to', ex, 'ruled_skus', ruled);
end $$;

revoke all on function tfd_alloc_on_move() from public, anon, authenticated;
revoke execute on function tfd_rule_pct(text, jsonb) from public, anon, authenticated;
revoke execute on function tfd_split_update(int, int, text, boolean, text, boolean), tfd_split_rules(), tfd_split_rule_set(text, int, int, text), tfd_lot_split_set(bigint, int, int) from public, anon;
grant execute on function tfd_split_update(int, int, text, boolean, text, boolean), tfd_split_rules(), tfd_split_rule_set(text, int, int, text), tfd_lot_split_set(bigint, int, int) to authenticated;
