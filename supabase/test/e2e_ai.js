// End-to-end: receiving through the AI operator (Dec 25: the old "Receive with AI" window is gone). The fake stack stands in for
// the AI with scripted answers (no real AI call), so this checks the website side: the receiver sheet download, Excel files read
// in the browser (UPC leading zeros kept), lot_load / lot_edit / lot_create, PDFs and photos, AI operator rules, lot defaults.
// Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const FIX = path.join(__dirname, 'fixtures');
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
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'inventory', p_value: { required_fields: ['received_qty'], show_suggest_max_units: 5, show_suggest_min_shows: 8, low_stock_default: 2 }, p_effective_from: null, p_reason: 'test' }));

  // New lot: no AI window any more, it points to the operator; the receiver count sheet still downloads
  await page.goto(BASE + '/#inventory/lots'); await page.waitForSelector('#newr');
  await page.click('#newr'); await page.waitForSelector('#rtpl');
  ok(await page.locator('#rai').count() === 0 && (await page.textContent('.modal')).includes('AI operator'), 'New lot has no "Receive with AI" button and points to the AI operator');
  const [dl] = await Promise.all([page.waitForEvent('download'), page.click('#rtpl')]);
  const tpl = fs.readFileSync(await dl.path());
  ok(tpl.slice(0, 2).toString() === 'PK' && dl.suggestedFilename() === 'TFD-Receiver-Count.xlsx', 'receiver count sheet downloads as Excel');
  await page.keyboard.press('Escape'); await page.evaluate(() => document.querySelectorAll('.modal-bg').forEach(x => x.remove()));

  // the browser's Excel reader (real-Excel style file: shared strings, split text runs, a number in E+ form)
  const csv = await page.evaluate(async b => xlsxToCSV(Uint8Array.from(atob(b), c => c.charCodeAt(0)).buffer), fs.readFileSync(path.join(FIX, 'receiver_count_excel_style.xlsx')).toString('base64'));
  const lines = csv.split('\n');
  ok(lines[0] === 'Brand,Model / Name,UPC,Received Qty,Unit Cost', 'Excel header row read: ' + lines[0]);
  ok(lines[1] === 'Testbrand,RB-T1 901 50 Black,0012345000017,2,40.5', 'text UPC keeps its leading zeros: ' + lines[1]);
  ok(lines[2] === 'Testbrand,,123456789012,1', 'a UPC stored as a number comes out as all its digits: ' + lines[2]);

  // AI operator rules (Settings → Inventory) + lot defaults
  await page.goto(BASE + '/#settings/inventory'); await page.waitForSelector('#airs');
  ok((await page.textContent('#main')).includes('AI operator rules'), 'Settings box is called AI operator rules');
  await page.fill('#air', '  Test rule A: brand names in capitals \n\nTest rule B: sizes are always in mm');
  await page.click('#airs'); await page.waitForFunction(() => document.querySelector('#air') && document.querySelector('#air').value.startsWith('Test rule A'));
  ok(await page.inputValue('#air') === 'Test rule A: brand names in capitals\nTest rule B: sizes are always in mm', 'rules saved (trimmed, blank line dropped)');
  await page.fill('#ld_category', 'Testcat Default'); await page.fill('#ld_retail', 'abc'); await page.click('#lds');
  await page.waitForFunction(() => document.body.textContent.includes('Retail price must be dollars'));
  ok(true, 'bad retail default refused');
  await page.fill('#ld_retail', '$120'); await page.click('#lds');
  await page.waitForFunction(() => document.querySelector('#ld_retail') && document.querySelector('#ld_retail').value === '120');
  ok(await page.inputValue('#ld_category') === 'Testcat Default', 'lot defaults saved');

  // receive the Excel count sheet in the operator chat
  await page.goto(BASE + '/#inventory/lots'); await page.waitForSelector('#opbtn'); await page.click('#opbtn');
  await page.setInputFiles('#opf', [path.join(FIX, 'receiver_count_sample.xlsx')]);
  await page.fill('#opm', 'receive this'); await page.click('#opsend');
  await page.waitForSelector('#op .opcard [data-yes]');
  const last = await lastCall();
  ok(last.guide.includes("# The admin's standing rules") && last.guide.includes('1. Test rule A: brand names in capitals\n2. Test rule B: sizes are always in mm'), 'the operator gets the rules in its instructions');
  const first = last.messages[0].content.map(c => c.text || '').join('\n');
  ok(first.includes('is a lot spreadsheet the app can read itself: 3 product rows') && !last.messages[0].content.some(c => c.type === 'document'), 'Excel sheet read by the page, only its shape goes to the AI');
  const load = last.messages.flatMap(m => Array.isArray(m.content) ? m.content : []).find(c => c.type === 'tool_result' && /loaded rows #1–#3/.test(c.content));
  ok(load && load.content.includes('(3 rows, 4 units, ') && load.content.includes('one quantity per item'), 'lot_load: 3 rows, 4 units; one quantity = both');
  const lotId = Number((await page.textContent('#oplog')).match(/Draft lot #(\d+) is made/)[1]);
  await page.click('#op .opcard [data-no]');   // don't confirm: look at the draft
  await page.waitForFunction(() => /I left it|Confirm failed|Lot confirmed|Done\./.test(document.querySelector('#oplog').textContent));
  await page.click('#opx');
  await page.goto(BASE + '/#inventory/lots/' + lotId); await page.waitForSelector('tr[data-lid]');
  const rows = page.locator('tr[data-lid]');
  ok(await rows.count() === 3, 'draft lot has 3 rows');
  ok(await rows.nth(0).locator('[data-f="unit_cost_cents"]').inputValue() === '40.50', 'cost carried over in dollars');
  ok(await rows.nth(0).locator('[data-f="upc"]').inputValue() === '0012345000017', 'UPC zeros kept on the draft');
  ok(await rows.nth(2).locator('[data-f="unit_cost_cents"]').inputValue() === '12.00', 'cost fixed in the chat lands on the draft');
  ok(await rows.nth(0).locator('[data-f="category"]').inputValue() === 'Testcat Default' && await rows.nth(0).locator('[data-f="retail_cents"]').inputValue() === '120.00', 'draft rows get the lot defaults');
  ok((await page.textContent('body')).includes('AI operator: receiver_count_sample.xlsx'), 'lot shows it came from the AI operator');
  const lot = await page.evaluate(id => rpc('tfd_receipt', { p_id: id }), lotId);
  ok(lot.status === 'draft' && lot.lines.every(l => l.invoiced_qty === l.received_qty), 'still a draft (Cancel on the card); invoiced follows received');

  // a PDF or photo invoice: the AI reads it and adds rows itself; the page keeps and checks them
  const pdf = await page.evaluate(async () => {
    OP.files.push({ file: new File(['%PDF-1.4 test'], 'invoice.pdf', { type: 'application/pdf' }), msg: 99 }); OP.lastFileMsg = 99;
    const a = await opLotLoad({ files: ['invoice.pdf'] });
    const b = opLotEdit({ start_over: true, add: [{ brand: 'Pdfbrand', upc: '700000009991', model: 'PB-1', received_qty: '2', unit_cost: '$15.50' }, { brand: 'Pdfbrand', upc: '700000009992', model: 'PB-2', received_qty: 'two', unit_cost: '9' }] });
    const c = opLotRows({ result_filter: 'PB-1' });
    return { a: a.text, b: b.text, c: c.text, rows: OP.lot.rows.map(r => [r.n, r.received_qty, r.unit_cost]) };
  });
  ok(pdf.a.includes('invoice.pdf is a PDF') && pdf.a.includes('lot_edit add'), 'lot_load on a PDF: the AI is told to read it and add the rows');
  ok(pdf.b.includes('#2: "two" isn\'t a valid received_qty') && pdf.rows[0][1] === 2 && pdf.rows[0][2] === 15.5 && pdf.rows[1][1] === null, 'added rows checked: a bad quantity is refused, not guessed');
  ok(pdf.b.includes('1 row(s) still missing something: #2 (received_qty)'), 'status names the row still missing something');
  ok(pdf.c.includes('PB-1') && !pdf.c.includes('PB-2,'), 'lot_rows filters');

  ok(!errs.length, 'no page errors: ' + errs.join(' | '));
  await browser.close();
  console.log('E2E AI RECEIVING PASSED');
})().catch(e => { console.error(e.message); process.exit(1); });
