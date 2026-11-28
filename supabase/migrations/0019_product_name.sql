-- 0019: product names are made from the product's fields, never typed: "Brand - Model (Color, Size)".
-- e.g. Ray-Ban - RB2140 (Black, 50mm); no model: Ray-Ban (Black, 50mm). To change a name, change those fields.
create or replace function tfd_product_name(p_brand text, p_model text, p_color_name text, p_color_code text, p_lens text) returns text
language plpgsql immutable as $$
declare b text := nullif(trim(p_brand), ''); m text := nullif(trim(p_model), ''); c text := coalesce(nullif(trim(p_color_name), ''), nullif(trim(p_color_code), ''));
  l text := nullif(trim(p_lens), ''); inner_ text[] := '{}'; out text;
begin
  if b is null and m is null then return null; end if;
  out := coalesce(b, '') || case when b is not null and m is not null then ' - ' else '' end || coalesce(m, '');
  if c is not null then inner_ := inner_ || c; end if;
  if l is not null then inner_ := inner_ || (case when l ~ '^[0-9]+(\.[0-9]+)?$' then l || 'mm' else l end); end if;
  if cardinality(inner_) > 0 then out := out || ' (' || array_to_string(inner_, ', ') || ')'; end if;
  return out;
end $$;

create or replace function tfd_name_fill() returns trigger language plpgsql as $$
begin
  new.name := tfd_product_name(new.brand, new.model, new.color_name, new.color_code, new.lens_size);
  return new;
end $$;

drop trigger if exists products_name on products;
create trigger products_name before insert or update of brand, model, color_name, color_code, lens_size, name on products for each row execute function tfd_name_fill();
drop trigger if exists receipt_lines_name on receipt_lines;
create trigger receipt_lines_name before insert or update of brand, model, color_name, color_code, lens_size, name on receipt_lines for each row execute function tfd_name_fill();

-- existing rows get the formula too (products keep a name only if they have a brand or model)
update products set name = tfd_product_name(brand, model, color_name, color_code, lens_size) where name is distinct from tfd_product_name(brand, model, color_name, color_code, lens_size) and (brand is not null or model is not null);
update receipt_lines set name = tfd_product_name(brand, model, color_name, color_code, lens_size) where name is distinct from tfd_product_name(brand, model, color_name, color_code, lens_size);
