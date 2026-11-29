// End-to-end: Ledger tab (cash, inventory value, where we stand; add/edit entries) and logging a return (restock), Dashboard Refunds tile. Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const LOG = path.join(OUT, 'ledger.log'); fs.writeFileSync(LOG, '');
const log = m => fs.appendFileSync(LOG, m + '\n');
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); log('ok - ' + m); };
(async () => {
  const browser = await chromium.launch();
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 }, acceptDownloads: true })).newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.message)); page.on('dialog', d => d.accept('test reason'));
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');
  ok((await page.textContent('.tabs')).includes('Ledger'), 'Ledger tab for admins');
  await page.evaluate(() => server('POST', '/api/users', { name: 'Ally', login: 'ally', password: 'password123', role: 'streamer' }));
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'platform.tiktok', p_value: { label: 'TikTok', pct_sale_bp: 600, pct_ship_bp: 600, fixed_cents: 0, typical_ship_cents: 800 }, p_effective_from: null, p_reason: 'test' }));
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'inventory', p_value: { required_fields: ['received_qty'], show_suggest_max_units: 5, show_suggest_min_shows: 8, low_stock_default: 2 }, p_effective_from: null, p_reason: 'test' }));
  await page.evaluate(() => rpc('tfd_split_update', { p_whatnot_pct: 0, p_tiktok_pct: 100, p_reason: 'test' }));
  const sid = await page.evaluate(async () => {
    const id = await rpc('tfd_receipt_create', { p_supplier: 'Designer Eyes', p_invoice_no: 'L-1', p_date: '2026-11-28', p_lines: [{ brand: 'Ray-Ban', model: 'RB1', upc: '8001', color_name: 'Black', lens_size: '50', received_qty: 4, invoiced_qty: 4, unit_cost_cents: 5000, bin_code: 'Q-01' }], p_source_file: null });
    await rpc('tfd_receipt_confirm', { p_id: id });
    const ppl = await rpc('tfd_lineup_options', {});
    const ally = ppl.people.find(p => p.name === 'Ally').id;
    const s = await rpc('tfd_show_save', { p_id: null, p: { type: 'live', platform: 'tiktok', name: 'Ledger test', people: [{ profile_id: ally, role: 'streamer', hourly_cents: 3000, commission_bp: 100 }] } });
    await rpc('tfd_scan', { p_show: s, p_sku: '100001' });
    await rpc('tfd_show_end', { p_show: s, p_confirm: 'SHOW OVER' });
    await rpc('tfd_show_import', { p_show: s, p_file_name: 'x.csv', p_file_path: null, p_rows: [{ line: 1, order_id: 'LEDG-77', product_name: 'Part 1', part: 1, pull_no: 1, sale_cents: 12000, ship_cents: 700, tracking: 'TL1', package_key: 'TL1', buyer: 'ledgerbuyer', ship_name: 'Lee Dger' }] });
    const end = new Date(); await rpc('tfd_show_hours_save', { p_show: s, p_start: new Date(end - 3600e3).toISOString(), p_end: end.toISOString(), p_shifts: [] });
    await rpc('tfd_show_finalize', { p_show: s });
    const q = await rpc('tfd_pack_queue', {}); await rpc('tfd_pack_bulk', { p_ids: q.packages.map(p => p.id) });
    return s;
  });
  await page.goto(BASE + '/#ledger'); await page.waitForSelector('#ladd');
  const stats = async () => (await page.innerText('.grid.stats')).replace(/\s+/g, ' ');
  ok((await stats()).includes('Cash $0.00') && (await stats()).includes('Inventory value $150.00'), 'starts at $0 cash, $150 inventory (3 left × $50): ' + await stats());
  // add: inventory $200 out, payout $90 in
  await page.click('#ladd'); await page.click('#ld button[data-v="out"]'); await page.selectOption('#lc', 'Inventory'); await page.fill('#lam', '200'); await page.fill('#lds', 'First pallet'); await page.click('#lsv');
  await page.waitForSelector('#lsv', { state: 'detached' }); await page.waitForTimeout(400);
  await page.click('#ladd'); await page.click('#ld button[data-v="in"]'); await page.selectOption('#lc', 'Platform payout'); await page.fill('#lam', '90'); await page.fill('#lds', 'TikTok payout'); await page.click('#lsv');
  await page.waitForSelector('#lsv', { state: 'detached' }); await page.waitForTimeout(400);
  ok((await stats()).includes('Cash -$110.00') || (await stats()).includes('Cash −$110.00'), 'cash = 90 − 200 = −110: ' + await stats());
  ok((await stats()).includes('Where we stand $40.00'), 'where we stand = −110 + 150 = 40');
  // log a return (restock)
  await page.click('#lret'); await page.fill('#rq', 'LEDG'); await page.click('#rgo'); await page.waitForSelector('[data-pick]');
  await page.click('[data-pick]'); await page.click('#rdisp button[data-v="restock"]'); await page.click('#ry'); await page.waitForSelector('#ry', { state: 'detached' }); await page.waitForTimeout(600);
  const body = (await page.innerText('#main')).replace(/\s+/g, ' ');
  ok(body.includes('Refunds $120.00') && body.includes('tracking'), 'refund line tracked ($120)');
  ok((await stats()).includes('Cash -$110.00') || (await stats()).includes('Cash −$110.00'), 'refund doesn\'t change cash');
  ok((await stats()).includes('Inventory value $200.00'), 'restocked unit back in inventory value ($200)');
  // Dashboard refunds tile
  await page.goto(BASE + '/#dashboard'); await page.waitForSelector('.tile');
  ok((await page.innerText('#main')).replace(/\s+/g, ' ').includes('Refunds 1 · $120.00'), 'Dashboard Refunds tile: 1 · $120');
  // edit an entry, undo the return
  await page.goto(BASE + '/#ledger'); await page.waitForSelector('[data-le]');
  await page.locator('tr', { hasText: 'First pallet' }).locator('[data-le]').click(); await page.fill('#lam', '250'); await page.click('#lsv'); await page.waitForSelector('#lsv', { state: 'detached' }); await page.waitForTimeout(400);
  ok((await stats()).includes('$160.00'), 'edit: cash now −160');
  await page.click('[data-ru]'); await page.fill('#ur', 'test'); await page.click('#uy'); await page.waitForSelector('#uy', { state: 'detached' }); await page.waitForTimeout(400);
  ok(!(await page.textContent('#main')).includes('Return: order'), 'return undone: refund line gone');
  const [dl] = await Promise.all([page.waitForEvent('download'), page.click('#lexp')]);
  ok(fs.readFileSync(await dl.path(), 'utf8').includes('First pallet'), 'CSV export');
  ok(errs.length === 0, 'no page errors ' + errs.join(' | '));
  log('LEDGER E2E PASSED'); await browser.close(); process.exit(0);
})().catch(e => { log(e.message); process.exit(1); });
