'use strict';
// TFD app front end (Phase 1: shell, sign-in, Settings, Activity Log).
const $ = s => document.querySelector(s);
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
const stillOn = tab => { const h = location.hash.slice(1).split('/')[0]; return !h || h === tab; };   // a page that finished loading after you clicked away doesn't draw
const comma = s => String(s).replace(/^(\D*)(\d+)/, (_, a, d) => a + d.replace(/\B(?=(\d{3})+$)/g, ','));   // 1234567.5 → 1,234,567.5 (screens only: never in inputs, CSVs or anything sent to the database)
const n0 = v => v === null || v === undefined ? '' : comma(v);   // counts; SKUs, UPCs, invoice/order #s never go through this
const logTxt = s => String(s ?? '').replace(/\$\d{4,}/g, comma).replace(/^\d{4,5}(?= [a-z])/, comma)   // sentences written by the database: money and unit counts only
  .replace(/(^|[^\w#.,-])(\d{4,})(?= (?:smaller changes?|units?|unit\(s\)|products?|product\(s\)|rows?|row\(s\)|SKUs|SKU\(s\))(?!\w))/g, (m, a, d, at, all) => /(SKU|UPC|order|invoice) ?$/i.test(all.slice(0, at) + a) ? m : a + comma(d));
const money = c => c === null || c === undefined || Number.isNaN(Number(c)) ? '—' : (Number(c) < 0 ? '−$' : '$') + comma(Math.abs(Number(c) / 100).toFixed(2));
const pct = b => b === null || b === undefined ? '—' : (b / 100) + '%';
const when = iso => new Date(iso).toLocaleString([], { month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit' });

let S = { state: null, settings: null, users: null, section: 'platforms' };

// ---- Supabase connection (no library needed: plain REST calls) ----
const STAFF_DOMAIN = 'staff.theframedrop.local';   // staff sign in with a username; this turns it into a login id
let CFG = null;
const SESSION_KEY = 'tfd_session';
function loadSession() { try { return JSON.parse(localStorage.getItem(SESSION_KEY)); } catch { return null; } }
function saveSession(x) { try { x ? localStorage.setItem(SESSION_KEY, JSON.stringify(x)) : localStorage.removeItem(SESSION_KEY); } catch {} }
const toLogin = u => u.includes('@') ? u.trim().toLowerCase() : u.trim().toLowerCase() + '@' + STAFF_DOMAIN;

async function authCall(grant, body) {
  const r = await fetch(`${CFG.url}/auth/v1/token?grant_type=${grant}`, { method: 'POST', headers: { apikey: CFG.anonKey, 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
  const d = await r.json().catch(() => ({}));
  if (!r.ok) throw new Error(d.error_description === 'Invalid login credentials' || d.msg === 'Invalid login credentials' ? 'Wrong username or password' : (d.error_description || d.msg || 'Sign-in failed'));
  const sess = { access: d.access_token, refresh: d.refresh_token, expires: Date.now() + d.expires_in * 1000, last: Date.now() };
  saveSession(sess); return sess;
}
async function token() {
  let s = loadSession();
  if (!s) return null;
  if (S.state && S.state.me && S.state.me.role === 'admin' && Date.now() - s.last > (S.state.idle_signout_minutes || 15) * 60000) { saveSession(null); S.idleOut = true; return null; }
  if (Date.now() > s.expires - 60000) { try { s = await authCall('refresh_token', { refresh_token: s.refresh }); } catch { saveSession(null); return null; } }
  s.last = Date.now(); saveSession(s);
  return s.access;
}
// double-click guard, two parts:
//  1. after a button starts a save, a second click on the same button (same id or label) within 0.8 s is ignored, even if the screen
//     redrew the button in between (buttons that don't save, like "Add person", can still be clicked fast)
//     (a quick double-click on "Save adjustment" used to hit the freshly reset form and save a second, different adjustment);
//  2. the button that started a save stays disabled until the server answers.
let lastBtn = null, lastBtnAt = 0, lastKey = '', lastKeyAt = 0;
document.addEventListener('click', e => {
  const b = e.target && e.target.closest ? e.target.closest('button') : null;
  if (!b) return;
  const key = (b.id ? '#' + b.id : '') + '|' + (b.textContent || '').trim().slice(0, 60) + '|' + (b.dataset ? JSON.stringify(b.dataset) : '');
  const now = Date.now();
  if (key === lastKey && now - lastKeyAt < 800) { e.preventDefault(); e.stopImmediatePropagation(); return; }
  lastKey = ''; // clicking anything else in between means the next click is on purpose
  lastBtn = b; lastBtnAt = now; lastBtn._k = key;
}, true);
// typing or changing a field in between means the second click is on purpose, so let it through
['input', 'change'].forEach(t => document.addEventListener(t, () => { lastKey = ''; }, true));
async function rpc(fn, args = {}) {
  const btn = lastBtn && Date.now() - lastBtnAt < 1500 && !lastBtn.disabled ? lastBtn : null;
  lastBtn = null;
  if (btn) { btn.disabled = true; lastKey = btn._k || ''; lastKeyAt = lastBtnAt; }
  try {
    const t = await token();
    if (!t && S.state && S.state.me) { await boot(); throw new Error('Signed out'); }
    const r = await fetch(`${CFG.url}/rest/v1/rpc/${fn}`, { method: 'POST', headers: { apikey: CFG.anonKey, ...(t ? { Authorization: 'Bearer ' + t } : CFG.anonKey.startsWith('eyJ') ? { Authorization: 'Bearer ' + CFG.anonKey } : {}), 'Content-Type': 'application/json' }, body: JSON.stringify(args) });
    const d = await r.json().catch(() => ({}));
    if (!r.ok) throw new Error(d.message || 'Request failed');
    return d;
  } finally { if (btn) btn.disabled = false; }
}
async function server(method, path, body) {   // the website's own server functions (/api/...)
  const t = await token();
  const r = await fetch(path, { method, headers: { 'Content-Type': 'application/json', ...(t ? { Authorization: 'Bearer ' + t } : {}) }, body: body ? JSON.stringify(body) : undefined });
  const d = await r.json().catch(() => ({}));
  if (r.status === 401 && S.state && S.state.me) { await signOut(); toast(d.error || 'Please sign in again', true); document.querySelectorAll('.modal-bg').forEach(x => x.remove()); await boot(); throw new Error(d.error || 'Signed out'); }
  if (!r.ok) throw new Error(d.error || 'Request failed');
  return d;
}
async function signOut() { const t = loadSession(); saveSession(null); S.state = null; keepClear();
  if (t) fetch(`${CFG.url}/auth/v1/logout`, { method: 'POST', headers: { apikey: CFG.anonKey, Authorization: 'Bearer ' + t.access } }).catch(() => {}); }
['click', 'keydown'].forEach(ev => document.addEventListener(ev, () => { const s = loadSession(); if (s && S.state && S.state.me) { s.last = Date.now(); saveSession(s); } }, true));
setInterval(() => { if (S.state && S.state.me) token().then(t => { if (!t) boot(); }); }, 30000);

function toast(msg, bad) {
  const t = $('#toast'); t.textContent = msg; t.className = 'toast' + (bad ? ' bad' : '');
  clearTimeout(toast.t); toast.t = setTimeout(() => t.classList.add('hidden'), 3500);
}

// ---------------- boot / sign in ----------------
// The website's settings (Supabase address + public key) are remembered in the browser, so opening the app doesn't wait for them.
// They're re-read in the background each time; if they ever changed, the page reloads once with the new ones.
const CFG_KEY = 'tfd_cfg';
async function loadCfg() {
  const fresh = async () => { const c = await (await fetch('/api/config')).json(); try { if (c.url) localStorage.setItem(CFG_KEY, JSON.stringify(c)); } catch {} return c; };
  let old = null; try { old = JSON.parse(localStorage.getItem(CFG_KEY)); } catch {}
  if (!old || !old.url || !old.anonKey) return fresh();
  fresh().then(c => { if (c.url && (c.url !== old.url || c.anonKey !== old.anonKey)) location.reload(); }).catch(() => {});
  return old;
}
async function boot() {
  if (!CFG) CFG = await loadCfg();
  if (!CFG.url) throw new Error('The website is missing its Supabase settings (SUPABASE_URL / SUPABASE_ANON_KEY in Netlify).');
  S.state = null;
  if (await token()) {
    S.state = await rpc('tfd_state');
    if (S.state.me) return route();
    saveSession(null);
  }
  // the "is there an admin yet?" question only matters on a brand-new app; a browser that has seen the sign-in screen skips it
  let known = false; try { known = localStorage.getItem('tfd_ready') === '1'; } catch {}
  if (!known) { const st = await server('GET', '/api/users'); if (st.setupNeeded) return renderSetup(); try { localStorage.setItem('tfd_ready', '1'); } catch {} }
  renderSignIn();
}
function renderSetup() {
  $('#app').innerHTML = `<div class="center"><div class="card">
    <h1>Welcome to The Frame Drop</h1><p class="muted">Create the first admin account. You can add everyone else in Settings.</p>
    <label class="f">Your name<input id="sn" class="inp" autocomplete="off"></label><br>
    <label class="f">Email (you sign in with this)<input id="se_" class="inp" type="email" autocomplete="username"></label><br>
    <label class="f">Password (8+ characters)<input id="sp" class="inp" type="password" autocomplete="new-password"></label>
    <div class="err" id="se"></div>
    <div class="actions"><button class="btn primary" id="sb">Create admin</button></div></div></div>`;
  $('#sb').onclick = async () => {
    try {
      await server('POST', '/api/users', { name: $('#sn').value, login: $('#se_').value, password: $('#sp').value, role: 'admin' });
      await authCall('password', { email: toLogin($('#se_').value), password: $('#sp').value }); await boot();
    } catch (e) { if ($('#se')) $('#se').textContent = e.message; else toast(e.message, true); }
  };
}
function renderSignIn() {
  keepClear();
  const idle = S.idleOut; S.idleOut = false;
  $('#app').innerHTML = `<div class="center"><form class="card" id="lf">
    <h1>The Frame Drop</h1>
    ${idle ? '<div class="note warn">Signed out after being idle. Sign in again to continue.</div>' : '<p class="muted">Sign in with your username (or email) and password.</p>'}
    <label class="f">Username or email<input id="lu" class="inp" autocomplete="username" autocapitalize="none"></label><br>
    <label class="f">Password<input id="lp" class="inp" type="password" autocomplete="current-password"></label>
    <div class="err" id="le"></div>
    <div class="actions"><button class="btn primary" type="submit">Sign in</button></div></form></div>`;
  $('#lu').focus();
  $('#lf').onsubmit = async e => {
    e.preventDefault();
    try { await authCall('password', { email: toLogin($('#lu').value), password: $('#lp').value }); await boot(); }
    catch (err) { if ($('#le')) { $('#le').textContent = err.message; $('#lp').value = ''; } else toast(err.message, true); }
  };
}

// ---------------- shell ----------------
const TABS = [
  { id: 'dashboard', label: 'Dashboard', phase: 4, can: p => p.dashboard !== 'none' },
  { id: 'inventory', label: 'Inventory', phase: 2, can: p => p.inventory_edit || p.cost_profit },
  { id: 'shows', label: 'Shows', phase: 3, can: p => p.live_mapping !== 'none' },
  { id: 'fulfillment', label: 'Fulfillment', phase: 5, can: p => p.fulfillment },
  { id: 'payroll', label: 'Payroll', phase: 6, can: p => p.payroll !== 'none' },
  { id: 'ledger', label: 'Ledger', can: () => ['admin', 'claude'].includes(S.state.me.role) },
  { id: 'settings', label: 'Settings', can: p => p.settings !== 'no' },
  { id: 'activity', label: 'Activity Log', can: p => p.activity_log },
];
// ---- a page you already opened shows right away (grey "Updating…" bar, not clickable) while the fresh one loads behind it.
// Memory only, cleared at sign-out. Scan screens and forms are left out: they must never show old data or lose the cursor.
const KEEP = new Map(); let keepRun = 0;
const KEEP_OK = /^(dashboard|inventory(\/(lots|adjustments|stock|platforms|bins|versions))?|shows|payroll|ledger|activity|fulfillment)$/;
const pageKey = id => { const h = location.hash.slice(1); return !h ? id : h === 'inventory' ? 'inventory/' + INV.sub : h; };
let shownKey = null;   // the page now in #main, once it has finished loading
function keepClear() { KEEP.clear(); shownKey = null; }
function keepLeave() {   // called before the screen is rebuilt: put the page being left aside
  const m = $('#main'); if (!m || !shownKey) return;
  if (KEEP_OK.test(shownKey) && m.getElementsByTagName('*').length < 20000) { const box = document.createElement('div'); box.append(...m.childNodes); box.querySelectorAll('[id]').forEach(x => x.removeAttribute('id'));
    KEEP.delete(shownKey); KEEP.set(shownKey, box); } else KEEP.delete(shownKey);
  shownKey = null;
}
async function keepShow(key, load) {   // load = the page's own render function
  const run = ++keepRun, main = $('#main'), old = KEEP.get(key);
  if (old) {
    const st = document.createElement('div'); st.className = 'stalepage'; st.inert = true; st.setAttribute('aria-hidden', 'true');
    st.innerHTML = '<div class="stalebar">Updating…</div>'; st.append(old); main.classList.add('loading'); main.after(st);
  }
  try { await load(); } finally {
    document.querySelectorAll('.stalepage').forEach(x => { if (run === keepRun) x.remove(); });
    main.classList.remove('loading');
    if (run === keepRun && main.isConnected) shownKey = key;
  }
}

// ---- long tables: draw the first rows now and the rest as you scroll down (thousands of rows at once is what made them slow).
// wire(rows just added) attaches their buttons. Searching, sorting and totals always use every row, not just the drawn ones.
const TABLE_STEP = 150;
// keep = redraw with as many rows as were showing (after saving one row, so the page doesn't jump).
function growTable(tbl, head, rows, rowHtml, wire, empty, keep) {
  const before = tbl._grow ? tbl._grow.count() : 0; if (tbl._grow) tbl._grow.stop();
  tbl.innerHTML = `<tbody>${head}${rows.length ? '' : empty || ''}</tbody>`;
  const body = tbl.tBodies[0]; let n = 0;
  const foot = document.createElement('div'); foot.className = 'muted small growfoot';
  const more = () => {
    if (n >= rows.length) return;
    const at = body.children.length, part = rows.slice(n, n + TABLE_STEP); n += part.length;
    body.insertAdjacentHTML('beforeend', part.map(rowHtml).join(''));
    wire([...body.children].slice(at));
    foot.textContent = n < rows.length ? `Showing ${n0(n)} of ${n0(rows.length)}. Scroll down for more.` : '';
    if (n >= rows.length) stop();
  };
  const io = new IntersectionObserver(es => { if (es.some(e => e.isIntersecting)) { more(); if (n < rows.length) { io.unobserve(foot); io.observe(foot); } } }, { rootMargin: '1500px' });
  const stop = () => { io.disconnect(); foot.remove(); };
  tbl._grow = { stop, count: () => n };
  do more(); while (keep && n < before && n < rows.length);
  if (n < rows.length) { (tbl.parentElement || tbl).after(foot); io.observe(foot); }
}

function route() {
  keepLeave();
  const p = S.state.perms;
  const allowed = TABS.filter(t => t.can(p));
  let id = location.hash.slice(1).split('/')[0] || allowed[0]?.id;
  if (!allowed.find(t => t.id === id)) id = allowed[0]?.id;
  const BOTTOM = ['dashboard', 'inventory', 'shows', 'fulfillment'];
  const ICON = {
    dashboard: '<path d="M4 13h6V4H4zm0 7h6v-5H4zm10 0h6v-9h-6zm0-16v5h6V4z"/>',
    inventory: '<path d="M3 7l9-4 9 4v10l-9 4-9-4zm9-2L6 7.6l6 2.7 6-2.7zM5 9.2v6.5l6 2.7v-6.5zm8 9.2l6-2.7V9.2l-6 2.7z"/>',
    shows: '<path d="M3 6h13a2 2 0 012 2v1.5l3-2v9l-3-2V16a2 2 0 01-2 2H3a2 2 0 01-2-2V8a2 2 0 012-2z"/>',
    fulfillment: '<path d="M3 4h12v10h2.5l3.5 3.5V19h-2a2.5 2.5 0 01-5 0H9a2.5 2.5 0 01-5 0H3zm2 2v8h8V6zm13.5 11a1 1 0 100 2 1 1 0 000-2zM6.5 18a1 1 0 100 2 1 1 0 000-2z"/>',
  };
  const bottom = allowed.filter(t => BOTTOM.includes(t.id)), menu = allowed.filter(t => !BOTTOM.includes(t.id));
  $('#app').innerHTML = `<div class="shell"><aside class="top"><div class="brand">THE FRAME DROP</div>
    <nav class="tabs">${allowed.map(t => `<a href="#${t.id}" class="${t.id === id ? 'on' : ''}">${t.label}</a>`).join('')}</nav>
    ${opCanUse() ? '<button class="opbtn" id="opbtn">✦ AI operator</button>' : ''}
    <div class="who"><span>${esc(S.state.me.name)} · ${esc(S.state.me.role)}</span><button id="lock">Sign out</button></div></aside>
    <header class="mtop"><button id="mmenu" aria-label="Menu"><span></span><span></span><span></span></button><div class="brand">THE FRAME DROP</div></header>
    <main id="main"></main>
    <nav class="mbot" style="grid-template-columns:repeat(${Math.max(bottom.length, 1)},1fr)">${bottom.map(t => `<a href="#${t.id}" class="${t.id === id ? 'on' : ''}">
      <svg viewBox="0 0 24 24" aria-hidden="true">${ICON[t.id]}</svg><span>${t.label}</span></a>`).join('')}</nav>
    <div class="mdrawer hidden" id="mdrawer"><div class="mpanel"><div class="brand">THE FRAME DROP</div>
      ${menu.map(t => `<a href="#${t.id}" class="${t.id === id ? 'on' : ''}">${t.label}</a>`).join('')}
      ${opCanUse() ? '<button class="opbtn" id="opbtn2">✦ AI operator</button>' : ''}
      <div class="who"><span>${esc(S.state.me.name)} · ${esc(S.state.me.role)}</span><button id="lock2">Sign out</button></div></div></div></div>`;
  ['#opbtn', '#opbtn2'].forEach(k => { const b = $(k); if (b) b.onclick = () => { $('#mdrawer').classList.add('hidden'); opToggle(); }; });
  $('#lock').onclick = $('#lock2').onclick = async () => { await signOut(); await boot(); };
  const drawer = $('#mdrawer');
  $('#mmenu').onclick = () => drawer.classList.remove('hidden');
  drawer.onclick = e => { if (e.target === drawer || e.target.closest('a[href]')) drawer.classList.add('hidden'); };
  const tab = TABS.find(t => t.id === id);
  const page = { settings: renderSettings, activity: renderActivity, inventory: renderInventory, shows: renderShows, dashboard: renderDashboard,
    fulfillment: renderFulfillment, payroll: renderPayroll, ledger: renderLedger }[id];
  if (page) return keepShow(pageKey(id), page);
  $('#main').innerHTML = `<div class="panel placeholder"><h1>${tab.label}</h1>
    <p class="muted">This tab is fully spec'd and gets built in Phase ${tab.phase}.</p></div>`;
}
window.addEventListener('hashchange', () => S.state && S.state.me && route());

// ---------------- settings ----------------
const SECTIONS = [
  ['platforms', 'Platforms & fees'], ['pay', 'Pay rates & overtime'], ['people', 'People'], ['roles', 'Roles & access'],
  ['pricing', 'Pricing'], ['rules', 'Rules'], ['inventory', 'Inventory'], ['values', 'Dropdown values'], ['photos', 'Packing photos'],
  ['backups', 'Backups'], ['security', 'Security'], ['whatnot', 'Whatnot export'],
];
async function renderSettings() {
  const sub = location.hash.split('/')[1];
  if (sub && SECTIONS.find(s => s[0] === sub)) S.section = sub;
  S.settings = await rpc('tfd_settings');
  $('#main').innerHTML = `<div class="head"><div><h1>Settings</h1><p class="muted small">Changes apply from now on. Past shows and pay keep the values they ran under.</p></div></div>
    <div class="settings"><nav class="side">${SECTIONS.map(([k, l]) => `<a href="#settings/${k}" class="${k === S.section ? 'on' : ''}">${l}</a>`).join('')}</nav>
    <div id="sec"></div></div>`;
  const fn = { platforms: secPlatforms, pay: secPay, people: secPeople, roles: secRoles, pricing: secPricing, rules: secRules,
    inventory: secInventory, values: secValues, photos: secPhotos, backups: secBackups, security: secSecurity, whatnot: secWhatnot }[S.section];
  await fn($('#sec'));
}

// field helpers: read inputs back into setting objects
const F = {
  pct: (id, v, opt = {}) => `<div class="affix"><input id="${id}" type="number" step="0.01" min="0" value="${v === null ? '' : v / 100}" placeholder="${opt.ph || ''}"><span>%</span></div>`,
  money: (id, v, opt = {}) => `<div class="affix"><span>$</span><input id="${id}" type="number" step="0.01" min="0" value="${v === null ? '' : (v / 100).toFixed(2)}" placeholder="${opt.ph || ''}"></div>`,
  int: (id, v) => `<input id="${id}" class="inp" type="number" step="1" min="0" value="${v}">`,
  read: {
    pct: (id, nullable) => { const s = $('#' + id).value.trim(); if (s === '') { if (nullable) return null; throw new Error('Fill in every field'); } return Math.round(Number(s) * 100); },
    money: (id, nullable) => { const s = $('#' + id).value.trim(); if (s === '') { if (nullable) return null; throw new Error('Fill in every field'); } return Math.round(Number(s) * 100); },
    int: id => { const s = $('#' + id).value.trim(); if (s === '' || !Number.isInteger(Number(s))) throw new Error('Use whole numbers'); return Number(s); },
  },
};
function sw(id, on) { return `<label class="switch"><input type="checkbox" id="${id}" ${on ? 'checked' : ''}><span></span></label>`; }
async function saveSetting(key, value, btn) {
  if (btn) btn.disabled = true;
  try { const r = await rpc('tfd_set_setting', { p_key: key, p_value: value }); toast(r.unchanged ? 'No changes' : 'Saved'); await renderSettings(); }
  catch (e) { toast(e.message, true); if (btn) btn.disabled = false; }
}
function historyLink(key) { return `<button class="btn" data-hist="${key}">History</button>`; }
function wireHistory(el) {
  el.querySelectorAll('[data-hist]').forEach(b => b.onclick = async () => {
    const rows = await rpc('tfd_setting_history', { p_key: b.dataset.hist });
    modal(`<h2>Change history</h2><table><tr><th>Effective</th><th>By</th><th>Value</th></tr>${rows.map(r =>
      `<tr><td class="small">${r.effective_from.startsWith('2000') ? 'Original default' : when(r.effective_from)}</td><td>${esc(r.set_by)}</td><td class="small mono">${esc(JSON.stringify(r.value))}</td></tr>`).join('')}</table>`);
  });
}
function modal(html) {
  const m = document.createElement('div'); m.className = 'modal-bg';
  m.innerHTML = `<div class="modal">${html}<div class="actions"><button class="btn" data-close>Close</button></div></div>`;
  m.onclick = e => { if (e.target === m || e.target.dataset.close !== undefined) m.remove(); };
  document.body.appendChild(m); return m;
}

function secPlatforms(el) {
  const st = S.settings.settings;
  const card = k => { const p = st['platform.' + k]; return `<div class="panel"><div class="head"><h2>${esc(p.label)}</h2>${historyLink('platform.' + k)}</div>
    <div class="grid">
      <label class="f">Fee: % of sale price${F.pct(k + '_sale', p.pct_sale_bp, { ph: 'Not set' })}</label>
      <label class="f">Fee: % of customer shipping${F.pct(k + '_ship', p.pct_ship_bp, { ph: 'Not set' })}</label>
      <label class="f">Fee: fixed per order${F.money(k + '_fixed', p.fixed_cents, { ph: 'Not set' })}</label>
      <label class="f">Typical customer shipping${F.money(k + '_ts', p.typical_ship_cents, { ph: 'Not set' })}</label>
    </div>
    ${p.pct_sale_bp === null ? '<div class="note warn">Fees not set: floor prices for this platform show as "not set".</div>' : p.typical_ship_cents === null ? '<div class="note warn">Typical shipping not set: floors use $0 shipping and are flagged.</div>' : ''}
    <div class="actions"><button class="btn primary" data-save="${k}">Save ${esc(p.label)}</button></div></div>`; };
  el.innerHTML = card('tiktok') + card('whatnot') + `<div class="panel"><h2>Floor price check</h2>
    <p class="muted small">Uses the saved fees above, the streamer default commission and the floor profit % from Pricing.</p>
    <div class="row"><label class="f">Cost${F.money('fc', 5000)}</label><label class="f">Platform<select id="fp" class="inp"><option value="tiktok">TikTok</option><option value="whatnot">Whatnot</option></select></label>
    <button class="btn" id="fgo" style="align-self:flex-end">Calculate</button></div><div id="fout" style="margin-top:12px"></div></div>`;
  el.querySelectorAll('[data-save]').forEach(b => b.onclick = () => {
    const k = b.dataset.save; const p = st['platform.' + k];
    try { saveSetting('platform.' + k, { label: p.label, pct_sale_bp: F.read.pct(k + '_sale', true), pct_ship_bp: F.read.pct(k + '_ship', true), fixed_cents: F.read.money(k + '_fixed', true), typical_ship_cents: F.read.money(k + '_ts', true) }, b); }
    catch (e) { toast(e.message, true); }
  });
  $('#fgo').onclick = async () => {
    const r = await rpc('tfd_floor_preview', { p_cost_cents: Math.round(Number($('#fc').value) * 100), p_platform: $('#fp').value });
    $('#fout').innerHTML = r.flags.includes('fees_not_set') ? '<div class="note warn">Fees for this platform are not set.</div>'
      : `<div class="row"><div><div class="muted small">Streamer sees</div><div class="big">${money(r.rounded_cents)}</div></div>
         <div style="margin-left:24px"><div class="muted small">Exact floor</div><div class="mono">${money(r.exact_cents)}</div></div></div>
         ${r.flags.includes('shipping_not_set') ? '<div class="note warn">Typical shipping not set, so this assumes $0 shipping.</div>' : ''}`;
  };
  wireHistory(el);
}

function rateRow(role, label) {
  const r = S.settings.roleRates[role];
  return `<tr><td>${label}</td><td style="width:170px">${F.money('rh_' + role, r.hourly_cents)}</td><td style="width:150px">${F.pct('rc_' + role, r.commission_bp)}</td>
    <td style="width:90px"><button class="btn" data-rate="${role}">Save</button></td></tr>`;
}
function secPay(el) {
  const o = S.settings.settings.overtime;
  el.innerHTML = `<div class="panel"><h2>Role default pay</h2><p class="muted small">Used unless a person has their own rate (People) or a show override is set at review. Commission is on the price after platform fees.</p>
    <table><tr><th>Role</th><th>Hourly</th><th>Commission</th><th></th></tr>
    ${rateRow('streamer', 'Streamer')}${rateRow('assistant', 'Assistant')}${rateRow('packer', 'Packer')}</table>
    <p class="muted small">Assistants never earn commission or pull credit, whatever this says. Admins are unpaid.</p>
    <h3>Tiered commission</h3><p class="muted small">Builder arrives once you decide what tiers are based on.</p></div>
    <div class="panel"><div class="head"><h2>Overtime (packers only)</h2>${historyLink('overtime')}</div>
    <div class="grid"><label class="f">Weekly hours before overtime${F.int('ot_h', o.threshold_hours)}</label>
    <label class="f">Overtime multiplier<div class="affix"><input id="ot_m" type="number" step="0.05" min="1" value="${o.multiplier_bp / 10000}"><span>×</span></div></label>
    <label class="f">Workweek starts<select id="ot_w" class="inp">${['sunday', 'monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday'].map(d => `<option ${d === o.week_start ? 'selected' : ''}>${d}</option>`).join('')}</select></label></div>
    <p class="muted small">Streamers and assistants never get overtime.</p>
    <div class="actions"><button class="btn primary" id="ot_s">Save overtime</button></div></div>`;
  el.querySelectorAll('[data-rate]').forEach(b => b.onclick = async () => {
    const role = b.dataset.rate;
    try { await rpc('tfd_set_rate', { p_scope: 'role', p_target: role, p_hourly_cents: F.read.money('rh_' + role), p_commission_bp: F.read.pct('rc_' + role) }); toast('Saved'); renderSettings(); }
    catch (e) { toast(e.message, true); }
  });
  $('#ot_s').onclick = e => { try { saveSetting('overtime', { threshold_hours: F.read.int('ot_h'), multiplier_bp: Math.round(Number($('#ot_m').value) * 10000), week_start: $('#ot_w').value }, e.target); } catch (err) { toast(err.message, true); } };
  wireHistory(el);
}

async function secPeople(el) {
  const users = await rpc('tfd_users');
  el.innerHTML = `<div class="panel"><div class="head"><h2>People</h2><button class="btn primary" id="add">Add person</button></div>
    <table><tr><th>Name</th><th>Role</th><th>Pay</th><th>Status</th><th></th></tr>
    ${users.map(u => `<tr><td>${esc(u.name)}${u.username ? `<div class="muted small">${esc(u.username)}</div>` : ''}</td><td>${u.role === 'claude' ? '<span class="tag claude">Claude</span>' : esc(u.role)}</td>
      <td class="small">${u.role === 'admin' ? 'Unpaid' : u.rate ? `${money(u.rate.hourly_cents)}/hr${u.rate.commission_bp ? ' + ' + pct(u.rate.commission_bp) : ''} <span class="muted">(${u.rate.source === 'person' ? 'own rate' : 'role default'})</span>` : '—'}</td>
      <td>${u.active ? 'Active' : '<span class="tag off">Inactive</span>'}</td>
      <td>${u.role === 'claude' ? '' : `<button class="btn" data-edit="${u.id}">Edit</button>`}</td></tr>`).join('')}</table>
    <p class="muted small">Inactive people keep all their history. Claude is its own user so the Activity Log shows exactly what Claude did.</p></div>`;
  $('#add').onclick = () => {
    const m = modal(`<h2>Add person</h2><div class="grid">
      <label class="f">Name<input id="an" class="inp"></label>
      <label class="f">Role<select id="ar" class="inp"><option value="streamer">Streamer</option><option value="assistant">Assistant</option><option value="packer">Packer</option><option value="admin">Admin</option></select></label>
      <label class="f">Username (or email for admins)<input id="au" class="inp" autocapitalize="none"></label>
      <label class="f">Password (8+ characters)<input id="ap" class="inp" type="password" autocomplete="new-password"></label></div>
      <p class="muted small">Pay starts at the role default. Set their own rate after adding, with Edit.</p>
      <div class="err" id="ae"></div><div class="actions"><button class="btn primary" id="as">Add</button></div>`);
    m.querySelector('#as').onclick = async () => {
      try { await server('POST', '/api/users', { name: $('#an').value, role: $('#ar').value, login: $('#au').value, password: $('#ap').value }); m.remove(); toast('Added'); renderSettings(); }
      catch (e) { $('#ae').textContent = e.message; }
    };
  };
  el.querySelectorAll('[data-edit]').forEach(b => b.onclick = () => {
    const u = users.find(x => x.id === Number(b.dataset.edit));
    const pr = u.personal || { hourly_cents: null, commission_bp: null };
    const m = modal(`<h2>Edit ${esc(u.name)}</h2><div class="grid">
      <label class="f">Name<input id="en" class="inp" value="${esc(u.name)}"></label>
      <label class="f">Role<select id="er" class="inp">${['streamer', 'assistant', 'packer', 'admin'].map(r => `<option ${r === u.role ? 'selected' : ''}>${r}</option>`).join('')}</select></label>
      <label class="f">New password (leave blank to keep)<input id="ep" class="inp" type="password" autocomplete="new-password"></label>
      <label class="f">Status<select id="ea" class="inp"><option value="1" ${u.active ? 'selected' : ''}>Active</option><option value="0" ${u.active ? '' : 'selected'}>Inactive</option></select></label></div>
      <h3>Own pay rate</h3><p class="muted small">Leave blank to use the role default. Applies from now on.</p>
      <div class="grid"><label class="f">Hourly${F.money('eh', pr.hourly_cents, { ph: 'Role default' })}</label><label class="f">Commission${F.pct('ec', pr.commission_bp, { ph: 'Role default' })}</label></div>
      <div class="err" id="ee"></div><div class="actions"><button class="btn primary" id="es">Save</button></div>`);
    m.querySelector('#es').onclick = async () => {
      try {
        await rpc('tfd_update_user', { p_id: u.id, p_name: $('#en').value, p_role: $('#er').value, p_active: $('#ea').value === '1' });
        if ($('#ep').value) await server('PATCH', '/api/users', { id: u.id, password: $('#ep').value });
        const h = F.read.money('eh', true), c = F.read.pct('ec', true);
        if (h !== pr.hourly_cents || c !== pr.commission_bp) await rpc('tfd_set_rate', { p_scope: 'user', p_target: String(u.id), p_hourly_cents: h, p_commission_bp: c });
        const ownPw = !!$('#ep').value && u.id === S.state.me.id;
        m.remove();
        if (ownPw && u.id === S.state.me.id) { await signOut(); await boot(); return toast('Password changed. Sign in with your new password.'); }
        toast('Saved'); renderSettings();
      } catch (e) { $('#ee').textContent = e.message; }
    };
  });
}

const PERM_ROWS = [
  ['dashboard', 'Dashboard', { all: 'All', own: 'Own stats only', none: 'No' }],
  ['cost_profit', 'Cost and profit'], ['inventory_edit', 'Inventory edits'],
  ['live_mapping', 'Live mapping', { full: 'Full', streamer_safe: 'Streamer-safe', none: 'No' }],
  ['fulfillment', 'Fulfillment'], ['payroll', 'Payroll', { all: 'All', own: 'Own pay only', none: 'No' }],
  ['settings', 'Settings', { yes: 'Yes', confirm: 'With confirmation', no: 'No' }], ['activity_log', 'Activity Log'],
];
function secRoles(el) {
  const roles = S.settings.roles;
  el.innerHTML = `<div class="panel"><h2>Roles & access</h2><p class="muted small">Changes apply the next time each person loads a page. Admins always keep Settings and Activity Log.</p>
    <div style="overflow-x:auto"><table class="roles"><tr><th>Permission</th>${roles.map(r => `<th>${esc(r.label)}</th>`).join('')}</tr>
    ${PERM_ROWS.map(([k, label, ch]) => `<tr><td>${label}</td>${roles.map(r => `<td>${ch
      ? `<select class="inp" data-r="${r.name}" data-k="${k}">${Object.entries(ch).map(([v, l]) => `<option value="${v}" ${r.perms[k] === v ? 'selected' : ''}>${l}</option>`).join('')}</select>`
      : sw(`p_${r.name}_${k}`, r.perms[k]).replace('<input', `<input data-r="${r.name}" data-k="${k}"`)}</td>`).join('')}</tr>`).join('')}
    <tr><td></td>${roles.map(r => `<td><button class="btn" data-saverole="${r.name}">Save</button></td>`).join('')}</tr></table></div>
    <p class="muted small">Every page and every change is checked against these roles by the database itself, not just hidden in the screen.</p></div>`;
  el.querySelectorAll('[data-saverole]').forEach(b => b.onclick = async () => {
    const name = b.dataset.saverole, perms = {};
    el.querySelectorAll(`[data-r="${name}"]`).forEach(i => perms[i.dataset.k] = i.type === 'checkbox' ? i.checked : i.value);
    try { const r = await rpc('tfd_set_role', { p_name: name, p_perms: perms }); toast(r.unchanged ? 'No changes' : 'Saved'); renderSettings(); } catch (e) { toast(e.message, true); }
  });
}

function secPricing(el) {
  const p = S.settings.settings.pricing;
  el.innerHTML = `<div class="panel"><div class="head"><h2>Pricing</h2>${historyLink('pricing')}</div><div class="grid">
    <label class="f">Floor profit (% of cost)${F.pct('pf', p.floor_profit_bp)}</label>
    <label class="f">Sold-near-floor threshold${F.pct('pn', p.near_floor_bp)}</label></div>
    <ul class="muted small"><li>Floor = lowest price where item profit is at least the floor profit % of cost, after platform fees and commission.</li>
    <li>Floors round up to the next whole dollar. The rounded floor is what the streamer sees and what below/near-floor checks use.</li>
    <li>Floors use the highest unit cost currently in stock for that SKU.</li>
    <li>A sale is "near floor" if it sold for less than the threshold above its floor.</li></ul>
    <div class="actions"><button class="btn primary" id="ps">Save pricing</button></div></div>`;
  $('#ps').onclick = e => { try { saveSetting('pricing', { floor_profit_bp: F.read.pct('pf'), near_floor_bp: F.read.pct('pn') }, e.target); } catch (err) { toast(err.message, true); } };
  wireHistory(el);
}

const RULES = [
  ['photo_required', 'Photo required for every package'], ['all_items_scanned', 'Every item scanned before a package can finish'],
  ['label_scan_required', 'Label scan required (search allowed as a fallback)'], ['adjust_reason_required', 'Reason required on every inventory adjustment'],
  ['adjust_confirm_enabled', 'Confirm large inventory adjustments'], ['unmatched_must_match', 'Unmatched orders must be matched by hand before a show can finalize'],
  ['inventory_locked_live', 'Inventory locked during live mapping (pause to add; subtracting asks to confirm)'],
  ['oversell_warnings', 'Oversell warnings (warn and explain; bypass with "Yes, I understand")'], ['claude_confirm_settings', 'Claude confirms with Kenny before changing settings'],
];
function secRules(el) {
  const r = S.settings.settings.rules;
  el.innerHTML = `<div class="panel"><div class="head"><h2>Rules</h2>${historyLink('rules')}</div>
    ${RULES.map(([k, l]) => `<div class="toggle"><span>${l}</span>${sw('r_' + k, r[k])}</div>`).join('')}
    <h3>Large adjustment = more than</h3><div class="grid"><label class="f">Units${F.int('r_units', r.adjust_confirm_units)}</label><label class="f">Value at cost${F.money('r_cents', r.adjust_confirm_cents)}</label></div>
    <div class="actions"><button class="btn primary" id="rs">Save rules</button></div></div>`;
  $('#rs').onclick = e => {
    try {
      const v = {}; RULES.forEach(([k]) => v[k] = $('#r_' + k).checked);
      v.adjust_confirm_units = F.read.int('r_units'); v.adjust_confirm_cents = F.read.money('r_cents');
      saveSetting('rules', v, e.target);
    } catch (err) { toast(err.message, true); }
  };
  wireHistory(el);
}

const REQ_GROUPS = [
  ['Lot', [['supplier', 'Supplier'], ['invoice_no', 'Invoice #'], ['received_date', 'Date received']]],
  ['Each SKU row', [['brand', 'Brand'], ['model', 'Model #'], ['color_code', 'Color code'], ['lens_size', 'Lens size'], ['upc', 'UPC'], ['name', 'Product name'],
    ['color_name', 'Color name'], ['retail', 'Retail price'], ['weight', 'Weight'], ['image_url', 'Listing image URL'], ['lot_photo', 'Lot image (internal photo of the item / box, per row)'], ['category', 'Category'],
    ['subcategory', 'Subcategory'], ['specs', 'Specs'], ['bin', 'Bin (if off, a blank bin goes to NOT_ASSIGNED)'], ['received_qty', 'Received qty']]],
];
// Lot defaults (0035): [setting key, label, placeholder]. No UPC / received qty / unit cost (Kenny, Dec 24).
const LOT_DEFAULTS = [['supplier', 'Supplier (new lot)'], ['brand', 'Brand'], ['model', 'Model #'], ['color_code', 'Color code'], ['color_name', 'Color name'],
  ['lens_size', 'Lens size'], ['retail', 'Retail price $', 'no default (e.g. 149.00)'],
  ['weight', 'Weight oz', 'no default (category weight applies)'], ['image_url', 'Listing image URL'], ['category', 'Category'], ['subcategory', 'Subcategory'],
  ['specs', 'Specs'], ['bin', 'Bin']];
async function secInventory(el) {
  const v = S.settings.settings.inventory;
  const ex = S.settings.settings.stock_extra?.extra_to || 'whatnot';
  el.innerHTML = `<div class="panel"><div class="head"><h2>Extra units go to</h2>${historyLink('stock_extra')}</div>
    <p class="muted small">When a lot or an Update splits units by your Whatnot / TikTok %s, units that don't split evenly (a 1-of, the odd unit) go here.
      Applies to new lots from now on; stock already placed doesn't move. You can still pick differently on each lot and each Update.</p>
    <div class="row"><select id="sxt" class="inp">${[['whatnot', 'Whatnot'], ['tiktok', 'TikTok'], ['unassigned', 'Unassigned']].map(([k, l]) => `<option value="${k}" ${k === ex ? 'selected' : ''}>${l}</option>`).join('')}</select>
      <button class="btn primary" id="sxs">Save</button></div></div>
    <div class="panel"><div class="head"><h2>Lot defaults</h2>${historyLink('lot_defaults')}</div>
      <p class="muted small">A value here fills that cell on every new lot row whenever the row leaves it blank: New lot, CSV import, the AI operator and + Add row.
        You can still change or clear it on any row. Leave a box blank for no default. Applies to rows added from now on. UPC, received qty and unit cost never get a default.</p>
      <div class="grid">${LOT_DEFAULTS.map(([k, l, ph]) => `<label class="f">${l}<input id="ld_${k}" class="inp" value="${esc(S.settings.settings.lot_defaults?.[k] || '')}" placeholder="${ph || 'no default'}"></label>`).join('')}</div>
      <div class="actions"><button class="btn primary" id="lds">Save lot defaults</button></div></div>
    <div class="panel"><div class="head"><h2>AI operator rules</h2>${historyLink('ai_receiving')}</div>
      <p class="muted small">Standing rules for the <b>✦ AI operator</b>, one per line, in plain words. It follows them in every task without being told,
        e.g. "Supplier X's invoice lists the color name before the model" or "Always show money with cents". What you type in a chat beats a rule for that chat. A new rule applies to chats started after you save.</p>
      <textarea id="air" class="inp" rows="6" style="width:100%" placeholder="One rule per line">${esc((S.settings.settings.ai_receiving?.rules || []).join('\n'))}</textarea>
      <div class="actions"><button class="btn primary" id="airs">Save rules</button></div></div>
    <div id="catw"></div><div class="panel"><div class="head"><h2>Inventory</h2>${historyLink('inventory')}</div>
    <h3>Required when confirming a lot</h3><p class="muted small">Turn on what every lot must have before you can confirm the count. Unit cost is always required (profit and floors depend on it).
      Product fields are only checked on NEW SKUs. Matched SKUs already have them.</p>
    ${REQ_GROUPS.map(([g, fields]) => `<h3 class="small muted" style="margin:14px 0 2px">${g}</h3>` + fields.map(([k, l]) => `<div class="toggle"><span>${l}</span>${sw('if_' + k, v.required_fields.includes(k))}</div>`).join('')).join('')}
    <div class="toggle"><span>Unit cost</span><span class="muted small">Always required</span></div>
    <h3>Show suggestions</h3><p class="muted small">Suggest a SKU for the next show when it has fewer than X units for Y or more shows.</p>
    <div class="grid"><label class="f">Fewer than (units)${F.int('is_u', v.show_suggest_max_units)}</label><label class="f">For at least (shows)${F.int('is_s', v.show_suggest_min_shows)}</label>
    <label class="f">Default low-stock threshold (units)${F.int('is_l', v.low_stock_default)}</label></div>
    <div class="actions"><button class="btn primary" id="is">Save inventory settings</button></div></div>`;
  $('#is').onclick = e => {
    try {
      const req = REQ_GROUPS.flatMap(([, f]) => f.map(([k]) => k)).filter(k => $('#if_' + k).checked);
      saveSetting('inventory', { required_fields: req, show_suggest_max_units: F.read.int('is_u'), show_suggest_min_shows: F.read.int('is_s'), low_stock_default: F.read.int('is_l') }, e.target);
    } catch (err) { toast(err.message, true); }
  };
  $('#lds').onclick = e => {
    const v = Object.fromEntries(LOT_DEFAULTS.map(([k]) => [k, $('#ld_' + k).value.trim()]));
    v.retail = v.retail.replace(/^\$/, ''); v.bin = v.bin.toUpperCase(); v.invoiced_qty = '';   // no Invoiced column any more (Dec 25): always blank
    if (v.retail && !/^\d{1,7}(\.\d{1,2})?$/.test(v.retail)) return toast('Retail price must be dollars, like 149.00', true);
    if (v.weight && !/^\d{1,4}(\.\d{1,2})?$/.test(v.weight)) return toast('Weight must be ounces, like 3.5', true);
    saveSetting('lot_defaults', v, e.target);
  };
  $('#airs').onclick = e => {
    const rules = $('#air').value.split('\n').map(x => x.trim()).filter(Boolean);
    if (rules.length > 40) return toast('Keep it to 40 rules or fewer', true);
    if (rules.some(x => x.length > 500)) return toast('Each rule must be under 500 characters', true);
    saveSetting('ai_receiving', { rules }, e.target);
  };
  $('#sxs').onclick = async e => { e.target.disabled = true;
    try { const r = await rpc('tfd_extra_set', { p_to: $('#sxt').value, p_reason: null }); toast(r.unchanged ? 'No changes' : 'Saved'); await renderSettings(); } catch (err) { toast(err.message, true); e.target.disabled = false; } };
  wireHistory(el);
  await secCategoryWeights($('#catw'));
}
// Default weight per category (0023): a blank weight on a lot row uses this, so the receiver never types weight.
async function secCategoryWeights(box) {
  const rows = await rpc('tfd_category_weights');
  box.innerHTML = `<div class="panel"><h2>Default weight per category</h2>
    <p class="muted small">Leave Weight blank on a lot row and the new SKU gets its category's weight (e.g. sunglasses with case). A weight typed on the row always wins.
      Matched SKUs keep their weight; one with no weight gets the default when it comes in again.</p>
    <table id="cwt"><tr><th>Category</th><th>Default weight</th><th>SKUs</th><th></th></tr>
    ${rows.map((r, i) => `<tr><td><b>${esc(r.category)}</b></td>
      <td><div class="affix"><input data-cw="${i}" type="number" step="0.01" min="0" style="width:90px" value="${r.weight_oz ?? ''}" placeholder="none"><span>oz</span></div></td>
      <td class="small">${n0(r.skus)}${r.skus_no_weight ? ` <span style="color:var(--warn)">(${n0(r.skus_no_weight)} with no weight)</span>` : ''}</td>
      <td><button class="btn sm" data-cws="${i}">Save</button></td></tr>`).join('')}
    <tr><td><input id="cwn" class="inp" placeholder="New category" style="width:180px"></td>
      <td><div class="affix"><input id="cwv" type="number" step="0.01" min="0" style="width:90px" placeholder="oz"><span>oz</span></div></td><td></td>
      <td><button class="btn sm" id="cwa">Add</button></td></tr></table>
    <p class="muted small">Categories come from your SKUs and lots. Clear a weight and save to remove the default.</p></div>`;
  const save = async (cat, raw, noWeight) => {
    const s = String(raw).trim(); const w = s === '' ? null : Number(s);
    if (w !== null && !(w > 0)) return toast('Weight must be more than 0 oz', true);
    let fill = false;
    if (w !== null && noWeight > 0) fill = confirm(`${n0(noWeight)} SKU(s) in ${cat} have no weight. Give them ${w} oz too?`);
    try { const r = await rpc('tfd_category_weight_set', { p_category: cat, p_weight_oz: w, p_fill_blank: fill });
      toast(r.unchanged ? 'No changes' : r.filled ? `Saved · ${n0(r.filled)} SKU(s) filled` : 'Saved'); secCategoryWeights(box); }
    catch (e) { toast(e.message, true); }
  };
  box.querySelectorAll('[data-cws]').forEach(b => b.onclick = () => { const r = rows[b.dataset.cws]; save(r.category, box.querySelector(`[data-cw="${b.dataset.cws}"]`).value, r.skus_no_weight); });
  box.querySelector('#cwa').onclick = () => { const c = box.querySelector('#cwn').value.trim(); if (!c) return toast('Type a category', true); save(c, box.querySelector('#cwv').value, 0); };
}
const VALUE_FIELDS = [['supplier', 'Supplier'], ['brand', 'Brand'], ['model', 'Model #'], ['color_code', 'Color code'], ['lens_size', 'Lens size'], ['name', 'Product name'],
  ['color_name', 'Color name'], ['category', 'Category'], ['subcategory', 'Subcategory'], ['specs', 'Specs'], ['bin', 'Bin']];
async function secValues(el) {
  S.valueField = S.valueField || 'brand';
  const vals = await rpc('tfd_value_usage', { p_field: S.valueField });
  el.innerHTML = `<div class="panel"><h2>Dropdown values</h2>
    <p class="muted small">Every value you've typed in a lot shows up in the dropdowns. Fix a misspelling here and it changes everywhere: SKUs, lots (including confirmed ones) and the dropdowns.
      Renaming to a value that already exists merges the two. Every change is logged and can be rolled back from Inventory → Versions.</p>
    <div class="row" style="margin-bottom:12px"><select id="vf" class="inp">${VALUE_FIELDS.map(([k, l]) => `<option value="${k}" ${k === S.valueField ? 'selected' : ''}>${l}</option>`).join('')}</select>
      <input id="vq" class="inp" placeholder="Search values" style="flex:1;min-width:160px"></div>
    <table id="vt"></table></div>`;
  const used = v => S.valueField === 'supplier' ? `${n0(v.lots)} lot(s)` : S.valueField === 'bin' ? `${n0(v.skus)} SKU(s)` : [v.skus ? n0(v.skus) + ' SKU(s)' : '', v.rows ? n0(v.rows) + ' lot row(s)' : ''].filter(Boolean).join(', ');
  const draw = () => {
    const lc = $('#vq').value.trim().toLowerCase();
    $('#vt').innerHTML = `<tr><th>Value</th><th>Used in</th><th></th></tr>${vals.filter(v => !lc || v.value.toLowerCase().includes(lc)).map(v => `<tr><td><b>${esc(v.value)}</b></td><td class="small">${used(v)}</td>
      <td>${S.valueField === 'bin' && v.value === 'NOT_ASSIGNED' ? '' : `<button class="btn" data-ed="${esc(v.value)}">Fix spelling</button>`}</td></tr>`).join('') || '<tr><td colspan="3" class="muted">No values yet.</td></tr>'}`;
    el.querySelectorAll('[data-ed]').forEach(b => b.onclick = () => editValue(b.dataset.ed));
  };
  const editValue = old => {
    const label = VALUE_FIELDS.find(f => f[0] === S.valueField)[1];
    const m = modal(`<h2>Fix ${esc(label.toLowerCase())}</h2><p>Current: <b>${esc(old)}</b></p>
      <label class="f">Change to<input id="vn" class="inp" value="${esc(old)}"></label><div id="vp"></div>
      <div class="err" id="ve"></div><div class="actions"><button class="btn" id="vchk">Preview</button><button class="btn primary hidden" id="vgo">Change everywhere</button></div>`);
    const go = async confirm => {
      try {
        const r = await rpc('tfd_value_rename', { p_field: S.valueField, p_old: old, p_new: $('#vn').value, p_confirm: confirm });
        if (!confirm) {
          const what = [r.skus ? n0(r.skus) + ' SKU(s)' : '', r.rows ? n0(r.rows) + ' lot row(s)' : '', r.lots ? n0(r.lots) + ' lot(s)' : ''].filter(Boolean).join(', ') || 'the bin';
          $('#vp').innerHTML = r.blocked ? `<div class="note bad">Can't do this: it would make SKUs identical (same brand, model, color, size): ${esc(r.blocked)}. Fix one of those SKUs in Stock first.</div>`
            : `<div class="note ${r.merge ? 'warn' : ''}">Will change ${what} from "${esc(old)}" to "${esc($('#vn').value.trim())}".${r.merge ? ' That value already exists, so the two will be merged into one.' : ''}</div>`;
          $('#vgo').classList.toggle('hidden', !!r.blocked);
          return;
        }
        m.remove(); toast('Changed everywhere'); secValues(el);
      } catch (e) { $('#ve').textContent = e.message; }
    };
    $('#vn').oninput = () => { $('#vgo').classList.add('hidden'); $('#vp').innerHTML = ''; };
    $('#vchk').onclick = () => go(false);
    $('#vgo').onclick = () => go(true);
  };
  $('#vf').onchange = () => { S.valueField = $('#vf').value; secValues(el); };
  $('#vq').oninput = draw;
  draw();
}
function secPhotos(el) {
  const v = S.settings.settings.photos;
  el.innerHTML = `<div class="panel"><div class="head"><h2>Packing photos</h2>${historyLink('photos')}</div>
    <div class="grid"><label class="f">Delete photos after (days)${F.int('ph_d', v.retention_days)}</label></div>
    <p class="muted small">Photos are compressed to about 200KB. A photo tied to an open refund or dispute is never auto-deleted, and every deletion is logged.</p>
    <div class="actions"><button class="btn primary" id="phs">Save</button></div></div>`;
  $('#phs').onclick = e => { try { saveSetting('photos', { retention_days: F.read.int('ph_d') }, e.target); } catch (err) { toast(err.message, true); } };
  wireHistory(el);
}
function secBackups(el) {
  el.innerHTML = `<div class="panel"><h2>Backups</h2>
    <p>The database lives on Supabase. On the Pro plan (switch before real shows) Supabase takes a <b>daily backup</b> automatically and keeps it for 7 days.</p>
    <p class="muted small">History is never overwritten inside the app either: every setting, rate and change is kept and shown in the Activity Log. A downloadable export arrives with Inventory.</p></div>`;
}
function secSecurity(el) {
  const v = S.settings.settings.security;
  el.innerHTML = `<div class="panel"><div class="head"><h2>Security</h2>${historyLink('security')}</div>
    <div class="grid"><label class="f">Sign admins out after idle (minutes)${F.int('sc_m', v.idle_signout_minutes)}</label></div>
    <div class="actions"><button class="btn primary" id="scs">Save</button></div></div>`;
  $('#scs').onclick = e => { try { saveSetting('security', { idle_signout_minutes: F.read.int('sc_m') }, e.target); } catch (err) { toast(err.message, true); } };
  wireHistory(el);
}
function secWhatnot(el) {
  const v = S.settings.settings.whatnot_export;
  const txt = (id, label, val, ph = '') => `<label class="f">${label}<input id="${id}" class="inp" value="${esc(val || '')}" placeholder="${ph}"></label>`;
  el.innerHTML = `<div class="panel"><div class="head"><h2>Whatnot export</h2>${historyLink('whatnot_export')}</div>
    <p class="muted small">Values written into every row of the Whatnot bulk-upload file. Type them exactly as Whatnot's own template expects (copy them from a row Whatnot accepted).</p>
    <div class="grid">${txt('wn_c', 'Category', v.category)}${txt('wn_s', 'Sub Category', v.subcategory)}${txt('wn_t', 'Type', v.type, 'Not set')}
      <label class="f">Starting price (Price column)<div class="affix"><span>$</span><input id="wn_p" type="number" min="0" step="1" value="${((v.start_price_cents ?? 100) / 100).toFixed(2)}" style="width:90px"></div></label>
      ${txt('wn_sp', 'Shipping Profile', v.shipping_profile, 'Not set')}${txt('wn_o', 'Offerable', v.offerable, 'e.g. TRUE or FALSE')}${txt('wn_h', 'Hazmat', v.hazmat, 'Not set')}${txt('wn_cd', 'Condition', v.condition, 'Leave blank')}</div>
    <div class="actions"><button class="btn primary" id="wns">Save</button></div></div>`;
  $('#wns').onclick = e => saveSetting('whatnot_export', { category: $('#wn_c').value, subcategory: $('#wn_s').value, type: $('#wn_t').value, price_source: v.price_source || 'retail',
    start_price_cents: Math.round(Number($('#wn_p').value || 0) * 100),
    shipping_profile: $('#wn_sp').value, offerable: $('#wn_o').value.toUpperCase(), hazmat: $('#wn_h').value, condition: $('#wn_cd').value }, e.target);
  wireHistory(el);
}
// ---------------- activity log ----------------
async function renderActivity() {
  const q = S.actQ || {}, flt = Object.fromEntries(Object.entries(q).filter(([, v]) => v));
  const d = await rpc('tfd_activity', { p_filters: { ...flt, grouped: true } });
  const opt = (arr, cur) => '<option value="">All</option>' + arr.map(a => `<option ${a === cur ? 'selected' : ''}>${esc(a)}</option>`).join('');
  const who = r => r.actor === 'Claude' ? '<span class="tag claude">Claude</span>' : esc(r.actor);
  const notes = r => [['Reason', r.reason], ['Request', r.request], ['File', r.file]].filter(x => x[1]).map(([l, t]) => `<div class="muted small">${l}: ${esc(t)}</div>`).join('');
  $('#main').innerHTML = `<div class="head"><div><h1>Activity Log</h1><p class="muted small">Every change, who made it and why. A big action is one line; open it to see each change. Entries can't be edited or deleted.</p></div></div>
    <div class="panel"><div class="grid">
      <label class="f">From<input type="date" id="af" class="inp" value="${q.from || ''}"></label><label class="f">To<input type="date" id="at" class="inp" value="${q.to || ''}"></label>
      <label class="f">Who<select id="aa" class="inp">${opt(d.facets.actors, q.actor)}</select></label><label class="f">Tab<select id="ab" class="inp">${opt(d.facets.tabs, q.tab)}</select></label>
      <label class="f">Action<select id="ac" class="inp">${opt(d.facets.actions, q.action)}</select></label><label class="f">Search (SKU, show, order #…)<input id="aq" class="inp" value="${esc(q.q || '')}"></label></div>
      <div class="actions"><button class="btn" id="ax">Clear</button><button class="btn primary" id="ago">Filter</button></div></div>
    <div class="panel"><table><tr><th>When</th><th>Who</th><th>Tab</th><th>What changed</th><th></th></tr>
    ${d.groups.map((g, i) => `<tr><td class="small" style="white-space:nowrap">${when(g.at)}${g.n > 1 && when(g.from) !== when(g.at) ? `<div class="muted">since ${when(g.from)}</div>` : ''}</td>
      <td>${who(g)}</td><td class="small">${esc(g.tab)}</td>
      <td>${esc(logTxt(g.summary))}${notes(g)}${g.undone ? `<div class="small"><span class="tag off">${g.n > 1 ? `${n0(g.undone)} of ${n0(g.n)} undone` : `Undone (#${g.undone_by})`}</span></div>` : ''}
        ${g.n > 1 ? `<div style="margin-top:4px"><button class="btn" data-more="${i}" aria-expanded="false">Show all ${n0(g.n)}</button></div>` : ''}</td>
      <td>${g.undo_id ? `<button class="btn" data-undo="${g.undo_id}">Undo</button>` : ''}</td></tr>
      ${g.n > 1 ? `<tr data-det="${i}" hidden><td colspan="5"><div style="max-height:360px;overflow:auto"></div></td></tr>` : ''}`).join('') || '<tr><td colspan="5" class="muted">Nothing here yet.</td></tr>'}
    </table>${d.groups.length >= 500 ? '<p class="muted small">Showing the newest 500 lines. Use the filters to go further back.</p>' : ''}</div>`;
  const known = {};   // entry id → summary, for the Undo window
  d.groups.forEach(g => { if (g.undo_id) known[g.undo_id] = g.undo_summary; });
  $('#ago').onclick = () => { S.actQ = { from: $('#af').value, to: $('#at').value, actor: $('#aa').value, tab: $('#ab').value, action: $('#ac').value, q: $('#aq').value }; renderActivity(); };
  $('#ax').onclick = () => { S.actQ = {}; renderActivity(); };
  const wireUndo = root => root.querySelectorAll('[data-undo]').forEach(b => b.onclick = () => {
    const id = Number(b.dataset.undo);
    const m = modal(`<h2>Undo this change?</h2><p>${esc(logTxt(known[id]))}</p><label class="f">Reason<input id="ur" class="inp"></label><div class="err" id="ue"></div>
      <div class="actions"><button class="btn primary" id="uy">Undo</button></div>`);
    m.querySelector('#uy').onclick = async () => {
      try { await rpc('tfd_undo', { p_id: id, p_reason: $('#ur').value, p_confirm: true }); m.remove(); toast('Undone'); renderActivity(); }
      catch (e) { $('#ue').textContent = e.message; }
    };
  });
  wireUndo($('#main'));
  document.querySelectorAll('[data-more]').forEach(b => b.onclick = async () => {
    const g = d.groups[b.dataset.more], tr = document.querySelector(`[data-det="${b.dataset.more}"]`), box = tr.querySelector('div');
    if (!tr.hidden) { tr.hidden = true; b.textContent = `Show all ${n0(g.n)}`; b.setAttribute('aria-expanded', 'false'); return; }
    if (!box.innerHTML) {
      try {
        const x = await rpc('tfd_activity', { p_filters: { ...flt, group: g.key } });
        x.rows.forEach(r => { known[r.id] = r.summary; });
        box.innerHTML = `<table>${x.rows.map(r => `<tr><td class="small" style="white-space:nowrap">${when(r.at)}</td>
          <td class="small">${esc(logTxt(r.summary))}${g.reason ? '' : notes(r)}${r.undone_by ? ` <span class="tag off">Undone (#${r.undone_by})</span>` : ''}</td>
          <td>${r.can_undo ? `<button class="btn" data-undo="${r.id}">Undo</button>` : ''}</td></tr>`).join('')}</table>`;
        wireUndo(box);
      } catch (e) { toast(e.message, true); return; }
    }
    tr.hidden = false; b.textContent = 'Hide'; b.setAttribute('aria-expanded', 'true');
  });
}

boot().catch(e => { $('#app').innerHTML = `<div class="center"><div class="card"><h1>Can't reach the app</h1><p class="muted">${esc(e.message)}</p></div></div>`; });
