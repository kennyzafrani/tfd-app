// End-to-end: receiving a substitute (not on the invoice) with cost pending, then entering the cost. Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const shot = (page, n) => page.screenshot({ path: path.join(OUT, n + '.png'), fullPage: true });
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); console.log('ok -', m); };

(async () => {
  const browser = await chromium.launch();
  const ctx = await browser.newContext({ viewport: { width: 1400, height: 900 }, acceptDownloads: true });
  const page = await ctx.newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.message)); page.on('console', m => { if (m.type() === 'error' && !m.text().includes('status of 400')) errs.push(m.text()); });
  page.on('dialog', d => d.accept());
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');

  await page.goto(BASE + '/#inventory/lots'); await page.waitForSelector('#tpl');
  const [dl] = await Promise.all([page.waitForEvent('download'), page.click('#tpl')]);
  const head = fs.readFileSync(await dl.path(), 'utf8').trim();
  ok(head.endsWith('Not on invoice'), 'template has a Not on invoice column');

  // invoice says 3 × S1; S1 never came, 2 × S2 came instead (not billed yet)
  const cols = head.split(',');
  const line = o => cols.map(c => o[c] ?? '').join(',');
  const base = { 'Brand': 'Subco', 'Bin': 'Q-01', 'Color Code': '001', 'Lens Size': '50', 'Retail Price': '150.00', 'Weight (oz)': '4', 'Category': 'Bags & Accessories', 'Subcategory': 'Sunglasses', 'Color Name': 'Black', 'Image URL': 'http://localhost:8899/icon-192.png' };
  const csv = path.join(OUT, 'subst.csv');
  fs.writeFileSync(csv, head + '\r\n' + [
    line({ ...base, 'UPC': '7400001', 'Model #': 'S1', 'Received Qty': '0', 'Unit Cost': '50.00', 'Invoiced Qty': '3' }),
    line({ ...base, 'UPC': '7400002', 'Model #': 'S2', 'Received Qty': '2', 'Invoiced Qty': '0', 'Not on invoice': 'yes' })].join('\r\n'));
  await page.click('#newr'); await page.fill('#rs', 'Designer Eyes'); await page.fill('#ri', 'SUB-1'); await page.setInputFiles('#rf', csv); await page.click('#rgo');
  await page.waitForSelector('#confirm');
  const row2 = page.locator('tr[data-lid]').nth(1);
  ok(await row2.locator('[data-f="not_on_invoice"]').isChecked(), 'row 2 ticked Not on invoice');
  ok(await row2.locator('[data-f="unit_cost_cents"]').getAttribute('placeholder') === 'pending', 'its cost shows "pending"');
  ok((await row2.locator('.mcell').textContent()).includes('cost pending'), 'row says cost pending');
  ok(!(await page.isDisabled('#confirm')), 'lot can be confirmed: ' + (await page.textContent('#issues')).slice(0, 200));
  // untick → cost becomes required
  await row2.locator('[data-f="not_on_invoice"]').uncheck(); await page.waitForTimeout(700);
  ok((await page.textContent('#issues')).includes('Row 2: Unit cost is required'), 'without the tick, cost is a must');
  await row2.locator('[data-f="not_on_invoice"]').check(); await page.waitForTimeout(700);
  ok(!(await page.isDisabled('#confirm')), 'tick back on: ready');
  await shot(page, 's1-draft');
  await page.click('#confirm'); await page.waitForSelector('#cy');
  ok((await page.textContent('.modal')).includes('cost pending'), 'confirm warns about cost pending');
  await page.click('#cy'); await page.waitForSelector('[data-cost]');
  ok((await page.textContent('#lgrid')).includes('Cost pending · not in shows'), 'confirmed lot flags it');
  await shot(page, 's2-confirmed');

  await page.goto(BASE + '/#inventory/lots'); await page.waitForSelector('#ltbl');
  ok((await page.textContent('#ltbl')).includes('1 cost pending'), 'lots list tag');
  await page.goto(BASE + '/#inventory/stock'); await page.waitForSelector('#stbl');
  ok((await page.locator('tr[data-sku]', { hasText: 'S2' }).textContent()).includes('Cost pending'), 'Stock shows cost pending instead of a floor');

  await page.goto(BASE + '/#inventory/lots'); await page.waitForSelector('#ltbl'); await page.click('#ltbl tr[data-r]'); await page.waitForSelector('[data-cost]');
  await page.click('[data-cost]'); await page.fill('#kc', '25'); await page.fill('#kr', 'credit memo'); await page.click('#ky');
  await page.waitForSelector('button[data-cost]:has-text("Change cost")');
  ok((await page.textContent('#lgrid')).includes('$25.00'), 'cost saved on the lot');
  await page.click('button[data-cost]:has-text("Change cost")'); await page.fill('#kc', '30'); await page.fill('#kr', 'supplier corrected price'); await page.click('#ky');
  await page.waitForFunction(() => document.querySelector('#lgrid').textContent.includes('$30.00'));
  ok(true, 'Change cost corrected a not-on-invoice cost to $30');
  await page.goto(BASE + '/#inventory/stock'); await page.waitForSelector('#stbl');
  ok(!(await page.locator('tr[data-sku]', { hasText: 'S2' }).textContent()).includes('Cost pending'), 'floor back in Stock');

  ok(!errs.length, 'no page errors ' + JSON.stringify(errs));
  await browser.close();
  console.log('E2E PASSED');
})().catch(e => { console.error(e.message); process.exit(1); });
