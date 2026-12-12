// End-to-end: platform inventories. Split %, auto-split on lot confirm, Unassigned odd units, mass + single assign, show setup
// "TikTok inventory", a platform show can't run another platform's units, nothing changes while live. Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const LOG = path.join(OUT, 'plat.log'); fs.writeFileSync(LOG, '');
const log = m => fs.appendFileSync(LOG, m + '\n');
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); log('ok - ' + m); };
(async () => {
  const browser = await chromium.launch();
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.message)); page.on('dialog', d => d.accept());
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');
  await page.evaluate(() => server('POST', '/api/users', { name: 'Ally', login: 'ally', password: 'password123', role: 'streamer' }));
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'platform.tiktok', p_value: { label: 'TikTok', pct_sale_bp: 600, pct_ship_bp: 600, fixed_cents: 0, typical_ship_cents: 800 }, p_effective_from: null, p_reason: 'test' }));
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'inventory', p_value: { required_fields: ['received_qty'], show_suggest_max_units: 5, show_suggest_min_shows: 8, low_stock_default: 2 }, p_effective_from: null, p_reason: 'test' }));
  await page.evaluate(() => rpc('tfd_extra_set', { p_to: 'unassigned', p_reason: 'this test checks Unassigned odd units' }));   // 0029: default is Whatnot
  // split 50/50 from the Platforms page
  await page.goto(BASE + '/#inventory/platforms'); await page.waitForSelector('#pupd');
  ok((await page.textContent('#ptbl')).includes('No stock yet'), 'Platforms page, empty');
  await page.fill('#pw', '50'); await page.fill('#pt', '50'); ok((await page.textContent('#pu')) === '0%', 'Unassigned % shown');
  await page.click('#pupd'); await page.click('#uy'); await page.waitForSelector('#uy', { state: 'detached' });
  // lot: 6 / 3 / 1
  await page.evaluate(async () => {
    const id = await rpc('tfd_receipt_create', { p_supplier: 'Designer Eyes', p_invoice_no: 'P-1', p_date: '2026-11-28', p_lines: [
      { brand: 'Ray-Ban', model: 'RB1', upc: '7001', name: 'Ray-Ban One', received_qty: 6, invoiced_qty: 6, unit_cost_cents: 5000, bin_code: 'Q-01' },
      { brand: 'Ray-Ban', model: 'RB2', upc: '7002', name: 'Ray-Ban Two', received_qty: 3, invoiced_qty: 3, unit_cost_cents: 5000, bin_code: 'Q-01' },
      { brand: 'Ray-Ban', model: 'RB3', upc: '7003', name: 'Ray-Ban Three', received_qty: 1, invoiced_qty: 1, unit_cost_cents: 5000, bin_code: 'Q-01' }], p_source_file: null });
    await rpc('tfd_receipt_confirm', { p_id: id });
  });
  await page.goto(BASE + '/#inventory/lots'); await page.goto(BASE + '/#inventory/platforms'); await page.waitForSelector('#ptbl tr[data-k]');
  const cnt = async k => page.evaluate(k => { const tr = document.querySelector(`#ptbl tr[data-k="${k}"]`); return tr.querySelector('.pw').value + '/' + tr.querySelector('.pt').value + '/' + tr.querySelector('.pun').textContent; }, k);
  ok(await cnt('100001') === '3/3/0' && await cnt('100002') === '1/1/1' && await cnt('100003') === '0/0/1', 'lot auto-split 50/50; odd units wait in Unassigned');
  await page.check('#ponly'); ok((await page.locator('#ptbl tr[data-k]').count()) === 2, 'Unassigned only filter');
  await page.check('#pall'); await page.click('#aw'); await page.waitForTimeout(800); await page.waitForSelector('#ptbl');
  await page.uncheck('#ponly');
  ok(await cnt('100002') === '2/1/0' && await cnt('100003') === '1/0/0', 'mass assign Unassigned → Whatnot');
  await page.fill('#ptbl tr[data-k="100001"] .pw', '1'); await page.fill('#ptbl tr[data-k="100001"] .pt', '5');
  await page.click('#ptbl tr[data-k="100001"] .psv'); await page.waitForTimeout(600);
  ok(await cnt('100001') === '1/5/0', 'single SKU moved to 1 / 5');
  // TikTok show from setup: TikTok inventory by default
  await page.goto(BASE + '/#shows/new'); await page.waitForSelector('#smode');
  ok((await page.textContent('#smode button.on')) === 'TikTok inventory', 'setup defaults to TikTok inventory');
  await page.click('#addp'); await page.click('#sv'); await page.waitForSelector('#scan');
  ok((await page.textContent('.livebar')).includes('TikTok inventory'), 'live bar says TikTok inventory');
  const scan = async sku => { await page.fill('#scan', sku); await page.press('#scan', 'Enter'); await page.waitForTimeout(500); };
  await scan('100003'); ok((await page.textContent('#msg')).includes('None left in the TikTok inventory'), 'can\'t run Whatnot\'s unit on TikTok');
  for (let i = 0; i < 5; i++) await scan('100001');
  await page.waitForFunction(() => document.querySelector('#sync').textContent === 'All saved');
  ok((await page.textContent('#nxt')) === '#6', 'TikTok ran its 5');
  await scan('100001'); ok((await page.textContent('#msg')).includes('None left in the TikTok inventory'), '6th refused: the last one is Whatnot\'s');
  ok(await page.isDisabled('#again'), 'Run again greyed out');
  // Platforms page while TikTok is live
  await page.goto(BASE + '/#inventory/platforms'); await page.waitForSelector('#ptbl tr[data-k]');
  ok(!(await page.isDisabled('#pupd')) && !(await page.isDisabled('#ptbl tr[data-k="100001"] .pt')) && (await page.textContent('.note.warn')).includes('never move'), 'while TikTok is live: Update and counts stay usable (0027), with a note');
  // move a unit from Whatnot onto live TikTok, then the live screen can run it
  await page.fill('#ptbl tr[data-k="100001"] .pw', '0'); await page.fill('#ptbl tr[data-k="100001"] .pt', '6');
  await page.click('#ptbl tr[data-k="100001"] .psv'); await page.waitForTimeout(600);
  ok(await cnt('100001') === '0/6/0', 'moved Whatnot\'s unit onto live TikTok: ' + await cnt('100001'));
  await page.fill('#ptbl tr[data-k="100001"] .pt', '4'); await page.click('#ptbl tr[data-k="100001"] .psv'); await page.waitForTimeout(600);
  ok((await page.textContent('#toast')).includes('holding 5'), 'can\'t take live TikTok below the 5 it holds');
  await page.goBack(); await page.waitForSelector('#scan');
  await scan('100001'); await page.waitForFunction(() => document.querySelector('#sync').textContent === 'All saved');
  ok((await page.textContent('#nxt')) === '#7', 'live screen picked up the added unit and ran it');
  ok(errs.length === 0, 'no page errors ' + errs.join(' | '));
  log('PLAT E2E PASSED'); await browser.close(); process.exit(0);
})().catch(e => { log(e.message); process.exit(1); });
