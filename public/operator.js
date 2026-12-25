'use strict';
// AI operator (Dec 25 2026): one chat, opened from the bottom of the left menu, that can do any task in the app.
// The server function (Supabase Edge Function ai-operator) only talks to Claude. THIS PAGE runs every tool call with the
// signed-in admin's own login (rpc), exactly like clicking the button would. "look" and "draft" tools run right away; "change"
// tools wait for the admin's Confirm click on a card. The tool list is built from operator_tools.js + operator_args.js.

const OP_MAX_STEPS = 40;          // tool rounds for one message before it stops and asks
const OP_RESULT_MAX = 30000;      // characters of one tool result sent to the AI
const OP_TEXT_FILE_MAX = 20000;   // characters of a text/CSV file shown to the AI (big files go through receive_lot / import_show_file)
const OP_ROLES = ['admin', 'claude'];

const OP_GUIDE = `# The app (TheFrameDrop ops app)
Tabs: Dashboard (numbers), Inventory (stock, lots = shipments received, platform split, bins, lists), Shows (live shows, imports, review, finalize),
Fulfillment (packing), Payroll, Ledger (money in/out, returns), Settings, Activity Log. Pages for open_page: dashboard, inventory, inventory/lots,
inventory/lots/<lot id>, shows, shows/<show id>, shows/new, shows/deleted, fulfillment, fulfillment/pack, fulfillment/picklist, payroll,
payroll/person/<profile id>, ledger, settings/<section> (platforms, pay, people, roles, pricing, rules, inventory, values, photos, backups, security, whatnot), activity.

# Words
Order = one unit sold. Package = everything one buyer gets from one show under one tracking #. Part = batch within a show; pull #s restart at 1 each Part.
Lot = one inventory shipment received (say "lot", never "receipt"). SKU = 6 digits from 100001; one SKU = one model + color + size.
Live mapping = each pull gets Part + pull #; orders match to pulls by that number only (never by time). Whatnot listings show = stock uploaded to Whatnot,
sales matched by SKU. Framedrop Bundle = several frames sold as one Whatnot listing "Framedrop Bundle #N" against combined cost and floor.

# Money rules
Money is in cents in every tool (12.50 dollars = 1250). Rates in basis points (100 = 1%). Times are Eastern; send ISO times with the offset.
Cost = only what was paid to the wholesaler per unit; COGS is FIFO. TikTok fee = 6% of (sale + customer-paid shipping). Whatnot fee = from Settings
(now 4.9% of sale + $0.30 per order). Streamer commission = 1% of (sale - platform fee). Item profit = sale - platform fee - commission - cost.
Floor = lowest sale price where item profit >= 10% of cost. Streamers see the floor, never cost. Returns = full refunds, the platform gives its fee
back, returns never change commission or pay. Shipping/packaging are not part of show profit. A Whatnot payout is a transfer between ledger accounts, never income.

# How to work
- Find ids by looking them up (tfd_shows, tfd_receipts, tfd_stock with result_filter, tfd_users, tfd_lineup_options). Never guess an id.
- Big look results: pass result_filter (text to keep, e.g. a brand, SKU, UPC or name) to get only matching items. If a result says it was cut, narrow it.
- Receiving a lot from files (count sheet, invoice PDF/photos/Excel/CSV): call receive_lot. It opens the receiving window with the files the admin
  attached, which loads any size of spreadsheet itself and makes the draft lot. Then review the draft (tfd_receipt) and flag every invoiced vs received
  difference; confirming the count (tfd_receipt_confirm) is a change.
- After a show: import_show_file with the TikTok "To Ship" CSV or Whatnot show report the admin attached, enter start/end + shifts (tfd_show_hours_save)
  and ad spend, fix clear matches, ask about anything unclear, show the review (tfd_show_review). Finalize ONLY when the admin says "finalize".
- Receiving rules from the admin: what he attaches is what goes in. One quantity per item = both invoiced and received. Supplier and invoice #
  are optional (blank if unknown) and can be edited later with tfd_lot_header.
- Removing stock outside a sale: tfd_adjust direction out with a reason from its list.
- When the admin asks for numbers, answer with a short table. Say the date range you used.
- Messages that start with [App] come from the app (time, page, what happened in a window), not from the admin.`;

// page-only tools (the operator's own; not database functions)
const OP_PAGE = {
  open_page: ['look', 'Open a page of the app for the admin (e.g. to show a lot, or for something only the screen can do, like photo uploads or new logins).',
    { page: { type: 'string', description: 'e.g. inventory/lots/12, shows/5, dashboard, settings/people' } }, ['page']],
  receive_lot: ['draft', 'Open the receiving window with the files the admin attached to this chat (count sheet, invoice), plus your note to it. It loads spreadsheets of any size itself and the admin clicks Create draft lot there. Nothing changes stock.',
    { note: { type: 'string', description: 'what to tell the receiving assistant, e.g. the supplier, or "use the invoice cost per brand" ("" if nothing)' },
      files: { type: 'array', items: { type: 'string' }, description: 'names of the attached files to use ([] = all files from the admin\'s latest message with files)' } }, ['note', 'files']],
  import_show_file: ['change', 'Import a show\'s sales file that the admin attached (TikTok "To Ship" CSV or Whatnot show report) into that show, like Step 1 on the show page.',
    { show_id: { type: 'integer' }, file: { type: 'string', description: 'the attached file name' } }, ['show_id', 'file']],
};

const OP_TYPE = t => t === 'integer' || t === 'bigint' || t === 'smallint' ? { type: 'integer' } : t === 'boolean' ? { type: 'boolean' }
  : t === 'numeric' ? { type: 'number' } : t === 'text[]' ? { type: 'array', items: { type: 'string' } } : t === 'bigint[]' || t === 'integer[]' ? { type: 'array', items: { type: 'integer' } }
  : t === 'jsonb' || t === 'json' ? {} : t === 'date' ? { type: 'string', description: 'YYYY-MM-DD' } : t.startsWith('timestamp') ? { type: 'string', description: 'ISO time with offset (Eastern)' }
  : { type: 'string' };
function opToolDefs() {
  const out = [];
  for (const [fn, [kind, what, hints = {}]] of Object.entries(OP_TOOLS)) {
    const args = (typeof OP_ARGS !== 'undefined' && OP_ARGS[fn]) || [];
    const props = {}, req = [];
    for (const [n, t, hasDefault] of args) {
      if (n === 'p_client_id') continue;   // the page fills it
      props[n] = { ...OP_TYPE(t) }; if (hints[n]) props[n].description = [props[n].description, hints[n]].filter(Boolean).join('. ');
      if (!hasDefault) req.push(n);
    }
    if (kind === 'change') { props.change_summary = { type: 'string', description: 'What will change, in plain words with numbers. Shown to the admin on the Confirm card.' }; req.push('change_summary'); }
    if (kind === 'look') { props.result_filter = { type: 'string', description: 'optional: keep only list items containing this text (case-insensitive)' }; }
    out.push({ name: fn, description: `[${kind}] ${what}`, input_schema: { type: 'object', properties: props, required: req } });
  }
  for (const [name, [kind, what, props, req]] of Object.entries(OP_PAGE)) {
    const p = { ...props }, r = [...req];
    if (kind === 'change') { p.change_summary = { type: 'string', description: 'What will change, in plain words. Shown on the Confirm card.' }; r.push('change_summary'); }
    out.push({ name, description: `[${kind}] ${what}`, input_schema: { type: 'object', properties: p, required: r } });
  }
  return out;
}
const opKind = name => (OP_TOOLS[name] || OP_PAGE[name] || [])[0];

// keep only the list items that mention the filter text (any array in the result, one level deep or the result itself)
function opFilter(d, text) {
  const t = String(text || '').trim().toLowerCase();
  if (!t) return d;
  const keep = a => a.filter(x => JSON.stringify(x).toLowerCase().includes(t));
  if (Array.isArray(d)) return keep(d);
  if (d && typeof d === 'object') { const o = {}; for (const [k, v] of Object.entries(d)) o[k] = Array.isArray(v) ? keep(v) : v; return o; }
  return d;
}
function opResultText(d) {
  const s = JSON.stringify(d === undefined ? null : d);
  return s.length <= OP_RESULT_MAX ? s : s.slice(0, OP_RESULT_MAX) + `… [App] Result cut: ${s.length} characters in all, only the first ${OP_RESULT_MAX} shown. Call again with result_filter to narrow it.`;
}

const OP = { msgs: [], files: [], cost: 0, busy: false, open: false, notes: [], el: null };
const opCanUse = () => S.state && S.state.me && OP_ROLES.includes(S.state.me.role);

function opPanel() {
  if (OP.el) return OP.el;
  const el = document.createElement('div');
  el.id = 'op'; el.className = 'op hidden';
  el.innerHTML = `<div class="ophead"><b>AI operator</b><span class="muted small" id="opcost"></span><span style="flex:1"></span>
      <button class="btn" id="opnew" title="Start a new chat">New chat</button><button class="btn" id="opx" aria-label="Close">✕</button></div>
    <div class="oplog" id="oplog"><div class="muted small">Ask me to do anything in the app: "receive this lot", "remove 2 of SKU 100231, damaged",
      "profit per show for Miriam this month", "make a Whatnot show with Miriam", "add a $40 packaging expense to the ledger". I look things up on my own;
      anything that changes stock, money or pay waits for your Confirm.</div></div>
    <div class="opfoot"><div class="err" id="ope"></div><div class="muted small" id="opfiles"></div>
      <div class="row" style="gap:6px;align-items:flex-end"><label class="btn" style="padding:8px 10px" title="Attach files">📎<input id="opf" type="file" multiple accept=".pdf,.csv,.txt,.xlsx,image/*" hidden></label>
      <textarea id="opm" class="inp" rows="2" style="flex:1" placeholder="Tell me what to do"></textarea><button class="btn primary" id="opsend">Send</button></div></div>`;
  document.body.appendChild(el); OP.el = el;
  const q = s => el.querySelector(s);
  q('#opx').onclick = () => opToggle(false);
  q('#opnew').onclick = () => { if (OP.busy) return; if (OP.msgs.length && !confirm('Start a new chat? This conversation will be cleared (nothing it saved is undone).')) return;
    OP.msgs = []; OP.files = []; OP.cost = 0; OP.notes = []; q('#oplog').innerHTML = '<div class="muted small">New chat.</div>'; q('#ope').textContent = ''; opCost(); };
  q('#opf').onchange = () => { const f = [...q('#opf').files]; q('#opfiles').textContent = f.length ? '📎 ' + f.map(x => x.name).join(', ') : ''; };
  q('#opsend').onclick = () => opSend();
  q('#opm').onkeydown = e => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); opSend(); } };
  return el;
}
function opToggle(on) { const el = opPanel(); OP.open = on === undefined ? !OP.open : on; el.classList.toggle('hidden', !OP.open); if (OP.open) el.querySelector('#opm').focus(); }
function opCost() { const c = OP.el && OP.el.querySelector('#opcost'); if (c) c.textContent = OP.cost ? ` · about $${OP.cost.toFixed(2)} this chat` : ''; }
function opBubble(who, html) {
  const log = OP.el.querySelector('#oplog');
  log.insertAdjacentHTML('beforeend', `<div class="opb ${who}"><div>${html}</div></div>`);
  log.scrollTop = log.scrollHeight;
  return log.lastElementChild;
}
// the AI's words: plain text with **bold**, `code` and simple | tables kept readable
function opText(t) {
  const lines = String(t || '').split('\n'), out = [];
  for (let i = 0; i < lines.length; i++) {
    if (/^\s*\|/.test(lines[i])) {
      const rows = []; while (i < lines.length && /^\s*\|/.test(lines[i])) { if (!/^\s*\|[\s:|-]+\|\s*$/.test(lines[i])) rows.push(lines[i].trim().replace(/^\||\|$/g, '').split('|').map(c => c.trim())); i++; }
      i--; out.push(`<table class="optbl">${rows.map((r, k) => `<tr>${r.map(c => k === 0 ? `<th>${opInline(c)}</th>` : `<td>${opInline(c)}</td>`).join('')}</tr>`).join('')}</table>`);
    } else out.push(opInline(lines[i]) + '<br>');
  }
  return out.join('').replace(/(<br>)+$/, '');
}
const opInline = s => esc(s).replace(/\*\*([^*]+)\*\*/g, '<b>$1</b>').replace(/`([^`]+)`/g, '<code>$1</code>');

// a change card: resolves true (Confirm) or false (Cancel)
function opCard(name, input) {
  const args = { ...input }; delete args.change_summary;
  const b = opBubble('opcard', `<div class="small muted">Needs your OK · ${esc(name.replace(/^tfd_/, '').replace(/_/g, ' '))}</div>
    <div style="margin:6px 0;white-space:pre-wrap">${esc(input.change_summary || '(no summary given)')}</div>
    <details class="small"><summary>Details</summary><pre class="mono" style="white-space:pre-wrap;margin:4px 0">${esc(JSON.stringify(args, null, 1))}</pre></details>
    <div class="actions" style="margin-top:6px"><button class="btn" data-no>Cancel</button><button class="btn primary" data-yes>Confirm</button></div>`);
  return new Promise(res => {
    b.querySelector('[data-yes]').onclick = () => { b.querySelector('.actions').innerHTML = '<span class="small">✓ Confirmed</span>'; res(true); };
    b.querySelector('[data-no]').onclick = () => { b.querySelector('.actions').innerHTML = '<span class="small muted">Cancelled</span>'; res(false); };
  });
}

const opFileByName = name => { const n = String(name || '').trim().toLowerCase(); for (let i = OP.files.length - 1; i >= 0; i--) if (OP.files[i].file.name.toLowerCase() === n) return OP.files[i].file; return null; };
// run one tool; returns the text for the AI
async function opRun(name, input) {
  const kind = opKind(name);
  if (!kind) return { text: `Unknown tool ${name}`, err: true };
  if (kind === 'change' && !(await opCard(name, input))) return { text: 'The admin clicked Cancel. Nothing was done. Do not retry unless they ask.' };
  try {
    if (name === 'open_page') { location.hash = '#' + String(input.page || '').replace(/^#/, ''); return { text: 'Opened ' + input.page }; }
    if (name === 'receive_lot') {
      const want = (input.files || []).map(String);
      let files = want.length ? want.map(opFileByName) : (OP.files.filter(f => f.msg === OP.lastFileMsg).map(f => f.file));
      if (want.length && files.some(f => !f)) return { text: `No attached file named ${want.filter((w, i) => !files[i]).join(', ')}. Attached: ${OP.files.map(f => f.file.name).join(', ') || 'none'}`, err: true };
      if (!files.length) return { text: 'The admin has not attached any files in this chat. Ask them to attach the count sheet and/or invoice with 📎.', err: true };
      if (typeof aiReceive !== 'function') return { text: 'The receiving window is not available on this page.', err: true };
      location.hash = '#inventory/lots'; await new Promise(r => setTimeout(r, 300));
      aiReceive({}, { files, text: String(input.note || '') });
      return { text: `Opened the receiving window with ${files.map(f => f.name).join(', ')}. It loads the rows; the admin reviews them there and clicks Create draft lot. You'll get an [App] note when the draft is made.` };
    }
    if (name === 'import_show_file') {
      const f = opFileByName(input.file);
      if (!f) return { text: `No attached file named ${input.file}. Attached: ${OP.files.map(x => x.file.name).join(', ') || 'none'}`, err: true };
      const s = await rpc('tfd_show', { p_id: input.show_id });
      const { rows, errors } = parseShowCSV(await f.text(), s.platform);
      if (errors.length) return { text: 'The file could not be read: ' + errors.slice(0, 10).join(' · '), err: true };
      const path = await uploadShowFile(s.id, f);
      const d = await rpc('tfd_show_import', { p_show: s.id, p_file_name: f.name, p_file_path: path, p_rows: rows });
      return { text: opResultText(d) };
    }
    const args = { ...input }; delete args.change_summary; delete args.result_filter;
    if ((OP_ARGS[name] || []).some(a => a[0] === 'p_client_id')) args.p_client_id = crypto.randomUUID();
    const d = await rpc(name, args);
    return { text: opResultText(kind === 'look' ? opFilter(d, input.result_filter) : d) };
  } catch (e) { return { text: 'Error: ' + e.message, err: true }; }
}
const OP_SAID = { look: 'Looked up', draft: 'Saved draft:', change: 'Done:' };

async function opFileBlocks(files) {
  const out = [];
  for (const f of files) {
    const x = await aiFile(f);
    out.push({ type: 'text', text: `Attached file: ${f.name}` });
    if (x.media_type === 'application/pdf') out.push({ type: 'document', source: { type: 'base64', media_type: 'application/pdf', data: x.data } });
    else if (x.data) out.push({ type: 'image', source: { type: 'base64', media_type: x.media_type, data: x.data } });
    else {
      const t = x.text || '';
      const shown = t.length > OP_TEXT_FILE_MAX ? t.slice(0, OP_TEXT_FILE_MAX) + `\n… [App] cut: the file has ${t.split('\n').length} lines; only the start is shown. For a lot use receive_lot; for a show report use import_show_file (both read the whole file).` : t;
      out.push({ type: 'document', source: { type: 'text', media_type: 'text/plain', data: shown || '(empty file)' }, title: f.name });
    }
  }
  return out;
}
async function opAsk() {
  const d = await aiCall('ai-operator', { messages: OP.msgs, tools: opToolDefs(), guide: OP_GUIDE });
  OP.cost += d.usage ? Number(d.usage.cost_usd) || 0 : 0; opCost();
  return d;
}
async function opSend() {
  if (OP.busy) return;
  const q = s => OP.el.querySelector(s), typed = q('#opm').value.trim(), picked = [...q('#opf').files];
  q('#ope').textContent = '';
  if (!typed && !picked.length) return;
  OP.busy = true; q('#opsend').disabled = true; q('#opsend').textContent = 'Working…';
  const keep = OP.msgs.length;
  try {
    const blocks = await opFileBlocks(picked);
    const msgNo = OP.msgs.length; picked.forEach(file => OP.files.push({ file, msg: msgNo })); if (picked.length) OP.lastFileMsg = msgNo;
    const now = new Date().toLocaleString('en-US', { timeZone: 'America/New_York', weekday: 'short', year: 'numeric', month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit' });
    const notes = [`[App] Now: ${now} Eastern. Page open: #${location.hash.slice(1) || 'home'}.`, ...OP.notes]; OP.notes = [];
    OP.msgs.push({ role: 'user', content: [...blocks, { type: 'text', text: (typed || 'Here are the files.') + '\n\n' + notes.join('\n') }] });
    opBubble('you', esc(typed) + (picked.length ? `<div class="muted small">📎 ${esc(picked.map(f => f.name).join(', '))}</div>` : ''));
    q('#opm').value = ''; q('#opf').value = ''; q('#opfiles').textContent = '';
    for (let step = 0; ; step++) {
      const wait = opBubble('app', '<span class="muted small">Thinking…</span>');
      let d; try { d = await opAsk(); } finally { wait.remove(); }
      OP.msgs.push({ role: 'assistant', content: d.content });
      const said = d.content.filter(b => b.type === 'text').map(b => b.text).join('\n').trim();
      if (said) opBubble('ai', opText(said));
      const uses = d.content.filter(b => b.type === 'tool_use');
      if (d.stop_reason !== 'tool_use' || !uses.length) { if (d.stop_reason === 'max_tokens') q('#ope').textContent = 'The answer was cut off. Say "continue".'; break; }
      if (step + 1 >= OP_MAX_STEPS) { OP.msgs.push({ role: 'user', content: uses.map(u => ({ type: 'tool_result', tool_use_id: u.id, content: 'Stopped: too many steps for one message. Tell the admin what is done and what is left.', is_error: true })) });
        const last = await opAsk(); OP.msgs.push({ role: 'assistant', content: last.content }); opBubble('ai', opText(last.content.filter(b => b.type === 'text').map(b => b.text).join('\n'))); break; }
      const results = [];
      for (const u of uses) {
        const r = await opRun(u.name, u.input || {}), k = opKind(u.name);
        if (k !== 'change' || !/^The admin clicked Cancel/.test(r.text)) opBubble('app', `<span class="muted small">${r.err ? '⚠ ' : ''}${esc(OP_SAID[k] || '')} ${esc(u.name.replace(/^tfd_/, '').replace(/_/g, ' '))}${r.err ? ': ' + esc(r.text.slice(0, 200)) : ''}</span>`);
        results.push({ type: 'tool_result', tool_use_id: u.id, content: r.text, ...(r.err ? { is_error: true } : {}) });
      }
      OP.msgs.push({ role: 'user', content: results });
      if (stillOnAny()) route();   // redraw the page underneath so it shows what changed
    }
  } catch (e) {
    // the AI couldn't be reached. Nothing done yet → the message is taken back. Part done (a tool ran) → the chat keeps it and notes the break.
    const last = OP.msgs[OP.msgs.length - 1];
    if (OP.msgs.length === keep + 1) { OP.msgs.pop(); OP.files = OP.files.filter(f => f.msg !== keep); }
    else if (OP.msgs.length > keep && last.role === 'user') OP.msgs.push({ role: 'assistant', content: [{ type: 'text', text: '(The connection was lost here. Check what was done before repeating anything.)' }] });
    q('#ope').textContent = e.message;
  } finally { OP.busy = false; q('#opsend').disabled = false; q('#opsend').textContent = 'Send'; }
}
// redraw the current page only when no window is open on top of it (it would lose what's typed there)
const stillOnAny = () => !document.querySelector('.modal-bg');
document.addEventListener('tfd:lot-draft', e => { OP.notes.push(`[App] The receiving window made draft lot #${e.detail.id}: ${e.detail.rows} rows, ${e.detail.units} units.`); });
