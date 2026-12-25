// Speed test in a real browser against the perf.sh database: for each page, how long until it's drawn, and how long the browser itself was busy drawing it.
// Usage: bash supabase/test/perf.sh pages
const { chromium } = require('playwright');
const BASE = 'http://localhost:8899', ID = '00000000-0000-4000-8000-0000000000aa';
const PAGES = ['dashboard', 'inventory/lots', 'inventory/lots/61', 'inventory/adjustments', 'inventory/stock', 'inventory/platforms', 'inventory/bins', 'inventory/versions', 'shows', 'shows/302', 'fulfillment', 'payroll', 'ledger', 'activity', 'settings'];
(async () => {
  const browser = await chromium.launch(); const page = await (await browser.newContext({ viewport: { width: 1440, height: 900 } })).newPage();
  page.on('pageerror', e => console.log('page error: ' + e.message)); page.on('dialog', d => d.accept());
  await page.addInitScript(id => {
    localStorage.setItem('tfd_session', JSON.stringify({ access: id, refresh: 'r-' + id, expires: Date.now() + 3e6, last: Date.now() }));
    window.busy = 0; window.net = 0;
    new PerformanceObserver(l => l.getEntries().forEach(e => { window.busy += e.duration; })).observe({ type: 'longtask', buffered: true });
    const f = window.fetch; window.fetch = async (...a) => { window.net++; try { const r = await f(...a); const j = r.json.bind(r); r.json = async () => { try { return await j(); } finally { window.net--; } }; return r; } catch (e) { window.net--; throw e; } };
  }, ID);
  await page.goto(BASE + '/#none'); await page.waitForSelector('.tabs');
  const settle = () => page.evaluate(() => new Promise(done => { let quiet = 0; const t = setInterval(() => { quiet = window.net <= 0 ? quiet + 1 : 0; if (quiet >= 4) { clearInterval(t); done(); } }, 50); }));
  await settle();
  for (const round of [1, 2]) { console.log(round === 1 ? '\nfirst visit' : '\nsecond visit');
    for (const h of PAGES) {
      await page.evaluate(() => { window.busy = 0; });
      const r = await page.evaluate(h => new Promise(done => { const t0 = performance.now(); location.hash = '#' + h; const main = () => document.querySelector('#app');
        const look = () => { const m = main(); if (m && m.querySelector('main table, main .panel .big, main .grid input, .bincard, .stalepage table') && !/^Loading/.test(m.textContent)) return requestAnimationFrame(() => setTimeout(() => done(Math.round(performance.now() - t0)), 0)); if (performance.now() - t0 > 60000) return done(-1); setTimeout(look, 10); }; setTimeout(look, 10); }), h);
      await settle();
      const o = await page.evaluate(() => ({ busy: Math.round(window.busy), nodes: document.querySelectorAll('#app *').length }));
      console.log(h.padEnd(24) + ('something to look at ' + r + ' ms').padStart(34) + ('browser busy ' + o.busy + ' ms').padStart(26) + (o.nodes + ' elements').padStart(18));
    } }
  await browser.close();
})().catch(e => { console.error(e.message); process.exit(1); });
