-- Speed test data (synthetic): 5,000 SKUs, 60 lots, 300 finalized shows, 60,000 orders, plus an open lot, a live show and packages to pack.
-- Used by perf.sh only. Triggers are off while loading, so ledgers (layers, moves, platform stock) are written directly and kept consistent.
begin;
set local session_replication_role = replica;
insert into auth.users(id) values ('00000000-0000-4000-8000-0000000000aa') on conflict do nothing;
insert into profiles(auth_id, name, username, role) values ('00000000-0000-4000-8000-0000000000aa', 'Perf Admin', 'perf', 'admin');
insert into profiles(name, username, role) values ('Perf Streamer 1', 'ps1', 'streamer'), ('Perf Streamer 2', 'ps2', 'streamer'), ('Perf Packer', 'pp1', 'packer');
insert into bins(code) select 'B-' || lpad(g::text, 3, '0') from generate_series(1, 150) g;

insert into products(sku, brand, model, color_code, color_name, lens_size, ident, name, retail_cents, weight_oz, category, subcategory, upc, specs, bin_id, created_at)
select (100000 + g)::text, b, m, c, 'Color ' || (g % 40), z, tfd_full_ident(b, m, c, z), b || ' - ' || m || ' (Color ' || (g % 40) || ', ' || z || 'mm)', 20000 + g, 16,
  'Bags & Accessories', 'Sunglasses', (880000000000 + g)::text, 'Type: Sunglasses', (select min(id) from bins where code like 'B-%') + g % 150, now() - interval '400 days' + g * interval '1 hour'
from (select g, 'Brand ' || (g % 45) b, 'MD' || (g / 3) m, 'C' || g c, (48 + g % 12)::text z from generate_series(1, 5000) g) x;

insert into receipts(supplier, invoice_no, received_date, status, created_by, confirmed_by, confirmed_at, name)
select 'Supplier ' || (g % 8), 'INV-' || g, current_date - (400 - g * 6), 'confirmed', 'Perf Admin', 'Perf Admin', now() - (400 - g * 6) * interval '1 day', 'Lot ' || g from generate_series(1, 60) g;
-- each lot has 250 SKUs, 20 units each → every SKU is in 3 lots
insert into receipt_lines(receipt_id, line_no, brand, model, color_code, color_name, lens_size, name, retail_cents, weight_oz, category, subcategory, upc, specs, invoiced_qty, received_qty, unit_cost_cents, result_sku)
select r.id, n, p.brand, p.model, p.color_code, p.color_name, p.lens_size, p.name, p.retail_cents, p.weight_oz, p.category, p.subcategory, p.upc, p.specs, 20, 20, 3000 + (n * 37) % 9000, p.sku
from (select id, row_number() over (order by id) - 1 k from receipts where name like 'Lot %') r cross join generate_series(1, 250) n join products p on p.sku = (100001 + (r.k * 250 + n - 1) % 5000)::text;
insert into cost_layers(sku, receipt_line_id, unit_cost_cents, qty_in, qty_remaining, created_at)
select l.result_sku, l.id, l.unit_cost_cents, 20, 20, r.confirmed_at from receipt_lines l join receipts r on r.id = l.receipt_id where l.result_sku is not null;

insert into shows(type, platform, name, status, stock_mode, started_at, ended_at, created_by, fees, finalized_at, finalized_by, show_start_at, show_end_at, ad_spend_cents, created_at)
select 'live', case when g % 3 = 0 then 'tiktok' else 'whatnot' end, 'Perf show ' || g, case when g <= 300 then 'finalized' when g <= 303 then 'matched' else 'live' end, 'platform',
  t, t + interval '4 hours', 'Perf Admin', tfd_get_setting('platform.' || case when g % 3 = 0 then 'tiktok' else 'whatnot' end), case when g <= 300 then t + interval '1 day' end, 'Perf Admin', t, t + interval '4 hours', 5000, t
from (select g, now() - (305 - g) * interval '1 day' t from generate_series(1, 304) g) x;
insert into show_people(show_id, profile_id, role, hourly_cents, commission_bp, lead)
select s.id, (select id from profiles where username = 'ps' || (1 + s.id % 2)), 'streamer', 3000, 100, true from shows s;
insert into show_shifts(show_id, profile_id, role, start_at, end_at, entered_by) select sp.show_id, sp.profile_id, 'streamer', s.show_start_at, s.show_end_at, 'Perf Admin' from show_people sp join shows s on s.id = sp.show_id;
insert into show_imports(show_id, platform, file_name, tz, row_count, uploaded_by) select id, platform, 'perf.csv', 'America/New_York', 200, 'Perf Admin' from shows where status <> 'live';
insert into packages(show_id, group_key, platform, tracking, package_key, buyer, ship_name, status, packed_at, packed_by, created_at)
select s.id, 'k' || n, s.platform, 'TRK' || s.id || 'X' || n, 'k' || n, 'buyer' || (s.id * n) % 900, 'Buyer ' || (s.id * n) % 900, case when s.status = 'finalized' and s.name <> 'Perf show 300' then 'packed' else 'todo' end,
  case when s.status = 'finalized' and s.name <> 'Perf show 300' then s.ended_at + interval '1 day' end, 'Perf Packer', s.ended_at
from shows s cross join generate_series(1, 130) n where s.status <> 'live';
insert into pulls(show_id, part, pull_no, sku, kind, status, scanned_at, scanned_by, floor_cents)
select s.id, 1, n, (100001 + (s.id * 211 + n * 17) % 5000)::text, 'normal', case when s.status = 'finalized' then 'sold' else 'held' end, s.show_start_at + n * interval '1 minute', 'Perf Streamer', 6000
from shows s cross join generate_series(1, 200) n;
update shows set next_pull = 201 where status = 'live';
insert into show_orders(import_id, show_id, line_no, order_id, status, product_name, part, pull_no, sale_cents, ship_cents, placed_at, tracking, package_key, buyer, ship_name, raw, state, pull_id, match_how, fee_cents, commission_cents, cost_cents, fifo, floor_cents, package_id)
select i.id, s.id, pl.pull_no, 'O' || pl.id, 'paid', 'Pull #' || pl.pull_no, 1, pl.pull_no, 5000 + (pl.id * 91) % 15000, 800, pl.scanned_at, pk.tracking, pk.package_key, pk.buyer, pk.ship_name,
  jsonb_build_object('order id', pl.id, 'title', repeat('x', 300)), 'matched', pl.id, 'number', case when s.status = 'finalized' then 500 end, case when s.status = 'finalized' then 50 end,
  case when s.status = 'finalized' then cl.unit_cost_cents end, case when s.status = 'finalized' then jsonb_build_array(jsonb_build_object('layer', cl.id, 'qty', 1, 'cost', cl.unit_cost_cents)) end, 6000, pk.id
from pulls pl join shows s on s.id = pl.show_id join show_imports i on i.show_id = s.id join packages pk on pk.show_id = s.id and pk.group_key = 'k' || (1 + pl.pull_no % 130)
join lateral (select id, unit_cost_cents from cost_layers c where c.sku = pl.sku order by created_at, id limit 1) cl on true;
insert into pack_scans(package_id, sku, client_id, scanned_by) select o.package_id, pl.sku, gen_random_uuid(), 'Perf Packer' from show_orders o join pulls pl on pl.id = o.pull_id join packages pk on pk.id = o.package_id where pk.status = 'packed';
insert into pack_photos(package_id, path, bytes, taken_by) select id, 'p/' || id || '.jpg', 90000, 'Perf Packer' from packages where status = 'packed';
-- sold units leave the first layer
update cost_layers c set qty_remaining = greatest(0, 20 - x.n) from (select sku, count(*) n from pulls where status = 'sold' group by sku) x
  where x.sku = c.sku and c.id = (select min(id) from cost_layers c2 where c2.sku = c.sku);
insert into stock_moves(at, sku, kind, qty, value_cents, receipt_id, actor) select r.confirmed_at, l.result_sku, 'receipt', 20, 20 * l.unit_cost_cents, r.id, 'Perf Admin' from receipt_lines l join receipts r on r.id = l.receipt_id;
insert into stock_moves(at, sku, kind, qty, value_cents, detail, actor) select pl.scanned_at, pl.sku, 'sale', -1, -3000, jsonb_build_object('pull', pl.id), 'Perf Admin' from pulls pl where status = 'sold';
insert into stock_alloc(sku, platform, qty, kind, receipt_id, actor, at) select l.result_sku, pf, case pf when 'whatnot' then 13 else 6 end, 'lot', r.id, 'Perf Admin', r.confirmed_at from receipt_lines l join receipts r on r.id = l.receipt_id cross join unnest(array['whatnot','tiktok']) pf;
insert into stock_alloc(sku, platform, qty, kind, show_id, pull_id, actor, at) select pl.sku, s.platform, -1, 'sale', s.id, pl.id, 'Perf Admin', pl.scanned_at from pulls pl join shows s on s.id = pl.show_id where pl.status = 'sold';
insert into alert_dismissals(sku, kind, on_hand, by_name) select sku, 'low', 40, 'Perf Admin' from products where sku::int % 10 = 0;
insert into returns(show_order_id, show_id, sku, disposition, refund_cents, fee_back_cents, cost_cents, created_by) select o.id, o.show_id, pl.sku, 'restock', o.sale_cents, 500, o.cost_cents, 'Perf Admin' from show_orders o join pulls pl on pl.id = o.pull_id join shows s on s.id = o.show_id where s.status = 'finalized' and o.id % 60 = 0;

insert into ledger_entries(entry_date, category, direction, amount_cents, description, source, created_by, account_id, tag)
select current_date - g % 365, (array['Shipping','Supplies','Software','Rent'])[1 + g % 4], 'out', 100 + g, 'Perf line ' || g, 'manual', 'Perf Admin', (select min(id) from ledger_accounts), 'Tag ' || g % 12 from generate_series(1, 6000) g;
insert into pack_clock(profile_id, clock_in, clock_out) select (select id from profiles where username = 'pp1'), now() - g * interval '1 day', now() - g * interval '1 day' + interval '7 hours' from generate_series(1, 300) g;

-- history: 60,000 log lines, 180,000 version rows
insert into activity_log(at, actor, tab, action, summary, tx, details) select now() - (60000 - g) * interval '8 minutes', case when g % 5 = 0 then 'Claude' else 'Perf Admin' end, (array['Inventory','Shows','Fulfillment','Settings'])[1 + g % 4],
  (array['split_set','pull_scan','pack_scan','setting_change','adjust_out'])[1 + (g / 40) % 5], 'Perf action ' || g || ' on SKU ' || (100001 + g % 5000), 900000 + g, jsonb_build_object('sku', 100001 + g % 5000) from generate_series(1, 60000) g;
insert into inv_changes(tx, at, actor, tbl, op, pk, old, new) select 900000 + g / 3, now() - (180000 - g) * interval '2 minutes', 'Perf Admin', 'products', 'U', (100001 + g % 5000)::text, jsonb_build_object('a', repeat('y', 200)), jsonb_build_object('a', repeat('z', 200)) from generate_series(1, 180000) g;

-- a draft lot of 700 new rows
insert into receipts(supplier, invoice_no, received_date, status, created_by, name) values ('Supplier 1', 'DRAFT-1', current_date, 'draft', 'Perf Admin', 'Draft lot');
insert into receipt_lines(receipt_id, line_no, brand, model, color_code, lens_size, name, upc, invoiced_qty, received_qty, unit_cost_cents, bin_code, retail_cents, weight_oz, category, subcategory, image_url, color_name, specs)
select (select max(id) from receipts), g, 'Brand ' || (g % 45), 'NEW' || g, 'C1', '50', 'x', (990000000000 + g)::text, 5, 5, 4000, 'B-001', 20000, 16, 'Bags & Accessories', 'Sunglasses', 'https://example.com/x.jpg', 'Black', 'Type: Sunglasses' from generate_series(1, 700) g;
commit;
analyze;
