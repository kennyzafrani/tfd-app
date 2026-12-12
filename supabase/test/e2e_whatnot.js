// End-to-end: Whatnot launch flow. Whatnot listings show (scan = look-up only), Framedrop Bundles (start / scan / close),
// Whatnot CSV with a bundle line + a listing sold by SKU, finalize, package of one buyer.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const H = JSON.parse(fs.readFileSync(path.join(OUT, 'headers.json'), 'utf8'));
const shot = (page, n) => page.screenshot({ path: path.join(OUT, n + '.png'), fullPage: true });
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); console.log('ok -', m); };
const q = v => /[",\n]/.test(String(v)) ? '"' + String(v).replace(/"/g, '""') + '"' : String(v);
const csvOf = (head, rows) => '﻿' + [head, ...rows.map(r => head.map(h => r[h] ?? ''))].map(r => r.map(q).join(',')).join('\r\n');
const utcWN = d => d.toISOString().replace('T', ' ').slice(0, 23);

(async () => {
  const browser = await chromium.launch();
  const ctx = await browser.newContext({ viewport: { width: 1400, height: 900 } });
  const page = await ctx.newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.message));
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');
  await page.evaluate(() => server('POST', '/api/users', { name: 'Miri', login: 'miri', password: 'password123', role: 'streamer' }));
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'platform.whatnot', p_value: { label: 'Whatnot', pct_sale_bp: 490, pct_ship_bp: 0, fixed_cents: 30, typical_ship_cents: 800 }, p_effective_from: null, p_reason: 'test' }));
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'inventory', p_value: { required_fields: ['received_qty'], show_suggest_max_units: 5, show_suggest_min_shows: 8, low_stock_default: 2 }, p_effective_from: null, p_reason: 'test' }));
  await page.evaluate(() => rpc('tfd_split_update', { p_whatnot_pct: 100, p_tiktok_pct: 0, p_reason: 'test: all stock to Whatnot' }));
  const lot = path.join(OUT, 'lot.csv');
  fs.writeFileSync(lot, 'Supplier,Invoice #,Date,Brand,Model #,Color Code,Lens Size,UPC,Product Name,Color Name,Invoiced Qty,Received Qty,Unit Cost,Retail Price,Weight (oz),Category,Subcategory,Specs,Image URL,Bin\r\n' + [
    'Designer Eyes,INV-9,2026-12-01,Ray-Ban,RB3025,001,58,8053672000001,,Gold/Green,4,4,40.00,100.00,1.5,Bags & Accessories,Sunglasses,,,Q-01',
    'Designer Eyes,INV-9,2026-12-01,Gucci,GG0061S,001,56,889652000003,,Black/Grey,4,4,60.00,200.00,1.3,Bags & Accessories,Sunglasses,,,Q-03',
    'Designer Eyes,INV-9,2026-12-01,Prada,PR17WS,1AB,49,8056597000009,,Black,5,5,30.00,100.00,1.2,Bags & Accessories,Sunglasses,,,Q-05'].join('\r\n'));
  await page.goto(BASE + '/#inventory/lots'); await page.waitForSelector('#newr'); await page.click('#newr'); await page.setInputFiles('#rf', lot); await page.click('#rgo');
  await page.waitForSelector('#confirm:not([disabled])'); await page.click('#confirm'); await page.click('#cy'); await page.waitForSelector('text=Confirmed');
  const skus = await page.evaluate(() => rpc('tfd_stock').then(r => Object.fromEntries(r.map(x => [x.brand, x.sku]))));
  const RB = skus['Ray-Ban'], GU = skus['Gucci'], PR = skus['Prada'];
  ok(RB && GU && PR, `SKUs ${RB} ${GU} ${PR}`);

  // ---- setup: Listed is hidden on TikTok, shown as "Whatnot listings" on Whatnot
  await page.goto(BASE + '/#shows/new'); await page.waitForSelector('#ty');
  ok(!(await page.isVisible('#ty button[data-v="listed"]')), 'TikTok: no listed show type');
  await page.click('#pl button[data-v="whatnot"]');
  ok((await page.textContent('#ty button[data-v="listed"]')) === 'Whatnot listings', 'Whatnot: "Whatnot listings" type shown');
  await page.click('#ty button[data-v="listed"]');
  await page.click('#pl button[data-v="tiktok"]');
  ok(!(await page.isVisible('#ty button[data-v="listed"]')) && (await page.getAttribute('#ty button[data-v="live"]', 'class')).includes('on'), 'switching back to TikTok resets to live mapping');
  await page.click('#pl button[data-v="whatnot"]'); await page.click('#ty button[data-v="listed"]');
  await page.click('#addp'); await page.fill('#nm', 'WN launch'); await page.click('#sv');
  await page.waitForTimeout(1500); if (!(await page.$('#scan'))) { await shot(page, 'w0-save'); throw new Error('save failed: ' + (await page.textContent('#se').catch(() => '?')) + ' | ' + (await page.textContent('main')).slice(0, 300)); }
  ok(!(await page.$('#wm')) && !!(await page.$('#bd')), 'live screen: no Record win, has Start bundle');

  const scan = async sku => { await page.fill('#scan', sku); await page.press('#scan', 'Enter'); await page.waitForTimeout(700); };
  // look-up only
  await scan(PR);
  { const cd = await page.textContent('#card'), pl = await page.textContent('#pl'), mg = await page.textContent('#msg'); ok(cd.includes('FLOOR') && !pl.includes('Bundle') && !/#\d/.test(pl), 'scan on a Whatnot listings show is a look-up only: ' + JSON.stringify([cd.slice(0, 120), pl.slice(0, 120), mg])); }
  // bundle #1: two frames
  await page.click('#bd'); await page.waitForSelector('#bbar .note');
  ok((await page.textContent('#bd')) === 'Close bundle #1', 'bundle #1 open');
  await scan(RB); await scan(GU);
  ok((await page.textContent('#bbar')).includes('2 frame') && /bundle floor \$\d+/.test(await page.textContent('#bbar')), 'banner: 2 frames + combined bundle floor: ' + await page.textContent('#bbar'));
  ok((await page.textContent('#pl')).includes('Bundle #1 · 2') && (await page.textContent('#pl')).includes('Bundle #1 · 1'), 'pull list shows bundle frames');
  await shot(page, 'w1-bundle-open');
  // a third scan, then Undo
  await scan(PR);
  await page.click('#un'); ok((await page.textContent('.modal')).includes('Bundle #1 · frame 3'), 'undo names the bundle frame'); await page.click('#ay'); await page.waitForTimeout(600);
  ok((await page.textContent('#bbar')).includes('2 frame'), 'undo took the frame back out');
  await page.click('#bd'); await page.waitForTimeout(600);
  ok((await page.textContent('#msg')).includes('closed with 2 frame'), 'bundle #1 closed');
  // empty bundle reuses its number
  await page.click('#bd'); await page.waitForTimeout(500); await page.click('#bd'); await page.waitForTimeout(500);
  ok((await page.textContent('#msg')).includes('empty'), 'empty bundle dropped');
  await page.click('#bd'); await page.waitForTimeout(500);
  ok((await page.textContent('#bd')) === 'Close bundle #2', 'number reused (#2)');
  await scan(PR);
  await page.click('#bd'); await page.waitForTimeout(500);   // bundle #2 = 1 frame, never sold -> released
  await scan(PR);
  ok(!(await page.textContent('#bbar')).trim(), 'after closing, scans are look-ups again');
  await shot(page, 'w2-live');

  // ---- conclude + import
  await page.click('#end'); await page.click('#ey'); await page.waitForSelector('#cgo');
  const wn = o => ({ order_id: o.id, order_numeric_id: '1', buyer_username: o.buyer, product_name: o.name, product_description: '', product_quantity: '1', original_item_price: o.price,
    placed_at: utcWN(new Date(Date.now() + 60000)), cancelled_or_failed: '', bundled: 'False', tracking_code: o.trk, shipment_id: 'S' + o.trk,
    shipping_address: 'Test Buyer, 1 Main St, Town, NY, 10001, US', postal_code: '10001', sku: o.sku || '', cost_per_item: '', total_cost: '' });
  const f = path.join(OUT, 'whatnot-launch.csv');
  fs.writeFileSync(f, csvOf(H.whatnot, [wn({ id: 'B1', name: 'Framedrop Bundle #1', price: '90.0', trk: '9500', buyer: 'bb' }),
    wn({ id: 'L1', name: 'Prada PR17WS Black', price: '50.0', trk: '9500', buyer: 'bb', sku: PR })]));
  await page.setInputFiles('#cf', f); await page.click('#cgo'); await page.waitForSelector('#otab');
  const st = await page.textContent('#imp .stats');
  ok(/Matched\s*3/.test(st) && /Need a match\s*0/.test(st), 'bundle line = 2 frames + 1 listing by SKU = 3 matched: ' + st.replace(/\s+/g, ' '));
  await page.click('#otab button[data-v="matched"]'); await page.waitForTimeout(300);
  const tab = await page.textContent('#imp');
  const brow = await page.locator('#olist tr', { hasText: 'Framedrop Bundle #1 ·' }).textContent();
  ok(await page.locator('#olist tr', { hasText: 'Framedrop Bundle #1 ·' }).count() === 1, 'bundle shows as ONE row');
  ok(brow.includes('2 frames') && brow.includes('$90.00') && brow.includes('$100.00'), 'bundle row: sold $90, combined cost $100: ' + brow.replace(/\s+/g, ' '));
  ok(brow.includes('below floor'), 'bundle below its combined floor is flagged');
  ok((await page.textContent('#otab')).includes('Below floor (1)'), 'below floor counts the bundle once');
  await shot(page, 'w3-review');
  // hours + finalize
  const dd = (await page.inputValue('#sst')).slice(0, 10), stt = dd + 'T10:00', en = dd + 'T12:00';
  await page.fill('#sst', stt); await page.fill('#sen', en);
  while (await page.locator('#hrs [data-rm]').count() > 1) { await page.locator('#hrs [data-rm]').last().click(); }
  const ins = page.locator('#hrs input[type="datetime-local"]'); await ins.nth(0).fill(stt); await ins.nth(1).fill(en);
  await page.click('#hs'); await page.waitForTimeout(900);
  await page.waitForSelector('#fz:not([disabled])'); await page.click('#fz'); await page.click('#fy'); await page.waitForSelector('#unf');
  const sid = Number(page.url().match(/shows\/(\d+)/)[1]);
  const rv = await page.evaluate(id => rpc('tfd_show_review', { p_show: id }), sid);
  ok(rv.totals.sales_cents === 14000 && rv.totals.units === 3, 'sales $140 over 3 frames: ' + JSON.stringify([rv.totals.sales_cents, rv.totals.units]));
  ok(rv.totals.fees_cents === Math.round(14000 * 0.049) + 60, 'Whatnot fees: 4.9% of $140 + $0.30 twice (bundle once, listing once) = ' + rv.totals.fees_cents);
  const oh = await page.evaluate(s => rpc('tfd_stock').then(r => r.find(x => x.sku === s).on_hand), PR);
  ok(oh === 4, 'Prada on hand 5 -> 4 (bundle #2 frame released, listing sold)');
  ok(!errs.length, 'no page errors ' + errs.join(' | '));
  console.log('E2E WHATNOT PASSED');
  await browser.close();
})().catch(e => { console.error(e); process.exit(1); });
