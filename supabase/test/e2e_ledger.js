// End-to-end: Ledger tab (you have / came in / went out; add expense, money in, moves, starting balance; More details) and logging a return (restock), Dashboard Refunds tile. Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const LOG = path.join(OUT, 'ledger.log'); fs.writeFileSync(LOG, '');
const log = m => fs.appendFileSync(LOG, m + '\n');
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); log('ok - ' + m); };
(async () => {
  const browser = await chromium.launch();
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 }, acceptDownloads: true })).newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.message)); page.on('dialog', d => d.accept('test reason'));
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');
  ok((await page.textContent('.tabs')).includes('Ledger'), 'Ledger tab for admins');
  await page.evaluate(() => server('POST', '/api/users', { name: 'Ally', login: 'ally', password: 'password123', role: 'streamer' }));
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'platform.tiktok', p_value: { label: 'TikTok', pct_sale_bp: 600, pct_ship_bp: 600, fixed_cents: 0, typical_ship_cents: 800 }, p_effective_from: null, p_reason: 'test' }));
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'inventory', p_value: { required_fields: ['received_qty'], show_suggest_max_units: 5, show_suggest_min_shows: 8, low_stock_default: 2 }, p_effective_from: null, p_reason: 'test' }));
  await page.evaluate(() => rpc('tfd_split_update', { p_whatnot_pct: 0, p_tiktok_pct: 100, p_reason: 'test' }));
  const sid = await page.evaluate(async () => {
    const id = await rpc('tfd_receipt_create', { p_supplier: 'Designer Eyes', p_invoice_no: 'L-1', p_date: '2026-11-28', p_lines: [{ brand: 'Ray-Ban', model: 'RB1', upc: '8001', color_name: 'Black', lens_size: '50', received_qty: 4, invoiced_qty: 4, unit_cost_cents: 5000, bin_code: 'Q-01' }], p_source_file: null });
    await rpc('tfd_receipt_confirm', { p_id: id });
    const ppl = await rpc('tfd_lineup_options', {});
    const ally = ppl.people.find(p => p.name === 'Ally').id;
    const s = await rpc('tfd_show_save', { p_id: null, p: { type: 'live', platform: 'tiktok', name: 'Ledger test', people: [{ profile_id: ally, role: 'streamer', hourly_cents: 3000, commission_bp: 100 }] } });
    await rpc('tfd_scan', { p_show: s, p_sku: '100001' });
    await rpc('tfd_show_end', { p_show: s, p_confirm: 'SHOW OVER' });
    await rpc('tfd_show_import', { p_show: s, p_file_name: 'x.csv', p_file_path: null, p_rows: [{ line: 1, order_id: 'LEDG-77', product_name: 'Part 1', part: 1, pull_no: 1, sale_cents: 12000, ship_cents: 700, tracking: 'TL1', package_key: 'TL1', buyer: 'ledgerbuyer', ship_name: 'Lee Dger' }] });
    const end = new Date(); await rpc('tfd_show_hours_save', { p_show: s, p_start: new Date(end - 3600e3).toISOString(), p_end: end.toISOString(), p_shifts: [] });
    await rpc('tfd_show_finalize', { p_show: s });
    const q = await rpc('tfd_pack_queue', {}); await rpc('tfd_pack_bulk', { p_ids: q.packages.map(p => p.id) });
    return s;
  });
  await page.goto(BASE + '/#ledger'); await page.waitForSelector('#ladd');
  const flat = t => t.replace(/\s+/g, ' ').replace(/(\d),(?=\d{3})/g, '$1').replace(/−/g, '-');
  const text = async sel => flat(await page.innerText(sel));
  const saved = async () => { await page.waitForSelector('#lsv', { state: 'detached' }); await page.waitForTimeout(400); };
  const menu = async id => { await page.click('#lmenu > summary'); await page.click(id); };
  ok(!(await page.isVisible('#laccts')) && !(await page.isVisible('#limp')), 'accounts, import and rules are tucked away');
  await page.click('#lmore > summary'); await page.waitForTimeout(100);
  const stats = async () => await text('.ledtop') + ' | ' + await text('#lstand');
  ok((await stats()).includes('Cash $0.00') && (await stats()).includes('Inventory value $150.00'), 'starts at $0 cash, $150 inventory (3 left × $50): ' + await stats());
  // add: inventory $200 out, payout $90 in
  await page.click('#ladd'); await page.selectOption('#lc', 'Inventory'); await page.fill('#lam', '200'); await page.fill('#lds', 'First pallet'); await page.click('#lsv');
  await page.waitForSelector('#lsv', { state: 'detached' }); await page.waitForTimeout(400);
  await page.click('#laddin'); await page.selectOption('#lc', 'Platform payout'); await page.fill('#lam', '90'); await page.fill('#lds', 'TikTok payout'); await page.click('#lsv');
  await page.waitForSelector('#lsv', { state: 'detached' }); await page.waitForTimeout(400);
  ok((await stats()).includes('You have -$110.00') && (await stats()).includes('Cash -$110.00'), 'cash = 90 − 200 = −110: ' + await stats());
  ok((await stats()).includes('Where we stand $40.00'), 'where we stand = −110 + 150 = 40');
  // log a return (restock)
  await menu('#lret'); await page.fill('#rq', 'LEDG'); await page.click('#rgo'); await page.waitForSelector('[data-pick]');
  await page.click('[data-pick]'); await page.click('#rdisp button[data-v="restock"]'); await page.click('#ry'); await page.waitForSelector('#ry', { state: 'detached' }); await page.waitForTimeout(600);
  const body = await text('#main');
  ok(body.includes('Refunds $120.00') && body.includes('for your info'), 'refund line tracked ($120)');
  ok((await stats()).includes('You have -$110.00') && (await stats()).includes('Cash -$110.00'), 'refund doesn\'t change cash');
  ok((await stats()).includes('Inventory value $200.00'), 'restocked unit back in inventory value ($200)');
  // Dashboard refunds tile
  await page.goto(BASE + '/#dashboard'); await page.waitForSelector('.tile');
  ok((await page.innerText('#main')).replace(/\s+/g, ' ').includes('Refunds 1 · $120.00'), 'Dashboard Refunds tile: 1 · $120');
  // edit an entry, undo the return
  await page.goto(BASE + '/#ledger'); await page.waitForSelector('[data-le]');
  await page.locator('tr', { hasText: 'First pallet' }).locator('[data-le]').click(); await page.fill('#lam', '250'); await page.click('#lsv'); await page.waitForSelector('#lsv', { state: 'detached' }); await page.waitForTimeout(400);
  ok((await stats()).includes('$160.00'), 'edit: cash now −160');
  await page.click('[data-ru]'); await page.fill('#ur', 'test'); await page.click('#uy'); await page.waitForSelector('#uy', { state: 'detached' }); await page.waitForTimeout(400);
  ok(!(await page.textContent('#main')).includes('Return: order'), 'return undone: refund line gone');
  const [dl] = await Promise.all([page.waitForEvent('download'), menu('#lexp')]);
  ok(fs.readFileSync(await dl.path(), 'utf8').includes('First pallet'), 'CSV export');
  // ---- 0032: accounts, tags, statement import, transfers, rules, balance check
  const tmp = n => path.join(OUT, n);
  fs.writeFileSync(tmp('wn_ledger.csv'), 'Created date,Amount,Listing ID,Order ID,Message,Status,Transaction type,Completed date\n'
    + '2026-12-06,800.00,L1,O-1,Sale,Completed,SALES,2026-12-06\n2026-12-06,-9.00,,O-1,Shipping label,Completed,ADJUSTMENT,2026-12-06\n'
    + '2026-12-07,-600.00,,,Payout,Completed,PAYOUT,2026-12-07\n2026-12-07,5.00,,,Promo credit,Completed,REWARD,2026-12-07\n2026-12-08,50.00,L2,O-2,Sale,Processing,SALES,\n');
  fs.writeFileSync(tmp('bank.csv'), 'Posting Date,Description,Debit,Credit\n12/08/2026,WHATNOT INC PAYOUT,,600.00\n12/09/2026,GUSTO PAYROLL 99,300.00,\n12/10/2026,ULINE SUPPLIES,"1,045.10",\n');
  await page.selectOption('#lp', 'all'); await page.waitForTimeout(500);
  await menu('#limp'); await page.setInputFiles('#ifile', tmp('wn_ledger.csv')); await page.waitForSelector('#iwn');
  let prev = (await page.innerText('#iprev')).replace(/\s+/g, ' ');
  ok(prev.includes('3 line(s)') && prev.includes('credit') && prev.includes('Processing'), 'Whatnot file: 3 lines, credit + processing left out: ' + prev);
  await page.click('#igo'); await page.waitForSelector('#igo', { state: 'detached' }); await page.waitForTimeout(500);
  await menu('#limp'); await page.setInputFiles('#ifile', tmp('bank.csv')); await page.waitForSelector('#mdeb');
  prev = (await page.innerText('#iprev')).replace(/\s+/g, ' ');
  ok(prev.includes('3 line(s)') && prev.includes('+$600.00') && prev.includes('$1,345.10') === false && prev.includes('1345.10'), 'bank file: debit/credit columns read: ' + prev);
  await page.click('#igo'); await page.waitForSelector('#igo', { state: 'detached' }); await page.waitForTimeout(500);
  let body2 = await text('#main');
  ok((await page.locator('#ltable tr', { hasText: 'Whatnot balance → Bank' }).count()) === 1, 'payout is one line in the list: Whatnot balance → Bank');
  ok(body2.includes('Moved between accounts $600.00'), 'transfer shown apart, not income');
  ok(body2.includes('Came in $890.00'), 'income = TikTok payout 90 + Whatnot sale 800 (payout not counted twice): ' + body2.slice(0, 900));
  ok(body2.includes('2 line(s) not sorted yet'), 'label adjustment + Uline need review');
  // re-import: nothing doubles
  await menu('#limp'); await page.setInputFiles('#ifile', tmp('bank.csv')); await page.waitForSelector('#mdeb'); await page.click('#igo'); await page.waitForSelector('#igo', { state: 'detached' }); await page.waitForTimeout(500);
  ok((await page.innerText('#main')).includes('2 line(s) not sorted yet'), 're-import adds nothing');
  // sort the Uline line and make a rule
  await page.locator('tr', { hasText: 'ULINE SUPPLIES' }).locator('[data-le]').click();
  await page.selectOption('#lc', 'Shipping & supplies'); await page.fill('#ltg', 'Supplies'); await page.check('#lmr'); await page.fill('#lmt', 'ULINE'); await page.click('#lsv');
  await page.waitForSelector('#lsv', { state: 'detached' }); await page.waitForTimeout(500);
  ok((await page.innerText('#main')).includes('1 line(s) not sorted yet'), 'one left to review');
  await menu('#lrules'); await page.waitForSelector('#rm');
  ok((await page.innerText('.modal')).includes('ULINE'), 'rule saved'); await page.click('.modal [data-close]');
  // tag filter
  await page.selectOption('#ltag', 'Gusto'); await page.waitForTimeout(500);
  ok((await page.locator('#ltable tr').count()) === 2, 'filter by tag: 1 Gusto line');
  await page.selectOption('#ltag', ''); await page.waitForTimeout(500);
  // balance check: Whatnot = 800 − 9 − 600 = 191
  await page.locator('#laccts .tile', { hasText: 'Whatnot balance' }).locator('[data-chk]').click();
  await page.fill('#cdt', '2026-12-31'); await page.fill('#cbal', '191.00'); await page.click('#cgo'); await page.waitForSelector('.note.ok');
  await page.click('.modal [data-close]'); await page.waitForTimeout(500);
  ok((await page.innerText('#laccts')).includes('Matches the statement'), 'Whatnot balance matches');
  // manual transfer: pay the card from the bank
  await menu('#lmove'); await page.selectOption('#lac', { label: 'Bank' }); await page.fill('#lam', '100');
  await page.selectOption('#loa', { label: 'Business card' }); await page.fill('#lds', 'Card bill'); await page.click('#lsv');
  await page.waitForSelector('#lsv', { state: 'detached' }); await page.waitForTimeout(500);
  ok((await page.innerText('#laccts')).replace(/\s+/g, ' ').includes('Business card $100.00'), 'card got the transfer');
  { const b = await text('#main'); ok(b.includes('Moved between accounts $700.00'), 'still not income: ' + b.slice(0, 1200)); }
  // the first real one: $1,000 of packing material, paid from the bank
  const outBefore = Number((await text('#tout')).match(/Went out \$([\d.]+)/)[1]);
  await page.click('#ladd');
  ok((await page.locator('.modal input:visible, .modal select:visible').count()) === 5, 'Add expense asks for 5 things');
  await page.fill('#lam', '1,000'); await page.fill('#lds', 'Packing material'); await page.click('#lsv');
  ok((await page.textContent('#le')) === 'Pick a type', 'type is never guessed'); await page.waitForTimeout(900);
  await page.selectOption('#lc', 'Shipping & supplies'); await page.click('#lsv'); await saved();
  ok(Math.abs(Number((await text('#tout')).match(/Went out \$([\d.]+)/)[1]) - outBefore - 1000) < 0.005, 'Went out up by exactly $1,000');
  { const row = await text('#ltable tr:has-text("Packing material")'); ok(row.includes('Packing & shipping supplies') && row.includes('-$1000.00') && row.includes('Bank'), 'expense line: ' + row); }
  // starting balance: type what's there now, the balance then matches; profit doesn't move
  const inBefore = await text('#tin'), outNow = await text('#tout');
  await menu('#lstart'); await page.fill('.modal .f:has-text("Bank") input', '2,500'); await page.fill('.modal .f:has-text("Business card") input', '40');
  ok((await page.innerText('.modal')).includes('so it starts at'), 'shows how it gets there');
  await page.click('#ssv'); await page.waitForSelector('#ssv', { state: 'detached' }); await page.waitForTimeout(500);
  { const a = await text('#laccts'); ok(a.includes('Bank $2500.00') && a.includes('Business card -$40.00'), 'accounts now match what was typed: ' + a); }
  ok(await text('#tin') === inBefore && await text('#tout') === outNow, 'starting balance is not income or expense');
  await menu('#lstart'); await page.waitForSelector('#ssv'); ok((await page.locator('.modal [data-now]').count()) === 1 && (await page.locator('.modal [data-oe]').count()) === 2, 'set once: then it offers Edit, not a second one');
  await page.click('.modal [data-close]');
  // one account only, and back
  await page.selectOption('#lacc', { label: 'Bank' }); await page.waitForSelector('#lclear'); await page.click('#lclear'); await page.waitForSelector('#lclear', { state: 'detached' });
  if (process.env.SHOTS) {
    const shot = async n => page.screenshot({ path: process.env.SHOTS + n });
    await page.click('#lmore > summary'); await page.evaluate(() => scrollTo(0, 0)); await page.waitForTimeout(200); await shot('/page.png');
    await page.click('#lmenu > summary'); await shot('/menu.png'); await page.click('#lmenu > summary');
    await page.click('#ladd'); await shot('/add.png'); await page.click('.modal [data-close]');
    await menu('#lmove'); await shot('/move.png'); await page.click('.modal [data-close]');
    await menu('#lstart'); await page.waitForSelector('#ssv'); await shot('/start.png'); await page.click('.modal [data-close]');
    await page.click('#lmore > summary'); await page.locator('#lmore').scrollIntoViewIfNeeded(); await page.evaluate(() => scrollTo(0, 9999)); await shot('/more.png');
    await page.setViewportSize({ width: 390, height: 800 }); await page.evaluate(() => scrollTo(0, 0)); await page.waitForTimeout(200); await shot('/phone.png');
    await page.click('#lmenu > summary'); await shot('/phonemenu.png');
  }
  ok(errs.length === 0, 'no page errors ' + errs.join(' | '));
  log('LEDGER E2E PASSED'); await browser.close(); process.exit(0);
})().catch(e => { log(e.message); process.exit(1); });
