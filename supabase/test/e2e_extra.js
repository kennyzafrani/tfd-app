// End-to-end (0029): "Extra units go to" in Settings, per lot at confirm, per Update; Platforms filters by lot / supplier / brand
// and "Move selected…" (all, N per SKU, this lot's units). Synthetic data only.
const { chromium } = require('playwright');
const fs = require('fs'); const path = require('path');
const OUT = __dirname; const BASE = 'http://localhost:8899';
const LOG = path.join(OUT, 'extra.log'); fs.writeFileSync(LOG, '');
const log = m => fs.appendFileSync(LOG, m + '\n');
const ok = (c, m) => { if (!c) throw new Error('FAILED: ' + m); log('ok - ' + m); };
(async () => {
  const browser = await chromium.launch();
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
  const errs = []; page.on('pageerror', e => errs.push(e.stack)); page.on('dialog', d => d.accept());
  await page.goto(BASE);
  await page.fill('#sn', 'Kenny'); await page.fill('#se_', 'kenny@example.com'); await page.fill('#sp', 'password123'); await page.click('#sb');
  await page.waitForSelector('.tabs');
  await page.evaluate(() => rpc('tfd_set_setting', { p_key: 'inventory', p_value: { required_fields: ['received_qty'], show_suggest_max_units: 5, show_suggest_min_shows: 8, low_stock_default: 2 }, p_effective_from: null, p_reason: 'test' }));
  // Settings → Inventory: default is Whatnot; switch to TikTok
  await page.goto(BASE + '/#settings/inventory'); await page.waitForSelector('#sxt');
  ok(await page.inputValue('#sxt') === 'whatnot', 'Settings: extra units default to Whatnot');
  await page.selectOption('#sxt', 'tiktok'); await page.click('#sxs'); await page.waitForTimeout(800); await page.waitForSelector('#sxt');
  ok(await page.inputValue('#sxt') === 'tiktok', 'Settings: switched to TikTok');
  // two draft lots from two suppliers
  const [l1, l2] = await page.evaluate(async () => {
    const mk = (sup, inv, lines) => rpc('tfd_receipt_create', { p_supplier: sup, p_invoice_no: inv, p_date: '2026-12-12', p_lines: lines, p_source_file: null });
    const a = await mk('Good Supplier', 'E-1', [
      { brand: 'Ferragamo', model: 'F1', upc: '8001', name: 'Ferragamo One', received_qty: 5, invoiced_qty: 5, unit_cost_cents: 9000, bin_code: 'Q-01' },
      { brand: 'Gucci', model: 'G1', upc: '8002', name: 'Gucci One', received_qty: 1, invoiced_qty: 1, unit_cost_cents: 9000, bin_code: 'Q-01' }]);
    const b = await mk('Other Supplier', 'E-2', [
      { brand: 'Prada', model: 'P1', upc: '8003', name: 'Prada One', received_qty: 3, invoiced_qty: 3, unit_cost_cents: 4000, bin_code: 'Q-01' }]);
    return [a, b];
  });
  // confirm lot 1 from its page: dialog defaults to TikTok, pick Whatnot for this lot
  await page.goto(BASE + '/#inventory/lots/' + l1); await page.waitForSelector('#confirm');
  await page.click('#confirm'); await page.waitForSelector('#cex');
  ok(await page.inputValue('#cex') === 'tiktok', 'confirm dialog shows the default (TikTok)');
  await page.selectOption('#cex', 'whatnot'); await page.click('#cy'); await page.waitForSelector('#cy', { state: 'detached' }); await page.waitForSelector('text=confirmed by'); await page.waitForTimeout(300);
  // lot 2 confirmed with the default (TikTok)
  await page.goto(BASE + '/#inventory/lots/' + l2); await page.waitForSelector('#confirm');
  await page.click('#confirm'); await page.waitForSelector('#cex'); await page.click('#cy'); await page.waitForSelector('#cy', { state: 'detached' }); await page.waitForSelector('text=confirmed by'); await page.waitForTimeout(300);
  await page.goto(BASE + '/#inventory/platforms'); await page.waitForSelector('#ptbl tr[data-k]');
  const cnt = async k => page.evaluate(k => { const tr = document.querySelector(`#ptbl tr[data-k="${k}"]`); return tr.querySelector('.pw').value + '/' + tr.querySelector('.pt').value + '/' + tr.querySelector('.pun').textContent; }, k);
  ok(await cnt('100001') === '3/2/0' && await cnt('100002') === '1/0/0', 'lot 1 extra units → Whatnot (its own choice): ' + await cnt('100001') + ' ' + await cnt('100002'));
  ok(await cnt('100003') === '1/2/0', 'lot 2 extra unit → TikTok (default): ' + await cnt('100003'));
  ok((await page.textContent('.panel')).includes('go to TikTok'), 'page says where extra units go');
  // filters
  await page.selectOption('#psup', 'Other Supplier'); ok((await page.locator('#ptbl tr[data-k]').count()) === 1, 'supplier filter');
  await page.selectOption('#psup', ''); await page.selectOption('#pbr', 'Gucci'); ok((await page.locator('#ptbl tr[data-k]').count()) === 1, 'brand filter');
  await page.selectOption('#pbr', ''); await page.selectOption('#plot', String(l1));
  ok((await page.locator('#ptbl tr[data-k]').count()) === 2 && (await page.textContent('#ptbl')).includes('5 left from this lot'), 'lot filter shows that lot\'s SKUs and units left');
  // move that lot's units → TikTok
  await page.check('#pall'); await page.click('#pmv'); await page.waitForSelector('#mto');
  await page.selectOption('#mto', 'tiktok'); await page.selectOption('#mmd', 'lot'); await page.click('#my'); await page.waitForTimeout(900);
  await page.waitForSelector('#ptbl tr[data-k]');
  ok(await cnt('100001') === '0/5/0' && await cnt('100002') === '0/1/0', 'lot 1\'s units moved to TikTok: ' + await cnt('100001') + ' ' + await cnt('100002'));
  // 2 per SKU → Unassigned from TikTok
  await page.selectOption('#plot', ''); await page.check('.psel[value="100001"]'); await page.click('#pmv'); await page.waitForSelector('#mto');
  await page.selectOption('#mto', 'unassigned'); await page.selectOption('#mfr', 'tiktok'); await page.selectOption('#mmd', 'n'); await page.fill('#mn', '2');
  await page.click('#my'); await page.waitForTimeout(900); await page.waitForSelector('#ptbl tr[data-k]');
  ok(await cnt('100001') === '0/3/2', '2 per SKU TikTok → Unassigned: ' + await cnt('100001'));
  // Update dialog asks where extras go, default from Settings; choose Whatnot for this run
  await page.fill('#pw', '50'); await page.fill('#pt', '50'); await page.click('#pupd'); await page.waitForSelector('#uex');
  ok(await page.inputValue('#uex') === 'tiktok', 'Update dialog defaults to the setting');
  await page.selectOption('#uex', 'whatnot'); await page.click('#uy'); await page.waitForTimeout(900); await page.waitForSelector('#ptbl tr[data-k]');
  ok(await cnt('100001') === '3/2/0' && await cnt('100002') === '1/0/0' && await cnt('100003') === '2/1/0', 'Update 50/50, extras → Whatnot: ' + [await cnt('100001'), await cnt('100002'), await cnt('100003')].join(' '));
  ok((await page.evaluate(() => rpc('tfd_split_data'))).extra_to === 'tiktok', 'Update\'s choice didn\'t change the setting');
  // 0030: brand rule Ferragamo → all TikTok, from the Platforms tab
  await page.fill('#rnb', 'Ferragamo'); await page.fill('#rnw', '0'); await page.fill('#rnt', '100'); await page.click('#radd');
  await page.waitForSelector('#rtbl tr[data-b="Ferragamo"]');
  ok((await page.textContent('#rtbl')).includes('Ferragamo'), 'brand rule added');
  // Update follows it (checkbox on by default)
  await page.click('#pupd'); await page.waitForSelector('#urul'); ok(await page.isChecked('#urul'), 'Update offers to follow brand rules');
  await page.click('#uy'); await page.waitForTimeout(900); await page.waitForSelector('#ptbl tr[data-k]');
  ok(await cnt('100001') === '0/5/0' && await cnt('100003') === '1/2/0', 'Update followed the Ferragamo rule (Prada 50/50, extra to TikTok): ' + await cnt('100001') + ' ' + await cnt('100003'));
  // a new lot "Send this lot to: All Whatnot" wins over the rule; another lot with no choice follows the rule
  const [l3, l4] = await page.evaluate(async () => {
    const mk = (inv, q) => rpc('tfd_receipt_create', { p_supplier: 'Good Supplier', p_invoice_no: inv, p_date: '2026-12-12', p_lines: [
      { brand: 'Ferragamo', model: 'F1', upc: '8001', name: 'Ferragamo One', received_qty: q, invoiced_qty: q, unit_cost_cents: 9000, bin_code: 'Q-01' }], p_source_file: null });
    const a = await mk('E-3', 2); await rpc('tfd_lot_match_all', { p_id: a }); const b = await mk('E-4', 3); await rpc('tfd_lot_match_all', { p_id: b }); return [a, b];
  });
  await page.goto(BASE + '/#inventory/lots/' + l3); await page.waitForSelector('#confirm');
  await page.click('#confirm'); await page.waitForSelector('#csd');
  ok((await page.textContent('#csd')).includes('brand rules apply'), 'confirm dialog mentions brand rules');
  await page.selectOption('#csd', 'whatnot'); await page.click('#cy'); await page.waitForSelector('#cy', { state: 'detached' }); await page.waitForSelector('text=confirmed by'); await page.waitForTimeout(300);
  await page.goto(BASE + '/#inventory/lots/' + l4); await page.waitForSelector('#confirm');
  await page.click('#confirm'); await page.waitForSelector('#csd'); await page.click('#cy'); await page.waitForSelector('#cy', { state: 'detached' }); await page.waitForSelector('text=confirmed by'); await page.waitForTimeout(300);
  await page.goto(BASE + '/#inventory/platforms'); await page.waitForSelector('#ptbl tr[data-k]');
  ok(await cnt('100001') === '2/8/0', 'lot "All Whatnot" (+2 Whatnot), next lot follows the rule (+3 TikTok): ' + await cnt('100001'));
  await page.click('#rtbl tr[data-b="Ferragamo"] .rdel'); await page.waitForTimeout(800); await page.waitForSelector('#rtbl');
  ok(!(await page.textContent('#rtbl')).includes('Ferragamo'), 'rule removed');
  ok(errs.length === 0, 'no page errors ' + errs.join(' | '));
  log('EXTRA E2E PASSED'); await browser.close(); process.exit(0);
})().catch(e => { log(e.message); process.exit(1); });
