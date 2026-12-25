// End-to-end: a BIG lot through "Receive with AI" (1,500-row count sheet, ~4,500 units). The page loads the sheet itself (exactly
// as it is), the fake AI answers with changes only, in two parts (auto "continue"), then: draft lot with every row and unit
// (checked sheet → chat → draft), edit a cell, confirm the count. Times each step. Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); console.log('ok -', m); };
const lastCall = async () => (await fetch(BASE + '/sb/functions/v1/_last')).json();
const N = 1500;
const psql = q => require('child_process').execFileSync('psql', ['-h', '/home/postgres', '-p', '5499', '-U', 'postgres', '-d', 'tfd_e2e', '-v', 'ON_ERROR_STOP=1', '-c', q]);

(async () => {
  // the sheet: TFD receiver count format, synthetic brands; one bad quantity, one UPC with leading zeros, one name with a comma + quotes
  const lines = ['Brand,Model / Name,UPC,Received Qty,Unit Cost'];
  let units = 0;
  for (let g = 1; g <= N; g++) {
    const q = 1 + (g % 5), upc = g === 7 ? '0000123400007' : String(880000000000 + g);
    const name = g === 9 ? '"BB-9 001 50 Black, ""Matte"""' : `BB-${g} 00${g % 7} ${48 + (g % 8)} Black`;
    lines.push(`Bigbrand${g % 20},${name},${upc},${g === 11 ? 'two' : q},${(20 + (g % 50)).toFixed(2)}`);
    if (g !== 11) units += q;
  }
  const csv = path.join(OUT, 'big_count.csv'); fs.writeFileSync(csv, lines.join('\r\n') + '\r\n');

  const browser = await chromium.launch();
  const page = await (await browser.newContext({ viewport: { width: 1400, height: 900 } })).newPage();
  global.__page = page; const errs = []; page.on('pageerror', e => errs.push(e.message)); page.on('console', m => { if (m.type() === 'error' && !/status of 40[03]/.test(m.text())) errs.push(m.text()); });
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');
  // only a few fields required for this test; lot defaults fill category etc.
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'inventory', p_value: { required_fields: ['brand', 'upc', 'received_qty'], show_suggest_max_units: 5, show_suggest_min_shows: 8, low_stock_default: 2 } }));

  await page.goto(BASE + '/#inventory/lots'); await page.waitForSelector('#newr');
  await page.click('#newr'); await page.waitForSelector('#rai'); await page.click('#rai'); await page.waitForSelector('#aisend');
  await page.fill('#as', 'Big Supplier');
  await page.setInputFiles('#aif', [csv]); await page.fill('#aim', 'Load this as is. Category for every row is Big Cat.');
  let t = Date.now();
  await page.click('#aisend');
  await page.waitForFunction(() => document.querySelectorAll('#aichat [data-who="ai"]').length === 2, null, { timeout: 120000 });
  console.log(`  chat: sheet loaded + 2 AI parts in ${Date.now() - t} ms`);
  const last = await lastCall();
  ok(last.turns.length === 3 && /Continue with the next part/.test(last.turns[2].text), 'second part asked for by the page itself');
  ok(last.turns[0].text.includes(`rows #1–#${N} (${N} rows, ${units} units, `), `AI told: ${N} rows, ${units} units`);
  ok(last.turns[0].text.includes('line 12: Received Qty "two" isn\'t a valid whole number'), 'bad quantity reported to the AI, not guessed');
  ok(last.turns[0].files[0].text.split('\n').length === N + 1, 'AI gets every row (numbered copy)');
  ok(last.turns[2].text.includes("[App] I couldn't apply part of your last answer: row #999999 doesn't exist") === false, 'nothing failed after part 1');
  ok((await page.textContent('#aie')).includes("row #999999 doesn't exist"), 'a change naming a missing row is reported, not applied');
  const sum = await page.textContent('#aisum');
  ok(sum.includes(`${N + 1} rows, ${units + 1} units received`) && sum.includes(`count sheet: ${N} rows, ${units} units`), 'totals: ' + sum);
  ok(await page.locator('#aitbl tr[data-air]').count() === 300 && (await page.textContent('#aitbl')).includes(`+ ${N + 1 - 300} more rows`), 'table shows 300 rows + "more" line');
  ok((await page.textContent('#aitbl tr[data-air="7"]')).includes('0000123400007') && (await page.textContent('#aitbl tr[data-air="9"]')).includes('BB-9 001 50 Black, "Matte"'), 'UPC zeros and a name with comma + quotes kept exactly');
  ok((await page.textContent('#aitbl tr[data-air="11"]')).includes('isn\'t a valid whole number'), 'bad quantity flagged on its row');

  t = Date.now();
  await page.click('#aigo'); await page.waitForSelector('#confirm', { timeout: 60000 }); await page.waitForFunction(n => document.querySelectorAll('tr[data-lid]').length === n, N + 1, { timeout: 60000 });
  console.log(`  draft lot created + opened in ${Date.now() - t} ms`);
  await page.waitForFunction(() => document.body.textContent.includes('(checked)'), null, { timeout: 10000 });
  ok(true, `draft has all ${N + 1} rows; rows + units checked against the chat`);
  const lotId = Number(page.url().split('/').pop());
  const lot = await page.evaluate(id => rpc('tfd_receipt', { p_id: id }), lotId);
  ok(lot.lines.length === N + 1 && lot.lines.reduce((a, l) => a + (l.received_qty || 0), 0) === units + 1, 'database: every row and unit');
  ok(lot.lines.filter(l => l.category === 'Big Cat').length === N, 'AI change applied to all sheet rows (both parts)');
  ok(lot.lines.find(l => l.line_no === 7).upc === '0000123400007', 'UPC zeros in the database');
  ok(lot.lines.filter(l => l.subcategory === 'Big Sub').length === N, 'rows [0] = every row (set comes before the added row)');

  // fix the bad row (received qty) on the lot page, then confirm
  const row11 = page.locator('tr[data-lid]').nth(10).locator('[data-f="received_qty"]');
  t = Date.now();
  await row11.fill('3'); await row11.press('Tab');
  await page.waitForFunction(() => { const b = document.querySelector('#confirm'); return b && !b.disabled; }, null, { timeout: 60000 });
  console.log(`  edit saved + lot re-checked in ${Date.now() - t} ms`);
  t = Date.now();
  await page.click('#confirm'); await page.click('#cy'); await page.waitForSelector('text=Confirmed', { timeout: 60000 });
  console.log(`  confirm count in ${Date.now() - t} ms`);
  const after = await page.evaluate(id => rpc('tfd_receipt', { p_id: id }), lotId);
  ok(after.status === 'confirmed' && after.lines.every(l => l.result_sku), `confirmed: ${after.lines.length} SKUs`);

  // Activity Log: one edit per SKU in one action (1,500 entries) shows as one line that opens
  psql(`select count(tfd_log('Claude', 'Inventory', 'product_edit', 'SKU ' || sku || ': specs: blank → Type: Sunglasses', jsonb_build_object('sku', sku))) from products`);
  t = Date.now();
  await page.evaluate(() => { location.hash = '#activity'; }); await page.waitForSelector('h1:has-text("Activity Log")');
  const line = page.locator('tr', { hasText: 'products edited: specs: blank → Type: Sunglasses' }).first();
  await line.waitFor();
  console.log(`  activity log in ${Date.now() - t} ms`);
  ok(await page.locator('tr', { hasText: 'Type: Sunglasses' }).count() === 1, 'one line for the whole action');
  ok((await page.textContent('#main')).includes('Lot confirmed'), 'the lot confirm is visible right below it');
  if (process.env.SHOTS) await page.screenshot({ path: process.env.SHOTS + '/activity.png' });
  await line.locator('[data-more]').click(); await page.waitForSelector('[data-det]:not([hidden]) table');
  ok(await page.locator('[data-det]:not([hidden]) table tr').count() === after.lines.length, 'opening it lists every SKU');
  if (process.env.SHOTS) await page.screenshot({ path: process.env.SHOTS + '/activity_open.png' });
  await line.locator('[data-more]').click(); ok(await page.locator('[data-det]:not([hidden])').count() === 0, 'and it closes again');

  // Undo from the log still works
  const setRow = page.locator('tr', { hasText: 'required fields' }).first();
  await setRow.locator('[data-undo]').click(); await page.waitForSelector('#uy');
  ok((await page.textContent('.modal, dialog, .overlay')).includes('required fields'), 'Undo window names the change');
  await page.fill('#ur', 'test'); await page.click('#uy');
  await page.waitForFunction(() => document.querySelector('#main').textContent.includes('Undid setting change'));
  ok((await setRow.textContent()).includes('Undone'), 'entry marked undone');

  ok(!errs.length, 'no page errors: ' + errs.join(' | '));
  fs.unlinkSync(csv);
  await browser.close();
  console.log('E2E BIG LOT PASSED');
})().catch(async e => { console.error(e.message); try { const p = global.__page; if (p) { await p.screenshot({ path: __dirname + '/big_fail.png' }); console.error('URL ' + p.url()); console.error((await p.textContent('body')).slice(0, 600)); } } catch {} process.exit(1); });
