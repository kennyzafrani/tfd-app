-- 0036: big lots (Dec 24 2026; first real shipment ~4,000 units, maybe 1,000+ SKUs).
-- receipt_lines had no index on receipt_id, so every row check scanned every lot row (a 1,500-row draft took ~10 s to open and
-- ~12 s to confirm, over the website's 8 s limit). Indexes only, no data or rule changes. Measured locally on a 1,500-row lot with
-- 4,500 products: open 0.5 s, confirm 2.2 s.
-- Postgres 17 builds indexes with a locked search_path, so functions used inside an index must name the functions they call with
-- their schema (public.). Same logic as 0002/0003, only the calls are qualified (the first try failed on live with
-- "function tfd_ident(text, text, text, text) does not exist").
create or replace function tfd_ident(b text, m text, c text, l text) returns text language sql immutable as
  $$ select public.tfd_norm(b) || '|' || public.tfd_norm(m) || '|' || public.tfd_norm(c) || '|' || public.tfd_norm(l) $$;
create or replace function tfd_full_ident(b text, m text, c text, l text) returns text language sql immutable as
  $$ select case when nullif(trim(b), '') is null or nullif(trim(m), '') is null or nullif(trim(c), '') is null or nullif(trim(l), '') is null
                 then null else public.tfd_ident(b, m, c, l) end $$;

create index if not exists receipt_lines_receipt on receipt_lines (receipt_id, line_no);
create index if not exists receipt_lines_upc on receipt_lines (receipt_id, upc) where upc is not null;
create index if not exists receipt_lines_full_ident on receipt_lines (receipt_id, tfd_full_ident(brand, model, color_code, lens_size));
create index if not exists receipt_lines_ident on receipt_lines (receipt_id, tfd_ident(brand, model, color_code, lens_size));
create index if not exists receipt_lines_map on receipt_lines (receipt_id, map_sku) where map_sku is not null;
create index if not exists products_brand_model on products (tfd_norm(brand), tfd_norm(model));
create index if not exists products_sku_int on products ((sku::int));       -- tfd_next_sku: max(sku::int)
create index if not exists sku_retired_sku_int on sku_retired ((sku::int));
-- headroom for very big lots on the shared free-plan server: website calls may run up to 30 s (Supabase default 8 s)
alter role authenticated set statement_timeout = '30s';
notify pgrst, 'reload config';
