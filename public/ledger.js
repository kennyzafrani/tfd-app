'use strict';
// Ledger (admins): real money in and out, plus tracking-only refund lines from returns. Cash + inventory value = where we stand.
// Returns are logged here too: find the order, restock or defective.

const LCATS = { in: ['Platform payout', 'Other money in'], out: ['Inventory', 'Payroll', 'Shipping & supplies', 'Software', 'Ads', 'Equipment', 'Other expense'] };
const LED = { preset: 'thismonth', from: '', to: '' };
try { const v = JSON.parse(localStorage.getItem('tfd_led_range')); if (v && v.preset) Object.assign(LED, v); } catch {}
const ledYmd = d => `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
function ledRange() {
  const t = new Date();
  switch (LED.preset) {
    case 'thismonth': return [ledYmd(new Date(t.getFullYear(), t.getMonth(), 1)), ledYmd(new Date(t.getFullYear(), t.getMonth() + 1, 0))];
    case 'lastmonth': return [ledYmd(new Date(t.getFullYear(), t.getMonth() - 1, 1)), ledYmd(new Date(t.getFullYear(), t.getMonth(), 0))];
    case 'thisyear': return [`${t.getFullYear()}-01-01`, `${t.getFullYear()}-12-31`];
    case 'all': return [null, null];
    default: return [LED.from || null, LED.to || null];
  }
}
const ledDate = d => new Date(d + 'T12:00').toLocaleDateString([], { month: 'short', day: 'numeric', year: 'numeric' });

async function renderLedger() {
  const main = $('#main');
  if (!['admin', 'claude'].includes(S.state.me.role)) { main.innerHTML = '<div class="panel"><h1>Ledger</h1><p class="muted">Admins only.</p></div>'; return; }
  const [from, to] = ledRange();
  let d;
  try { d = await rpc('tfd_ledger', { p_from: from, p_to: to }); } catch (e) { main.innerHTML = `<div class="note bad">${esc(e.message)}</div>`; return; }
  if (!stillOn('ledger')) return;
  const P = d.period, net = Number(P.in_cents) - Number(P.out_cents);
  const tile = (l, v, sub, color) => `<div class="panel tile"><div class="muted small">${l}</div><b class="big" style="${color ? 'color:' + color : ''}">${v}</b>${sub ? `<div class="muted small">${sub}</div>` : ''}</div>`;
  main.innerHTML = `<div class="head"><div><h1>Ledger</h1><p class="muted small">Every dollar in and out of the business. Refund lines are for tracking: the platform already took them out of its payout.</p></div>
      <div class="row wrap"><button class="btn" id="lret">Log a return</button><button class="btn" id="lexp">Export CSV</button><button class="btn primary" id="ladd">Add entry</button></div></div>
    <div class="grid stats">
      ${tile('Cash', money(d.cash_cents), 'all money in − all money out, to date', Number(d.cash_cents) < 0 ? 'var(--bad)' : '')}
      ${tile('Inventory value', money(d.inventory_cents), 'what\'s on the shelf, at cost')}
      ${tile('Where we stand', money(d.stand_cents), 'cash + inventory value', Number(d.stand_cents) < 0 ? 'var(--bad)' : 'var(--ok)')}</div>
    <div class="panel"><div class="row wrap">
      <select id="lp" class="inp">${[['thismonth', 'This month'], ['lastmonth', 'Last month'], ['thisyear', 'This year'], ['all', 'All time'], ['custom', 'Custom dates']].map(([k, l]) => `<option value="${k}" ${LED.preset === k ? 'selected' : ''}>${l}</option>`).join('')}</select>
      ${LED.preset === 'custom' ? `<input type="date" id="lf" class="inp" value="${esc(LED.from)}"><span class="muted">to</span><input type="date" id="lt" class="inp" value="${esc(LED.to)}">` : ''}</div>
      <div class="grid stats" style="margin-top:12px">
        ${tile('Money in', money(P.in_cents))}${tile('Money out', money(P.out_cents))}${tile('Net', money(net), null, net < 0 ? 'var(--bad)' : '')}
        ${tile('Refunds', money(P.refund_cents), `${P.refunds} return(s), tracking only`)}</div>
      ${Object.keys(P.by_category).length ? `<p class="small" style="margin-bottom:0">${Object.entries(P.by_category).sort((a, b) => b[1] - a[1]).map(([k, v]) => `${esc(k)} <b>${money(v)}</b>`).join(' · ')}</p>` : ''}</div>
    <div class="panel" style="overflow-x:auto"><table><tr><th>Date</th><th>Category</th><th>What</th><th style="text-align:right">In</th><th style="text-align:right">Out</th><th></th></tr>
      ${d.entries.map(e => `<tr><td>${ledDate(e.date)}</td><td>${esc(e.category)}</td><td class="small">${esc(e.description || '')}${e.edited_by ? ' <span class="muted">(edited)</span>' : ''}</td>
        <td style="text-align:right">${e.direction === 'in' ? `<b style="color:var(--ok)">+${money(e.amount_cents)}</b>` : ''}</td>
        <td style="text-align:right">${e.direction === 'out' ? `−${money(e.amount_cents)}` : e.direction === 'track' ? `<span class="muted">${money(e.amount_cents)} <span class="tag off">tracking</span></span>` : ''}</td>
        <td>${e.source === 'manual' ? `<button class="btn sm" data-le="${e.id}">Edit</button>` : `<button class="btn sm" data-ru="${e.return_id}">Undo return</button>`}</td></tr>`).join('')
        || '<tr><td colspan="6" class="muted">No entries in these dates.</td></tr>'}</table></div>`;
  $('#lp').onchange = () => { const [f, t] = ledRange(); LED.preset = $('#lp').value; if (LED.preset === 'custom') { LED.from = f || ''; LED.to = t || ''; } try { localStorage.setItem('tfd_led_range', JSON.stringify(LED)); } catch {} renderLedger(); };
  if ($('#lf')) { $('#lf').onchange = () => { LED.from = $('#lf').value; try { localStorage.setItem('tfd_led_range', JSON.stringify(LED)); } catch {} renderLedger(); };
    $('#lt').onchange = () => { LED.to = $('#lt').value; try { localStorage.setItem('tfd_led_range', JSON.stringify(LED)); } catch {} renderLedger(); }; }
  $('#ladd').onclick = () => ledEntry(null);
  main.querySelectorAll('[data-le]').forEach(b => b.onclick = () => ledEntry(d.entries.find(e => e.id === Number(b.dataset.le))));
  main.querySelectorAll('[data-ru]').forEach(b => b.onclick = () => {
    const m = modal(`<h2>Undo this return?</h2><p>A restocked unit comes back out of stock and the refund line is removed.</p><label class="f">Reason<input id="ur" class="inp"></label><div class="err" id="ue"></div>
      <div class="actions"><button class="btn danger" id="uy">Undo return</button></div>`);
    m.querySelector('#uy').onclick = async () => { try { await rpc('tfd_return_undo', { p_id: Number(b.dataset.ru), p_reason: m.querySelector('#ur').value }); m.remove(); toast('Return undone'); renderLedger(); } catch (e) { m.querySelector('#ue').textContent = e.message; } };
  });
  $('#lret').onclick = logReturn;
  $('#lexp').onclick = () => downloadCSV(`TFD ledger ${from || 'start'} to ${to || 'today'}.csv`, ['Date', 'Category', 'Description', 'In', 'Out', 'Refund (tracking)'],
    d.entries.map(e => [e.date, e.category, e.description || '', e.direction === 'in' ? dl(e.amount_cents) : '', e.direction === 'out' ? dl(e.amount_cents) : '', e.direction === 'track' ? dl(e.amount_cents) : '']));
}

function ledEntry(e) {
  let dir = e ? e.direction : 'out';
  const m = modal(`<h2>${e ? 'Edit entry' : 'Add entry'}</h2>
    <div class="seg" id="ld">${[['out', 'Money out'], ['in', 'Money in']].map(([k, l]) => `<button data-v="${k}">${l}</button>`).join('')}</div>
    <div class="grid" style="margin-top:12px"><label class="f">Date<input type="date" id="ldt" class="inp" value="${e ? e.date : ledYmd(new Date())}"></label>
      <label class="f">Amount ($)<input id="lam" class="inp" inputmode="decimal" value="${e ? dl(e.amount_cents) : ''}" placeholder="e.g. 340.00"></label>
      <label class="f">Category<select id="lc" class="inp"></select></label></div>
    <label class="f">What it was<input id="lds" class="inp" value="${esc(e ? e.description || '' : '')}" placeholder="e.g. TikTok payout, mailers on the card"></label>
    <p class="muted small">Card purchases go in as money out when they happen. Don't enter the card bill payment, or it counts twice.</p>
    <div class="err" id="le"></div><div class="actions" style="justify-content:space-between">${e ? '<button class="btn danger" id="ldel">Remove</button>' : '<span></span>'}<button class="btn primary" id="lsv">Save</button></div>`);
  const draw = () => { m.querySelectorAll('#ld button').forEach(b => b.classList.toggle('on', b.dataset.v === dir));
    const cur = m.querySelector('#lc').value || (e && e.category);
    m.querySelector('#lc').innerHTML = LCATS[dir].map(c => `<option ${c === cur ? 'selected' : ''}>${esc(c)}</option>`).join(''); };
  m.querySelectorAll('#ld button').forEach(b => b.onclick = () => { dir = b.dataset.v; m.querySelector('#lc').value = ''; draw(); });
  draw();
  m.querySelector('#lsv').onclick = async () => {
    try { const c = dollarsIn(m.querySelector('#lam').value); if (!c) throw new Error('Enter an amount');
      await rpc('tfd_ledger_save', { p_id: e ? e.id : null, p_date: m.querySelector('#ldt').value || null, p_category: m.querySelector('#lc').value, p_amount_cents: c, p_description: m.querySelector('#lds').value });
      m.remove(); toast('Saved'); renderLedger(); } catch (x) { m.querySelector('#le').textContent = x.message; }
  };
  if (e) m.querySelector('#ldel').onclick = async () => {
    const r = prompt('Reason for removing this entry?'); if (!r) return;
    try { await rpc('tfd_ledger_delete', { p_id: e.id, p_reason: r }); m.remove(); toast('Removed'); renderLedger(); } catch (x) { m.querySelector('#le').textContent = x.message; }
  };
}

function logReturn() {
  const m = modal(`<h2>Log a return</h2><p class="muted small">Full refund; the platform gives its fee back. The streamer's commission doesn't change.</p>
    <div class="row"><input id="rq" class="inp" placeholder="Order #, buyer, tracking or SKU" style="flex:1"><button class="btn" id="rgo">Find</button></div>
    <div id="rres" style="margin-top:10px"></div><div class="err" id="rerr"></div>`);
  const find = async () => {
    try {
      const rows = await rpc('tfd_return_lookup', { p_q: m.querySelector('#rq').value });
      m.querySelector('#rerr').textContent = '';
      m.querySelector('#rres').innerHTML = rows.length ? `<table><tr><th>Order</th><th>Item</th><th>Buyer</th><th>Sale</th><th></th></tr>${rows.map(r => `<tr>
          <td class="small"><b>${esc(r.order_id || '—')}</b><div class="muted">${esc(r.show)} · ${esc(r.pull)}</div></td><td class="small">${esc(r.name || r.sku)}<div class="muted mono">${r.sku}</div></td>
          <td class="small">${esc(r.ship_name || r.buyer || '')}</td><td>${money(r.sale_cents)}</td>
          <td>${r.returned ? '<span class="tag off">returned</span>' : !r.packed ? '<span class="tag off">not shipped</span>' : `<button class="btn sm primary" data-pick="${r.id}">Return</button>`}</td></tr>`).join('')}</table>`
        : '<p class="muted small">No finalized order matches.</p>';
      m.querySelectorAll('[data-pick]').forEach(b => b.onclick = () => {
        const r = rows.find(x => x.id === Number(b.dataset.pick));
        m.querySelector('#rres').innerHTML = `<div class="panel"><b>${esc(r.name || r.sku)}</b> · order ${esc(r.order_id || '—')} · ${esc(r.ship_name || r.buyer || '')}
            <div class="small">Refund ${money(r.sale_cents)} · platform fee back ${money(r.fee_cents || 0)}</div></div>
          <div class="seg" id="rdisp"><button data-v="restock">Restock (back in inventory)</button><button data-v="defective">Defective (can't sell)</button></div>
          <p class="muted small" id="rhelp">Pick one.</p><label class="f">Note (optional)<input id="rn" class="inp"></label>
          <div class="actions"><button class="btn primary" id="ry" disabled>Log return</button></div>`;
        let disp = null;
        m.querySelectorAll('#rdisp button').forEach(x => x.onclick = () => { disp = x.dataset.v; m.querySelectorAll('#rdisp button').forEach(y => y.classList.toggle('on', y === x));
          m.querySelector('#rhelp').textContent = disp === 'restock' ? 'The unit goes back in stock at its original cost, back on the platform it was sold on (Inventory → Platforms).' : 'The unit doesn\'t come back; its cost is written off.';
          m.querySelector('#ry').disabled = false; });
        m.querySelector('#ry').onclick = async () => {
          try { const x = await rpc('tfd_return_create', { p_order: r.id, p_disposition: disp, p_note: m.querySelector('#rn').value });
            m.remove(); toast(`Return logged: ${money(x.refund_cents)} refunded`); if (stillOn('ledger')) renderLedger(); } catch (e) { m.querySelector('#rerr').textContent = e.message; }
        };
      });
    } catch (e) { m.querySelector('#rerr').textContent = e.message; }
  };
  m.querySelector('#rgo').onclick = find; m.querySelector('#rq').onkeydown = e => { if (e.key === 'Enter') find(); };
  m.querySelector('#rq').focus();
}
