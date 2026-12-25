// End-to-end: long tables draw as you scroll but search / select-all use every row; a page already opened shows its last copy (not clickable)
// until the fresh one is in; opening the app again doesn't wait for its settings. Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const BASE = 'http://localhost:8899'; const LOG = path.join(__dirname, 'speed.log'); fs.writeFileSync(LOG, '');
const log = m => fs.appendFileSync(LOG, m + '\n');
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); log('ok - ' + m); };
(async () => {
  const browser = await chromium.launch();
  const page = await (await browser.newContext({ viewport: { width: 1440, height: 900 } })).newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.stack)); page.on('dialog', d => d.accept());
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');
  await page.evaluate(async () => {
    await rpc('tfd_set_setting', { p_key: 'inventory', p_value: { required_fields: ['received_qty'], show_suggest_max_units: 5, show_suggest_min_shows: 8, low_stock_default: 2 }, p_effective_from: null, p_reason: 'test' });
    await rpc('tfd_extra_set', { p_to: 'unassigned', p_reason: 'test' });
    await rpc('tfd_split_update', { p_whatnot_pct: 0, p_tiktok_pct: 0, p_reason: 'test' });
    const id = await rpc('tfd_receipt_create', { p_supplier: 'S', p_invoice_no: 'S-1', p_date: '2026-12-24', p_source_file: null,
      p_lines: Array.from({ length: 400 }, (_, i) => ({ brand: i < 200 ? 'Prada' : 'Gucci', model: 'M' + i, color_name: 'Black', lens_size: '52', upc: String(910000 + i), received_qty: 2, invoiced_qty: 2, unit_cost_cents: 5000, bin_code: 'Q-01' })) });
    await rpc('tfd_receipt_confirm', { p_id: id });
  });
  const count = s => page.locator(s).count();
  await page.goto(BASE + '/#inventory/stock'); await page.waitForSelector('main #stbl tr[data-sku]');
  ok(await count('#stbl tr[data-sku]') < 400 && (await page.textContent('.growfoot')).includes('of 400'), 'Stock draws the first rows, and says so');
  await page.fill('#sq', 'M399'); ok(await count('#stbl tr[data-sku]') === 1, 'search finds a product that was not drawn yet');
  await page.fill('#sq', '');
  for (let i = 0; i < 12 && await count('#stbl tr[data-sku]') < 400; i++) { await page.evaluate(() => scrollTo(0, document.body.scrollHeight)); await page.waitForTimeout(150); }
  ok(await count('#stbl tr[data-sku]') === 400 && await count('.growfoot') === 0, 'scrolling brings in all 400');
  await page.click('[data-mv="100400"]'); await page.fill('[data-pb="tiktok"]', '1'); await page.click('[data-pbs]');
  await page.waitForFunction(() => document.querySelector('#stbl tr[data-sku="100400"] [data-p="tiktok"]')?.textContent === '1');
  ok(await count('#stbl tr[data-sku]') === 400, 'after moving a unit far down the list, the rows stay drawn');
  // Platforms: select all = every matching row
  await page.goto(BASE + '/#inventory/platforms'); await page.waitForSelector('main #ptbl tr[data-k]');
  ok(await count('#ptbl tr[data-k]') < 400, 'Platforms draws the first rows');
  await page.check('#pall'); ok((await page.textContent('#pmv')).includes('(400)'), 'select all picks all 400, drawn or not');
  await page.locator('.psel').first().uncheck(); ok((await page.textContent('#pmv')).includes('(399)'), 'one unticked = 399');
  await page.evaluate(() => scrollTo(0, document.body.scrollHeight)); await page.waitForFunction(() => document.querySelectorAll('#ptbl tr[data-k]').length > 150);
  ok(await page.evaluate(() => [...document.querySelectorAll('.psel')].filter(c => !c.checked).length === 1), 'rows drawn later arrive ticked');
  await page.selectOption('#pbr', 'Prada'); ok(await page.isDisabled('#pmv'), 'changing the filter clears the ticks (nothing hidden gets moved)');
  await page.check('#pall'); await page.click('#aw');
  await page.waitForFunction(() => document.querySelector('main .stats .big')?.textContent === '400');
  ok(await page.evaluate(async () => { const r = (await rpc('tfd_split_data')).rows; return r.filter(x => x.whatnot === 2).length === 200 && r.every(x => x.whatnot === 0 || x.brand === 'Prada'); }), 'only the 200 Prada SKUs moved');
  // a page opened before: last copy at once, not clickable, then the fresh one
  await page.goto(BASE + '/#shows'); await page.waitForSelector('main a[href="#shows/new"]');
  await page.route('**/rpc/tfd_split_data', async r => { await new Promise(x => setTimeout(x, 1200)); await r.continue(); });
  await page.evaluate(() => { location.hash = '#inventory/platforms'; }); await page.waitForSelector('.stalepage table', { timeout: 600 });
  ok(await page.evaluate(() => { const s = document.querySelector('.stalepage'); return s.inert && !s.querySelector('[id]') && getComputedStyle(document.querySelector('#main')).display === 'none'; }), 'the last copy shows at once and can\'t be used');
  await page.waitForSelector('main #ptbl tr[data-k]'); ok(await count('.stalepage') === 0, 'then the fresh page takes over');
  await page.unroute('**/rpc/tfd_split_data');
  // leaving mid-load never mixes pages
  await page.evaluate(() => { location.hash = '#shows'; location.hash = '#inventory/platforms'; setTimeout(() => { location.hash = '#shows'; }, 30); }); await page.waitForTimeout(1500);
  ok(await count('.stalepage') === 0 && await page.isVisible('main a[href="#shows/new"]') && await count('#ptbl') === 0, 'clicking away mid-load lands on the right page');
  // sign out forgets every kept page
  await page.click('#lock'); await page.waitForSelector('#lu'); ok(await page.evaluate(() => KEEP.size === 0 && shownKey === null), 'signing out forgets the kept pages');
  // opening the app again: settings are remembered
  await page.route('**/api/config', async r => { await new Promise(x => setTimeout(x, 3000)); await r.continue().catch(() => {}); });
  const t = Date.now(); await page.goto(BASE); await page.waitForSelector('#lu'); ok(Date.now() - t < 2000, 'the sign-in screen doesn\'t wait for the website settings');
  ok(!errs.length, 'no page errors ' + errs.join(' | '));
  await browser.close(); console.log('ALL SPEED E2E CHECKS PASSED');
})().catch(e => { log(e.message); console.error(e.message); process.exit(1); });
