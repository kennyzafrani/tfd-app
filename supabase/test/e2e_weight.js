// End-to-end: default weight per category (0023). Settings → Inventory list + set, lot grid shows the default, confirm fills it. Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const LOG = path.join(OUT, 'weight.log'); fs.writeFileSync(LOG, '');
const log = m => fs.appendFileSync(LOG, m + '\n');
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); log('ok - ' + m); };
(async () => {
  const browser = await chromium.launch();
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.message)); page.on('dialog', d => d.accept());
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'inventory', p_value: { required_fields: ['received_qty', 'weight'], show_suggest_max_units: 5, show_suggest_min_shows: 8, low_stock_default: 2 }, p_effective_from: null, p_reason: 'test' }));
  const id = await page.evaluate(() => rpc('tfd_receipt_create', { p_supplier: 'Designer Eyes', p_invoice_no: 'WT-1', p_date: '2026-12-12', p_lines: [
    { brand: 'Ray-Ban', model: 'RB9', color_code: '01', lens_size: '52', received_qty: 2, invoiced_qty: 2, unit_cost_cents: 5000, category: 'Sunglasses', bin_code: 'Q-01' }], p_source_file: null }));
  // lot grid: weight flagged before a default exists
  await page.goto(BASE + '/#inventory/lots/' + id); await page.waitForSelector('#lgrid [data-f="weight_oz"]');
  await page.waitForTimeout(400);
  ok(await page.$eval('#lgrid [data-f="weight_oz"]', i => i.classList.contains('bad')), 'blank weight is red with no default');
  // Settings → Inventory: category listed, set 4 oz
  await page.goto(BASE + '/#settings/inventory'); await page.waitForSelector('#cwt [data-cw]');
  ok((await page.textContent('#cwt')).includes('Sunglasses'), 'category from the lot is listed');
  await page.fill('#cwt [data-cw="0"]', '4'); await page.click('#cwt [data-cws="0"]');
  await page.waitForFunction(() => document.querySelector('#cwt [data-cw="0"]')?.value === '4' && document.querySelector('#cwt').textContent.includes('Sunglasses'));
  await page.fill('#cwn', 'Goggles'); await page.fill('#cwv', '6.5'); await page.click('#cwa');
  await page.waitForFunction(() => document.querySelector('#cwt').textContent.includes('Goggles'));
  // back to the lot: placeholder shows the default, no longer red, confirm fills it
  await page.goto(BASE + '/#inventory/lots/' + id); await page.waitForSelector('#lgrid [data-f="weight_oz"]'); await page.waitForTimeout(400);
  ok(await page.$eval('#lgrid [data-f="weight_oz"]', i => i.placeholder) === '4 (default)', 'placeholder shows the default');
  ok(!(await page.$eval('#lgrid [data-f="weight_oz"]', i => i.classList.contains('bad'))), 'no longer red');
  ok(!(await page.$eval('#confirm', b => b.disabled)), 'lot can be confirmed');
  await page.evaluate(id => rpc('tfd_receipt_confirm', { p_id: id }), id);
  const sku = await page.evaluate(id => rpc('tfd_receipt', { p_id: id }).then(r => r.lines[0].result_sku), id);
  const p = await page.evaluate(sku => rpc('tfd_sku_history', { p_sku: sku }).catch(e => ({ err: e.message })), sku);
  log(JSON.stringify(p).slice(0, 300));
  ok(JSON.stringify(p).includes('"weight_oz":4'), 'new SKU got 4 oz');
  ok(!errs.length, 'no page errors: ' + errs.join('; '));
  await browser.close(); log('ALL WEIGHT BROWSER CHECKS PASSED');
})().catch(e => { log(String(e.stack || e)); console.error(e.message); process.exit(1); });
