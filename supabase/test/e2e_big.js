// End-to-end: a BIG lot through the AI operator (1,500-row count sheet, ~4,500 units). The page loads the sheet itself (exactly
// as it is), the AI sees a summary + only the rows that need a look and changes them by row #, then: draft lot with every row and
// unit (checked), the Confirm card refused for a missing quantity, edit the cell, confirm the count. Times each step. Synthetic data only.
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

  await page.goto(BASE + '/#inventory/lots'); await page.waitForSelector('#opbtn'); await page.click('#opbtn');
  await page.setInputFiles('#opf', [csv]); await page.fill('#opm', 'receive this lot as is');
  let t = Date.now();
  await page.click('#opsend');
  await page.waitForSelector('#op .opcard [data-yes]', { timeout: 120000 });
  console.log(`  operator: sheet loaded, fixed, draft made in ${Date.now() - t} ms`);
  const last = await lastCall();
  const all = last.messages.flatMap(m => Array.isArray(m.content) ? m.content : []);
  const load = all.find(c => c.type === 'tool_result' && /loaded rows #1–#/.test(c.content)).content;
  ok(load.includes(`rows #1–#${N} (${N} rows, ${units} units, `), `AI told: ${N} rows, ${units} units`);
  ok(load.includes('line 12: Received Qty "two" isn\'t a valid whole number'), 'bad quantity reported to the AI, not guessed');
  const shown = load.split('Rows that need a look')[1] || '';
  ok(shown.includes('BB-11 ') && !shown.includes('BB-12 ') && load.length < 6000, `AI sees only the rows that need a look (${load.length} characters for ${N} rows)`);
  ok(JSON.stringify(last.messages[0]).length < 4000, 'the sheet itself is not pasted into the chat');
  const edit = all.find(c => c.type === 'tool_result' && /change\(s\) made/.test(c.content)).content;
  ok(edit.includes('no row #999999'), 'a change naming a missing row is reported, not applied');
  const made = all.find(c => c.type === 'tool_result' && /Draft lot #\d+ made/.test(c.content)).content;
  ok(made.includes(`${N} rows, ${units} units (checked: same as the chat)`), 'draft checked against the chat: ' + made.slice(0, 120));
  const lotId = Number(made.match(/Draft lot #(\d+)/)[1]);
  const lot = await page.evaluate(id => rpc('tfd_receipt', { p_id: id }), lotId);
  ok(lot.lines.length === N && lot.lines.reduce((a, l) => a + (l.received_qty || 0), 0) === units, 'database: every row and unit');
  ok(lot.lines.filter(l => l.subcategory === 'AI Sub').length === N, 'rows [0] = every row');
  ok(lot.lines.find(l => l.line_no === 7).upc === '0000123400007', 'UPC zeros in the database');
  ok(lot.lines.find(l => l.line_no === 9).model === 'BB-9 001 50 Black, "Matte"', 'a name with comma + quotes kept exactly');
  ok(lot.supplier === 'Test Optics', 'supplier set from the chat');
  // Confirm on the card: refused (row 11 has no quantity), the AI is told why
  t = Date.now();
  await page.click('#op .opcard [data-yes]');
  await page.waitForFunction(() => /Confirm failed|Lot confirmed/.test(document.querySelector('#oplog').textContent), null, { timeout: 60000 });
  ok((await page.textContent('#oplog')).includes('Confirm failed'), 'confirm refused while a row has no quantity');
  await page.click('#opx');
  await page.goto(BASE + '/#inventory/lots/' + lotId); await page.waitForFunction(n => document.querySelectorAll('tr[data-lid]').length === n, N, { timeout: 60000 });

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

  // big numbers have commas; SKUs don't; number boxes and exports stay plain
  ok(await page.evaluate(() => [money(123456789), money(-1000000), money(99999), n0(1000), n0(100000), n0(999), logTxt('SKU 100123 units'), logTxt('1200 unit(s) at $45678.90')].join('|'))
    === '$1,234,567.89|−$10,000.00|$999.99|1,000|100,000|999|SKU 100123 units|1,200 unit(s) at $45,678.90', 'comma rules');
  await page.evaluate(() => { location.hash = '#inventory/stock'; }); await page.waitForSelector('#stbl tr[data-sku]');
  const stockTxt = await page.textContent('#main'), tot = await page.evaluate(() => rpc('tfd_stock').then(s => [s.length, s.reduce((a, x) => a + x.on_hand, 0)]));
  ok(tot.every(x => x > 999 && stockTxt.includes(x.toLocaleString('en-US'))), 'Stock header has commas: ' + tot.join(', '));
  ok(/^\d{6}$/.test(await page.locator('#stbl tr[data-sku] td').first().textContent()), 'SKU has no comma');
  if (process.env.SHOTS) await page.screenshot({ path: process.env.SHOTS + '/stock_commas.png' });

  ok(!errs.length, 'no page errors: ' + errs.join(' | '));
  fs.unlinkSync(csv);
  await browser.close();
  console.log('E2E BIG LOT PASSED');
})().catch(async e => { console.error(e.message); try { const p = global.__page; if (p) { await p.screenshot({ path: __dirname + '/big_fail.png' }); console.error('URL ' + p.url()); console.error((await p.textContent('body')).slice(0, 600)); } } catch {} process.exit(1); });
