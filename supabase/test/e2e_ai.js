// End-to-end: "Receive with AI" chat on New lot. The fake stack stands in for the AI server function with canned
// answers per turn (no real AI call), so this checks the website side: the receiver sheet download, Excel files read
// in the browser (UPC leading zeros kept), the conversation sent back each turn, rows updating, draft lot made.
// Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const FIX = path.join(__dirname, 'fixtures');
const shot = (page, n) => page.screenshot({ path: path.join(OUT, n + '.png'), fullPage: true });
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); console.log('ok -', m); };
const lastCall = async () => (await fetch(BASE + '/sb/functions/v1/_last')).json();

(async () => {
  const browser = await chromium.launch();
  const ctx = await browser.newContext({ viewport: { width: 1400, height: 900 }, acceptDownloads: true });
  const page = await ctx.newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.message)); page.on('console', m => { if (m.type() === 'error' && !/status of 40[03]/.test(m.text())) errs.push(m.text()); });
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');
  const xls = path.join(OUT, 'ai_old.xls'); fs.writeFileSync(xls, 'old excel');

  // the receiver count sheet download
  await page.goto(BASE + '/#inventory/lots'); await page.waitForSelector('#newr');
  await page.click('#newr'); await page.waitForSelector('#rai');
  const [dl] = await Promise.all([page.waitForEvent('download'), page.click('#rtpl')]);
  const tpl = fs.readFileSync(await dl.path());
  ok(tpl.slice(0, 2).toString() === 'PK' && dl.suggestedFilename() === 'TFD-Receiver-Count.xlsx', 'receiver count sheet downloads as Excel');

  // the browser's Excel reader (real-Excel style file: shared strings, split text runs, a number in E+ form)
  const csv = await page.evaluate(async b => xlsxToCSV(Uint8Array.from(atob(b), c => c.charCodeAt(0)).buffer), fs.readFileSync(path.join(FIX, 'receiver_count_excel_style.xlsx')).toString('base64'));
  const lines = csv.split('\n');
  ok(lines[0] === 'Brand,Model / Name,UPC,Received Qty,Unit Cost', 'Excel header row read: ' + lines[0]);
  ok(lines[1] === 'Testbrand,RB-T1 901 50 Black,0012345000017,2,40.5', 'text UPC keeps its leading zeros: ' + lines[1]);
  ok(lines[2] === 'Testbrand,,123456789012,1', 'a UPC stored as a number comes out as all its digits: ' + lines[2]);

  await page.click('#rai'); await page.waitForSelector('#aisend');
  await page.click('#aisend');
  ok((await page.textContent('#aie')).includes("Attach the receiver's count"), 'nothing to send: asks for the count sheet');
  await page.setInputFiles('#aif', [xls]); await page.click('#aisend');
  await page.waitForFunction(() => document.querySelector('#aie').textContent.includes('.xlsx'));
  ok(await page.locator('#aichat [data-who]').count() === 0, 'an old .xls is refused before sending, chat stays empty');

  // turn 1: the receiver's sheet alone (no invoice)
  await page.setInputFiles('#aif', [path.join(FIX, 'receiver_count_sample.xlsx')]);
  await page.fill('#aim', "Here's today's count from the receiver");
  await page.click('#aisend'); await page.waitForSelector('#aitbl tr[data-air]');
  let last = await lastCall();
  ok(last.turns.length === 1 && last.turns[0].files[0].media_type === 'text/plain', 'Excel sent as text');
  ok(last.turns[0].files[0].text.includes('0012345000017') && last.turns[0].files[0].text.includes('"RB-T2 002 52 Tortoise, ""Havana"""'), 'UPC zeros kept; commas and quotes escaped');
  ok(last.turns[0].text.startsWith("Here's today's count from the receiver\n\n[App] I loaded receiver_count_sample.xlsx myself") && last.turns[0].text.includes('rows #1–#3 (3 rows, 4 units, '), 'message sent with the app note: ' + last.turns[0].text.slice(0, 160));
  ok(last.turns[0].text.includes('only ONE quantity per item, it is both invoiced_qty and received_qty') && last.turns[0].text.includes('Supplier and invoice # are optional'), 'fixed receiving rules sent with the first message');
  ok(last.turns[0].files[0].text.startsWith('#,brand,upc,model,invoiced_qty,received_qty,unit_cost\n1,'), 'AI gets the numbered copy of the rows as loaded');
  ok((await page.textContent('#aichat')).includes('Loaded receiver_count_sample.xlsx: 3 rows, 4 units, '), 'app says what it loaded');
  ok((await page.textContent('#aichat')).includes('3 products, 4 units'), 'AI reply shows in the chat');
  ok(await page.locator('#aitbl tr[data-air]').count() === 3, '3 rows shown');
  ok((await page.textContent('#aiq')).includes('OB-9 Gold has no unit cost'), 'open question shown');
  ok(await page.inputValue('#aim') === '', 'message box cleared');
  await shot(page, 'ai1-chat');

  // turn 2: a correction in plain words
  await page.fill('#aim', 'OB-9 cost is 30, supplier is Test Optics');
  await page.press('#aim', 'Enter'); await page.waitForFunction(() => document.querySelector('#aichat').textContent.includes('OB-9 cost is now'));
  last = await lastCall();
  ok(last.turns.length === 3 && last.turns[1].role === 'assistant' && last.turns[1].content[0].type === 'text', 'the earlier AI answer is sent back unchanged');
  ok(last.turns[0].files.length === 1 && last.turns[2].files.length === 0, 'files sent with the turn they were attached to');
  ok((await page.textContent('#aitbl tr[data-air="3"]')).includes('$30.00'), 'row updated from the chat');
  ok((await page.textContent('#aiq')) === '', 'answered question is gone');
  ok(await page.inputValue('#as') === 'Test Optics', 'supplier filled from the chat');
  ok((await page.textContent('#aicost')).includes('$0.14'), 'running AI cost shown');
  await shot(page, 'ai2-chat');

  await page.click('#aigo'); await page.waitForSelector('#confirm');
  const rows = page.locator('tr[data-lid]');
  ok(await rows.count() === 3, 'draft lot has 3 rows');
  ok(await rows.nth(0).locator('[data-f="unit_cost_cents"]').inputValue() === '40.50', 'cost carried over in dollars');
  ok(await rows.nth(0).locator('[data-f="received_qty"]').inputValue() === '2' && await rows.nth(0).locator('[data-f="invoiced_qty"]').count() === 0 && (await page.evaluate(() => rpc('tfd_receipt', { p_id: Number(location.hash.split('/').pop()) }))).lines[0].invoiced_qty === 2, 'no Invoiced column; invoiced follows received behind the scenes (Kenny, Dec 25)');
  ok(await rows.nth(0).locator('[data-f="bin_code"]').inputValue() === 'Q-01', 'bin upper-cased');
  ok(await rows.nth(2).locator('[data-f="unit_cost_cents"]').inputValue() === '30.00', 'corrected cost on the draft');
  ok(await rows.nth(2).locator('[data-f="category"]').inputValue() === 'AI Cat' && await rows.nth(2).locator('[data-f="weight_oz"]').inputValue() === '2.5', 'category + weight from the chat land on the draft');
  ok((await page.textContent('body')).includes('AI receiving chat: receiver_count_sample.xlsx'), 'lot shows it came from the AI chat');
  await shot(page, 'ai3-draft');

  // standing rules (Settings → Inventory): saved once, sent with the first message of every new chat
  await page.goto(BASE + '/#settings/inventory'); await page.waitForSelector('#airs');
  await page.fill('#air', '  Test rule A: brand names in capitals \n\nTest rule B: sizes are always in mm');
  await page.click('#airs'); await page.waitForFunction(() => document.querySelector('#air') && document.querySelector('#air').value.startsWith('Test rule A'));
  ok(await page.inputValue('#air') === 'Test rule A: brand names in capitals\nTest rule B: sizes are always in mm', 'rules saved (trimmed, blank line dropped)');
  await page.goto(BASE + '/#inventory/lots'); await page.waitForSelector('#newr');
  await page.click('#newr'); await page.waitForSelector('#rai'); await page.click('#rai'); await page.waitForSelector('#aisend');
  await page.waitForFunction(() => document.querySelector('#airules').textContent.includes('2 AI receiving rules'));
  ok(true, 'chat says it follows 2 rules');
  await page.setInputFiles('#aif', [path.join(FIX, 'receiver_count_sample.xlsx')]);
  await page.fill('#aim', 'New count'); await page.click('#aisend'); await page.waitForSelector('#aitbl tr[data-air]');
  last = await lastCall();
  ok(last.turns[0].text.includes('1. Test rule A: brand names in capitals\n2. Test rule B: sizes are always in mm') && last.turns[0].text.includes('\n\nNew count\n\n[App] I loaded'), 'rules go with the first message');
  ok(!(await page.textContent('#aichat')).includes('Test rule A'), 'rules not shown as a chat bubble');
  await page.fill('#aim', 'OB-9 cost is 30'); await page.click('#aisend'); await page.waitForFunction(() => document.querySelectorAll('#aichat [data-who="ai"]').length === 2);
  last = await lastCall();
  ok(last.turns.length === 3 && last.turns[0].text.includes('Test rule A') && last.turns[2].text.startsWith('OB-9 cost is 30\n\n[App] The lot now has 6 rows') === false && last.turns[2].text.startsWith('OB-9 cost is 30\n\n[App]'), 'first message resent unchanged; later messages have no rules');

  // lot defaults (Settings → Inventory) fill blank cells on the draft
  const chatRows = await page.locator('#aitbl tr[data-air]').count();
  ok(chatRows === 3, 'second chat has rows');
  await page.evaluate(() => document.querySelector('.modal-bg, .modal')?.closest('[class*=modal]')?.remove());
  await page.goto(BASE + '/#settings/inventory'); await page.waitForSelector('#lds');
  await page.fill('#ld_category', 'Testcat Default'); await page.fill('#ld_retail', 'abc'); await page.click('#lds');
  await page.waitForFunction(() => document.body.textContent.includes('Retail price must be dollars'));
  ok(true, 'bad retail default refused');
  await page.fill('#ld_retail', '$120'); await page.click('#lds');
  await page.waitForFunction(() => document.querySelector('#ld_retail') && document.querySelector('#ld_retail').value === '120');
  ok(await page.inputValue('#ld_category') === 'Testcat Default', 'lot defaults saved');
  await page.goto(BASE + '/#inventory/lots'); await page.waitForSelector('#newr');
  await page.click('#newr'); await page.waitForSelector('#rai'); await page.click('#rai'); await page.waitForSelector('#aisend');
  await page.setInputFiles('#aif', [path.join(FIX, 'receiver_count_sample.xlsx')]); await page.click('#aisend'); await page.waitForSelector('#aitbl tr[data-air]');
  await page.click('#aigo'); await page.waitForSelector('#confirm');
  const r2 = page.locator('tr[data-lid]');
  ok(await r2.nth(0).locator('[data-f="category"]').inputValue() === 'Testcat Default' && await r2.nth(0).locator('[data-f="retail_cents"]').inputValue() === '120.00', 'draft rows get the defaults');
  ok(await r2.nth(0).locator('[data-f="upc"]').inputValue() !== '' && await r2.nth(0).locator('[data-f="unit_cost_cents"]').inputValue() === '40.50', 'UPC and cost still from the sheet');

  ok(!errs.length, 'no page errors: ' + errs.join(' | '));
  await browser.close();
  console.log('E2E AI RECEIVING PASSED');
})().catch(e => { console.error(e.message); process.exit(1); });
