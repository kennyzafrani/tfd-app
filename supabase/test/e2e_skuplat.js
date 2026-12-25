// End-to-end: Stock shows each product's Whatnot / TikTok / Unassigned units, and a product's units can be moved from its row
// or from its page. Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const LOG = path.join(OUT, 'skuplat.log'); fs.writeFileSync(LOG, '');
const log = m => fs.appendFileSync(LOG, m + '\n');
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); log('ok - ' + m); };
(async () => {
  const browser = await chromium.launch();
  const page = await (await browser.newContext({ viewport: { width: 1440, height: 900 }, deviceScaleFactor: 2 })).newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.stack)); page.on('dialog', d => d.accept());
  const shot = async n => { if (process.env.SHOTS) await page.screenshot({ path: path.join(process.env.SHOTS, n + '.png') }); };
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');
  await page.evaluate(async () => {
    await server('POST', '/api/users', { name: 'Ally', login: 'ally', password: 'password123', role: 'streamer' });
    await rpc('tfd_set_setting', { p_key: 'platform.tiktok', p_value: { label: 'TikTok', pct_sale_bp: 600, pct_ship_bp: 600, fixed_cents: 0, typical_ship_cents: 800 }, p_effective_from: null, p_reason: 'test' });
    await rpc('tfd_set_setting', { p_key: 'inventory', p_value: { required_fields: ['received_qty'], show_suggest_max_units: 5, show_suggest_min_shows: 8, low_stock_default: 2 }, p_effective_from: null, p_reason: 'test' });
    await rpc('tfd_extra_set', { p_to: 'unassigned', p_reason: 'test' });
    await rpc('tfd_split_update', { p_whatnot_pct: 0, p_tiktok_pct: 0, p_reason: 'everything starts Unassigned' });
    const l = (brand, model, upc, q) => ({ brand, model, color_name: 'Black', lens_size: '52', upc, received_qty: q, invoiced_qty: q, unit_cost_cents: 5000, bin_code: 'Q-01' });
    const id = await rpc('tfd_receipt_create', { p_supplier: 'Test Supplier', p_invoice_no: 'S-1', p_date: '2026-12-24', p_source_file: null,
      p_lines: [l('Tom Ford', 'TF100', '9001', 6), l('Tom Ford', 'TF200', '9002', 1), l('Prada', 'PR10', '9003', 4)] });
    await rpc('tfd_receipt_confirm', { p_id: id });
  });
  const row = sku => page.evaluate(k => ['whatnot', 'tiktok', 'unassigned'].map(p => document.querySelector(`#stbl tr[data-sku="${k}"] [data-p="${p}"]`).textContent).join('/'), sku);
  const until = (sku, v) => page.waitForFunction(([k, v]) => ['whatnot', 'tiktok', 'unassigned'].map(p => document.querySelector(`#stbl tr[data-sku="${k}"] [data-p="${p}"]`)?.textContent).join('/') === v, [sku, v]);
  await page.goto(BASE + '/#inventory/stock'); await page.waitForSelector('#stbl tr[data-sku]');
  ok(await row('100001') === '0/0/6' && await row('100002') === '0/0/1', 'Stock shows every unit in Unassigned');
  // Move from the row: exact counts
  await page.click('[data-mv="100001"]'); await page.waitForSelector('[data-pb="whatnot"]');
  ok(await page.locator('.modal').count() === 1, 'Move opens only the move window, not the product page');
  ok(await page.isDisabled('[data-pbs]'), 'nothing to save yet');
  await page.fill('[data-pb="whatnot"]', '9'); ok(await page.isDisabled('[data-pbs]') && (await page.textContent('[data-pbe]')).includes('Only 6'), 'more than on hand is refused');
  await page.fill('[data-pb="whatnot"]', '3'); await page.fill('[data-pb="tiktok"]', '2'); ok((await page.textContent('[data-pbu]')) === '1', 'Unassigned works itself out');
  await shot('move'); await page.click('[data-pbs]'); await until('100001', '3/2/1'); ok(true, 'moved from the row: 3 / 2 / 1');
  // one-off: put all on Whatnot
  await page.click('[data-mv="100002"]'); await page.click('[data-pball="whatnot"]'); await page.click('[data-pbs]'); await until('100002', '1/0/0'); ok(true, 'a one-off sent to Whatnot');
  // filter
  await page.selectOption('#splat', 'unassigned'); ok(await page.locator('#stbl tr[data-sku]').count() === 2, 'filter: has Unassigned units');
  await page.selectOption('#splat', 'whatnot'); ok(await page.locator('#stbl tr[data-sku]').count() === 2 && await page.locator('#stbl tr[data-sku="100003"]').count() === 0, 'filter: has units on Whatnot');
  await page.selectOption('#splat', ''); await shot('stock');
  // product page: save keeps it open and keeps unsaved edits
  await page.click('#stbl tr[data-sku="100003"] td.mono'); await page.waitForSelector('#pplat [data-pb]');
  await page.fill('#pr', '199'); await page.click('#pplat [data-pball="tiktok"]'); await page.click('#pplat [data-pbs]'); await until('100003', '0/4/0');
  await page.waitForFunction(() => document.querySelector('#pplat [data-pb="tiktok"]').value === '4' && document.querySelector('#pplat [data-pbs]').disabled);
  ok(await page.inputValue('#pr') === '199', 'moved from the product page; it stays open with unsaved edits');
  await shot('product'); await page.click('.modal [data-close]');
  // a live TikTok show holding units: they can't be moved off TikTok
  await page.goto(BASE + '/#shows/new'); await page.waitForSelector('#smode'); await page.click('#addp'); await page.click('#sv'); await page.waitForSelector('#scan');
  await page.fill('#scan', '100003'); await page.press('#scan', 'Enter'); await page.waitForTimeout(500);
  await page.waitForFunction(() => document.querySelector('#sync').textContent === 'All saved');
  await page.goto(BASE + '/#inventory/stock'); await page.waitForSelector('#stbl tr[data-sku]');
  await page.click('[data-mv="100003"]'); await page.waitForSelector('[data-pball]');
  ok((await page.textContent('#mvbox')).includes('holding 1'), 'says a show is holding 1');
  await page.fill('[data-pb="tiktok"]', '0'); await page.click('[data-pbs]'); await page.waitForFunction(() => document.querySelector('[data-pbe]').textContent.includes('holding 1')); ok(true, 'held unit refused');
  await page.click('[data-pball="whatnot"]'); ok(await page.inputValue('[data-pb="whatnot"]') === '3' && await page.inputValue('[data-pb="tiktok"]') === '1', '"All on Whatnot" leaves the held unit on TikTok');
  await page.click('[data-pbs]'); await until('100003', '3/1/0'); ok(true, 'the other 3 moved');
  // no lists anywhere: what's assigned to a platform decides what its shows can run
  ok(!(await page.locator('#main a, #main button', { hasText: /^Lists$/ }).count()) && !(await page.locator('#exl').count()), 'Inventory has no Lists tab or list picker');
  await page.click('.modal [data-close]').catch(() => {});
  await page.click('#exw'); await page.waitForSelector('#xg');
  ok((await page.textContent('.modal')).includes('3 SKU(s), 7 unit(s) from Whatnot inventory'), 'Whatnot export = the units on Whatnot (3 + 1 + 3)'); await page.click('.modal [data-close]');
  await page.evaluate(() => rpc('tfd_split_set', { p_sku: '100001', p_whatnot: 3, p_tiktok: 0, p_reason: null }));
  await page.goto(BASE + '/#shows/new'); await page.waitForSelector('#smode');
  ok(!(await page.locator('#li').count()) && !/\blists?\b/i.test((await page.textContent('#smode ~ *')) || ''), 'New show does not ask for a list'); await shot('new-show');
  await page.goto(BASE + '/#shows'); await page.waitForSelector('[data-show]'); await page.click('[data-show] b'); await page.waitForSelector('#scan');
  await page.fill('#scan', '100001'); await page.press('#scan', 'Enter'); await page.waitForFunction(() => document.querySelector('#main').textContent.includes('None left in the TikTok inventory'));
  ok(true, 'a product with nothing on TikTok (3 Whatnot, 3 Unassigned) is refused on a TikTok show');
  ok(errs.length === 0, 'no page errors ' + errs.join(' | '));
  log('SKUPLAT E2E PASSED'); await browser.close(); process.exit(0);
})().catch(e => { log(e.message); process.exit(1); });
