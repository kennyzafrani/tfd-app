// End-to-end: the AI operator (one chat under the tabs that can do anything in the app). The fake stack stands in for the
// ai-operator server function with scripted answers (no real AI), so this checks the website side:
//  - coverage: every database action the website uses is in the operator's tool list (or deliberately skipped), and the
//    tool arguments match the database exactly (so a new feature can't be left out by accident)
//  - look tools run on their own, with result_filter; change tools wait for Confirm, and Cancel does nothing
//  - a show made from the chat; receiving a lot from files attached in the chat; the chat survives changing tabs
// Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path'); const { execFileSync } = require('child_process');
const OUT = __dirname; const BASE = 'http://localhost:8899'; const PUB = path.join(__dirname, '../../public');
const shot = (page, n) => page.screenshot({ path: path.join(OUT, n + '.png'), fullPage: false });
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); console.log('ok -', m); };
const lastCall = async () => (await fetch(BASE + '/sb/functions/v1/_last')).json();

(async () => {
  // ---- coverage (no browser needed)
  const { OP_TOOLS, OP_SKIP } = require(path.join(PUB, 'operator_tools.js'));
  const { OP_ARGS } = require(path.join(PUB, 'operator_args.js'));
  const used = new Set();
  for (const f of fs.readdirSync(PUB).filter(f => f.endsWith('.js') && !f.startsWith('operator'))) for (const m of fs.readFileSync(path.join(PUB, f), 'utf8').matchAll(/'(tfd_[a-z0-9_]+)'/g)) if (OP_ARGS[m[1]]) used.add(m[1]);
  const missing = [...used].filter(f => !OP_TOOLS[f]);
  ok(missing.length === 0, `every action the website uses (${used.size}) is in the operator's tools` + (missing.length ? ': MISSING ' + missing.join(', ') : ''));
  const unknown = Object.keys(OP_TOOLS).filter(f => !OP_ARGS[f]);
  ok(unknown.length === 0, 'every operator tool is a real database function' + (unknown.length ? ': ' + unknown.join(', ') : ''));
  const loose = Object.keys(OP_ARGS).filter(f => !OP_TOOLS[f] && !OP_SKIP.includes(f));
  ok(loose.length === 0, `every database function is either a tool or deliberately skipped (${Object.keys(OP_TOOLS).length} tools, ${OP_SKIP.length} skipped)` + (loose.length ? ': ' + loose.join(', ') : ''));
  ok(Object.values(OP_TOOLS).every(([k]) => ['look', 'draft', 'change'].includes(k)), 'every tool is look, draft or change');
  const fresh = path.join(OUT, 'operator_args.check.js');
  execFileSync('bash', [path.join(__dirname, 'gen_operator_args.sh'), 'tfd_e2e', fresh]);
  ok(fs.readFileSync(fresh, 'utf8') === fs.readFileSync(path.join(PUB, 'operator_args.js'), 'utf8'), 'operator_args.js matches the database (run gen_operator_args.sh after a migration)');
  fs.unlinkSync(fresh);

  const browser = await chromium.launch();
  const ctx = await browser.newContext({ viewport: { width: 1400, height: 900 } });
  const page = await ctx.newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.message)); page.on('console', m => { if (m.type() === 'error' && !/status of 40[03]/.test(m.text())) errs.push(m.text()); });
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');
  await page.evaluate(() => server('POST', '/api/users', { name: 'Miri', login: 'miri', password: 'password123', role: 'streamer' }));
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'platform.whatnot', p_value: { label: 'Whatnot', pct_sale_bp: 490, pct_ship_bp: 0, fixed_cents: 30, typical_ship_cents: 800 }, p_effective_from: null, p_reason: 'test' }));
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'inventory', p_value: { required_fields: ['received_qty'], show_suggest_max_units: 5, show_suggest_min_shows: 8, low_stock_default: 2 }, p_effective_from: null, p_reason: 'test' }));
  const sku = await page.evaluate(async () => {
    const id = await rpc('tfd_receipt_create', { p_supplier: 'Designer Eyes', p_invoice_no: 'P-1', p_date: '2026-11-28', p_lines: [
      { brand: 'Ray-Ban', model: 'RB1', upc: '7001', received_qty: 6, invoiced_qty: 6, unit_cost_cents: 5000, bin_code: 'Q-01' },
      { brand: 'Ray-Ban', model: 'RB2', upc: '7002', received_qty: 3, invoiced_qty: 3, unit_cost_cents: 5000, bin_code: 'Q-01' }], p_source_file: null });
    await rpc('tfd_receipt_confirm', { p_id: id });
    return (await rpc('tfd_stock')).find(x => x.upc === '7001').sku;
  });
  const onHand = () => page.evaluate(s => rpc('tfd_stock').then(r => r.find(x => x.sku === s).on_hand), sku);
  await page.goto(BASE + '/#dashboard'); await page.waitForSelector('#opbtn');

  // open it from the bottom of the left menu
  ok(await page.isHidden('#op'), 'operator starts closed');
  await page.click('#opbtn'); await page.waitForSelector('#op:not(.hidden)');
  ok(true, 'AI operator opens from the left menu');

  // a look: runs by itself, filtered
  await page.fill('#opm', 'How many Ray-Ban RB1 do I have?'); await page.press('#opm', 'Enter');
  await page.waitForFunction(() => document.querySelector('#oplog').textContent.includes('matching SKU'));
  let last = await lastCall();
  ok(last.tools.length > 130 && last.tools.every(t => /^[a-z][a-z0-9_]*$/.test(t.name) && t.input_schema.type === 'object'), `${last.tools.length} tools sent`);
  const adj = last.tools.find(t => t.name === 'tfd_adjust');
  ok(adj.input_schema.required.includes('change_summary') && adj.input_schema.required.includes('p_sku') && !adj.input_schema.required.includes('p_note'), 'change tools need a change summary; required args from the database');
  ok(last.tools.find(t => t.name === 'lot_load') && last.tools.find(t => t.name === 'lot_create') && last.tools.find(t => t.name === 'import_show_file') && last.guide.includes('Money is in cents'), 'page tools + app guide sent');
  ok(last.messages.length === 3 && last.messages[1].content[0].type === 'thinking' && last.messages[2].content[0].type === 'tool_result', 'AI answer sent back unchanged, then the tool result');
  const res1 = JSON.parse(last.messages[2].content[0].content);
  ok(res1.length === 1 && res1[0].upc === '7001', 'result_filter kept only the matching SKU');
  ok(last.messages[0].content[0].text.includes('[App] Now:') && last.messages[0].content[0].text.includes('Page open: #dashboard'), 'the app adds the time and page');
  ok((await page.textContent('#oplog')).includes(`${sku} 6 on hand`) && (await page.textContent('#oplog')).includes('Looked up stock'), 'answer + what it looked up shown');

  // a change: Cancel does nothing
  await page.fill('#opm', `remove 1 of ${sku}, damaged`); await page.click('#opsend');
  await page.waitForSelector('.opb.opcard [data-yes]');
  ok((await page.textContent('.opb.opcard')).includes(`Remove 1 unit of SKU ${sku} (damaged).`), 'change card shows the summary');
  ok(await onHand() === 6, 'nothing changed before Confirm');
  await shot(page, 'op1-card');
  await page.click('.opb.opcard [data-no]');
  await page.waitForFunction(() => document.querySelector('#oplog').textContent.includes('left it as it is'));
  ok(await onHand() === 6, 'Cancel: stock unchanged');
  last = await lastCall();
  ok(/clicked Cancel/.test(last.messages[last.messages.length - 1].content[0].content), 'the AI is told it was cancelled');
  // Confirm does it
  await page.fill('#opm', `remove 1 of ${sku}, damaged`); await page.click('#opsend');
  await page.waitForSelector('.opb.opcard:last-child [data-yes]'); await page.click('.opb.opcard:last-child [data-yes]');
  await page.waitForFunction(() => document.querySelector('#oplog').textContent.includes('Removed 1 unit'));
  ok(await onHand() === 5, 'Confirm: 1 unit removed (6 → 5)');
  const act = await page.evaluate(() => rpc('tfd_activity', { p_filters: { tab: 'Inventory' } }));
  ok(JSON.stringify(act).includes('damaged'), 'it is in the Activity Log like a button click');

  // the chat survives changing tabs
  await page.click('.tabs a[href="#shows"]'); await page.waitForSelector('#main .head');
  ok(await page.isVisible('#op') && (await page.textContent('#oplog')).includes('Removed 1 unit'), 'chat stays open across tabs');

  // make a show from the chat (look lineup → change card → live)
  await page.fill('#opm', 'make a Whatnot show with Miri'); await page.click('#opsend');
  await page.waitForSelector('.opb.opcard:last-child [data-yes]');
  ok((await page.textContent('.opb.opcard:last-child')).includes('with Miri as streamer'), 'show card names the streamer from the lineup lookup');
  await page.click('.opb.opcard:last-child [data-yes]');
  await page.waitForFunction(() => /Show #\d+ is live/.test(document.querySelector('#oplog').textContent));
  const shows = await page.evaluate(() => rpc('tfd_shows'));
  ok(JSON.stringify(shows).includes('Operator test show'), 'the show exists');

  // a supplier's own invoice layout (synthetic, same shape as a real one): Barcode / Nome brand / DESCRIPTION / QUANTITY / PRICE,
  // a totals line at the bottom, model+color+size packed in the description, two rows that are the same product
  const vend = await page.evaluate(() => aiSheet('\uFEFFBarcode,Nome brand,DESCRIPTION,COO,TYPE,QUANTITY,MATERIAL,PRICE ,TOTAL \n' +
    '700000000011,Testbrand,TBR FRAME TB 0018 FWM 49 19 145,CN,FRAME,2,PLASTIC, $30.46 , $60.92 \n' +
    '700000000028,Otherbrand,OTB SUN OB1076-N 52E 54 22 145,IT,SUN,1,PLASTIC, $85.68 , $85.68 \n' +
    '700000000035,Otherbrand,OTB SUN OB0528 50F 70 5 120,IT,SUN,1,PLASTIC, $10.00 , $10.00 \n' +
    '700000000042,Otherbrand,OTB SUN OB0528 50F 70 5 120,IT,SUN,1,PLASTIC, $12.00 , $12.00 \n' +
    '700000000059,Clipco,CLC CLIP-ON CLX14CC99PLA0011045 00 00 000,IT,CLIP-ON,3,PLASTIC, $5.00 , $15.00 \n' +
    ',,,,,8,,," $183.60 "\n'));
  ok(vend && vend.rows.length === 5 && vend.totals.length === 1 && vend.totals[0].qty === 8, 'vendor file: 5 products loaded, the totals line left out (8 units)');
  ok(vend.rows[0].brand === 'Testbrand' && vend.rows[0].upc === '700000000011' && vend.rows[0].unit_cost === 30.46 && vend.rows[0].invoiced_qty === 2 && vend.rows[0].received_qty === 2, 'Barcode / Nome brand / PRICE / QUANTITY understood; one quantity = invoiced and received');
  ok(vend.rows[0].model === 'TB 0018' && vend.rows[0].color_code === 'FWM' && vend.rows[0].lens_size === '49' && vend.rows[1].model === 'OB1076-N' && vend.rows[2].lens_size === '70', 'description split into model / color / size where it fits exactly');
  ok(vend.rows[4].model === 'CLC CLIP-ON CLX14CC99PLA0011045 00 00 000' && vend.split.left.length === 1, 'a description that doesn\'t fit is left whole for the AI');
  ok(vend.dups.length === 1 && vend.dups[0][0] === 2 && vend.dups[0][1] === 3 && vend.rows[3].color_code === '50F-0042' && vend.rows[2].color_code === '50F', 'same product, different barcode: second one\'s color code gets the last 4 barcode digits (Kenny\'s rule)');
  ok(vend.extra.includes('COO') && vend.extra.includes('TYPE') && vend.extra.includes('DESCRIPTION (as on the file)'), 'the file\'s other columns are kept for the AI');

  // receiving from files attached in the chat, all the way in the chat: load (page reads the rows) → fix → draft → Confirm card → stock
  const csv = path.join(OUT, 'op_count.csv');
  fs.writeFileSync(csv, 'Brand,Model / Name,UPC,Received Qty,Unit Cost\nTestbrand,RB-T1 901 50 Black,0012345000017,2,40.5\nTestbrand,RB-T2,123456789012,1,20\nTestbrand,OB-9,555000111333,1,\n');
  await page.setInputFiles('#opf', [csv]);
  ok((await page.textContent('#opfiles')).includes('op_count.csv'), 'attached file shown');
  await page.fill('#opm', 'receive this lot'); await page.click('#opsend');
  await page.waitForSelector('#op .opcard [data-yes]');
  const calls = await page.evaluate(() => OP.msgs);
  const userWithFile = calls.filter(m => m.role === 'user').find(m => JSON.stringify(m).includes('op_count.csv'));
  ok(JSON.stringify(userWithFile).includes('is a lot spreadsheet the app can read itself') && !userWithFile.content.some(c => c.type === 'document'), 'the AI gets the sheet\'s shape, not the whole file');
  const loadRes = calls.flatMap(m => Array.isArray(m.content) ? m.content : []).find(c => c.type === 'tool_result' && /loaded rows #1–#3/.test(c.content));
  ok(loadRes && /#3 \(unit_cost\)/.test(loadRes.content) && /OB-9/.test(loadRes.content) && !/RB-T2/.test(loadRes.content.split('Rows that need a look')[1] || 'RB-T2'), 'lot_load: summary + only the row that needs a look');
  ok(/Draft lot #\d+ is made/.test(await page.textContent('#oplog')), 'the operator made the draft lot itself (no extra window)');
  ok(await page.locator('#aitbl').count() === 0, 'no receiving window opened');
  const lotId = Number((await page.textContent('#oplog')).match(/Draft lot #(\d+) is made/)[1]);
  let lot = await page.evaluate(id => rpc('tfd_receipt', { p_id: id }), lotId);
  ok(lot.status === 'draft' && lot.lines.length === 3 && lot.supplier === 'Test Optics' && lot.lines.find(l => l.upc === '555000111333').unit_cost_cents === 1200, 'draft lot has the 3 rows, the fixed cost and the supplier');
  await page.click('#op .opcard [data-yes]');
  await page.waitForFunction(() => /Lot confirmed|Confirm failed/.test(document.querySelector('#oplog').textContent));
  ok((await page.textContent('#oplog')).includes('Lot confirmed'), 'Confirm in the chat puts the lot into stock: ' + ((await page.textContent('#oplog')).match(/Confirm failed.*/) || [''])[0].slice(0, 200));
  lot = await page.evaluate(id => rpc('tfd_receipt', { p_id: id }), lotId);
  ok(lot.status === 'confirmed', 'lot is confirmed');

  // a tool call that leaves out arguments with no default (Dec 25 bug: ledger entry without p_id / p_other_account) still runs
  const acct = Number(execFileSync('psql', ['-h', '/home/postgres', '-p', '5499', '-U', 'postgres', '-d', 'tfd_e2e', '-Atc', 'select min(id) from ledger_accounts']).toString().trim());
  const pend = page.evaluate(a => opRun('tfd_ledger_entry_save', { p_date: '2026-12-24', p_account: a, p_direction: 'out', p_category: 'Shipping & supplies', p_amount_cents: 100000, p_tag: '', p_description: 'test supplies', change_summary: 'Add $1,000.00 out' }), acct);
  await page.waitForTimeout(1000);   // two Confirm buttons with the same text within 0.8 s count as a double-click (e2e_dbl)
  await page.evaluate(() => { const b = [...document.querySelectorAll('#op .opcard [data-yes]')]; b[b.length - 1].click(); });
  const led = await pend;
  ok(!led.err && !/Could not find/.test(led.text), 'ledger entry from the operator saves with blanks left out: ' + led.text.slice(0, 120));
  const extra = await page.evaluate(() => opRun('tfd_stock', { made_up_arg: 1, result_filter: '7001' }));
  ok(!extra.err, 'an argument the function does not have is dropped, not sent');

  // a plain answer with a table
  await page.fill('#opm', 'what is my profit this month'); await page.click('#opsend');
  await page.waitForSelector('#oplog .optbl');
  ok((await page.textContent('#oplog .optbl')).includes('$1.00'), 'tables in answers are drawn');
  ok((await page.textContent('#opcost')).includes('$0.'), 'running cost shown');
  await shot(page, 'op2-chat');

  // New chat clears it
  page.once('dialog', d => d.accept()); await page.click('#opnew');
  ok((await page.textContent('#oplog')).includes('New chat'), 'New chat clears the conversation');

  // streamers don't get it
  await page.evaluate(() => signOut()); await page.goto(BASE); await page.waitForSelector('#lu');
  await page.fill('#lu', 'miri'); await page.fill('#lp', 'password123'); await page.click('button[type=submit]');
  await page.waitForSelector('.tabs');
  ok(await page.locator('#opbtn').count() === 0, 'streamer: no AI operator button');
  const r403 = await page.evaluate(() => aiCall('ai-operator', { messages: [{ role: 'user', content: [{ type: 'text', text: 'hi' }] }] }).then(() => 'ok', e => e.message));
  ok(r403 === 'Admins only', 'streamer: server refuses the operator');

  fs.unlinkSync(csv);
  ok(errs.length === 0, 'no page errors' + (errs.length ? ': ' + errs.join(' | ') : ''));
  await browser.close();
  console.log('ALL OPERATOR CHECKS PASSED');
})().catch(e => { console.error(e); process.exit(1); });
