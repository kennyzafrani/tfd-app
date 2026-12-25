'use strict';
// Ledger (admins): every dollar in and out, per account (Bank, Whatnot balance, Business card), each line with a source tag.
// A Whatnot payout is a Transfer (out of Whatnot balance, into Bank): cash moves, nothing is earned twice.
// Statements come in by CSV import (tag rules sort them; anything unclear is "Needs review"). Returns are logged here too.

const LCAT_GROUPS = [
  ['Income', ['Sales', 'Platform payout', 'Other money in']],
  ['Expense', ['Inventory', 'Payroll', 'Platform fees', 'Shipping labels', 'Shipping & supplies', 'Software', 'Ads', 'Equipment', 'Bank fees', 'Other expense']],
  ['Not profit', ['Owner money in', 'Owner money out', 'Opening balance', 'Needs review']]];
const LTAGS = ['Whatnot', 'TikTok', 'Gusto', 'Zelle', 'Supplies', 'Supplier', 'Bank', 'Card'];
const LED = { preset: 'thismonth', from: '', to: '', account: '', tag: '', review: false };
try { const v = JSON.parse(localStorage.getItem('tfd_led_range')); if (v && v.preset) Object.assign(LED, { preset: v.preset, from: v.from || '', to: v.to || '' }); } catch {}
const ledSaveRange = () => { try { localStorage.setItem('tfd_led_range', JSON.stringify({ preset: LED.preset, from: LED.from, to: LED.to })); } catch {} };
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
// signed dollars ("-12.50", "(12.50)", "$1,234") → cents; null if blank
function ledCents(v) {
  let s = String(v ?? '').trim(); if (s === '') return null;
  let neg = false; if (/^\(.*\)$/.test(s)) { neg = true; s = s.slice(1, -1); }
  s = s.replace(/[$,\s]/g, ''); if (s.startsWith('-')) { neg = !neg; s = s.slice(1); } else if (s.startsWith('+')) s = s.slice(1);
  if (!/^\d*\.?\d+$/.test(s)) throw new Error('"' + v + '" isn\'t a dollar amount');
  return Math.round(Number(s) * 100) * (neg ? -1 : 1);
}
// statement dates: 2026-12-08, 12/08/2026, 12/8/26, with or without a time after
function ledParseDate(v) {
  const s = String(v ?? '').trim(); let m;
  if ((m = s.match(/^(\d{4})-(\d{1,2})-(\d{1,2})/))) return `${m[1]}-${m[2].padStart(2, '0')}-${m[3].padStart(2, '0')}`;
  if ((m = s.match(/^(\d{1,2})\/(\d{1,2})\/(\d{2,4})/))) { const y = m[3].length === 2 ? '20' + m[3] : m[3]; return `${y}-${m[1].padStart(2, '0')}-${m[2].padStart(2, '0')}`; }
  const d = new Date(s); return s && !Number.isNaN(d.getTime()) ? ledYmd(d) : null;
}
const ledCatOptions = cur => LCAT_GROUPS.map(([g, cs]) => `<optgroup label="${g}">${cs.map(c => `<option ${c === cur ? 'selected' : ''}>${esc(c)}</option>`).join('')}</optgroup>`).join('');

async function renderLedger() {
  const main = $('#main');
  if (!['admin', 'claude'].includes(S.state.me.role)) { main.innerHTML = '<div class="panel"><h1>Ledger</h1><p class="muted">Admins only.</p></div>'; return; }
  const [from, to] = ledRange();
  let d;
  try { d = await rpc('tfd_ledger_view', { p_from: from, p_to: to, p_account: LED.account ? Number(LED.account) : null, p_tag: LED.tag || null }); }
  catch (e) { main.innerHTML = `<div class="note bad">${esc(e.message)}</div>`; return; }
  if (!stillOn('ledger')) return;
  LEDGER_ACCTS = d.accounts; LEDGER_TAGS = d.tags;
  const P = d.period, profit = Number(P.income_cents) - Number(P.expense_cents);
  const rows = LED.review ? d.entries.filter(e => e.category === 'Needs review') : d.entries;
  const tile = (l, v, sub, color) => `<div class="panel tile"><div class="muted small">${l}</div><b class="big" style="${color ? 'color:' + color : ''}">${v}</b>${sub ? `<div class="muted small">${sub}</div>` : ''}</div>`;
  const check = a => {
    if (a.checked_date == null) return '<span class="muted">Not checked against a statement yet</span>';
    const diff = Number(a.checked_balance_cents) - Number(a.balance_at_check_cents);
    return diff === 0 ? `<span style="color:var(--ok)">✓ Matches the statement on ${ledDate(a.checked_date)}</span>`
      : `<span style="color:var(--bad)">Off by ${money(Math.abs(diff))} vs the statement on ${ledDate(a.checked_date)} (statement ${money(a.checked_balance_cents)}, app ${money(a.balance_at_check_cents)})</span>`;
  };
  main.innerHTML = `<div class="head"><div><h1>Ledger</h1><p class="muted small">Every dollar in and out, per account, with where it came from. A Whatnot payout is a transfer (Whatnot balance → Bank), not new income.</p></div>
      <div class="row wrap"><button class="btn" id="lret">Log a return</button><button class="btn" id="limp">Import statement</button><button class="btn" id="lrules">Tag rules</button>
        <button class="btn" id="lexp">Export CSV</button><button class="btn primary" id="ladd">Add entry</button></div></div>
    <div class="grid stats">
      ${tile('Cash', money(d.cash_cents), 'all accounts added up, to date', Number(d.cash_cents) < 0 ? 'var(--bad)' : '')}
      ${tile('Inventory value', money(d.inventory_cents), 'what\'s on the shelf, at cost')}
      ${tile('Where we stand', money(d.stand_cents), 'cash + inventory value', Number(d.stand_cents) < 0 ? 'var(--bad)' : 'var(--ok)')}</div>
    <div class="grid stats" id="laccts">${d.accounts.map(a => `<div class="panel tile"><div class="muted small">${esc(a.name)}</div><b class="big">${money(a.balance_cents)}</b>
        <div class="small">${check(a)}</div><div style="margin-top:6px"><button class="btn sm" data-chk="${a.id}">Check balance</button></div></div>`).join('')}</div>
    ${Number(d.review) ? `<div class="note warn" id="lrevnote"><b>${d.review} line(s) need review.</b> Pick a category for each (or add a tag rule). <button class="btn sm" id="lrevbtn">${LED.review ? 'Show all lines' : 'Show them'}</button></div>` : ''}
    <div class="panel"><div class="row wrap">
      <select id="lp" class="inp">${[['thismonth', 'This month'], ['lastmonth', 'Last month'], ['thisyear', 'This year'], ['all', 'All time'], ['custom', 'Custom dates']].map(([k, l]) => `<option value="${k}" ${LED.preset === k ? 'selected' : ''}>${l}</option>`).join('')}</select>
      ${LED.preset === 'custom' ? `<input type="date" id="lf" class="inp" value="${esc(LED.from)}"><span class="muted">to</span><input type="date" id="lt" class="inp" value="${esc(LED.to)}">` : ''}
      <select id="lacc" class="inp"><option value="">All accounts</option>${d.accounts.map(a => `<option value="${a.id}" ${String(a.id) === String(LED.account) ? 'selected' : ''}>${esc(a.name)}</option>`).join('')}</select>
      <select id="ltag" class="inp"><option value="">All tags</option>${d.tags.map(t => `<option ${t === LED.tag ? 'selected' : ''}>${esc(t)}</option>`).join('')}</select></div>
      <div class="grid stats" style="margin-top:12px">
        ${tile('Income', money(P.income_cents))}${tile('Expenses', money(P.expense_cents))}${tile('Profit (cash basis)', money(profit), 'income − expenses', profit < 0 ? 'var(--bad)' : '')}
        ${tile('Owner money (net)', money(Number(P.owner_in_cents) - Number(P.owner_out_cents)), `put in ${money(P.owner_in_cents)} · taken out ${money(P.owner_out_cents)} · not profit`)}
        ${tile('Transfers', money(P.transfer_cents), 'moved between accounts, not income')}
        ${tile('Refunds', money(P.refund_cents), `${P.refunds} return(s), tracking only`)}</div>
      ${Object.keys(P.by_category).length ? `<p class="small" style="margin-bottom:0"><span class="muted">By category:</span> ${Object.entries(P.by_category).sort((a, b) => b[1] - a[1]).map(([k, v]) => `${esc(k)} <b>${money(v)}</b>`).join(' · ')}</p>` : ''}
      ${Object.keys(P.by_tag).length ? `<p class="small" style="margin-bottom:0"><span class="muted">By tag:</span> ${Object.entries(P.by_tag).map(([k, v]) => `${esc(k)} ${v.in ? `<b style="color:var(--ok)">+${money(v.in)}</b>` : ''}${v.in && v.out ? ' ' : ''}${v.out ? `<b>−${money(v.out)}</b>` : ''}`).join(' · ')}</p>` : ''}</div>
    <div class="panel" style="overflow-x:auto"><table id="ltable"><tr><th>Date</th><th>Account</th><th>Tag</th><th>Category</th><th>What</th><th style="text-align:right">In</th><th style="text-align:right">Out</th><th></th></tr>
      ${rows.map(e => `<tr${e.category === 'Needs review' ? ' style="background:#fff7e6"' : ''}><td>${ledDate(e.date)}</td><td class="small">${esc(e.account || '')}</td>
        <td>${e.tag ? `<span class="tag">${esc(e.tag)}</span>` : ''}</td>
        <td class="small">${esc(e.category)}${e.category === 'Transfer' && e.other_account ? `<div class="muted">${e.direction === 'out' ? 'to' : 'from'} ${esc(e.other_account)}</div>` : ''}</td>
        <td class="small">${esc(e.description || '')}${e.edited_by ? ' <span class="muted">(edited)</span>' : ''}${e.source === 'import' ? ' <span class="muted">(imported)</span>' : ''}</td>
        <td style="text-align:right">${e.direction === 'in' ? `<b style="color:var(--ok)">+${money(e.amount_cents)}</b>` : ''}</td>
        <td style="text-align:right">${e.direction === 'out' ? `−${money(e.amount_cents)}` : e.direction === 'track' ? `<span class="muted">${money(e.amount_cents)} <span class="tag off">tracking</span></span>` : ''}</td>
        <td>${e.source === 'return' ? `<button class="btn sm" data-ru="${e.return_id}">Undo return</button>` : `<button class="btn sm" data-le="${e.id}">${e.category === 'Needs review' ? 'Sort' : 'Edit'}</button>`}</td></tr>`).join('')
        || '<tr><td colspan="8" class="muted">No entries in these dates.</td></tr>'}</table></div>`;
  const re = () => renderLedger();
  $('#lp').onchange = () => { const [f, t] = ledRange(); LED.preset = $('#lp').value; if (LED.preset === 'custom') { LED.from = f || ''; LED.to = t || ''; } ledSaveRange(); re(); };
  if ($('#lf')) { $('#lf').onchange = () => { LED.from = $('#lf').value; ledSaveRange(); re(); }; $('#lt').onchange = () => { LED.to = $('#lt').value; ledSaveRange(); re(); }; }
  $('#lacc').onchange = () => { LED.account = $('#lacc').value; re(); };
  $('#ltag').onchange = () => { LED.tag = $('#ltag').value; re(); };
  if ($('#lrevbtn')) $('#lrevbtn').onclick = () => { LED.review = !LED.review; if (LED.review) LED.preset = 'all'; re(); };
  $('#ladd').onclick = () => ledEntry(null);
  $('#limp').onclick = ledImport;
  $('#lrules').onclick = ledRules;
  main.querySelectorAll('[data-chk]').forEach(b => b.onclick = () => ledCheck(d.accounts.find(a => a.id === Number(b.dataset.chk))));
  main.querySelectorAll('[data-le]').forEach(b => b.onclick = () => ledEntry(d.entries.find(e => e.id === Number(b.dataset.le))));
  main.querySelectorAll('[data-ru]').forEach(b => b.onclick = () => {
    const m = modal(`<h2>Undo this return?</h2><p>A restocked unit comes back out of stock and the refund line is removed.</p><label class="f">Reason<input id="ur" class="inp"></label><div class="err" id="ue"></div>
      <div class="actions"><button class="btn danger" id="uy">Undo return</button></div>`);
    m.querySelector('#uy').onclick = async () => { try { await rpc('tfd_return_undo', { p_id: Number(b.dataset.ru), p_reason: m.querySelector('#ur').value }); m.remove(); toast('Return undone'); renderLedger(); } catch (e) { m.querySelector('#ue').textContent = e.message; } };
  });
  $('#lret').onclick = logReturn;
  $('#lexp').onclick = () => downloadCSV(`TFD ledger ${from || 'start'} to ${to || 'today'}.csv`, ['Date', 'Account', 'Tag', 'Category', 'Transfer with', 'Description', 'In', 'Out', 'Refund (tracking)'],
    rows.map(e => [e.date, e.account || '', e.tag || '', e.category, e.other_account || '', e.description || '', e.direction === 'in' ? dl(e.amount_cents) : '', e.direction === 'out' ? dl(e.amount_cents) : '', e.direction === 'track' ? dl(e.amount_cents) : '']));
}
let LEDGER_ACCTS = [], LEDGER_TAGS = [];
const ledAcctOptions = (cur, skip) => LEDGER_ACCTS.filter(a => a.id !== skip).map(a => `<option value="${a.id}" ${a.id === cur ? 'selected' : ''}>${esc(a.name)}</option>`).join('');
const ledTagList = () => `<datalist id="ltags">${[...new Set([...LTAGS, ...LEDGER_TAGS])].map(t => `<option value="${esc(t)}">`).join('')}</datalist>`;

function ledEntry(e) {
  const imported = e && e.source === 'import', isXfer = e && e.transfer_id != null;
  let mode = e ? (e.category === 'Transfer' ? 'transfer' : e.direction) : 'out';
  const bank = (LEDGER_ACCTS.find(a => a.kind === 'bank') || LEDGER_ACCTS[0] || {}).id;
  const m = modal(`<h2>${e ? (e.category === 'Needs review' ? 'Sort this line' : 'Edit entry') : 'Add entry'}</h2>
    ${isXfer ? `<p class="muted small">This is one side of a transfer with ${esc(e.other_account || 'another account')}. To change the amount, date or accounts, remove it (both sides go) and add it again.</p>` : ''}
    ${imported && !isXfer ? '<p class="muted small">Imported from a statement: the amount and account stay as the statement says. Pick the category and tag.</p>' : ''}
    <div class="seg" id="ld">${[['out', 'Money out'], ['in', 'Money in'], ['transfer', 'Transfer']].map(([k, l]) => `<button data-v="${k}">${l}</button>`).join('')}</div>
    <div class="grid" style="margin-top:12px"><label class="f">Date<input type="date" id="ldt" class="inp" value="${e ? e.date : ledYmd(new Date())}"></label>
      <label class="f">Amount ($)<input id="lam" class="inp" inputmode="decimal" value="${e ? dl(e.amount_cents) : ''}" placeholder="e.g. 340.00"></label>
      <label class="f" id="lacl">Account<select id="lac" class="inp">${ledAcctOptions(e ? e.account_id : bank)}</select></label>
      <label class="f" id="loal">Other account<select id="loa" class="inp"></select></label>
      <label class="f" id="lcl">Category<select id="lc" class="inp">${ledCatOptions(e ? e.category : '')}</select></label>
      <label class="f">Tag (where it came from)<input id="ltg" class="inp" list="ltags" value="${esc(e ? e.tag || '' : '')}" placeholder="e.g. Gusto, Zelle, Whatnot">${ledTagList()}</label></div>
    <label class="f">What it was<input id="lds" class="inp" value="${esc(e ? e.description || '' : '')}" placeholder="e.g. Mailers from Uline"></label>
    ${imported && !isXfer ? `<label class="row small" style="gap:6px"><input type="checkbox" id="lmr"> Do the same for future lines containing <input id="lmt" class="inp" style="flex:1" value="${esc((e.description || '').replace(/[0-9#*]+.*$/, '').trim().slice(0, 30))}"></label>` : ''}
    <p class="muted small" id="lhint"></p>
    <div class="err" id="le"></div><div class="actions" style="justify-content:space-between">${e ? '<button class="btn danger" id="ldel">Remove</button>' : '<span></span>'}<button class="btn primary" id="lsv">Save</button></div>`);
  const q = s => m.querySelector(s);
  if (imported || isXfer) { q('#lam').disabled = true; q('#lac').disabled = true; }
  if (isXfer) { q('#ldt').disabled = true; }
  const draw = () => {
    m.querySelectorAll('#ld button').forEach(b => { b.classList.toggle('on', b.dataset.v === mode); b.disabled = !!(e && (imported || isXfer) && (isXfer ? b.dataset.v !== 'transfer' : b.dataset.v !== 'transfer' && b.dataset.v !== e.direction)); });
    const xf = mode === 'transfer';
    q('#loal').style.display = xf ? '' : 'none'; q('#lcl').style.display = xf ? 'none' : '';
    q('#lacl').firstChild.textContent = xf && (!e || e.direction === 'out') ? 'From account' : 'Account';
    q('#loal').firstChild.textContent = xf ? (!e || e.direction === 'out' ? 'To account' : 'From account (where it came from)') : 'Other account';
    const cur = Number(q('#lac').value), oth = q('#loa').value;
    q('#loa').innerHTML = isXfer ? `<option>${esc(e.other_account || '')}</option>` : ledAcctOptions(Number(oth) || null, cur);
    if (isXfer) q('#loa').disabled = true;
    q('#lhint').textContent = xf ? 'A transfer moves your own money (e.g. a Whatnot payout to the bank, or paying the card from the bank). It isn\'t income or an expense.'
      : 'Card purchases go on the Business card account. Paying the card bill from the bank is a Transfer, so nothing counts twice.';
  };
  m.querySelectorAll('#ld button').forEach(b => b.onclick = () => { mode = b.dataset.v; draw(); });
  q('#lac').onchange = draw;
  draw();
  q('#lsv').onclick = async () => {
    try {
      const c = e && (imported || isXfer) ? Number(e.amount_cents) : dollarsIn(q('#lam').value); if (!c) throw new Error('Enter an amount');
      const xf = mode === 'transfer', acct = Number(q('#lac').value);
      const dir = e && (imported || isXfer) ? e.direction : xf ? 'out' : mode;
      if (xf && !isXfer && !q('#loa').value) throw new Error('Pick the other account');
      const r = await rpc('tfd_ledger_entry_save', { p_id: e ? e.id : null, p_date: q('#ldt').value || null, p_account: acct, p_direction: dir,
        p_category: xf ? 'Transfer' : q('#lc').value, p_amount_cents: c, p_tag: q('#ltg').value, p_description: q('#lds').value, p_other_account: xf && !isXfer ? Number(q('#loa').value) : null });
      let msg = r.transfer === 'matched' ? 'Saved, matched with the other side' : r.transfer === 'created' ? 'Saved, other side added' : 'Saved';
      if (q('#lmr') && q('#lmr').checked) {
        const x = await rpc('tfd_ledger_rule_save', { p_id: null, p_match: q('#lmt').value, p_account: null, p_tag: q('#ltg').value, p_category: xf ? null : q('#lc').value, p_transfer_account: xf ? Number(q('#loa').value) : null });
        msg += ` · rule added${x.applied ? `, ${x.applied} more line(s) sorted` : ''}`;
      }
      m.remove(); toast(msg); renderLedger();
    } catch (x) { q('#le').textContent = x.message; }
  };
  if (e) q('#ldel').onclick = async () => {
    const r = prompt(isXfer ? 'Reason for removing this transfer (both sides go)?' : 'Reason for removing this entry?'); if (!r) return;
    try { await rpc('tfd_ledger_delete', { p_id: e.id, p_reason: r }); m.remove(); toast('Removed'); renderLedger(); } catch (x) { q('#le').textContent = x.message; }
  };
}

function ledCheck(a) {
  const m = modal(`<h2>Check ${esc(a.name)}</h2>
    <p class="muted small">Type the balance from the real statement (or the ${a.kind === 'platform' ? 'Whatnot Payouts page' : 'bank app'}) on a date. The app adds up its lines through that date and shows any difference.
    ${a.kind === 'card' ? '<br>For the card, type what you owe as a <b>negative</b> number (e.g. −250.00).' : ''}</p>
    <div class="grid"><label class="f">Date<input type="date" id="cdt" class="inp" value="${ledYmd(new Date())}"></label>
      <label class="f">Balance on the statement ($)<input id="cbal" class="inp" inputmode="decimal" placeholder="e.g. 2,218.00"></label></div>
    <div id="cres"></div><div class="err" id="cerr"></div><div class="actions"><button class="btn primary" id="cgo">Check</button></div>`);
  m.querySelector('#cgo').onclick = async () => {
    try {
      const c = ledCents(m.querySelector('#cbal').value); if (c === null) throw new Error('Enter the balance');
      const r = await rpc('tfd_ledger_check', { p_account: a.id, p_date: m.querySelector('#cdt').value || null, p_balance_cents: c });
      m.querySelector('#cerr').textContent = '';
      m.querySelector('#cres').innerHTML = Number(r.diff_cents) === 0 ? `<div class="note ok">✓ Matches: ${money(r.app_cents)}</div>`
        : `<div class="note bad">Off by <b>${money(Math.abs(r.diff_cents))}</b>. Statement ${money(r.statement_cents)}, app ${money(r.app_cents)}. ${Number(r.diff_cents) > 0 ? 'The statement has more: a money-in line is missing, or a money-out line is extra.' : 'The app has more: a money-out line is missing, or a money-in line is extra.'}</div>`;
      if (stillOn('ledger')) renderLedger();
    } catch (x) { m.querySelector('#cerr').textContent = x.message; }
  };
}

// ---------------------------------------------------------------- statement import
// Bank / card CSV: pick the date, description and amount columns (or debit + credit). Whatnot Seller Hub Ledger CSV is recognized by its "Transaction type" column.
function ledImport() {
  const pick = (hdr, ...names) => { for (const n of names) { const i = hdr.findIndex(h => h.toLowerCase().trim() === n); if (i >= 0) return i; }
    for (const n of names) { const i = hdr.findIndex(h => h.toLowerCase().includes(n)); if (i >= 0) return i; } return -1; };
  const m = modal(`<h2>Import a statement</h2>
    <p class="muted small">Download the CSV from the bank, the card, or Whatnot (Seller Hub → Ledger → Export data). Lines already imported are skipped, so overlapping dates are fine.
      Tag rules sort the lines; anything they don't recognize comes in as <b>Needs review</b>.</p>
    <div class="grid"><label class="f">Into account<select id="iac" class="inp">${ledAcctOptions((LEDGER_ACCTS[0] || {}).id)}</select></label>
      <label class="f">CSV file<input type="file" id="ifile" accept=".csv,text/csv"></label></div>
    <div id="imap"></div><div id="iprev"></div><div class="err" id="ierr"></div>
    <div class="actions"><button class="btn primary" id="igo" disabled>Import</button></div>`);
  const q = s => m.querySelector(s);
  let rows = [], hdr = [], built = [];
  const bank = (LEDGER_ACCTS.find(a => a.kind === 'bank') || {}).id;
  const build = () => {
    q('#ierr').textContent = ''; built = []; const errs = []; let skippedNote = [];
    const isWn = q('#iwn') && q('#iwn').checked;
    const col = id => q(id) ? Number(q(id).value) : -1;
    const di = col('#mdate'), dsi = col('#mdesc'), ai = col('#mamt'), dbi = col('#mdeb'), cri = col('#mcred'), ti = col('#mtype'), si = col('#mstat'), oi = col('#mord');
    const flip = q('#mflip') && q('#mflip').checked;
    const seen = {}; let credits = 0, processing = 0;
    rows.forEach((r, n) => {
      try {
        const date = ledParseDate(r[di]); if (!date) throw new Error(`row ${n + 2}: "${r[di] ?? ''}" isn't a date`);
        let amt;
        if (ai >= 0) amt = ledCents(r[ai]);
        else { const dv = dbi >= 0 ? ledCents(r[dbi]) : null, cv = cri >= 0 ? ledCents(r[cri]) : null; amt = (cv ? Math.abs(cv) : 0) - (dv ? Math.abs(dv) : 0); }
        if (amt === null || amt === 0) return;
        if (flip) amt = -amt;
        let desc = String(dsi >= 0 ? r[dsi] ?? '' : '').trim();
        const row = { date, amount_cents: amt, description: desc };
        if (isWn) {
          const type = String(r[ti] ?? '').trim().toLowerCase(), status = si >= 0 ? String(r[si] ?? '').trim().toLowerCase() : '';
          if (['reward', 'reward_debit', 'ads'].includes(type)) { credits++; return; }
          if (status === 'processing') { processing++; return; }
          if (oi >= 0 && r[oi]) desc = `${desc ? desc + ' · ' : ''}order ${String(r[oi]).trim()}`;
          row.description = `${type ? type[0].toUpperCase() + type.slice(1) : 'Whatnot'}${desc ? ': ' + desc : ''}`;
          row.tag = 'Whatnot';
          if (type === 'sales' || type === 'order_earnings') row.category = 'Sales';
          else if (type === 'tip') row.category = 'Other money in';
          else if (type === 'payout') row.transfer_to = bank;
        }
        const base = `${date}|${amt}|${row.description}`; seen[base] = (seen[base] || 0) + 1; row.key = `${base}|${seen[base]}`;
        built.push(row);
      } catch (x) { errs.push(x.message); }
    });
    if (credits) skippedNote.push(`${credits} Whatnot credit line(s) (Reward / Ads credit) left out: they aren't real money.`);
    if (processing) skippedNote.push(`${processing} line(s) still "Processing" at Whatnot left out: import again once they're completed.`);
    const inn = built.filter(r => r.amount_cents > 0).reduce((s, r) => s + r.amount_cents, 0), out = built.filter(r => r.amount_cents < 0).reduce((s, r) => s - r.amount_cents, 0);
    q('#iprev').innerHTML = `<p class="small"><b>${n0(built.length)}</b> line(s): <span style="color:var(--ok)">+${money(inn)}</span> in, −${money(out)} out.${skippedNote.map(s => '<br><span class="muted">' + esc(s) + '</span>').join('')}</p>
      ${errs.length ? `<div class="note bad small">${errs.slice(0, 5).map(esc).join('<br>')}${errs.length > 5 ? `<br>…and ${errs.length - 5} more` : ''}</div>` : ''}
      <div style="max-height:240px;overflow:auto"><table><tr><th>Date</th><th>What</th><th style="text-align:right">Amount</th></tr>${built.slice(0, 12).map(r =>
        `<tr><td>${ledDate(r.date)}</td><td class="small">${esc(r.description)}${r.category ? ` <span class="tag">${esc(r.category)}</span>` : ''}${r.transfer_to ? ' <span class="tag">Transfer → Bank</span>' : ''}</td>
          <td style="text-align:right">${r.amount_cents > 0 ? `<b style="color:var(--ok)">+${money(r.amount_cents)}</b>` : '−' + money(-r.amount_cents)}</td></tr>`).join('')}</table></div>`;
    q('#igo').disabled = !built.length || errs.length > 0;
    if (errs.length) q('#ierr').textContent = 'Fix the column choices (or the file) before importing.';
  };
  q('#ifile').onchange = async () => {
    const f = q('#ifile').files[0]; if (!f) return;
    const all = parseCSV(await f.text()); if (all.length < 2) { q('#ierr').textContent = 'That file has no rows.'; return; }
    hdr = all[0]; rows = all.slice(1);
    const wn = pick(hdr, 'transaction type') >= 0;
    const opt = (id, label, guess, none) => `<label class="f">${label}<select id="${id}" class="inp">${none ? '<option value="-1">(none)</option>' : ''}${hdr.map((h, i) => `<option value="${i}" ${i === guess ? 'selected' : ''}>${esc(h)}</option>`).join('')}</select></label>`;
    const amt = pick(hdr, 'amount', 'net amount');
    if (wn) { const w = LEDGER_ACCTS.find(a => a.kind === 'platform'); if (w) q('#iac').value = w.id; }
    q('#imap').innerHTML = `${wn ? '<div class="note small"><label class="row" style="gap:6px"><input type="checkbox" id="iwn" checked> This is a Whatnot ledger file: sales → Sales, payouts → Transfer to Bank, the rest → Needs review.</label></div>' : ''}
      <div class="grid">${opt('mdate', 'Date column', pick(hdr, 'date', 'posted', 'transaction date', 'created date'))}
        ${opt('mdesc', 'Description column', pick(hdr, 'description', 'message', 'memo', 'payee', 'name', 'details'), true)}
        ${opt('mamt', 'Amount column (+ in, − out)', amt, true)}
        ${amt < 0 ? opt('mdeb', 'Money out column (debit)', pick(hdr, 'debit', 'withdrawal'), true) + opt('mcred', 'Money in column (credit)', pick(hdr, 'credit', 'deposit'), true) : ''}
        ${wn ? opt('mtype', 'Type column', pick(hdr, 'transaction type'), true) + opt('mstat', 'Status column', pick(hdr, 'status'), true) + opt('mord', 'Order column', pick(hdr, 'order id'), true) : ''}</div>
      <label class="row small" style="gap:6px"><input type="checkbox" id="mflip"> Flip + and − (some card statements show purchases as positive)</label>`;
    q('#imap').querySelectorAll('select,input').forEach(x => x.onchange = build);
    build();
  };
  q('#igo').onclick = async () => {
    try {
      q('#igo').disabled = true;
      const r = await rpc('tfd_ledger_import', { p_account: Number(q('#iac').value), p_file: (q('#ifile').files[0] || {}).name || null, p_rows: built });
      m.remove();
      toast(`${n0(r.added)} added · ${n0(r.skipped)} already there${r.review ? ` · ${n0(r.review)} need review` : ''}${r.paired ? ` · ${r.paired} transfer(s) matched` : ''}`);
      if (stillOn('ledger')) renderLedger();
    } catch (x) { q('#ierr').textContent = x.message; q('#igo').disabled = false; }
  };
}

// ---------------------------------------------------------------- tag rules
async function ledRules() {
  let d; try { d = await rpc('tfd_ledger_rules', {}); } catch (x) { return toast(x.message, true); }
  const m = modal(`<h2>Tag rules</h2><p class="muted small">When an imported line's description contains the text, it gets this tag and category (or becomes a transfer). Saving a rule also sorts lines still marked Needs review.</p>
    <table><tr><th>Contains</th><th>Account</th><th>Tag</th><th>Becomes</th><th></th></tr>${d.rules.map(r => `<tr><td class="mono">${esc(r.match)}</td><td class="small">${esc(r.account || 'Any')}</td>
      <td>${r.tag ? `<span class="tag">${esc(r.tag)}</span>` : ''}</td><td class="small">${r.transfer_account ? 'Transfer with ' + esc(r.transfer_account) : esc(r.category)}</td>
      <td><button class="btn sm" data-rd="${r.id}">Remove</button></td></tr>`).join('') || '<tr><td colspan="5" class="muted">No rules yet.</td></tr>'}</table>
    <h3>Add a rule</h3>
    <div class="grid"><label class="f">Description contains<input id="rm" class="inp" placeholder="e.g. ULINE"></label>
      <label class="f">Only in account<select id="ra" class="inp"><option value="">Any</option>${d.accounts.map(a => `<option value="${a.id}">${esc(a.name)}</option>`).join('')}</select></label>
      <label class="f">Tag<input id="rt" class="inp" list="ltags" placeholder="e.g. Supplies">${ledTagList()}</label>
      <label class="f">Category<select id="rc" class="inp"><option value="">—</option>${ledCatOptions('')}<option value="__x">Transfer…</option></select></label>
      <label class="f" id="rxl" style="display:none">Transfer with<select id="rx" class="inp">${d.accounts.map(a => `<option value="${a.id}">${esc(a.name)}</option>`).join('')}</select></label></div>
    <div class="err" id="rerr"></div><div class="actions"><button class="btn primary" id="rsv">Add rule</button></div>`);
  const q = s => m.querySelector(s);
  q('#rc').onchange = () => { q('#rxl').style.display = q('#rc').value === '__x' ? '' : 'none'; };
  q('#rsv').onclick = async () => {
    try { const xf = q('#rc').value === '__x';
      const r = await rpc('tfd_ledger_rule_save', { p_id: null, p_match: q('#rm').value, p_account: q('#ra').value ? Number(q('#ra').value) : null, p_tag: q('#rt').value,
        p_category: xf ? null : q('#rc').value || null, p_transfer_account: xf ? Number(q('#rx').value) : null });
      m.remove(); toast(`Rule added${r.applied ? `, ${n0(r.applied)} line(s) sorted` : ''}`); if (stillOn('ledger')) renderLedger(); ledRules();
    } catch (x) { q('#rerr').textContent = x.message; }
  };
  m.querySelectorAll('[data-rd]').forEach(b => b.onclick = async () => {
    try { await rpc('tfd_ledger_rule_delete', { p_id: Number(b.dataset.rd) }); m.remove(); ledRules(); } catch (x) { q('#rerr').textContent = x.message; }
  });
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
