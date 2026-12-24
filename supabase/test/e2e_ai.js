// End-to-end: "Let AI read it" on New lot. The fake stack stands in for the AI server function with a canned answer
// (no real AI call), so this checks the website side: files sent, review screen, draft lot made. Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const shot = (page, n) => page.screenshot({ path: path.join(OUT, n + '.png'), fullPage: true });
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); console.log('ok -', m); };

(async () => {
  const browser = await chromium.launch();
  const ctx = await browser.newContext({ viewport: { width: 1400, height: 900 } });
  const page = await ctx.newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.message)); page.on('console', m => { if (m.type() === 'error' && !/status of 40[03]/.test(m.text())) errs.push(m.text()); });
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');

  // synthetic files: a tiny PDF stand-in and a receiver CSV
  const pdf = path.join(OUT, 'ai_invoice.pdf'); fs.writeFileSync(pdf, '%PDF-1.4\n% synthetic test invoice\n%%EOF\n');
  const rcv = path.join(OUT, 'ai_receiver.csv'); fs.writeFileSync(rcv, 'Brand,UPC,Model #,Received Qty,Bin\nTestbrand,0012345000017,RB-T1,2,Q-01\n');
  const xls = path.join(OUT, 'ai_sheet.xlsx'); fs.writeFileSync(xls, 'not really excel');

  await page.goto(BASE + '/#inventory/lots'); await page.waitForSelector('#newr');
  await page.click('#newr'); await page.waitForSelector('#rai');
  await page.click('#rai');
  ok((await page.textContent('#rae')).includes('Attach the invoice'), 'nothing attached: asks for the invoice');
  await page.setInputFiles('#raf', [xls]); await page.click('#rai');
  await page.waitForFunction(() => document.querySelector('#rae').textContent.includes('CSV or PDF'));
  ok(true, 'a spreadsheet file asks for CSV or PDF');
  await page.setInputFiles('#raf', [pdf, rcv]);
  await page.fill('#ran', 'One extra Otherbrand frame came in');
  await page.click('#rai'); await page.waitForSelector('#aitbl');
  const last = await (await fetch(BASE + '/sb/functions/v1/_last')).json();
  ok(last.files.length === 2 && last.files[0].media_type === 'application/pdf' && Buffer.from(last.files[0].data, 'base64').toString().startsWith('%PDF'), 'PDF sent as base64');
  ok(last.files[1].media_type === 'text/plain' && last.files[1].text.includes('RB-T1'), 'receiver CSV sent as text');
  ok(last.note === 'One extra Otherbrand frame came in', 'note sent');
  const modalText = await page.textContent('.modal');
  ok(modalText.includes('2 things to check') && modalText.includes('freight'), 'review shows what AI flagged');
  ok(await page.inputValue('#as') === 'Test Optics' && await page.inputValue('#ai_i') === 'AI-1' && await page.inputValue('#ai_d') === new Date().toLocaleDateString('en-CA'), 'supplier + invoice # from the read, date received stays today');
  ok((await page.locator('#aitbl tr[data-air]').count()) === 3, '3 rows shown');
  ok((await page.textContent('#aitbl tr[data-air="2"]')).includes('Not on invoice') && (await page.textContent('#aitbl tr[data-air="2"]')).includes('pending'), 'extra item shows not on invoice, cost pending');
  ok(modalText.includes('about $0.07'), 'shows what the read cost');
  await shot(page, 'ai1-review');

  await page.click('#aigo'); await page.waitForSelector('#confirm');
  const rows = page.locator('tr[data-lid]');
  ok(await rows.count() === 3, 'draft lot has 3 rows');
  ok(await rows.nth(0).locator('[data-f="unit_cost_cents"]').inputValue() === '40.50', 'cost carried over in dollars');
  ok(await rows.nth(0).locator('[data-f="received_qty"]').inputValue() === '2' && await rows.nth(0).locator('[data-f="invoiced_qty"]').inputValue() === '3', 'counts carried over');
  ok(await rows.nth(0).locator('[data-f="bin_code"]').inputValue() === 'Q-01', 'bin upper-cased');
  ok(await rows.nth(2).locator('[data-f="not_on_invoice"]').isChecked(), 'extra row ticked Not on invoice');
  ok(await rows.nth(2).locator('[data-f="unit_cost_cents"]').getAttribute('placeholder') === 'pending', 'extra row cost pending');
  ok((await page.textContent('body')).includes('AI read: ai_invoice.pdf, ai_receiver.csv'), 'lot shows it came from the AI read');
  await shot(page, 'ai2-draft');

  ok(!errs.length, 'no page errors: ' + errs.join(' | '));
  await browser.close();
  console.log('E2E AI READER PASSED');
})().catch(e => { console.error(e.message); process.exit(1); });
