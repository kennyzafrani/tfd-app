-- TFD receiving rehearsal (synthetic data only). Safe to run on live:
-- everything happens inside ONE statement that always ends with an error, so Postgres throws every change away.
-- The "error" message IS the report (REHEARSAL REPORT: {...}). Sequences still advance: reset them afterwards.
begin;
do $rehearsal$
declare
  rep jsonb := '[]';            -- one entry per step
  lot1 bigint; lot2 bigint; lot3 bigint; r jsonb; x jsonb; ln record; n int; msg text; sku_a text; sku_c text;
  claude text := '00000000-0000-4000-8000-00000000c1de';
begin
  -- sign in as Claude (works on live: request.jwt.claims; and on the local stub: request.jwt.claim.sub)
  perform set_config('request.jwt.claims', json_build_object('sub', claude, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', claude, true);

  -- 0. starting state (read-only)
  rep := rep || jsonb_build_object('step', '0 start', 'products', (select count(*) from products), 'lots', (select count(*) from receipts),
    'bins', (select count(*) from bins), 'bin_sample', (select jsonb_agg(code) from (select code from bins order by id limit 6) b), 'claude_profile', (select jsonb_build_object('role', role, 'active', active) from profiles where auth_id = claude::uuid),
    'required_fields', tfd_get_setting('inventory')->'required_fields', 'split', tfd_split_pct(),
    'whatnot_fees', tfd_get_setting('platform.whatnot'), 'tiktok_fees', tfd_get_setting('platform.tiktok'),
    'pricing', tfd_get_setting('pricing'), 'live', jsonb_build_object('whatnot', tfd_platform_live('whatnot'), 'tiktok', tfd_platform_live('tiktok')));

  execute 'set local role authenticated';   -- from here on: exactly what the website / Claude can do

  -- 1. receiver's sheet as filled (Brand, UPC, Model #, Received Qty, Bin) uploaded as a draft
  lot1 := tfd_receipt_create('REHEARSAL Supplier', 'RH-TEST-1', current_date, $j$[
    {"brand":"Rehearsal Brand","upc":"990000000011","model":"RB-100","received_qty":4},
    {"brand":"rehearsal brand","upc":"990000000028","model":"RB-200","received_qty":2},
    {"brand":"Rehearsal Brand","upc":"990000000035","model":"RB-300","received_qty":2},
    {"brand":"Rehearsal Brand","upc":"990000000042","model":"RB-400","received_qty":0},
    {"brand":"Rehearsal Brand","upc":"990000000059","model":"RB-500","received_qty":1},
    {"brand":"Rehearsal Brand","upc":"990000000066","model":"RB-600","received_qty":3,"bin_code":"RH-ZZ-99"}]$j$::jsonb, 'rehearsal.xlsx');
  rep := rep || jsonb_build_object('step', '1 draft from receiver sheet', 'lot', lot1, 'issues', (tfd_receipt(lot1)->'issues'));

  -- 2. Claude cleans it from the "invoice": fixes spelling, fills cost, invoiced qty, color, size, retail; Edit a column for weight + category.
  --    Row 5 (RB-500) is NOT on the invoice (substitution): cost left blank on purpose.
  for ln in select * from (values
      (1,'Rehearsal Brand','RB-100','C01','Black',52,4,5000,18000),
      (2,'Rehearsal Brand','RB-200','C02','Tortoise',54,3,4200,15000),
      (3,'Rehearsal Brand','RB-300','C03','Gold',56,1,6100,21000),
      (4,'Rehearsal Brand','RB-400','C04','Silver',50,2,3900,14000),
      (5,'Rehearsal Brand','RB-500','C05','Blue',53,null,null,null),
      (6,'Rehearsal Brand','RB-600','C06','Green',55,3,4700,16000)) v(no,b,m,cc,cn,sz,inv,cost,retail) loop
    x := (select e from jsonb_array_elements(tfd_receipt(lot1)->'lines') e where (e->>'line_no')::int = ln.no);
    perform tfd_receipt_line_save(lot1, (x->>'id')::bigint, jsonb_build_object('brand', ln.b, 'model', ln.m, 'color_code', ln.cc, 'color_name', ln.cn,
      'lens_size', ln.sz::text, 'upc', x->>'upc', 'received_qty', x->>'received_qty', 'invoiced_qty', ln.inv, 'unit_cost_cents', ln.cost,
      'retail_cents', ln.retail, 'bin_code', x->>'bin_code'));
  end loop;
  perform tfd_receipt_column_set(lot1, 'weight_oz', '16');
  perform tfd_receipt_column_set(lot1, 'category', 'Bags & Accessories');
  perform tfd_receipt_column_set(lot1, 'subcategory', 'Sunglasses');
  perform tfd_lot_match_all(lot1);
  r := tfd_receipt(lot1);
  rep := rep || jsonb_build_object('step', '2 cleaned from invoice', 'issues', r->'issues',
    'names', (select jsonb_agg(e->>'name' order by (e->>'line_no')::int) from jsonb_array_elements(r->'lines') e),
    'status', (select jsonb_agg(e->'check'->>'status' order by (e->>'line_no')::int) from jsonb_array_elements(r->'lines') e),
    'list', (select x2 from jsonb_array_elements(tfd_receipts()) x2 where (x2->>'id')::bigint = lot1));

  -- 3. confirm must be blocked while there are issues
  begin perform tfd_receipt_confirm(lot1); msg := 'NOT BLOCKED';
  exception when others then msg := sqlerrm; end;
  rep := rep || jsonb_build_object('step', '3 confirm with issues', 'result', msg);

  -- 4. Kenny's answers (simulated): bin RH-ZZ-99 created first; substitute RB-500 cost entered as 4800
  begin perform tfd_bin_create('RH-ZZ-99', 'rehearsal bin'); msg := 'ok'; exception when others then msg := sqlerrm; end;
  x := (select e from jsonb_array_elements(tfd_receipt(lot1)->'lines') e where (e->>'line_no')::int = 5);
  perform tfd_receipt_line_save(lot1, (x->>'id')::bigint, (x - 'check') || jsonb_build_object('unit_cost_cents', 4800, 'retail_cents', 17000));
  rep := rep || jsonb_build_object('step', '4a after bin + substitute cost', 'bin_create', msg, 'issues', (tfd_receipt(lot1)->'issues'));
  -- anything still required by this database's Settings (e.g. bin / image) gets a stand-in so the rehearsal can go on
  perform tfd_receipt_column_set(lot1, 'bin_code', 'RH-ZZ-99', true);
  perform tfd_receipt_column_set(lot1, 'image_url', 'https://example.invalid/rehearsal.jpg', true);
  rep := rep || jsonb_build_object('step', '4b after stand-in bin + image', 'issues', (tfd_receipt(lot1)->'issues'));

  -- 5. "post it": confirm
  begin r := tfd_receipt_confirm(lot1); msg := 'ok'; exception when others then msg := sqlerrm; r := null; end;
  rep := rep || jsonb_build_object('step', '5 confirm', 'msg', msg, 'result', r);
  if r is null then raise exception 'REHEARSAL REPORT: %', rep::text; end if;
  sku_a := (select e->>'result_sku' from jsonb_array_elements(tfd_receipt(lot1)->'lines') e where (e->>'line_no')::int = 1);
  sku_c := (select e->>'result_sku' from jsonb_array_elements(tfd_receipt(lot1)->'lines') e where (e->>'line_no')::int = 3);

  -- 6. platform split after confirm + lot report (what the streamer sees) + inventory value
  r := tfd_split_data();
  rep := rep || jsonb_build_object('step', '6 split + report', 'pct', r->'pct',
    'split', (select jsonb_agg(jsonb_build_object('sku', e->>'sku', 'on_hand', e->'on_hand', 'W', e->'whatnot', 'T', e->'tiktok', 'U', e->'unassigned')) from jsonb_array_elements(r->'rows') e),
    'lot_report', (select jsonb_agg(jsonb_build_object('sku', e->>'sku', 'name', e->>'name', 'received', e->'received', 'floor_tiktok', e->'floor_tiktok', 'floor_whatnot', e->'floor_whatnot',
        'has_cost_key', (e ? 'cost_cents') or (e ? 'unit_cost_cents'))) from jsonb_array_elements(tfd_lot_report(lot1)->'items') e),
    'inventory_value', tfd_inventory_value());

  -- 7. second lot: receiver sheet restocks RB-100 (same UPC) at a new cost + a UPC that clashes with RB-300's details
  lot2 := tfd_receipt_create('REHEARSAL Supplier', 'RH-TEST-2', current_date, $j$[
    {"brand":"Rehearsal Brand","upc":"990000000011","received_qty":2,"invoiced_qty":2,"unit_cost_cents":5500},
    {"brand":"Rehearsal Brand","upc":"990000000028","model":"RB-300","color_code":"C03","lens_size":"56","received_qty":1,"invoiced_qty":1,"unit_cost_cents":6100}]$j$::jsonb, 'rehearsal2.xlsx');
  r := tfd_lot_match_all(lot2);
  x := tfd_receipt(lot2);
  rep := rep || jsonb_build_object('step', '7 restock draft', 'match_all', r, 'issues', x->'issues',
    'status', (select jsonb_agg(e->'check'->>'status' order by (e->>'line_no')::int) from jsonb_array_elements(x->'lines') e));
  -- drop the clash row (Kenny would decide), confirm the restock
  perform tfd_receipt_line_delete(lot2, (select (e->>'id')::bigint from jsonb_array_elements(x->'lines') e where (e->>'line_no')::int = 2));
  begin r := tfd_receipt_confirm(lot2); msg := 'ok'; exception when others then msg := sqlerrm; r := null; end;
  rep := rep || jsonb_build_object('step', '8 restock confirmed', 'msg', msg, 'result', r, 'split_A', (select e from jsonb_array_elements(tfd_split_data()->'rows') e where e->>'sku' = sku_a),
    'report_A', (select e from jsonb_array_elements(tfd_lot_report(lot2)->'items') e where e->>'sku' = sku_a));

  -- 9. undo lot 2 (unconfirm), then discard it
  begin r := tfd_lot_unconfirm(lot2, 'rehearsal undo'); msg := 'ok'; exception when others then msg := sqlerrm; r := null; end;
  rep := rep || jsonb_build_object('step', '9 unconfirm', 'msg', msg, 'result', r, 'split_A', (select e from jsonb_array_elements(tfd_split_data()->'rows') e where e->>'sku' = sku_a));
  begin r := tfd_lot_delete(array[lot2], 'rehearsal delete'); msg := r::text; exception when others then msg := sqlerrm; end;
  rep := rep || jsonb_build_object('step', '9b delete lot', 'msg', msg);

  -- 10. guards: duplicate lot (same supplier+invoice), double confirm, negative qty
  begin lot3 := tfd_receipt_create('REHEARSAL Supplier', 'RH-TEST-1', current_date, '[]'); msg := 'allowed (lot ' || lot3 || ')';
  exception when others then msg := sqlerrm; end;
  rep := rep || jsonb_build_object('step', '10a same invoice twice', 'result', msg);
  begin perform tfd_receipt_confirm(lot1); msg := 'NOT BLOCKED'; exception when others then msg := sqlerrm; end;
  rep := rep || jsonb_build_object('step', '10b confirm twice', 'result', msg);
  begin lot3 := tfd_receipt_create('REHEARSAL Supplier', 'RH-TEST-3', current_date, '[{"brand":"Rehearsal Brand","model":"RB-900","color_code":"C9","lens_size":"50","received_qty":-2,"unit_cost_cents":100}]');
    msg := 'created; issues=' || (tfd_receipt(lot3)->'issues')::text;
  exception when others then msg := sqlerrm; end;
  rep := rep || jsonb_build_object('step', '10c negative qty', 'result', msg);

  -- 11. what got logged as Claude
  execute 'reset role';
  rep := rep || jsonb_build_object('step', '11 activity log', 'rows', (select jsonb_agg(jsonb_build_object('actor', actor, 'action', action, 'summary', left(summary, 120)) order by id)
    from activity_log where tx = txid_current()));

  raise exception 'REHEARSAL REPORT: %', rep::text;
end $rehearsal$;
rollback;
