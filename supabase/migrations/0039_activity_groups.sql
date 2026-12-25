-- 0039: Activity Log shows one line per big action (Kenny, Dec 25). Nothing is removed from the log: every entry, its reason and its Undo stay.
-- A line = everything written by one action (same transaction), or 5+ of the same item-by-item action by the same person
-- (same show) with no gap over 10 minutes. tfd_activity: p_filters.grouped = true → 'groups'; p_filters.group = key → that line's entries;
-- p_filters.actions = [..] → several actions. Without those it answers exactly as before. Versions uses the same one-line text.

-- item-by-item actions that may fold over time, with their wording. Money, pay and settings are not here on purpose: they always show one by one.
create or replace function tfd_activity_noun(p_action text) returns text language sql immutable set search_path = public as $$
  select case p_action
    when 'product_edit' then 'products edited' when 'bin_move' then 'bin moves' when 'bin_create' then 'bins created' when 'bin_verify' then 'bins verified'
    when 'adjust_in' then 'stock additions' when 'adjust_out' then 'stock removals' when 'split_set' then 'platform quantity edits'
    when 'on_stage' then 'stage sample changes' when 'alert_dismiss' then 'stock alerts dismissed'
    when 'lot_photo' then 'lot photos added' when 'lot_photo_delete' then 'lot photos removed' when 'package_packed' then 'packages packed' when 'package_unpack' then 'packages unpacked'
    when 'win' then 'wins logged' when 'buyers_choice' then 'buyer''s choice pulls set' when 'pull_edit' then 'pulls edited' when 'pull_kind' then 'pulls marked giveaway / normal'
    when 'pull_void' then 'pulls voided' when 'pull_undo' then 'pulls undone' when 'order_fix' then 'orders fixed'
    when 'bundle_start' then 'bundles opened' when 'bundle_close' then 'bundles closed' end $$;

-- which line each matching entry belongs to (newest 20,000 matches)
create or replace function tfd_activity_keys(p_filters jsonb) returns table (id bigint, gkey text)
language sql stable security definer set search_path = public as $$
  with x as (
    select a.id, a.at, a.actor, a.action, a.tx, a.details->>'show' as show from activity_log a
    where (p_filters->>'from' is null or a.at >= (p_filters->>'from')::timestamp at time zone 'America/New_York')
      and (p_filters->>'to' is null or a.at < ((p_filters->>'to')::date + 1)::timestamp at time zone 'America/New_York')
      and (p_filters->>'actor' is null or a.actor = p_filters->>'actor')
      and (p_filters->>'tab' is null or a.tab = p_filters->>'tab')
      and (p_filters->>'action' is null or a.action = p_filters->>'action')
      and (p_filters->'actions' is null or p_filters->'actions' ? a.action)
      and (p_filters->>'q' is null or a.summary ilike '%' || (p_filters->>'q') || '%' or a.details::text ilike '%' || (p_filters->>'q') || '%')
    order by a.id desc limit 20000),
  -- windows only, no joins: a join here gets a very slow plan on a big log
  t as (select x.*, count(*) over (partition by x.tx, x.at) as in_tx, tfd_activity_noun(x.action) is not null as folds from x),
  e as (select t.*, t.folds and t.in_tx = 1 as run_ok from t),
  g as (select e.*, case when e.at - lag(e.at) over (partition by e.run_ok, e.actor, e.action, e.show order by e.id) <= interval '10 minutes' then 0 else 1 end as brk from e),
  r as (select g.*, sum(g.brk) over (partition by g.run_ok, g.actor, g.action, g.show order by g.id) as run from g)
  select r.id, case when r.in_tx > 1 then 't' || r.tx when r.run_ok and count(*) over p >= 5 then 'r' || min(r.id) over p else 'e' || r.id end
  from r window p as (partition by r.run_ok, r.actor, r.action, r.show, r.run) $$;

-- the one line for several entries
create or replace function tfd_activity_headline(p_ids bigint[]) returns text language plpgsql stable security definer set search_path = public as $$
declare n int; acts int; act text; sh text; shows_n int; kinds int; parts text; out text;
begin
  select count(*), count(distinct action), min(action), count(distinct coalesce(details->>'show', '')), min(details->>'show')
    into n, acts, act, shows_n, sh from activity_log where id = any(p_ids);
  if n = 1 then return (select summary from activity_log where id = any(p_ids)); end if;
  if acts > 1 then   -- the main action writes its own entry last
    return (select summary from activity_log where id = any(p_ids) order by id desc limit 1) || ' (+ ' || (n - 1) || ' smaller change' || case when n > 2 then 's' else '' end || ')';
  end if;
  out := n || ' ' || coalesce(tfd_activity_noun(act), replace(act, '_', ' ') || ' entries');
  if shows_n = 1 and sh ~ '^\d+$' then out := out || coalesce(' (' || (select tfd_show_label(s) from shows s where s.id = sh::bigint) || ')', ''); end if;
  -- same change on many SKUs: say what the change was
  select count(*), string_agg(k.what || case when k.total > 1 then ' (' || k.c || ')' else '' end, ' · ' order by k.rn) filter (where k.rn <= 4) into kinds, parts
    from (select regexp_replace(summary, '^SKU \d+:? ', '') as what, count(*) as c, count(*) over () as total,
        row_number() over (order by count(*) desc, regexp_replace(summary, '^SKU \d+:? ', '')) as rn from activity_log where id = any(p_ids) group by 1) k;
  if kinds * 3 <= n then out := out || ': ' || parts || case when kinds > 4 then ' · and ' || (kinds - 4) || ' more' else '' end; end if;
  return out;
end $$;

create or replace function tfd_activity(p_filters jsonb default '{}') returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare facets jsonb; f jsonb := coalesce(p_filters, '{}'); grp text := p_filters->>'group';
begin
  perform tfd_require('admin');
  facets := jsonb_build_object(
      'actors', (select coalesce(jsonb_agg(distinct actor), '[]') from activity_log),
      'tabs', (select coalesce(jsonb_agg(distinct tab), '[]') from activity_log),
      'actions', (select coalesce(jsonb_agg(distinct action), '[]') from activity_log));
  if coalesce((f->>'grouped')::boolean, false) and grp is null then
    return jsonb_build_object('facets', facets, 'groups', coalesce((
      select jsonb_agg(jsonb_build_object('key', g.gkey, 'n', g.n, 'id', g.last_id, 'at', g.at, 'from', g.at_from, 'actor', g.actor, 'tab', g.tab, 'action', g.action,
          'summary', tfd_activity_headline(g.ids), 'reason', g.reason, 'file', g.file, 'request', g.request, 'undone', g.undone, 'undone_by', g.undone_by,
          'undo_id', case when g.can = 1 then g.undo_id end, 'undo_summary', case when g.can = 1 then g.undo_summary end, 'can_undo', g.can) order by g.last_id desc)
      from (select k.gkey, count(*) n, max(a.id) last_id, max(a.at) at, min(a.at) at_from, array_agg(a.id) ids,
          (array_agg(a.actor order by a.id desc))[1] actor, (array_agg(a.tab order by a.id desc))[1] tab, (array_agg(a.action order by a.id desc))[1] action,
          -- shown on the line only when every entry in it says the same
          case when count(distinct a.reason) = 1 and count(a.reason) = count(*) then min(a.reason) end reason,
          case when count(distinct a.file) = 1 and count(a.file) = count(*) then min(a.file) end file,
          case when count(distinct a.request) = 1 and count(a.request) = count(*) then min(a.request) end request,
          count(a.undone_by) undone, max(a.undone_by) undone_by,
          count(*) filter (where a.undo is not null and a.undone_by is null) can,
          min(a.id) filter (where a.undo is not null and a.undone_by is null) undo_id,
          min(a.summary) filter (where a.undo is not null and a.undone_by is null) undo_summary
        from tfd_activity_keys(f) k join activity_log a on a.id = k.id group by k.gkey order by max(a.id) desc limit 500) g), '[]'));
  end if;
  return jsonb_build_object('facets', facets,
    'rows', coalesce((select jsonb_agg(jsonb_build_object('id', id, 'at', at, 'actor', actor, 'tab', tab, 'action', action, 'summary', summary,
        'reason', reason, 'file', file, 'request', request, 'undone_by', undone_by, 'can_undo', undo is not null and undone_by is null) order by id desc)
      from (select a.* from tfd_activity_keys(f) k join activity_log a on a.id = k.id
        where grp is null or k.gkey = grp order by a.id desc limit case when grp is null then 500 else 5000 end) x), '[]'));
end $$;

create or replace function tfd_versions(p_limit int default 300) returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform tfd_require('admin');
  return coalesce((select jsonb_agg(v order by (v->>'last')::bigint desc) from (
    select jsonb_build_object('tx', c.tx, 'last', max(c.id), 'at', min(c.at), 'changes', count(*),
      'actor', coalesce((select a.actor from activity_log a where a.tx = c.tx order by a.id limit 1), min(c.actor)),
      'summary', coalesce((select case when count(*) > 3 then tfd_activity_headline(array_agg(a.id)) else string_agg(a.summary, ' · ' order by a.id) end from activity_log a where a.tx = c.tx),
        case when bool_and(c.tbl in ('receipts','receipt_lines')) then 'Lot draft edited' else 'Inventory changed' end),
      'restore', exists (select 1 from activity_log a where a.tx = c.tx and a.action = 'version_restore')) v
    from inv_changes c group by c.tx order by max(c.id) desc limit p_limit) x), '[]');
end $$;

revoke all on function tfd_activity_noun(text), tfd_activity_keys(jsonb), tfd_activity_headline(bigint[]) from public, anon, authenticated;
revoke all on function tfd_activity(jsonb), tfd_versions(int) from public, anon;
grant execute on function tfd_activity(jsonb), tfd_versions(int) to authenticated;
