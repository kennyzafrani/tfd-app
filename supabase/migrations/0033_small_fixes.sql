-- 0033: three small fixes from the bug hunt (Dec 12, 2026).
--  1. Unconfirming a lot keeps each row matched to the SKU it went into, so confirming it again needs no Match click.
--  2. The cost entered on a "Not on invoice" row can be corrected (typo) as long as none of those units has left stock yet.
--  3. "Undo last" on the live screen never takes a frame out of a Framedrop Bundle that's already closed.
-- (Doesn't touch any ledger function; 0032 owns those.)

-- ---------------------------------------------------------------- 1. unconfirm keeps the match (as 0031 otherwise)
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
  -- each row stays matched to the SKU it went into, so confirming again needs no Match click and lands on the same SKU
  update receipt_lines set map_sku = result_sku, result_sku = null where receipt_id = p_id and result_sku is not null;
  update receipts set status = 'draft', confirmed_by = null, confirmed_at = null where id = p_id;
  perform tfd_log(p_actor, 'Inventory', 'lot_unconfirm', 'Lot unconfirmed (back to draft): ' || r.name || ', ' || units || ' unit(s) taken back out of stock',
    jsonb_build_object('receipt', p_id), p_reason);
  return jsonb_build_object('ok', true, 'units', units);
end $$;

-- ---------------------------------------------------------------- 2. enter OR correct a not-on-invoice row's cost
create or replace function tfd_lot_cost_set(p_line_id bigint, p_cost_cents int, p_reason text default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_require('admin'); l receipt_lines; r receipts; n int; u int; pending boolean; old int;
begin
  select * into l from receipt_lines where id = p_line_id for update;
  if l.id is null then raise exception 'No such row'; end if;
  select * into r from receipts where id = l.receipt_id;
  if r.status <> 'confirmed' then raise exception 'This lot isn''t confirmed. Type the cost into the grid'; end if;
  if p_cost_cents is null or p_cost_cents < 0 then raise exception 'Enter the unit cost ($0 if the supplier didn''t bill it)'; end if;
  pending := exists (select 1 from cost_layers where receipt_line_id = l.id and unit_cost_cents is null);
  if not pending then
    -- a correction: only rows that were not on the invoice, and only while every unit is still on the shelf
    if not l.not_on_invoice then raise exception 'Row % of lot % was on the invoice; its cost comes from the invoice', l.line_no, r.name; end if;
    if not exists (select 1 from cost_layers where receipt_line_id = l.id) then raise exception 'Row % of lot % has no units in stock', l.line_no, r.name; end if;
    if exists (select 1 from cost_layers where receipt_line_id = l.id and qty_remaining < qty_in) then
      raise exception 'Some units of row % already left stock at the old cost, so it can''t be changed here. Ask Claude', l.line_no; end if;
    if trim(coalesce(p_reason, '')) = '' then raise exception 'A reason is required to change a cost'; end if;
    old := l.unit_cost_cents;
    if old is not distinct from p_cost_cents then return jsonb_build_object('ok', true, 'unchanged', true); end if;
  end if;
  update receipt_lines set unit_cost_cents = p_cost_cents where id = l.id;
  update cost_layers set unit_cost_cents = p_cost_cents where receipt_line_id = l.id and (pending is false or unit_cost_cents is null);
  get diagnostics n = row_count;
  select coalesce(sum(qty_in), 0)::int into u from cost_layers where receipt_line_id = l.id;
  update stock_moves set value_cents = qty::bigint * p_cost_cents,
      detail = detail || jsonb_build_object('unit_cost_cents', p_cost_cents, 'cost_pending', false, 'cost_entered_by', me.name, 'cost_entered_at', now())
    where receipt_id = r.id and kind = 'receipt' and sku = l.result_sku and (detail->>'line')::int = l.line_no;
  perform tfd_log(me.name, 'Inventory', 'lot_cost_set',
    case when pending then 'Cost entered for row ' || l.line_no || ' of lot ' || r.name || ' (SKU ' || l.result_sku || ', not on invoice): '
           || tfd_fmt('x_cents', to_jsonb(p_cost_cents)) || ' each × ' || u || '. Can be used in shows now' || case when tfd_cost_pending(l.result_sku) then ' once its other pending cost is entered' else '' end
         else 'Cost corrected for row ' || l.line_no || ' of lot ' || r.name || ' (SKU ' || l.result_sku || '): ' || tfd_fmt('x_cents', to_jsonb(old)) || ' → '
           || tfd_fmt('x_cents', to_jsonb(p_cost_cents)) || ' each × ' || u end,
    jsonb_build_object('receipt', r.id, 'line', l.line_no, 'sku', l.result_sku, 'unit_cost_cents', p_cost_cents, 'previous_cents', old), nullif(trim(p_reason), ''));
  return jsonb_build_object('ok', true, 'sku', l.result_sku, 'units', u, 'still_pending', tfd_cost_pending(l.result_sku), 'corrected', not pending);
end $$;

-- ---------------------------------------------------------------- 3. Undo last skips frames of closed bundles
create or replace function tfd_pull_undo_last(p_show bigint) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles := tfd_live_require(); s shows; pl pulls;
begin
  select * into s from shows where id = p_show for update;
  if s.status <> 'live' then raise exception 'The show isn''t live'; end if;
  select * into pl from pulls where show_id = p_show and status = 'held'
    and not (kind = 'bundle' and bundle_no is distinct from s.open_bundle)   -- a closed bundle's frames stay (void one from the pull list if needed)
    order by id desc limit 1;
  if pl.id is null then raise exception 'Nothing to undo'; end if;
  update pulls set status = 'void', note = 'Undone' where id = pl.id;
  if pl.kind = 'win' and pl.pull_no = s.next_win - 1 then update shows set next_win = next_win - 1 where id = p_show;
  elsif pl.kind not in ('win','bundle') and pl.part = s.part and pl.pull_no = s.next_pull - 1 then update shows set next_pull = next_pull - 1 where id = p_show; end if;
  perform tfd_log(me.name, 'Shows', 'pull_undo', 'Undid ' || case when pl.kind = 'win' then 'win #' || pl.pull_no when pl.kind = 'bundle' then 'Bundle #' || pl.bundle_no || ' frame ' || pl.pull_no
      else 'Part ' || pl.part || ' pull #' || pl.pull_no end || ' (SKU ' || pl.sku || ', ' || tfd_show_label(s) || ')',
    jsonb_build_object('show', p_show, 'pull', pl.id));
  return jsonb_build_object('ok', true, 'pull', to_jsonb(pl));
end $$;

revoke execute on function tfd_lot_unconfirm_core(bigint, text, text) from public, anon, authenticated;
revoke execute on function tfd_lot_cost_set(bigint, int, text), tfd_pull_undo_last(bigint) from public, anon;
grant execute on function tfd_lot_cost_set(bigint, int, text), tfd_pull_undo_last(bigint) to authenticated;
