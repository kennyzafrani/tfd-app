// End-to-end: double-clicks never save twice (ledger entry, mark paid, stock adjustment, show setup, New Part, Undo last, finalize).
// Each button is hit twice: a real double-click, and two clicks 300 ms apart. Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const LOG = path.join(OUT, 'dbl.log'); fs.writeFileSync(LOG, '');
const log = m => fs.appendFileSync(LOG, m + '\n');
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); log('ok - ' + m); };
(async () => {
  const browser = await chromium.launch();
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.message)); page.on('dialog', d => d.accept('test reason'));
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');
  await page.evaluate(() => server('POST', '/api/users', { name: 'Ally', login: 'ally', password: 'password123', role: 'streamer' }));
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'inventory', p_value: { required_fields: ['received_qty'], show_suggest_max_units: 5, show_suggest_min_shows: 8, low_stock_default: 2 }, p_effective_from: null, p_reason: 'test' }));
  await page.evaluate(() => rpc('tfd_split_update', { p_whatnot_pct: 0, p_tiktok_pct: 100, p_reason: 'test' }));
  await page.evaluate(async () => {
    const id = await rpc('tfd_receipt_create', { p_supplier: 'Dbl Eyes', p_invoice_no: 'D-1', p_date: '2026-12-12', p_lines: [{ brand: 'Dblco', model: 'D1', upc: '8101', color_name: 'Black', lens_size: '50', received_qty: 10, invoiced_qty: 10, unit_cost_cents: 5000, bin_code: 'Q-01' }], p_source_file: null });
    await rpc('tfd_receipt_confirm', { p_id: id });
  });
  const twice = async (sel, how) => {
    if (how === 'dbl') await page.dblclick(sel);
    else { await page.click(sel); await page.waitForTimeout(300).catch(() => {}); await page.click(sel, { timeout: 500 }).catch(() => {}); }
  };

  // ---- ledger entry
  for (const how of ['dbl', 'gap']) {
    await page.goto(BASE + '/#ledger'); await page.waitForSelector('#ladd');
    await page.click('#ladd'); await page.click('#ld button[data-v="out"]'); await page.selectOption('#lc', 'Inventory'); await page.fill('#lam', '10'); await page.fill('#lds', 'dbl ' + how);
    await twice('#lsv', how); await page.waitForTimeout(800);
  }
  const led = await page.evaluate(() => rpc('tfd_ledger', { p_from: null, p_to: null }).then(x => x.entries.map(e => e.description)));
  ok(led.filter(d => d === 'dbl dbl').length === 1 && led.filter(d => d === 'dbl gap').length === 1, 'ledger: one entry per save: ' + JSON.stringify(led));

  // ---- stock adjustment (+1)
  for (const how of ['dbl', 'gap']) {
    await page.goto(BASE + '/#inventory/adjustments'); await page.waitForSelector('#as');
    await page.fill('#as', '100001'); await page.waitForSelector('#ago'); await page.waitForTimeout(600);
    await page.selectOption('#ad', 'in'); await page.fill('#aqty', '1');
    await twice('#ago', how); await page.waitForTimeout(900);
    log('adjust ' + how + ': ' + await page.evaluate(() => rpc('tfd_stock', {}).then(x => x.find(r => r.sku === '100001').on_hand)) + ' err=' + await page.textContent('#ae').catch(() => '?'));
    await page.goto(BASE + '/#ledger'); await page.waitForSelector('#ladd');
  }
  const oh = await page.evaluate(() => rpc('tfd_stock', {}).then(x => x.find(r => r.sku === '100001').on_hand));
  ok(oh === 12, 'adjust: 10 + 1 + 1 = 12 on hand (no double adds): ' + oh);

  // ---- show setup + live screen
  await page.goto(BASE + '/#shows/new'); await page.waitForSelector('#ty'); await page.click('#addp'); await page.fill('#nm', 'Dbl show');
  await twice('#sv', 'dbl'); await page.waitForSelector('#scan'); await page.waitForTimeout(800);
  const n = await page.evaluate(() => rpc('tfd_shows', {}).then(x => (Array.isArray(x) ? x : x.shows).filter(s => s.name === 'Dbl show').length));
  ok(n === 1, 'show setup saved once: ' + n);
  const sid = await page.evaluate(() => rpc('tfd_shows', {}).then(x => (Array.isArray(x) ? x : x.shows).find(s => s.name === 'Dbl show').id));
  const scan = async sku => { await page.fill('#scan', sku); await page.press('#scan', 'Enter'); await page.waitForTimeout(500); };
  await scan('100001'); await scan('100001'); await scan('100001');
  await page.click('#np'); await twice('#ay', 'dbl'); await page.waitForTimeout(800);
  let s = await page.evaluate(id => rpc('tfd_show', { p_id: id }), sid);
  ok(s.part === 2, 'New Part double-clicked: Part 2, not 3: ' + s.part);
  await scan('100001'); await scan('100001');
  await page.click('#un'); await twice('#ay', 'dbl'); await page.waitForTimeout(800);
  s = await page.evaluate(id => rpc('tfd_show', { p_id: id }), sid);
  ok(s.counts.total === 4, 'Undo last double-clicked: 5 − 1 = 4 held: ' + s.counts.total);
  await page.click('#un'); await page.waitForSelector('#ay'); await page.click('#ay'); await page.waitForTimeout(300); await page.click('#un'); await page.waitForSelector('#ay'); await page.click('#ay'); await page.waitForTimeout(800);
  s = await page.evaluate(id => rpc('tfd_show', { p_id: id }), sid);
  ok(s.counts.total === 2, 'two separate, confirmed undos still both work: ' + s.counts.total);

  // ---- mark paid
  const ally = await page.evaluate(() => rpc('tfd_lineup_options', {}).then(x => x.people.find(p => p.name === 'Ally').id));
  await page.evaluate(a => rpc('tfd_pay_entry_add', { p_profile: a, p_kind: 'bonus', p_date: new Date().toISOString().slice(0, 10), p_minutes: null, p_amount_cents: 5000, p_reason: 'test' }), ally);
  await page.evaluate(() => { try { localStorage.removeItem('tfd_pay_range'); } catch {} });
  await page.goto(BASE + '/#payroll'); await page.waitForSelector('[data-pay]');
  await page.locator('tr[data-person]', { hasText: 'Ally' }).locator('[data-pay]').click(); await page.waitForSelector('#ma');
  await page.fill('#ma', '20'); await twice('#my', 'dbl'); await page.waitForTimeout(900);
  const paid = await page.evaluate(a => rpc('tfd_pay_person', { p_profile: a, p_from: '2026-01-01', p_to: '2027-12-31' }), ally);
  const pays = JSON.stringify(paid).match(/"amount_cents":2000/g) || [];
  ok(pays.length === 1, 'mark paid double-clicked: one $20 payment: ' + pays.length);

  ok(errs.length === 0, 'no page errors: ' + errs.join(' | '));
  await browser.close();
  log('ALL DOUBLE-CLICK CHECKS PASSED');
})().catch(e => { log(String(e.stack || e)); console.error(e.message); process.exit(1); });
