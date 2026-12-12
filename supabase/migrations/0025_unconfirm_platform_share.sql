-- 0025: unconfirming (or deleting) a confirmed lot now also takes its units back out of Whatnot / TikTok.
-- Found in the receiving rehearsal (Dec 12, 2026): the platform-split trigger (0018) only reacted to the Activity Log
-- "undo lot" move (receipt_undo), not to Unconfirm / Delete lot (lot_unconfirm), so Whatnot + TikTok could stay above
-- what's on hand (Unassigned went negative) and the Whatnot export could list units that no longer exist.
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
revoke all on function tfd_alloc_on_move() from public, anon, authenticated;
