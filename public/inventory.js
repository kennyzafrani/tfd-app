'use strict';
// Inventory tab: Lots (receiving), Adjustments, Stock, Lists, Bins, Versions. Uses rpc/modal/toast/esc/money/when/CFG/token from app.js.

const INV = { sub: 'lots', fv: {} };
const INV_SUBS = [['lots', 'Lots'], ['adjustments', 'Adjustments'], ['stock', 'Stock'], ['platforms', 'Platforms'], ['lists', 'Lists'], ['bins', 'Bins'], ['versions', 'Versions']];
const REASONS_OUT = ['damaged', 'lost', 'theft', 'personal/sample', 'return to supplier', 'count correction'];
const dollarsIn = v => { const s = String(v ?? '').replace(/[$,\s]/g, ''); if (s === '') return null; const n = Number(s); if (!Number.isFinite(n) || n < 0) throw new Error('"' + v + '" isn\'t a dollar amount'); return Math.round(n * 100); };
const intIn = (v, label) => { const s = String(v ?? '').trim(); if (s === '') return null; const n = Number(s); if (!Number.isInteger(n) || n < 0) throw new Error(label + ' must be a whole number'); return n; };
const numIn = (v, label) => { const s = String(v ?? '').trim(); if (s === '') return null; const n = Number(s); if (!Number.isFinite(n) || n < 0) throw new Error(label + ' must be a number'); return s; };
const dl = c => c === null || c === undefined ? '' : (c / 100).toFixed(2);
const prodLabel = p => p.name || [p.brand, p.model].filter(Boolean).join(' ') || 'SKU ' + (p.sku || '');
const prodSub = p => [p.brand, p.model, p.color_code, p.lens_size].filter(Boolean).join(' · ');
const S_inv = {};

async function renderInventory() {
  let sub = location.hash.split('/')[1];
  if (sub === 'receiving') sub = 'lots';
  if (sub && INV_SUBS.find(s => s[0] === sub)) INV.sub = sub;
  INV.lot = INV.sub === 'lots' ? (Number(location.hash.split('/')[2]) || null) : null;
  $('#main').innerHTML = `<div class="head"><div><h1>Inventory</h1></div></div>
    <div class="row" style="margin-bottom:16px">${INV_SUBS.map(([k, l]) => `<a class="btn ${k === INV.sub ? 'primary' : ''}" href="#inventory/${k}">${l}</a>`).join('')}</div>
    <div id="inv"></div>`;
  const el = $('#inv');
  try {
    INV.fv = await rpc('tfd_field_values');
    await ({ lots: invLots, adjustments: invAdjust, stock: invStock, platforms: invPlatforms, lists: invLists, bins: invBins, versions: invVersions })[INV.sub](el);
  } catch (e) { el.innerHTML = `<div class="note bad">${esc(e.message)}</div>`; }
}

// ================================================================ searchable dropdown (pick a past value, or + New)
const COMBO = { el: null, input: null, items: [], on: -1 };
function comboClose() { if (COMBO.el) COMBO.el.classList.add('hidden'); COMBO.input = null; }
function comboOpen(input) {
  if (!COMBO.el) { COMBO.el = document.createElement('div'); COMBO.el.id = 'combo'; document.body.appendChild(COMBO.el);
    COMBO.el.addEventListener('mousedown', e => { const d = e.target.closest('[data-i]'); if (!d) return; e.preventDefault(); comboPick(Number(d.dataset.i)); }); }
  COMBO.input = input;
  const key = input.dataset.combo, typed = input.value.trim(), lc = typed.toLowerCase();
  const all = INV.fv[key] || [];
  const hits = all.filter(v => !lc || String(v).toLowerCase().includes(lc)).slice(0, 60);
  const exact = all.some(v => String(v).toLowerCase() === lc);
  COMBO.items = hits.map(v => ({ v, label: esc(v) }));
  if (typed && !exact && (key === 'supplier' || key === 'brand')) COMBO.items.push({ v: typed, label: `+ New ${esc(key === 'bin' ? 'bin' : 'value')}: “${esc(typed)}”`, isNew: true });
  if (!COMBO.items.length) return comboClose();
  COMBO.on = -1;
  COMBO.el.innerHTML = COMBO.items.map((it, i) => `<div data-i="${i}" class="${it.isNew ? 'new' : ''}">${it.label}</div>`).join('');
  const r = input.getBoundingClientRect();
  Object.assign(COMBO.el.style, { left: r.left + 'px', top: (r.bottom + 2) + 'px', minWidth: Math.max(r.width, 180) + 'px' });
  COMBO.el.classList.remove('hidden');
}
function comboPick(i) {
  const it = COMBO.items[i], input = COMBO.input; if (!it || !input) return;
  input.value = it.v;
  const key = input.dataset.combo;
  if (it.isNew) { INV.fv[key] = [...(INV.fv[key] || []), it.v]; }
  comboClose();
  input.dispatchEvent(new Event('change', { bubbles: true }));
}
document.addEventListener('focusin', e => { if (e.target.matches && e.target.matches('input[data-combo]')) comboOpen(e.target); });
document.addEventListener('input', e => { if (e.target.matches && e.target.matches('input[data-combo]')) comboOpen(e.target); });
document.addEventListener('focusout', e => { if (e.target === COMBO.input) setTimeout(() => { if (document.activeElement !== COMBO.input) comboClose(); }, 120); });
document.addEventListener('scroll', () => comboClose(), true);
document.addEventListener('keydown', e => {
  if (!COMBO.input || e.target !== COMBO.input || COMBO.el.classList.contains('hidden')) return;
  const n = COMBO.items.length;
  if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); COMBO.on = (COMBO.on + (e.key === 'ArrowDown' ? 1 : -1) + n) % n;
    COMBO.el.querySelectorAll('[data-i]').forEach((d, i) => d.classList.toggle('on', i === COMBO.on)); COMBO.el.children[COMBO.on]?.scrollIntoView({ block: 'nearest' }); }
  else if (e.key === 'Enter' && COMBO.on >= 0) { e.preventDefault(); comboPick(COMBO.on); }
  else if (e.key === 'Escape') comboClose();
});
const comboInput = (id, key, val, extra = '') => `<input id="${id}" class="inp" data-combo="${key}" autocomplete="off" value="${esc(val ?? '')}" ${extra}>`;

// ================================================================ lot photos (private storage, admins only)
function shrinkImage(file, max = 1600) {
  return new Promise((res, rej) => {
    const img = new Image();
    img.onload = () => { const k = Math.min(1, max / Math.max(img.width, img.height)); const c = document.createElement('canvas');
      c.width = Math.round(img.width * k); c.height = Math.round(img.height * k); c.getContext('2d').drawImage(img, 0, 0, c.width, c.height);
      URL.revokeObjectURL(img.src); c.toBlob(b => b ? res(b) : rej(new Error('Could not read the photo')), 'image/jpeg', 0.85); };
    img.onerror = () => rej(new Error('Could not read "' + file.name + '" (use JPG or PNG)'));
    img.src = URL.createObjectURL(file);
  });
}
async function uploadLotPhoto(lotId, file, lineId) {
  const blob = await shrinkImage(file);
  const path = `lot-${lotId}/${Date.now()}-${Math.random().toString(36).slice(2, 8)}.jpg`;
  const t = await token();
  const r = await fetch(`${CFG.url}/storage/v1/object/lot-photos/${path}`, { method: 'POST', headers: { apikey: CFG.anonKey, Authorization: 'Bearer ' + t, 'Content-Type': 'image/jpeg' }, body: blob });
  if (!r.ok) throw new Error('Photo upload failed: ' + ((await r.json().catch(() => ({}))).message || r.status));
  await rpc('tfd_line_photo_add', { p_receipt_id: lotId, p_line_id: lineId, p_path: path });
}
async function signPhotos(paths) {
  if (!paths.length) return {};
  const t = await token();
  const r = await fetch(`${CFG.url}/storage/v1/object/sign/lot-photos`, { method: 'POST', headers: { apikey: CFG.anonKey, Authorization: 'Bearer ' + t, 'Content-Type': 'application/json' }, body: JSON.stringify({ expiresIn: 3600, paths }) });
  const d = await r.json().catch(() => []);
  const out = {}; (Array.isArray(d) ? d : []).forEach(x => { if (x.signedURL) out[x.path] = CFG.url + '/storage/v1' + x.signedURL; });
  return out;
}
// one cell per SKU row: thumbnails + add button. Internal only (not the listing image).
async function fillPhotoCells(root, r, reload) {
  const urls = await signPhotos(r.photos.map(p => p.path)).catch(() => ({}));
  const req = (r.required || []).includes('lot_photo');
  root.querySelectorAll('[data-phl]').forEach(td => {
    const lid = Number(td.dataset.phl), mine = r.photos.filter(p => p.line_id === lid);
    td.innerHTML = `<div class="phcell ${req && !mine.length && r.status === 'draft' ? 'bad' : ''}" title="${req && !mine.length ? 'Lot image is required' : 'Lot image: photo of the item / box (internal)'}">
      ${mine.map(p => `<img src="${esc(urls[p.path] || '')}" alt="Lot image" data-big="${esc(urls[p.path] || '')}" data-phid="${p.id}">`).join('')}
      <label class="phadd" title="Add lot image">+<input type="file" accept="image/*" multiple></label></div>`;
    td.querySelector('input').onchange = async e => {
      const files = [...e.target.files]; if (!files.length) return;
      toast(`Uploading ${files.length} image(s)…`);
      try { for (const f of files) await uploadLotPhoto(r.id, f, lid); toast('Lot image added'); reload(); } catch (err) { toast(err.message, true); }
    };
    td.querySelectorAll('[data-big]').forEach(i => i.onclick = () => {
      const m = modal(`<img src="${i.dataset.big}" alt="Lot image" style="width:100%;border-radius:8px"><div class="actions"><button class="btn danger" id="phdel">Remove this image</button></div>`);
      m.querySelector('.modal').style.maxWidth = '900px';
      m.querySelector('#phdel').onclick = async () => { try { await rpc('tfd_lot_photo_delete', { p_id: Number(i.dataset.phid) }); m.remove(); reload(); } catch (e) { toast(e.message, true); } };
    });
  });
}

// ================================================================ Lots
// receiver fills the first 4, then Bin; the rest is filled from the invoice. Supplier, Invoice # and Date are entered once on the lot, not per row.
// Kenny (Dec 25): no Invoiced column anywhere on screen; a row's invoiced qty always follows its received qty (0 on a not-on-invoice row)
const invFor = l => l.not_on_invoice ? 0 : (l.received_qty ?? null);
const TEMPLATE_COLS = ['Brand', 'UPC', 'Model #', 'Received Qty', 'Bin', 'Unit Cost', 'Color Code', 'Color Name', 'Lens Size',
  'Retail Price', 'Weight (oz)', 'Category', 'Subcategory', 'Specs', 'Image URL', 'Not on invoice'];   // Not on invoice: "yes" for a substitute / extra item (cost may stay blank)   // the product name is made from brand, model, color and size
const COL_KEYS = { 'supplier': 'supplier', 'invoice #': 'invoice_no', 'invoice': 'invoice_no', 'date': 'date', 'brand': 'brand', 'model #': 'model', 'model': 'model',
  'color code': 'color_code', 'lens size': 'lens_size', 'upc': 'upc', 'product name': 'name', 'color name': 'color_name', 'invoiced qty': 'invoiced_qty', 'quantity': 'invoiced_qty',
  'received qty': 'received_qty', 'unit cost': 'unit_cost', 'retail price': 'retail', 'weight (oz)': 'weight_oz', 'weight': 'weight_oz', 'category': 'category',
  'subcategory': 'subcategory', 'specs': 'specs', 'image url': 'image_url', 'bin': 'bin_code', 'not on invoice': 'not_on_invoice' };
function templateToLines(rows) {
  if (!rows.length) throw new Error('The file is empty');
  const map = rows[0].map(h => COL_KEYS[h.trim().toLowerCase()]);
  if (!map.some(Boolean)) throw new Error('No TFD template columns found. Download the template and convert the invoice into it.');
  const meta = {}, lines = [];
  rows.slice(1).forEach((r, i) => {
    const o = {}; map.forEach((k, j) => { if (k) o[k] = (r[j] ?? '').trim(); });
    if (o.supplier && !meta.supplier) meta.supplier = o.supplier;
    if (o.invoice_no && !meta.invoice_no) meta.invoice_no = o.invoice_no;
    if (o.date && !meta.date) meta.date = o.date;
    const { supplier, invoice_no, date, ...rest } = o;
    if (!Object.values(rest).some(Boolean)) return;
    try {
      const rq = intIn(o.received_qty, 'Received qty') ?? intIn(o.invoiced_qty, 'Quantity'), noi = /^(y|yes|x|true|1)$/i.test(o.not_on_invoice || '');   // one quantity column = received
      lines.push({ brand: o.brand, model: o.model, color_code: o.color_code, lens_size: o.lens_size, upc: o.upc, name: o.name, color_name: o.color_name,
        invoiced_qty: invFor({ not_on_invoice: noi, received_qty: rq }), received_qty: rq, unit_cost_cents: dollarsIn(o.unit_cost),
        retail_cents: dollarsIn(o.retail), weight_oz: numIn(o.weight_oz, 'Weight'), category: o.category, subcategory: o.subcategory, specs: o.specs, image_url: o.image_url, bin_code: o.bin_code,
        not_on_invoice: /^(y|yes|x|true|1)$/i.test(o.not_on_invoice || '') });
    } catch (e) { throw new Error('Row ' + (i + 2) + ': ' + e.message); }
  });
  return { meta, lines };
}

async function invLots(el) {
  if (INV.lot) return lotView(el, INV.lot);
  const rs = await rpc('tfd_receipts');
  const q = INV.lotQ = INV.lotQ || { q: '', supplier: '', invoice: '', from: '', to: '', skuMin: '', skuMax: '', costMin: '', costMax: '', status: '' };
  const suppliers = [...new Set(rs.map(r => r.supplier).filter(Boolean))].sort();
  const lsel = new Set();
  el.innerHTML = `<div class="panel"><div class="head"><div><h2>Lots</h2><div class="muted small">Each inventory upload is a lot. Nothing changes stock until you confirm the count.</div></div><div class="row">
      <button class="btn" id="tpl">Download template</button><button class="btn danger" id="ldel" disabled>Delete selected</button><button class="btn primary" id="newr">New lot</button></div></div>
    <div class="row" style="margin-bottom:10px"><input id="lq" class="inp" style="flex:1;min-width:220px" placeholder="Search anything in a lot: name, supplier, invoice, brand, model, UPC, SKU…" value="${esc(q.q)}">
      <button class="btn" id="lfx">Clear filters</button></div>
    <div class="grid filters">
      <label class="f">Supplier<select id="lf_supplier" class="inp"><option value="">All</option>${suppliers.map(s => `<option ${s === q.supplier ? 'selected' : ''}>${esc(s)}</option>`).join('')}</select></label>
      <label class="f">Invoice #<input id="lf_invoice" class="inp" value="${esc(q.invoice)}"></label>
      <label class="f">Date from<input id="lf_from" type="date" class="inp" value="${esc(q.from)}"></label><label class="f">Date to<input id="lf_to" type="date" class="inp" value="${esc(q.to)}"></label>
      <label class="f">SKUs from<input id="lf_skuMin" type="number" min="0" class="inp" value="${esc(q.skuMin)}"></label><label class="f">SKUs to<input id="lf_skuMax" type="number" min="0" class="inp" value="${esc(q.skuMax)}"></label>
      <label class="f">Cost from ($)<input id="lf_costMin" type="number" min="0" step="0.01" class="inp" value="${esc(q.costMin)}"></label><label class="f">Cost to ($)<input id="lf_costMax" type="number" min="0" step="0.01" class="inp" value="${esc(q.costMax)}"></label>
      <label class="f">Status<select id="lf_status" class="inp">${[['', 'All'], ['draft', 'Draft'], ['confirmed', 'Confirmed'], ['undone', 'Undone']].map(([v, l]) => `<option value="${v}" ${v === q.status ? 'selected' : ''}>${l}</option>`).join('')}</select></label></div>
    <div style="overflow-x:auto"><table id="ltbl"></table></div></div>`;
  const draw = () => {
    const num = (v, f) => v === '' ? null : f(Number(v));
    const lc = q.q.trim().toLowerCase();
    const rows = rs.filter(r => (!lc || (r.search || '').toLowerCase().includes(lc)) && (!q.supplier || r.supplier === q.supplier)
      && (!q.invoice || (r.invoice_no || '').toLowerCase().includes(q.invoice.toLowerCase())) && (!q.from || r.received_date >= q.from) && (!q.to || r.received_date <= q.to)
      && (num(q.skuMin, x => r.skus >= x) ?? true) && (num(q.skuMax, x => r.skus <= x) ?? true)
      && (num(q.costMin, x => r.cost_cents >= x * 100) ?? true) && (num(q.costMax, x => r.cost_cents <= x * 100) ?? true) && (!q.status || r.status === q.status));
    $('#ltbl').innerHTML = `<tr><th><input type="checkbox" id="lall"></th><th>Lot name</th><th>Supplier</th><th>Invoice</th><th>Date</th><th>SKUs</th><th>Units</th><th>Cost</th><th>Photos</th><th>Status</th></tr>
      ${rows.map(r => `<tr data-r="${r.id}" class="click"><td data-cb><input type="checkbox" data-ls="${r.id}" ${lsel.has(r.id) ? 'checked' : ''} ${r.status === 'undone' ? 'disabled' : ''}></td><td><b>${esc(r.name)}</b></td><td>${esc(r.supplier || '—')}</td><td>${esc(r.invoice_no || '—')}</td><td style="white-space:nowrap">${esc(r.received_date)}</td>
        <td>${r.skus}</td><td>${r.units}</td><td class="mono">${money(r.cost_cents)}</td><td>${r.photos || ''}</td>
        <td>${r.status === 'draft' ? '<span class="tag">Draft</span>' : r.status === 'undone' ? '<span class="tag off">Undone</span>' : 'Confirmed'}${r.discrepancies ? ` <span class="tag off">${r.discrepancies} count diff</span>` : ''}${r.not_on_invoice ? ` <span class="tag off">${r.not_on_invoice} not on invoice</span>` : ''}${r.cost_pending ? ` <span class="tag off" style="color:var(--bad)">${r.cost_pending} cost pending</span>` : ''}</td></tr>`).join('')
        || `<tr><td colspan="10" class="muted">${rs.length ? 'No lots match.' : 'No lots yet. Click New lot.'}</td></tr>`}`;
    el.querySelectorAll('[data-r]').forEach(tr => tr.onclick = e => { if (e.target.closest('[data-cb]')) return; location.hash = '#inventory/lots/' + tr.dataset.r; });
    const upd = () => { $('#ldel').disabled = !lsel.size; $('#ldel').textContent = lsel.size ? `Delete selected (${lsel.size})` : 'Delete selected'; };
    el.querySelectorAll('[data-ls]').forEach(cb => cb.onchange = () => { cb.checked ? lsel.add(Number(cb.dataset.ls)) : lsel.delete(Number(cb.dataset.ls)); upd(); });
    $('#lall').onchange = e => el.querySelectorAll('[data-ls]:not([disabled])').forEach(cb => { cb.checked = e.target.checked; cb.onchange(); });
    upd();
  };
  $('#lq').oninput = () => { q.q = $('#lq').value; draw(); };
  ['supplier', 'invoice', 'from', 'to', 'skuMin', 'skuMax', 'costMin', 'costMax', 'status'].forEach(k => { $('#lf_' + k).oninput = $('#lf_' + k).onchange = () => { q[k] = $('#lf_' + k).value; draw(); }; });
  $('#lfx').onclick = () => { INV.lotQ = null; invLots(el); };
  $('#tpl').onclick = () => downloadCSV('TFD Lot Template.csv', TEMPLATE_COLS, []);
  $('#ldel').onclick = () => lotDeleteModal(rs.filter(r => lsel.has(r.id)), () => invLots(el));
  $('#newr').onclick = () => {
    const m = modal(`<h2>New lot</h2><div class="grid">
      <label class="f">Supplier${comboInput('rs', 'supplier', '')}</label>
      <label class="f">Invoice #<input id="ri" class="inp"></label>
      <label class="f">Date received<input id="rd" class="inp" type="date" value="${new Date().toLocaleDateString('en-CA')}"></label></div>
      <label class="f" style="margin-top:12px">TFD template CSV (leave empty to type the rows in yourself)<input id="rf" type="file" accept=".csv"></label>
      <p class="muted small">The lot is named Supplier · Invoice # · Date automatically. You can rename it.</p>
      <div class="err" id="re"></div><div class="actions"><button class="btn primary" id="rgo">Create lot</button></div>
      <div class="panel" style="margin-top:14px"><h3 style="margin-top:0">Or receive with AI</h3>
        <p class="muted small">Chat with AI: attach your receiver's count sheet and/or the invoice, fix anything in plain words, then make the draft lot. <a href="/TFD-Receiver-Count.xlsx" download id="rtpl">Download the receiver count sheet</a> (Brand, Model / Name, UPC, Received Qty, Unit Cost).</p>
        <div class="actions"><button class="btn primary" id="rai">Receive with AI</button></div></div>`);
    m.querySelector('#rai').onclick = () => { const typed = { supplier: m.querySelector('#rs').value.trim(), invoice_no: m.querySelector('#ri').value.trim(), date: m.querySelector('#rd').value }; m.remove(); aiReceive(typed); };
    m.querySelector('#rgo').onclick = async () => {
      try {
        let lines = [], meta = {}, fname = null;
        const f = $('#rf').files[0];
        if (f) { ({ meta, lines } = templateToLines(parseCSV(await f.text()))); fname = f.name; }
        const id = await rpc('tfd_receipt_create', { p_supplier: $('#rs').value.trim() || meta.supplier || '', p_invoice_no: $('#ri').value.trim() || meta.invoice_no || '',
          p_date: $('#rd').value || meta.date || null, p_lines: lines.length ? lines : [{}], p_source_file: fname });
        m.remove(); location.hash = '#inventory/lots/' + id;
      } catch (e) { $('#re').textContent = e.message; }
    };
  };
  draw();
}

// ---------------------------------------------------------------- Receiving chat (Supabase Edge Function ai-lot-reader)
// Talk to AI while receiving: attach the receiver's count sheet / invoice, correct it in plain words, then
// "Create draft lot". The server stores nothing; this page keeps the conversation and sends it each turn.
const AI_IMG_MAX = 2000;   // longest side in px; smaller photos read just as well, cost less and upload faster
const b64 = buf => { let s = ''; const a = new Uint8Array(buf); for (let i = 0; i < a.length; i += 0x8000) s += String.fromCharCode.apply(null, a.subarray(i, i + 0x8000)); return btoa(s); };
// minimal .xlsx reader (zip + XML, no library): first sheet → CSV text. Text cells keep leading zeros.
async function xlsxToCSV(buf) {
  const dv = new DataView(buf), u8 = new Uint8Array(buf), dec = new TextDecoder();
  let eocd = -1;
  for (let i = u8.length - 22; i >= Math.max(0, u8.length - 66000); i--) if (dv.getUint32(i, true) === 0x06054b50) { eocd = i; break; }
  if (eocd < 0) throw new Error('not a valid Excel file');
  const files = {};
  let p = dv.getUint32(eocd + 16, true);
  for (let n = dv.getUint16(eocd + 10, true); n > 0; n--) {
    if (dv.getUint32(p, true) !== 0x02014b50) break;
    const method = dv.getUint16(p + 10, true), csize = dv.getUint32(p + 20, true), nl = dv.getUint16(p + 28, true), el = dv.getUint16(p + 30, true), cl = dv.getUint16(p + 32, true), off = dv.getUint32(p + 42, true);
    files[dec.decode(u8.subarray(p + 46, p + 46 + nl))] = { method, csize, off };
    p += 46 + nl + el + cl;
  }
  const read = async name => {
    const f = files[name]; if (!f) return null;
    const start = f.off + 30 + dv.getUint16(f.off + 26, true) + dv.getUint16(f.off + 28, true);
    const raw = u8.subarray(start, start + f.csize);
    if (f.method === 0) return dec.decode(raw);
    const s = new Blob([raw]).stream().pipeThrough(new DecompressionStream('deflate-raw'));
    return dec.decode(await new Response(s).arrayBuffer());
  };
  const xml = t => new DOMParser().parseFromString(t, 'application/xml');
  const ss = await read('xl/sharedStrings.xml');
  const shared = ss ? [...xml(ss).getElementsByTagName('si')].map(si => [...si.getElementsByTagName('t')].map(t => t.textContent).join('')) : [];
  const sheetName = files['xl/worksheets/sheet1.xml'] ? 'xl/worksheets/sheet1.xml' : Object.keys(files).filter(k => /^xl\/worksheets\/sheet\d+\.xml$/.test(k)).sort()[0];
  if (!sheetName) throw new Error('no sheet found in the Excel file');
  const col = ref => { let n = 0; for (const ch of ref.replace(/\d+$/, '')) n = n * 26 + ch.charCodeAt(0) - 64; return n - 1; };
  const lines = [];
  for (const row of xml(await read(sheetName)).getElementsByTagName('row')) {
    const cells = [];
    for (const c of row.getElementsByTagName('c')) {
      const t = c.getAttribute('t'), v = c.getElementsByTagName('v')[0];
      let val = t === 's' ? (shared[Number(v && v.textContent)] ?? '') : t === 'inlineStr' ? [...c.getElementsByTagName('t')].map(x => x.textContent).join('') : (v ? v.textContent : '');
      if (!t && /^\d+(\.\d+)?E\+\d+$/i.test(val) && Number.isSafeInteger(Number(val))) val = Number(val).toFixed(0);   // 1.2345E+11 → all digits
      cells[col(c.getAttribute('r') || 'A1')] = val;
    }
    if (cells.some(x => x !== undefined && x !== '')) lines.push([...cells].map(x => { x = x ?? ''; return /[",\n\r]/.test(x) ? '"' + x.replace(/"/g, '""') + '"' : x; }).join(','));
  }
  return lines.join('\n');
}
async function aiFile(f) {
  const n = f.name.toLowerCase();
  if (f.type === 'application/pdf' || n.endsWith('.pdf')) return { name: f.name, media_type: 'application/pdf', data: b64(await f.arrayBuffer()) };
  if (n.endsWith('.xlsx')) {
    try { return { name: f.name, media_type: 'text/plain', text: await xlsxToCSV(await f.arrayBuffer()) }; }
    catch (e) { throw new Error(f.name + ': could not open it (' + e.message + '). Save it as CSV or PDF and try again'); }
  }
  if (/\.(csv|txt|tsv)$/.test(n) || /^text\//.test(f.type)) return { name: f.name, media_type: 'text/plain', text: await f.text() };
  if (/\.(xls|numbers)$/.test(n)) throw new Error(f.name + ': save it as .xlsx, CSV or PDF first');
  if (f.type.startsWith('image/') || /\.(jpe?g|png|webp|gif|heic|heif)$/.test(n)) {
    try {
      const bmp = await createImageBitmap(f);
      const k = Math.min(1, AI_IMG_MAX / Math.max(bmp.width, bmp.height));
      const c = document.createElement('canvas'); c.width = Math.round(bmp.width * k); c.height = Math.round(bmp.height * k);
      c.getContext('2d').drawImage(bmp, 0, 0, c.width, c.height);
      const blob = await new Promise(r => c.toBlob(r, 'image/jpeg', 0.85));
      return { name: f.name, media_type: 'image/jpeg', data: b64(await blob.arrayBuffer()) };
    } catch {
      if (/^image\/(jpeg|png|gif|webp)$/.test(f.type)) return { name: f.name, media_type: f.type, data: b64(await f.arrayBuffer()) };
      throw new Error(f.name + ": this photo type can't be opened here. Take a screenshot of it or save it as JPG");
    }
  }
  throw new Error(f.name + ": this file type can't be read. Use PDF, a photo, Excel or CSV");
}
async function aiCall(fn, payload) {
  const t = await token();
  if (!t) throw new Error('Please sign in again');
  const r = await fetch(`${CFG.url}/functions/v1/${fn}`, { method: 'POST', headers: { apikey: CFG.anonKey, Authorization: 'Bearer ' + t, 'Content-Type': 'application/json' }, body: JSON.stringify(payload) });
  const d = await r.json().catch(() => ({}));
  if (r.status === 404) throw new Error("The AI isn't set up on the server yet");
  if (!r.ok) throw new Error(d.error || d.message || 'The AI failed (' + r.status + ')');
  return d;
}
// ---- Receive with AI (big lots, Dec 24): the app keeps the rows and reads the TFD count sheet itself (any size, nothing for the
// AI to retype). The AI answers with CHANGES only (set / add / remove by row #), in parts when there are many ("more" → the page
// sends "continue" by itself), and the page applies them. Every row value from the AI is text ("" = blank).
const AI_FIELDS = ['brand', 'upc', 'model', 'color_code', 'color_name', 'lens_size', 'invoiced_qty', 'received_qty', 'unit_cost', 'retail', 'bin', 'specs',
  'category', 'subcategory', 'weight_oz', 'image_url', 'not_on_invoice', 'note'];
const AI_AUTO_MAX = 60;   // most automatic "continue" parts in a row
// text → the row's value: null = blank, undefined = not a valid value (never guessed)
function aiVal(f, v) {
  const t = v === null || v === undefined || String(v).trim() === '' ? null : String(v).trim();
  if (f === 'not_on_invoice') return t !== null && /^(true|yes|1)$/i.test(t);
  if (t === null) return null;
  if (f === 'unit_cost' || f === 'retail' || f === 'weight_oz') { const y = Number(t.replace(/[$,]/g, '')); return Number.isFinite(y) && y >= 0 ? y : undefined; }
  if (f === 'invoiced_qty' || f === 'received_qty') { const y = Number(t.replace(/,/g, '')); return Number.isInteger(y) && y >= 0 ? y : undefined; }
  if (f === 'upc') return t.replace(/\s/g, '');
  return t;
}
const aiBlank = () => Object.fromEntries(AI_FIELDS.map(f => [f, f === 'not_on_invoice' ? false : null]));
// A spreadsheet the app can read itself, exactly as it is: the TFD receiver count sheet (Brand, Model / Name, UPC, Received Qty,
// Unit Cost), the lot template, or any CSV / Excel whose header names lot columns. Null if it has no such header (the AI reads it).
const AI_COLS = { ...Object.fromEntries(Object.entries(COL_KEYS).map(([k, f]) => [k, f === 'bin_code' ? 'bin' : f])),
  'model / name': 'model', 'model/name': 'model', 'model name': 'model', 'received': 'received_qty', 'received count': 'received_qty', 'cost': 'unit_cost', 'msrp': 'retail', 'retail': 'retail',
  // supplier invoice headers (Dec 25, first real order): Barcode, Nome brand, DESCRIPTION, QUANTITY, PRICE
  'barcode': 'upc', 'ean': 'upc', 'upc code': 'upc', 'nome brand': 'brand', 'brand name': 'brand', 'description': 'model', 'item description': 'model',
  'qty': 'invoiced_qty', 'price': 'unit_cost', 'unit price': 'unit_cost',
  // other common invoice / packing-list headers (any vendor); a file whose headers aren't known at all goes to the AI to read
  'gtin': 'upc', 'upc/ean': 'upc', 'ean/upc': 'upc', 'barcode number': 'upc', 'manufacturer': 'brand', 'designer': 'brand', 'marca': 'brand',
  'style': 'model', 'style #': 'model', 'style no': 'model', 'model no': 'model', 'model number': 'model', 'item name': 'model', 'descrizione': 'model',
  'color': 'color_code', 'colour': 'color_code', 'color #': 'color_code', 'colour code': 'color_code', 'color description': 'color_name', 'colour name': 'color_name',
  'size': 'lens_size', 'eye size': 'lens_size', 'lens': 'lens_size', 'qty shipped': 'invoiced_qty', 'shipped': 'invoiced_qty', 'units': 'invoiced_qty', 'pcs': 'invoiced_qty', 'quantita': 'invoiced_qty',
  'qty received': 'received_qty', 'counted': 'received_qty', 'net price': 'unit_cost', 'wholesale': 'unit_cost', 'wholesale price': 'unit_cost', 'unit cost $': 'unit_cost', 'prezzo': 'unit_cost',
  'srp': 'retail', 'retail price $': 'retail' };
// Eyewear invoice descriptions like "CAH FRAME CH 0018 FWM 49 19 145" = [brand code] [type] model color lens bridge temple.
// Split ONLY when a row fits that exactly (last three are 2-, 1-2- and 3-digit numbers); lens "00" = not given. Anything else stays for the AI.
const AI_TYPE_WORDS = ['FRAME', 'FRAMES', 'SUN', 'SUNGLASS', 'SUNGLASSES', 'OPTICAL', 'OPT', 'RX'];
function aiSplitDesc(desc, type) {
  const t = String(desc || '').trim().split(/\s+/), n = t.length;
  if (n < 5) return null;
  const [color, lens, bridge, temple] = t.slice(n - 4);
  if (!/^\d{2}$/.test(lens) || !/^\d{1,2}$/.test(bridge) || !/^\d{3}$/.test(temple)) return null;
  const tw = String(type || '').trim().toUpperCase().split(/\s+/).filter(Boolean);
  const typeAt = i => tw.length && tw.every((w, k) => (t[i + k] || '').toUpperCase() === w) ? tw.length : AI_TYPE_WORDS.includes((t[i] || '').toUpperCase()) ? 1 : 0;
  let i = 0, k;
  if (/^[A-Z]{2,4}$/.test(t[0]) && (k = typeAt(1))) i = 1 + k; else if ((k = typeAt(0))) i = k;
  const model = t.slice(i, n - 4).join(' ');
  if (!model || /^\d+$/.test(color) && color.length < 2) return null;
  return { model, color_code: color, lens_size: lens === '00' ? null : lens, size: `${lens}-${bridge}-${temple}` };
}
function aiSheet(text) {
  const rs = parseCSV(text), key = h => String(h ?? '').replace(/^\uFEFF/, '').trim().toLowerCase().replace(/\s+/g, ' ');
  const hi = rs.slice(0, 5).findIndex(r => { const f = r.map(h => AI_COLS[key(h)]).filter(Boolean); return f.length >= 2 && f.some(x => ['brand', 'model', 'upc'].includes(x)); });
  if (hi < 0) return null;
  const head = rs[hi].map(h => String(h ?? '').replace(/^\uFEFF/, '').trim()), map = head.map(h => AI_COLS[key(h)] || null), seen = new Set(), skipped = [], extraIdx = [];
  map.forEach((f, j) => { if (!f || f === 'name' || seen.has(f)) { if (head[j]) { skipped.push(head[j]); extraIdx.push(j); } map[j] = null; } else seen.add(f); });
  const cols = AI_FIELDS.filter(f => seen.has(f)), meta = {}, rows = [], bad = [], totals = [];
  rs.slice(hi + 1).forEach((r, k) => {
    const line = hi + 2 + k, o = aiBlank(), notes = [];
    map.forEach((f, j) => {
      if (!f) return; const raw = String(r[j] ?? '').trim();
      if (f === 'supplier' || f === 'invoice_no' || f === 'date') { if (raw && !meta[f]) meta[f] = raw; return; }
      const val = aiVal(f, raw);
      if (val === undefined) notes.push(`${head[j]} "${raw}" isn't a valid ${f.endsWith('qty') ? 'whole number' : 'number'}`); else o[f] = val;
    });
    if (!AI_FIELDS.some(f => f !== 'not_on_invoice' && o[f] !== null) && !notes.length) return;   // empty line
    // a line with no brand, UPC or model but numbers = the invoice's totals line: not a product. Kept aside to check the sums.
    if (o.brand === null && o.upc === null && o.model === null) { totals.push({ line, qty: o.invoiced_qty ?? o.received_qty, raw: r.map(x => String(x ?? '').trim()).filter(Boolean).join(' | ') }); return; }
    o._x = Object.fromEntries(extraIdx.map(j => [head[j], String(r[j] ?? '').trim()]));   // columns the app doesn't use, shown to the AI as-is
    if (notes.length) { bad.push(`line ${line}: ${notes.join('; ')}`); o.note = [o.note, ...notes].filter(Boolean).join('; '); }
    rows.push(o);
  });
  // Kenny (Dec 25): a sheet with ONE quantity column (Quantity, Received or Invoiced) is what goes into the system: it counts as
  // both invoiced and received. Only a sheet with both columns keeps them apart.
  const q1 = ['invoiced_qty', 'received_qty'].filter(f => seen.has(f));
  if (q1.length === 1) { const other = q1[0] === 'invoiced_qty' ? 'received_qty' : 'invoiced_qty'; rows.forEach(o => { o[other] = o[q1[0]]; }); seen.add(other); }
  // a description column (no color / size columns): split the rows that fit the eyewear pattern exactly
  const descCol = head.find((h, j) => map[j] === 'model' && /desc/i.test(h)), split = { done: 0, left: [] };
  if (descCol && !seen.has('color_code') && !seen.has('lens_size')) {
    const typeCol = head.find(h => /^type$/i.test(h));
    rows.forEach(o => { const d = o.model, x = aiSplitDesc(d, typeCol ? o._x[typeCol] : '');
      o._x[descCol + ' (as on the file)'] = d;
      if (x) { o.model = x.model; o.color_code = x.color_code; o.lens_size = x.lens_size; o._x.Size = x.size; split.done++; } else split.left.push(d); });
    if (split.done) { seen.add('color_code'); seen.add('lens_size'); }
  }
  cols.splice(0, cols.length, ...AI_FIELDS.filter(f => seen.has(f)));
  // duplicates the app can't confirm as two SKUs: same brand + model + color + size on two rows
  const idk = o => [o.brand, o.model, o.color_code, o.lens_size].map(v => String(v ?? '').trim().toLowerCase()).join('|'), byId = new Map(), dups = [];
  rows.forEach((o, i) => { if (!o.model) return; const k = idk(o); if (byId.has(k)) dups.push([byId.get(k), i]); else byId.set(k, i); });
  // Kenny's rule (Dec 25): same model, color and size with different barcodes = separate SKUs; the second one's color code gets the
  // last 4 digits of its barcode (e.g. 807 → 807-7243). Same barcode too = a real duplicate: left alone for the admin to decide.
  dups.forEach(p => { const a = rows[p[0]], o = rows[p[1]]; if (o.upc && o.upc !== a.upc && o.upc.length >= 4) { p.push(o.color_code); o.color_code = (o.color_code ? o.color_code + '-' : '') + o.upc.slice(-4); } });
  return { rows, bad, cols: cols.filter(f => !['supplier', 'invoice_no', 'date'].includes(f)), skipped, meta, totals, split, dups, extra: [...new Set(rows.flatMap(o => Object.keys(o._x || {})))] };
}
const q1note = sh => sh.cols.includes('invoiced_qty') && sh.cols.includes('received_qty') && sh.rows.every(r => r.invoiced_qty === r.received_qty) ? 'The file has one quantity per item: it is both invoiced and received.' : '';
const aiCsvCell = v => { const s = v === null || v === undefined ? '' : String(v); return /[",\n\r]/.test(s) ? '"' + s.replace(/"/g, '""') + '"' : s; };
function aiLines(rows) {
  const cents = v => v === null || v === undefined || Number.isNaN(Number(v)) ? null : Math.round(Number(v) * 100);
  return rows.map(r => ({ brand: r.brand, upc: r.upc, model: r.model, color_code: r.color_code, color_name: r.color_name, lens_size: r.lens_size,
    invoiced_qty: invFor(r), received_qty: r.received_qty, unit_cost_cents: cents(r.unit_cost), retail_cents: cents(r.retail),
    bin_code: r.bin ? String(r.bin).toUpperCase() : null, specs: r.specs, not_on_invoice: !!r.not_on_invoice,
    category: r.category, subcategory: r.subcategory, weight_oz: r.weight_oz, image_url: r.image_url }));
}
// Kenny's fixed receiving rules (Dec 25), sent with the first message of every receiving chat
const AI_FIXED_RULES = '[App] Fixed rules from the admin: (1) What the admin attaches is what goes into the system. When a document gives only ONE quantity per item, it is both invoiced_qty and received_qty (set both). (2) Supplier and invoice # are optional; leave them blank if unknown, never ask twice; they can be edited on the lot later.';
const aiRulesText = rules => 'My standing receiving rules. Follow them in this whole chat unless I say otherwise here. ' +
  'If a rule clashes with your own receiving rules or with the documents, ask me instead of guessing.\n' +
  rules.map((r, i) => `${i + 1}. ${r}`).join('\n') + '\n\n';
const AI_SHOW = 300;   // rows drawn in the chat table (all rows still go to the draft)
function aiReceive(typed, preset) {   // preset {files, text}: opened by the AI operator with its attached files
  const st = { turns: [], rows: [], next: 1, qs: [], cost: 0, names: [], busy: false, rules: [], sheet: { rows: 0, units: 0 }, probs: [] };
  const m = modal(`<h2>Receive with AI</h2>
    <p class="muted small">Attach your receiver's count sheet and/or the invoice, then talk to it like a person: "row 3 is 42 dollars", "the Gucci is a 55 not a 52". When the rows look right, click Create draft lot. Nothing changes stock until you confirm the count on the lot.</p>
    <div class="grid">
      <label class="f">Supplier${comboInput('as', 'supplier', typed.supplier || '')}</label>
      <label class="f">Invoice #<input id="ai_i" class="inp" value="${esc(typed.invoice_no || '')}"></label>
      <label class="f">Date received<input id="ai_d" class="inp" type="date" value="${esc(typed.date || '')}"></label></div>
    <p class="muted small" id="airules"></p>
    <div id="aichat" style="border:1px solid var(--line);border-radius:10px;padding:10px;margin:12px 0;max-height:38vh;min-height:80px;overflow-y:auto"><div class="muted small">No messages yet.</div></div>
    <label class="f">Attach files (PDF, photos, Excel or CSV)<input id="aif" type="file" multiple accept=".pdf,.csv,.txt,.xlsx,image/*"></label>
    <div class="row" style="align-items:flex-end;gap:8px"><textarea id="aim" class="inp" rows="2" style="flex:1" placeholder="Type a message, e.g. Here's today's count from the receiver"></textarea>
      <button class="btn primary" id="aisend">Send</button></div>
    <div class="err" id="aie"></div>
    <div id="aiq"></div>
    <p class="small" id="aisum"></p>
    <div style="overflow-x:auto;max-height:40vh"><table id="aitbl"></table></div>
    <p class="muted small" id="aicost"></p>
    <div class="actions"><button class="btn primary" id="aigo" disabled>Create draft lot</button></div>`);
  m.querySelector('.modal').style.maxWidth = '1200px';
  // a click outside doesn't close it (that would lose the chat); Close asks first once there's a conversation
  m.onclick = e => { if (e.target.dataset && e.target.dataset.close !== undefined && (!st.turns.length || confirm('Close this receiving chat? The conversation and rows will be lost (nothing was saved).'))) m.remove(); };
  const q = s => m.querySelector(s);
  const bubble = (who, html) => { const log = q('#aichat'); if (!log.dataset.used) log.innerHTML = ''; log.dataset.used = 1;
    log.insertAdjacentHTML('beforeend', `<div data-who="${who}" style="margin:6px 0;${who === 'you' ? 'text-align:right' : ''}"><div style="display:inline-block;max-width:85%;text-align:left;padding:8px 12px;border-radius:10px;white-space:pre-wrap;background:${who === 'you' ? 'var(--warn-bg)' : who === 'app' ? 'transparent' : 'var(--head)'}${who === 'app' ? ';color:var(--muted);font-size:12px;padding:2px 12px' : ''}">${html}</div></div>`);
    log.scrollTop = log.scrollHeight; };
  const v = x => x === null || x === undefined || x === '' ? '<span class="muted">—</span>' : esc(String(x));
  const usd = x => x === null || x === undefined ? '<span class="muted">—</span>' : '$' + Number(x).toFixed(2);
  const units = () => st.rows.reduce((a, r) => a + (Number(r.received_qty) || 0), 0);
  const status = () => {
    const ns = st.rows.map(r => r.n), noCost = st.rows.filter(r => r.unit_cost == null).length;
    return `[App] The lot now has ${st.rows.length} rows${ns.length ? ` (#${Math.min(...ns)}–#${Math.max(...ns)}${ns.length < Math.max(...ns) - Math.min(...ns) + 1 ? ', some numbers removed' : ''})` : ''}, ${units()} units received, ${noCost} without a unit cost. New rows you add get #${st.next} onward.`;
  };
  const draw = () => {
    const rows = st.rows, sum = k => rows.reduce((a, r) => a + (Number(r[k]) || 0), 0);
    const flagged = r => r.note || r.not_on_invoice;
    q('#aiq').innerHTML = st.qs.length ? `<div class="note warn"><b>${st.qs.length} thing${st.qs.length === 1 ? '' : 's'} to check</b><ul style="margin:6px 0 0 18px;padding:0">${st.qs.map(x => `<li>${esc(x)}</li>`).join('')}</ul></div>` : '';
    q('#aisum').innerHTML = rows.length || st.sheet.rows ? `<b>${rows.length} rows, ${sum('received_qty')} units received</b>${st.sheet.rows ? ` · count sheet${st.names.length > 1 ? 's' : ''}: ${st.sheet.rows} rows, ${st.sheet.units} units${rows.length !== st.sheet.rows || sum('received_qty') !== st.sheet.units ? ' <b style="color:var(--warn)">(different: check what changed)</b>' : ''}` : ''}` : '';
    const shown = rows.slice(0, AI_SHOW);
    q('#aitbl').innerHTML = rows.length ? `<tr><th>#</th><th>Brand</th><th>Model #</th><th>Color</th><th>Size</th><th>UPC</th><th>Received</th><th>Unit cost</th><th>Retail</th><th>Bin</th><th>Category</th><th>Flag</th></tr>
      ${shown.map(r => `<tr data-air="${r.n}"${flagged(r) ? ' style="background:var(--warn-bg)"' : ''}><td>${r.n}</td><td>${v(r.brand)}</td><td>${v(r.model)}</td>
        <td>${v([r.color_code, r.color_name].filter(Boolean).join(' '))}</td><td>${v(r.lens_size)}</td><td class="mono">${v(r.upc)}</td><td>${v(r.received_qty)}</td>
        <td class="mono">${r.not_on_invoice && r.unit_cost == null ? 'pending' : usd(r.unit_cost)}</td><td class="mono">${usd(r.retail)}</td><td>${v(r.bin)}</td>
        <td class="small">${v([r.category, r.subcategory].filter(Boolean).join(' / '))}${r.weight_oz != null ? ' · ' + esc(String(r.weight_oz)) + ' oz' : ''}</td>
        <td class="small">${r.not_on_invoice ? '<b>Not on invoice</b> ' : ''}${esc(r.note || '')}</td></tr>`).join('')}
      ${rows.length > AI_SHOW ? `<tr><td></td><td colspan="11" class="muted">+ ${rows.length - AI_SHOW} more rows not shown here. All of them go to the draft lot.</td></tr>` : ''}
      <tr><td></td><td colspan="5"><b>${rows.length} rows</b></td><td><b>${sum('received_qty')}</b></td><td colspan="5"></td></tr>` : '';
    q('#aicost').textContent = st.turns.length ? `AI cost for this chat so far: about $${st.cost.toFixed(2)}. Blank cells get your Lot defaults (Settings → Inventory) when the draft is made.` : '';
    q('#aigo').disabled = !rows.length || st.busy;
  };
  // apply the AI's changes: set first, then add, then remove. Anything that doesn't fit is reported, never guessed.
  const apply = d => {
    const probs = [], byN = new Map(st.rows.map(r => [r.n, r]));
    for (const ch of Array.isArray(d.set) ? d.set : []) {
      const rows = Array.isArray(ch.rows) ? ch.rows : [];
      if (!AI_FIELDS.includes(ch.field)) { probs.push(`unknown field "${ch.field}"`); continue; }
      const val = aiVal(ch.field, ch.value);
      if (val === undefined) { probs.push(`${ch.field} "${ch.value}" isn't a valid ${ch.field.endsWith('qty') ? 'whole number' : 'number'} (rows ${rows.slice(0, 10).join(', ')})`); continue; }
      if (rows.includes(0)) { st.rows.forEach(r => { r[ch.field] = val; }); continue; }   // rows [0] = every row
      for (const n of rows) { const r = byN.get(n); if (r) r[ch.field] = val; else probs.push(`row #${n} doesn't exist`); }
    }
    for (const a of Array.isArray(d.add) ? d.add : []) {
      const r = aiBlank();
      for (const f of AI_FIELDS) { const val = aiVal(f, a[f]); if (val === undefined) probs.push(`new row: ${f} "${a[f]}" isn't valid, left blank`); else r[f] = val; }
      r.n = st.next++; st.rows.push(r);
    }
    const rm = new Set(Array.isArray(d.remove) ? d.remove : []);
    if (rm.size) { for (const n of rm) if (!byN.has(n)) probs.push(`row #${n} to remove doesn't exist`); st.rows = st.rows.filter(r => !rm.has(r.n)); }
    return probs;
  };
  const rulesP = rpc('tfd_settings').then(r => { if (st.turns.length) return; st.rules = (r.settings.ai_receiving?.rules || []).filter(Boolean);
    q('#airules').textContent = st.rules.length ? `Following your ${st.rules.length} AI receiving rule${st.rules.length === 1 ? '' : 's'} (Settings → Inventory).` : ''; }).catch(() => {});
  const send = async (auto = 0, given = null) => {
    if (st.busy) return;
    const typedText = auto ? '' : q('#aim').value.trim(), picked = auto ? [] : given || [...q('#aif').files];
    q('#aie').textContent = '';
    if (!auto && !typedText && !picked.length) { q('#aie').textContent = "Attach the receiver's count or the invoice, or type a message."; return; }
    st.busy = true; q('#aisend').disabled = true; q('#aisend').textContent = auto ? `Working… part ${auto + 1}` : 'Thinking…'; draw();
    const before = { rows: st.rows.map(r => ({ ...r })), next: st.next, sheet: { ...st.sheet } };
    let turn, appNotes = [], bubbles = 0;
    try {
      if (!st.turns.length) await rulesP;
      const files = [];
      for (const f of picked) {
        const x = await aiFile(f), sh = x.text !== undefined ? aiSheet(x.text) : null;
        if (sh && sh.rows.length) {
          const first = st.next;
          sh.rows.forEach(r => { r.n = st.next++; st.rows.push(r); });
          const u = sh.rows.reduce((a, r) => a + (r.received_qty || 0), 0);
          st.sheet.rows += sh.rows.length; st.sheet.units += u;
          if (sh.meta.supplier && !q('#as').value.trim()) q('#as').value = sh.meta.supplier;
          if (sh.meta.invoice_no && !q('#ai_i').value.trim()) q('#ai_i').value = sh.meta.invoice_no;
          // the AI gets the app's numbered copy (the rows exactly as loaded) plus the file's other columns as-is, not the original file
          const ex = sh.extra || [];
          x.text = ['#', ...sh.cols, ...ex.map(h => 'file: ' + h)].map(aiCsvCell).join(',') + '\n' + sh.rows.map(r => [r.n, ...sh.cols.map(f => r[f]), ...ex.map(h => (r._x || {})[h])].map(aiCsvCell).join(',')).join('\n');
          x.name = f.name + ' (rows as the app loaded them)';
          const usd = c => '$' + c.toLocaleString('en-US', { minimumFractionDigits: 2, maximumFractionDigits: 2 });
          const value = sh.rows.reduce((a, r) => a + (r.received_qty || 0) * (r.unit_cost || 0), 0);
          const tot = (sh.totals || []).map(t => `line ${t.line} (${t.raw})`).join('; ');
          const totQty = (sh.totals || []).map(t => t.qty).find(v => v != null);
          const sp = sh.split || { done: 0, left: [] }, fixed = (sh.dups || []).filter(p => p.length > 2).map(([a, b]) => `#${first + b} (twin of #${first + a}, now ${sh.rows[b].color_code})`), same = (sh.dups || []).filter(p => p.length === 2).map(([a, b]) => `#${first + a} and #${first + b}`), dups = [...fixed, ...same];
          appNotes.push(`[App] I loaded ${f.name} myself, exactly as it is: it is now rows #${first}–#${st.next - 1} (${sh.rows.length} rows, ${u} units, ${usd(value)} at unit cost), shown in the attached copy with their # numbers. Don't add these rows again; change them only as the admin asks, with set by row #.` +
            (q1note(sh) ? ' ' + q1note(sh) : '') +
            (ex.length ? ` Columns marked "file:" are the file's other columns, as they are on the file (not loaded into lot fields).` : '') +
            (tot ? ` I left out the totals line at the bottom: ${tot}.${totQty != null ? (totQty === u ? ' Its unit total matches the rows.' : ` Its unit total ${totQty} does NOT match the rows (${u}): tell the admin.`) : ''}` : '') +
            (sp.done ? ` I split the description into model, color code and lens size on ${sp.done} rows that fit "[brand code] [type] model color lens bridge temple" exactly (lens 00 left blank). ${sp.left.length ? `${sp.left.length} rows didn't fit; their model still holds the whole description: split them only where it's clear, else ask.` : 'Every row fit.'}` : '') +
            (fixed.length ? ` Same brand, model, color and size but different barcodes (kept as separate SKUs, the admin's rule): I added the last 4 barcode digits to the second one's color code on ${fixed.join(', ')}. Tell the admin.` : '') +
            (same.length ? ` These rows look like the very same product twice (same barcode too): ${same.join(', ')}. Ask the admin what to do; never merge or change them on your own.` : '') +
            (sh.bad.length ? ` Values I couldn't read (left blank, flagged on the row): ${sh.bad.slice(0, 30).join(' | ')}${sh.bad.length > 30 ? ` and ${sh.bad.length - 30} more` : ''}.` : ''));
          bubble('app', esc(`Loaded ${f.name}: ${sh.rows.length} rows, ${u} units, ${usd(value)}${tot ? `. Totals line left out${totQty != null ? (totQty === u ? ' (units match)' : ` (says ${totQty} units: different!)`) : ''}` : ''}${sp.done ? `. Description split on ${sp.done} rows${sp.left.length ? `, ${sp.left.length} left for the AI` : ''}` : ''}${fixed.length ? `. ${fixed.length} same-product pair(s) with different barcodes kept apart (color code + last 4 barcode digits)` : ''}${same.length ? `. ${same.length} exact duplicate(s) to check` : ''}${sh.bad.length ? `. ${sh.bad.length} value(s) to check` : ''}.`)); bubbles++;
        }
        files.push(x);
      }
      if (st.probs.length) appNotes.push(`[App] I couldn't apply part of your last answer: ${st.probs.slice(0, 20).join(' | ')}${st.probs.length > 20 ? ` and ${st.probs.length - 20} more` : ''}.`);
      if (auto) appNotes.push('[App] Continue with the next part of the changes.');
      if (!st.turns.length) appNotes.push(AI_FIXED_RULES);
      appNotes.push(status());
      const body = (!st.turns.length && st.rules.length ? aiRulesText(st.rules) : '') + typedText;
      turn = { role: 'user', text: (body ? body + '\n\n' : '') + appNotes.join('\n'), files };
      if (!auto) { bubble('you', esc(typedText) + (picked.length ? `<div class="muted small">📎 ${esc(picked.map(f => f.name).join(', '))}</div>` : '')); bubbles++; }
      st.turns.push(turn);
      const d = await aiCall('ai-lot-reader', { turns: st.turns });
      st.turns.push({ role: 'assistant', content: d.assistant_content });
      if (Array.isArray(d.rows) && !Array.isArray(d.set)) { st.rows = d.rows.map(r => { const o = aiBlank(); AI_FIELDS.forEach(f => { const x = aiVal(f, r[f]); if (x !== undefined) o[f] = x; }); o.n = st.next++; return o; }); st.probs = []; }   // older server function (whole list)
      else st.probs = apply(d);
      st.qs = Array.isArray(d.questions) ? d.questions : [];
      st.cost += d.usage ? Number(d.usage.cost_usd) || 0 : 0; st.names.push(...picked.map(f => f.name));
      if (!q('#as').value.trim() && String(d.supplier || '').trim()) q('#as').value = String(d.supplier).trim();
      if (!q('#ai_i').value.trim() && String(d.invoice_no || '').trim()) q('#ai_i').value = String(d.invoice_no).trim();
      bubble('ai', esc(d.reply || 'Done.'));
      if (st.probs.length) q('#aie').textContent = `Some changes couldn't be applied (the AI is told next time): ${st.probs.slice(0, 5).join('; ')}${st.probs.length > 5 ? '…' : ''}`;
      if (!auto) { q('#aim').value = ''; q('#aif').value = ''; }
      st.busy = false;
      if (d.more === true) { if (auto + 1 < AI_AUTO_MAX) return send(auto + 1); q('#aie').textContent = 'The AI still has more to do. Type "continue" to keep going.'; }
    } catch (e) {
      // nothing from this message is kept: rows and turns go back to how they were
      if (turn && st.turns[st.turns.length - 1] === turn) st.turns.pop();
      st.rows = before.rows; st.next = before.next; st.sheet = before.sheet;
      for (let i = 0; i < bubbles; i++) { const last = q('#aichat').lastElementChild; if (last && last.dataset.who !== 'ai') last.remove(); }
      q('#aie').textContent = e.message + (auto ? ' (stopped while working through the changes: type "continue" to pick up from here)' : '');
    } finally { st.busy = false; q('#aisend').disabled = false; q('#aisend').textContent = 'Send'; draw(); }
  };
  q('#aisend').onclick = () => send(0);
  if (preset && ((preset.files && preset.files.length) || preset.text)) { q('#aim').value = preset.text || ''; send(0, preset.files || []); }
  q('#aim').onkeydown = e => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); send(0); } };
  q('#aigo').onclick = async () => {
    try {
      const lines = aiLines(st.rows), want = { rows: lines.length, units: lines.reduce((a, l) => a + (l.received_qty || 0), 0) };
      const id = await rpc('tfd_receipt_create', { p_supplier: q('#as').value.trim(), p_invoice_no: q('#ai_i').value.trim(), p_date: q('#ai_d').value || null,
        p_lines: lines, p_source_file: ('AI receiving chat: ' + (st.names.join(', ') || 'typed in')).slice(0, 200) });
      // check nothing was dropped on the way: rows and units on the draft vs the chat
      const got = await rpc('tfd_receipt', { p_id: id }).then(x => ({ rows: x.lines.length, units: x.lines.reduce((a, l) => a + (l.received_qty || 0), 0) })).catch(() => null);
      const open = st.qs.length;
      m.remove(); location.hash = '#inventory/lots/' + id;
      document.dispatchEvent(new CustomEvent('tfd:lot-draft', { detail: { id, rows: got ? got.rows : want.rows, units: got ? got.units : want.units } }));
      if (got && (got.rows !== want.rows || got.units !== want.units)) setTimeout(() => toast(`Check this lot: the chat had ${want.rows} rows / ${want.units} units but the draft has ${got.rows} rows / ${got.units} units.`, true), 400);
      else if (open) setTimeout(() => toast(`Draft lot made: ${want.rows} rows, ${want.units} units. ${open} thing${open === 1 ? ' was' : 's were'} still open in the chat: check ${open === 1 ? 'it' : 'them'} on the lot.`), 400);
      else setTimeout(() => toast(`Draft lot made: ${want.rows} rows, ${want.units} units (checked).`), 400);
    } catch (e) { q('#aie').textContent = e.message; }
  };
  draw();
}

// [key, header, type, required-key, width]
const LOT_COLS = [
  ['brand', 'Brand', 'combo', 'brand', 130], ['upc', 'UPC', 'text', 'upc', 140], ['model', 'Model #', 'combo', 'model', 120], ['received_qty', 'Received', 'int', 'received_qty', 80],
  ['bin_code', 'Bin', 'combo', 'bin', 120], ['unit_cost_cents', 'Unit cost $', 'money', 'cost', 95], ['color_code', 'Color code', 'combo', 'color_code', 100],
  ['color_name', 'Color name', 'combo', 'color_name', 130], ['lens_size', 'Lens size', 'combo', 'lens_size', 80], ['not_on_invoice', 'Not on invoice', 'bool', 'not_on_invoice', 70],
  ['retail_cents', 'Retail $', 'money', 'retail', 95], ['weight_oz', 'Weight oz', 'num', 'weight', 85], ['category', 'Category', 'combo', 'category', 160],
  ['subcategory', 'Subcategory', 'combo', 'subcategory', 130], ['specs', 'Specs', 'combo', 'specs', 150], ['image_url', 'Listing image URL', 'text', 'image_url', 190],
  ['name', 'Product name (auto)', 'auto', 'name', 260]];
const comboKey = k => k === 'bin_code' ? 'bin' : k;
const cellShow = (c, v) => c[2] === 'money' ? dl(v) : (v ?? '');
function cellRead(c, raw) {
  if (c[2] === 'bool') return !!raw;
  if (c[2] === 'money') return dollarsIn(raw);
  if (c[2] === 'int') return intIn(raw, c[1]);
  if (c[2] === 'num') return numIn(raw, c[1]);
  const s = String(raw).trim(); return s === '' ? null : (c[0] === 'bin_code' ? s.toUpperCase() : s);
}
function lineFields(l) {
  const o = {}; LOT_COLS.forEach(([k]) => o[k] = l[k]); o.invoiced_qty = invFor(o);
  return { ...o, lists: l.lists || [], map_sku: l.map_sku, confirmed_new: l.confirmed_new, update_catalog: l.update_catalog };
}
const candText = c => `${esc(c.sku)} · ${esc(prodSub(c) || c.name || '')}${c.upc ? ' · UPC ' + esc(c.upc) : ''} · ${c.on_hand} on hand`;

function lotDeleteModal(lots, done) {
  const conf = lots.filter(l => l.status === 'confirmed');
  const m = modal(`<h2>Delete ${lots.length === 1 ? 'this lot' : lots.length + ' lots'}?</h2><p>${lots.map(l => esc(l.name)).join(', ')}</p>
    ${conf.length ? `<div class="note warn"><b>${conf.length}</b> of these ${conf.length === 1 ? 'is' : 'are'} confirmed: ${conf.reduce((a, l) => a + (l.units || 0), 0)} unit(s) come back out of stock first. Blocked if any of those units were sold or a show is holding them.</div>` : ''}
    <p class="muted small">Everything the lot brought in goes with it: products, UPCs, costs and platform moves. A product stays only if another confirmed lot or a sale also uses it. Deleted SKU numbers aren't reused. Deleted by mistake? Inventory → Versions can bring it back.</p>
    <label class="f">Reason<input id="lr" class="inp" placeholder="e.g. duplicate upload"></label><div class="err" id="le"></div>
    <div class="actions"><button class="btn danger" id="ly">Delete</button></div>`);
  m.querySelector('#ly').onclick = async () => { try { const x = await rpc('tfd_lot_delete', { p_ids: lots.map(l => l.id), p_reason: m.querySelector('#lr').value }); m.remove(); toast(`Deleted ${x.deleted} lot(s)${x.products_removed ? ` and ${x.products_removed} product(s)` : ''}`); done(); } catch (e) { m.querySelector('#le').textContent = e.message; } };
}

// enter the cost of a "not on invoice" row after the lot is confirmed (unblocks the SKU for shows)
function lotCostModal(l, done) {
  const fix = !l.cost_pending;   // correcting a cost that was already entered
  const m = modal(`<h2>${fix ? 'Change cost' : 'Enter cost'}: row ${l.line_no}, SKU ${esc(l.result_sku)}</h2>
    <p>${esc(l.name || [l.brand, l.model].filter(Boolean).join(' '))} · ${l.received_qty} unit(s), not on the invoice.${fix ? ` Now ${money(l.unit_cost_cents)} each.` : ''}</p>
    <div class="grid"><label class="f">Unit cost $<input id="kc" class="inp" inputmode="decimal" placeholder="e.g. 42.00 (0 if not billed)"></label>
      <label class="f">${fix ? 'Reason (required)' : 'Note'}<input id="kr" class="inp" placeholder="${fix ? 'e.g. typo, invoice says 35.00' : 'e.g. billed on credit memo 1182'}"></label></div>
    <p class="muted small">${fix ? 'Only possible while none of these units has been sold or removed.' : 'Sets the cost for these units (FIFO) and lets the SKU be used in shows again.'}</p>
    <div class="err" id="ke"></div><div class="actions"><button class="btn primary" id="ky">Save cost</button></div>`);
  m.querySelector('#ky').onclick = async () => {
    try { const raw = m.querySelector('#kc').value.trim(); const c = raw === '' ? null : dollarsIn(raw); if (c == null) throw new Error('Enter a dollar amount (0 if not billed)');
      await rpc('tfd_lot_cost_set', { p_line_id: l.id, p_cost_cents: c, p_reason: m.querySelector('#kr').value }); m.remove(); toast('Cost saved'); done(); }
    catch (e) { m.querySelector('#ke').textContent = e.message; }
  };
}

async function lotView(el, id) {
  const [r, fv] = await Promise.all([rpc('tfd_receipt', { p_id: id }), rpc('tfd_field_values')]);
  INV.fv = fv;
  const draft = r.status === 'draft';
  const req = new Set(r.required || []); req.add('cost');
  el.innerHTML = `<div class="panel"><div class="head"><div style="flex:1;min-width:0"><a href="#inventory/lots" id="back" class="small">← All lots</a>
      <h2 style="margin-top:6px" id="lname">${esc(r.name)} ${draft ? '<span class="tag">Draft</span>' : r.status === 'undone' ? '<span class="tag off">Undone</span>' : '<span class="tag">Confirmed</span>'}</h2></div>
      <div class="row">${r.status === 'confirmed' ? '<button class="btn primary" id="lrep">Lot report</button>' : ''}${draft ? '<button class="btn danger" id="discard">Delete lot</button>' : '<button class="btn" id="labels">Print SKU labels</button>'}${r.status === 'confirmed' && S.state.me.role === 'admin' ? '<button class="btn" id="unc">Unconfirm (back to draft)</button><button class="btn danger" id="dell">Delete lot</button>' : ''}</div></div>
    <div class="grid">
      <label class="f">Lot name<input id="hn" class="inp" value="${esc(r.name)}"></label>
      <label class="f"><span>Supplier ${req.has('supplier') ? '<span class="req">*</span>' : ''}</span>${comboInput('hs', 'supplier', r.supplier)}</label>
      <label class="f"><span>Invoice # ${req.has('invoice_no') ? '<span class="req">*</span>' : ''}</span><input id="hi" class="inp" value="${esc(r.invoice_no || '')}"></label>
      <label class="f"><span>Date received ${req.has('received_date') ? '<span class="req">*</span>' : ''}</span><input id="hd" class="inp" type="date" value="${esc(r.received_date)}" ${draft ? '' : 'disabled'}></label></div>
    <p class="muted small">${r.source_file ? `Imported from ${esc(r.source_file)} · ` : ''}Started by ${esc(r.created_by)}${r.confirmed_at ? ` · confirmed by ${esc(r.confirmed_by)} ${when(r.confirmed_at)}` : ''}</p></div>
    <div class="panel"><div class="head"><div><h2 style="margin:0">SKUs <span class="muted small">(${r.lines.length} row${r.lines.length === 1 ? '' : 's'})</span></h2>
        <div class="muted small">${draft ? 'Type straight into the grid. Scroll right for every field. <span class="req">*</span> = required. Red = needs fixing.' : 'Everything entered for this lot, as confirmed.'}</div></div>
      ${draft ? '<div class="row"><button class="btn hidden" id="matchall"></button><button class="btn" id="coled">Edit a column</button><button class="btn" id="addl">Add row</button></div>' : ''}</div>
      <div class="lotwrap"><table class="lot" id="lgrid"></table></div>
      ${draft ? '<div id="issues"></div>' : ''}</div>`;
  const reload = () => lotView(el, id);
  let nameEdited = false;
  $('#hn').oninput = () => { nameEdited = true; };

  if (!draft) {
    // after confirming: name, supplier and invoice # can still be corrected (0038); the date and the counted rows can't
    const saveConfirmed = async () => { try { const x = await rpc('tfd_lot_header', { p_id: id, p_supplier: $('#hs').value, p_invoice_no: $('#hi').value, p_date: r.received_date, p_name: nameEdited ? $('#hn').value : null });
      $('#hn').value = x.name; $('#lname').firstChild.textContent = x.name + ' '; nameEdited = false; toast('Saved'); } catch (e) { toast(e.message, true); } };
    ['#hn', '#hs', '#hi'].forEach(s => $(s).addEventListener('change', saveConfirmed));
    if ($('#lrep')) $('#lrep').onclick = () => lotReport(id);
    $('#labels').onclick = () => printLabels(r.lines.filter(l => l.result_sku).map(l => ({ sku: l.result_sku, name: l.name || `${l.brand || ''} ${l.model || ''}`, qty: l.received_qty })));
    $('#lgrid').innerHTML = `<tr><th class="stk0">#</th><th class="stk1">SKU</th>${LOT_COLS.map(c => `<th>${c[1]}</th>`).join('')}<th>Lot image</th></tr>
      ${r.lines.map(l => `<tr><td class="stk0">${l.line_no}</td><td class="stk1">${l.result_sku ? `<a href="#" data-sku="${l.result_sku}" class="mono"><b>${l.result_sku}</b></a>` : '<span class="muted small">no SKU (0 received)</span>'}
        ${l.not_on_invoice ? '<div class="small" style="color:var(--warn)">Not on invoice</div>' : l.received_qty !== null && l.invoiced_qty !== null && l.received_qty !== l.invoiced_qty ? `<div class="small" style="color:var(--bad)">${l.received_qty < l.invoiced_qty ? 'Short' : 'Over'} by ${Math.abs(l.received_qty - l.invoiced_qty)}</div>` : ''}
        ${l.cost_pending && l.result_sku ? `<div class="small" style="color:var(--bad)">Cost pending · not in shows</div>${S.state.me.role === 'admin' ? `<button class="btn sm primary" data-cost="${l.id}">Enter cost</button>` : ''}` : ''}${!l.cost_pending && l.not_on_invoice && l.result_sku && r.status === 'confirmed' && S.state.me.role === 'admin' ? `<button class="btn sm" data-cost="${l.id}">Change cost</button>` : ''}</td>
        ${LOT_COLS.map(c => `<td class="ro">${esc(c[2] === 'bool' ? (l[c[0]] ? 'Yes' : '') : c[2] === 'money' ? (l[c[0]] === null ? (c[0] === 'unit_cost_cents' && l.cost_pending ? 'pending' : '') : money(l[c[0]])) : (l[c[0]] ?? ''))}</td>`).join('')}<td data-phl="${l.id}"></td></tr>`).join('')}`;
    fillPhotoCells($('#lgrid'), r, reload);
    el.querySelectorAll('[data-sku]').forEach(a => a.onclick = e => { e.preventDefault(); skuDrawer(a.dataset.sku, reload); });
    el.querySelectorAll('[data-cost]').forEach(b => b.onclick = () => lotCostModal(r.lines.find(l => l.id === Number(b.dataset.cost)), reload));
    const units = r.lines.reduce((a, l) => a + (l.result_sku ? (l.received_qty ?? l.invoiced_qty ?? 0) : 0), 0);
    if ($('#unc')) $('#unc').onclick = () => {
      const m = modal(`<h2>Unconfirm this lot?</h2><p><b>${units}</b> unit(s) from "${esc(r.name)}" come back out of stock and the lot goes back to a draft you can edit and confirm again.</p>
        <ul class="small"><li>Only works if none of its units have left stock (sold, adjusted out) and no show is holding them.</li>
        <li>New SKUs it created stay at 0, so confirming again gives the same SKU numbers.</li>
        <li>Catalog changes and bin moves the confirm made are not undone (edit those in Stock).</li></ul>
        <label class="f">Reason<input id="ur" class="inp" placeholder="e.g. wrong quantity on row 3"></label><div class="err" id="ue"></div>
        <div class="actions"><button class="btn primary" id="uy">Unconfirm</button></div>`);
      m.querySelector('#uy').onclick = async () => { try { await rpc('tfd_lot_unconfirm', { p_id: id, p_reason: m.querySelector('#ur').value }); m.remove(); toast('Back to draft'); reload(); } catch (e) { m.querySelector('#ue').textContent = e.message; } };
    };
    if ($('#dell')) $('#dell').onclick = () => lotDeleteModal([r], () => { location.hash = '#inventory/lots'; });
    return;
  }

  // ---- draft: editable grid
  const lines = r.lines;
  const saveHeader = async () => {
    try { const x = await rpc('tfd_lot_header', { p_id: id, p_supplier: $('#hs').value, p_invoice_no: $('#hi').value, p_date: $('#hd').value, p_name: nameEdited ? $('#hn').value : null });
      $('#hn').value = x.name; $('#lname').firstChild.textContent = x.name + ' '; nameEdited = false; refresh(); } catch (e) { toast(e.message, true); }
  };
  ['#hn', '#hs', '#hi', '#hd'].forEach(s => $(s).addEventListener('change', saveHeader));

  $('#lgrid').innerHTML = `<tr><th class="stk0">#</th><th class="stk1">Match</th>${LOT_COLS.map(c => `<th>${c[1]}${req.has(c[3]) ? ' <span class="req">*</span>' : ''}</th>`).join('')}<th>Lot image${req.has('lot_photo') ? ' <span class="req">*</span>' : ''}</th><th></th></tr>
    ${lines.map(l => `<tr data-lid="${l.id}"><td class="stk0">${l.line_no}</td><td class="stk1 mcell"></td>
      ${LOT_COLS.map(c => c[2] === 'bool' ? `<td style="text-align:center"><input type="checkbox" class="cell" data-f="${c[0]}" ${l[c[0]] ? 'checked' : ''} title="Tick for an item that came in but isn't on the invoice (wrong item / extra). Its cost can stay blank: cost pending, blocked from shows until entered."></td>` : `<td><input class="cell" style="width:${c[4]}px" data-f="${c[0]}" ${c[2] === 'auto' ? 'readonly tabindex="-1" title="Made from brand, model, color and size. Change those to change the name."' : ''} ${c[2] === 'combo' ? `data-combo="${comboKey(c[0])}" autocomplete="off"` : ''}
        ${['int', 'num', 'money'].includes(c[2]) ? 'inputmode="decimal"' : ''} value="${esc(cellShow(c, l[c[0]]))}"></td>`).join('')}
      <td data-phl="${l.id}"></td><td><button class="btn sm danger" data-delrow="${l.id}" title="Delete row">×</button></td></tr>`).join('')}`;
  fillPhotoCells($('#lgrid'), r, reload);

  let chain = Promise.resolve();
  const refresh = async () => {
    const x = await rpc('tfd_receipt', { p_id: id });
    if (x.lines.length !== lines.length) return reload();
    x.lines.forEach(nl => { const i = lines.findIndex(l => l.id === nl.id); if (i >= 0) lines[i] = nl; });
    r.issues = x.issues; r.warnings = x.warnings || []; decorate();
  };
  const save = (line, patch) => {
    Object.assign(line, patch);
    chain = chain.then(() => rpc('tfd_receipt_line_save', { p_receipt_id: id, p_line_id: line.id, p_fields: lineFields(line) })).then(refresh).catch(e => toast(e.message, true));
    return chain;
  };
  const decorate = () => {
    lines.forEach(l => {
      const tr = el.querySelector(`tr[data-lid="${l.id}"]`); if (!tr) return;
      const c = l.check, p = c.product, bad = {}, rowMsgs = [];
      c.problems.forEach(pr => { if (pr.f && tr.querySelector(`[data-f="${pr.f}"]`)) (bad[pr.f] = bad[pr.f] || []).push(pr.m); else rowMsgs.push(pr.m); });
      const conf = Object.fromEntries((c.conflicts || []).map(x => [x.field, x]));
      tr.querySelectorAll('.cell').forEach(inp => {
        const f = inp.dataset.f, col = LOT_COLS.find(x => x[0] === f);
        if (col[2] === 'auto') { inp.value = l.name || ''; inp.placeholder = p && p.name ? p.name : 'fills in from brand, model, color, size'; return; }
        if (col[2] === 'bool') { inp.checked = !!l[f]; inp.classList.toggle('bad', !!bad[f]); return; }
        inp.classList.toggle('bad', !!bad[f]); inp.classList.toggle('warn', !bad[f] && !!conf[f]);
        inp.title = bad[f] ? bad[f].join('\n') : conf[f] ? `Catalog has: ${conf[f].catalog}` : '';
        const catVal = p && f !== 'bin_code' ? cellShow(col, p[f]) : '';
        inp.placeholder = c.status === 'existing' && catVal !== '' ? String(catVal) : (f === 'bin_code' && c.status === 'new' && !req.has('bin') ? 'NOT_ASSIGNED' : '');
        if (f === 'unit_cost_cents' && l.not_on_invoice) { inp.placeholder = 'pending'; if (!bad[f]) inp.title = 'Leave blank if you don\'t know the cost yet: the SKU is blocked from shows until you enter it'; }
        if (f === 'weight_oz' && !inp.placeholder && c.default_weight_oz != null) { inp.placeholder = `${Number(c.default_weight_oz)} (default)`; if (!inp.title) inp.title = 'Blank = the category default weight (Settings → Inventory)'; }
        if (f === 'bin_code') {
          const soldOut = c.status === 'existing' && p && p.on_hand === 0, lock = c.status === 'existing' && !soldOut;
          inp.disabled = lock;
          if (lock) { inp.value = ''; inp.placeholder = p?.bin || ''; inp.title = `SKU ${p?.sku} is in stock in bin ${p?.bin}. Move it from Bins if needed`; }
          else if (soldOut && !l.bin_code) { inp.placeholder = 'Pick bin'; inp.classList.add('bad'); inp.title = `SKU ${p.sku} is sold out (was in ${p.bin}). Pick the bin it goes in`; }
          else if (l.bin_code && !(INV.fv.bin || []).includes(l.bin_code)) { inp.classList.add('bad'); inp.title = `Bin "${l.bin_code}" doesn't exist. Pick a bin from the list`; } }
      });
      let h = '';
      if (c.status === 'existing') h = `<b class="mono">SKU ${p ? p.sku : l.map_sku}</b> <span class="tag">${l.map_sku ? 'Matched' : 'Same item'}</span>${l.map_sku ? ' <a href="#" data-act="unmatch" class="small">unmatch</a>' : ''}
        ${c.conflicts.length ? `<div class="small" style="color:var(--warn)">Differs from catalog: ${c.conflicts.map(x => esc(x.field.replace(/_cents|_oz/, '').replace(/_/g, ' '))).join(', ')}</div>
          <label class="small"><input type="checkbox" data-act="updcat" ${l.update_catalog ? 'checked' : ''}> Update the catalog with this row</label>` : ''}`;
      else if (c.status === 'new') h = `<span class="tag claude">NEW SKU</span>${l.confirmed_new ? ' <a href="#" data-act="unnew" class="small">undo</a>' : ''}`;
      else if (c.status === 'twin') h = `<span class="tag">Same SKU as row ${c.twin_line}</span>`;
      else h = c.candidates.map(x => `<div class="cand"><button class="btn sm primary" data-act="match" data-sku="${x.sku}">Match ${x.sku}</button> <span class="small"><b>${esc(x.reason)}</b>: ${candText(x)}</span></div>`).join('')
        + (c.status === 'suggest' ? '<button class="btn sm" data-act="new">It\'s a new SKU</button>' : '');
      if (l.not_on_invoice) h += `<div class="small" style="color:var(--warn)">Not on invoice${l.unit_cost_cents === null ? ' · cost pending (blocked from shows)' : ''}</div>`;
      if (rowMsgs.length) h += `<div class="small" style="color:var(--bad)">${rowMsgs.map(esc).join('<br>')}</div>`;
      tr.querySelector('.mcell').innerHTML = h;
    });
    const ups = lines.filter(l => l.check.status === 'suggest' && l.check.candidates[0]?.reason === 'Same UPC').length;
    const ma = $('#matchall'); ma.classList.toggle('hidden', !ups); ma.textContent = `Match all by UPC (${ups})`;
    const units = lines.reduce((a, l) => a + (l.received_qty ?? l.invoiced_qty ?? 0), 0), cost = lines.reduce((a, l) => a + (l.received_qty ?? l.invoiced_qty ?? 0) * (l.unit_cost_cents || 0), 0);
    const n = r.issues.length;
    $('#issues').innerHTML = `<div class="actions" style="justify-content:space-between;align-items:flex-start"><div><b>${units}</b> units · <b>${money(cost)}</b> at cost
        ${(r.warnings || []).map(w => `<div class="note warn" style="margin-top:10px" data-dupwarn>${esc(w)}</div>`).join('')}
        ${n ? `<div class="note bad" style="margin-top:10px"><b>Can't confirm yet. ${n} thing${n === 1 ? '' : 's'} to fix:</b><ul style="margin:6px 0 0 18px;padding:0">${r.issues.map(x => `<li>${esc(x)}</li>`).join('')}</ul></div>` : ''}</div>
      <button class="btn primary" id="confirm" ${n ? 'disabled' : ''}>${n ? `Confirm count (${n} left)` : 'Confirm count'}</button></div>`;
    $('#confirm').onclick = confirmLot;
  };
  const grid = $('#lgrid');
  grid.addEventListener('change', e => {
    const inp = e.target; if (!inp.classList.contains('cell')) return;
    const l = lines.find(x => x.id === Number(inp.closest('tr').dataset.lid)), col = LOT_COLS.find(c => c[0] === inp.dataset.f);
    let v; try { v = cellRead(col, col[2] === 'bool' ? inp.checked : inp.value); } catch (err) { inp.classList.add('bad'); inp.title = err.message; return toast(err.message, true); }
    if (v === (l[col[0]] ?? null) || (col[2] === 'num' && Number(v) === Number(l[col[0]]) && v !== null)) return;
    save(l, { [col[0]]: v });
  });
  grid.addEventListener('click', e => {
    const a = e.target.closest('[data-act]'), del = e.target.closest('[data-delrow]');
    if (del) { const l = lines.find(x => x.id === Number(del.dataset.delrow));
      if (!confirm(`Delete row ${l.line_no}?`)) return;
      return chain = chain.then(() => rpc('tfd_receipt_line_delete', { p_receipt_id: id, p_line_id: l.id })).then(reload).catch(err => toast(err.message, true)); }
    if (!a) return;
    if (a.tagName === 'A') e.preventDefault();
    const l = lines.find(x => x.id === Number(a.closest('tr').dataset.lid));
    ({ match: () => save(l, { map_sku: a.dataset.sku, confirmed_new: false }), new: () => save(l, { confirmed_new: true, map_sku: null }),
      unmatch: () => save(l, { map_sku: null }), unnew: () => save(l, { confirmed_new: false }), updcat: () => save(l, { update_catalog: a.checked }) })[a.dataset.act]();
  });
  $('#addl').onclick = () => { chain = chain.then(() => rpc('tfd_receipt_line_save', { p_receipt_id: id, p_line_id: null, p_fields: {} })).then(reload).catch(err => toast(err.message, true)); };
  $('#coled').onclick = () => {
    const m = modal(`<h2>Edit a whole column</h2><p class="muted small">Sets the same value on every row of this lot. Leave the value empty to clear the column.</p>
      <div class="grid"><label class="f">Column<select id="cf" class="inp">${LOT_COLS.filter(c => c[2] !== 'auto' && c[2] !== 'bool').map(c => `<option value="${c[0]}">${esc(c[1])}</option>`).join('')}</select></label>
        <label class="f">New value<input id="cv" class="inp"></label></div>
      <label class="row" style="gap:8px;margin-top:10px"><input type="checkbox" id="ce"> Only fill rows where this column is empty</label>
      <div class="err" id="cerr"></div><div class="actions"><button class="btn primary" id="cy">Apply to all rows</button></div>`);
    const upd = () => { const c = LOT_COLS.find(x => x[0] === m.querySelector('#cf').value); m.querySelector('#cv').placeholder = c[2] === 'money' ? 'e.g. 62.50' : c[0] === 'weight_oz' ? 'e.g. 16' : '';
      m.querySelector('#cy').textContent = m.querySelector('#ce').checked ? 'Fill empty rows' : `Apply to all ${lines.length} rows`; };
    m.querySelector('#cf').onchange = upd; m.querySelector('#ce').onchange = upd; upd();
    m.querySelector('#cy').onclick = async () => {
      try {
        const c = LOT_COLS.find(x => x[0] === m.querySelector('#cf').value); let v = m.querySelector('#cv').value.trim();
        if (c[2] === 'money' && v !== '') { const d = dollarsIn(v); if (d == null) throw new Error('Enter a dollar amount'); v = String(d); }
        await chain;
        const x = await rpc('tfd_receipt_column_set', { p_id: id, p_field: c[0], p_value: v, p_only_empty: m.querySelector('#ce').checked });
        if (c[0] === 'received_qty') await rpc('tfd_receipt_column_set', { p_id: id, p_field: 'invoiced_qty', p_value: v, p_only_empty: m.querySelector('#ce').checked });   // invoiced follows received
        m.remove(); toast(`${c[1]} set on ${x.rows} row(s)`); reload();
      } catch (e) { m.querySelector('#cerr').textContent = e.message; }
    };
  };
  $('#matchall').onclick = () => { chain = chain.then(() => rpc('tfd_lot_match_all', { p_id: id })).then(x => { toast(`Matched ${x.matched} row(s)`); return reload(); }).catch(err => toast(err.message, true)); };
  $('#discard').onclick = () => lotDeleteModal([{ ...r, units: lines.length }], () => { location.hash = '#inventory/lots'; });
  const confirmLot = async () => {
    await chain;
    const units = lines.reduce((a, l) => a + (l.received_qty ?? l.invoiced_qty ?? 0), 0), cost = lines.reduce((a, l) => a + (l.received_qty ?? l.invoiced_qty ?? 0) * (l.unit_cost_cents || 0), 0);
    const newN = lines.filter(l => l.check.status === 'new' && (l.received_qty ?? l.invoiced_qty ?? 0) > 0).length;
    const short = lines.filter(l => l.received_qty !== null && l.invoiced_qty !== null && l.received_qty !== l.invoiced_qty);
    const unbinned = lines.filter(l => l.check.status === 'new' && !l.bin_code).length;
    const pend = lines.filter(l => l.not_on_invoice && l.unit_cost_cents === null).reduce((a, l) => a + (l.received_qty ?? 0), 0);
    const st = (await rpc('tfd_settings')).settings, exDef = st.stock_extra?.extra_to || 'whatnot', sp = st.stock_split || { whatnot_pct: 50, tiktok_pct: 50 };
    const nRules = (await rpc('tfd_split_rules')).length;
    const m = modal(`<h2>Confirm count</h2><p>Adds <b>${units}</b> units (<b>${money(cost)}</b> at cost) to stock${newN ? ` and creates <b>${newN}</b> new SKU(s)` : ''}.</p>
      ${unbinned ? `<div class="note warn">${unbinned} new SKU(s) have no bin and will go to <b>NOT_ASSIGNED</b>.</div>` : ''}
      ${(r.warnings || []).map(w => `<div class="note warn">${esc(w)}</div>`).join('')}
      ${short.length ? `<div class="note warn">${short.length} row(s) differ from the invoice. They'll be flagged for a supplier claim.</div>` : ''}
      ${pend ? `<div class="note warn"><b>${pend}</b> unit(s) not on the invoice have <b>cost pending</b>. Their SKU(s) can't be used in shows until you enter the cost on this lot.</div>` : ''}
      <label class="f">Send this lot to<select id="csd" class="inp"><option value="split">Split by % (Whatnot ${sp.whatnot_pct}% / TikTok ${sp.tiktok_pct}%${nRules ? ', brand rules apply' : ''})</option>
        <option value="whatnot">All Whatnot</option><option value="tiktok">All TikTok</option><option value="custom">Custom % for this lot</option></select></label>
      <div class="row hidden" id="ccu"><label class="f">Whatnot<div class="affix"><input id="ccw" type="number" min="0" max="100" style="width:70px" value="${r.split_whatnot_pct ?? sp.whatnot_pct}"><span>%</span></div></label>
        <label class="f">TikTok<div class="affix"><input id="cct" type="number" min="0" max="100" style="width:70px" value="${r.split_tiktok_pct ?? sp.tiktok_pct}"><span>%</span></div></label></div>
      <label class="f">Units that don't split evenly go to${extraSel('cex', r.extra_to || exDef)}<span class="muted small">Default from Settings → Inventory; this choice is for this lot only.</span></label>
      <div class="err" id="ce" style="white-space:pre-line"></div><div class="actions"><button class="btn primary" id="cy">Confirm count</button></div>`);
    const csd = m.querySelector('#csd'), cw = r.split_whatnot_pct, ct = r.split_tiktok_pct;
    if (cw != null) csd.value = cw === 100 && ct === 0 ? 'whatnot' : cw === 0 && ct === 100 ? 'tiktok' : 'custom';
    const csh = () => m.querySelector('#ccu').classList.toggle('hidden', csd.value !== 'custom'); csd.onchange = csh; csh();
    m.querySelector('#cy').onclick = async () => {
      try { const ex = m.querySelector('#cex').value; await rpc('tfd_lot_extra_set', { p_id: id, p_to: ex === exDef && !r.extra_to ? null : ex });
        const sd = m.querySelector('#csd').value, pc = { split: [null, null], whatnot: [100, 0], tiktok: [0, 100], custom: [Number(m.querySelector('#ccw').value) || 0, Number(m.querySelector('#cct').value) || 0] }[sd];
        await rpc('tfd_lot_split_set', { p_id: id, p_whatnot_pct: pc[0], p_tiktok_pct: pc[1] });
        const res = await rpc('tfd_receipt_confirm', { p_id: id }); m.remove(); toast(`Added ${res.units} units · ${res.new_skus} new SKU(s)`); reload(); }
      catch (e) { m.querySelector('#ce').textContent = e.message; }
    };
  };
  decorate();
}

// ================================================================ Adjustments
async function invAdjust(el) {
  const [stock, act] = await Promise.all([rpc('tfd_stock'), rpc('tfd_activity', { p_filters: { actions: ['adjust_out', 'adjust_in'] } })]);
  const recent = act.rows.slice(0, 25);
  const A = INV.adj = INV.adj || { q: '', sku: '', sel: null };
  el.innerHTML = `<div class="panel"><h2>Find the product</h2>
      <div class="grid"><label class="f">SKU<input id="as" class="inp mono" inputmode="numeric" placeholder="6 digits" value="${esc(A.sku)}"></label>
        <label class="f" style="grid-column:span 2">Search anything (name, brand, model, color, size, UPC, bin…)<input id="aq" class="inp" placeholder="e.g. 01, aviator, RB3025, A4" value="${esc(A.q)}"></label></div>
      <div id="ares" style="margin-top:10px;max-height:320px;overflow:auto"></div></div>
    <div class="panel" id="apanel"></div>
    <div class="panel"><h2>Customer returns</h2><p class="muted">Returns are entered by order number, so they arrive with Shows, once orders exist in the app.</p></div>
    <div class="panel"><h2>Recent adjustments</h2><table><tr><th>When</th><th>Who</th><th>What</th></tr>
      ${recent.map(r => `<tr><td class="small" style="white-space:nowrap">${when(r.at)}</td><td>${esc(r.actor)}</td><td><span style="color:var(--${r.action === 'adjust_out' ? 'bad' : 'ok'})">${esc(r.summary)}</span>${r.reason ? `<div class="muted small">${esc(r.reason)}</div>` : ''}${r.undone_by ? ' <span class="tag off">Undone</span>' : ''}</td></tr>`).join('') || '<tr><td colspan="3" class="muted">None yet.</td></tr>'}
    </table><p class="muted small">To undo one, use the Activity Log or Versions.</p></div>`;
  const hay = s => [s.sku, s.name, s.brand, s.model, s.color_code, s.color_name, s.lens_size, s.upc, s.category, s.subcategory, s.specs, s.bin, ...(s.lots || [])].filter(Boolean).join(' ').toLowerCase();
  const results = () => {
    const sk = A.sku.trim(), lc = A.q.trim().toLowerCase();
    if (!sk && !lc) { $('#ares').innerHTML = '<p class="muted small">Type a SKU, or search by anything about the product.</p>'; return; }
    const rows = stock.filter(s => (!sk || s.sku.includes(sk)) && (!lc || hay(s).includes(lc))).slice(0, 100);
    if (sk.length === 6 && rows.length === 1 && A.sel !== rows[0].sku) { A.sel = rows[0].sku; panel(); }
    $('#ares').innerHTML = `<table><tr><th>SKU</th><th>Product</th><th>UPC</th><th>Bin</th><th>On hand</th></tr>
      ${rows.map(s => `<tr data-pick="${s.sku}" class="click ${s.sku === A.sel ? 'sel' : ''}"><td class="mono">${s.sku}</td><td><b>${esc(prodLabel(s))}</b><div class="muted small">${esc(prodSub(s))}${s.color_name ? ' · ' + esc(s.color_name) : ''}</div></td>
        <td class="small mono">${esc(s.upc || '')}</td><td>${esc(s.bin || '')}</td><td>${s.on_hand}</td></tr>`).join('') || '<tr><td colspan="5" class="muted">Nothing matches.</td></tr>'}</table>`;
    el.querySelectorAll('[data-pick]').forEach(tr => tr.onclick = () => { A.sel = tr.dataset.pick; results(); panel(); });
  };
  const panel = () => {
    const s = stock.find(x => x.sku === A.sel);
    const last = INV.lastAdj ? `<div class="banner ${INV.lastAdj.dir}">${esc(INV.lastAdj.text)}</div>` : '';
    if (INV.lastAdj && !INV.lastAdj.timer) INV.lastAdj.timer = setTimeout(() => { INV.lastAdj = null; document.querySelector('#apanel .banner')?.remove(); }, 10000);
    if (!s) { $('#apanel').innerHTML = `${last}<h2>Adjust stock</h2><p class="muted">Pick a product above.</p>`; return; }
    $('#apanel').innerHTML = `${last}<h2>Adjust stock</h2>
      <div class="note"><b class="mono">${s.sku}</b> · <b>${esc(prodLabel(s))}</b> · ${esc(prodSub(s))} · bin ${esc(s.bin || '—')} · <b>${s.on_hand}</b> on hand</div>
      <div class="grid"><label class="f">Change<select id="ad" class="inp"><option value="out">Remove units</option><option value="in">Add units</option></select></label>
        <label class="f">Quantity<input id="aqty" class="inp" type="number" min="1" value="1"></label>
        <label class="f">Reason<select id="ar" class="inp">${REASONS_OUT.map(r => `<option>${r}</option>`).join('')}</select></label>
        <label class="f">Note (optional)<input id="an" class="inp"></label></div>
      <div class="err" id="ae"></div><div class="actions"><button class="btn primary" id="ago">Save adjustment</button></div>
      <p class="muted small">Removals take the oldest cost first (FIFO). Additions come in at the most recent cost.</p>`;
    $('#ad').onchange = () => { $('#ar').innerHTML = ($('#ad').value === 'out' ? REASONS_OUT : ['count correction', 'found']).map(r => `<option>${r}</option>`).join(''); };
    const go = async confirm => {
      try {
        const dir = $('#ad').value, qty = intIn($('#aqty').value, 'Quantity');
        const r = await rpc('tfd_adjust', { p_sku: s.sku, p_direction: dir, p_qty: qty, p_reason: $('#ar').value, p_note: $('#an').value, p_confirm: confirm });
        if (r.needs_confirm) { const m = modal(`<h2>Large adjustment</h2><p>${esc(r.message)}</p><div class="actions"><button class="btn primary" id="cy">Confirm</button></div>`); m.querySelector('#cy').onclick = () => { m.remove(); go(true); }; return; }
        INV.lastAdj = { dir, text: `${dir === 'out' ? 'Removed' : 'Added'} ${qty} × SKU ${s.sku} (${prodLabel(s)}) · ${$('#ar').value} · ${money(r.value_cents)} at cost · now ${r.on_hand} on hand` };
        invAdjust(el);
      } catch (e) { $('#ae').textContent = e.message; }
    };
    $('#ago').onclick = () => go(false);
  };
  $('#as').oninput = () => { A.sku = $('#as').value.replace(/\D/g, ''); results(); };
  $('#aq').oninput = () => { A.q = $('#aq').value; results(); };
  results(); panel();
}

// ================================================================ Stock
async function invStock(el) {
  const [stock, lists, split] = await Promise.all([rpc('tfd_stock'), rpc('tfd_lists'), rpc('tfd_split_data')]);
  const bySku = Object.fromEntries(split.rows.map(r => [r.sku, r]));
  const setPlat = s => { const r = bySku[s.sku]; PLATS.forEach(([k]) => { s[k] = r ? r[k] : 0; }); };
  stock.forEach(setPlat);
  INV.stockQ = INV.stockQ || { q: '', brand: '', bin: '', plat: '', sort: 'sku', dir: 1, show: 'in' };
  const q = INV.stockQ;
  const brands = [...new Set(stock.map(s => s.brand).filter(Boolean))].sort(), bins = [...new Set(stock.map(s => s.bin).filter(Boolean))].sort();
  const out = stock.filter(s => s.on_hand === 0 && !s.out_dismissed);
  const totals = stock.reduce((a, s) => ({ units: a.units + s.on_hand, value: a.value + s.value_cents }), { units: 0, value: 0 });
  const cols = [['sku', 'SKU'], ['name', 'Product'], ['upc', 'UPC'], ['bin', 'Bin'], ['on_hand', 'On hand'], ...PLATS, ['held', 'Held'], ['sold_not_packed', 'Sold, not packed'], ['available', 'Available'],
    ['floor_tiktok', 'Floor (TikTok)'], ['floor_whatnot', 'Floor (Whatnot)'], ['value_cents', 'Value at cost'], ['last_received', 'Last received'], ['sold_30', 'Sold 30d']];
  const hay = s => [s.sku, s.name, s.brand, s.model, s.color_code, s.color_name, s.lens_size, s.upc, s.category, s.subcategory, s.specs, s.bin, ...(s.lots || []), ...(s.suppliers || [])].filter(Boolean).join(' ').toLowerCase();
  const moved = x => { bySku[x.sku] = x; setPlat(stock.find(s => s.sku === x.sku)); draw(); };
  const draw = () => {
    let rows = stock.filter(s => (q.show === 'all' || (q.show === 'in' ? s.on_hand > 0 : s.on_hand === 0)) && (!q.brand || s.brand === q.brand) && (!q.bin || s.bin === q.bin) && (!q.plat || s[q.plat] > 0) && (!q.q || hay(s).includes(q.q.toLowerCase())));
    rows.sort((a, b) => { const x = a[q.sort], y = b[q.sort]; return (x === y ? 0 : x === null || x === undefined ? 1 : y === null || y === undefined ? -1 : x > y ? 1 : -1) * q.dir; });
    $('#stbl').innerHTML = `<tr>${cols.map(([k, l]) => `<th data-sort="${k}" style="cursor:pointer;white-space:nowrap">${l}${q.sort === k ? (q.dir > 0 ? ' ↑' : ' ↓') : ''}</th>`).join('')}</tr>
      ${rows.map(s => `<tr data-sku="${s.sku}" class="click"><td class="mono">${s.sku}</td>
        <td><div class="row" style="flex-wrap:nowrap">${s.on_hand > 0 ? `<button class="btn sm" data-mv="${s.sku}" title="Choose how many units go to Whatnot, TikTok or Unassigned">Move</button>` : ''}${s.image_url ? `<img src="${esc(s.image_url)}" alt="" style="width:36px;height:36px;object-fit:cover;border-radius:6px">` : ''}
          <div><b>${esc(prodLabel(s))}</b><div class="muted small">${esc(prodSub(s))}${s.color_name ? ' · ' + esc(s.color_name) : ''}</div></div></div></td>
        <td class="small mono">${esc(s.upc || '')}</td><td>${s.bin === 'NOT_ASSIGNED' ? '<span class="tag off">NOT_ASSIGNED</span>' : esc(s.bin || '—')}</td><td>${s.on_hand}</td>
        ${PLATS.map(([k]) => `<td class="pcell" data-p="${k}">${s[k] > 0 ? `<b>${s[k]}</b>` : '<span class="muted">0</span>'}</td>`).join('')}<td>${s.held}</td><td>${s.sold_not_packed}</td>
        <td>${s.available}${s.available > 0 && s.available <= s.low_stock_effective ? ' <span class="tag off">Low</span>' : ''}</td>
        ${s.cost_pending_units ? '<td colspan="2"><span class="tag off" title="Received but not on the invoice. Enter the cost on its lot to use it in shows">Cost pending</span></td>' : `<td class="mono">${s.floor_tiktok === null ? '—' : money(s.floor_tiktok)}</td><td class="mono">${s.floor_whatnot === null ? '<span class="muted">not set</span>' : money(s.floor_whatnot)}</td>`}
        <td class="mono">${money(s.value_cents)}</td><td class="small">${esc(s.last_received || '—')}</td><td>${s.sold_30}</td></tr>`).join('') || `<tr><td colspan="${cols.length}" class="muted">Nothing matches.</td></tr>`}`;
    el.querySelectorAll('[data-sort]').forEach(th => th.onclick = () => { if (q.sort === th.dataset.sort) q.dir *= -1; else { q.sort = th.dataset.sort; q.dir = 1; } draw(); });
    el.querySelectorAll('[data-sku]').forEach(tr => tr.onclick = () => skuDrawer(tr.dataset.sku, () => invStock(el), bySku[tr.dataset.sku], moved));
    el.querySelectorAll('[data-mv]').forEach(b => b.onclick = e => { e.stopPropagation(); skuMove(stock.find(s => s.sku === b.dataset.mv), bySku[b.dataset.mv], moved); });
  };
  const chip = s => `<span class="chip">${s.sku} ${esc(prodLabel(s))}<button class="dismiss" data-dis="${s.sku}" title="Dismiss until stock changes">×</button></span>`;
  el.innerHTML = `${out.length ? `<div class="panel"><h2>Alerts</h2>
      <div class="note bad"><b>Out of stock:</b> ${out.map(chip).join(' ')}</div>
      <p class="muted small">× dismisses an alert until that SKU's stock changes again.</p></div>` : ''}
    <div class="panel"><div class="head"><div><h2>Stock</h2><div class="muted small">${stock.length} SKUs · ${totals.units} units · ${money(totals.value)} at cost · click a row to see or edit everything</div></div>
      <div class="row"><select id="exl" class="inp"><option value="">Full inventory</option>${lists.map(l => `<option value="${l.id}">${esc(l.name)}</option>`).join('')}</select>
      <button class="btn" id="exw">Export for Whatnot</button></div></div>
      <div class="row" style="margin-bottom:12px"><div class="seg" id="sshow">${[['in', `In stock (${stock.filter(s => s.on_hand > 0).length})`], ['out', `Out of stock (${stock.filter(s => s.on_hand === 0).length})`], ['all', 'All']].map(([k, l]) => `<button data-show="${k}" class="${q.show === k ? 'on' : ''}">${l}</button>`).join('')}</div>
        <input id="sq" class="inp" placeholder="Search anything: SKU, name, model, color, size, UPC, bin, lot…" style="flex:1;min-width:200px" value="${esc(q.q)}">
        <select id="sb" class="inp"><option value="">All brands</option>${brands.map(b => `<option ${b === q.brand ? 'selected' : ''}>${esc(b)}</option>`).join('')}</select>
        <select id="sbin" class="inp"><option value="">All bins</option>${bins.map(b => `<option ${b === q.bin ? 'selected' : ''}>${esc(b)}</option>`).join('')}</select>
        <select id="splat" class="inp"><option value="">All platforms</option>${PLATS.map(([k, l]) => `<option value="${k}" ${k === q.plat ? 'selected' : ''}>${k === 'unassigned' ? 'Has Unassigned units' : 'Has units on ' + l}</option>`).join('')}</select></div>
      <div style="overflow-x:auto"><table id="stbl"></table></div>
      <p class="muted small">Whatnot, TikTok and Unassigned add up to On hand. To move many products at once, tick them in <a href="#inventory/platforms">Platforms</a>.</p>
      <p class="muted small">Floors use the highest unit cost in stock and round up to a whole dollar. Held and sold-not-packed fill in once Shows are built.</p></div>`;
  $('#sq').oninput = () => { q.q = $('#sq').value; draw(); };
  el.querySelectorAll('[data-show]').forEach(b => b.onclick = () => { q.show = b.dataset.show; el.querySelectorAll('[data-show]').forEach(x => x.classList.toggle('on', x === b)); draw(); });
  $('#sb').onchange = () => { q.brand = $('#sb').value; draw(); };
  $('#sbin').onchange = () => { q.bin = $('#sbin').value; draw(); };
  $('#splat').onchange = () => { q.plat = $('#splat').value; draw(); };
  $('#exw').onclick = () => whatnotExport($('#exl').value ? Number($('#exl').value) : null);
  el.querySelectorAll('[data-dis]').forEach(b => b.onclick = async () => { try { await rpc('tfd_alert_dismiss', { p_sku: b.dataset.dis, p_kind: 'out' }); invStock(el); } catch (e) { toast(e.message, true); } });
  draw();
}

// Where one product's units are assigned, with the controls to change it. `r` = its tfd_split_data row if the page already has it
// (loading it takes a couple of seconds with a big stock); `done(new row)` runs after a save.
async function platBox(box, sku, done, r) {
  try { r = r || (await rpc('tfd_split_data')).rows.find(x => x.sku === sku); } catch (e) { box.innerHTML = `<div class="err">${esc(e.message)}</div>`; return; }
  if (!r || !r.on_hand) { box.innerHTML = '<p class="muted small">No units on hand to assign.</p>'; return; }
  const held = k => r['held_' + k] || 0;
  const fld = (k, l) => `<label class="f">${l}<input class="inp" data-pb="${k}" type="number" min="${held(k)}" max="${r.on_hand}" style="width:90px" value="${r[k]}">${held(k) ? `<span class="muted small">a show is holding ${held(k)}</span>` : ''}</label>`;
  box.innerHTML = `<div class="row wrap" style="align-items:flex-start">${fld('whatnot', 'Whatnot')}${fld('tiktok', 'TikTok')}<label class="f">Unassigned<b data-pbu style="padding:8px 0"></b></label></div>
    <div class="row wrap" style="margin-top:8px"><span class="muted small">Put all ${r.on_hand} on:</span>${PLATS.map(([k, l]) => `<button class="btn sm" data-pball="${k}">${l}</button>`).join('')}</div>
    <div class="err" data-pbe></div><div class="row"><button class="btn primary" data-pbs disabled>Save platforms</button></div>`;
  const w = box.querySelector('[data-pb="whatnot"]'), t = box.querySelector('[data-pb="tiktok"]'), sv = box.querySelector('[data-pbs]'), err = box.querySelector('[data-pbe]');
  const val = i => i.value.trim() === '' ? 0 : Number(i.value);
  const ch = () => {
    const u = r.on_hand - val(w) - val(t), ub = box.querySelector('[data-pbu]');
    ub.textContent = u; ub.style.color = u < 0 ? 'var(--bad)' : '';
    err.textContent = u < 0 ? `Only ${r.on_hand} on hand` : '';
    sv.disabled = u < 0 || ![w, t].every(i => Number.isInteger(val(i)) && val(i) >= 0) || (val(w) === r.whatnot && val(t) === r.tiktok);
  };
  w.oninput = ch; t.oninput = ch; ch();
  // units a show is holding stay on that show's platform
  box.querySelectorAll('[data-pball]').forEach(b => b.onclick = () => {
    const to = b.dataset.pball;
    w.value = to === 'whatnot' ? r.on_hand - held('tiktok') : held('whatnot');
    t.value = to === 'tiktok' ? r.on_hand - held('whatnot') : held('tiktok'); ch();
  });
  sv.onclick = async () => {
    try {
      const args = { p_sku: sku, p_whatnot: val(w), p_tiktok: val(t), p_reason: null };
      let x = await rpc('tfd_split_set', args);
      if (x.needs_confirm) { if (!await liveRisk(x.warnings)) return; x = await rpc('tfd_split_set', { ...args, p_confirm: true }); }
      toast(`SKU ${sku}: Whatnot ${x.whatnot} · TikTok ${x.tiktok} · Unassigned ${x.unassigned}`); done(x);
    } catch (e) { err.textContent = e.message; }
  };
}
function skuMove(s, row, done) {
  const m = modal(`<h2>Move ${esc(prodLabel(s))}</h2><p class="muted">SKU ${s.sku} · ${esc(prodSub(s))} · <b>${s.on_hand}</b> on hand</p><div id="mvbox"><p class="muted small">Loading…</p></div>`);
  platBox(m.querySelector('#mvbox'), s.sku, x => { m.remove(); done(x); }, row);
}

async function skuDrawer(sku, done, row, moved) {   // row + moved(new row): from Stock, which redraws one line instead of reloading
  const h = await rpc('tfd_sku_history', { p_sku: sku });
  const p = h.product;
  const KIND = { receipt: 'Received', adjust_out: 'Removed', adjust_in: 'Added', bin_move: 'Bin move', verify: 'Bin verify', receipt_undo: 'Lot undone', adjust_undo: 'Adjustment undone', lot_unconfirm: 'Lot unconfirmed', show_sale: 'Sold (show)', show_unfinalize: 'Show unfinalized' };
  const txt = (id, label, val, extra = '') => `<label class="f">${label}<input id="${id}" class="inp" value="${esc(val ?? '')}" ${extra}></label>`;
  const cmb = (id, label, key, val) => `<label class="f">${label}${comboInput(id, key, val)}</label>`;
  const m = modal(`<h2>SKU ${p.sku}</h2><p class="muted">${esc(prodSub(p))} · <b>${p.on_hand}</b> on hand</p>
    ${p.image_url ? `<img src="${esc(p.image_url)}" alt="" style="max-width:160px;border-radius:8px">` : ''}
    <h3>Platforms</h3><div id="pplat"><p class="muted small">Loading…</p></div>
    <h3>Product</h3><div class="grid">${cmb('pb', 'Brand', 'brand', p.brand)}${cmb('pm', 'Model #', 'model', p.model)}${cmb('pcc', 'Color code', 'color_code', p.color_code)}${cmb('pls', 'Lens size', 'lens_size', p.lens_size)}
      ${txt('pu', 'UPC', p.upc)}<label class="f">Product name <span class="muted small">(made from brand, model, color name, size)</span><input id="pn" class="inp" value="${esc(p.name || '')}" readonly></label>${cmb('pcn', 'Color name', 'color_name', p.color_name)}${txt('pr', 'Retail price ($)', dl(p.retail_cents), 'inputmode="decimal"')}
      ${txt('pw', 'Weight (oz)', p.weight_oz, 'inputmode="decimal"')}${cmb('pc', 'Category', 'category', p.category)}${cmb('ps', 'Subcategory', 'subcategory', p.subcategory)}${cmb('psp', 'Specs', 'specs', p.specs)}
      ${txt('pi', 'Listing image URL', p.image_url)}${txt('pl', 'Low-stock mark at (blank = default)', p.low_stock, 'type="number" min="0"')}</div>
    <p class="muted small">Brand + model + color + size can't match another SKU, and a UPC can only be on one SKU.</p>
    <div class="err" id="pe"></div><div class="actions"><button class="btn" id="plab">Print label</button><button class="btn primary" id="psave">Save changes</button></div>
    <h3>Bin</h3><div class="row">${comboInput('pbin', 'bin', p.bin)}<button class="btn" id="pmove">Move all ${p.on_hand} units here</button></div>
    <h3>Cost layers (FIFO)</h3><table><tr><th>Received</th><th>Unit cost</th><th>In</th><th>Left</th></tr>
      ${h.layers.map(c => `<tr><td class="small">${when(c.created_at)}${c.receipt ? ' · lot #' + c.receipt : ' · count up'}</td><td class="mono">${money(c.unit_cost_cents)}</td><td>${c.qty_in}</td><td>${c.qty_remaining}</td></tr>`).join('')}</table>
    <h3>History</h3><table><tr><th>When</th><th>What</th><th>Qty</th><th>Who</th></tr>
      ${h.moves.map(x => `<tr><td class="small">${when(x.at)}</td><td>${KIND[x.kind] || esc(x.kind)}${x.reason ? ` <span class="muted small">(${esc(x.reason)})</span>` : ''}${x.detail && x.detail.to ? ` <span class="muted small">${esc(x.detail.from || '')} → ${esc(x.detail.to)}</span>` : ''}${x.receipt_id ? ` <span class="muted small">lot #${x.receipt_id}</span>` : ''}</td>
        <td>${x.qty > 0 ? '+' : ''}${x.qty || ''}</td><td>${esc(x.actor)}</td></tr>`).join('')}</table>`);
  m.querySelector('.modal').style.maxWidth = '820px';
  const close = () => { m.remove(); done(); };
  const plat = r => platBox(m.querySelector('#pplat'), sku, x => { plat(x); (moved || done)(x); }, r);   // stays open, so unsaved product edits aren't lost
  plat(row);
  m.querySelector('#plab').onclick = () => printLabels([{ sku: p.sku, name: prodLabel(p), qty: 1 }]);
  m.querySelector('#pmove').onclick = async () => { try { const r = await rpc('tfd_move_sku', { p_sku: sku, p_bin: $('#pbin').value }); toast(r.unchanged ? 'Already in that bin' : 'Moved'); close(); } catch (e) { m.querySelector('#pe').textContent = e.message; } };
  m.querySelector('#psave').onclick = async () => {
    try {
      const r = await rpc('tfd_product_update', { p_sku: sku, p_fields: { brand: $('#pb').value, model: $('#pm').value, color_code: $('#pcc').value, lens_size: $('#pls').value, upc: $('#pu').value,
        name: $('#pn').value, color_name: $('#pcn').value, retail_cents: dollarsIn($('#pr').value), weight_oz: numIn($('#pw').value, 'Weight'), category: $('#pc').value,
        subcategory: $('#ps').value, specs: $('#psp').value, image_url: $('#pi').value, low_stock: intIn($('#pl').value, 'Low-stock mark') } });
      toast(r.unchanged ? 'No changes' : 'Saved'); close();
    } catch (e) { m.querySelector('#pe').textContent = e.message; }
  };
}

// ================================================================ Bins
async function invBins(el) {
  const bins = await rpc('tfd_bins');
  INV.binQ = INV.binQ || ''; INV.binShow = INV.binShow || 'all';
  el.innerHTML = `<div class="panel"><div class="head"><div><h2>Bins</h2><p class="muted small">One bin per SKU, each SKU in its own labeled bag. Click a bin to see what's in it and its history.</p></div>
      <div class="row"><button class="btn" id="mv">Move SKU</button><button class="btn primary" id="nb">New bin</button></div></div>
    <div class="row" style="margin-bottom:12px"><div class="seg">${[['all', `All (${bins.length})`], ['used', `With stock (${bins.filter(b => b.skus.length).length})`], ['empty', `Empty (${bins.filter(b => !b.skus.length).length})`]].map(([k, l]) => `<button data-bshow="${k}" class="${INV.binShow === k ? 'on' : ''}">${l}</button>`).join('')}</div>
      <input id="bq" class="inp" style="flex:1;min-width:200px" placeholder="Search bins: bin code, or a SKU / product inside" value="${esc(INV.binQ)}"></div>
    <div class="grid" id="bgrid"></div></div>`;
  const draw = () => {
    const lc = INV.binQ.trim().toLowerCase();
    const rows = bins.filter(b => (INV.binShow === 'all' || (INV.binShow === 'empty' ? !b.skus.length : b.skus.length || b.code === 'NOT_ASSIGNED')) && (!lc || b.code.toLowerCase().includes(lc) || b.skus.some(s => [s.sku, s.name, s.brand, s.model, s.color_code, s.color_name, s.lens_size, s.upc].filter(Boolean).join(' ').toLowerCase().includes(lc))));
    $('#bgrid').innerHTML = rows.map(b => `<div class="panel bincard ${b.code === 'NOT_ASSIGNED' && b.skus.length ? 'warnc' : ''} ${b.skus.length ? '' : 'empty'}" data-bin="${esc(b.code)}" style="margin:0">
        <div class="head" style="margin-bottom:6px"><h2 style="margin:0">${esc(b.code)}</h2><span class="muted small">${b.skus.length} SKU${b.skus.length === 1 ? '' : 's'} · ${b.skus.reduce((a, s) => a + s.on_hand, 0)} units</span></div>
        ${b.note ? `<div class="muted small">${esc(b.note)}</div>` : ''}
        ${b.skus.slice(0, 6).map(s => `<div class="small" style="padding:3px 0;border-bottom:1px solid var(--line)"><span class="mono">${s.sku}</span> · ${esc(prodLabel(s))} <b style="float:right">${s.on_hand}</b></div>`).join('') || '<div class="muted small">Empty</div>'}
        ${b.skus.length > 6 ? `<div class="muted small">+${b.skus.length - 6} more</div>` : ''}</div>`).join('') || '<p class="muted">No bins match.</p>';
    el.querySelectorAll('[data-bin]').forEach(c => c.onclick = () => binModal(c.dataset.bin, () => invBins(el)));
  };
  $('#bq').oninput = () => { INV.binQ = $('#bq').value; draw(); };
  el.querySelectorAll('[data-bshow]').forEach(b => b.onclick = () => { INV.binShow = b.dataset.bshow; el.querySelectorAll('[data-bshow]').forEach(x => x.classList.toggle('on', x === b)); draw(); });
  $('#nb').onclick = () => {
    const m = modal(`<h2>New bin</h2><div class="grid"><label class="f">Code (e.g. A4)<input id="bc" class="inp"></label><label class="f">Note (optional)<input id="bn" class="inp"></label></div>
      <div class="err" id="be"></div><div class="actions"><button class="btn primary" id="bs">Create</button></div>`);
    m.querySelector('#bs').onclick = async () => { try { await rpc('tfd_bin_create', { p_code: $('#bc').value, p_note: $('#bn').value }); m.remove(); invBins(el); } catch (e) { m.querySelector('#be').textContent = e.message; } };
  };
  $('#mv').onclick = () => moveModal(null, () => invBins(el));
  draw();
}
function moveModal(sku, done) {
  const m = modal(`<h2>Move SKU</h2><p class="muted small">Moves all units of the SKU. There's no partial move.</p>
    <div class="grid"><label class="f">SKU<input id="ms" class="inp mono" value="${esc(sku || '')}"></label><label class="f">To bin${comboInput('mb', 'bin', '')}</label></div>
    <div class="err" id="me"></div><div class="actions"><button class="btn primary" id="mgo">Move</button></div>`);
  m.querySelector('#mgo').onclick = async () => { try { await rpc('tfd_move_sku', { p_sku: $('#ms').value.trim(), p_bin: $('#mb').value }); m.remove(); toast('Moved'); done(); } catch (e) { m.querySelector('#me').textContent = e.message; } };
}
async function binModal(code, done) {
  const b = await rpc('tfd_bin_detail', { p_code: code });
  const KIND = { bin_move: 'Moved', receipt: 'Arrived', verify: 'Verified' };
  const m = modal(`<h2>Bin ${esc(b.code)}</h2>${b.note ? `<p class="muted">${esc(b.note)}</p>` : ''}
    <div class="head"><h3 style="margin:0">In this bin now</h3><div class="row"><button class="btn" id="bmv">Move a SKU in</button><button class="btn primary" id="bver" ${b.skus.length ? '' : 'disabled'}>Verify counts</button></div></div>
    <table><tr><th>SKU</th><th>Product</th><th>UPC</th><th>On hand</th></tr>${b.skus.map(s => `<tr data-sku="${s.sku}" class="click"><td class="mono">${s.sku}</td><td><b>${esc(prodLabel(s))}</b><div class="muted small">${esc(prodSub(s))}</div></td><td class="small mono">${esc(s.upc || '')}</td><td>${s.on_hand}</td></tr>`).join('') || '<tr><td colspan="4" class="muted">Empty</td></tr>'}</table>
    <h3>History</h3><p class="muted small">Includes SKUs that sold out of this bin.</p><table><tr><th>When</th><th>What</th><th>SKU</th><th>Who</th></tr>
    ${b.history.map(x => `<tr><td class="small" style="white-space:nowrap">${when(x.at)}</td><td>${x.kind === 'bin_move' ? (x.to === b.code ? `Moved in from ${esc(x.from || 'no bin')}` : `Moved out to ${esc(x.to)}`) : x.kind === 'receipt' ? `Arrived (${x.qty} units, lot)` : x.kind === 'verify' ? 'Count verified' : x.kind === 'adjust_out' ? `Removed ${-x.qty} (${esc(x.reason || '')})` : x.kind === 'adjust_in' ? `Added ${x.qty} (${esc(x.reason || '')})` : esc(KIND[x.kind] || x.kind)}</td>
      <td><span class="mono">${x.sku}</span> <span class="small">${esc(x.name || '')}</span></td><td>${esc(x.actor)}</td></tr>`).join('') || '<tr><td colspan="4" class="muted">No history yet.</td></tr>'}</table>`);
  m.querySelector('.modal').style.maxWidth = '780px';
  m.querySelectorAll('[data-sku]').forEach(tr => tr.onclick = () => { m.remove(); skuDrawer(tr.dataset.sku, done); });
  m.querySelector('#bmv').onclick = () => { m.remove(); moveModal(null, done); setTimeout(() => { const i = document.querySelector('#mb'); if (i) i.value = b.code; }, 0); };
  m.querySelector('#bver').onclick = () => { m.remove(); verifyModal(b, done); };
}
function verifyModal(b, done) {
  const m = modal(`<h2>Verify bin ${esc(b.code)}</h2><p class="muted small">Count each bag and enter what's really there.</p>
    ${b.skus.map(s => `<div class="toggle"><span><span class="mono">${s.sku}</span> · ${esc(prodLabel(s))}</span><input class="inp" style="width:80px" type="number" min="0" data-cnt="${s.sku}"></div>`).join('')}
    <div id="vd"></div><div class="err" id="ve"></div><div class="actions"><button class="btn primary" id="vgo">Check counts</button></div>`);
  const counts = () => { const o = {}; m.querySelectorAll('[data-cnt]').forEach(i => { if (i.value === '') throw new Error('Enter a count for every SKU'); o[i.dataset.cnt] = intIn(i.value, 'Count'); }); return o; };
  m.querySelector('#vgo').onclick = async () => {
    try {
      const c = counts();
      const r = await rpc('tfd_bin_verify', { p_bin: b.code, p_counts: c, p_confirm: false });
      if (!r.differences.length) { await rpc('tfd_bin_verify', { p_bin: b.code, p_counts: c, p_confirm: true }); m.remove(); toast('All counts match. Verified.'); return done(); }
      $('#vd').innerHTML = `<div class="note warn">Differences:<br>${r.differences.map(d => `${d.sku}: app says ${d.on_hand}, counted ${d.counted} (${d.diff > 0 ? '+' : ''}${d.diff})`).join('<br>')}<br>Confirming records these as count corrections.</div>`;
      const btn2 = m.querySelector('#vgo'); btn2.textContent = 'Confirm corrections';
      btn2.onclick = async () => { try { await rpc('tfd_bin_verify', { p_bin: b.code, p_counts: counts(), p_confirm: true }); m.remove(); toast('Corrected'); done(); } catch (e) { $('#ve').textContent = e.message; } };
    } catch (e) { $('#ve').textContent = e.message; }
  };
}

// ================================================================ Versions (inventory safety net)
async function invVersions(el) {
  const raw = await rpc('tfd_versions', { p_limit: 500 });
  const vs = [];   // fold runs of draft-grid edits into one row (restoring lands after the newest edit in the run)
  raw.forEach(v => { const prev = vs[vs.length - 1];
    if (prev && prev.summary.startsWith('Lot draft edited') && v.summary === 'Lot draft edited') { prev.n = (prev.n || 1) + 1; prev.changes += v.changes; prev.at = v.at; prev.summary = `Lot draft edited (${prev.n} edits)`; }
    else vs.push({ ...v }); });
  el.innerHTML = `<div class="panel"><h2>Versions</h2>
    <p class="muted small">Every inventory action saves a version automatically. If something goes wrong (a bad lot, a wrong adjustment, a mass mistake), restore inventory to how it was right after any earlier action.
      Everything after that point is reversed. A restore is itself a version, so it can be reversed too. Lot photo files are never deleted.</p>
    <div style="overflow-x:auto"><table><tr><th>When</th><th>Who</th><th>What happened</th><th>Changes</th><th></th></tr>
    ${vs.map((v, i) => `<tr><td class="small" style="white-space:nowrap">${when(v.at)}</td><td>${v.actor === 'Claude' ? '<span class="tag claude">Claude</span>' : esc(v.actor || '')}</td>
      <td>${v.restore ? '<span class="tag">Restore</span> ' : ''}${esc(v.summary)}</td><td>${v.changes}</td>
      <td>${i === 0 ? '<span class="tag">Current</span>' : `<button class="btn" style="white-space:nowrap" data-v="${i}">Restore to here</button>`}</td></tr>`).join('') || '<tr><td colspan="5" class="muted">No versions yet. They start with the next inventory action.</td></tr>'}
    </table></div></div>`;
  el.querySelectorAll('[data-v]').forEach(b => b.onclick = () => {
    const i = Number(b.dataset.v), v = vs[i];
    const m = modal(`<h2>Restore inventory?</h2>
      <p>Inventory goes back to exactly how it was right after:<br><b>${esc(v.summary)}</b> <span class="muted small">(${when(v.at)}, ${esc(v.actor || '')})</span></p>
      <div class="note warn">Every later version shown above it will be reversed: stock, SKUs, lots, bins, lists and alerts. Nothing is deleted from history, and you can reverse this restore from this same page.</div>
      <label class="f">Reason<input id="vr" class="inp"></label><label class="f" style="margin-top:10px">Type RESTORE to confirm<input id="vc" class="inp" autocomplete="off"></label>
      <div class="err" id="ve"></div><div class="actions"><button class="btn danger" id="vgo">Restore</button></div>`);
    m.querySelector('#vgo').onclick = async () => {
      try { const r = await rpc('tfd_version_restore', { p_tx: v.tx, p_reason: $('#vr').value, p_confirm: $('#vc').value.trim() }); m.remove(); toast(`Restored. ${r.actions} action(s) reversed.`); invVersions(el); }
      catch (e) { m.querySelector('#ve').textContent = e.message; }
    };
  });
}

// ================================================================ CSV helpers
function parseCSV(text) {
  const rows = []; let row = [], f = '', q = false;
  text = text.replace(/^﻿/, '');
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (q) { if (c === '"') { if (text[i + 1] === '"') { f += '"'; i++; } else q = false; } else f += c; }
    else if (c === '"') q = true;
    else if (c === ',') { row.push(f); f = ''; }
    else if (c === '\n' || c === '\r') { if (c === '\r' && text[i + 1] === '\n') i++; row.push(f); f = ''; if (row.some(x => x.trim() !== '')) rows.push(row); row = []; }
    else f += c;
  }
  row.push(f); if (row.some(x => x.trim() !== '')) rows.push(row);
  return rows;
}
const csvCell = v => { const s = v === null || v === undefined ? '' : String(v); return /[",\n\r]/.test(s) ? '"' + s.replace(/"/g, '""') + '"' : s; };
function downloadCSV(name, header, rows) {
  const text = [header, ...rows].map(r => r.map(csvCell).join(',')).join('\r\n');
  const a = document.createElement('a'); a.href = URL.createObjectURL(new Blob([text], { type: 'text/csv' })); a.download = name; a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 2000);
}

async function whatnotExport(listId, preloaded) {
  const d = preloaded || await rpc('tfd_whatnot_export', { p_list_id: listId });
  const w = d.settings;
  if (!d.rows.length) return toast('Nothing in stock to export for ' + d.list, true);
  const blank = [['type', 'Type'], ['shipping_profile', 'Shipping Profile'], ['offerable', 'Offerable'], ['hazmat', 'Hazmat']].filter(([k]) => !w[k]);
  const m = modal(`<h2>Export for Whatnot</h2><p>${d.rows.length} SKU(s), ${d.rows.reduce((a, r) => a + r.qty, 0)} unit(s) from ${esc(d.list)}.</p>
    <label class="f">Starting price for every item<div class="affix"><span>$</span><input id="xp" type="number" min="0" step="1" value="${((w.start_price_cents ?? 100) / 100).toFixed(2)}" style="width:90px"></div></label>
    <p class="muted small">Goes in the Price column. Default comes from Settings → Whatnot export. Condition is left blank.</p>
    ${blank.length ? `<div class="note warn">These Whatnot columns are blank: <b>${blank.map(b => b[1]).join(', ')}</b>. Fill them in <a href="#settings/whatnot">Settings → Whatnot export</a> or Whatnot may reject the file.</div>` : ''}
    <div class="err" id="xe"></div><div class="actions"><button class="btn primary" id="xg">Download file</button></div>`);
  m.querySelector('#xg').onclick = async () => {
    const pv = Number(m.querySelector('#xp').value);
    if (!(pv >= 0) || m.querySelector('#xp').value === '') return m.querySelector('#xe').textContent = 'Enter a starting price';
    const price = Math.round(pv * 100);
    const header = ['Category', 'Sub Category', 'Title', 'Description', 'Quantity', 'Type', 'Price', 'Shipping Profile', 'Offerable', 'Hazmat', 'Condition', 'Cost Per Item', 'SKU',
      'Image URL 1', 'Image URL 2', 'Image URL 3', 'Image URL 4', 'Image URL 5', 'Image URL 6', 'Image URL 7', 'Image URL 8'];
    const rows = d.rows.map(r => [r.category || w.category, r.subcategory || w.subcategory, r.name || `${r.brand} ${r.model}`,
      [r.brand, r.model, r.color_name || r.color_code, r.lens_size ? r.lens_size + 'mm' : '', r.specs].filter(Boolean).join(' · '),
      r.qty, w.type, dl(price), w.shipping_profile, w.offerable, w.hazmat, '',
      dl(r.cost_cents), r.sku, r.image_url || '', '', '', '', '', '', '', '']);
    m.remove();
    downloadCSV(`Whatnot upload - ${d.list} - ${new Date().toLocaleDateString('en-CA')}.csv`, header, rows);
    await rpc('tfd_export_logged', { p_what: 'Whatnot upload: ' + d.list + ' at $' + (price / 100).toFixed(2), p_rows: rows.length }).catch(() => {});
  };
}

// ================================================================ Lists
async function invLists(el) {
  const [lists, stock] = await Promise.all([rpc('tfd_lists'), rpc('tfd_stock')]);
  el.innerHTML = `<div class="panel"><div class="head"><div><h2>Lists</h2><p class="muted small">Saved views of your stock. A SKU in two lists shares one count. Deleting a list never touches stock.</p></div>
      <button class="btn primary" id="nl">New list</button></div>
    <table><tr><th>Name</th><th>Type</th><th>SKUs</th><th>Units</th><th></th></tr>
    ${lists.map(l => `<tr><td><b>${esc(l.name)}</b>${l.pct ? ` <span class="tag">${l.pct}% of stock</span>` : ''}</td><td>${l.kind === 'manual' ? 'Hand-picked' : 'Rule'}</td><td>${l.count}</td><td>${l.units}</td>
      <td class="row"><button class="btn" data-ex="${l.id}">Export for Whatnot</button><button class="btn" data-ed="${l.id}">Edit</button></td></tr>`).join('') || '<tr><td colspan="5" class="muted">No lists yet.</td></tr>'}</table></div>`;
  $('#nl').onclick = () => listModal(null, stock, () => invLists(el));
  el.querySelectorAll('[data-ed]').forEach(b => b.onclick = () => listModal(lists.find(l => l.id === Number(b.dataset.ed)), stock, () => invLists(el)));
  el.querySelectorAll('[data-ex]').forEach(b => b.onclick = () => whatnotExport(Number(b.dataset.ex)));
}

function listModal(l, stock, done) {
  const v = l || { name: '', kind: 'rule', rule: {}, pct: null, skus: [] };
  const brands = INV.fv.brand || [];
  const ru = v.rule || {};
  const csv = a => (a || []).join(', ');
  const m = modal(`<h2>${l ? 'Edit list' : 'New list'}</h2>
    <div class="grid"><label class="f">Name<input id="ln_" class="inp" value="${esc(v.name)}"></label>
      <label class="f">Type<select id="lk" class="inp"><option value="rule" ${v.kind === 'rule' ? 'selected' : ''}>Rule (updates itself)</option><option value="manual" ${v.kind === 'manual' ? 'selected' : ''}>Hand-picked SKUs</option></select></label>
      <label class="f">% of each SKU's units (blank = all)<input id="lp" class="inp" type="number" min="1" max="100" value="${v.pct ?? ''}"></label></div>
    <div id="lrule"><h3>Rule</h3><p class="muted small">Leave a field blank to include everything. Lists of values are comma-separated.</p>
      <div class="row">${brands.map(b => `<label class="small"><input type="checkbox" data-br="${esc(b)}" ${(ru.brands || []).some(x => x.toLowerCase() === b.toLowerCase()) ? 'checked' : ''}> ${esc(b)}</label>`).join('') || '<span class="muted small">Brands show up here once you receive them in a lot.</span>'}</div>
      <div class="grid" style="margin-top:10px">
        <label class="f">Categories<input id="rc" class="inp" value="${esc(csv(ru.categories))}"></label><label class="f">Subcategories<input id="rsc" class="inp" value="${esc(csv(ru.subcategories))}"></label>
        <label class="f">Suppliers<input id="rsu" class="inp" value="${esc(csv(ru.suppliers))}"></label><label class="f">Lot #s<input id="rre" class="inp" value="${esc(csv(ru.receipts))}"></label>
        <label class="f">Retail from ($)<input id="rr1" class="inp" type="number" step="0.01" value="${dl(ru.retail_min)}"></label><label class="f">Retail to ($)<input id="rr2" class="inp" type="number" step="0.01" value="${dl(ru.retail_max)}"></label>
        <label class="f">On hand at least<input id="rq1" class="inp" type="number" min="0" value="${ru.qty_min ?? ''}"></label><label class="f">On hand at most<input id="rq2" class="inp" type="number" min="0" value="${ru.qty_max ?? ''}"></label></div></div>
    <div id="lman"><h3>SKUs</h3><textarea id="lsk" class="inp" rows="5" style="width:100%" placeholder="One SKU per line, or comma-separated">${esc((v.skus || []).join('\n'))}</textarea>
      <p class="muted small">${stock.length} SKUs in stock. </p></div>
    <div class="err" id="lerr"></div><div class="actions">${l ? '<button class="btn danger" id="ldel">Delete list</button>' : ''}<button class="btn primary" id="lsv">Save list</button></div>`);
  const sync = () => { const r = $('#lk').value === 'rule'; $('#lrule').classList.toggle('hidden', !r); $('#lman').classList.toggle('hidden', r); };
  $('#lk').onchange = sync; sync();
  const split = s => s.split(/[,\n]/).map(x => x.trim()).filter(Boolean);
  m.querySelector('#lsv').onclick = async () => {
    try {
      const kind = $('#lk').value;
      const rule = kind === 'rule' ? Object.fromEntries(Object.entries({
        brands: [...m.querySelectorAll('[data-br]')].filter(x => x.checked).map(x => x.dataset.br), categories: split($('#rc').value), subcategories: split($('#rsc').value),
        suppliers: split($('#rsu').value), receipts: split($('#rre').value), retail_min: dollarsIn($('#rr1').value), retail_max: dollarsIn($('#rr2').value),
        qty_min: intIn($('#rq1').value, 'On hand at least'), qty_max: intIn($('#rq2').value, 'On hand at most') }).filter(([, x]) => x !== null && !(Array.isArray(x) && !x.length))) : {};
      await rpc('tfd_list_save', { p_id: l ? l.id : null, p_name: $('#ln_').value, p_kind: kind, p_rule: rule, p_pct: intIn($('#lp').value, '%'), p_skus: kind === 'manual' ? split($('#lsk').value) : [] });
      m.remove(); toast('Saved'); done();
    } catch (e) { m.querySelector('#lerr').textContent = e.message; }
  };
  if (l) m.querySelector('#ldel').onclick = async () => { if (!confirm('Delete list "' + l.name + '"? Stock is not touched.')) return; try { await rpc('tfd_list_delete', { p_id: l.id }); m.remove(); done(); } catch (e) { toast(e.message, true); } };
}

// ================================================================ Labels (Code 128)
const C128 = ['212222','222122','222221','121223','121322','131222','122213','122312','132212','221213','221312','231212','112232','122132','122231','113222','123122','123221','223211','221132','221231','213212','223112','312131','311222','321122','321221','312212','322112','322211','212123','212321','232121','111323','131123','131321','112313','132113','132311','211313','231113','231311','112133','112331','132131','113123','113321','133121','313121','211331','231131','213113','213311','213131','311123','311321','331121','312113','312311','332111','314111','221411','431111','111224','111422','121124','121421','141122','141221','112214','112412','122114','122411','142112','142211','241211','221114','413111','241112','134111','111242','121142','121241','114212','124112','124211','411212','421112','421211','212141','214121','412121','111143','111341','131141','114113','114311','411113','411311','113141','114131','311141','411131','211412','211214','211232','2331112'];
function code128svg(text, h = 50) {
  const codes = [104]; for (const ch of text) codes.push(ch.charCodeAt(0) - 32);
  codes.push(codes.reduce((a, c, i) => a + c * (i || 1), 0) % 103, 106);
  let x = 10, bars = '';
  for (const c of codes) [...C128[c]].forEach((w, i) => { w = Number(w) * 2; if (i % 2 === 0) bars += `<rect x="${x}" y="0" width="${w}" height="${h}"/>`; x += w; });
  return `<svg xmlns="http://www.w3.org/2000/svg" width="${x + 10}" height="${h}" viewBox="0 0 ${x + 10} ${h}">${bars}</svg>`;
}
function printLabels(items) {
  const labels = items;   // one label per SKU: it goes on the SKU's bag in its bin
  const w = window.open('', '_blank');
  if (!w) return toast('Allow pop-ups to print labels', true);
  w.document.write(`<!doctype html><title>SKU labels</title><style>body{font-family:-apple-system,Arial,sans-serif;margin:16px}.l{display:inline-block;border:1px dashed #bbb;padding:10px 12px;margin:6px;text-align:center;width:240px}
    .s{font:600 18px monospace;margin-top:4px}.n{font-size:11px;color:#333;margin-top:2px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}@media print{.l{border:0}}</style>
    ${labels.map(it => `<div class="l">${code128svg(it.sku)}<div class="s">${esc(it.sku)}</div><div class="n">${esc(it.name || '')}</div></div>`).join('')}
    <script>setTimeout(()=>print(),300)<\/script>`);
  w.document.close();
}


// ---- Lot report: a new-arrivals presentation for the streamer group chat (image, name, floor, MSRP; never cost). Save as PDF from the print dialog.
async function lotReport(id) {
  const w = window.open('', '_blank');
  if (!w) return toast('Allow pop-ups for this site to open the lot report', true);
  w.document.write('<p style="font:16px system-ui;padding:24px">Building the lot report…</p>');
  let d;
  try { d = await rpc('tfd_lot_report', { p_id: id }); } catch (e) { w.close(); return toast(e.message, true); }
  const usd = c => c == null ? '—' : '$' + Math.round(c / 100).toLocaleString();
  const units = d.items.reduce((a, x) => a + x.received, 0);
  const brands = [...new Set(d.items.map(x => x.brand).filter(Boolean))];
  const wn = d.items.some(x => x.floor_whatnot != null);
  const dt = d.received_date ? new Date(d.received_date + 'T12:00').toLocaleDateString([], { month: 'long', day: 'numeric', year: 'numeric' }) : '';
  const slide = (x, i) => `<section class="slide"><div class="img">${x.image_url ? `<img src="${esc(x.image_url)}" alt="">` : '<div class="noimg">No image</div>'}</div>
    <div class="info"><div class="count">${i + 1} / ${d.items.length}</div><div class="brand">${esc(x.brand || '')}</div><h2>${esc(x.name || x.model || '')}</h2>
      <div class="sub">${[x.model, x.color_name || x.color_code, x.lens_size ? x.lens_size + 'mm' : ''].filter(Boolean).map(esc).join(' · ')}</div>
      <div class="nums">${x.cost_pending ? '<div class="floor"><span>NOT IN SHOWS YET</span><b>Floor coming soon</b></div>' : `<div class="floor"><span>FLOOR${wn ? ' · TikTok' : ''}</span><b>${usd(x.floor_tiktok)}</b></div>${wn ? `<div class="floor"><span>FLOOR · Whatnot</span><b>${usd(x.floor_whatnot)}</b></div>` : ''}`}
        <div><span>MSRP</span><b>${x.retail_cents ? usd(x.retail_cents) : '—'}</b></div></div>
      <div class="foot">SKU ${x.sku} · ${x.received} came in</div></div></section>`;
  w.document.open();
  w.document.write(`<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>TheFrameDrop new arrivals ${esc(d.received_date || '')}</title>
<style>
  @page { size: 11in 8.5in; margin: 0; }
  * { box-sizing: border-box; } body { margin: 0; background: #e9ece9; font-family: -apple-system, system-ui, 'Helvetica Neue', Arial, sans-serif; color: #10251c; -webkit-print-color-adjust: exact; print-color-adjust: exact; }
  .bar { position: sticky; top: 0; z-index: 2; display: flex; gap: 12px; align-items: center; padding: 12px 20px; background: #10251c; color: #fff; font-size: 14px; }
  .bar button { font: inherit; font-weight: 600; padding: 8px 16px; border-radius: 8px; border: 0; background: #9fd3a8; color: #10251c; cursor: pointer; }
  .slide { width: 11in; height: 8.5in; margin: 24px auto; background: #fff; display: flex; overflow: hidden; page-break-after: always; break-after: page; box-shadow: 0 2px 12px #0002; }
  .cover { flex-direction: column; justify-content: center; padding: 1in; background: #10251c; color: #fff; }
  .cover .k { letter-spacing: .3em; font-size: 16px; color: #9fd3a8; font-weight: 700; } .cover h1 { font-size: 88px; line-height: 1; margin: 18px 0; letter-spacing: -.02em; }
  .cover .m { font-size: 24px; opacity: .85; } .cover .b { margin-top: 40px; font-size: 18px; opacity: .7; max-width: 8in; line-height: 1.5; }
  .img { flex: 1.25; background: #f4f6f4; display: flex; align-items: center; justify-content: center; padding: .4in; } .img img { max-width: 100%; max-height: 100%; object-fit: contain; }
  .noimg { color: #889; font-size: 20px; }
  .info { flex: 1; padding: .6in .55in; display: flex; flex-direction: column; }
  .count { color: #889; font-size: 14px; letter-spacing: .1em; } .brand { margin-top: 28px; text-transform: uppercase; letter-spacing: .2em; font-weight: 700; color: #2f7a4b; font-size: 16px; }
  h2 { font-size: 40px; line-height: 1.1; margin: 10px 0 8px; } .sub { color: #556; font-size: 17px; }
  .nums { margin-top: auto; display: grid; gap: 18px; } .nums span { display: block; font-size: 13px; letter-spacing: .15em; color: #667; font-weight: 600; } .nums b { font-size: 36px; }
  .floor b { font-size: 64px; color: #10251c; } .foot { margin-top: 26px; color: #889; font-size: 14px; }
  @media print { body { background: #fff; } .bar { display: none; } .slide { margin: 0; box-shadow: none; } }
  @media screen and (max-width: 11.5in) { .slide { transform-origin: top left; } }
</style></head><body>
<div class="bar"><b>Lot report</b><span style="opacity:.75">${d.items.length} style${d.items.length === 1 ? "" : "s"} · ${units} units. Click Save as PDF, then pick "Save as PDF" as the printer.</span><span style="flex:1"></span><button onclick="window.print()">Save as PDF</button></div>
<section class="slide cover"><div class="k">THEFRAMEDROP · NEW ARRIVALS</div><h1>Just landed</h1><div class="m">${esc(dt)} · ${d.items.length} style${d.items.length === 1 ? "" : "s"} · ${units} unit${units === 1 ? "" : "s"}</div>
  <div class="b">${brands.map(esc).join(' · ')}</div><div class="b" style="margin-top:auto;font-size:15px">Floor = lowest price each frame can go for. Don't run below it.</div></section>
${d.items.map(slide).join('')}
</body></html>`);
  w.document.close();
}


// ================================================================ Platforms: each SKU's units are Whatnot's, TikTok's or Unassigned
const PLAT = { q: '', only: false, lot: '', sup: '', brand: '' };
const PLATS = [['whatnot', 'Whatnot'], ['tiktok', 'TikTok'], ['unassigned', 'Unassigned']];
const extraSel = (id, v) => `<select id="${id}" class="inp">${PLATS.map(([k, l]) => `<option value="${k}" ${k === v ? 'selected' : ''}>${l}</option>`).join('')}</select>`;
// lowering a platform that a live Whatnot listings show listed: Whatnot only reports those sales after the show, so lower it there first
const liveRisk = warns => new Promise(res => {
  const pn = p => p === 'whatnot' ? 'Whatnot' : 'TikTok';
  const m = modal(`<h2>Lower it on Whatnot first</h2><p>A live listings show listed these. Whatnot only tells the app what sold after the show,
    so lower the quantity on Whatnot <b>before</b> taking units off here, or the same unit could sell twice.</p>
    <table><tr><th>SKU</th><th>Product</th><th>Listed</th><th>Change</th></tr>${warns.map(x => `<tr><td class="mono">${x.sku}</td><td>${esc(x.name || '')}</td><td>${x.listed}</td><td>${pn(x.platform)} ${x.from} → ${x.to}</td></tr>`).join('')}</table>
    <div class="actions"><button class="btn primary" id="ry">I lowered it on Whatnot. Go ahead</button></div>`);
  const close = m.onclick; m.onclick = e => { close(e); if (!m.isConnected) res(false); };
  m.querySelector('#ry').onclick = () => { m.remove(); res(true); };
});
async function invPlatforms(el) {
  const [d, rules] = await Promise.all([rpc('tfd_split_data'), rpc('tfd_split_rules')]);
  if (!stillOn('inventory')) return;
  const pc = d.pct, anyLive = d.live.whatnot || d.live.tiktok;
  const tot = k => d.rows.reduce((a, r) => a + Number(r[k]), 0);
  const liveTag = p => d.live[p] ? ' <span class="tag live">live</span>' : '';
  el.innerHTML = `<div class="panel"><h2 style="margin-top:0">Platform split</h2>
      <p class="muted small">Each unit belongs to Whatnot, TikTok or Unassigned. A show only runs its platform's units, so one platform's sales never touch the other's.
        Sales leave a platform when its show is finalized. New lots split by these %s automatically. Units that don't split evenly (a 1-of, the odd unit) go to <b>${esc(PLATS.find(p => p[0] === d.extra_to)?.[1] || d.extra_to)}</b> (Settings → Inventory; each lot can choose its own).</p>
      <div class="row wrap"><label class="f">Whatnot<div class="affix"><input id="pw" type="number" min="0" max="100" style="width:70px" value="${pc.whatnot_pct}"><span>%</span></div></label>
        <label class="f">TikTok<div class="affix"><input id="pt" type="number" min="0" max="100" style="width:70px" value="${pc.tiktok_pct}"><span>%</span></div></label>
        <div class="f"><span class="muted small">Unassigned</span><b id="pu" style="padding:8px 0"></b></div>
        <button class="btn primary" id="pupd">Update</button></div>
      ${anyLive ? `<div class="note warn small">${d.live.whatnot ? 'Whatnot' : ''}${d.live.whatnot && d.live.tiktok ? ' and ' : ''}${d.live.tiktok ? 'TikTok' : ''} ${d.live.whatnot && d.live.tiktok ? 'are' : 'is'} live. You can still add and move units; units the show is holding never move.
        ${d.live.whatnot ? 'On a Whatnot listings show, change the quantity on Whatnot too (lower it there <b>before</b> taking units off here; re-export or raise it there after adding).' : ''}</div>` : ''}
      <div class="grid stats" style="margin-top:12px">
        <div class="panel"><div class="muted small">Whatnot${liveTag('whatnot')}</div><b class="big">${num(tot('whatnot'), 0)}</b></div>
        <div class="panel"><div class="muted small">TikTok${liveTag('tiktok')}</div><b class="big">${num(tot('tiktok'), 0)}</b></div>
        <div class="panel"><div class="muted small">Unassigned</div><b class="big">${num(tot('unassigned'), 0)}</b><div class="muted small">${d.rows.filter(r => r.unassigned > 0).length} SKU(s)</div></div></div></div>
    <div class="panel"><h2 style="margin-top:0">Brand rules</h2>
      <p class="muted small">A brand can have its own split, e.g. Ferragamo all TikTok. New lots and Update follow these instead of the %s above (a lot's own "Send this lot to" choice wins over both). Stock already placed doesn't move until you press Update or move it.</p>
      <table id="rtbl"><tr><th>Brand</th><th>Whatnot</th><th>TikTok</th><th>Unassigned</th><th>SKUs</th><th></th></tr>
        ${rules.map(r => `<tr data-b="${esc(r.brand)}"><td><b>${esc(r.brand)}</b></td><td><div class="affix"><input class="inp rw" type="number" min="0" max="100" style="width:60px" value="${r.whatnot_pct}"><span>%</span></div></td>
          <td><div class="affix"><input class="inp rt" type="number" min="0" max="100" style="width:60px" value="${r.tiktok_pct}"><span>%</span></div></td><td class="ru">${100 - r.whatnot_pct - r.tiktok_pct}%</td><td>${r.skus}</td>
          <td><button class="btn sm primary rsv">Save</button> <button class="btn sm rdel">Remove</button></td></tr>`).join('')}
        <tr><td><input id="rnb" class="inp" list="rbl" placeholder="Brand" style="width:160px"><datalist id="rbl">${[...new Set(d.rows.map(r => r.brand).filter(Boolean))].sort().map(b => `<option value="${esc(b)}">`).join('')}</datalist></td>
          <td><div class="affix"><input id="rnw" class="inp" type="number" min="0" max="100" style="width:60px" value="0"><span>%</span></div></td>
          <td><div class="affix"><input id="rnt" class="inp" type="number" min="0" max="100" style="width:60px" value="100"><span>%</span></div></td><td></td><td></td>
          <td><button class="btn sm primary" id="radd">Add rule</button></td></tr></table></div>
    <div class="panel"><div class="head"><div class="row wrap"><input id="pq" class="inp" placeholder="Search SKU, name, brand, UPC" value="${esc(PLAT.q)}" style="width:240px">
        <select id="plot" class="inp"><option value="">All lots</option>${d.lots.map(l => `<option value="${l.id}" ${String(l.id) === PLAT.lot ? 'selected' : ''}>${esc(l.name || 'Lot ' + l.id)}</option>`).join('')}</select>
        <select id="psup" class="inp"><option value="">All suppliers</option>${[...new Set(d.lots.map(l => l.supplier).filter(Boolean))].sort().map(x => `<option ${x === PLAT.sup ? 'selected' : ''}>${esc(x)}</option>`).join('')}</select>
        <select id="pbr" class="inp"><option value="">All brands</option>${[...new Set(d.rows.map(r => r.brand).filter(Boolean))].sort().map(x => `<option ${x === PLAT.brand ? 'selected' : ''}>${esc(x)}</option>`).join('')}</select>
        <label class="row" style="gap:6px"><input type="checkbox" id="ponly" ${PLAT.only ? 'checked' : ''}> Unassigned only</label></div>
        <div class="row"><button class="btn primary" id="pmv" disabled>Move selected…</button><button class="btn" id="aw" disabled>Unassigned → Whatnot</button><button class="btn" id="at" disabled>Unassigned → TikTok</button></div></div>
      <div style="overflow-x:auto"><table id="ptbl"></table></div>
      <p class="muted small" style="margin-bottom:0">Type new Whatnot / TikTok counts on a row and click Save. "Holding" = units in shows not finalized yet; they stay with that platform.</p></div>`;
  const showU = () => { const w = Number($('#pw').value) || 0, t = Number($('#pt').value) || 0; $('#pu').textContent = (100 - w - t) + '%'; $('#pu').style.color = w + t > 100 ? 'var(--bad)' : ''; };
  $('#pw').oninput = showU; $('#pt').oninput = showU; showU();
  const draw = () => {
    const q = PLAT.q.toLowerCase();
    const rows = d.rows.filter(r => (!PLAT.only || r.unassigned > 0) && (!q || [r.sku, r.name, r.brand, r.model, r.upc].some(x => String(x || '').toLowerCase().includes(q)))
      && (!PLAT.lot || (r.lots || {})[PLAT.lot] != null) && (!PLAT.sup || (r.suppliers || []).includes(PLAT.sup)) && (!PLAT.brand || r.brand === PLAT.brand));
    $('#ptbl').innerHTML = `<tr><th><input type="checkbox" id="pall"></th><th>SKU</th><th>Product</th><th>On hand</th><th>Whatnot</th><th>TikTok</th><th>Unassigned</th><th></th></tr>
      ${rows.map(r => `<tr data-k="${r.sku}"><td><input type="checkbox" class="psel" value="${r.sku}"></td><td class="mono">${r.sku}</td>
        <td><b>${esc(r.name || [r.brand, r.model].filter(Boolean).join(' '))}</b><div class="muted small">${esc([r.brand, r.color_name].filter(Boolean).join(' · '))}</div></td>
        <td>${r.on_hand}${PLAT.lot ? `<div class="muted small">${(r.lots || {})[PLAT.lot] || 0} left from this lot</div>` : ''}</td>
        <td><input class="inp pw" type="number" min="0" style="width:70px" value="${r.whatnot}">${r.held_whatnot ? `<div class="muted small">holding ${r.held_whatnot}</div>` : ''}</td>
        <td><input class="inp pt" type="number" min="0" style="width:70px" value="${r.tiktok}">${r.held_tiktok ? `<div class="muted small">holding ${r.held_tiktok}</div>` : ''}</td>
        <td class="pun">${r.unassigned > 0 ? `<b style="color:var(--warn)">${r.unassigned}</b>` : r.unassigned}</td><td><button class="btn sm primary hidden psv">Save</button></td></tr>`).join('')
        || `<tr><td colspan="8" class="muted">${d.rows.length ? 'Nothing matches.' : 'No stock yet. Confirm a lot and it splits here automatically.'}</td></tr>`}`;
    $('#ptbl').querySelectorAll('tr[data-k]').forEach(tr => {
      const r = d.rows.find(x => x.sku === tr.dataset.k), w = tr.querySelector('.pw'), t = tr.querySelector('.pt'), b = tr.querySelector('.psv');
      const ch = () => { const u = r.on_hand - (Number(w.value) || 0) - (Number(t.value) || 0); tr.querySelector('.pun').innerHTML = u < 0 ? `<b style="color:var(--bad)">${u}</b>` : u;
        b.classList.toggle('hidden', Number(w.value) === r.whatnot && Number(t.value) === r.tiktok); };
      w.oninput = ch; t.oninput = ch;
      b.onclick = async () => { try {
        const args = { p_sku: r.sku, p_whatnot: Number(w.value) || 0, p_tiktok: Number(t.value) || 0, p_reason: null };
        let x = await rpc('tfd_split_set', args);
        if (x.needs_confirm) { if (!await liveRisk(x.warnings)) return; x = await rpc('tfd_split_set', { ...args, p_confirm: true }); }
        Object.assign(r, x); toast('Saved ' + r.sku); draw(); bindSel(); } catch (e) { toast(e.message, true); } };
    });
    bindSel();
  };
  const sel = () => [...el.querySelectorAll('.psel:checked')].map(c => c.value);
  const bindSel = () => {
    const upd = () => { const n = sel().length; $('#aw').disabled = !n; $('#at').disabled = !n; $('#pmv').disabled = !n; $('#pmv').textContent = `Move selected${n ? ` (${n})` : ''}…`;
      $('#aw').textContent = `Unassigned → Whatnot${n ? ` (${n})` : ''}`; $('#at').textContent = `Unassigned → TikTok${n ? ` (${n})` : ''}`; };
    el.querySelectorAll('.psel').forEach(c => c.onchange = upd);
    if ($('#pall')) $('#pall').onchange = () => { el.querySelectorAll('.psel').forEach(c => c.checked = $('#pall').checked); upd(); };
    upd();
  };
  const assign = async p => { try { const x = await rpc('tfd_split_assign', { p_skus: sel(), p_platform: p }); toast(`${x.units} unit(s) of ${x.skus} SKU(s) → ${p === 'whatnot' ? 'Whatnot' : 'TikTok'}`); invPlatforms(el); } catch (e) { toast(e.message, true); } };
  $('#aw').onclick = () => assign('whatnot'); $('#at').onclick = () => assign('tiktok');
  $('#pq').oninput = () => { PLAT.q = $('#pq').value; draw(); };
  $('#ponly').onchange = () => { PLAT.only = $('#ponly').checked; draw(); };
  $('#plot').onchange = () => { PLAT.lot = $('#plot').value; draw(); };
  const ruleSave = async (b, w, t) => { try { await rpc('tfd_split_rule_set', { p_brand: b, p_whatnot_pct: w, p_tiktok_pct: t, p_reason: null }); toast(w === null ? 'Rule removed' : 'Rule saved: ' + b); invPlatforms(el); } catch (e) { toast(e.message, true); } };
  el.querySelectorAll('#rtbl tr[data-b]').forEach(tr => {
    const w = tr.querySelector('.rw'), t = tr.querySelector('.rt');
    const ch = () => { tr.querySelector('.ru').textContent = (100 - (Number(w.value) || 0) - (Number(t.value) || 0)) + '%'; }; w.oninput = ch; t.oninput = ch;
    tr.querySelector('.rsv').onclick = () => ruleSave(tr.dataset.b, Number(w.value) || 0, Number(t.value) || 0);
    tr.querySelector('.rdel').onclick = () => ruleSave(tr.dataset.b, null, null);
  });
  $('#radd').onclick = () => { const b = $('#rnb').value.trim(); if (!b) return toast('Enter a brand', true); ruleSave(b, Number($('#rnw').value) || 0, Number($('#rnt').value) || 0); };
  $('#psup').onchange = () => { PLAT.sup = $('#psup').value; draw(); };
  $('#pbr').onchange = () => { PLAT.brand = $('#pbr').value; draw(); };
  $('#pmv').onclick = () => {
    const skus = sel(), lot = d.lots.find(l => String(l.id) === PLAT.lot);
    const m = modal(`<h2>Move ${skus.length} SKU(s)</h2><p class="muted small">Units a show is holding never move. Each SKU moves what it has; anything short is listed after.</p>
      <div class="grid"><label class="f">To${extraSel('mto', 'whatnot')}</label>
        <label class="f">From<select id="mfr" class="inp"><option value="any">Anywhere else (Unassigned first)</option>${PLATS.map(([k, l]) => `<option value="${k}">${l}</option>`).join('')}</select></label>
        <label class="f">How many<select id="mmd" class="inp"><option value="all">All of them</option><option value="n">A number per SKU</option><option value="pct">A % of each SKU's units</option>
          ${lot ? `<option value="lot">This lot's units (${esc(lot.name || 'Lot ' + lot.id)})</option>` : ''}</select></label>
        <label class="f hidden" id="mnw">Number<input id="mn" class="inp" type="number" min="1" style="width:90px"></label></div>
      <div class="err" id="me"></div><div class="actions"><button class="btn primary" id="my">Move</button></div>`);
    const mm = m.querySelector('#mmd');
    mm.onchange = () => { m.querySelector('#mnw').classList.toggle('hidden', !['n', 'pct'].includes(mm.value)); m.querySelector('#mnw').firstChild.textContent = mm.value === 'pct' ? '%' : 'Units per SKU'; };
    m.querySelector('#my').onclick = async () => {
      const args = { p_skus: skus, p_to: m.querySelector('#mto').value, p_from: m.querySelector('#mfr').value, p_mode: mm.value,
        p_n: ['n', 'pct'].includes(mm.value) ? Number(m.querySelector('#mn').value) || null : null, p_receipt: mm.value === 'lot' ? lot.id : null, p_reason: null };
      try {
        let x = await rpc('tfd_split_move', args);
        if (x.needs_confirm) { m.remove(); if (!await liveRisk(x.warnings)) return; x = await rpc('tfd_split_move', { ...args, p_confirm: true }); } else m.remove();
        toast(`Moved ${x.units} unit(s) of ${x.skus} SKU(s)${x.short.length ? ` · ${x.short.length} SKU(s) didn't have enough` : ''}`);
        if (x.short.length) modal(`<h2>Some SKUs didn't have enough</h2><table><tr><th>SKU</th><th>Asked</th><th>Moved</th></tr>${x.short.map(z => `<tr><td class="mono">${z.sku}</td><td>${z.wanted}</td><td>${z.moved}</td></tr>`).join('')}</table>`);
        invPlatforms(el);
      } catch (e) { m.querySelector('#me').textContent = e.message; }
    };
  };
  $('#pupd').onclick = () => {
    const w = Number($('#pw').value), t = Number($('#pt').value);
    const m = modal(`<h2>Update to Whatnot ${w}% / TikTok ${t}%?</h2><p>Every SKU is re-split from what's on hand now. Units held by shows that aren't finalized stay with their platform.
      Your manual moves are replaced.${anyLive ? ' A show is live: this is allowed, and its held units stay put.' : ''}</p>
      ${rules.length ? `<label class="row" style="gap:6px;margin:8px 0"><input type="checkbox" id="urul" checked> Follow brand rules (${rules.map(r => esc(r.brand)).join(', ')})</label>` : ''}
      <label class="f">Units that don't split evenly go to${extraSel('uex', d.extra_to)}<span class="muted small">Default from Settings → Inventory. This choice is for this update only.</span></label><div class="err" id="ue"></div>
      <div class="actions"><button class="btn primary" id="uy">Update</button></div>`);
    m.querySelector('#uy').onclick = async () => { try {
      const args = { p_whatnot_pct: w, p_tiktok_pct: t, p_reason: null, p_extra_to: m.querySelector('#uex').value, p_rules: m.querySelector('#urul') ? m.querySelector('#urul').checked : true };
      let x = await rpc('tfd_split_update', args);
      if (x.needs_confirm) { m.remove(); if (!await liveRisk(x.warnings)) return; x = await rpc('tfd_split_update', { ...args, p_confirm: true }); } else m.remove();
      toast(`Updated: ${x.changed} SKU(s) changed, ${x.unassigned_skus} with units in Unassigned`); invPlatforms(el); } catch (e) { m.querySelector('#ue').textContent = e.message; } };
  };
  draw();
}
