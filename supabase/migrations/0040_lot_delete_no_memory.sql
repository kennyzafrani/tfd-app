-- 0040: deleting a lot leaves nothing of it behind (Kenny, Dec 25: "essentially no memory of it, specially cost and matching UPCs").
-- * Fixes the error "violates foreign key constraint stock_alloc_sku_fkey": products whose units had been moved between platforms couldn't be removed.
-- * Lots deleted together are cleaned up together (one lot matched to SKUs another one made used to keep those SKUs alive).
-- * Products the lot created go away with their UPC, cost, platform moves and history. Kept only when another confirmed lot or a sale/show record uses them.
-- * Units taken out through Adjustments no longer block a delete; units that were SOLD, or that a show is holding, still do.
-- Versions (safety net) and the Activity Log line stay.

create or replace function tfd_lot_delete(p_ids bigint[], p_reason text) returns jsonb language plpgsql security definer set search_path = public as $$
declare me profiles; r receipts; ids bigint[]; lids bigint[]; cand bpchar[]; gone bpchar[]; kept bpchar[]; bad text; n int := 0; removed int := 0; x record; c inv_changes; f text; names text; confd int := 0;
begin
  me := tfd_require('admin');
  if trim(coalesce(p_reason, '')) = '' then raise exception 'A reason is required'; end if;
  perform 1 from receipts where id = any(p_ids) order by id for update;
  select array_agg(id order by id), string_agg(name, ', ' order by id), count(*), count(*) filter (where status = 'confirmed') into ids, names, n, confd from receipts where id = any(p_ids);
  if n = 0 then raise exception 'Nothing to delete'; end if;
  select coalesce(array_agg(id), '{}') into lids from receipt_lines where receipt_id = any(ids);
  -- every SKU these lots ever touched
  select coalesce(array_agg(distinct s), '{}') into cand from (
    select result_sku::bpchar s from receipt_lines where id = any(lids) union select map_sku from receipt_lines where id = any(lids)
    union select sku from stock_moves where receipt_id = any(ids) union select sku from cost_layers where receipt_line_id = any(lids)) t where s is not null;

  -- 1. units that left stock through Adjustments (never sold) go back into the lot first, so the lot can come out whole
  create temp table if not exists tfd_adj_back (layer bigint, move bigint, sku bpchar, qty int) on commit drop;
  delete from tfd_adj_back where true;
  insert into tfd_adj_back
    select (t->>'layer')::bigint, m.id, m.sku, (t->>'qty')::int from stock_moves m cross join lateral jsonb_array_elements(coalesce(m.detail->'taken', '[]')) t
    where m.kind = 'adjust_out' and m.sku = any(cand) and (t->>'layer')::bigint in (select id from cost_layers where receipt_line_id = any(lids))
      and not exists (select 1 from stock_moves u where u.sku = m.sku and u.kind = 'adjust_undo' and u.detail->>'undid_move' = m.id::text);
  select string_agg(distinct a.sku, ', ') into bad from tfd_adj_back a
    where exists (select 1 from cost_layers cl where cl.sku = a.sku and cl.receipt_line_id is not null and not cl.receipt_line_id = any(lids));
  if bad is not null then raise exception 'Can''t delete %: units of SKU % were removed in Adjustments, and that SKU is also in another lot. Undo those adjustments in the Activity Log first', names, bad; end if;
  select string_agg(t.sku || ' (' || t.q || ')', ', ' order by t.sku) into bad from (
    select cl.sku, sum(cl.qty_in - cl.qty_remaining - coalesce(a.q, 0)) q from cost_layers cl join receipt_lines rl on rl.id = cl.receipt_line_id join receipts rc on rc.id = rl.receipt_id
      left join (select layer, sum(qty) q from tfd_adj_back group by layer) a on a.layer = cl.id
      where rl.id = any(lids) and rc.status = 'confirmed' group by cl.sku having sum(cl.qty_in - cl.qty_remaining - coalesce(a.q, 0)) > 0 order by cl.sku limit 20) t;
  if bad is not null then raise exception 'Can''t delete %: some of its units were already sold: SKU %. Unfinalize that show first, or fix single SKUs in Adjustments', names, bad; end if;
  update cost_layers cl set qty_remaining = cl.qty_remaining + a.q from (select layer, sum(qty)::int q from tfd_adj_back group by layer) a where a.layer = cl.id;
  update activity_log set undo = null where undo->>'type' = 'adjust' and (undo->>'move')::bigint in (select move from tfd_adj_back);
  delete from stock_moves where id in (select move from tfd_adj_back);

  -- 2. confirmed lots come out of stock (refused if a show is holding their units)
  for r in select * from receipts where id = any(ids) and status = 'confirmed' order by id desc loop perform tfd_lot_unconfirm_core(r.id, me.name, trim(p_reason)); end loop;
  delete from cost_layers where receipt_line_id = any(lids);   -- lots undone from the Activity Log still had empty cost rows

  -- 3. products that exist only because of these lots
  select coalesce(array_agg(p.sku::bpchar), '{}') into gone from products p where p.sku = any(cand)
    and not exists (select 1 from stock_moves m join receipts o on o.id = m.receipt_id where m.sku = p.sku and m.kind = 'receipt' and (m.detail->>'new')::boolean and not o.id = any(ids))
    and not exists (select 1 from cost_layers cl where cl.sku = p.sku and cl.receipt_line_id is not null);
  -- scans that count for nothing any more (voided, or in a deleted show, and on no order) don't keep a product alive
  delete from pulls pl using shows s where s.id = pl.show_id and pl.sku = any(gone) and (pl.status = 'void' or (pl.status = 'released' and s.deleted_at is not null))
    and not exists (select 1 from show_orders o where o.pull_id = pl.id);
  delete from bc_items i using bc_groups g, shows s where g.id = i.group_id and s.id = g.show_id and i.sku = any(gone) and (i.status = 'returned' or s.deleted_at is not null);
  select coalesce(array_agg(s), '{}') into gone from unnest(gone) s where not exists (select 1 from pulls where sku = s) and not exists (select 1 from bc_items where sku = s)
    and not exists (select 1 from returns where sku = s);
  select coalesce(array_agg(s), '{}') into kept from unnest(cand) s where not s = any(gone);

  -- 4. products that stay: catalog details these lots overwrote go back to what they were...
  for c in select ic.* from inv_changes ic where cardinality(kept) > 0 and ic.tbl = 'products' and ic.op = 'U' and ic.pk::bpchar = any(kept)
      and ic.tx in (select tx from inv_changes where tbl = 'stock_moves' and op = 'I' and new->>'kind' = 'receipt' and (new->>'receipt_id')::bigint = any(ids)) order by ic.id desc loop
    foreach f in array array['name','color_name','retail_cents','weight_oz','image_url','category','subcategory','specs'] loop
      if c.old->f is distinct from c.new->f and exists (select 1 from receipt_lines l where l.id = any(lids) and l.update_catalog and c.pk::bpchar in (l.result_sku, l.map_sku) and to_jsonb(l)->f <> 'null') then
        execute format('update products t set %1$I = o.%1$I from jsonb_populate_record(null::products, $1) o, jsonb_populate_record(null::products, $2) w
                        where t.sku = $3 and t.%1$I is not distinct from w.%1$I', f) using c.old, c.new, c.pk::bpchar;   -- only if nobody changed it since
      end if;
    end loop;
  end loop;
  -- ...and a UPC that came from these lots is dropped, unless a lot that stays has it too
  for x in select p.sku, (select l.upc from receipt_lines l where l.result_sku = p.sku and not l.id = any(lids) and l.upc is not null
             and not exists (select 1 from products q where q.upc = l.upc and q.sku <> p.sku) order by l.upc = p.upc desc, l.id limit 1) upc
           from products p where p.sku = any(kept) and p.upc is not null
             and exists (select 1 from stock_moves m where m.sku = p.sku and m.receipt_id = any(ids) and m.kind = 'receipt' and (m.detail->>'new')::boolean)
             and exists (select 1 from receipt_lines l where l.id = any(lids) and l.upc = p.upc) loop
    update products set upc = x.upc where sku = x.sku and upc is distinct from x.upc;
  end loop;
  -- a product only an old show record still needs keeps its name there, but never matches a new lot by its details
  update products p set ident = null where p.sku = any(kept) and p.ident is not null and not exists (select 1 from cost_layers cl where cl.sku = p.sku)
    and not exists (select 1 from stock_moves m join receipts o on o.id = m.receipt_id where m.sku = p.sku and m.kind = 'receipt' and not o.id = any(ids));

  -- 5. everything else that remembers the lots
  delete from stock_moves where receipt_id = any(ids);
  update activity_log set undo = null where undo->>'type' = 'receipt' and (undo->>'id')::bigint = any(ids);
  update receipt_lines set map_sku = null where map_sku = any(gone) and not id = any(lids);   -- draft rows matched to a product that is going away
  update receipt_lines set result_sku = null where result_sku = any(gone) and not id = any(lids);   -- rows with nothing received
  delete from alert_dismissals where sku = any(gone);
  delete from stock_alloc where sku = any(gone);
  delete from stock_moves where sku = any(gone);
  delete from cost_layers where sku = any(gone);   -- count-ups, priced from the lot being deleted
  update inv_lists l set skus = (select coalesce(array_agg(s order by i), '{}') from unnest(l.skus) with ordinality u(s, i) where not s = any(gone)) where l.skus && gone;
  delete from lot_photos where receipt_id = any(ids);
  delete from receipt_lines where receipt_id = any(ids);
  delete from products where sku = any(gone);
  get diagnostics removed = row_count;
  insert into sku_retired (sku, note) select s, 'Created by deleted lot ' || left(names, 200) from unnest(gone) s on conflict do nothing;
  delete from receipts where id = any(ids);
  perform tfd_log(me.name, 'Inventory', 'lot_delete', case when n = 1 then 'Lot deleted: ' else n || ' lots deleted: ' end || names ||
    case when confd > 0 then ' (units taken back out of stock)' else '' end || case when removed > 0 then ', ' || removed || ' product(s) only it used removed' else '' end,
    jsonb_build_object('receipts', to_jsonb(ids)), p_reason);
  return jsonb_build_object('ok', true, 'deleted', n, 'products_removed', removed);
end $$;

-- discarding a draft = deleting it, with the same clean-up
create or replace function tfd_receipt_discard(p_id bigint) returns jsonb language plpgsql security definer set search_path = public as $$
begin
  perform tfd_require('admin');
  if (select status from receipts where id = p_id) is distinct from 'draft' then raise exception 'Only drafts can be discarded'; end if;
  return tfd_lot_delete(array[p_id], 'Draft discarded');
end $$;

-- restoring a version from before a delete: platform shares fit what's on hand
create or replace function tfd_version_restore(p_tx bigint, p_reason text, p_confirm text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare me profiles; target bigint; top bigint; c inv_changes; n int := 0; txs bigint[]; lid bigint; label text; sk text;
begin
  me := tfd_require('admin');
  if trim(coalesce(p_reason, '')) = '' then raise exception 'A reason is required'; end if;
  if p_confirm is distinct from 'RESTORE' then raise exception 'Type RESTORE to confirm'; end if;
  select max(id) into target from inv_changes where tx = p_tx;
  if target is null then raise exception 'No such version'; end if;
  select max(id) into top from inv_changes;
  if top = target then raise exception 'That is already the current version. Nothing to restore'; end if;
  select array_agg(distinct tx) into txs from inv_changes where id > target and id <= top;
  for c in select * from inv_changes where id > target and id <= top order by id desc loop
    perform tfd_revert_change(c); n := n + 1;
  end loop;
  -- stock that came back is re-split by its lot entries; Whatnot + TikTok can never hold more than what's on hand (0040)
  for sk in select a.sku from stock_alloc a group by a.sku having sum(a.qty) > tfd_on_hand(a.sku) loop perform tfd_alloc_fit(sk, me.name); end loop;
  label := coalesce((select string_agg(summary, ' · ' order by id) from activity_log where tx = p_tx), 'version of ' || (select to_char(min(at), 'Mon DD HH24:MI') from inv_changes where tx = p_tx));
  lid := tfd_log(me.name, 'Inventory', 'version_restore', 'Restored inventory to right after: ' || left(label, 200) || ' (' || cardinality(txs) || ' later action(s) reversed, ' || n || ' changes)',
    jsonb_build_object('to_tx', p_tx, 'reversed_txs', to_jsonb(txs)), p_reason);
  update activity_log set undone_by = lid where tx = any(txs) and undo is not null and undone_by is null;
  return jsonb_build_object('ok', true, 'actions', cardinality(txs), 'changes', n);
end $$;

revoke all on function tfd_lot_delete(bigint[], text), tfd_receipt_discard(bigint), tfd_version_restore(bigint, text, text) from public, anon;
grant execute on function tfd_lot_delete(bigint[], text), tfd_receipt_discard(bigint), tfd_version_restore(bigint, text, text) to authenticated;
