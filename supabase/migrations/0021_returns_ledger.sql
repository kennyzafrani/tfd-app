-- 0021: returns and the company ledger.
-- Returns: always a full refund, the platform gives its fee back, streamer commission and pay never change.
-- Restock puts the unit back at its original cost (into Unassigned); defective writes the cost off. Each return adds a
-- tracking-only Refund line to the ledger (the platform already took it out of the payout, so it doesn't change Cash).
-- Ledger: real money in and out (payouts, inventory, payroll, expenses), entered by Claude/Kenny. Cash + inventory value = where we stand.

create table if not exists returns (
  id bigserial primary key,
  show_order_id bigint not null references show_orders(id),
  show_id bigint not null references shows(id),
  sku char(6) not null references products(sku),
  disposition text not null check (disposition in ('restock','defective')),
  refund_cents int not null, fee_back_cents int not null default 0, cost_cents int,
  layer_id bigint, note text,
  created_by text not null, created_at timestamptz not null default now(),
  undone_at timestamptz, undone_by text, undone_reason text);
create unique index if not exists returns_one_per_order on returns (show_order_id) where undone_at is null;

create table if not exists ledger_entries (
  id bigserial primary key,
  entry_date date not null,
  category text not null,
  direction text not null check (direction in ('in','out','track')),
  amount_cents bigint not null check (amount_cents > 0),
  description text,
  source text not null default 'manual' check (source in ('manual','return')),
  return_id bigint references returns(id),
  created_by text not null, created_at timestamptz not null default now(),
  edited_by text, edited_at timestamptz,
  deleted_at timestamptz, deleted_by text, deleted_reason text);
create index if not exists ledger_date on ledger_entries (entry_date desc, id desc) where deleted_at is null;

alter table returns enable row level security; alter table ledger_entries enable row level security;
revoke all on returns, ledger_entries from anon, authenticated;

create or replace function tfd_ledger_dir(p_category text) returns text language sql immutable as $$
  select case when p_category in ('Platform payout','Other money in') then 'in'
              when p_category in ('Inventory','Payroll','Shipping & supplies','Software','Ads','Equipment','Other expense') then 'out'
              when p_category = 'Refund' then 'track' end $$;

-- ---------------------------------------------------------------- returns
create or replace function tfd_return_lookup(p_q text) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); q text := lower(trim(coalesce(p_q, '')));
begin
  if length(q) < 2 then raise exception 'Type at least 2 characters (order #, buyer, tracking or SKU)'; end if;
  return coalesce((select jsonb_agg(x order by (x->>'at') desc) from (
    select jsonb_build_object('id', so.id, 'order_id', so.order_id, 'show', tfd_show_label(s), 'show_id', s.id, 'platform', s.platform,
      'pull', case when s.type = 'listed' then 'win #' || pl.pull_no else 'P' || pl.part || ' #' || pl.pull_no end,
      'sku', pl.sku, 'name', p.name, 'buyer', so.buyer, 'ship_name', so.ship_name, 'tracking', so.tracking, 'sale_cents', so.sale_cents,
      'fee_cents', so.fee_cents, 'packed', pk.status = 'packed', 'at', coalesce(so.placed_at, s.finalized_at),
      'returned', exists (select 1 from returns r where r.show_order_id = so.id and r.undone_at is null)) x
    from show_orders so join shows s on s.id = so.show_id join pulls pl on pl.id = so.pull_id join products p on p.sku = pl.sku
    left join packages pk on pk.id = so.package_id
    where s.status = 'finalized' and s.deleted_at is null and so.state = 'matched'
      and (lower(coalesce(so.order_id, '')) like '%' || q || '%' or lower(coalesce(so.buyer, '')) like '%' || q || '%' or lower(coalesce(so.ship_name, '')) like '%' || q || '%'
           or lower(coalesce(so.tracking, '')) like '%' || q || '%' or pl.sku = q)
    limit 30) t), '[]');
end $$;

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
  cost := coalesce(so.cost_cents, (select unit_cost_cents from cost_layers where sku = pl.sku order by created_at desc, id desc limit 1));
  insert into returns (show_order_id, show_id, sku, disposition, refund_cents, fee_back_cents, cost_cents, note, created_by)
    values (so.id, s.id, pl.sku, p_disposition, so.sale_cents, coalesce(so.fee_cents, 0), cost, nullif(trim(p_note), ''), me.name) returning id into rid;
  if p_disposition = 'restock' then
    insert into cost_layers (sku, unit_cost_cents, qty_in, qty_remaining) values (pl.sku, cost, 1, 1) returning id into lid;
    update returns set layer_id = lid where id = rid;
    insert into stock_moves (sku, kind, qty, value_cents, reason, actor, detail) values (pl.sku, 'return_in', 1, cost, 'return',
      me.name, jsonb_build_object('return', rid, 'order', so.order_id, 'show', s.id, 'layer', lid));
  else
    insert into stock_moves (sku, kind, qty, value_cents, reason, actor, detail) values (pl.sku, 'return_defective', 0, -cost, 'defective return',
      me.name, jsonb_build_object('return', rid, 'order', so.order_id, 'show', s.id));
  end if;
  insert into ledger_entries (entry_date, category, direction, amount_cents, description, source, return_id, created_by)
    values ((now() at time zone 'America/New_York')::date, 'Refund', 'track', so.sale_cents,
      'Return: order ' || coalesce(so.order_id, '#' || so.id) || ' · SKU ' || pl.sku || ' · ' || case when p_disposition = 'restock' then 'restocked' else 'defective' end
      || ' (platform fee back $' || to_char(coalesce(so.fee_cents, 0) / 100.0, 'FM999999990.00') || ')', 'return', rid, me.name);
  perform tfd_log(me.name, 'Ledger', 'return', 'Return logged: order ' || coalesce(so.order_id, '#' || so.id) || ' (' || tfd_show_label(s) || '), SKU ' || pl.sku || ', refund $'
    || to_char(so.sale_cents / 100.0, 'FM999999990.00') || ', ' || case when p_disposition = 'restock' then 'back in stock (Unassigned)' else 'defective, cost written off' end,
    jsonb_build_object('return', rid, 'order', so.id), nullif(trim(p_note), ''));
  return jsonb_build_object('ok', true, 'id', rid, 'refund_cents', so.sale_cents, 'fee_back_cents', coalesce(so.fee_cents, 0), 'cost_cents', cost);
end $$;

create or replace function tfd_return_undo(p_id bigint, p_reason text) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); r returns; c cost_layers;
begin
  select * into r from returns where id = p_id for update;
  if r.id is null or r.undone_at is not null then raise exception 'No such return'; end if;
  if trim(coalesce(p_reason, '')) = '' then raise exception 'A reason is required'; end if;
  if r.disposition = 'restock' then
    select * into c from cost_layers where id = r.layer_id for update;
    if c.qty_remaining < 1 or tfd_available(r.sku) < 1 then raise exception 'The restocked unit was already sold or removed, so this return can''t be undone'; end if;
    update cost_layers set qty_remaining = qty_remaining - 1 where id = c.id;
    insert into stock_moves (sku, kind, qty, value_cents, reason, actor, detail) values (r.sku, 'return_undo', -1, -c.unit_cost_cents, trim(p_reason), me.name, jsonb_build_object('return', r.id));
    perform tfd_alloc_fit(r.sku, me.name);
  end if;
  update returns set undone_at = now(), undone_by = me.name, undone_reason = trim(p_reason) where id = r.id;
  update ledger_entries set deleted_at = now(), deleted_by = me.name, deleted_reason = 'return undone: ' || trim(p_reason) where return_id = r.id and deleted_at is null;
  perform tfd_log(me.name, 'Ledger', 'return_undo', 'Return #' || r.id || ' undone (SKU ' || r.sku || ')', jsonb_build_object('return', r.id), p_reason);
  return jsonb_build_object('ok', true);
end $$;

-- a show with returns can't be unfinalized (undo the returns first)
create or replace function tfd_returns_guard() returns trigger language plpgsql as $$
begin
  if old.status = 'finalized' and new.status <> 'finalized' and exists (select 1 from returns where show_id = old.id and undone_at is null) then
    raise exception 'This show has returns logged. Undo them first (Ledger)'; end if;
  return new;
end $$;
drop trigger if exists shows_returns_guard on shows;
create trigger shows_returns_guard before update of status on shows for each row execute function tfd_returns_guard();

create or replace function tfd_returns_summary(p_from date, p_to date) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_require('admin');
begin
  return (select jsonb_build_object('count', count(*), 'refund_cents', coalesce(sum(refund_cents), 0), 'fee_back_cents', coalesce(sum(fee_back_cents), 0),
      'restocked', count(*) filter (where disposition = 'restock'), 'defective', count(*) filter (where disposition = 'defective'),
      'defective_cost_cents', coalesce(sum(cost_cents) filter (where disposition = 'defective'), 0))
    from returns where undone_at is null
      and (p_from is null or (created_at at time zone 'America/New_York')::date >= p_from) and (p_to is null or (created_at at time zone 'America/New_York')::date <= p_to));
end $$;

-- ---------------------------------------------------------------- ledger
create or replace function tfd_ledger(p_from date, p_to date) returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); cash bigint; inv jsonb := tfd_inventory_value();
begin
  select coalesce(sum(case direction when 'in' then amount_cents when 'out' then -amount_cents else 0 end), 0) into cash from ledger_entries where deleted_at is null;
  return jsonb_build_object('cash_cents', cash, 'inventory_cents', (inv->>'cost_cents')::bigint, 'stand_cents', cash + (inv->>'cost_cents')::bigint,
    'period', (select jsonb_build_object(
        'in_cents', coalesce(sum(amount_cents) filter (where direction = 'in'), 0),
        'out_cents', coalesce(sum(amount_cents) filter (where direction = 'out'), 0),
        'refund_cents', coalesce(sum(amount_cents) filter (where direction = 'track'), 0),
        'refunds', count(*) filter (where direction = 'track'),
        'by_category', coalesce((select jsonb_object_agg(category, t) from (select category, sum(amount_cents) t from ledger_entries
           where deleted_at is null and (p_from is null or entry_date >= p_from) and (p_to is null or entry_date <= p_to) group by category) c), '{}'))
      from ledger_entries where deleted_at is null and (p_from is null or entry_date >= p_from) and (p_to is null or entry_date <= p_to)),
    'entries', coalesce((select jsonb_agg(jsonb_build_object('id', e.id, 'date', e.entry_date, 'category', e.category, 'direction', e.direction,
        'amount_cents', e.amount_cents, 'description', e.description, 'source', e.source, 'return_id', e.return_id, 'by', e.created_by,
        'edited_by', e.edited_by) order by e.entry_date desc, e.id desc)
      from ledger_entries e where e.deleted_at is null and (p_from is null or e.entry_date >= p_from) and (p_to is null or e.entry_date <= p_to)), '[]'));
end $$;

create or replace function tfd_ledger_save(p_id bigint, p_date date, p_category text, p_amount_cents bigint, p_description text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); e ledger_entries; dir text := tfd_ledger_dir(p_category); nid bigint;
begin
  if dir is null or dir = 'track' then raise exception 'Pick a category'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'Enter an amount above $0'; end if;
  if p_date is null then raise exception 'Enter a date'; end if;
  if p_id is null then
    insert into ledger_entries (entry_date, category, direction, amount_cents, description, created_by)
      values (p_date, p_category, dir, p_amount_cents, nullif(trim(p_description), ''), me.name) returning id into nid;
    perform tfd_log(me.name, 'Ledger', 'ledger_add', 'Ledger: ' || case when dir = 'in' then '+' else '−' end || '$' || to_char(p_amount_cents / 100.0, 'FM999999990.00')
      || ' ' || p_category || coalesce(' (' || nullif(trim(p_description), '') || ')', '') || ' on ' || p_date, jsonb_build_object('entry', nid));
    return jsonb_build_object('ok', true, 'id', nid);
  end if;
  select * into e from ledger_entries where id = p_id and deleted_at is null for update;
  if e.id is null then raise exception 'No such entry'; end if;
  if e.source <> 'manual' then raise exception 'Return lines change by undoing the return'; end if;
  update ledger_entries set entry_date = p_date, category = p_category, direction = dir, amount_cents = p_amount_cents, description = nullif(trim(p_description), ''),
    edited_by = me.name, edited_at = now() where id = e.id;
  perform tfd_log(me.name, 'Ledger', 'ledger_edit', 'Ledger entry #' || e.id || ' edited: $' || to_char(e.amount_cents / 100.0, 'FM999999990.00') || ' ' || e.category
    || ' → $' || to_char(p_amount_cents / 100.0, 'FM999999990.00') || ' ' || p_category, jsonb_build_object('entry', e.id, 'before', to_jsonb(e)));
  return jsonb_build_object('ok', true, 'id', e.id);
end $$;

create or replace function tfd_ledger_delete(p_id bigint, p_reason text) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); e ledger_entries;
begin
  select * into e from ledger_entries where id = p_id and deleted_at is null for update;
  if e.id is null then raise exception 'No such entry'; end if;
  if e.source <> 'manual' then raise exception 'Return lines go away by undoing the return'; end if;
  if trim(coalesce(p_reason, '')) = '' then raise exception 'A reason is required'; end if;
  update ledger_entries set deleted_at = now(), deleted_by = me.name, deleted_reason = trim(p_reason) where id = e.id;
  perform tfd_log(me.name, 'Ledger', 'ledger_delete', 'Ledger entry removed: $' || to_char(e.amount_cents / 100.0, 'FM999999990.00') || ' ' || e.category || ' on ' || e.entry_date,
    jsonb_build_object('entry', e.id), p_reason);
  return jsonb_build_object('ok', true);
end $$;

revoke execute on function tfd_ledger_dir(text), tfd_returns_guard() from public, anon, authenticated;
grant execute on function tfd_return_lookup(text), tfd_return_create(bigint, text, text), tfd_return_undo(bigint, text), tfd_returns_summary(date, date),
  tfd_ledger(date, date), tfd_ledger_save(bigint, date, text, bigint, text), tfd_ledger_delete(bigint, text) to authenticated;
